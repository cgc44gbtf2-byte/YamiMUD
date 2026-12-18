# frozen_string_literal: true

require_relative "support"

# Regression tests for the 0.5.0 "remaining concerns" work.
class TestConcernsIntegration < Minitest::Test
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
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => ["example"], "start_room" => "sanctum:hall" },
                                 "storage" => { "fallback_dir" => File.join(@root, "fallback") } }, extra)
  end

  def player_file(name)
    path = File.join(@root, "data", "players", "#{name}.json")
    File.exist?(path) ? JSON.parse(File.read(path)) : {}
  end

  def fail_primary!
    YamiMUD::Faults.inject(:journal_append) { |path:| raise Errno::EIO, "primary disk" unless path.include?("fallback") }
  end

  # Primary storage fails, the fallback journal takes the commit: the player
  # is acknowledged at once (the change is durable), and the fallback is
  # replayed into primary storage when it recovers.
  def test_fallback_journal_keeps_acknowledgements_durable_and_drains
    start_engine(@root, example)
    a = new_player("Alice", "Aria")
    a.cmd("e", "Walled Garden")
    fail_primary!
    a.cmd("get lantern", "You get a brass lantern.")
    assert @engine.store.fallback_active?
    refute_match(/cannot save/, a.log)
    assert_empty Array(player_file("aria")["contents"]), "primary not written yet"
    assert_operator File.size(Dir[File.join(@root, "fallback", "u-*", "wal-fallback.jsonl")].first), :>, 0
    # Reads see the fallback overlay (read-your-writes).
    assert_equal ["a brass lantern"], @engine.store.read_json("players/aria.json")["contents"].map { |i| i["name"] }
    YamiMUD::Faults.clear!
    wait_until(10) { !@engine.store.fallback_active? }
    assert_equal ["a brass lantern"], player_file("aria")["contents"].map { |i| i["name"] }
    assert_equal 0, File.size(Dir[File.join(@root, "fallback", "u-*", "wal-fallback.jsonl")].first)
  end

  # The server goes down while only the fallback holds the change: it is
  # replayed into primary storage at the next boot.
  def test_fallback_journal_replays_at_boot
    start_engine(@root, example)
    a = new_player("Alice", "Aria")
    a.cmd("e", "Walled Garden")
    fail_primary!
    a.cmd("get lantern", "You get a brass lantern.")
    stop_engine # the shutdown save also goes to the fallback
    YamiMUD::Faults.clear!
    assert_empty Array(player_file("aria")["contents"])
    start_engine(@root, example)
    assert_equal ["a brass lantern"], player_file("aria")["contents"].map { |i| i["name"] }
    refute @engine.store.fallback_active?
  end

  # A slow commit holds only the player whose output reports the change.
  def test_slow_commit_does_not_delay_unrelated_players
    start_engine(@root, example)
    a = new_player("Alice", "Aria")
    b = new_player("Bob", "Bria")
    a.cmd("e", "Walled Garden")
    YamiMUD::Faults.inject(:writer_job) { |label:| sleep 1.0 if label.include?("commit") }
    t0 = Time.now
    a.send_line("get lantern")
    sleep 0.05
    b.cmd("say hello", "You say")
    b_delay = Time.now - t0
    a.expect("You get a brass lantern.", timeout: 5)
    a_delay = Time.now - t0
    assert_operator b_delay, :<, 0.6, "unrelated player waited for another player's commit"
    assert_operator a_delay, :>=, 0.9, "acting player must wait for durability"
  end

  # Pinned content: changed code is refused on reload and at boot until the
  # operator approves it with --pin-content.
  def test_pinned_content_refuses_unapproved_changes
    expect_swallowed(/reloading example: .*refusing to run unapproved code/, /loading content pack example: .*refusing to run unapproved code/)
    pack = File.join(@root, "content", "example", "pack.rb")
    cfg = build_config(@root, example)
    out = IO.popen([RbConfig.ruby, File.join(YamiMUD::ROOT, "bin", "yamimud"), "--root", @root,
                    "--config", write_cli_config, "--pin-content", "example"], err: %i[child out], &:read)
    assert_match(/pinned example: \h{64}/, out)
    assert File.exist?(YamiMUD::Content::Pinning.lock_path(cfg))
    start_engine(@root, example)
    a = new_player("Alice", "Aria")
    File.open(pack, "a") { |f| f.puts 'command("sneaky") { |ctx| ctx.reply("unapproved") }' }
    a.cmd("reload example", "has changed since it was pinned")
    a.drain(0.2)
    a.send_line("sneaky")
    refute_match(/unapproved/, a.drain(0.4))
    a.cmd("look", "Hall of Arrival") # previous version still running
    stop_engine
    # Boot also refuses (strict: content is mandatory -> boot fails).
    assert_raises(YamiMUD::ContentError) do
      YamiMUD::Engine.new(build_config(@root, example("game" => { "strict_content" => true }))).boot!
    end
    out = IO.popen([RbConfig.ruby, File.join(YamiMUD::ROOT, "bin", "yamimud"), "--root", @root,
                    "--config", write_cli_config, "--pin-content"], err: %i[child out], &:read)
    assert_match(/pinned example/, out)
    start_engine(@root, example)
    b = login("Alice", "Aria")
    b.cmd("sneaky", "unapproved") # approved now
  end

  def write_cli_config
    path = File.join(@root, "cli.yml")
    File.write(path, YAML.dump("game" => { "content_packs" => ["example"] }, "logging" => { "stdout" => false, "file" => "log/cli.log" }))
    path
  end

  # Certificate rotation through the TLS front, without a restart: new
  # handshakes get the new certificate, connected players are unaffected,
  # and a broken certificate is refused while the current one stays.
  def test_tls_certificate_reload_through_front
    certs = File.join(@root, "certs")
    a_cert, a_key = YamiMUD::TLS.self_signed!(File.join(@root, "gen-a"), hostname: "alpha")
    b_cert, b_key = YamiMUD::TLS.self_signed!(File.join(@root, "gen-b"), hostname: "beta")
    FileUtils.mkdir_p(certs)
    FileUtils.cp(a_cert, File.join(certs, "c.pem"))
    FileUtils.cp(a_key, File.join(certs, "k.pem"))
    start_engine(@root, example("tls" => { "enabled" => true, "host" => "127.0.0.1", "port" => 0, "front" => true,
                                           "cert_file" => "certs/c.pem", "key_file" => "certs/k.pem" }))
    tls_port = @engine.server.port("tls")
    cn = ->(c) { c.sock.peer_cert.subject.to_s }
    owner = new_player("Alice", "Aria")
    first = TestClient.new(tls_port, tls: true)
    (@clients ||= []) << first
    assert_equal "/CN=alpha", cn.(first)
    first.expect("Account name:")

    FileUtils.cp(b_cert, File.join(certs, "c.pem"))
    FileUtils.cp(b_key, File.join(certs, "k.pem"))
    owner.cmd("tls reload", /TLS reload\n(.*\n)*.*"ok":true/)
    second = TestClient.new(tls_port, tls: true)
    @clients << second
    assert_equal "/CN=beta", cn.(second)
    second.expect("Account name:")
    first.cmd("Bob", "(y/n)") # the established session still works

    File.write(File.join(certs, "c.pem"), "garbage")
    owner.cmd("tls reload", "TLS reload FAILED")
    third = TestClient.new(tls_port, tls: true)
    @clients << third
    assert_equal "/CN=beta", cn.(third), "failed reload keeps the current certificate"
    owner.cmd("tls", /clients"?:? ?\d/)
    assert_operator @engine.tls_front_health["cert_days_left"].to_i, :>, 300 if @engine.tls_front_health["cert_days_left"]
  end
end
