# frozen_string_literal: true

require_relative "../test_helper"

# The Universal RPG Library (0.11.0): definitions, calculation, modifiers,
# ranks, entities, caching, transactions, persistence and migration.
class TestRPG < Minitest::Test
  include YamiMUD

  EIGHT = %w[strength speed durability reflexes perception energy_control ability_output intelligence].freeze

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def teardown
    @engine.shutdown! if @engine && @engine.state != :stopped
    super
  end

  # Writes a content pack into this test's content directory.
  def pack(name, source)
    dir = File.join(@root, "content", name)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "pack.rb"), source)
  end

  def boot(packs = %w[example rpg], extra = {})
    cfg = Config.deep_merge({ "game" => { "content_packs" => packs, "start_room" => "sanctum:hall" } }, extra)
    @engine = Engine.new(build_config(@root, cfg)).boot!
    @rpg = @engine.rpg
    @world = @engine.world
    @area = @world.areas["sanctum"]
    @engine
  end

  def npc(stats = nil, key: "golem#{@n = (@n || 0) + 1}")
    data = { "name" => "a golem" }
    data["stats"] = stats if stats
    proto = @world.create_prototype(@area, key, "npc", data)
    @world.spawn(proto.id, into: @world.room("sanctum:hall"))
  end

  def character(name = "Tess")
    c = Character.new(id: "c-#{name.downcase}", name: name, account_name: name.downcase)
    @world.place_character(c, @world.room("sanctum:hall"))
    c
  end

  # -- definitions -------------------------------------------------------------------

  def test_the_eight_default_statistics
    boot
    d = @rpg.defs
    assert_empty d.problems
    assert_equal EIGHT, d.stat_ids
    assert_equal %w[STR SPD DUR REF PER ENC ABO INT], d.stats.values.map(&:abbrev)
    assert_equal({ "physical" => %w[strength speed durability], "sensory" => %w[reflexes perception],
                   "energy" => %w[energy_control ability_output], "cognitive" => %w[intelligence] },
                 d.stats.values.group_by(&:category).transform_values { |l| l.map(&:id) })
    assert_equal ["Physical", "Sensory and Reactive", "Energy and Ability", "Cognitive"], d.categories.values.map(&:name)
    d.stats.each_value do |s|
      assert_equal [10.0, 0.0, 1000.0, "letters"], [s.start, s.min, s.max, s.ranks]
      refute_empty s.description
    end
    assert_nil d.stat("luck"), "no Luck statistic"
    letters = d.ladders["letters"].ranks.map(&:first)
    assert_equal %w[E E+ D D+ C C+ B B+ A A+ S S+ SS SS+ SSS SSS+ Z Z+], letters
    refute @rpg.respond_to?(:power_rating), "no overall power rating"
  end

  def test_engine_runs_without_the_library
    boot(%w[example])
    refute @rpg.enabled?
    n = npc({ "strength" => 30 })
    assert_nil @rpg.block(n), "dormant: no statistics"
    assert_nil n.to_h["stats"]
    assert_equal({ "strength" => 30.0 }, @world.prototype(n.proto_id)["stats"], "the prototype field is still accepted and kept")
    assert_raises(ValidationError) { @rpg.set_base(n, :strength, 5) }
    # Saved statistics are kept untouched while the library is off.
    n.stats = { "v" => 1, "base" => { "strength" => 77.0 } }
    assert_equal({ "v" => 1, "base" => { "strength" => 77.0 } }, n.to_h["stats"])
  end

  def test_packs_rename_configure_add_and_remove_statistics
    pack("game", <<~RUBY)
      rename_statistic :energy_control, "Chakra Control", abbrev: "CHC"
      configure_statistic :strength, max: 5000, ranks: :levels
      remove_statistic :intelligence
      statistic :willpower, name: "Willpower", abbrev: "WIL", category: :cognitive, start: 5, max: 100
    RUBY
    boot(%w[example rpg game])
    d = @rpg.defs
    assert_empty d.problems
    assert_equal ["Chakra Control", "CHC"], [d.stat("energy_control").name, d.stat("energy_control").abbrev]
    assert_equal "energy_control", d.find("chc").id, "the id stays; saved data keeps working"
    assert_equal [5000.0, "levels"], [d.stat("strength").max, d.stat("strength").ranks]
    assert_nil d.stat("intelligence")
    assert_equal 5.0, d.stat("willpower").start
    assert_equal "rpg+game", d.stat("strength").origin
    n = npc
    @rpg.set_base(n, :strength, 534)
    assert_equal "Level 54", @rpg.rank(n, :strength).name
    @rpg.set_base(n, :strength, 4999)
    assert_equal "Level 100", @rpg.rank(n, :strength).name, "the ladder's last level"
  end

  def test_content_pack_isolation
    boot
    pack("clash", "statistic :strength, name: 'Brawn'\n")
    pack("orphan", "configure_statistic :nonexistent, max: 5\n")
    before = @rpg.defs.version
    e = assert_raises(ContentError) { @engine.loader.load_pack("clash") }
    assert_match(/strength: already defined by rpg/, e.message)
    e = assert_raises(ContentError) { @engine.loader.load_pack("orphan") }
    assert_match(/nonexistent: configured by orphan but not defined/, e.message)
    assert_equal before, @rpg.defs.version, "refused packs change nothing"
    assert_equal "Strength", @rpg.defs.stat("strength").name
    # Unloading the defining pack takes its statistics away (and the library goes dormant).
    @engine.loader.unload("rpg")
    @engine.content_changed
    refute @rpg.enabled?
  end

  def test_invalid_definitions_are_reported
    pack("bad", <<~RUBY)
      statistic :weird, min: 10, max: 5
      statistic :dangling, category: :nowhere
      rank_ladder :empty do
        name "Empty"
      end
      rank_ladder :dup do
        rank "A", 0
        rank "A", 10
      end
      stat_modifier :nope, stat: :nothing, value: 1
    RUBY
    boot(%w[example rpg])
    probs = @rpg.check_pack("bad", *staged("bad"))
    assert(probs.any? { |p| p.include?("weird: min (10.0) must be below max (5.0)") })
    assert(probs.any? { |p| p.include?("dangling: unknown category nowhere") })
    assert(probs.any? { |p| p.include?("empty: needs at least one rank") })
    assert(probs.any? { |p| p.include?("dup: rank names repeat: A") })
    assert(probs.any? { |p| p.include?("nope: unknown statistic") })
  end

  def staged(name)
    ctx = Content::PackContext.new(name, File.join(@root, "content", name))
    ctx.instance_eval(File.read(File.join(@root, "content", name, "pack.rb")))
    [ctx.rpg_ops, ctx.rpg_hooks]
  end

  # -- values --------------------------------------------------------------------------

  def test_statistics_are_independent
    boot
    n = npc
    pairs = [%w[strength speed], %w[speed reflexes], %w[reflexes perception], %w[durability strength],
             %w[ability_output energy_control], %w[energy_control ability_output]]
    pairs.each do |high, low|
      @rpg.transaction(n) do |tx|
        EIGHT.each { |id| tx.set_base(id, 10) }
        tx.set_base(high, 900)
        tx.set_base(low, 2)
      end
      assert_equal 900, @rpg.value(n, high)
      assert_equal 2, @rpg.value(n, low)
      (EIGHT - [high, low]).each { |id| assert_equal 10, @rpg.value(n, id), "#{id} untouched" }
    end
    # Modifying one never moves another (the last pair: high ENC, low ABO).
    @rpg.apply_modifier(n, stat: :strength, op: "mult", value: 3, source: "x")
    @rpg.progress(n, :intelligence, 50)
    assert_equal [900, 2], [@rpg.value(n, :energy_control), @rpg.value(n, :ability_output)]
  end

  def test_base_progression_natural_and_effective
    boot
    n = npc
    @rpg.set_base(n, :speed, 40)
    @rpg.progress(n, :speed, 15)
    @rpg.progress(n, :speed, -5)
    @rpg.apply_modifier(n, stat: :speed, op: "add", value: 20, source: "haste")
    b = @rpg.block(n)
    assert_equal [40.0, 10.0, 50, 70], [b.base(:speed), b.progression(:speed), b.natural(:speed), b.effective(:speed)]
    row = @rpg.sheet(n).find { |r| r["id"] == "speed" }
    assert_equal ["C", "C+"], [row["natural_rank"], row["effective_rank"]], "50 is exactly C"
  end

  def test_calculation_order_priorities_and_policies
    boot
    n = npc
    @rpg.set_base(n, :strength, 100)
    @rpg.transaction(n) do |tx|
      tx.apply(stat: :strength, op: "mult", value: 2, source: "m")
      tx.apply(stat: :strength, op: "percent", value: 50, source: "p1")
      tx.apply(stat: :strength, op: "percent", value: 10, source: "p2")
      tx.apply(stat: :strength, op: "add", value: 20, source: "a")
    end
    # (100 + 20) × (1 + 0.6) × 2
    assert_equal 384, @rpg.value(n, :strength)
    trace = @rpg.explain(n, :strength)["trace"].map { |t| t["step"] }
    assert_equal ["natural", "add", "percent", "mult", "clamp and round"], trace
    # The highest-priority override wins, applied last.
    @rpg.apply_modifier(n, stat: :strength, op: "override", value: 7, source: "o1", priority: 1)
    @rpg.apply_modifier(n, stat: :strength, op: "override", value: 9, source: "o2", priority: 5)
    assert_equal 9, @rpg.value(n, :strength)
    @rpg.remove_modifiers(n, category: "temporary", stat: :strength)
    assert_equal 100, @rpg.value(n, :strength)
    # Another policy order (percent before add), compound percentages, decimals.
    pack("order", "stat_policy order: %i[percent add mult override], percent_mode: :compound, rounding: :floor, decimals: 1\n")
    @engine.loader.load_pack("order")
    @rpg.transaction(n) do |tx|
      tx.apply(stat: :strength, op: "percent", value: 10, source: "p1")
      tx.apply(stat: :strength, op: "percent", value: 10, source: "p2")
      tx.apply(stat: :strength, op: "add", value: 0.37, source: "a")
    end
    # 100 × 1.1 × 1.1 = 121, + 0.37 = 121.37, floored to one decimal
    assert_in_delta 121.3, @rpg.value(n, :strength), 1e-9
  end

  def test_stacking_policies_and_duplicates
    pack("stacks", <<~RUBY)
      stat_modifier :might, stat: :strength, op: :add, value: 10, stacking: :highest
      stacking_policy :three, mode: :stack, group_by: :source, max_stacks: 3
      stacking_policy :one_aura, mode: :unique, group_by: :category
    RUBY
    boot(%w[example rpg stacks])
    n = npc
    # The same source applying the same thing twice replaces it: no doubling.
    2.times { @rpg.apply_modifier(n, stat: :strength, op: "add", value: 5, source: "ring") }
    assert_equal 15, @rpg.value(n, :strength)
    assert_equal 1, @rpg.block(n).modifiers(:strength).size
    @rpg.reset(n, :modifiers)
    # highest: of several "might" from different sources only the best counts.
    @rpg.apply_modifier(n, definition: :might, source: "a")
    @rpg.apply_modifier(n, definition: :might, source: "b", value: 25)
    @rpg.apply_modifier(n, definition: :might, source: "c", value: 15)
    assert_equal 35, @rpg.value(n, :strength)
    @rpg.reset(n, :modifiers)
    # stack, at most three per source (the latest three).
    4.times { |i| @rpg.apply_modifier(n, stat: :speed, op: "add", value: i + 1, source: "drum", stacking: "three", id: "drum#{i}") }
    assert_equal 10 + 2 + 3 + 4, @rpg.value(n, :speed)
    # unique per category: a second aura is refused.
    @rpg.apply_modifier(n, stat: :perception, op: "add", value: 5, source: "aura1", category: "passive", stacking: "one_aura")
    e = assert_raises(ValidationError) do
      @rpg.apply_modifier(n, stat: :perception, op: "add", value: 9, source: "aura2", category: "passive", stacking: "one_aura")
    end
    assert_match(/already has/, e.message)
    assert_equal 15, @rpg.value(n, :perception)
    # latest / lowest built in.
    @rpg.apply_modifier(n, stat: :durability, op: "add", value: 50, source: "x", stacking: "lowest", id: "l1")
    @rpg.apply_modifier(n, stat: :durability, op: "add", value: 5, source: "y", stacking: "lowest", id: "l2")
    assert_equal 15, @rpg.value(n, :durability)
  end

  def test_modifier_expiry_is_event_driven
    boot
    n = npc
    @rpg.apply_modifier(n, stat: :reflexes, op: "add", value: 30, source: "focus", duration: 0.15)
    @rpg.apply_modifier(n, stat: :reflexes, op: "add", value: 5, source: "charm")
    assert_equal 45, @rpg.value(n, :reflexes)
    assert_equal 1, @rpg.queued_expiries
    sleep 0.2
    # Already past: the cached value notices before the expiry task runs.
    assert_equal 15, @rpg.value(n, :reflexes)
    assert_equal 1, @rpg.expire_due
    assert_equal 0, @rpg.queued_expiries
    assert_equal ["charm"], @rpg.block(n).modifiers(:reflexes).map(&:source)
  end

  def test_limits_and_invalid_values
    boot
    n = npc
    bad = ["abc", Float::NAN, Float::INFINITY, nil, 1e13]
    bad.each { |v| assert_raises(ValidationError, v.inspect) { @rpg.set_base(n, :strength, v) } }
    assert_raises(ValidationError) { @rpg.set_base(n, :strength, -1) }
    assert_raises(ValidationError) { @rpg.set_base(n, :strength, 1001) }
    assert_raises(ValidationError) { @rpg.set_base(n, :luck, 5) }
    assert_raises(ValidationError) { @rpg.apply_modifier(n, stat: :strength, op: "percent", value: -101) }
    assert_raises(ValidationError) { @rpg.apply_modifier(n, stat: :strength, op: "mult", value: -2) }
    assert_raises(ValidationError) { @rpg.apply_modifier(n, stat: :strength, op: "pow", value: 2) }
    assert_raises(ValidationError) { @rpg.apply_modifier(n, stat: :strength, value: 1, source: "bad source!") }
    assert_raises(ValidationError) { @rpg.apply_modifier(n, stat: :strength, value: 1, category: "nonsense") }
    # Effective values are clamped to the statistic's range.
    @rpg.apply_modifier(n, stat: :strength, op: "add", value: 5000, source: "a")
    assert_equal 1000, @rpg.value(n, :strength)
    @rpg.apply_modifier(n, stat: :strength, op: "add", value: -9000, source: "a")
    assert_equal 0, @rpg.value(n, :strength)
    @rpg.progress(n, :speed, 5000)
    assert_equal 1000, @rpg.value(n, :speed, :natural)
  end

  def test_ranks_natural_effective_and_transitions
    boot
    n = npc
    events = []
    @engine.events.subscribe(:stat_rank_changed, owner: :test) { |e| events << [e[:stat], e[:kind], e[:from], e[:to], e[:promoted]] }
    @rpg.set_base(n, :perception, 49)
    events.clear
    @rpg.progress(n, :perception, 1)
    assert_equal [["perception", :natural, "D+", "C", true], ["perception", :effective, "D+", "C", true]], events
    events.clear
    @rpg.apply_modifier(n, stat: :perception, op: "add", value: 100, source: "eagle", duration: 60)
    assert_equal [["perception", :effective, "C", "A", true]], events, "a temporary modifier changes only the effective rank"
    assert_equal "C", @rpg.rank(n, :perception, :natural).name
    events.clear
    @rpg.remove_modifiers(n, source: "eagle")
    assert_equal [["perception", :effective, "A", "C", false]], events, "demotion"
    # A statistic may use a different ladder.
    pack("lv", "configure_statistic :intelligence, ranks: :levels\n")
    @engine.loader.load_pack("lv")
    @rpg.set_base(n, :intelligence, 35)
    assert_equal "Level 4", @rpg.rank(n, :intelligence).name
    assert_equal "C", @rpg.rank(n, :perception, :natural).name, "other statistics keep their ladder"
  end

  # -- entities ------------------------------------------------------------------------

  def test_prototype_defaults_overrides_and_optional_statistics
    boot
    n = npc({ "strength" => 300, "intelligence" => nil })
    b = @rpg.block(n)
    refute_nil b, "an NPC with prototype statistics has them"
    assert_equal 300, b.natural(:strength)
    refute b.has?(:intelligence), "null in the prototype: this NPC lacks it"
    assert_equal EIGHT - ["intelligence"], b.ids
    assert_nil n.to_h["stats"], "nothing of its own to save"
    @rpg.set_base(n, :strength, 120)
    assert_equal 120, @rpg.value(n, :strength)
    # The prototype's default changes: overridden NPCs keep theirs, others follow.
    other = @world.spawn(n.proto_id, into: @world.room("sanctum:hall"))
    proto = @world.prototype(n.proto_id)
    proto["stats"] = { "strength" => 500 }
    @rpg.definitions_changed!
    assert_equal [120, 500], [@rpg.value(n, :strength), @rpg.value(other, :strength)]
    @rpg.transaction(n) { |tx| tx.clear_base(:strength) }
    assert_equal 500, @rpg.value(n, :strength)
    # NPCs without prototype statistics have none until given some.
    plain = npc
    assert_nil @rpg.block(plain)
    @rpg.ensure_stats(plain, speed: 80)
    assert_equal [80, 10], [@rpg.value(plain, :speed), @rpg.value(plain, :strength)]
    @rpg.transaction(plain) { |tx| tx.omit(:durability) }
    refute @rpg.block(plain).has?(:durability)
  end

  def test_characters_get_starting_values_and_hooks
    pack("start", <<~RUBY)
      starting_stats { |entity, api| entity.is_a?(YamiMUD::Character) ? { strength: 14 } : {} }
      progression_rule do |entity, stat, amount, api|
        next false if stat == "intelligence"
        stat == "speed" ? amount * 2 : amount
      end
    RUBY
    boot(%w[example rpg start])
    c = character
    @rpg.ensure_stats(c)
    assert_equal [14, 10], [@rpg.value(c, :strength), @rpg.value(c, :speed)]
    assert_equal 14.0, c.to_h.dig("stats", "base", "strength"), "players keep their own base values"
    @rpg.progress(c, :speed, 3)
    assert_equal 16, @rpg.value(c, :speed), "doubled by the pack's progression rule"
    e = assert_raises(ValidationError) { @rpg.progress(c, :intelligence, 1) }
    assert_match(/cannot progress/, e.message)
  end

  # (1.0.6) A resource NPCs get by default makes any read of a new
  # character open an empty block; the starting values (and every
  # starting_stats hook) must still be applied once, and never again.
  def test_starting_values_apply_when_npcs_have_resources_by_default
    pack("start", <<~RUBY)
      rpg_resource :rage, abbrev: "RG", max: 100, start: 0, npcs: true
      starting_stats { |entity, api| entity.is_a?(YamiMUD::Character) ? { strength: entity["picked"].to_i } : {} }
    RUBY
    boot(%w[example rpg start])
    c = Character.new(id: "c-pick", name: "Pick", account_name: "pick")
    c["picked"] = 17
    refute_nil @rpg.block(c), "read before it was ever set up: an empty block"
    @engine.events.publish(:character_created, character: c)
    assert_equal 17, @rpg.value(c, :strength), "the hook's value, not the default"
    assert_equal 17.0, c.to_h.dig("stats", "base", "strength")
    @rpg.set_base(c, :strength, 12)
    @rpg.ensure_stats(c)
    assert_equal 12, @rpg.value(c, :strength), "a character set up once is never reset"
  end

  def test_transactions_are_all_or_nothing
    boot
    n = npc
    @rpg.set_base(n, :strength, 50)
    before = n.to_h["stats"]
    assert_raises(ValidationError) do
      @rpg.transaction(n) do |tx|
        tx.set_base(:strength, 70)
        tx.apply(stat: :speed, op: "add", value: 3, source: "x")
        tx.set_base(:speed, 99_999) # out of range: everything above is undone
      end
    end
    assert_equal before, n.to_h["stats"]
    assert_equal 50, @rpg.value(n, :strength)
    assert_empty @rpg.block(n).modifiers
    # A handler that keeps changing statistics is stopped after a few rounds
    # (the change that started it stands).
    @engine.events.subscribe(:stat_changed, owner: :test) { |e| @rpg.progress(e[:entity], :speed, 1) if e[:stat] == "speed" }
    @rpg.progress(n, :speed, 1)
    @engine.events.unsubscribe_owner(:test)
    assert @rpg.value(n, :speed).between?(11, 10 + RPG::Library::HOOK_DEPTH), "stopped after a bounded number of changes"
  end

  def test_bulk_changes
    boot
    npcs = Array.new(50) { npc({ "strength" => 20 }, key: "g#{_1}") }
    done, failed = @rpg.bulk(npcs + [npc]) { |tx, _e| tx.apply(stat: :strength, op: "percent", value: 50, source: "blessing") }
    assert_equal [51, []], [done, failed]
    assert(npcs.all? { |x| @rpg.value(x, :strength) == 30 })
  end

  def test_cache_invalidation
    boot
    n = npc({ "strength" => 40 })
    count = -> { @rpg.stats[:calculations] }
    @rpg.value(n, :strength)
    c0 = count.()
    100.times { @rpg.value(n, :strength) }
    assert_equal c0, count.(), "cached reads compute nothing"
    @rpg.apply_modifier(n, stat: :speed, op: "add", value: 1, source: "x")
    c0 = count.()
    @rpg.value(n, :strength)
    assert_equal c0, count.(), "a change to speed leaves strength cached"
    @rpg.apply_modifier(n, stat: :strength, op: "add", value: 1, source: "x")
    assert_equal 41, @rpg.value(n, :strength)
    assert_operator count.(), :>, c0
    c1 = count.()
    @rpg.rebuild! # new definitions version
    @rpg.value(n, :strength)
    assert_operator count.(), :>, c1
  end

  # -- persistence ---------------------------------------------------------------------

  def test_saved_form_persistence_policies_and_lineage
    boot
    n = npc
    @rpg.transaction(n) do |tx|
      tx.set_base(:strength, 20)
      tx.apply(stat: :strength, op: "add", value: 1, source: "perm", persistence: "permanent")
      tx.apply(stat: :strength, op: "add", value: 2, source: "timed", duration: 3600)
      tx.apply(stat: :strength, op: "add", value: 4, source: "sess", persistence: "session")
      tx.apply(stat: :strength, op: "add", value: 8, source: "trans", persistence: "transient")
    end
    assert_equal 35, @rpg.value(n, :strength)
    saved = JSON.parse(JSON.generate(n.to_h))["stats"]
    assert_equal %w[perm sess timed], saved["mods"].map { |m| m["src"] }.sort, "transient modifiers are not saved"
    reload = lambda do |data, lineage|
      copy = Mobile.from_h(n.to_h.merge("id" => "n-copy#{rand(1e6)}", "stats" => data))
      @rpg.adopt_lineage(lineage)
      @world.register(copy)
      @rpg.value(copy, :strength)
    end
    assert_equal 27, reload.(saved, @rpg.lineage), "copyover (same lineage): session modifiers stay"
    assert_equal 23, reload.(saved, SecureRandom.hex(8)), "cold start: session modifiers are gone"
    expired = JSON.parse(JSON.generate(saved))
    expired["mods"].find { |m| m["src"] == "timed" }["exp"] = Time.now.to_f - 1
    assert_equal 21, reload.(expired, SecureRandom.hex(8)), "expired while the server was down"
  end

  def test_migration_of_legacy_data
    pack("legacy", <<~RUBY)
      migrate_stats do |entity, data, from, api|
        next data unless from.zero? && entity["str"]
        data.merge("base" => { "strength" => entity["str"] })
      end
    RUBY
    boot(%w[example rpg legacy])
    n = npc
    n["str"] = 66
    n.stats = { "base" => { "speed" => 30 } } # saved without a version (format 0)
    assert_equal 66, @rpg.value(n, :strength)
    assert_equal RPG::StatBlock::VERSION, n.to_h.dig("stats", "v")
    assert_equal 1, @rpg.stats[:migrated]
    # Unknown keys from a newer library are kept.
    m = npc
    m.stats = { "v" => 1, "base" => { "speed" => 3 }, "future" => { "x" => 1 } }
    @rpg.set_base(m, :speed, 4)
    assert_equal({ "x" => 1 }, m.to_h.dig("stats", "future"))
    assert_operator Migrator::CURRENT, :>=, 5
  end

  def test_studio_records_refine_pack_definitions
    boot
    recs = { "statistic" => { "strength" => { "name" => "Might", "max" => 2000 }, "luckless" => { "name" => "Grit", "abbrev" => "GRT" },
                              "intelligence" => { "enabled" => false } },
             "stat_policy" => { "default" => { "rounding" => "floor" } } }
    @world.geography.records.merge!(recs)
    @rpg.rebuild!
    d = @rpg.defs
    assert_equal ["Might", 2000.0, "rpg+studio"], [d.stat("strength").name, d.stat("strength").max, d.stat("strength").origin]
    assert_equal "Grit", d.stat("luckless").name
    assert_nil d.stat("intelligence")
    assert_equal "floor", d.policy.rounding
    assert_equal({ "statistic:strength" => "changed", "statistic:luckless" => "added", "statistic:intelligence" => "removed" }, d.overridden)
    # A draft that breaks things is caught before publishing.
    bad = { "statistic" => { "strength" => { "min" => 5000 } }, "stat_modifier" => { "m" => { "stat" => "zzz", "value" => 1 } } }
    probs = @rpg.check_records(bad)
    assert(probs.any? { |p| p.include?("strength: start") || p.include?("strength: min") })
    assert(probs.any? { |p| p.include?("m: unknown statistic") })
  end

  def test_prototype_stats_field_is_checked
    boot
    proto = @world.create_prototype(@area, "brute", "npc", {})
    proto["stats"] = { "strength" => "40", "intelligence" => nil }
    assert_equal({ "strength" => 40.0, "intelligence" => nil }, proto["stats"])
    assert_raises(ValidationError) { proto["stats"] = { "Bad Key" => 1 } }
    assert_raises(ValidationError) { proto["stats"] = { "strength" => "lots" } }
    assert_raises(ValidationError) { proto["stats"] = [1, 2] }
    item = @world.create_prototype(@area, "rock", "item", {})
    assert_raises(ValidationError) { item["stats"] = { "strength" => 1 } }
    # The validator compares against the definitions in force.
    proto["stats"] = { "strength" => 5000, "charisma" => 3 }
    report = Building::Validator.new(@engine).validate(@area)
    assert(report.errors.any? { |e| e.include?("brute: stats: Strength 5000.0 is outside") })
    assert(report.warnings.any? { |w| w.include?("unknown statistic charisma") })
  end

  # Guards against accidental per-read recomputation or per-tick scans
  # (generous bounds: measured values are about 1 µs and 40 µs).
  def test_performance_regressions
    boot
    npcs = Array.new(500) { |i| npc({ "strength" => i }, key: "p#{i}") }
    @rpg.bulk(npcs) { |tx, _e| 3.times { |k| tx.apply(stat: :strength, op: "add", value: k, source: "s#{k}") } }
    npcs.each { |n| @rpg.value(n, :strength) }
    calcs = @rpg.stats[:calculations]
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    20.times { npcs.each { |n| @rpg.value(n, :strength) } }
    per_read = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) / 10_000
    assert_equal calcs, @rpg.stats[:calculations], "10,000 cached reads computed nothing"
    assert_operator per_read, :<, 50e-6, "cached read took #{(per_read * 1e6).round(1)} µs"
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    npcs.each_with_index { |n, i| @rpg.apply_modifier(n, stat: :speed, op: "add", value: 1, source: "x#{i}", duration: 60) }
    per_apply = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) / npcs.size
    assert_operator per_apply, :<, 2e-3, "applying a modifier took #{(per_apply * 1e6).round} µs"
    # Expiry looks only at what is due: nothing due, nothing examined.
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    1000.times { @rpg.expire_due }
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - t, :<, 0.05, "idle expiry checks are not scans"
  end
end
