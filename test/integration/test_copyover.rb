# frozen_string_literal: true

require_relative "support"
require "rbconfig"
require "timeout"

# Copyover replaces the process with exec(), so these tests run the real
# launcher as a child process and talk to it over TCP.
class TestCopyover < Minitest::Test
  BIN = File.join(YamiMUD::ROOT, "bin", "yamimud")

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @port = free_port
    @tls_port = free_port
    @log = File.join(@root, "server.log")
    cfg = {
      "network" => { "host" => "127.0.0.1", "port" => @port, "linkdead_timeout" => 60 },
      "tls" => { "enabled" => true, "host" => "127.0.0.1", "port" => @tls_port },
      "storage" => { "fsync" => false },
      "security" => { "pbkdf2_iterations" => 1000, "scrypt_n" => 1024, "min_password_length" => 6,
                      "dev_first_account_owner" => true, "connections_per_minute" => 1000 },
      "game" => { "content_packs" => ["example"], "start_room" => "sanctum:hall" },
      "logging" => { "file" => "server.log", "stdout" => false, "level" => "debug" },
      "server" => { "pulse" => 0.02 }
    }
    @config = File.join(@root, "yamimud.yml")
    File.write(@config, YAML.dump(cfg))
    @pid = Process.spawn(RbConfig.ruby, BIN, "--config", @config, "--root", @root,
                         out: File.join(@root, "stdout.log"), err: File.join(@root, "stdout.log"))
    wait_for_port(@port)
    @clients = []
  end

  def teardown
    @clients.each(&:close)
    if @pid
      begin
        Process.kill("TERM", @pid)
        Timeout.timeout(10) { Process.wait(@pid) }
      rescue Errno::ESRCH, Errno::ECHILD
        nil
      rescue Timeout::Error
        Process.kill("KILL", @pid)
        Process.wait(@pid)
      end
    end
    super
  end

  def free_port
    s = TCPServer.new("127.0.0.1", 0)
    port = s.addr[1]
    s.close
    port
  end

  def wait_for_port(port, timeout = 15)
    deadline = Time.now + timeout
    begin
      TCPSocket.new("127.0.0.1", port).close
    rescue Errno::ECONNREFUSED
      raise "server did not start: #{File.read(File.join(@root, 'stdout.log')) rescue ''}" if Time.now > deadline

      sleep 0.1
      retry
    end
  end

  def connect(port = @port, **opts)
    c = TestClient.new(port, **opts)
    @clients << c
    c
  end

  def create(account, char, port: @port, **opts)
    c = connect(port, **opts)
    c.expect("Account name:")
    c.cmd(account, "(y/n)")
    c.cmd("y", "Choose")
    c.cmd("secret123", "Repeat")
    c.cmd("secret123", "Choice:")
    c.cmd("new", "Character name:")
    c.cmd(char, "> ")
    c
  end

  def test_hot_reboot_keeps_players_connected
    alice = create("Alice", "Aria", mudlet: true)      # owner, Mudlet-like, MCCP on
    bob = create("Bobby", "Brom")                       # plain telnet
    carol = create("Carol", "Cara", port: @tls_port, tls: true)
    waiting = connect
    waiting.expect("Account name:")                     # not logged in yet

    alice.cmd("e", "Walled Garden")
    alice.cmd("get lantern", "You get a brass lantern.")
    compressed_before = alice.compressed_bytes
    room_infos_before = alice.gmcp.count { |p, _| p == "Room.Info" }

    # New code on disk is picked up by the copyover.
    File.open(File.join(@root, "content", "example", "pack.rb"), "a") do |f|
      f.puts 'command("newcmd") { |ctx| ctx.reply("new code works") }'
    end

    alice.send_line("copyover")
    alice.expect("Hot reboot complete.", timeout: 20)
    bob.expect("Hot reboot complete.", timeout: 20)
    carol.expect("Hot reboot complete.", timeout: 20) # TLS survives: the TLS front process kept the session

    assert_equal 1, Process.waitpid(@pid, Process::WNOHANG).nil? ? 1 : 0, "same process keeps running"
    assert_includes File.read(@log), "resuming after copyover from pid #{@pid}"

    alice.expect("Walled Garden")
    alice.cmd("newcmd", "new code works")
    alice.cmd("i", "a brass lantern")
    alice.cmd("w", "Hall of Arrival")
    alice.cmd("say still here", "You say, 'still here'")
    bob.expect("Aria says, 'still here'")
    bob.cmd("look", "Hall of Arrival")
    assert_operator alice.gmcp.count { |p, _| p == "Room.Info" }, :>, room_infos_before
    assert_operator alice.compressed_bytes, :>, compressed_before, "MCCP renegotiated after copyover"
    assert_match(/mudlet/i, alice.cmd("client", /  server .*\n.*\n/))

    waiting.cmd("Bobby", "Password:")                   # login state survived

    # The encrypted player is still connected and playing.
    carol.cmd("say still encrypted", "You say, 'still encrypted'")
    bob.expect("Cara says, 'still encrypted'")
    assert_match(/tls\s+true/, carol.cmd("client", /tls.*\n/))
    errors = File.readlines(@log).grep(/ERROR|FATAL/)
    assert_empty errors, "no errors logged during the hot reboot"
  end

  def test_failed_preflight_keeps_server_running
    alice = create("Alice", "Aria")
    File.open(File.join(@root, "content", "example", "pack.rb"), "a") { |f| f.puts "this is not ruby do" }
    alice.cmd("copyover", "Copyover aborted")
    alice.cmd("say alive", "You say, 'alive'")
    assert_nil Process.waitpid(@pid, Process::WNOHANG)
  end
end
