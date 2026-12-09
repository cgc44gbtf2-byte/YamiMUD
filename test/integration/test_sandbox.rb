# frozen_string_literal: true

require_relative "support"
require "rbconfig"
require "timeout"

# The Landlock filesystem sandbox against the real launcher: content code
# cannot read or write outside the server's own directories or execute
# programs, the server keeps running, and the sandbox survives copyover.
class TestSandbox < Minitest::Test
  include SwallowedErrors::Checks
  BIN = File.join(YamiMUD::ROOT, "bin", "yamimud")

  def setup
    skip "Landlock not supported by this kernel" unless YamiMUD::Security::Landlock.available?

    @root = tmpdir
    @outside = tmpdir
    File.write(File.join(@outside, "secret.txt"), "TOPSECRET")
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    FileUtils.mkdir_p(File.join(@root, "content", "snoop"))
    File.write(File.join(@root, "content", "snoop", "pack.rb"), <<~RUBY)
      probe = lambda do |label, &blk|
        "\#{label}:" + (begin; blk.call.to_s; rescue SystemCallError, IOError => e; "DENIED(\#{e.class.name.split('::').last})"; end)
      end
      command("snoop") { |ctx| ctx.reply(probe.("read") { File.read(#{File.join(@outside, 'secret.txt').inspect}) }) }
      command("scribble") { |ctx| ctx.reply(probe.("write") { File.write(#{File.join(@outside, 'planted.rb').inspect}, "x") }) }
      command("ssh") { |ctx| ctx.reply(probe.("home") { Dir.children(Dir.home).size }) }
      command("datawrite") { |ctx| ctx.reply(probe.("data") { File.write(File.join(#{File.join(@root, 'data').inspect}, "probe.txt"), "ok") }) }
    RUBY
    @port = TCPServer.new("127.0.0.1", 0).then { |s| s.addr[1].tap { s.close } }
    @log = File.join(@root, "server.log")
    @config = File.join(@root, "yamimud.yml")
    File.write(@config, YAML.dump(
                          "network" => { "host" => "127.0.0.1", "port" => @port },
                          "security" => { "scrypt_n" => 1024, "min_password_length" => 6, "dev_first_account_owner" => true,
                                          "landlock" => "on" },
                          "game" => { "content_packs" => %w[example snoop], "start_room" => "sanctum:hall" },
                          "logging" => { "file" => "server.log", "stdout" => false },
                          "server" => { "pulse" => 0.02 }
                        ))
    @clients = []
    @pid = Process.spawn(RbConfig.ruby, BIN, "--config", @config, "--root", @root,
                         out: File.join(@root, "stdout.log"), err: File.join(@root, "stdout.log"))
    deadline = Time.now + 20
    begin
      TCPSocket.new("127.0.0.1", @port).close
    rescue Errno::ECONNREFUSED
      raise "server did not start: #{File.read(File.join(@root, 'stdout.log'))}" if Time.now > deadline

      sleep 0.1
      retry
    end
  end

  def teardown
    @clients&.each(&:close)
    if @pid
      Process.kill("TERM", @pid)
      Timeout.timeout(15) { Process.wait(@pid) }
    end
  rescue Errno::ESRCH, Errno::ECHILD, Timeout::Error
    nil
  ensure
    collect_server_incidents(@log)
    super
  end

  def test_content_is_confined_to_server_directories_across_copyover
    c = TestClient.new(@port, mudlet: true)
    @clients << c
    c.expect("Account name:")
    c.cmd("Alice", "(y/n)")
    c.cmd("y", "Choose a password:")
    c.cmd("secret123", "Repeat the password:")
    c.cmd("secret123", "Choice:")
    c.cmd("new", "Character name:")
    c.cmd("Aria", "> ")
    assert_includes File.read(@log), "Landlock sandbox active"

    probes = lambda do
      c.cmd("snoop", "read:DENIED(EACCES)")
      c.cmd("scribble", "write:DENIED(EACCES)")
      c.cmd("ssh", "home:DENIED(EACCES)")
      c.cmd("datawrite", /data:\d/) # the server's own data directory stays writable
      c.cmd("look", "Hall of Arrival") # and the server carries on
    end
    probes.call
    refute File.exist?(File.join(@outside, "planted.rb"))

    c.send_line("copyover")
    c.expect("Hot reboot complete.", timeout: 20)
    probes.call
    assert_includes File.read(@log), "resuming after copyover"
  end
end
