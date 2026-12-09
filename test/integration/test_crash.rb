# frozen_string_literal: true

require_relative "support"
require "rbconfig"
require "timeout"

# Crash recovery and stress, against the real launcher in a child process:
# SIGKILL during concurrent item activity, torn journals, and many players
# at once. Afterwards every item must exist exactly once on disk.
class TestCrash < Minitest::Test
  BIN = File.join(YamiMUD::ROOT, "bin", "yamimud")
  TOKENS = 30

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @port = free_port
    @config = File.join(@root, "yamimud.yml")
    File.write(@config, YAML.dump(
                          "network" => { "host" => "127.0.0.1", "port" => @port, "linkdead_timeout" => 600, "max_per_host" => 200,
                                         "commands_per_second" => 50, "command_burst" => 50 },
                          "storage" => { "fsync" => true, "snapshot_delay" => 0.05, "autosave_interval" => 2 },
                          "security" => { "scrypt_n" => 1024, "min_password_length" => 6, "dev_first_account_owner" => true,
                                          "connections_per_minute" => 10_000, "hash_workers" => 2 },
                          "game" => { "content_packs" => ["example"], "start_room" => "sanctum:hall" },
                          "logging" => { "file" => "server.log", "stdout" => false },
                          "server" => { "pulse" => 0.02 }
                        ))
    @clients = []
    start_server
  end

  include SwallowedErrors::Checks

  def teardown
    @clients.each(&:close)
    stop_server
    collect_server_incidents(File.join(@root, "server.log"))
    super
  end

  def free_port
    s = TCPServer.new("127.0.0.1", 0)
    s.addr[1].tap { s.close }
  end

  def start_server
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

  def stop_server(signal = "TERM")
    return unless @pid

    Process.kill(signal, @pid)
    Timeout.timeout(15) { Process.wait(@pid) }
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  rescue Timeout::Error
    Process.kill("KILL", @pid)
    Process.wait(@pid)
  ensure
    @pid = nil
  end

  def connect
    c = TestClient.new(@port)
    @clients << c
    c
  end

  def create(account, char)
    c = connect
    c.expect("Account name:")
    c.cmd(account, "(y/n)")
    c.cmd("y", "Choose")
    c.cmd("secret123", "Repeat")
    c.cmd("secret123", "Choice:")
    c.cmd("new", "Character name:")
    c.cmd(char, "> ")
    c
  end

  def login(account, char)
    c = connect
    c.expect("Account name:")
    c.cmd(account, "Password:")
    c.cmd("secret123", "Choice:")
    c.cmd(char, "> ")
    c
  end

  # Every token id found in the data files (players + area states).
  def tokens_on_disk
    collect = ->(list) { Array(list).flat_map { |i| [i] + collect.(i["contents"]) } }
    Dir.glob(File.join(@root, "data", "{players,world/state}", "*.json")).flat_map do |f|
      doc = JSON.parse(File.read(f))
      items = if doc["contents"]
                collect.(doc["contents"])
              else
                doc["rooms"].to_h.values.flat_map do |entry|
                  entry = { "items" => entry } if entry.is_a?(Array)
                  collect.(entry["items"]) + Array(entry["npcs"]).flat_map { |n| collect.(n["contents"]) }
                end
              end
      items.select { |i| i["proto_id"] == "sanctum:token" }.map { |i| i["id"] }
    end
  end

  def shuffle_tokens(players, seconds)
    names = %w[aria bram cora dain]
    deadline = Time.now + seconds
    players.each_with_index.map do |c, i|
      Thread.new do
        rng = Random.new(i + seconds.to_i)
        while Time.now < deadline
          begin
            c.send_line(["get token", "drop token", "give token to #{names.sample(random: rng)}", "get all.token",
                         "drop all.token"].sample(random: rng))
          rescue IOError, SystemCallError
            break
          end
          sleep 0.005
        end
      end
    end
  end

  def test_sigkill_during_item_activity_never_duplicates_or_loses_items
    owner = create("Alice", "Aria")
    owner.cmd("pcreate item token a token", "created")
    TOKENS.times { owner.cmd("spawn token", "You create a token.") }
    owner.cmd("drop all.token", "You drop")
    others = [create("Bobby", "Bram"), create("Carol", "Cora"), create("Daniel", "Dain")]
    players = [owner] + others
    owner.cmd("saveall", "Saved")
    assert_equal TOKENS, tokens_on_disk.size

    3.times do |round|
      threads = shuffle_tokens(players, 1.5 + (round * 0.37))
      sleep 0.6 + (round * 0.2)
      Process.kill("KILL", @pid) # mid-activity, mid-write, no warning
      Process.wait(@pid)
      @pid = nil
      threads.each(&:join)
      @clients.each(&:close)
      @clients.clear

      start_server
      ids = tokens_on_disk
      assert_equal TOKENS, ids.size, "round #{round}: every token exactly once on disk (#{ids.size})"
      assert_equal TOKENS, ids.uniq.size, "round #{round}: no duplicated ids"
      log = File.read(File.join(@root, "server.log"))
      assert_includes log, "unclean shutdown detected"

      players = [login("Alice", "Aria"), login("Bobby", "Bram"), login("Carol", "Cora"), login("Daniel", "Dain")]
      players.first.cmd("integrity", "World integrity OK")
    end
    refute_match(/duplicate .* suppressed/, File.read(File.join(@root, "server.log")),
                 "snapshots were consistent, so no duplicate ever had to be suppressed")
  end

  def test_torn_journal_after_kill_is_recovered
    owner = create("Alice", "Aria")
    owner.cmd("pcreate item token a token", "created")
    owner.cmd("spawn token", "You create")
    owner.cmd("saveall", "Saved")
    Process.kill("KILL", @pid)
    Process.wait(@pid)
    @pid = nil
    File.open(File.join(@root, "data", "journal", "wal.jsonl"), "a") { |f| f.write("1234abcd\t{\"op\":\"begin\",\"tx\":\"x\"") }
    start_server
    login("Alice", "Aria").cmd("i", "a token")
    assert_includes File.read(File.join(@root, "server.log")), "torn final record"
  end

  def test_many_concurrent_players_keep_latency_low
    owner = create("Alice", "Aria")
    n = 30
    threads = Array.new(n) do |i|
      Thread.new do
        name = "Plr" + ("a".ord + (i / 26)).chr + ("a".ord + (i % 26)).chr
        c = TestClient.new(@port)
        @clients << c
        c.expect("Account name:")
        c.cmd("Load#{name}", "(y/n)")
        c.cmd("y", "Choose")
        c.cmd("secret123", "Repeat")
        c.cmd("secret123", "Choice:", timeout: 30)
        c.cmd("new", "Character name:")
        c.cmd(name.capitalize, "> ", timeout: 30)
        20.times do |k|
          c.cmd(%w[look e w say\ hi who][k % 5], "> ", timeout: 30)
        end
        # Commands of one session run in order: once this echo arrives, all
        # of this client's earlier commands have been processed.
        c.cmd("say done-#{name}", "You say, 'done-#{name}'", timeout: 30)
      end
    end
    threads.each(&:join)
    snap = JSON.parse(owner.cmd("metrics json", /^\}\n/, timeout: 20).sub(/\A[^{]*/, ""))
    loop_ms = snap["latency_ms"]["loop.work_ms"]
    cpu_ms = snap["latency_ms"]["loop.cpu_ms"]
    assert_operator snap["counters"]["commands.executed"], :>=, n * 21
    assert_equal n + 1, snap["gauges"]["characters_online"]
    # Engine work per iteration (CPU time) must stay small. Wall-clock time
    # also includes waiting for a CPU core shared with the 30-client load
    # generator on the same host, so it only guards against real stalls (an
    # old-style autosave alone took ~150ms).
    assert_operator cpu_ms["p99"], :<, 50, "p99 loop CPU #{cpu_ms['p99']}ms"
    assert_operator loop_ms["p95"], :<, 150, "p95 loop iteration #{loop_ms['p95']}ms"
    errors = File.readlines(File.join(@root, "server.log")).grep(/ERROR|FATAL/)
    assert_empty errors
    File.write(File.join(YamiMUD::ROOT, "test", "last_stress_metrics.json"), JSON.pretty_generate(snap)) if ENV["YAMIMUD_SAVE_METRICS"]
  end
end
