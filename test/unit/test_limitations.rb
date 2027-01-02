# frozen_string_literal: true

require_relative "../test_helper"
require "open3"
require "rbconfig"
require "timeout"

# Regression tests for the limitations removed after the hardening milestone.
class TestLimitations < Minitest::Test
  include YamiMUD

  def teardown
    Security::Guard.uninstall
    Security::Guard.restrict_os = false
    super
  end

  def with_watchdog(**opts)
    w = Security::Watchdog.new(target: Thread.current, limit: 0.3, stall_warning: 100, **opts).start
    Security::Guard.install(w)
    Thread.handle_interrupt(ScriptTimeout => :never) { yield w }
  ensure
    w&.stop
    Security::Guard.uninstall
  end

  # -- safe interruption ---------------------------------------------------------

  def test_timeout_never_interrupts_a_critical_engine_operation
    completed = false
    with_watchdog do
      assert_raises(ScriptTimeout) do
        Security::Guard.section("slow script") do
          Security::Guard.critical do
            sleep 0.8 # the watchdog fires during this "engine operation"
            completed = true
          end
          loop { 1 + 1 } # interrupted at the first safe point afterwards
        end
      end
    end
    assert completed, "the critical section ran to completion before the timeout was delivered"
  end

  def test_stale_interrupt_does_not_hit_the_next_section
    with_watchdog do |w|
      Security::Guard.section("first") { nil }
      # Simulate a timeout that arrives just after its section ended.
      e = ScriptTimeout.new("late")
      e.token = 1
      Thread.current.raise(e)
      ran = false
      Security::Guard.section("second") { ran = true }
      assert ran
      refute w.in_section?
    end
  end

  def test_allocation_budget
    with_watchdog(max_allocations: 200_000) do
      assert_raises(ScriptResourceError) do
        Security::Guard.section("allocator") { loop { Array.new(100) { +"x" } } }
      end
    end
  end

  def test_os_restrictions_only_inside_content_sections
    with_watchdog do
      Security::Guard.restrict_os = true
      assert system("true"), "allowed outside content code"
      Security::Guard.section("content") do
        assert_raises(ContentSecurityError) { system("true") }
        assert_raises(ContentSecurityError) { `true` }
        assert_raises(ContentSecurityError) { Process.spawn("true") }
        assert_raises(ContentSecurityError) { IO.popen("true") }
        assert_raises(ContentSecurityError) { Thread.new { nil } }
        assert_raises(ContentSecurityError) { Kernel.exec("true") }
        assert Security::Guard.privileged { system("true") }, "engine code may opt in"
      end
    end
  end

  # -- dirty tracking of direct field edits --------------------------------------

  def test_field_edits_mark_owner_dirty_and_props_are_frozen
    store = Store.new(tmpdir, fsync: false)
    world = World.new(store: store, events: EventBus.new, scheduler: Scheduler.new)
    area = world.create_area("a", "A")
    room = world.create_room(area, "r", "R")
    char = Character.new(id: "c-1", name: "Tess", account_name: "t")
    world.place_character(char, room)
    world.create_prototype(area, "gem", "item", "name" => "a gem")
    gem = world.spawn("a:gem", into: char)
    store.transaction { |tx| world.write_snapshot(tx, full: true) }
    gem.name = "a shiny gem"
    assert_equal [char], world.dirty_characters
    store.transaction { |tx| world.write_snapshot(tx) }
    floor = world.spawn("a:gem", into: room)
    store.transaction { |tx| world.write_snapshot(tx) }
    floor.description = "dusty"
    assert_equal ["a"], world.dirty_states
    char[:tags] = %w[x]
    assert_raises(FrozenError) { char[:tags] << "y" }
    assert_raises(FrozenError) { char.props["new"] = 1 }
    assert_raises(FrozenError) { char.settings["k"] = 1 }
    assert_raises(FrozenError) { gem.keywords << "x" }
    char[:tags] = char[:tags] + ["y"]
    assert_equal %w[x y], char[:tags]
  end

  # -- persistent NPCs -----------------------------------------------------------

  def test_npcs_and_their_inventories_persist_and_resets_do_not_double_spawn
    store = Store.new(tmpdir, fsync: false)
    build = lambda do
      w = World.new(store: store, events: EventBus.new, scheduler: Scheduler.new)
      w.load!
      w
    end
    w = World.new(store: store, events: EventBus.new, scheduler: Scheduler.new)
    area = w.create_area("t", "Town")
    room = w.create_room(area, "sq", "Square")
    w.create_prototype(area, "guard", "npc", "name" => "a guard")
    w.create_prototype(area, "coin", "item", "name" => "a coin")
    w.add_reset(area, type: "npc", proto: "t:guard", room: room.id)
    w.reset_area(area)
    guard = room.npcs.first
    w.spawn("t:coin", into: guard)
    guard[:mood] = "grumpy"
    store.transaction { |tx| w.write_snapshot(tx, full: true) }

    w2 = build.call
    r2 = w2.room("t:sq")
    assert_equal ["a guard"], r2.npcs.map(&:name)
    g2 = r2.npcs.first
    assert_equal guard.id, g2.id
    assert_equal ["a coin"], g2.items.map(&:name)
    assert_equal "grumpy", g2[:mood]
    w2.reset_area(w2.areas["t"])
    assert_equal 1, r2.npcs.size, "reset sees the persisted NPC"
  end

  def test_format_2_state_files_still_load
    store = Store.new(tmpdir, fsync: false)
    w = World.new(store: store, events: EventBus.new, scheduler: Scheduler.new)
    area = w.create_area("t", "Town")
    w.create_room(area, "sq", "Square")
    store.transaction { |tx| w.save(tx, all_areas: true) }
    store.write_json("world/state/t.json", { "format" => 2, "snapshot" => 1,
                                             "rooms" => { "t:sq" => [{ "kind" => "item", "id" => "i-1", "name" => "old coin" }] } })
    w2 = World.new(store: store, events: EventBus.new, scheduler: Scheduler.new).load!
    assert_equal ["old coin"], w2.room("t:sq").items.map(&:name)
  end

  # -- durable acknowledgement ---------------------------------------------------

  def test_output_barrier_holds_until_released
    a, b = UNIXSocket.pair
    conn = Connection.new(a, id: 1)
    conn.deferred_flush = true
    conn.write("before\n")
    conn.flush
    assert_equal "before\r\n", b.read_nonblock(100)
    conn.write("result of a change\n")
    conn.hold_output(1)
    conn.write("later output\n")
    conn.flush
    assert_equal :wait_readable, b.read_nonblock(100, exception: false), "held until commit"
    refute conn.wants_write?
    conn.release_barriers(1)
    conn.flush
    assert_equal "result of a change\r\nlater output\r\n", b.read_nonblock(200)
  ensure
    a&.close
    b&.close
  end

  # -- rate-limit persistence ----------------------------------------------------

  def test_rate_limits_survive_restart
    now = 100.0
    rl = Security::RateLimiter.new(clock: -> { now }, account_failures: 1, account_lock_base: 60, ip_failures: 2)
    rl.login_failed(ip: "1.2.3.4", account: "bob")
    rl.login_failed(ip: "1.2.3.4", account: "amy")
    state = JSON.parse(JSON.generate(rl.to_h))
    fresh = Security::RateLimiter.new(clock: -> { 5000.0 }, account_failures: 1, account_lock_base: 60, ip_failures: 2)
    fresh.restore(state, elapsed: 10)
    assert_equal 50, fresh.login_blocked(ip: "9.9.9.9", account: "bob")
    assert fresh.login_blocked(ip: "1.2.3.4", account: "zed"), "IP block kept"
    expired = Security::RateLimiter.new(clock: -> { 0.0 }).restore(state, elapsed: 10_000)
    assert_nil expired.login_blocked(ip: "1.2.3.4", account: "bob")
  end

  # -- Ractor hashing (platforms without fork) ----------------------------------

  # In a process of its own: once a Ractor has run, Ruby hides the process's
  # objects from ObjectSpace.each_object, and with them every leak from the
  # tests that come after.
  def test_ractor_hash_backend
    script = <<~'RUBY'
      require "yamimud"; require "timeout"
      include YamiMUD
      c = Completions.new
      pool = Security::HashPool.new(size: 1, completions: c, backend: :ractor).start
      policy = Password::Policy.new(algorithm: "scrypt", scrypt_n: 1024, scrypt_r: 8, scrypt_p: 1, pbkdf2_iterations: 1)
      digest = nil
      pool.hash("pw123456", policy) { |d| digest = d }
      Timeout.timeout(30) { (c.io.wait_readable(0.2) && c.drain) until digest }
      world = World.allocate
      leaks = Object.new.extend(Diagnostics::Leaks)
      puts pool.backend, Password.verify("pw123456", digest), leaks.searchable?
      begin
        leaks.leak_scan
      rescue ValidationError => e
        puts e.message
      end
      pool.stop
      world.hash
    RUBY
    out, err, st = Open3.capture3(RbConfig.ruby, "-I#{File.join(YamiMUD::ROOT, 'lib')}", "-e", script)
    assert st.success?, err
    backend, verified, searchable, said = out.lines.map(&:chomp)
    assert_equal %w[ractor true false], [backend, verified, searchable]
    assert_match(/shows this search nothing/, said, "the search for leaks says that it cannot look, not that there is nothing")
  end

  # -- fsck ---------------------------------------------------------------------

  def test_fsck_reports_and_repairs
    store = Store.new(tmpdir, fsync: false)
    store.write_json("meta.json", { "schema" => Migrator::CURRENT, "snapshot_seq" => 7 })
    store.write_json("world/areas/t.json", { "key" => "t", "name" => "T", "rooms" => [{ "id" => "t:sq", "name" => "Sq" }] })
    store.write_json("players/tess.json", { "name" => "Tess", "account_name" => "tess", "snapshot" => 7,
                                            "contents" => [{ "id" => "i-dup", "name" => "gem" }] })
    store.write_json("world/state/t.json", { "format" => 3, "snapshot" => 3,
                                             "rooms" => { "t:sq" => { "items" => [{ "id" => "i-dup", "name" => "gem" }] },
                                                          "t:gone" => { "items" => [{ "id" => "i-2", "name" => "x" }] } } })
    store.write_json("accounts/tess.json", { "name" => "Tess", "characters" => %w[Tess Ghost] })
    store.write_json("players/orphan.json", { "name" => "Orphan", "account_name" => "nobody", "contents" => [] })

    report = Fsck.new(store).run
    refute report.ok?
    text = report.report
    assert_match(/i-dup appears 2 times/, text)
    assert_match(/missing room t:gone/, text)
    assert_match(/missing character\(s\) Ghost/, text)
    assert_match(/account nobody does not exist/, text)
    assert_match(/orphan.json: no snapshot number/, text)

    Fsck.new(store).run(repair: true)
    assert_empty store.read_json("world/state/t.json")["rooms"]["t:sq"]["items"], "older copy removed"
    assert_equal ["i-dup"], store.read_json("players/tess.json")["contents"].map { |i| i["id"] }
    assert_equal %w[Tess], store.read_json("accounts/tess.json")["characters"]
    again = Fsck.new(store).run
    assert_equal 0, again.errors
  end

  def test_prometheus_format
    m = Metrics.new
    m.increment("commands.executed", 3)
    m.observe("loop.work_ms", 2.5)
    m.gauge("connections_by_listener") { { "telnet" => 2 } }
    m.gauge("storage_degraded") { false }
    text = MetricsHTTP.prometheus(m.snapshot)
    assert_includes text, "yamimud_commands_executed_total 3"
    assert_includes text, %(yamimud_loop_work_ms{quantile="0.99"} 2.5)
    assert_includes text, %(yamimud_connections_by_listener{key="telnet"} 2)
    assert_includes text, "yamimud_storage_degraded 0"
  end
end
