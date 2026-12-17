# frozen_string_literal: true

require_relative "support"
require_relative "../deployment_support"
require_relative "../supervisor_harness"

# Deployment recovery with real processes (1.0.1): the real supervisor, the
# real launcher, real crashes (SIGKILL) and real hangs.
#
#   - a server that hangs before its first heartbeat, with a stale
#     heartbeat file left behind, and repeated startup failures;
#   - the supervisor killed and restarted while the server runs;
#   - a crash in the middle of a live content deployment;
#   - a live content update that reloads fine but fails its health
#     verification;
#   - the supervisor killed in the middle of a migration.
class TestDeploymentRecoveryE2E < Minitest::Test
  include DeploymentSupport
  include SupervisorHarness
  include SwallowedErrors::Checks

  PACK = ->(name, word, extra = "") { "command(\"#{name}ver\") { |ctx| ctx.reply(\"#{name} #{word}\") }\n#{extra}" }

  def pins_path = File.join(@root, "shared", "data", "content.lock")

  def procs_matching(str)
    Dir.glob("/proc/[0-9]*/cmdline").filter_map do |f|
      pid = f[%r{/proc/(\d+)/}, 1].to_i
      next if pid == Process.pid

      cmd = File.read(f) rescue next # rubocop:disable Style/RescueModifier
      pid if cmd.include?(str)
    end
  end

  def test_a_server_hanging_before_its_first_heartbeat_is_killed_and_loops_stop
    rel = File.join(@root, "releases", "hang")
    FileUtils.mkdir_p(File.join(rel, "bin"))
    File.write(File.join(rel, "bin", "yamimud"), "#!/usr/bin/env ruby\nsleep 3600\n")
    File.chmod(0o755, File.join(rel, "bin", "yamimud"))
    File.symlink(rel, File.join(@root, "current"))
    # a heartbeat left by an earlier run: fresh mtime, but not this launch's
    hb = File.join(@root, "deployment", "engine", "heartbeat.json")
    FileUtils.mkdir_p(File.dirname(hb))
    File.write(hb, JSON.generate({ "pid" => 1, "boot_id" => "old", "state" => "running", "release_id" => "hang" }))
    start_supervisor({ "deployment" => { "max_attempts" => 2, "boot_timeout" => 30,
                                         "watchdog" => { "first_heartbeat_timeout" => 3 } } }, wait: false)
    st = supervisor_exit(90)
    assert_equal YamiMUD::Deployment::Supervisor::EXIT_INTERVENTION, st.exitstatus, sup_log
    assert_equal 2, sup_log.scan(/stopping server pid \d+: no heartbeat within 3s of starting \(hung before its first heartbeat\)/).size, sup_log
    assert_match(/INTERVENTION REQUIRED: the server failed 2 times in a row/, sup_log)
    assert_empty procs_matching(File.join(rel, "bin", "yamimud")), "the hung servers were killed"
    state = JSON.parse(File.read(File.join(@root, "deployment", "supervisor", "state.json")))
    assert_match(/hung before its first heartbeat/, state.dig("watchdog", "last_kill", "why"))
    # the counter and the intervention survive: a new supervisor refuses to loop
    start_supervisor({}, wait: false)
    assert_equal YamiMUD::Deployment::Supervisor::EXIT_INTERVENTION, supervisor_exit(30).exitstatus
  end

  def test_a_restarted_supervisor_adopts_the_running_server
    start_supervisor
    alice = login(first: true)
    pid = until_true(10) { server_pid }
    sup1 = @sup
    Process.kill("KILL", sup1) # the supervisor dies; the server keeps running
    Process.wait(sup1)
    @sup = nil
    @extra_pids = [pid]
    alice.cmd("update status", /Deployment Status/)
    start_supervisor({}, wait: false)
    until_true(30, "adoption") { sup_log.include?("adopted the running server pid #{pid}") }
    sleep 2
    assert_equal pid, server_pid, "no second server was started"
    assert_equal [pid], procs_matching(File.join(@root, "releases")).select { |p| File.read("/proc/#{p}/cmdline").include?("bin/yamimud\0") }, "exactly one server"
    alice.cmd("update status", /activation\s+supervisor/) # (it still knows its supervisor: the new one)
    # the adopted server crashes: the new supervisor notices and starts it again
    Process.kill("KILL", pid)
    until_true(60, "restart") { (p = server_pid) && p != pid }
    wait_for_port
    login.cmd("update status", /Deployment Status/)
    assert_match(/server failed \(stopped \(crashed\)\); restarting/, sup_log)
  end

  # content in an external directory (copy mode), pinned
  def content_setup
    %w[alpha].each do |p|
      FileUtils.mkdir_p(File.join(@root, "content", p))
      File.write(File.join(@root, "content", p, "pack.rb"), PACK.(p, "old"))
    end
    FileUtils.mkdir_p(File.join(@root, "shared", "data"))
    cfg = YamiMUD::Config.load(nil, root: @root, overrides: deployment_config(@root))
    dirs = %w[example alpha].to_h { |n| [n, File.join(@root, "content", n)] }
    YamiMUD::Content::Pinning.pin!(cfg, dirs.keys, dirs)
    File.read(pins_path)
  end

  def deploy_content(alice, id, alpha_src)
    stage_and_validate(alice, id, build_release(File.join(@root, "src-#{id}"), version: YamiMUD::VERSION,
                                                                               edit: { "content/alpha/pack.rb" => alpha_src }))
    digest = JSON.parse(File.read(File.join(layout.staging_dir, "#{id}.validation.json")))["digest"]
    alice.send_line("update apply #{id} --approve-content-pins --approve #{digest}")
  end

  def test_a_crash_during_a_live_content_deployment_restores_content_and_pins
    pins = content_setup
    start_supervisor({ "game" => { "content_packs" => %w[example alpha] } }, env: { "YAMIMUD_TEST_CRASH_AT" => "content:reloaded:alpha" })
    baseline = until_true(30) { layout.current_release_id }
    alice = login(first: true)
    alice.cmd("alphaver", "alpha old")
    deploy_content(alice, "c1", PACK.("alpha", "new"))
    until_true(120, "rollback") { sup_log.include?("rolled back current -> #{baseline}") }
    wait_for_port
    assert_equal pins, File.read(pins_path), "the previous pins are back"
    assert_equal PACK.("alpha", "old"), File.read(File.join(@root, "content", "alpha", "pack.rb")), "and the previous pack files"
    assert_empty Dir.glob(File.join(@root, "content", "*.deploy-*"))
    rec = JSON.parse(File.read(File.join(layout.content_tx_dir, history.first["id"], "record.json")))
    assert_equal "reverted", rec["state"]
    login.cmd("alphaver", "alpha old")
    assert_equal "rolled_back", history.first["state"]
    refute_equal "c1", lkg&.dig("release_id")
  end

  def test_a_live_update_that_fails_verification_is_put_back_in_the_same_process
    pins = content_setup
    start_supervisor({ "game" => { "content_packs" => %w[example alpha] } })
    baseline = until_true(30) { layout.current_release_id }
    alice = login(first: true)
    pid = until_true(10) { server_pid }
    faulty = PACK.("alpha", "new", "every(0.5) { raise 'alpha task exploded (deliberately)' }\n")
    deploy_content(alice, "c2", faulty)
    alice.expect(/reloaded live/, timeout: 120)
    alice.expect(/failed verification/, timeout: 60)
    until_true(60, "rolled back") { history.first&.dig("state") == "rolled_back" }
    alice.cmd("alphaver", "alpha old") # (the reloaded pack went back, in the same process)
    assert_equal pid, server_pid, "no restart was needed"
    assert_equal pins, File.read(pins_path)
    assert_equal PACK.("alpha", "old"), File.read(File.join(@root, "content", "alpha", "pack.rb"))
    assert_equal baseline, layout.current_release_id
    assert_match(/fatal_errors/, history.first["steps"].map { |s| s["detail"] }.join)
    assert_equal 1, JSON.parse(File.read(layout.attempts_path))["failed"]
  end

  # (1.0.2) the manual rollback policy is for releases an administrator
  # must judge; a live content update changes nothing but content, so it is
  # put back completely (packs, files, pins and the link) under it too
  def test_a_failed_live_update_is_put_back_completely_under_the_manual_policy
    pins = content_setup
    start_supervisor({ "game" => { "content_packs" => %w[example alpha] }, "deployment" => { "rollback_policy" => "manual" } })
    baseline = until_true(30) { layout.current_release_id }
    alice = login(first: true)
    pid = until_true(10) { server_pid }
    faulty = PACK.("alpha", "new", "every(0.5) { raise 'alpha task exploded (deliberately)' }\n")
    deploy_content(alice, "c3", faulty)
    alice.expect(/reloaded live/, timeout: 120)
    alice.expect(/failed verification/, timeout: 60)
    until_true(60, "rolled back") { history.first&.dig("state") == "rolled_back" }
    alice.cmd("alphaver", "alpha old")
    assert_equal baseline, layout.current_release_id, "the link is back on the verified release"
    assert_equal pins, File.read(pins_path)
    assert_equal PACK.("alpha", "old"), File.read(File.join(@root, "content", "alpha", "pack.rb"))
    assert_equal pid, server_pid, "no restart was needed"
    refute_equal "c3", lkg&.dig("release_id")
    refute_match(/INTERVENTION REQUIRED/, sup_log, "nothing was left for an administrator")
    refute File.exist?(File.join(@root, "deployment", "supervisor", "intervention.json"))
  end

  # (1.0.2) a supervised server beats from the start of its boot and keeps
  # beating with deployments disabled: a slow boot is not a hang
  def test_a_slow_boot_with_deployment_disabled_is_not_killed
    start_supervisor({ "deployment" => { "enabled" => false, "heartbeat_timeout" => 3, "boot_timeout" => 60,
                                         "watchdog" => { "first_heartbeat_timeout" => 3 } } },
                     wait: false, env: { "YAMIMUD_TEST_DELAY_AT" => "boot:recovered=8" })
    wait_for_port(60)
    pid = until_true(10) { (hb = JSON.parse(File.read(layout.heartbeat_path)) rescue nil) && hb["state"] == "running" && hb["pid"] } # rubocop:disable Style/RescueModifier
    first = JSON.parse(File.read(layout.heartbeat_path))["at"]
    sleep 8 # (more than twice the heartbeat timeout)
    hb = JSON.parse(File.read(layout.heartbeat_path))
    assert_equal pid, hb["pid"], "the same server: never restarted"
    refute_equal first, hb["at"], "it keeps beating with deployments disabled"
    refute_match(/stopping server pid/, sup_log)
    login(first: true)
  end

  # (1.0.3) the supervisor is killed right after it recorded the release
  # as last known good (the commit point of the verification), before it
  # recorded anything else: the next supervisor finishes the deployment,
  # the server finishes its journal, and nothing is rolled back
  # (1.0.5) killed later in its completion: after it saved the phase as
  # healthy, before the completion mark. The next supervisor finds it by
  # the records, not the phase, and the waiting server finishes.
  def test_a_supervisor_killed_while_completing_finishes_the_deployment
    content_setup
    start_supervisor({ "game" => { "content_packs" => %w[example alpha] } }, env: { "YAMIMUD_TEST_CRASH_AT" => "supervisor:completing" })
    alice = login(first: true)
    pid = until_true(10) { server_pid }
    @extra_pids = [pid]
    deploy_content(alice, "c7", PACK.("alpha", "new"))
    st = supervisor_exit(120)
    assert_equal "KILL", Signal.signame(st.termsig.to_i), sup_log
    dep = lkg["deployment"]
    state = JSON.parse(File.read(File.join(@root, "deployment", "supervisor", "state.json")))
    assert_equal [dep, "healthy"], [state.dig("deployment", "id"), state.dig("deployment", "phase")], "the phase was saved before the kill"
    assert_nil lkg["completed_at"]
    sleep 3
    assert_equal "confirming", YamiMUD::Deployment::Journal.new(layout).current&.dig("state"), "the server waits for the mark"
    start_supervisor({ "game" => { "content_packs" => %w[example alpha] } }, wait: false)
    until_true(30, "completion") { sup_log.include?("had been confirmed as last known good; finishing its completion") }
    until_true(30, "journal") { history.first&.dig("id") == dep && history.first["state"] == "healthy" }
    assert lkg["completed_at"]
    assert_equal pid, server_pid, "nothing restarted or rolled back"
    login.cmd("alphaver", "alpha new")
    refute_match(/rolled back|INTERVENTION/, sup_log)
  end

  def test_a_supervisor_killed_after_confirming_finishes_the_deployment
    content_setup
    start_supervisor({ "game" => { "content_packs" => %w[example alpha] } }, env: { "YAMIMUD_TEST_CRASH_AT" => "supervisor:confirmed" })
    alice = login(first: true)
    pid = until_true(10) { server_pid }
    @extra_pids = [pid]
    deploy_content(alice, "c5", PACK.("alpha", "new"))
    st = supervisor_exit(120) # (killed at the crash point)
    assert_equal "KILL", Signal.signame(st.termsig.to_i), sup_log
    dep = lkg["deployment"]
    assert dep, "last known good was recorded"
    assert_equal "c5", lkg["release_id"]
    # (1.0.4) the supervisor didn't finish: the running server must not
    # finalize ahead of it
    sleep 3
    cur = YamiMUD::Deployment::Journal.new(layout).current
    assert_equal [dep, "confirming"], [cur&.dig("id"), cur&.dig("state")], "the server waits for the supervisor to finish"
    assert_equal "applied", YamiMUD::Deployment::ContentState.read(layout)&.dig("state")
    assert_nil lkg["completed_at"]
    start_supervisor({ "game" => { "content_packs" => %w[example alpha] } }, wait: false)
    until_true(30, "adoption") { sup_log.include?("adopted the running server pid #{pid}") }
    until_true(30, "completion") { sup_log.include?("had been confirmed as last known good; finishing its completion") }
    until_true(30, "journal") { history.first&.dig("id") == dep && history.first["state"] == "healthy" }
    assert_equal pid, server_pid, "the same server: nothing restarted or rolled back"
    login.cmd("alphaver", "alpha new")
    assert_equal "c5", layout.current_release_id
    refute_match(/rolled back|INTERVENTION/, sup_log)
    assert_nil YamiMUD::Deployment::ContentState.read(layout)
    assert_equal "committed", JSON.parse(File.read(File.join(layout.content_tx_dir, dep, "record.json")))["state"]
    assert_equal "healthy", JSON.parse(File.read(File.join(@root, "deployment", "supervisor", "state.json"))).dig("deployment", "phase")
  end

  # (1.0.4) the server dies right after the supervisor moved the link for
  # a manual rollback, before it recorded anything: the restarted server
  # completes the rollback (its content and pins stay with the release
  # the link now names) instead of putting the newer content back
  def test_a_server_killed_mid_rollback_completes_it_on_restart
    pins = content_setup
    start_supervisor({ "game" => { "content_packs" => %w[example alpha] } }, env: { "YAMIMUD_TEST_CRASH_AT" => "rollback:activated" })
    baseline = until_true(30) { layout.current_release_id }
    alice = login(first: true)
    deploy_content(alice, "c6", PACK.("alpha", "new"))
    until_true(60, "healthy") { history.first&.dig("state") == "healthy" && lkg&.dig("completed_at") }
    alice.cmd("alphaver", "alpha new")
    pid = server_pid
    alice.send_line("update rollback")
    until_true(60, "restart") { (p = server_pid) && p != pid }
    wait_for_port
    until_true(30, "rollback finished") { history.first&.dig("category") == "rollback" }
    h = history.first
    assert_equal "rolled_back", h["state"], h["steps"].map { |x| x["detail"] }.join("\n")
    assert_match(/interrupted after the link moved, completed at start/, h["steps"].last["detail"])
    assert_equal baseline, layout.current_release_id
    assert_equal PACK.("alpha", "old"), File.read(File.join(@root, "content", "alpha", "pack.rb")), "the baseline's content, with the baseline"
    lock = JSON.parse(File.read(pins_path))
    assert_equal JSON.parse(pins).dig("packs", "alpha", "sha256"), lock.dig("packs", "alpha", "sha256"), "the baseline's pin"
    login.cmd("alphaver", "alpha old")
    assert_match(/faults\] crashing at rollback:activated/, sup_log)
    refute_match(/INTERVENTION/, sup_log)
    assert_nil YamiMUD::Deployment::ContentState.read(layout)
  end

  def test_the_supervisor_killed_mid_migration_resumes_it
    start_supervisor({}, env: { "YAMIMUD_TEST_CRASH_AT" => "migration:migrating" })
    until_true(30, "baseline") { layout.current_release_id }
    alice = login(first: true)
    cur = YamiMUD::Migrator::CURRENT
    mig = ->(s) { s.sub("CURRENT = #{cur}", "CURRENT = #{cur + 1}").sub("    MIGRATIONS = {\n", "    MIGRATIONS = {\n      #{cur} => ->(_store, _tx, _meta) {},\n") }
    stage_and_validate(alice, "v1.1.0", build_release(File.join(@root, "src3"), version: "1.1.0", edit: { "lib/yamimud/storage/migrator.rb" => mig }))
    alice.send_line("update apply v1.1.0 --approve-migration")
    st = supervisor_exit(120)
    assert st.signaled?, "the supervisor was killed (SIGKILL) right after recording 'migrating'"
    assert_equal "migrating", YamiMUD::Deployment::Migration.current(layout)["state"]
    # nothing may start the server meanwhile
    out = `#{RbConfig.ruby} #{File.join(layout.current_release_path, 'bin', 'yamimud')} --config #{@cfg_path} --root #{@root} 2>&1`
    assert_equal YamiMUD::Deployment::Recovery::EXIT_BLOCKED, $?.exitstatus, out
    assert_match(/migration .* is in progress \(migrating\)/, out)
    start_supervisor({}, wait: false)
    until_true(120, "resumed") { sup_log.include?("resuming from migrating") }
    wait_for_port
    m = until_true(60, "completed") { YamiMUD::Deployment::Migration.current(layout).then { |d| d && d["state"] == "completed" && d } }
    assert_equal cur + 1, JSON.parse(File.read(File.join(@root, "shared", "data", "meta.json")))["schema"]
    assert_equal %w[pending preparing quiescing backing_up activating migrating validating starting verifying completed],
                 m["history"].map { |h| h["state"] }, "each state once: the migration resumed where it was cut off"
    assert_match(/migration .* to v1\.1\.0: resuming from migrating/, sup_log)
    login.cmd("update status", /version\s+1\.1\.0/)
  end
end
