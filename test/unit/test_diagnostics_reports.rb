# frozen_string_literal: true

require_relative "../triggers_support"
require_relative "../leak_support"

# `sysdiag`, `export` and `import` as they are typed, what the search for
# leaks finds and may do, and that triggers and timers leave nothing behind
# however long the game goes on (docs/DIAGNOSTICS.md, docs/PORTABLE.md).
class TestDiagnosticsReports < Minitest::Test
  include TriggersSupport
  include LeakSupport

  def admin = @admin ||= player("Root", @a, role: "admin")
  def found(r) = r["found"].to_h { |f| [f["what"], f["names"]] }
  def d = @engine.diagnostics

  # Other tests in the same process leave creatures and things behind, and only
  # so many are named: the search looks at what came after this.
  def only_ours!
    before = Set.new.compare_by_identity
    [Character, Mobile, Item, Session, Combat::Engagement].each { |k| ObjectSpace.each_object(k) { |o| before << o } }
    d.define_singleton_method(:each) { |k| super(k).reject { |o| before.include?(o) } }
  end

  # They leave as players do: saved first, then gone.
  def leave(c)
    c.session.define_singleton_method(:closed?) { true }
    c.session = nil
    @engine.remove_character(c, "leaves.")
    200.times do
      break unless c.world

      sleep 0.01
      @engine.completions.drain
      later(0.1)
    end
    assert_nil c.world, "#{c.name} has left"
  end

  # Nothing that had a meaning before has another now.
  def test_new_commands_have_names_of_their_own
    boot(packs: PACKS + %w[vehicles economy])
    all = @engine.commands.all
    %w[sysdiag netdiag trigger timer condition export import].each do |name|
      mine = all.find { |c| c.name == name }
      words = [name, *mine.aliases]
      others = all.reject { |c| c.equal?(mine) }.select { |c| ([c.name] + c.aliases).intersect?(words) }
      assert_empty others.map(&:name), name
    end
    %w[player admin].each { |role| assert_equal "diagnostics", @engine.commands.lookup("diag", role).name, "a pilot's damage report (#{role})" }
  end

  def test_every_part_answers
    boot
    assert_match(/memory.*entities.*tasks.*listeners.*saving.*network/m, type(admin, "sysdiag"))
    %w[memory garbage entities activity tasks listeners packs saving network tables history].each do |part|
      out = type(admin, "sysdiag #{part}")
      refute_match(/Usage|error|incident/i, out.sub(/errors? +\d+/, ""), part)
      refute_empty out, part
    end
    assert_match(/Usage/, type(admin, "sysdiag nonsense"))
  end

  def test_snapshots_side_by_side
    boot
    type(admin, "sysdiag snapshot before")
    25.times { item("coin") }
    timer("tide", "target" => "room:b", "every" => 60, "do" => ["message Splash."])
    out = type(admin, "sysdiag compare before")
    assert_match(/entities\.\S*items\s+\d+\s+\d+\s+\+25/, out)
    assert_match(/tasks\.for timer\s+0\s+1\s+\+1/, out)
    20.times { |i| d.take_snapshot("s#{i}") }
    assert_operator d.snapshots.size, :<=, 12, "only so many are kept"
    assert_match(/no .*before/i, type(admin, "sysdiag compare before"))
  end

  def test_two_days_of_hourly_numbers_and_no_more
    boot
    60.times { d.remember }
    assert_equal 48, d.history.size
    assert_match(/memory KB.*objects.*entities/, type(admin, "sysdiag history"))
  end

  def test_leaks_are_found_and_looked_for_only_now_and_then
    boot
    only_ours!
    @engine.instance_variable_set(:@held, held = {})
    held[:npc] = npc("rat")
    held[:item] = item("coin")
    leave(held[:character] = player("Gone"))
    [held[:npc], held[:item]].each { |e| @world.destroy(e) }
    out = type(admin, "sysdiag leaks")
    assert_match(/t:rat/, out)
    assert_match(/t:coin/, out)
    assert_match(/Gone/, out)
    assert_match(/again in \d+ seconds/, type(admin, "sysdiag leaks"), "at most once a minute")
    held.clear
    d.instance_variable_set(:@last_scan, nil)
    refute_match(/t:coin/, type(admin, "sysdiag leaks"))
  end

  # The rolling check of what is saved (World#audit_fragments) goes through a
  # list for many seconds: what is destroyed meanwhile must not wait for its end.
  def test_the_rolling_check_keeps_nothing_that_is_gone
    boot
    only_ours!
    30.times { item("coin") }
    gone = [npc("rat"), item("lamp")]
    @engine.save_all!
    @world.audit_fragments(3)
    assert_operator @world.audit_stats["cached"], :>=, 32, "a round has begun and goes on"
    weak = gone.map { |e| WeakRef.new(e) }
    @world.destroy(gone.pop) until gone.empty?
    d.leak_scan["found"].each { |f| refute_match(/t:rat|t:lamp/, f["names"].join(" "), f["what"]) }
    assert(weak.none?(&:weakref_alive?), "gone at once")
    12.times { @world.audit_fragments(3) }
    assert_equal 0, @world.audit_stats["stale_found"]
  end

  # Another world in the same process is no leak of this one (and its crowd
  # would take the place of what is).
  def test_another_world_s_things_are_not_looked_at
    boot
    only_ours!
    other = World.allocate
    crowd = Array.new(40) { |i| Mobile.new(id: "stranger#{i}", name: "a stranger #{i}", keywords: ["stranger"]).tap { |m| m.world = other } }
    gone = npc("rat")
    @world.destroy(gone)
    r = d.leak_scan
    refute_match(/stranger/, r.to_s)
    assert_includes found(r).fetch("NPCs that no longer exist"), "t:rat"
    assert_equal 40, crowd.size
    assert_nil gone.world
  end

  def test_only_administrators
    boot
    ann = player
    bob = player("Bob", @a, role: "builder")
    ["sysdiag", "sysdiag leaks", "netdiag", "export t", "import x.json", "import apply x.json"].each do |line|
      [ann, bob].each { |c| assert_match(/Huh\?|permission/i, type(c, line), "#{c.name}: #{line}") }
    end
    assert_match(/Huh\?|permission/i, type(ann, "trigger list"))
    assert_match(/Huh\?|permission/i, type(ann, "timer stop x"))
    assert_match(/Huh\?|permission/i, type(ann, "condition test player"))
  end

  def test_an_area_goes_out_and_comes_in_under_another_name
    boot
    proto("coin")
    trigger("bell", "target" => "room:b", "on" => "after_enter", "do" => ["message Ding."])
    out = type(admin, "export t as little.json")
    assert_match(%r{Written to data/exports/little\.json: 1 area, 3 rooms, 1 prototypes, 1 records}, out)
    assert_match(/little\.json/, type(admin, "import"))
    assert_match(/nothing|same|no change/i, type(admin, "import little.json"))
    look = type(admin, "import little.json as copy")
    assert_nil @world.areas["copy"], "looking does nothing"
    refute_match(/error/i, look)
    assert_match(/is in the game/, type(admin, "import apply little.json as copy"))
    assert @world.room("copy:b")
    ann = player("Ann", @world.room("copy:a"))
    assert_match(/Ding\./, type(ann, "east"), "its trigger came along, and is about the copy")
    # what differs is not overwritten unasked
    @world.room("t:b").name = "Changed"
    @world.room("t:b").definition_changed! if @world.room("t:b").respond_to?(:definition_changed!)
    refute_match(/is in the game/, type(admin, "import apply little.json"))
    assert_equal "Changed", @world.room("t:b").name
    assert_match(/is in the game/, type(admin, "import apply little.json replace"))
    assert_equal "Room B", @world.room("t:b").name
  end

  def test_file_names_that_mean_something_else
    boot
    ["../../etc/passwd", "/etc/passwd", "..\\x.json", ".json", "a b.json", "x.rb"].each do |name|
      refute_match(/Written/, type(admin, "export t as #{name}"), name)
      refute_match(/is in the game|root:/, type(admin, "import #{name}"), name)
    end
    assert_empty Dir[File.join(@root, "**", "passwd*")]
  end

  # -- nothing stays behind ------------------------------------------------------------------------

  def settle
    later(7200)
    @engine.save_all!
    @engine.completions.drain
    GC.start
  end

  def test_a_long_game_with_triggers_and_timers_keeps_nothing
    boot
    proto("coin")
    proto("rat", {}, kind: "npc")
    proto("lamp", { "mechanism" => { "states" => %w[off on], "actions" => { "press" => { "to" => "toggle" } } } })
    record("condition", "welcome", { "when" => "player and not flag:banned" })
    trigger("greet", "target" => "room:b", "on" => "after_enter", "if" => "condition:welcome", "do" => ["message Hello.", "pass visitor 60", "start fuse"])
    trigger("toll", "target" => "room:b", "on" => "after_leave", "limit" => 1, "per" => "actor", "do" => ["give t:coin 1"])
    trigger("rats", "target" => "area:t", "on" => "signal", "match" => { "name" => "rats" }, "who" => "anyone", "do" => ["spawn t:rat 2"])
    trigger("dead", "target" => "npc:t:rat", "on" => "defeated", "who" => "anyone", "do" => ["message Squeak."])
    timer("fuse", "target" => "room:b", "after" => 5, "start" => "manual", "do" => ["signal rats"])
    timer("glow", "target" => "item:t:lamp", "every" => 30, "do" => ["message It glows."])
    @t.watch!("root", nil, {}, minutes: 60, live: false)
    # (kept on purpose: who has had what is given once)
    kept = [/\Aengine\.@triggers\.@runs/]
    check_leaks("triggers and timers", ignore: kept) do |i|
      c = player("P#{i.to_s.tr('0-9', 'a-j')}")
      lamp = item("lamp")
      type(c, "east")
      later(6)
      rats = @b.npcs
      type(c, "west")
      lamp2 = item("lamp", into: @c)
      later(31)
      [lamp, lamp2, *rats, *c.items].each { |e| @world.destroy(e) if e.world }
      leave(c)
      [c, lamp, lamp2, *rats]
    end
    runs = @t.instance_variable_get(:@runs)
    assert_operator runs.size, :<=, WARMUP + (2 * ROUNDS) + 1, "one line for each who has had the coin"
    assert_operator @t.watch_of("root")&.lines.to_a.size, :<=, 200
    assert_empty @timers.orphans
    r = d.leak_scan
    assert_nil found(r)["timers on something that is gone"]
  end
end
