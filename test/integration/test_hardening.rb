# frozen_string_literal: true

require_relative "support"

class TestHardening < Minitest::Test
  include IntegrationHelpers

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def teardown
    YamiMUD::Faults.clear!
    super
  end

  def example(extra = {})
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => ["example"], "start_room" => "sanctum:hall" } }, extra)
  end

  # -- save failure handling (milestone item 2) ------------------------------

  def test_quit_with_failing_disk_keeps_character_and_never_claims_success
    expect_swallowed(/logout save for Aria: .*disk full/, /saving Aria: .*disk full/)
    start_engine(@root, example)
    a = new_player("Alice", "Aria")
    a.cmd("e", "Walled Garden")
    a.cmd("get lantern", "You get a brass lantern.")
    YamiMUD::Faults.inject(:journal_append) { raise Errno::ENOSPC, "disk full" }
    a.send_line("quit")
    a.expect("could NOT be saved")
    refute_match(/Goodbye/, a.drain(0.2))
    assert @engine.world.character("Aria"), "still in the world"
    a.cmd("save", "Save FAILED")
    a.cmd("i", "a brass lantern")
    YamiMUD::Faults.clear!
    a.cmd("save", "Saved.")
    a.cmd("quit", "Goodbye! Your character has been saved.")
    wait_until { @engine.world.character("Aria").nil? }
    saved = JSON.parse(File.read(File.join(@root, "data", "players", "aria.json")))
    assert_equal ["a brass lantern"], saved["contents"].map { |i| i["name"] }
  end

  def test_linkdead_removal_retries_until_save_succeeds
    expect_swallowed(/saving Aria: YamiMUD::StorageError: injected/, /logout save for Aria: YamiMUD::StorageError: injected/)
    start_engine(@root, example("network" => { "linkdead_timeout" => 0.2 }))
    a = new_player("Alice", "Aria")
    YamiMUD::Faults.inject(:writer_job) { |label:| raise YamiMUD::StorageError, "injected" if label.include?("Aria") }
    a.raw.close
    sleep 1.0
    assert @engine.world.character("Aria"), "kept in world while saves fail"
    YamiMUD::Faults.clear!
    # Retry delays start at 5s; trigger the pending retry now.
    char = @engine.world.character("Aria")
    @engine.scheduler.cancel(char.linkdead_task)
    @engine.remove_character(char, "fades.")
    wait_until(5) { @engine.world.character("Aria").nil? }
  end

  # -- transactional reloads (item 4) ----------------------------------------

  def test_reload_rolls_back_when_registration_fails
    expect_swallowed(/reloading example: .*registration exploded\); previous version restored/)
    start_engine(@root, example)
    a = new_player("Alice", "Aria")
    File.open(File.join(@root, "content", "example", "pack.rb"), "a") { |f| f.puts 'command("fresh") { |c| c.reply("fresh") }' }
    YamiMUD::Faults.inject(:loader_apply, times: 1) { raise "registration exploded" }
    a.cmd("reload example", "previous version restored")
    a.cmd("ponder", "You ponder") # old version active
    a.cmd("fresh", "Huh?")
    assert @engine.content.get(:behavior, :greeter)
    a.cmd("reload example", "reloaded")
    a.cmd("fresh", "fresh")
  end

  def test_reload_validation_reports_every_problem
    expect_swallowed(/reloading example: .*failed validation/)
    start_engine(@root, example)
    a = new_player("Alice", "Aria")
    File.open(File.join(@root, "content", "example", "pack.rb"), "a") do |f|
      f.puts 'command("look") { |c| c.reply("x") }'
      f.puts 'command("bad name") { |c| c.reply("x") }'
      f.puts 'trait(:twin) { name "a" }'
      f.puts 'trait(:twin) { name "b" }'
    end
    out = a.cmd("reload example", /validation:(.*\n){4}/)
    assert_includes out, "already registered by core"
    assert_includes out, "invalid name"
    assert_includes out, "defined twice"
    a.cmd("ponder", "You ponder")
  end

  # -- bootstrap (item 3) -------------------------------------------------------

  def test_secure_owner_bootstrap
    start_engine(@root, example("security" => { "dev_first_account_owner" => false }))
    a = new_player("Alice", "Aria")
    a.cmd("who", /Aria\n/)
    a.cmd("shutdown", "Huh?")
    token = File.read(File.join(@root, "data", "bootstrap_token")).strip
    a.cmd("bootstrap wrongtoken", "Invalid or expired token.")
    a.cmd("bootstrap #{token}", "You are now the server owner.")
    a.cmd("who", "[owner]")
    refute File.exist?(File.join(@root, "data", "bootstrap_token"))
    b = new_player("Bobby", "Brom")
    b.cmd("bootstrap #{token}", "Invalid or expired token.")
    assert_includes File.read(File.join(@root, "log", "audit.log")), "BOOTSTRAP Alice claimed" if File.exist?(File.join(@root, "log", "audit.log"))
  end

  # -- authentication limits (item 8) -----------------------------------------

  def test_account_lockout_survives_reconnects
    start_engine(@root, example("security" => { "account_failure_limit" => 3 }))
    new_player("Alice", "Aria").cmd("quit", "Goodbye")
    3.times do
      c = client
      c.expect("Account name:")
      c.cmd("Alice", "Password:")
      c.cmd("wrong-pass", /Incorrect password|Too many/)
      c.close
    end
    c = client
    c.expect("Account name:")
    c.cmd("Alice", "Password:")
    c.send_line("secret123")
    c.expect("Too many failed login attempts")
    assert c.closed_by_server?
  end

  def test_plaintext_login_can_be_disabled
    start_engine(@root, example("security" => { "allow_plaintext_login" => false }, "tls" => { "enabled" => true, "port" => 0 }))
    plain = client
    plain.expect("Account name:")
    plain.send_line("Alice")
    plain.expect("only accepts logins over an encrypted connection (TLS port")
    secure = client(tls: true)
    secure.expect("Account name:")
    secure.cmd("Alice", "(y/n)")
  end

  # -- WebSocket ---------------------------------------------------------------

  def ws_overrides = example("websocket" => { "enabled" => true, "port" => 0, "allowed_origins" => ["https://ok.example"] },
                             "tls" => { "enabled" => true, "port" => 0 })

  def ws(**opts) = WSClient.new(@engine.server.port("websocket"), **opts)

  def test_websocket_gmcp_subprotocol_plays_with_telnet_players
    start_engine(@root, ws_overrides)
    w = ws(protocols: ["gmcp.mudstandards.org"])
    assert w.accepted?
    assert_equal "gmcp.mudstandards.org", w.headers["sec-websocket-protocol"]
    w.expect("Account name:")
    w.send_gmcp("Core.Hello", { "client" => "Test", "version" => "1" })
    w.cmd("Webby", "(y/n)")
    w.send_line("y")
    assert_equal({ "masked" => true }, w.gmcp_message("Yami.Input")[1], "password input masked")
    w.cmd("secret123", "Repeat")
    w.cmd("secret123", "Choice:")
    w.cmd("new", "Character name:")
    w.cmd("Weber", "Hall of Arrival")
    assert_equal "Hall of Arrival", w.gmcp_message("Room.Info")[1]["name"]
    t = new_player("Alice", "Aria")
    t.cmd("say hello web", "You say")
    w.expect("Aria says, 'hello web'")
    w.cmd("say hello telnet", "You say")
    t.expect("Weber says, 'hello telnet'")
    w.cmd("client", /transport\s+websocket\/gmcp.mudstandards.org/)
  end

  def test_websocket_telnet_subprotocol_negotiates_options
    start_engine(@root, ws_overrides)
    w = ws(protocols: ["telnet.mudstandards.org"])
    w.expect("Account name:")
    raw = w.frames.map { |_, p| p }.join.b
    assert_includes raw, [255, 251, 201].pack("C*"), "IAC WILL GMCP inside binary frames"
  end

  def test_websocket_plain_mode_wss_and_static_client
    start_engine(@root, ws_overrides.merge("websocket" => ws_overrides["websocket"].merge("tls" => true)))
    w = ws(tls: true)
    assert w.accepted?
    w.expect("Account name:")
    w.cmd("Plain", "(y/n)", opcode: 1)
    page = WSClient.new(@engine.server.port("websocket"), tls: true, upgrade: false)
    assert_equal 200, page.status
    # the page and the script it asks for, which speaks the subprotocol
    script = page.body[/src="(client\/client\.js[^"]*)"/, 1]
    assert script, "the page names its script"
    js = WSClient.new(@engine.server.port("websocket"), tls: true, upgrade: false, path: "/#{script}")
    assert_equal 200, js.status
    assert_includes js.body, "gmcp.mudstandards.org"
    bad = ws(tls: true, origin: "https://evil.example")
    assert_equal 403, bad.status
  end

  def test_websocket_protocol_violations_only_affect_that_client
    start_engine(@root, ws_overrides)
    a = new_player("Alice", "Aria")
    unmasked = ws
    unmasked.expect("Account name:")
    unmasked.send_frame(2, "look\n", mask: false)
    assert unmasked.closed?
    assert_equal 1002, unmasked.close_code
    huge = ws
    huge.expect("Account name:")
    huge.send_frame(2, "x" * 70_000)
    assert huge.closed?
    assert_equal 1009, huge.close_code
    junk = TCPSocket.new("127.0.0.1", @engine.server.port("websocket"))
    junk.write(Random.new(1).bytes(5000))
    a.cmd("say unaffected", "You say, 'unaffected'")
    junk.close
  end

  # -- malformed input & concurrency (item 10) ---------------------------------

  def test_fuzzed_telnet_input_from_many_clients
    start_engine(@root, example)
    a = new_player("Alice", "Aria")
    rng = Random.new(42)
    fuzzers = Array.new(8) { TCPSocket.new("127.0.0.1", @engine.server.port) }
    20.times do
      fuzzers.each do |f|
        f.write(rng.bytes(rng.rand(1..2000)) + [255, rng.rand(240..255), rng.rand(0..255)].pack("C*"))
      rescue SystemCallError, IOError
        nil
      end
      a.cmd("say ok", "You say, 'ok'")
    end
    fuzzers.each(&:close)
    assert_equal :running, @engine.state
    assert_empty @engine.world.integrity_report
  end

  def test_concurrent_item_activity_conserves_every_item
    start_engine(@root, example("storage" => { "snapshot_delay" => 0.05 }))
    owner = new_player("Alice", "Aria")
    owner.cmd("pcreate item token a token", "created")
    20.times { owner.cmd("spawn token", "You create a token.") }
    owner.cmd("drop all.token", "You drop")
    players = %w[Bram Cora Dain Evie Finn Gale].map.with_index { |n, i| new_player("Acct#{i}x", n) }
    deadline = Time.now + 3
    threads = players.each_with_index.map do |c, i|
      Thread.new do
        rng = Random.new(i)
        while Time.now < deadline
          case rng.rand(4)
          when 0 then c.send_line("get token")
          when 1 then c.send_line("drop token")
          when 2 then c.send_line("give token to #{players.sample(random: rng).equal?(c) ? 'aria' : %w[bram cora dain evie finn gale].sample(random: rng)}")
          else c.send_line("get all.token")
          end
          sleep 0.05
        end
      end
    end
    threads.each(&:join)
    players.each { |c| c.cmd("say done", "You say, 'done'", timeout: 30) }
    world = @engine.world
    tokens = world.each_entity.select { |e| e.is_a?(YamiMUD::Item) && e.proto_id == "sanctum:token" }
    assert_equal 20, tokens.size
    assert_equal 20, tokens.map(&:id).uniq.size
    assert_empty world.integrity_report
    metrics = @engine.metrics_snapshot
    assert_operator metrics["counters"]["snapshots.ok"].to_i, :>, 0
    # Every token is on disk exactly once after a clean shutdown.
    stop_engine
    ids = Dir.glob(File.join(@root, "data", "{players,world/state}", "*.json")).flat_map do |f|
      collect = ->(list) { Array(list).flat_map { |i| [i] + collect.(i["contents"]) } }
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
    assert_equal tokens.map(&:id).sort, ids.sort
  end

  def test_metrics_and_integrity_commands
    start_engine(@root, example)
    a = new_player("Alice", "Aria")
    a.cmd("look", "Hall")
    out = a.cmd("metrics", /Counters\n.*\n/)
    assert_match(/connections 1/, out)
    assert_match(/loop.work_ms\s+p50/, out)
    assert_match(/command_ms\s+p50/, out)
    a.cmd("integrity", "World integrity OK")
    json = JSON.parse(a.cmd("metrics json", /^\}\n/).sub(/\A[^{]*/, ""))
    assert json["gauges"].key?("memory_rss_kb")
  end
end
