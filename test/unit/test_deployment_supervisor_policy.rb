# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../deployment_support"
require "open3"
require "timeout"

# The supervisor's decisions after the server exits (docs/DEPLOYMENT.md,
# "The supervisor"), without starting servers: the rollback policy, schema
# compatibility, the restart-loop limit, state that survives a supervisor
# restart, the per-deployment verification window, and recovery of an
# interrupted activation when it starts.
class TestDeploymentSupervisorPolicy < Minitest::Test
  include DeploymentSupport

  def setup
    super
    @root = tmpdir
  end

  def supervisor(extra = {})
    cfg = YamiMUD::Config.load(nil, root: @root, overrides: deployment_config(@root, extra))
    sup = YamiMUD::Deployment::Supervisor.new(cfg, launcher_root: @root, out: nil)
    sup.layout.ensure_directories!
    sup
  end

  def install(sup, id, schema: YamiMUD::Migrator::CURRENT)
    dir = build_release(sup.layout.release_path(id), version: id.delete_prefix("v"),
                                                     edit: { "lib/yamimud/storage/migrator.rb" => ->(s) { s.sub(/CURRENT = \d+/, "CURRENT = #{schema}") } })
    sup.activator.register!(id, YamiMUD::Deployment::Activator.release_facts(dir).merge("release_id" => id))
    dir
  end

  def data_schema!(sup, schema)
    dir = File.join(@root, "shared", "data")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, YamiMUD::Migrator::META), JSON.generate({ "schema" => schema }))
  end

  # v1 (verified) -> v2 activated and being verified.
  def deployed(sup, v2_schema: YamiMUD::Migrator::CURRENT)
    install(sup, "v1")
    install(sup, "v2", schema: v2_schema)
    data_schema!(sup, YamiMUD::Migrator::CURRENT)
    sup.layout.activate!("v1")
    sup.activator.record_last_known_good!(release_id: "v1", version: "1", commit: nil, schema: YamiMUD::Migrator::CURRENT)
    sup.layout.activate!("v2")
    sup.activator.write_pointer!({ "state" => "activated", "current" => "v2", "previous" => "v1", "deployment" => "dep-1" })
    sup.state["deployment"] = { "id" => "dep-1", "release_id" => "v2", "phase" => "activated" }
    sup.save_state!
  end

  def crash = (@crash ||= Process.wait2(Process.spawn(RbConfig.ruby, "-e", "exit 1")).last)

  def test_auto_policy_rolls_back_a_crash_during_verification_to_last_known_good
    sup = supervisor("deployment" => { "rollback_policy" => "auto_on_crash" })
    deployed(sup)
    assert_nil sup.after_exit(crash), "restarted on the rolled-back release"
    assert_equal "v1", sup.layout.current_release_id
    assert_equal "rolled_back", sup.state.dig("deployment", "phase")
    assert_equal 1, YamiMUD::Deployment::Journal.new(sup.layout).attempts.dig("by_release", "v2"), "the failure is counted against the release"
  end

  def test_manual_policy_stops_for_an_administrator_and_does_not_roll_back
    sup = supervisor("deployment" => { "rollback_policy" => "manual" })
    deployed(sup)
    assert_equal YamiMUD::Deployment::Supervisor::EXIT_INTERVENTION, sup.after_exit(crash)
    assert_equal "v2", sup.layout.current_release_id, "nothing moved"
    assert_match(/manual/, sup.state.dig("intervention", "reason"))
  end

  def test_incompatible_or_unknown_schema_is_never_rolled_back_automatically
    sup = supervisor("deployment" => { "rollback_policy" => "auto_on_crash" })
    deployed(sup)
    data_schema!(sup, YamiMUD::Migrator::CURRENT + 1) # the data moved on (e.g. migrated)
    assert_equal YamiMUD::Deployment::Supervisor::EXIT_INTERVENTION, sup.after_exit(crash)
    assert_equal "v2", sup.layout.current_release_id
    assert_match(/schema/, sup.state.dig("intervention", "reason"))
    assert_equal({ "schema" => YamiMUD::Migrator::CURRENT + 1 }, JSON.parse(File.read(File.join(@root, "shared", "data", YamiMUD::Migrator::META))),
                 "no snapshot restored, the data untouched")

    sup2 = supervisor("deployment" => { "rollback_policy" => "auto_on_crash" })
    deployed(sup2)
    FileUtils.rm_f(File.join(@root, "shared", "data", YamiMUD::Migrator::META)) # unknown schema
    sup2.state.delete("intervention")
    assert_equal YamiMUD::Deployment::Supervisor::EXIT_INTERVENTION, sup2.after_exit(crash)
    assert_match(/can't be read/, sup2.state.dig("intervention", "reason"))
  end

  def test_restart_loops_stop_and_the_state_survives_a_supervisor_restart
    sup = supervisor("deployment" => { "max_attempts" => 3 })
    install(sup, "v1")
    sup.layout.activate!("v1")
    assert_nil sup.after_exit(crash)
    sup = supervisor("deployment" => { "max_attempts" => 3 }) # the supervisor itself restarted
    assert_equal 1, sup.state["failures"], "the counter was persisted"
    assert_nil sup.after_exit(crash)
    assert_equal YamiMUD::Deployment::Supervisor::EXIT_INTERVENTION, sup.after_exit(crash)
    sup = supervisor
    assert_equal YamiMUD::Deployment::Supervisor::EXIT_INTERVENTION, sup.run, "won't start again until cleared"
    sup.clear_intervention!
    assert_nil supervisor.state["intervention"]
    assert_equal 0, supervisor.state["failures"]
  end

  def test_each_deployment_gets_its_own_window_even_with_the_same_pid
    sup = supervisor("deployment" => { "health_check_timeout" => 2 })
    deployed(sup)
    sup.instance_variable_set(:@child, Process.pid)
    beat = lambda do |boot, release|
      YamiMUD::AtomicFile.write(sup.layout.heartbeat_path, JSON.generate({ "pid" => Process.pid, "boot_id" => boot, "release_id" => release,
                                                                  "deployment" => "dep-1", "version" => "2" }))
    end
    report = lambda do |boot|
      FileUtils.mkdir_p(sup.layout.health_dir)
      YamiMUD::AtomicFile.write(File.join(sup.layout.health_dir, "dep-1.json"), JSON.generate({ "deployment" => "dep-1", "state" => "healthy", "boot_id" => boot }))
    end
    beat.("old-boot", "v1") # the process that has been up for months, still on v1
    report.("old-boot")
    sup.watch
    sleep 2.2
    sup.watch
    assert_equal "activated", sup.state.dig("deployment", "phase"), "a heartbeat from the old release proves nothing"

    beat.("new-boot", "v2") # copyover: same pid, new boot
    report.("old-boot")
    sup.watch
    sleep 2.2
    sup.watch
    assert_equal "activated", sup.state.dig("deployment", "phase"), "a report from another boot proves nothing"

    beat.("third-boot", "v2") # it restarted again: a new window, even with a good report
    report.("third-boot")
    sup.watch
    assert_equal "activated", sup.state.dig("deployment", "phase"), "the window starts when the new boot is first seen"
    sleep 2.2
    sup.watch
    assert_equal "healthy", sup.state.dig("deployment", "phase")
    assert_equal "v2", sup.activator.last_known_good["release_id"]
  end

  # (review) the supervisor commits the content only at its own healthy!
  def test_the_supervisor_commits_content_only_when_it_confirms
    sup = supervisor("deployment" => { "health_check_timeout" => 2 })
    deployed(sup)
    YamiMUD::Deployment::ContentState.write!(sup.layout, { "id" => "dep-1", "state" => "applied", "mode" => "release", "packs" => [] })
    sup.healthy!(sup.state["deployment"], { "release_id" => "v2", "version" => "2" })
    assert_nil YamiMUD::Deployment::ContentState.read(sup.layout)
    assert_equal "committed", JSON.parse(File.read(File.join(sup.layout.content_tx_dir, "dep-1", "record.json")))["state"]
    assert_equal "dep-1", sup.activator.last_known_good["deployment"]
  end

  # (review) "runs from the next restart": the old server isn't killed for
  # not reporting the release it was never meant to run yet
  def test_a_restart_pending_deployment_is_not_killed_for_silence
    sup = supervisor("deployment" => { "boot_timeout" => 5 })
    deployed(sup)
    sup.state["deployment"]["restart"] = true
    sup.instance_variable_set(:@child, Process.pid)
    sup.instance_variable_set(:@deploy_started, sup.mono - 100)
    killed = []
    sup.define_singleton_method(:kill_child) { |why| killed << why }
    YamiMUD::AtomicFile.write(sup.layout.heartbeat_path, JSON.generate({ "pid" => Process.pid, "boot_id" => "b", "release_id" => "v1",
                                                                         "state" => "running" }))
    sup.instance_variable_set(:@spawned_at, Time.now - 10)
    sup.watch
    assert_empty killed
    # a supervisor that starts and finds a non-restart deployment verifying handles it as a failure
    sup.state["deployment"].delete("restart")
    sup.save_state!
    sup2 = supervisor("deployment" => { "rollback_policy" => "auto_on_crash" })
    sup2.define_singleton_method(:run_child) { |**| :stopped }
    sup2.run
    assert_equal "v1", sup2.layout.current_release_id, "rolled back instead of re-verified"
    assert_equal "rolled_back", sup2.state.dig("deployment", "phase")
  end

  # (1.0.2) a kill decided for one server never carries over to the next:
  # neither its reason (the watchdog would refuse to stop the new one) nor
  # its KILL deadline (the new one would be killed at once)
  def test_a_previous_servers_kill_never_carries_over_to_the_next
    sup = supervisor("deployment" => { "boot_timeout" => 60, "watchdog" => { "first_heartbeat_timeout" => 3 } })
    rel = sup.layout.release_path("hang")
    FileUtils.mkdir_p(File.join(rel, "bin"))
    File.write(File.join(rel, "bin", "yamimud"), "trap('TERM', 'SYSTEM_DEFAULT')\nsleep 3600\n") # (a server that never beats)
    sup.layout.activate!("hang")
    assert_equal File.join(rel, "bin", "yamimud"), sup.launcher
    sup.instance_variable_set(:@killed_for, "the previous server hung")
    sup.instance_variable_set(:@kill_at, sup.mono - 1)
    t0 = sup.mono
    status = begin
      Timeout.timeout(40) { sup.run_child }
    ensure
      if (pid = sup.instance_variable_get(:@child))
        Process.kill("KILL", pid) rescue nil # rubocop:disable Style/RescueModifier
        Process.wait(pid) rescue nil # rubocop:disable Style/RescueModifier
      end
    end
    assert_operator sup.mono - t0, :>=, 3, "the new server was killed before the watchdog's deadline"
    assert_equal "TERM", Signal.signame(status.termsig.to_i), "stopped gracefully, not by a leftover KILL deadline (#{status.inspect}, #{sup.mono - t0}s)"
    assert_match(/no heartbeat within 3s of starting/, sup.state.dig("watchdog", "last_kill", "why"))
  end

  # (1.0.3) the supervisor recorded last known good, then stopped before
  # it finished (state, content commit): the next supervisor finishes the
  # deployment; a crash of the server after that point is an ordinary
  # crash. Neither rolls the verified release back.
  def test_a_confirmed_deployment_is_finished_never_rolled_back
    sup = supervisor("deployment" => { "rollback_policy" => "auto_on_crash" })
    deployed(sup)
    YamiMUD::Deployment::ContentState.write!(sup.layout, { "id" => "dep-1", "state" => "applied", "mode" => "release", "packs" => [] })
    sup.activator.record_last_known_good!(release_id: "v2", version: "2", commit: nil, schema: YamiMUD::Migrator::CURRENT, deployment: "dep-1")
    sup.define_singleton_method(:run_child) { |**| :stopped }
    sup.run
    assert_equal "v2", sup.layout.current_release_id, "the verified release stays"
    assert_equal "healthy", sup.state.dig("deployment", "phase")
    assert_equal 0, sup.state["failures"].to_i, "never counted as a failure"
    assert_nil YamiMUD::Deployment::Journal.new(sup.layout).attempts["last_failure"], "nor recorded as a failed attempt"
    assert_nil YamiMUD::Deployment::ContentState.read(sup.layout)
    assert_equal "committed", JSON.parse(File.read(File.join(sup.layout.content_tx_dir, "dep-1", "record.json")))["state"]
    assert sup.activator.completed?("dep-1"), "marked complete last, so the server can finalize its journal"
    # the same, found by after_exit: a crash after confirmation
    sup2 = supervisor("deployment" => { "rollback_policy" => "auto_on_crash" })
    sup2.state["deployment"] = { "id" => "dep-1", "release_id" => "v2", "phase" => "activated" }
    assert_nil sup2.after_exit(crash), "restarted, not rolled back or stopped"
    assert_equal "v2", sup2.layout.current_release_id
    assert_equal "healthy", sup2.state.dig("deployment", "phase")
    assert_nil YamiMUD::Deployment::Journal.new(sup2.layout).attempts["last_failure"], "an ordinary crash, not a failed deployment"
    assert_nil sup2.deployment_failed({ "id" => "dep-1", "release_id" => "v2" }, "late report"), "a late failure report changes nothing"
    assert_equal "v2", sup2.layout.current_release_id
  end

  # (1.0.5) complete! interrupted after it had already saved the phase as
  # healthy (or at any later step): found by the records (confirmed, not
  # marked complete), not the phase, at start and after a crash
  def test_a_completion_interrupted_after_its_phase_was_saved_is_finished
    sup = supervisor("deployment" => { "rollback_policy" => "auto_on_crash" })
    deployed(sup)
    YamiMUD::Deployment::ContentState.write!(sup.layout, { "id" => "dep-1", "state" => "applied", "mode" => "release", "packs" => [] })
    sup.activator.record_last_known_good!(release_id: "v2", version: "2", commit: nil, schema: YamiMUD::Migrator::CURRENT, deployment: "dep-1")
    sup.state["deployment"]["phase"] = "healthy"
    sup.save_state!
    refute sup.activator.completed?("dep-1")
    sup.define_singleton_method(:run_child) { |**| :stopped }
    sup.run
    assert sup.activator.completed?("dep-1"), "the completion mark the server waits for"
    assert_equal "committed", JSON.parse(File.read(File.join(sup.layout.content_tx_dir, "dep-1", "record.json")))["state"]
    assert_equal "v2", sup.layout.current_release_id
    # the same, found after a crash of the server
    sup2 = supervisor("deployment" => { "rollback_policy" => "auto_on_crash" })
    YamiMUD::AtomicFile.write(sup2.layout.last_known_good_path,
                              JSON.generate(sup2.activator.last_known_good.except("completed_at")))
    sup2.state["deployment"] = { "id" => "dep-1", "release_id" => "v2", "phase" => "healthy" }
    assert_nil sup2.after_exit(crash)
    assert sup2.activator.completed?("dep-1")
    # a deployment whose completion was marked is left alone
    sup3 = supervisor
    sup3.state["deployment"] = { "id" => "dep-1", "release_id" => "v2", "phase" => "healthy" }
    assert_nil sup3.unfinished_completion
  end

  # (1.0.3) an automatic rollback goes back to the release the deployment
  # replaced (whose content was just put back), not to an older last
  # known good
  def test_an_automatic_rollback_returns_to_the_replaced_release
    sup = supervisor("deployment" => { "rollback_policy" => "auto_on_crash" })
    install(sup, "v0")
    deployed(sup)
    sup.activator.record_last_known_good!(release_id: "v0", version: "0", commit: nil, schema: YamiMUD::Migrator::CURRENT)
    sup.activator.write_pointer!({ "state" => "activated", "candidate" => "v2", "previous" => "v1", "deployment" => "dep-1" })
    sup.after_exit(crash)
    assert_equal "v1", sup.layout.current_release_id
  end

  def test_start_undoes_an_interrupted_activation
    sup = supervisor
    install(sup, "v1")
    install(sup, "v2")
    sup.layout.activate!("v1")
    sup.activator.write_pointer!({ "state" => "activating", "current" => "v2", "previous" => "v1", "deployment" => "dep-9" })
    sup.layout.activate!("v2") # killed right after the link moved
    sup.activator.recover!
    assert_equal "v1", sup.layout.current_release_id
    assert_equal "restored", sup.activator.pointer["state"]
  end
end
