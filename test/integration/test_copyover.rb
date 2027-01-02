# frozen_string_literal: true

require_relative "webui_support"
require "rbconfig"
require "timeout"

# Copyover replaces the process with exec(), so these tests run the real
# launcher as a child process and talk to it over TCP.
class TestCopyover < Minitest::Test
  include SwallowedErrors::Checks
  BIN = File.join(YamiMUD::ROOT, "bin", "yamimud")

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @port = free_port
    @tls_port = free_port
    @web_port = free_port
    @log = File.join(@root, "server.log")
    cfg = {
      "network" => { "host" => "127.0.0.1", "port" => @port, "linkdead_timeout" => 60 },
      "tls" => { "enabled" => true, "host" => "127.0.0.1", "port" => @tls_port },
      "websocket" => { "enabled" => true, "host" => "127.0.0.1", "port" => @web_port },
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
    collect_server_incidents(@log)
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
    ads = ->(c) { c.gmcp.count { |p, _| p == "Core.Supports.Set" } } # (1.0.28: the server's list of its GMCP packages)
    assert_equal 1, ads.(alice)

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

    assert_equal 1, ads.(alice), "GMCP was agreed before the restart: not announced again"
    late = connect(mudlet: true)
    late.expect("Account name:")
    assert_equal "Core.Supports.Set", late.wait_for { late.gmcp.first }.first, "a new connection is told"
    waiting.send_raw([255, 253, 201].pack("C*"))        # offered before the restart, agreed after it
    waiting.wait_for { ads.(waiting) == 1 }

    waiting.cmd("Bobby", "Password:")                   # login state survived

    # The encrypted player is still connected and playing.
    carol.cmd("say still encrypted", "You say, 'still encrypted'")
    bob.expect("Cara says, 'still encrypted'")
    assert_match(/tls\s+true/, carol.cmd("client", /tls.*\n/))
    errors = File.readlines(@log).grep(/ERROR|FATAL/)
    assert_empty errors, "no errors logged during the hot reboot"
  end

  # (1.0.34) The hash workers of the new process started with the players'
  # sockets open in them: `quit` closed the server's copy and the client
  # stayed connected to a game that had said goodbye.
  # The web client stays connected through a hot reboot, is told of its
  # character anew once, and is given a key that works afterwards.
  def test_a_web_client_goes_on_through_a_hot_reboot
    c = WebTestClient.new(@web_port)
    @clients << c
    c.create("Webby", "Webby")
    c.cmd("east", "Walled Garden")
    old = c.last("Yami.UI.Resume")["key"]
    from = c.mark
    c.line("copyover")
    c.message("Yami.UI.Character", since: from, timeout: 30)
    c.message("Yami.UI.Room", since: from, timeout: 10)
    c.settle(0.5)
    assert_equal 1, c.events.drop(from).count { |_, n, _| n == "Yami.UI.Character" }
    assert_equal "Walled Garden", c.last("Yami.UI.Here")["room"]
    key = c.last("Yami.UI.Resume")["key"]
    refute_equal old, key
    from = c.mark
    c.cmd("say still here", "You say, 'still here'")
    assert_equal 1, c.events.drop(from).count { |k, n, d| k == :gmcp && n == "Comm.Channel.Text" && d["channel"] == "say" }
    c.drop!
    sleep 0.3
    back = WebTestClient.new(@web_port, hello: { "resume" => key })
    @clients << back
    assert_equal true, back.message("Yami.UI.Resumed")["ok"]
    assert_equal "Walled Garden", back.message("Yami.UI.Here")["room"]
  end

  def test_quit_disconnects_after_a_hot_reboot
    alice = create("Alice", "Aria")
    bob = create("Bobby", "Brom")
    carol = create("Carol", "Cara", port: @tls_port, tls: true)
    2.times do
      alice.send_line("copyover")
      [alice, bob, carol].each { |c| c.expect("Hot reboot complete.", timeout: 20) }
    end
    if File.directory?("/proc/#{@pid}/fd")
      workers = []
      Timeout.timeout(10) { sleep 0.05 until (workers = hash_workers).size == 2 } # (they name themselves once ready)
      workers.each do |p|
        held = Dir["/proc/#{p}/fd/*"].reject { |f| File.basename(f).to_i < 3 }.filter_map { |f| File.readlink(f) rescue nil }.grep(/\Asocket:/)
        assert_empty held, "a hash worker holds no socket"
      end
    end
    [bob, carol, alice].each do |c|
      c.send_line("quit")
      c.expect("Goodbye!")
      assert c.closed_by_server?, "quit ends the connection"
    end
  end

  def hash_workers
    Dir["/proc/[0-9]*/stat"].filter_map do |f|
      next unless File.read(f)[/\) \S (\d+)/, 1].to_i == @pid

      pid = f[/\d+/].to_i
      pid if File.read("/proc/#{pid}/cmdline").start_with?("yamimud-hash-worker")
    rescue SystemCallError
      nil # (gone since)
    end
  end

  # (1.3.0) A timer that is running when the server starts again goes on with
  # what was left, and does once what it was to do; a trigger's limit and a
  # pass still hold.
  def test_timers_and_triggers_go_on_through_a_hot_reboot
    alice = create("Alice", "Aria")
    alice.cmd("trigger create bell after_enter room:sanctum:garden", "Trigger bell is made")
    alice.cmd("trigger add bell message A bell rings.", "complete")
    alice.cmd("trigger set bell limit 1", "limit = 1")
    alice.cmd("trigger set bell per actor", "per = actor")
    alice.cmd("timer create fuse after 9 room:sanctum:hall", "Timer fuse is made")
    alice.cmd("timer set fuse start manual", "manual")
    alice.cmd("timer add fuse message The fuse burns out.", "complete")
    alice.cmd("timer create drip every 5 room:sanctum:hall", "Timer drip is made")
    alice.cmd("timer add drip message Drip.", "complete")
    alice.cmd("e", "A bell rings.")
    alice.cmd("w", "Hall of Arrival")
    from = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    alice.cmd("timer start fuse", /start/i)
    alice.send_line("copyover")
    alice.expect("Hot reboot complete.", timeout: 30)
    said = ->(text) { alice.log.gsub("\r", "").scan(/^(?:<[^>\n]*>)?[> ]*#{Regexp.escape(text)}/).size } # (not in the answers to commands)
    alice.expect("The fuse burns out.", timeout: 30)
    took = Process.clock_gettime(Process::CLOCK_MONOTONIC) - from
    assert_operator took, :>=, 8, "not before its time, and not from the beginning"
    assert_operator took, :<=, 16
    alice.cmd("e", "Walled Garden")
    alice.cmd("timer show fuse", /fuse/)
    sleep 1
    assert_equal 1, said.("The fuse burns out."), "once"
    assert_equal 1, said.("A bell rings."), "its limit still holds"
    alice.cmd("w", "Hall of Arrival")
    n = said.("Drip.")
    sleep 11
    alice.cmd("timer show drip", /on         room:sanctum:hall/) # (and reads what has come)
    assert_includes (1..3), said.("Drip.") - n, "one clock, not two"
    assert_empty File.readlines(@log).grep(/ERROR|FATAL/)
  end

  def test_failed_preflight_keeps_server_running
    alice = create("Alice", "Aria")
    File.open(File.join(@root, "content", "example", "pack.rb"), "a") { |f| f.puts "this is not ruby do" }
    alice.cmd("copyover", "Copyover aborted")
    alice.cmd("say alive", "You say, 'alive'")
    assert_nil Process.waitpid(@pid, Process::WNOHANG)
  end

  # What survives exec() is what the kernel carries: open descriptors,
  # threads, child processes, files on disk. Repeated copyovers with
  # players connected (plain, Mudlet-like with MCCP, TLS through the front
  # process) must not accumulate any of it.
  def test_repeated_copyovers_accumulate_nothing
    alice = create("Alice", "Aria", mudlet: true)
    bob = create("Bobby", "Brom")
    carol = create("Carol", "Cara", port: @tls_port, tls: true)
    samples = []
    6.times do |n|
      alice.send_line("copyover")
      [alice, bob, carol].each { |c| c.expect("Hot reboot complete.", timeout: 20) }
      alice.cmd("say round #{n}", "You say, 'round #{n}'") # the game is up and answering
      carol.expect("Aria says, 'round #{n}'")
      samples << process_sample(@pid)
      warn "COPYOVER #{n}: " + samples.last[:kid_names].inspect if ENV["COPYOVER_DEBUG"]
    end
    first = samples[1] # (the first copyover can settle things, e.g. the TLS front process starting its own state)
    samples.drop(2).each_with_index do |s, i|
      assert_equal first[:fds], s[:fds], "open descriptors after copyover #{i + 3}: #{s[:fd_kinds]} vs #{first[:fd_kinds]}"
      assert_equal first[:threads], s[:threads], "threads after copyover #{i + 3}"
      assert_equal first[:children], s[:children], "child processes after copyover #{i + 3}"
      assert_equal first[:front_fds], s[:front_fds], "TLS front process descriptors after copyover #{i + 3}"
      assert_equal first[:data_files], s[:data_files], "files in data/ after copyover #{i + 3}"
    end
    growth = samples.last[:rss_kb] - first[:rss_kb]
    assert_operator growth, :<, 20_000, "memory after 6 copyovers: #{samples.map { |x| x[:rss_kb] / 1024 }.inspect} MB"
    assert_empty File.readlines(@log).grep(/ERROR|FATAL/)
  end

  def process_sample(pid)
    fds = Dir.children("/proc/#{pid}/fd")
    kinds = fds.map { |fd| File.readlink("/proc/#{pid}/fd/#{fd}").sub(/\[\d+\]/, "").sub(/:\d+/, "") rescue "?" }.tally
    kids = Dir.glob("/proc/#{pid}/task/*/children").flat_map { |f| File.read(f).split }.map(&:to_i)
    front = kids.first
    {
      fds: fds.size, fd_kinds: kinds,
      threads: Dir.children("/proc/#{pid}/task").size,
      children: kids.size,
      kid_names: kids.map { |k| [k, (File.read("/proc/#{k}/cmdline").tr("\0", " ").strip[0, 80] rescue "gone"), (File.read("/proc/#{k}/stat").split[2] rescue "?")] },
      front_fds: front ? (Dir.children("/proc/#{front}/fd").size rescue -1) : 0,
      rss_kb: File.read("/proc/#{pid}/status")[/VmRSS:\s+(\d+)/, 1].to_i,
      data_files: Dir.glob(File.join(@root, "data", "**", "*")).count { |f| File.file?(f) }
    }
  end
end
