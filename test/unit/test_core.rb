# frozen_string_literal: true

require_relative "../test_helper"

class TestANSI < Minitest::Test
  A = YamiMUD::ANSI

  def test_render_and_reset
    assert_equal "\e[31mhi\e[0m\e[0m", A.render("{red}hi{x}")
  end

  def test_strip_when_disabled
    assert_equal "hi there", A.render("{bold}hi{x} there", enabled: false)
  end

  def test_literal_brace_and_unknown_tag
    assert_equal "{red} {nope}", A.strip("{{red} {nope}")
  end

  def test_escape_neutralises_tags
    assert_equal "{red}x", A.strip(A.escape("{red}x"))
  end

  def test_clean_input_removes_control_and_escape_sequences
    assert_equal "abc[31mdef", A.clean_input("a\x00b\x07c\e[31mdef  ")
    assert_equal "caf?", A.clean_input("caf\xFF".b)
  end
end

class TestConfig < Minitest::Test
  def test_defaults_and_overrides
    cfg = YamiMUD::Config.load(nil, root: "/srv", overrides: { network: { port: 5555 } })
    assert_equal 5555, cfg["network.port"]
    assert_equal "YamiMUD", cfg["server.name"]
    assert_equal "/srv/data", cfg.path_for("storage.data_dir")
  end

  def test_yaml_file_and_validation
    dir = tmpdir
    path = File.join(dir, "c.yml")
    File.write(path, "network:\n  port: 4321\n")
    assert_equal 4321, YamiMUD::Config.load(path, root: dir)["network.port"]

    File.write(path, "network:\n  port: nope\n")
    assert_raises(YamiMUD::ConfigError) { YamiMUD::Config.load(path, root: dir) }
  end

  def test_yaml_cannot_instantiate_objects
    dir = tmpdir
    path = File.join(dir, "c.yml")
    File.write(path, "server: !ruby/object:OpenStruct {}\n")
    assert_raises(YamiMUD::ConfigError) { YamiMUD::Config.load(path, root: dir) }
  end

  def test_invalid_start_room
    assert_raises(YamiMUD::ConfigError) { YamiMUD::Config.load(nil, overrides: { game: { start_room: "bad" } }) }
  end
end

class TestProps < Minitest::Test
  P = YamiMUD::Props

  def test_accepts_json_types
    assert_equal({ "a" => [1, 2.5, "x", nil, true] }, P.check!({ a: [1, 2.5, :x, nil, true] }))
  end

  def test_rejects_objects_and_nan
    assert_raises(YamiMUD::ValidationError) { P.check!(Object.new) }
    assert_raises(YamiMUD::ValidationError) { P.check!(Float::NAN) }
  end

  def test_parse_literal
    assert_equal 42, P.parse_literal("42")
    assert_equal [1, 2], P.parse_literal("[1,2]")
    assert_equal "hello world", P.parse_literal("hello world")
  end
end

class TestEventBus < Minitest::Test
  def test_priority_order_and_isolation
    bus = YamiMUD::EventBus.new
    calls = []
    bus.subscribe(:x, priority: 0) { calls << :low }
    bus.subscribe(:x, priority: 10) { raise "boom" }
    bus.subscribe(:x, priority: 5) { calls << :mid }
    bus.publish(:x)
    assert_equal %i[mid low], calls
    assert_equal 1, bus.error_count
  end

  def test_cancellation_and_owner_removal
    bus = YamiMUD::EventBus.new
    seen = []
    bus.subscribe(:move, priority: 10, owner: "pack") { |e| e.cancel!("blocked") }
    bus.subscribe(:move) { seen << 1 }
    ev = bus.publish(:move, who: "x")
    assert ev.cancelled?
    assert_equal "blocked", ev.cancel_reason
    assert_empty seen

    bus.unsubscribe_owner("pack")
    refute bus.publish(:move).cancelled?
    assert_equal [1], seen
  end
end

class TestScheduler < Minitest::Test
  def setup
    @clock = TestSupport::FakeClock.new
    @s = YamiMUD::Scheduler.new(clock: @clock.to_proc)
  end

  def test_after_runs_once_in_order
    out = []
    @s.after(2) { out << :b }
    @s.after(1) { out << :a }
    @clock.advance(1.5)
    @s.run_due
    assert_equal [:a], out
    @clock.advance(1)
    @s.run_due
    assert_equal %i[a b], out
    assert_equal 0, @s.size
  end

  def test_every_and_cancel
    n = 0
    task = @s.every(1) { n += 1 }
    3.times do
      @clock.advance(1)
      @s.run_due
    end
    assert_equal 3, n
    task.cancel!
    @clock.advance(5)
    @s.run_due
    assert_equal 3, n
  end

  def test_next_due_in
    assert_nil @s.next_due_in
    @s.after(3) { nil }
    assert_in_delta 3.0, @s.next_due_in
  end

  def test_failing_repeating_task_is_disabled
    @s.every(1) { raise "bad" }
    ok = 0
    @s.every(1) { ok += 1 }
    10.times do
      @clock.advance(1)
      @s.run_due
    end
    assert_equal 10, ok
    assert_equal 1, @s.size
  end

  def test_cancel_owner
    owner = Object.new
    hit = false
    @s.after(1, owner: owner) { hit = true }
    @s.cancel_owner(owner)
    @clock.advance(2)
    @s.run_due
    refute hit
  end

  # Owners are indexed: cancelling one touches only its own tasks, and
  # composite owners ([system, id]) match by value as before.
  def test_cancel_owner_is_per_owner_and_matches_composite_owners
    a = Object.new
    b = Object.new
    ran = []
    @s.after(1, owner: a) { ran << :a }
    @s.every(1, owner: b) { ran << :b }
    @s.after(1, owner: [:env, "cal"]) { ran << :cal }
    @s.cancel_owner(a)
    @s.cancel_owner([:env, "cal"])
    assert_equal 1, @s.size
    assert_equal 1, @s.tasks_for(b).size
    assert_empty @s.tasks_for(a)
    @clock.advance(1.5)
    @s.run_due
    assert_equal [:b], ran
  end

  # A cancelled task lets go of its work and owner at once, even if its
  # time is an hour away.
  def test_a_cancelled_task_releases_what_it_held
    owner = Object.new
    big = "x" * 1000
    t = @s.after(3600, owner: owner) { big.size }
    t.cancel!
    assert_nil t.callable
    assert_nil t.owner
    assert_equal 0, @s.size
    assert_empty @s.tasks_for(owner)
  end

  # Churn (long tasks scheduled and cancelled) doesn't fill the heap with
  # dead entries, and compaction keeps the order tasks run in.
  def test_cancelled_tasks_are_compacted_and_order_is_kept
    order = []
    keep = (1..50).map { |i| @s.after(i, name: "k#{i}") { order << i } }
    5000.times { |i| @s.after(100 + i, owner: :churn) {}.cancel! }
    heap = @s.instance_variable_get(:@heap)
    assert_operator heap.size, :<, 2 * (keep.size + YamiMUD::Scheduler::COMPACT_MIN)
    assert_equal 50, @s.size
    @clock.advance(60)
    @s.run_due
    assert_equal (1..50).to_a, order
    assert_equal 0, @s.size
  end

  # A repeating task that cancels itself while running, and a one-shot
  # task cancelled after it ran, leave the counts right.
  def test_cancelling_from_inside_and_after_running
    t = nil
    n = 0
    t = @s.every(1, owner: :me) { n += 1; t.cancel! if n == 2 }
    done = @s.after(1, owner: :me) {}
    @clock.advance(1)
    @s.run_due
    done.cancel!
    @clock.advance(5)
    @s.run_due
    assert_equal 2, n
    assert_equal 0, @s.size
    assert_empty @s.tasks_for(:me)
    assert_equal 0, @s.instance_variable_get(:@dead)
  end
end

class TestPermissions < Minitest::Test
  P = YamiMUD::Permissions

  def test_capabilities
    assert P.allowed?("builder", "build")
    refute P.allowed?("builder", "admin")
    refute P.allowed?("player", "build")
    refute P.allowed?("bogus", "build")
    assert P.allowed?("owner", "owner")
  end

  def test_management_rules
    assert P.can_manage?("admin", "player", "builder")
    refute P.can_manage?("admin", "admin")
    refute P.can_manage?("admin", "player", "admin")
    assert P.can_manage?("owner", "admin", "owner")
    refute P.can_manage?("builder", "player")
  end
end
