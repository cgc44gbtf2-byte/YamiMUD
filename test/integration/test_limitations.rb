# frozen_string_literal: true

require_relative "support"

class TestLimitationsIntegration < Minitest::Test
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

  def player_file(name) = JSON.parse(File.read(File.join(@root, "data", "players", "#{name}.json")))

  def test_acknowledged_changes_are_already_on_disk
    start_engine(@root, example)
    a = new_player("Alice", "Aria")
    a.cmd("e", "Walled Garden")
    # Slow every commit down so the hold is observable.
    YamiMUD::Faults.inject(:writer_job) { |label:| sleep 0.5 if label.include?("commit") }
    t0 = Time.now
    a.send_line("get lantern")
    a.expect("You get a brass lantern.")
    waited = Time.now - t0
    assert_operator waited, :>=, 0.45, "acknowledgement waited for the write (#{waited.round(2)}s)"
    assert_equal ["a brass lantern"], player_file("aria")["contents"].map { |i| i["name"] },
                 "when the player sees the result, it is already durable"
    YamiMUD::Faults.clear!
    t0 = Time.now
    a.cmd("look", "Walled Garden")
    assert_operator Time.now - t0, :<, 0.4, "read-only commands are not delayed"
  end

  # failure_policy "hold": nothing unsaved is acknowledged. The affected
  # player gets an out-of-band notice; unrelated players are unaffected;
  # held output arrives once storage recovers.
  def test_failing_storage_holds_acknowledgement_until_saved
    start_engine(@root, example({ "storage" => { "fallback_dir" => nil } }))
    a = new_player("Alice", "Aria")
    b = new_player("Bob", "Bria")
    a.cmd("e", "Walled Garden")
    YamiMUD::Faults.inject(:journal_append) { raise Errno::ENOSPC }
    a.send_line("get lantern")
    a.expect("cannot save right now", timeout: 5)
    refute_match(/You get a brass lantern/, a.log, "unsaved change must not be acknowledged")
    b.cmd("say still responsive", "You say") # unrelated player is not held
    YamiMUD::Faults.clear!
    a.expect("You get a brass lantern.", timeout: 40)
    a.expect("Storage recovered", timeout: 5)
    assert player_file("aria")["contents"].any?
  end

  # An owner can choose availability during an outage: `storage release`.
  def test_admin_can_release_held_output_during_outage
    start_engine(@root, example({ "storage" => { "fallback_dir" => nil } }))
    a = new_player("Alice", "Aria")
    a.cmd("e", "Walled Garden")
    YamiMUD::Faults.inject(:journal_append) { raise Errno::ENOSPC }
    a.send_line("get lantern")
    a.expect("cannot save right now", timeout: 5)
    a.send_line("storage")
    a.send_line("storage release")
    a.expect("You get a brass lantern.", timeout: 5)
    a.expect(/held_bytes\s+[1-9]/, timeout: 5)
    a.expect("Held output released", timeout: 5)
    a.cmd("say still responsive", "You say") # no longer held while saving fails
    YamiMUD::Faults.clear!
    wait_until(40) { !@engine.store.degraded? && player_file("aria")["contents"].any? }
  end

  # failure_policy "release": availability first (the old behaviour).
  def test_release_policy_acknowledges_during_outage
    start_engine(@root, example({ "storage" => { "fallback_dir" => nil, "failure_policy" => "release" } }))
    a = new_player("Alice", "Aria")
    a.cmd("e", "Walled Garden")
    YamiMUD::Faults.inject(:journal_append) { raise Errno::ENOSPC }
    a.send_line("get lantern")
    a.expect("You get a brass lantern.", timeout: 5)
    a.cmd("say still responsive", "You say")
    YamiMUD::Faults.clear!
    wait_until(40) { !@engine.store.degraded? && player_file("aria")["contents"].any? }
  end

  def test_npc_inventory_survives_restart
    start_engine(@root, example)
    a = new_player("Alice", "Aria")
    a.cmd("e", "Walled Garden")
    a.cmd("get lantern", "You get")
    a.cmd("w", "Hall of Arrival")
    a.cmd("give lantern to keeper", "You give a brass lantern to the keeper.")
    a.cmd("quit", "Goodbye")
    stop_engine
    start_engine(@root, example)
    hall = @engine.world.room("sanctum:hall")
    assert_equal ["the keeper"], hall.npcs.map(&:name), "persisted, not duplicated by the reset"
    assert_equal ["a brass lantern"], hall.npcs.first.items.map(&:name)
    b = login("Alice", "Aria")
    b.cmd("look keeper", "a brass lantern")
  end

  def test_rate_limits_survive_restart
    start_engine(@root, example("security" => { "account_failure_limit" => 2 }))
    new_player("Alice", "Aria").cmd("quit", "Goodbye")
    2.times do
      c = client
      c.expect("Account name:")
      c.cmd("Alice", "Password:")
      c.cmd("bad-password", /Incorrect|Too many/)
      c.close
    end
    stop_engine
    start_engine(@root, example("security" => { "account_failure_limit" => 2 }))
    c = client
    c.expect("Account name:")
    c.cmd("Alice", "Password:")
    c.send_line("secret123")
    c.expect("Too many failed login attempts")
  end

  def test_metrics_http_endpoint
    start_engine(@root, example("metrics" => { "http" => { "enabled" => true, "port" => 0, "token" => "s3cret" } }))
    new_player("Alice", "Aria").cmd("look", "Hall")
    get = lambda do |path, token = "s3cret"|
      s = TCPSocket.new("127.0.0.1", @engine.metrics_http.port)
      s.write("GET #{path} HTTP/1.1\r\nHost: x\r\n#{token ? "Authorization: Bearer #{token}\r\n" : ''}\r\n")
      s.read.tap { s.close }
    end
    prom = get.("/metrics")
    assert_match(%r{\AHTTP/1.1 200}, prom)
    assert_includes prom, "yamimud_commands_executed_total"
    assert_includes prom, %(yamimud_loop_work_ms{quantile="0.99"})
    assert_includes get.("/health"), %("status":"ok")
    assert_includes get.("/metrics.json"), %("gauges")
    assert_match(%r{\AHTTP/1.1 401}, get.("/metrics", nil))
    assert_match(%r{\AHTTP/1.1 404}, get.("/nope"))
  end

  def test_content_cannot_shell_out_but_server_continues
    expect_swallowed(/command 'shell'.*ContentSecurityError: Kernel#` is not allowed/, /command 'spin' timed out: YamiMUD::ScriptTimeout/)
    FileUtils.mkdir_p(File.join(@root, "content", "naughty"))
    File.write(File.join(@root, "content", "naughty", "pack.rb"), <<~RUBY)
      command("shell") { |ctx| ctx.reply(`echo pwned`) }
      command("spin") { |ctx| loop { } }
    RUBY
    start_engine(@root, example("game" => { "content_packs" => %w[example naughty] }, "scripts" => { "watchdog_seconds" => 0.5 }))
    a = new_player("Alice", "Aria")
    a.cmd("shell", "Something went wrong")
    refute_includes a.log, "pwned"
    a.cmd("spin", "took too long and was stopped", timeout: 10)
    a.cmd("say alive", "You say, 'alive'")
    assert_operator @engine.metrics.count("scripts.timeouts"), :>=, 1
  end

  def test_killed_tls_front_is_restarted
    start_engine(@root, example("tls" => { "enabled" => true, "port" => 0 }))
    first = client(tls: true)
    first.expect("Account name:")
    old_pid = @engine.front_pid
    Process.kill("KILL", old_pid)
    wait_until(10) { @engine.front_pid && @engine.front_pid != old_pid }
    c = client(tls: true)
    c.expect("Account name:")
    c.cmd("Alice", "(y/n)")
    assert_equal 1, @engine.metrics.count("tls_front.restarts")
  end

  def test_admin_saves_are_asynchronous_and_truthful
    start_engine(@root, example)
    a = new_player("Alice", "Aria")
    a.cmd("saveall", "Saved.")
    YamiMUD::Faults.inject(:journal_append) { raise Errno::EIO }
    a.cmd("asave", "Save FAILED")
    YamiMUD::Faults.clear!
    a.cmd("backup", "Backup written")
  end

  def test_fsck_cli
    start_engine(@root, example)
    new_player("Alice", "Aria").cmd("quit", "Goodbye")
    stop_engine
    data = File.join(@root, "data")
    state = Dir.glob(File.join(data, "world", "state", "*.json")).first
    doc = JSON.parse(File.read(state))
    doc.delete("snapshot")
    File.write(state, JSON.generate(doc))
    bin = File.join(YamiMUD::ROOT, "bin", "yamimud")
    cfg = File.join(@root, "c.yml")
    File.write(cfg, YAML.dump("logging" => { "stdout" => false, "file" => "log/cli.log" }))
    out = `#{RbConfig.ruby} #{bin} --config #{cfg} --root #{@root} --fsck 2>&1`
    refute $?.success?
    assert_includes out, "no snapshot number"
    out = `#{RbConfig.ruby} #{bin} --config #{cfg} --root #{@root} --fsck --repair 2>&1`
    assert $?.success?, out
    assert_includes out, "repaired"
    out = `#{RbConfig.ruby} #{bin} --config #{cfg} --root #{@root} --fsck 2>&1`
    assert $?.success?, out
    assert_includes out, "consistent"
  end
end
