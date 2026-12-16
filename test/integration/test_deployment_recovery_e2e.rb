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
