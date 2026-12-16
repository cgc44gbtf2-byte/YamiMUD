# frozen_string_literal: true

require_relative "support"
require_relative "../deployment_support"
require "rbconfig"
require "timeout"

# Deployments end to end with the real launcher and the real supervisor
# (docs/DEPLOYMENT.md): every server, worker, candidate check, copyover,
# crash, rollback and migration here is a real process.
class TestDeploymentSupervisor < Minitest::Test
  include DeploymentSupport
  include SwallowedErrors::Checks

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @port = free_port
    @clients = []
    @sup = nil
  end

  def teardown
    @clients.each(&:close)
    stop_supervisor
    log = File.join(@root, "shared", "logs", "yamimud.log")
    unless passed?
      warn "--- supervisor log ---\n#{File.read(@sup_log) rescue ''}" # rubocop:disable Style/RescueModifier
      warn "--- server errors ---\n#{File.readlines(log).grep(/ERROR|incident|WARN/).last(40).join rescue ''}" # rubocop:disable Style/RescueModifier
    end
    super
  end

  def config_file(extra = {})
    cfg = deployment_config(@root, YamiMUD::Config.deep_merge({
      "network" => { "host" => "127.0.0.1", "port" => @port, "linkdead_timeout" => 120 },
      "logging" => { "enabled" => true, "level" => "info" },
      "server" => { "pulse" => 0.02 },
      "security" => { "pbkdf2_iterations" => 1000, "scrypt_n" => 1024, "min_password_length" => 6,
                      "dev_first_account_owner" => true, "connections_per_minute" => 1000 },
      "deployment" => { "register_baseline" => true, "health_check_timeout" => 2, "heartbeat_timeout" => 15,
                        "boot_timeout" => 60, "maintenance_countdown" => 1 }
    }, extra))
    FileUtils.mkdir_p(File.join(@root, "shared", "config"))
    path = File.join(@root, "shared", "config", "yamimud.yml")
    File.write(path, YAML.dump(cfg))
    path
  end

  def start_supervisor(extra = {})
    @cfg_path = config_file(extra)
    @sup_log = File.join(@root, "supervisor.log")
    @sup = Process.spawn(RbConfig.ruby, File.join(YamiMUD::ROOT, "bin", "yamimud-supervisor"), "--config", @cfg_path, "--root", @root,
                         out: @sup_log, err: @sup_log, pgroup: true)
    wait_for_port
  end

  def stop_supervisor
    return unless @sup

    Process.kill("TERM", @sup)
    Timeout.timeout(20) { Process.wait(@sup) }
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  rescue Timeout::Error
    Process.kill("KILL", -@sup) rescue nil # rubocop:disable Style/RescueModifier
    Process.wait(@sup) rescue nil # rubocop:disable Style/RescueModifier
  ensure
    @sup = nil
  end

  def free_port
    s = TCPServer.new("127.0.0.1", 0)
    s.addr[1].tap { s.close }
  end

  def wait_for_port(timeout = 90)
    deadline = Time.now + timeout
    begin
      TCPSocket.new("127.0.0.1", @port).close
    rescue Errno::ECONNREFUSED
      flunk "server did not start: #{File.read(@sup_log) rescue ''}" if Time.now > deadline # rubocop:disable Style/RescueModifier
      sleep 0.2
      retry
    end
  end

  def login(first: false)
    c = TestClient.new(@port)
    @clients << c
    c.expect("Account name:", timeout: 10)
    if first
      c.cmd("Alice", "(y/n)")
      c.cmd("y", "Choose")
      c.cmd("secret123", "Repeat")
      c.cmd("secret123", "Choice:")
      c.cmd("new", "Character name:")
      c.cmd("Aria", "> ")
    else
      c.cmd("Alice", "Password")
      c.cmd("secret123", "Choice:")
      c.cmd("1", "> ")
    end
    c
  end

  def layout = YamiMUD::Deployment::Layout.new(YamiMUD::Config.load(@cfg_path, root: @root))
  def lkg = JSON.parse(File.read(layout.last_known_good_path)) rescue nil # rubocop:disable Style/RescueModifier
  def history = YamiMUD::Deployment::Journal.new(layout).history(limit: 5)

  def until_true(timeout = 60, what = "condition")
    deadline = Time.now + timeout
    until (v = yield)
      flunk "timed out waiting for #{what}\n#{File.read(@sup_log) rescue ''}" if Time.now > deadline # rubocop:disable Style/RescueModifier
      sleep 0.2
    end
    v
  end

  # Stages and validates a release through the in-game commands (background
  # workers), as an administrator would.
  def stage_and_validate(alice, id, src)
    File.binwrite(File.join(layout.inbox_dir, "#{id}.tar.gz"), tar_dir(src))
    alice.cmd("update fetch #{id} --local #{id}.tar.gz", "started in the background")
    alice.expect(/\[update\] Staged release #{Regexp.escape(id)}/, timeout: 120)
    alice.cmd("update validate #{id}", "started in the background")
    alice.expect(/\[update\] Validation of #{Regexp.escape(id)}: PASSED/, timeout: 240)
  end

  def test_landlocked_server_deploys_through_the_supervisor_with_copyover
    skip "Landlock is not available on this kernel" unless YamiMUD::Security::Landlock.available?

    start_supervisor("security" => { "landlock" => "on" })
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
    until_true(120, "migration") { File.read(@sup_log).include?("migration with v1.1.0 done and the data checked") }
    wait_for_port
    data_schema = JSON.parse(File.read(File.join(@root, "shared", "data", "meta.json")))["schema"]
    assert_equal cur + 1, data_schema
    assert_equal "v1.1.0", layout.current_release_id
    good = until_true(60, "verified") { lkg && lkg["release_id"] == "v1.1.0" && lkg }
    assert_equal cur + 1, good["schema"]
    back = login
    back.cmd("update status", /version\s+1\.1\.0 \(data schema #{cur + 1}\)/)
    assert_equal "healthy", until_true(20) { history.find { |h| h["category"] == "migration" }&.dig("state") }
    assert(Dir.children(File.join(@root, "shared", "backups")).any? { |b| b.include?("pre-deploy") }, "a verified backup was taken first")
  end
end
