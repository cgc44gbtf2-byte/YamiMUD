# frozen_string_literal: true

require_relative "../test_helper"

# The Universal Resource System (0.12.0): definitions, independence from
# statistics, atomic operations, reservations, lazy regeneration and decay,
# capacity policies, thresholds, exertion, persistence and offline recovery.
class TestResources < Minitest::Test
  include YamiMUD

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 1_800_000_000.0
  end

  def teardown
    @engine.shutdown! if @engine && @engine.state != :stopped
    super
  end

  def pack(name, source)
    dir = File.join(@root, "content", name)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "pack.rb"), source)
  end

  def boot(packs = %w[example rpg resources], extra = {})
    cfg = Config.deep_merge({ "game" => { "content_packs" => packs, "start_room" => "sanctum:hall" } }, extra)
    @engine = Engine.new(build_config(@root, cfg)).boot!
    @rpg = @engine.rpg
    @rpg.clock = -> { @t }
    @world = @engine.world
    @area = @world.areas["sanctum"]
    @engine
  end

  def later(seconds) = @t += seconds

  def npc(data = {}, key: "golem#{@n = (@n || 0) + 1}")
    proto = @world.create_prototype(@area, key, "npc", { "name" => "a golem" }.merge(data))
    @world.spawn(proto.id, into: @world.room("sanctum:hall"))
  end

  def character(name = "Tess")
    c = Character.new(id: "c-#{name.downcase}", name: name, account_name: name.downcase)
    @world.place_character(c, @world.room("sanctum:hall"))
    @rpg.ensure_stats(c)
    c
  end

  def val(e, r) = @rpg.resource_value(e, r)
  def max(e, r) = @rpg.resource_max(e, r)

  # -- definitions and independence ------------------------------------------------

  def test_three_default_resources
    boot
    d = @rpg.defs
    assert_empty d.problems
    assert_equal %w[health stamina energy], d.resource_ids
    assert_equal %w[HP STA ENG], d.resources.values.map(&:abbrev)
    c = character
    assert_equal [100.0, 100.0, 100.0], %w[health stamina energy].map { |r| val(c, r) }
    assert_equal "health", d.find_resource("hp").id
    assert_equal "energy", d.find_resource("Energy").id
  end

  def test_resources_are_independent_of_statistics
    boot
    c = character
    @rpg.set_base(c, :durability, 900)
    @rpg.set_base(c, :strength, 900)
    @rpg.set_base(c, :speed, 900)
    @rpg.set_base(c, :energy_control, 900)
    @rpg.set_base(c, :ability_output, 900)
    assert_equal 100.0, max(c, :health), "Durability does not set health"
    assert_equal 100.0, max(c, :stamina), "STR/SPD/DUR do not set stamina"
    assert_equal 100.0, max(c, :energy), "Energy Control / Ability Output do not set energy capacity"
    @rpg.consume(c, :stamina, 10)
    later(1)
    assert_in_delta 90.0, val(c, :stamina), 0.001, "nor its recovery (2 s delay)"
  end

  def test_resources_without_statistics_and_statistics_without_resources
    boot(%w[example resources])
    assert @rpg.enabled?
    assert_empty @rpg.defs.stats
    c = character
    assert_equal 100.0, val(c, :health)
    assert_nil @rpg.sheet(c)&.first
    @engine.shutdown!
    boot(%w[example rpg])
    c = character("Ula")
    assert_nil val(c, :health) rescue assert_raises(ValidationError) { val(c, :health) }
    assert_equal 10.0, @rpg.value(c, :strength)
  end

  def test_custom_resources_from_a_pack
    pack("mystic", <<~RUBY)
      regen_policy :meditation, rate: 1, requires: %w[resting]
      rpg_resource :mana do
        name "Mana"; abbrev "MP"; max 50; start "40%"; decimals 1; color "blue"
        regen :meditation
        threshold :empty, below: 5, restrict: %w[cast], message: "Your mana is gone."
        cost :cast, 8
      end
      rpg_resource :rage, abbrev: "RG", max: 100, start: 0, npcs: true
      rpg_resource :hunger, max: 100, regen: :hungry
      regen_policy :hungry, decay: 0.01
      rename_rpg_resource :energy, "Chakra", abbrev: "CHK"
    RUBY
    boot(%w[example rpg resources mystic])
    assert_empty @rpg.defs.problems
    d = @rpg.defs
    assert_equal "Chakra", d.resource("energy").name
    assert_equal %w[health stamina energy mana rage hunger], d.resource_ids
    c = character
    assert_equal 20.0, val(c, :mana)
    assert_nil val(npc, :mana), "players only by default"
    assert_equal 0.0, val(npc, :rage), "npcs: true"
    later(100)
    assert_equal 20.0, val(c, :mana), "meditation only while resting"
    assert_in_delta 99.0, val(c, :hunger), 1e-6, "decay"
  end

  def test_definition_validation
    pack("bad", "rpg_resource :a, max: 0\n")
    boot(%w[example resources bad])
    assert_nil @rpg.defs.resource("a"), "a pack with an invalid resource is refused whole"
    bad = {
      "a" => { "max" => 0 }, "b" => { "max" => 10, "min" => 20 }, "c" => { "regen" => "nope" },
      "d" => { "start" => "150%" }, "e" => { "thresholds" => { "x" => { "below" => "120%" } } },
      "f" => { "capacity_policy" => "magic" }, "g" => { "max" => "lots" }, "h" => { "costs" => { "move" => -1 } }
    }
    bad.each do |id, rec|
      problems = @rpg.check_records({ "rpg_resource" => { id => rec } })
      refute_empty problems, "#{id}: #{rec}"
    end
    { "p" => { "rate" => -1 }, "q" => { "interval" => 5 }, "r" => { "requires" => ["weather:rain"] },
      "s" => { "rate" => 1e11 }, "t" => { "environment" => { "moon" => 2 } } }.each do |id, rec|
      refute_empty @rpg.check_records({ "regen_policy" => { id => rec } }), id
    end
  end

  # -- operations -------------------------------------------------------------------

  def test_consume_restore_set
    boot
    c = character
    assert_equal 30.0, @rpg.consume(c, :stamina, 30)
    assert_equal 70.0, val(c, :stamina)
    e = assert_raises(RPG::InsufficientResource) { @rpg.consume(c, :stamina, 71) }
    assert_equal "stamina", e.resource
    assert_equal 70.0, val(c, :stamina), "nothing spent"
    assert_equal 70.0, @rpg.consume(c, :stamina, 500, partial: true)
    assert_equal 0.0, val(c, :stamina)
    assert_equal 100.0, @rpg.restore(c, :stamina, 1000), "never above the maximum"
    assert_equal 100.0, val(c, :stamina)
    @rpg.set_resource(c, :health, 42)
    assert_equal 42.0, val(c, :health)
    assert_raises(ValidationError) { @rpg.set_resource(c, :health, 101) }
    assert_raises(ValidationError) { @rpg.set_resource(c, :health, -1) }
  end

  def test_invalid_numbers_and_negative_amounts
    boot
    c = character
    [-1, Float::NAN, Float::INFINITY, "x", nil, 1e40].each do |bad|
      assert_raises(ValidationError, bad.inspect) { @rpg.consume(c, :health, bad) }
      assert_raises(ValidationError, bad.inspect) { @rpg.restore(c, :health, bad) }
    end
    assert_raises(ValidationError) { @rpg.consume(c, :luck, 1) }
    assert_equal 100.0, val(c, :health)
  end

  def test_reservations
    boot
    c = character
    @rpg.reserve(c, :energy, 60, token: "cast-1", ttl: 10)
    assert_equal 100.0, val(c, :energy), "reserved energy is still there"
    assert_raises(RPG::InsufficientResource) { @rpg.consume(c, :energy, 50) }
    e = assert_raises(RPG::InsufficientResource) { @rpg.reserve(c, :energy, 50, token: "cast-2") }
    assert_match(/\AYou do not have enough energy \(\d+ of 50\)\.\z/, e.message, "(1.0.13) in the player's words, as a consume refusal says it")
    assert_raises(ValidationError) { @rpg.reserve(c, :energy, 1, token: "cast-1") }
    @rpg.consume(c, :energy, 40)
    assert_equal 60.0, @rpg.commit_reservation(c, :energy, "cast-1")
    assert_equal 0.0, val(c, :energy)
    assert_raises(ValidationError) { @rpg.commit_reservation(c, :energy, "cast-1") }

    @rpg.set_resource(c, :energy, 100)
    @rpg.reserve(c, :energy, 30, token: "r2")
    assert_equal 30.0, @rpg.release(c, :energy, "r2")
    assert_equal 100.0, @rpg.block(c).available(:energy)
    @rpg.reserve(c, :energy, 30, token: "r3", ttl: 5)
    later(6)
    assert_equal 100.0, @rpg.block(c).available(:energy), "expired reservations free themselves"
    assert_raises(ValidationError) { @rpg.commit_reservation(c, :energy, "r3") }
    @rpg.reserve(c, :energy, 50, token: "r4")
    assert_equal 20.0, @rpg.commit_reservation(c, :energy, "r4", 20), "partial commit releases the rest"
    assert_equal 80.0, @rpg.block(c).available(:energy)
  end

  def test_atomic_transactions_across_entities
    boot
    a = character("Ann")
    b = npc({ "resources" => { "health" => { "max" => 50 } } })
    @rpg.set_resource(a, :energy, 10)
    assert_raises(RPG::InsufficientResource) do
      @rpg.atomic do |t|
        t.on(b).consume(:health, 20)
        t.on(a).consume(:stamina, 30)
        t.on(a).consume(:energy, 11) # fails: none of the above happen
      end
    end
    assert_equal [50.0, 100.0, 10.0], [val(b, :health), val(a, :stamina), val(a, :energy)]
    @rpg.atomic(by: "test") do |t|
      t.on(b).consume(:health, 20)
      t.on(a).restore(:energy, 20)
    end
    assert_equal [30.0, 30.0], [val(b, :health), val(a, :energy)]
  end

  def test_duplicate_operations_are_refused
    boot
    c = character
    @rpg.consume(c, :stamina, 10, op_id: "pay-77")
    assert_raises(RPG::ResourceService::DuplicateOperation) { @rpg.consume(c, :stamina, 10, op_id: "pay-77") }
    assert_equal 90.0, val(c, :stamina)
    assert_raises(ValidationError) { @rpg.consume(c, :stamina, 1, op_id: "bad id with spaces") }
  end

  def test_transfer_never_creates
    boot
    a = character("Ann")
    b = character("Bo")
    @rpg.set_resource(b, :energy, 90)
    assert_equal 10.0, @rpg.transfer(a, b, :energy, 40), "only what fits"
    assert_equal [90.0, 100.0], [val(a, :energy), val(b, :energy)]
    @rpg.set_resource(b, :energy, 0)
    assert_equal 20.0, @rpg.transfer(a, b, :energy, 40, rate: 0.5)
    assert_equal [50.0, 20.0], [val(a, :energy), val(b, :energy)]
    assert_raises(ValidationError) { @rpg.transfer(a, b, :energy, 10, rate: 2) }
    assert_raises(ValidationError) { @rpg.transfer(a, b, :energy, 100, exact: true) }
    assert_raises(RPG::InsufficientResource) { @rpg.transfer(a, b, :energy, 60) }
    assert_equal [50.0, 20.0], [val(a, :energy), val(b, :energy)]
  end

  # -- regeneration and decay -----------------------------------------------------

  def test_lazy_regeneration_with_delay
    boot
    c = character
    @rpg.consume(c, :stamina, 50)
    later(2)
    assert_equal 50.0, val(c, :stamina), "2 s delay after use"
    later(5)
    assert_in_delta 60.0, val(c, :stamina), 1e-6, "2/s afterwards"
    later(1000)
    assert_equal 100.0, val(c, :stamina), "never above the maximum"
    assert_equal 0, @rpg.block(c).resource_state("stamina")["v"].to_i - 50, "nothing written while recovering"
  end

  def test_interval_recovery_and_rest
    pack("ticks", <<~RUBY)
      regen_policy :pulse, interval: 10, amount: 5
      rpg_resource :focus, max: 50, start: 0, regen: :pulse
    RUBY
    boot(%w[example ticks])
    c = character
    later(9.9)
    assert_equal 0.0, val(c, :focus)
    later(0.2)
    assert_equal 5.0, val(c, :focus)
    later(25)
    assert_equal 15.0, val(c, :focus)
    @rpg.consume(c, :focus, 1) # the pulse anchor is kept
    later(5)
    assert_equal 19.0, val(c, :focus)
  end

  def test_regen_modifiers_suppression_and_environment
    pack("env", <<~RUBY)
      regen_policy :air, rate: 1, environment: { "flag:stuffy" => 0.5 }
      rpg_resource :breath, max: 100, start: 0, regen: :air
    RUBY
    boot(%w[example env])
    c = character
    later(10)
    assert_in_delta 10.0, val(c, :breath), 1e-6
    @rpg.apply_modifier(c, target: "regen", resource: :breath, op: "override", value: 0, source: "curse:silence", duration: 20)
    later(10)
    assert_in_delta 10.0, val(c, :breath), 1e-6, "suppressed"
    later(15)
    @rpg.expire_due(@t)
    later(10)
    assert_in_delta 25.0, val(c, :breath), 1e-6, "charged at 0 until it expired (20 s after it began), then 1/s"
    c.set_flag("stuffy")
    @rpg.resettle(c)
    later(10)
    assert_in_delta 30.0, val(c, :breath), 1e-6, "environment factor"
    @rpg.apply_modifier(c, target: "regen", resource: :breath, op: "mult", value: 4, source: "potion")
    later(10)
    assert_in_delta 50.0, val(c, :breath), 1e-6
  end

  def test_decay_and_explicit_pulses
    boot
    c = character
    @rpg.apply_modifier(c, target: "decay", resource: :energy, op: "add", value: 2, source: "leak")
    later(10)
    assert_in_delta 100.0 - 20 + 2.5, val(c, :energy), 1e-6, "decay 2/s, recovery 0.25/s"
    @rpg.remove_modifiers(c, source: "leak")
    @rpg.apply_decay(c, :energy, 1) # no decay left
    v = val(c, :energy)
    assert_in_delta 2.5, @rpg.apply_regeneration(c, :energy, 10), 1e-6
    assert_in_delta v + 2.5, val(c, :energy), 1e-6
  end

  # -- capacity -------------------------------------------------------------------

  def test_capacity_policies
    pack("caps", <<~RUBY)
      rpg_resource :keep, max: 100, capacity_policy: :value
      rpg_resource :pct, max: 100, capacity_policy: :percent
      rpg_resource :diff, max: 100, capacity_policy: :difference
    RUBY
    boot(%w[example caps])
    c = character
    %w[keep pct diff].each { |r| @rpg.set_resource(c, r, 50) }
    %w[keep pct diff].each { |r| @rpg.modify_max(c, r, base: 200) }
    assert_equal [50.0, 100.0, 150.0], %w[keep pct diff].map { |r| val(c, r) }
    %w[keep pct diff].each { |r| @rpg.apply_modifier(c, target: "max", resource: r, op: "percent", value: -50, source: "weak") }
    assert_equal [100.0] * 3, %w[keep pct diff].map { |r| max(c, r) }
    assert_equal [50.0, 50.0, 50.0], %w[keep pct diff].map { |r| val(c, r) }
    @rpg.remove_modifiers(c, source: "weak")
    assert_equal [50.0, 100.0, 150.0], %w[keep pct diff].map { |r| val(c, r) }
    @rpg.modify_max(c, :keep, add_progression: 25)
    assert_equal 225.0, max(c, :keep)
    @rpg.modify_max(c, :keep, base: false, progression: 0)
    assert_equal 100.0, max(c, :keep)
    assert_raises(ValidationError) { @rpg.modify_max(c, :keep, base: -5) }
  end

  def test_optional_statistic_links
    pack("linked", <<~RUBY)
      capacity_rule { |e, res, natural, api| res == "health" ? natural + api.rpg.value(e, :durability).to_f * 2 : natural }
      cost_rule { |e, res, act, amt, api| res == "stamina" && act == "move" ? amt / 2 : amt }
    RUBY
    boot(%w[example rpg resources linked])
    c = character
    assert_equal 120.0, max(c, :health), "100 + DUR 10 x 2: only because a pack says so"
    @rpg.set_base(c, :durability, 50)
    assert_equal 200.0, max(c, :health)
    assert_equal({ "stamina" => 0.5 }, @rpg.exertion_costs(c, "move"))
  end

  # -- thresholds and restrictions -------------------------------------------------

  def test_thresholds_events_and_restrictions
    boot
    c = character
    seen = []
    @engine.events.subscribe(:resource_threshold) { |e| seen << [e[:resource], e[:threshold], e[:entered]] }
    @rpg.consume(c, :stamina, 10) # baseline
    @rpg.consume(c, :stamina, 85)
    assert_includes seen, ["stamina", "winded", true]
    assert_includes @rpg.resource_flags(c), "winded"
    @rpg.consume(c, :stamina, 5)
    assert_includes seen, ["stamina", "exhausted", true]
    assert_equal "exhausted", @rpg.restriction(c, "move")[1].id
    assert_nil @rpg.restriction(c, "look")
    later(3)
    @rpg.fire_thresholds(@t)
    later(10)
    @rpg.fire_thresholds(@t)
    assert_includes seen, ["stamina", "exhausted", false], "recovery crossings are scheduled, not polled"
    assert_nil @rpg.restriction(c, "move")
  end

  def test_movement_costs_stamina
    boot
    c = character
    @rpg.set_resource(c, :stamina, 0.5)
    ev = @engine.events.publish(:before_move, actor: c, from: c.room, to: c.room, exit: nil, cost: 1)
    assert ev.cancelled?
    assert_match(/exhausted|tired/i, ev.cancel_reason)
    @rpg.set_resource(c, :stamina, 10)
    ev = @engine.events.publish(:before_move, actor: c, from: c.room, to: c.room, exit: nil, cost: 3)
    refute ev.cancelled?
    @engine.events.publish(:after_move, actor: c, from: c.room, to: c.room, exit: nil, cost: 3)
    assert_equal 7.0, val(c, :stamina)
  end

  # -- entities and persistence ----------------------------------------------------

  def test_npc_prototype_resources_and_overrides
    boot
    plain = npc
    assert_nil @rpg.block(plain), "NPCs have no resources unless given"
    tough = npc({ "resources" => { "health" => { "max" => 300, "start" => "50%" }, "stamina" => 40 } })
    assert_equal [300.0, 150.0], [max(tough, :health), val(tough, :health)]
    assert_equal 40.0, max(tough, :stamina)
    assert_nil val(tough, :energy)
    refute @rpg.block(tough).has?(:strength), "resources do not give statistics"
    @rpg.modify_max(tough, :health, base: 400, by: "admin:x")
    assert_equal 400.0, max(tough, :health)
    later(10)
    assert_operator val(tough, :health), :>, 150.0, "its clock started"
  end

  def test_persistence_round_trip_and_migration
    boot
    c = character
    @rpg.consume(c, :health, 30)
    @rpg.reserve(c, :energy, 10, token: "t1")
    @rpg.modify_max(c, :stamina, base: 150)
    @rpg.apply_modifier(c, target: "max", resource: :health, op: "add", value: 50, source: "ring")
    h = c.stats_h
    assert_equal 2, h["v"]
    json = JSON.parse(JSON.generate(h))
    c2 = Character.new(id: "c-two", name: "Two", account_name: "two")
    c2.stats = json
    b = @rpg.block(c2)
    assert_in_delta val(c, :health), b.current("health"), 1e-6
    assert_equal 150.0, b.max("stamina")
    assert_equal 150.0, b.max("health")
    assert_equal 10.0, b.reserved("energy")
    old = { "v" => 1, "base" => { "strength" => 12 } }
    n = npc
    n.stats = old
    assert @rpg.block(n).stats_flag?, "v1 statistics data keeps its statistics"
  end

  def test_offline_recovery
    boot
    c = character
    @rpg.consume(c, :health, 60)
    @rpg.consume(c, :energy, 60)
    @rpg.leaving(c)
    saved = JSON.parse(JSON.generate(c.stats_h))
    later(40)
    c2 = Character.new(id: "c-tess", name: "Tess2", account_name: "tess")
    c2.stats = saved
    @world.place_character(c2, @world.room("sanctum:hall"))
    @rpg.offline_recovery(c2)
    assert_in_delta 40 + 0.5 * 34, val(c2, :health), 1e-6, "health: offline at full rate after the 6 s delay"
    assert_in_delta 40 + 0.25 * 0.5 * 36, val(c2, :energy), 1e-6, "energy: offline factor 0.5"
  end

  def test_online_only_recovery
    pack("online", <<~RUBY)
      regen_policy :live, rate: 1, offline: false
      rpg_resource :spirit, max: 100, start: 0, regen: :live
    RUBY
    boot(%w[example online])
    c = character
    later(10)
    @rpg.leaving(c)
    saved = JSON.parse(JSON.generate(c.stats_h))
    later(1000)
    c2 = Character.new(id: "c-x", name: "Xan", account_name: "x")
    c2.stats = saved
    @world.place_character(c2, @world.room("sanctum:hall"))
    @rpg.offline_recovery(c2)
    assert_in_delta 10.0, val(c2, :spirit), 1e-6
    later(5)
    assert_in_delta 15.0, val(c2, :spirit), 1e-6
  end

  def test_records_override_pack_definitions
    boot
    recs = { "rpg_resource" => { "health" => { "max" => 250, "name" => "Vigor", "abbrev" => "VIG" },
                             "stamina" => { "enabled" => false },
                             "sanity" => { "max" => 10, "regen" => "calm" } },
             "regen_policy" => { "calm" => { "rate" => 0.1 } } }
    assert_empty @rpg.check_records(recs)
    reg = RPG::Registry.build(@rpg.flat_ops, recs)
    assert_equal %w[health energy sanity], reg.resource_ids
    assert_equal ["Vigor", 250.0], [reg.resource("health").name, reg.resource("health").max]
    refute_empty @rpg.check_records({ "rpg_resource" => { "bad" => { "max" => -1 } } })
  end
end
