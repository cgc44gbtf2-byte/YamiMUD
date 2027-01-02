# frozen_string_literal: true

require_relative "support"
require_relative "../bundled_support"
require "rbconfig"
require "timeout"

# Eight players at once (1.1.0) against the real launcher with all 24
# bundled packs and round-based combat: six over Telnet, two over TLS. They
# are made at the same moment, talk, form a party, fight a boss together,
# race for one item, live through a hot reboot in the middle of a fight,
# quit and come back.
class TestMultiplayer < Minitest::Test
  include BundledSupport
  include SwallowedErrors::Checks

  NAMES = %w[Aria Brom Cara Dorn Esme Finn Gwen Hale].freeze

  def setup
    full_setup
    own_pack!(BundledSupport::TEST_PACK + "party_policy max_size: 8, invite_rate: 20\n")
    @port, @tls = Array.new(2) { TCPServer.new("127.0.0.1", 0).then { |s| s.addr[1].tap { s.close } } }
    @log = File.join(@root, "server.log")
    cfg = {
      "network" => { "host" => "127.0.0.1", "port" => @port, "linkdead_timeout" => 60, "commands_per_second" => 50, "command_burst" => 100 },
      "tls" => { "enabled" => true, "host" => "127.0.0.1", "port" => @tls },
      "storage" => { "fsync" => false },
      "security" => { "scrypt_n" => 1024, "min_password_length" => 6, "dev_first_account_owner" => true, "connections_per_minute" => 1000 },
      "game" => { "content_packs" => ALL_PACKS + %w[bundledtest], "start_room" => "arena:yard", "strict_content" => true },
      "combat" => { "mode" => "rounds", "round_seconds" => 1 },
      "logging" => { "file" => "server.log", "stdout" => false }, "server" => { "pulse" => 0.02 }
    }
    @config = File.join(@root, "yamimud.yml")
    File.write(@config, YAML.dump(cfg))
    @out = File.join(@root, "stdout.log")
    @pid = Process.spawn(RbConfig.ruby, File.join(YamiMUD::ROOT, "bin", "yamimud"), "--config", @config, "--root", @root, out: @out, err: @out)
    Timeout.timeout(40) do
      TCPSocket.new("127.0.0.1", @port).close
    rescue Errno::ECONNREFUSED
      sleep 0.1
      retry
    end
    @cl = {}
  end

  def teardown
    @cl.each_value(&:close)
    if @pid
      Process.kill("TERM", @pid)
      Timeout.timeout(20) { Process.wait(@pid) }
    end
    collect_server_incidents(@log)
    super
  rescue Timeout::Error
    Process.kill("KILL", @pid)
    Process.wait(@pid)
    raise "the server didn't stop"
  end

  def join(name, first:)
    tls = %w[Gwen Hale].include?(name)
    c = TestClient.new(tls ? @tls : @port, tls: tls)
    c.expect("Account name:", timeout: 20)
    if first
      c.cmd("acct#{name.downcase}", "(y/n)", timeout: 20)
      c.cmd("y", "Choose", timeout: 20)
      c.cmd("secret123", "Repeat", timeout: 20)
      c.cmd("secret123", "Choice:", timeout: 20)
      c.cmd("new", "Character name:", timeout: 20)
      c.cmd(name, "> ", timeout: 20)
    else
      c.cmd("acct#{name.downcase}", "Password:", timeout: 20)
      c.cmd("secret123", "Choice:", timeout: 20)
      c.cmd("1", "> ", timeout: 20)
    end
    c.drain(0.5)
    c
  end

  # The same for everyone at the same moment.
  def everyone(names = @cl.keys, &block) = names.map { |n| Thread.new { block.call(n, @cl[n]) } }.map(&:value)

  def test_eight_players
    @cl["Aria"] = join("Aria", first: true) # (the owner's account)
    others = NAMES.drop(1)
    others.zip(others.map { |n| Thread.new { join(n, first: true) } }).each { |n, t| @cl[n] = t.value }
    everyone { |_, c| c.cmd("introduce self", /./, timeout: 10) }
    sleep 1
    everyone { |_, c| c.drain(0.3) }

    # everyone hears everyone, once
    everyone { |n, c| c.send_line("say here is #{n}") }
    heard = everyone { |_, c| c.drain(2) }
    heard.each_with_index { |t, i| NAMES.each { |n| assert_equal 1, t.scan("here is #{n}").size, "#{NAMES[i]} heard #{n}" } }

    # a party of eight
    lead = @cl["Aria"]
    others.each { |n| lead.cmd("party invite #{n}", /to the party/, timeout: 10) }
    sleep 1
    everyone(others) { |_, c| c.cmd("party accept", /join/i, timeout: 10) }
    everyone { |_, c| c.drain(0.3) }
    status = lead.cmd("party", /Hale/, timeout: 10) + lead.drain(0.5)
    NAMES.each { |n| assert_includes status, n }

    # one sword, eight hands
    lead.cmd("spawn armory:steel_sword", /sword/i, timeout: 10)
    lead.cmd("drop sword", /drop/i, timeout: 10)
    everyone { |_, c| c.drain(0.3) }
    got = everyone { |_, c| c.send_line("get sword") && c.drain(1.5) }
    assert_equal 1, got.count { |t| t.match?(/You (get|pick up)/) }, got.inspect

    # a fight, in rounds, with a hot reboot in the middle
    lead.cmd("spawn bundledtest:grimjaw", /Grimjaw/, timeout: 10)
    everyone { |_, c| c.send_line("attack grimjaw") }
    fight = everyone { |_, c| c.drain(5) }
    fight.each_with_index { |t, i| assert_match(/ROUND \d+/, t, "#{NAMES[i]} fights in rounds") }
    lead.send_line("copyover")
    everyone { |_, c| c.expect("Hot reboot complete.", timeout: 60) }
    assert_nil Process.waitpid(@pid, Process::WNOHANG), "the same process goes on"
    everyone { |_, c| c.drain(0.5) }
    everyone { |n, c| c.send_line("say still #{n}") }
    heard = everyone { |_, c| c.drain(2.5) }
    heard.each_with_index { |t, i| NAMES.each { |n| assert_includes t, "still #{n}", "#{NAMES[i]} after the reboot" } }
    status = lead.cmd("party", /Hale/, timeout: 10) + lead.drain(0.5)
    NAMES.each { |n| assert_includes status, n, "still one party" }

    # out and in again
    everyone { |_, c| c.send_line("flee") && c.drain(1) }
    lead.cmd("goto sanctum:hall", /Hall of Arrival/, timeout: 10)
    lead.send_line("quit")
    assert lead.closed_by_server?(timeout: 10), "quit ends the connection after a hot reboot too"
    @cl["Aria"] = join("Aria", first: false)
    assert_match(/Hall of Arrival/, @cl["Aria"].cmd("look", /Hall of Arrival/, timeout: 10))
    who = @cl["Aria"].cmd("who", /Hale/, timeout: 10) + @cl["Aria"].drain(0.5)
    NAMES.each { |n| assert_includes who, n }
  end
end
