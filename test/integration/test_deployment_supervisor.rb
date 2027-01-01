# frozen_string_literal: true

require_relative "support"
require_relative "../deployment_support"
require_relative "../supervisor_harness"
require "rbconfig"
require "timeout"

# Deployments end to end with the real launcher and the real supervisor
# (docs/DEPLOYMENT.md): every server, worker, candidate check, copyover,
# crash, rollback and migration here is a real process.
class TestDeploymentSupervisor < Minitest::Test
  include DeploymentSupport
  include SupervisorHarness
  include SwallowedErrors::Checks

  def test_landlocked_server_deploys_through_the_supervisor_with_copyover
    skip "Landlock is not available on this kernel" unless YamiMUD::Security::Landlock.available?

    start_supervisor({ "security" => { "landlock" => "on" } })
    baseline = until_true(30, "baseline") { layout.current_release_id }
    assert_match(/\Abaseline-/, baseline)
    alice = login(first: true)
    alice.cmd("e", "Walled Garden")
    alice.cmd("get lantern", "You get a brass lantern.")
    alice.cmd("update status", /activation\s+supervisor \(Landlock sandbox active\)/)
    pid = until_true(10) { (JSON.parse(File.read(layout.heartbeat_path))["pid"] rescue nil) } # rubocop:disable Style/RescueModifier
    stage_and_validate(alice, "v1.0.1", build_release(File.join(@root, "src1"), version: "1.0.1"))
    alice.send_line("update hotboot v1.0.1")
    alice.expect("Hot reboot complete.", timeout: 60)
    alice.expect("Welcome to YamiMUD v1.0.1", timeout: 60)
    assert_equal "v1.0.1", layout.current_release_id, "the supervisor moved `current` for the sandboxed server"
    good = until_true(30, "last known good") { lkg && lkg["release_id"] == "v1.0.1" && lkg }
    assert_equal "1.0.1", good["version"], "recorded from what actually runs"
    hb = JSON.parse(File.read(layout.heartbeat_path))
    assert_equal pid, hb["pid"], "the same process, after a copyover"
    assert_equal "v1.0.1", hb["release_id"]
    alice.cmd("i", "a brass lantern")
    alice.cmd("look", "Walled Garden")
    assert_equal "healthy", until_true(10) { history.find { |h| h.dig("target", "release_id") == "v1.0.1" }&.dig("state") }
    refute File.exist?(File.join(layout.releases_dir, "v1.0.1", "pwned"))

    # (1.1.0) back again without disconnecting anyone. The sandboxed server
    # stopped half way here: it tried to write the supervisor's record.
    until_true(20, "the deployment lock is released") { !layout.locked? }
    alice.send_line("update rollback --hotboot")
    alice.expect("Hot reboot complete.", timeout: 60)
    assert_equal baseline, layout.current_release_id
    assert_equal pid, server_pid
    until_true(30, "the rollback is finished") { history.first&.dig("category") == "rollback" && history.first["state"] == "rolled_back" }
    assert_equal baseline, lkg["release_id"], "an automatic rollback later never goes back to what was rolled away from"
    alice.cmd("i", "a brass lantern")
    until_true(20, "the lock is released again") { !layout.locked? }
    # and nothing is left in the way of the next update
    FileUtils.rm_rf(File.join(@root, "src1"))
    stage_and_validate(alice, "v1.0.1", build_release(File.join(@root, "src1"), version: "1.0.1"))
    alice.cmd("update hotboot v1.0.1", /is being prepared/, timeout: 20)
    alice.expect("Hot reboot complete.", timeout: 60)
    until_true(30, "deployed again") { lkg && lkg["release_id"] == "v1.0.1" }
  end

  # (1.0.27) An ordinary installation: one folder, relative paths, the
  # server first run by itself, then the supervisor started with no options
  # at all, sandboxed. It used to open an empty world inside the release;
  # then the update couldn't write to the content folder.
  def test_a_plain_installation_updates_in_place_from_a_bare_supervisor
    skip "Landlock is not available on this kernel" unless YamiMUD::Security::Landlock.available?

    home = File.join(@root, "mud")
    build_release(home, version: "1.0.1")
    path = config_file("security" => { "landlock" => "on" })
    cfg = YAML.safe_load(File.read(path))
    cfg["game"]["content_dir"] = "auto"
    cfg["storage"].merge!("data_dir" => "data", "backup_dir" => "backups", "fallback_dir" => "fallback")
    cfg["logging"].merge!("file" => "log/yamimud.log", "audit_file" => "log/audit.log")
    cfg["metrics"]["file"] = "log/metrics.json"
    cfg["deployment"].merge!("base_dir" => ".", "test_files" => [])
    FileUtils.mkdir_p(File.join(home, "config"))
    @cfg_path = File.join(home, "config", "yamimud.yml")
    File.write(@cfg_path, YAML.dump(cfg))
    @sup_log = File.join(@root, "supervisor.log")
    @root = home
    run = ->(exe) { Process.spawn(RbConfig.ruby, "bin/#{exe}", chdir: home, out: [@sup_log, "a"], err: [@sup_log, "a"], pgroup: true) }

    @sup = run.("yamimud")
    wait_for_port
    alice = login(first: true)
    alice.cmd("e", "Walled Garden")
    alice.cmd("get lantern", "You get a brass lantern.")
    alice.cmd("save", "Saved")
    stop_supervisor

    @sup = run.("yamimud-supervisor")
    wait_for_port
    assert_match(/\Abaseline-/, until_true(30, "baseline") { layout.current_release_id })
    alice = login
    alice.cmd("i", "a brass lantern")
    refute Dir.exist?(File.join(home, "current", "data")), "no second world inside the release"

    src = build_release(File.join(@root, "src"), version: "1.0.2",
                                                 tests: {},
                                                 edit: { "content/example/pack.rb" => ->(s) { "#{s}\ncommand(\"newer\") { |ctx| ctx.reply(\"from the new release\") }\n" },
                                                         "lib/yamimud/combat/schema.rb" => ->(s) { "#{s}\n# a new field\n" } })
    # (with the tests this release really ships: what a server runs on it,
    # inside the candidate sandbox)
    %w[test config VERSION].each { |d| FileUtils.cp_r(File.join(YamiMUD::ROOT, d), src) }
    stage_and_validate(alice, "v1.0.2", src)
    alice.send_line("update hotboot v1.0.2")
    alice.expect("Hot reboot complete.", timeout: 90)
    assert_match(/Deployment prepare finished/, alice.log)
    refute_match(/\[update\][^\n]*failed/i, alice.log, "a step that went well isn't called a failure")
    until_true(30, "last known good") { lkg && lkg["release_id"] == "v1.0.2" }
    alice.cmd("newer", "from the new release")
    alice.cmd("i", "a brass lantern")
    assert_empty Dir.glob(File.join(home, "content", "*.deploy-*")), "the original folder isn't touched"

    # (1.0.29) the lock the deployment carried through the copyover is let
    # go, though the password workers were started with a copy of it
    until_true(20, "the deployment lock is released") { !layout.locked? }
    refute_match(/lock could not be released/, File.read(File.join(home, "log", "yamimud.log")))
  end

  def test_crash_right_after_copyover_on_a_long_running_server_rolls_back
    start_supervisor
    baseline = until_true(30, "baseline") { layout.current_release_id }
    alice = login(first: true)
    sleep 5 # longer than the 2 s health window: the old supervisor measured from here and never rolled back
    crash = { "bin/yamimud" => ->(src) { src.sub("$LOAD_PATH.unshift", "abort('candidate crash after copyover') if ARGV.include?('--copyover')\n$LOAD_PATH.unshift") } }
    stage_and_validate(alice, "v1.0.2", build_release(File.join(@root, "src2"), version: "1.0.2", edit: crash))
    alice.send_line("update hotboot v1.0.2")
    until_true(90, "rollback") { File.read(@sup_log).include?("rolled back current -> #{baseline}") }
    assert_equal baseline, layout.current_release_id, "the first deployment failed: back to the baseline"
    wait_for_port
    until_true(30, "journal finalized") { history.first&.dig("state") == "rolled_back" }
    assert_match(/Supervisor rolled back v1.0.2 -> #{baseline}/, history.first["steps"].last["detail"])
    st = JSON.parse(File.read(layout.supervisor_state_path))
    assert_equal "rolled_back", st.dig("deployment", "phase")
    again = login
    again.cmd("update status", /release\s+#{baseline}/)
    again.cmd("update status", /attempts\s+1 failed/)
    refute_equal "v1.0.2", lkg&.dig("release_id")
  end

  def test_a_migration_goes_through_maintenance_and_is_verified_before_players_return
    start_supervisor
    until_true(30, "baseline") { layout.current_release_id }
    alice = login(first: true)
    cur = YamiMUD::Migrator::CURRENT
    mig = ->(s) { s.sub("CURRENT = #{cur}", "CURRENT = #{cur + 1}").sub("    MIGRATIONS = {\n", "    MIGRATIONS = {\n      #{cur} => ->(_store, _tx, _meta) {},\n") }
    stage_and_validate(alice, "v1.1.0", build_release(File.join(@root, "src3"), version: "1.1.0", edit: { "lib/yamimud/storage/migrator.rb" => mig }))
    alice.cmd("update hotboot v1.1.0 --approve-migration", "can't be hot-booted")
    alice.send_line("update apply v1.1.0 --approve-migration")
    alice.expect("Maintenance deployment in progress", timeout: 30)
    begin
      late = TestClient.new(@port)
      late.expect("going down for maintenance", timeout: 5)
      late.close
    rescue Errno::ECONNREFUSED, Minitest::Assertion
      nil # already stopped
    end
    until_true(120, "migration") { File.read(@sup_log).include?("starting (data schema #{cur + 1}, fsck clean; starting v1.1.0)") }
    wait_for_port
    data_schema = JSON.parse(File.read(File.join(@root, "shared", "data", "meta.json")))["schema"]
    assert_equal cur + 1, data_schema
    assert_equal "v1.1.0", layout.current_release_id
    good = until_true(60, "verified") { lkg && lkg["release_id"] == "v1.1.0" && lkg }
    assert_equal cur + 1, good["schema"]
    back = login
    back.cmd("update status", /version\s+1\.1\.0 \(data schema #{cur + 1}\)/)
    assert_equal "healthy", until_true(20) { history.find { |h| h["category"] == "migration" }&.dig("state") }
    mig = until_true(20, "completed") { YamiMUD::Deployment::Migration.current(layout).then { |m| m && m["state"] == "completed" && m } }
    assert_equal %w[pending preparing quiescing backing_up activating migrating validating starting verifying completed],
                 mig["history"].map { |h| h["state"] }, "every durable state, in order"
    assert mig.dig("backup", "verified")
    assert_includes Dir.children(File.join(@root, "shared", "backups")), mig.dig("backup", "name"),
                    "the verified backup of the final data, taken while the server was stopped"
  end
end
