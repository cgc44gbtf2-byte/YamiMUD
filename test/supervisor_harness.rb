# frozen_string_literal: true

require "rbconfig"
require "timeout"
require "socket"

# Real-process deployment tests: the real bin/yamimud-supervisor starting
# the real launcher, clients over TCP, and helpers to read the deployment
# records (docs/DEPLOYMENT.md).
module SupervisorHarness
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
    # servers left without a supervisor (tests that kill it)
    Array(@extra_pids).each do |pid|
      Process.kill("KILL", pid)
    rescue Errno::ESRCH
      nil
    end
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

  def start_supervisor(extra = {}, wait: true, env: {})
    @cfg_path = config_file(extra)
    @sup_log = File.join(@root, "supervisor.log")
    @sup = Process.spawn(env, RbConfig.ruby, File.join(YamiMUD::ROOT, "bin", "yamimud-supervisor"), "--config", @cfg_path, "--root", @root,
                         out: [@sup_log, "a"], err: [@sup_log, "a"], pgroup: true)
    wait_for_port if wait
    @sup
  end

  # The supervisor's exit status (waits for it to stop by itself).
  def supervisor_exit(timeout = 120)
    Timeout.timeout(timeout) { Process.wait2(@sup).last }.tap { @sup = nil }
  end

  def sup_log = (File.read(@sup_log) rescue "") # rubocop:disable Style/RescueModifier
  def server_pid = (JSON.parse(File.read(layout.heartbeat_path))["pid"] rescue nil) # rubocop:disable Style/RescueModifier

  def stop_supervisor
    return unless @sup

    Process.kill("TERM", @sup)
    # (a server it adopted is not in its process group)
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

end
