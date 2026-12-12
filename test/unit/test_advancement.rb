# frozen_string_literal: true

require "test_helper"
require_relative "../advancement_support"

# Equipment advancement (0.23.0, docs/ADVANCEMENT.md): tracks, tiers,
# formulas, attribute scaling, progression resources, services, transfer,
# stacks, vehicles, lifecycle, transactions and persistence.
class TestAdvancement < Minitest::Test
  include AdvancementSupport

  def sword_for(a, n = 1)
    s = give(a, "armory:steel_sword")
    give(a, "armory:iron_ingot", n * 3) if n.positive?
    s
  end

  def dmg(item) = @g.view(item).weapon["profiles"].values.first["damage"]

  # -- definitions ------------------------------------------------------------------------------

  def test_the_example_pack_loads_clean_and_tracks_are_enhancements
    adv_boot
    assert_empty @g.defs.problems
    assert_equal %w[ascension augmentation refinement reinforce sharpen].sort, @g.defs.ids(:enhancement).sort
    t = @g.defs.enhancement("refinement")
    assert_equal [["Novice", 1, 5], ["Adept", 6, 10], ["Master", 11, 15]], @g.track_tiers(t).map { |x| [x["name"], x["min"], x["max"]] }
    assert_equal 15, @g.track_max(t)
    assert_equal 1, @g.track_max(@g.defs.enhancement("augmentation")) == 5 ? 1 : 0, "max_level wins over tiers"
  end

  def test_bad_definitions_are_refused_with_reasons
    adv_boot
    # builders' records, checked as the Studio's draft validation checks them
    records = {
      "advancement_resource" => { "goo" => { "overflow" => "convert" } },
      "enhancement" => {
        "bad_formula" => { "resources" => { "essence" => { "type" => "quadratic" } } },
        "bad_path" => { "attributes" => [{ "path" => "soul.weight", "op" => "percent", "value" => 5 }] },
        "bad_res" => { "resources" => { "nothing" => 5 } },
        "overlap" => { "tiers" => [{ "min" => 1, "max" => 5 }, { "min" => 4, "max" => 8 }] },
        "timed_res" => { "duration" => 30, "resources" => { "essence" => 5 } },
        "bad_transfer" => { "transfer" => { "compatible" => "whatever" } }
      },
      "resonance_category" => { "empty_res" => {} },
      "advancement_service" => { "lonely" => { "tracks" => ["refinement"] } }
    }
    probs = @g.check_records(records).join("\n")
    assert_match(/advancement_resource goo: overflow convert needs overflow_to/, probs)
    assert_match(/bad_formula: resources.essence.type must be one of/, probs)
    assert_match(/bad_path: attributes\[0\].path must start with one of/, probs)
    assert_match(/bad_res: resources: unknown advancement_resource nothing/, probs)
    assert_match(/overlap: tiers: tiers overlap/, probs)
    assert_match(/timed_res: a track with a duration/, probs)
    assert_match(/bad_transfer: transfer.compatible/, probs)
    assert_match(/resonance_category empty_res: needs thresholds or progressive/, probs)
    assert_match(/advancement_service lonely: needs a provider/, probs)
    reg = Gear::Registry.build(@g.flat_ops, records)
    %w[bad_formula bad_path bad_res overlap timed_res bad_transfer].each { |id| assert_nil reg.enhancement(id), "#{id} left out" }
    assert reg.enhancement("refinement"), "the rest stands"
  end

  def test_formulas_linear_exponential_stepped_table_and_custom
    pack("rules", <<~RUBY)
      advancement_formula(:doubled) { |vars, ctx| vars[:level] * 2 + (ctx[:item] ? 1000 : 0) }
    RUBY
    adv_boot(%w[rules])
    f = ->(spec, x, of = "level") { Gear::Formula.eval(spec, { of => x }, rules: @g.formula_rules) }
    assert_equal 25.0, f.({ "type" => "linear", "base" => 10, "per" => 5 }, 3)
    assert_in_delta 22.5, f.({ "type" => "exponential", "base" => 10, "factor" => 1.5 }, 3)
    assert_equal [10.0, 10.0, 10.0, 30.0, 30.0, 30.0, 50.0], (1..7).map { |x| f.({ "type" => "stepped", "base" => 10, "add" => 20, "every" => 3 }, x) }
    assert_equal [5.0, 8.0, 13.0, 13.0], (1..4).map { |x| f.({ "type" => "table", "values" => [5, 8, 13] }, x) }
    assert_equal 6.0, f.({ "type" => "custom", "rule" => "doubled" }, 3)
    assert_equal 4.0, f.({ "type" => "linear", "base" => 1, "per" => 1.4, "round" => true }, 2)
    assert_equal 3.0, f.({ "type" => "linear", "base" => 10, "per" => -5, "min" => 3 }, 4)
    assert_equal 7.0, f.({ "type" => "linear", "per" => 1, "of" => "tier" }, 7, "tier")
    assert_raises(ValidationError) { Gear::Formula.check!({ "type" => "table", "values" => [] }, "x") }
    assert_raises(ValidationError) { f.({ "type" => "custom", "rule" => "missing" }, 1) }
  end

  def test_tiers_set_materials_resources_chance_and_service
    adv_boot
    a = hero("Ana")
    s = give(a, "armory:steel_sword")
    t = @g.defs.enhancement("refinement")
    q = @g.advancement_quote(a, s, t)
    assert_equal({ "level" => 1, "tier" => "Novice" }, { "level" => q["level"], "tier" => q["tier"]["name"] })
    assert_equal [1], q["materials"].map { |m| m["qty"] }
    assert_empty q["resources"]
    Gear::ItemData.change(s) { |g| g["enh"] = { "refinement" => 5 } }
    q = @g.advancement_quote(a, s, t)
    assert_equal "Adept", q["tier"]["name"]
    assert_equal [2, 1], q["materials"].map { |m| m["qty"] }, "an iron ingot (stepped: 2 from level 6) and the tier's steel"
    assert_equal({ "essence" => 34.0 }, q["resources"], "10 + 4 × 6")
    Gear::ItemData.change(s) { |g| g["enh"] = { "refinement" => 10 } }
    q = @g.advancement_quote(a, s, t)
    assert_equal "Master", q["tier"]["name"]
    assert_in_delta 0.75, q["chance"], 1e-9, "1.3 − 0.05 × 11"
    assert_equal "level_down", q["on_failure"]
    problems, = @g.advancement_check(a, s, t)
    assert(problems.any? { |p| p.include?("needs someone who offers Master smithing") })
  end

  # -- attribute scaling --------------------------------------------------------------------------

  def test_attribute_scaling_scales_what_the_item_has_and_nothing_else
    adv_boot
    a = hero("Ana")
    s = give(a, "armory:steel_sword")
    h = give(a, "armory:mail_hauberk")
    base_dmg = dmg(s)
    base_prot = @g.view(h).armor["protection"]
    base_dur = @g.view(s).max_durability
    [s, h].each { |i| Gear::ItemData.change(i) { |g| g["enh"] = { "refinement" => 3 } } }
    assert_equal base_dmg.map { |x| (x * 1.12).round(4) }, dmg(s), "+4% a level, added up (not compounded)"
    assert_equal base_prot.transform_values { |x| (x * 1.12).round(4) }, @g.view(h).armor["protection"]
    assert_nil @g.view(s).armor, "a sword gains no protection from a percentage"
    assert_in_delta base_dur * 1.06, @g.view(s).max_durability, 1e-6
    Gear::ItemData.change(s) { |g| g["enh"] = { "refinement" => 7 } } # 5 novice levels, 2 adept (scale 1.5)
    assert_equal base_dmg.map { |x| (x * (1 + (5 * 4 + 2 * 4 * 1.5) / 100.0)).round(4) }, dmg(s), "tiers scale their levels"
    assert_equal @g.view(s).mods.size, @g.view(s).mods.size, "views are stable" # (rebuilding twice gives the same)
  end

  def test_percentages_add_multipliers_multiply_derive_and_create
    pack("scaling", <<~RUBY)
      enhancement :edge, max_level: 5, attributes: [{ path: "weapon.damage", op: :percent, value: 10 }]
      enhancement :hone, max_level: 5, attributes: [{ path: "weapon.damage", op: :percent, value: 10 },
                                                   { path: "weapon.damage", op: :mult, value: 2, total: true }]
      enhancement :ward, max_level: 3, attributes: [{ path: "armor.protection.chest", op: :add, value: 2, create: true },
                                                    { path: "props.ward", op: :derive, from: "armor.protection.chest", factor: 0.5, create: true }]
    RUBY
    adv_boot(%w[scaling])
    a = hero("Ana")
    s = give(a, "armory:steel_sword")
    base = dmg(s)
    Gear::ItemData.change(s) { |g| g["enh"] = { "edge" => 1, "hone" => 1 } }
    assert_equal base.map { |x| (x * 1.2 * 2).round(4) }, dmg(s), "two 10% → +20% (never 21%), then ×2 once"
    Gear::ItemData.change(s) { |g| g["enh"] = { "ward" => 2 } }
    v = @g.view(s)
    assert_equal({ "chest" => 4.0 }, v.armor["protection"], "created only because the track says so")
    assert_equal 2.0, v.props["ward"], "derived from the scaled protection"
    3.times { assert_equal v.props, @g.view(s).props, "no recursion: the same every time" }
  end

  # -- advancing ----------------------------------------------------------------------------------

  def test_advance_consumes_and_events_come_after_commit
    adv_boot
    a = hero("Ana")
    s = sword_for(a)
    seen = watch(:equipment_advanced, :item_enhanced, :advancement_tier_reached)
    r = @g.advance(a, s, "refinement", seed: 1)
    assert_equal "success", r["outcome"]
    assert_equal 1, lvl(s, "refinement")
    assert_equal 2, count(a, "armory:iron_ingot"), "one ingot used"
    assert_equal 1, seen[:equipment_advanced].size
    assert_equal 1, seen[:item_enhanced].size
    assert_match(/a steel sword: Refinement 1/, a.heard.last, "the first tier isn't announced at level 1")
    # in a unit that fails: nothing happened, and nothing was announced
    @eco.atomic do
      @g.advance(a, s, "refinement", seed: 1)
      raise ValidationError, "later failure"
    end
  rescue ValidationError
    assert_equal 1, lvl(s, "refinement"), "the level came back"
    assert_equal 2, count(a, "armory:iron_ingot"), "the ingot came back"
    assert_equal 1, seen[:equipment_advanced].size, "no event for what didn't happen"
  end

  def test_resources_and_money_are_taken_and_restored_together
    pack("paid", <<~RUBY)
      enhancement :gild, max_level: 3, money: { crowns: { type: :linear, base: 10, per: 10 } }, resources: { essence: 15 }
    RUBY
    adv_boot(%w[paid])
    a = hero("Ana")
    s = give(a, "armory:steel_sword")
    money(a, 100)
    @g.deposit_resource(a, "essence", 40)
    @g.advance(a, s, "gild")
    assert_equal [80, 25.0, 1], [crowns(a), essence(a), lvl(s, "gild")]
    begin
      @eco.atomic do
        @g.advance(a, s, "gild")
        raise ValidationError, "no"
      end
    rescue ValidationError
      nil
    end
    assert_equal [80, 25.0, 1], [crowns(a), essence(a), lvl(s, "gild")], "money, essence and level all back"
    @g.advance(a, s, "gild")
    assert_equal [50, 10.0, 2], [crowns(a), essence(a), lvl(s, "gild")]
    err = assert_raises(ValidationError) { @g.advance(a, s, "gild") }
    assert_match(/You need 15 Essence \(you have 10\)/, err.message)
    assert_equal [50, 10.0, 2], [crowns(a), essence(a), lvl(s, "gild")], "a refused advancement takes nothing"
  end

  def test_failure_consequences
    pack("risky", <<~RUBY)
      enhancement :gamble, max_level: 5, chance: 0.0, on_failure: :level_down, uses_capacity: false
      enhancement :doom, max_level: 5, chance: 0.0, on_failure: :destroy, uses_capacity: false
      enhancement :gentle, max_level: 5, chance: 0.0, on_failure: :none, materials: [{ item: "armory:iron_ingot", qty: 1 }], uses_capacity: false
    RUBY
    adv_boot(%w[risky])
    a = hero("Ana")
    s = sword_for(a)
    Gear::ItemData.change(s) { |g| g["enh"] = { "gamble" => 2 } }
    seen = watch(:advancement_failed)
    r = @g.advance(a, s, "gamble")
    assert_equal ["level_down", 1], [r["outcome"], lvl(s, "gamble")]
    @g.advance(a, s, "gentle")
    assert_equal 3, count(a, "armory:iron_ingot"), "on_failure none keeps the materials"
    @g.advance(a, s, "doom")
    refute s.world, "destroyed when the unit committed"
    assert_equal %w[level_down failed destroyed], seen[:advancement_failed].map { |e| e[:outcome] }
  end

  def test_nested_savepoints_keep_what_succeeded
    adv_boot
    a = hero("Ana")
    s1 = sword_for(a)
    s2 = give(a, "armory:steel_sword")
    seen = watch(:equipment_advanced)
    @eco.atomic do
      @g.advance(a, s1, "refinement", seed: 1)
      begin
        @eco.atomic do
          @g.advance(a, s2, "refinement", seed: 1)
          @eco.atomic { @g.deposit_resource(a, "essence", 10) }
          raise ValidationError, "inner"
        end
      rescue ValidationError
        nil
      end
      assert_equal 0, essence(a), "the innermost savepoint went with its parent"
    end
    assert_equal [1, 0], [lvl(s1, "refinement"), lvl(s2, "refinement")]
    assert_equal 2, count(a, "armory:iron_ingot")
    assert_equal 1, seen[:equipment_advanced].size
  end

  # Found by the randomized test: goods an outer unit set aside were chosen
  # again as materials inside a savepoint; when it failed, the split-off
  # part went back to the stack and the outer unit spent one ingot less.
  def test_goods_set_aside_are_not_chosen_again_inside_the_unit
    pack("again", <<~RUBY)
      enhancement :spark, max_level: 5, uses_capacity: false, chance: 0.0, on_failure: :materials,
                          materials: [{ item: "armory:iron_ingot", qty: 1 }]
    RUBY
    adv_boot(%w[again])
    a = hero("Ana")
    s1 = sword_for(a, 0)
    s2 = give(a, "armory:mail_hauberk")
    give(a, "armory:iron_ingot", 2) # (exactly what the outer advancement takes: the whole stack is set aside)
    give(a, "armory:steel_ingot", 1)
    @g.deposit_resource(a, "essence", 100)
    Gear::ItemData.change(s1) { |g| g["enh"] = { "refinement" => 6 } } # (adept: 2 ingots, a steel ingot, essence)
    inner = nil
    @eco.atomic do
      @g.advance(a, s1, "refinement", seed: 1)
      begin
        @eco.atomic do
          @g.advance(a, s2, "spark", seed: 1) # wants an ingot: none is free
          raise ValidationError, "inner"
        end
      rescue ValidationError => e
        inner = e.message
      end
    end
    assert_match(/You are missing .*iron ingot/, inner, "the set-aside ingots aren't offered again")
    assert_equal 0, count(a, "armory:iron_ingot"), "both spent, exactly once"
    assert_equal 7, lvl(s1, "refinement")
  end

  # -- services -------------------------------------------------------------------------------------

  def test_master_tier_needs_a_service_npc_station_or_qualified_player
    adv_boot
    a = hero("Ana")
    s = give(a, "armory:steel_sword")
    give(a, "armory:iron_ingot", 20)
    give(a, "armory:steel_ingot", 10)
    @g.deposit_resource(a, "essence", 1000)
    Gear::ItemData.change(s) { |g| g["enh"] = { "refinement" => 10 } }
    @world.move_actor(a, @world.room("armory:smithy"))
    err = assert_raises(ValidationError) { @g.advance(a, s, "refinement", seed: 1) }
    assert_match(/needs someone who offers Master smithing/, err.message)
    @world.move_actor(a, room)
    svc, provider = @g.find_service(a, @g.defs.enhancement("refinement"))
    assert_equal "master_smithing", svc.id
    assert_includes ["forgehall:master_smith", "forgehall:runeforge"], provider.proto_id
    r = @g.advance(a, s, "refinement", seed: 1)
    assert_equal 11, r["level"]
    q = @g.advancement_quote(a, s, @g.defs.enhancement("refinement"), service: svc)
    assert_in_delta 0.75, q["chance"], 1e-9, "1.3 − 0.05 × 12 + 0.05 for the master"
    # a qualified player is their own master
    b = hero("Bram", "armory:smithy", stats: { strength: 80 })
    assert_equal [svc.id, b], @g.find_service(b, @g.defs.enhancement("refinement")).then { |x, p| [x.id, p] }
  end

  def test_service_fees_go_to_the_provider_or_leave_the_economy
    pack("fees", <<~RUBY)
      advancement_service :quick_hone, tracks: %w[refinement], npcs: %w[forgehall:master_smith], fee: { crowns: 12 }
    RUBY
    adv_boot(%w[fees])
    a = hero("Ana")
    s = sword_for(a)
    money(a, 50)
    @g.advance(a, s, "refinement", service: "quick_hone", seed: 1)
    assert_equal 38, crowns(a)
    err = assert_raises(ValidationError) { @g.advance(a, s, "refinement", service: "nobody") }
    assert_match(/Nobody here offers/, err.message)
  end

  # -- resources ------------------------------------------------------------------------------------

  def test_balances_capacity_overflow_storage_and_conversion
    pack("overflow", <<~RUBY)
      advancement_resource :spark, capacity: 10, overflow: :cap
      advancement_resource :mote, capacity: 10, overflow: :convert, overflow_to: :spark, conversions: { spark: 2 }
    RUBY
    adv_boot(%w[overflow])
    a = hero("Ana")
    seen = watch(:advancement_resource_stored, :advancement_resource_consumed)
    assert_equal 30.0, @g.deposit_resource(a, "essence", 30, source: "quest")
    assert_raises(ValidationError) { @g.deposit_resource(a, "essence", 1000) } # refuse: past 1000
    assert_equal 30.0, essence(a), "a refused deposit stores nothing"
    assert_equal 10.0, @g.deposit_resource(a, "spark", 25), "cap: what fits"
    assert_equal 10.0, @g.resource_balance(a, "spark")
    @g.withdraw_resource(a, "spark", 10)
    assert_equal 10.0 + 4.0, @g.deposit_resource(a, "mote", 12), "10 motes, 2 over → 4 sparks"
    assert_equal [10.0, 4.0], [@g.resource_balance(a, "mote"), @g.resource_balance(a, "spark")]
    jar = give(a, "forgehall:soul_jar")
    @g.transfer_resource(a, a, jar, "essence", 20)
    assert_equal [10.0, 20.0], [essence(a), essence(jar)]
    sword = give(a, "armory:steel_sword")
    err = assert_raises(ValidationError) { @g.transfer_resource(a, a, sword, "essence", 1) }
    assert_match(/can't hold Essence/, err.message)
    assert_equal 5.0, @g.convert_resource(a, "essence", "ember", 10), "at the conversion rate 0.5"
    assert_equal [0.0, 5.0], [essence(a), @g.resource_balance(a, "ember")]
    assert_raises(ValidationError) { @g.convert_resource(a, "ember", "essence", 1) } # no such conversion
    assert(seen[:advancement_resource_stored].any? { |e| e[:source] == "quest" })
    refute_empty seen[:advancement_resource_consumed]
  end

  def test_items_draw_on_their_own_store_first
    pack("cheap", <<~RUBY)
      enhancement :infuse, max_level: 3, resources: { essence: 30 }, applies: %w[container]
    RUBY
    adv_boot(%w[cheap])
    a = hero("Ana")
    jar = give(a, "forgehall:soul_jar")
    @g.deposit_resource(jar, "essence", 20)
    @g.deposit_resource(a, "essence", 50)
    @g.advance(a, jar, "infuse")
    assert_equal [0.0, 40.0], [essence(jar), essence(a)], "20 from the jar, 10 from Ana"
  end

  def test_consumables_and_optional_experience_conversion
    pack("xp", <<~RUBY)
      configure_advancement_resource :ember, experience: { resource: :stamina, rate: 0.5, min: 2 }
    RUBY
    adv_boot(%w[xp])
    a = hero("Ana")
    give(a, "forgehall:essence_shard", 3)
    @g.absorb(a, a.items.find { |i| i.proto_id == "forgehall:essence_shard" })
    assert_equal [25.0, 2], [essence(a), count(a, "forgehall:essence_shard")]
    assert_raises(ValidationError) { @g.convert_experience(a, "essence", 10) } # essence has no conversion
    before = @rpg.resource_value(a, :stamina).to_f
    assert_equal 5.0, @g.convert_experience(a, "ember", 10)
    assert_in_delta before - 10, @rpg.resource_value(a, :stamina).to_f, 1e-6
    assert_raises(ValidationError) { @g.convert_experience(a, "ember", 1) } # under the minimum
    @g.deposit_resource(a, "essence", 975)
    shard = a.items.find { |i| i.proto_id == "forgehall:essence_shard" }
    assert_raises(ValidationError) { @g.absorb(a, shard) } # full: refused
    assert_equal 2, count(a, "forgehall:essence_shard"), "a refused absorb uses nothing"
  end

  # -- transfer ---------------------------------------------------------------------------------------

  def test_transfer_moves_levels_and_resources_with_losses
    adv_boot
    a = hero("Ana")
    s1 = give(a, "armory:steel_sword")
    s2 = give(a, "armory:iron_dagger")
    Gear::ItemData.change(s1) { |g| g["enh"] = { "refinement" => 5 }; g["advr"] = { "essence" => 100.0 } }
    q = @g.transfer_quote(s1, s2, @g.defs.enhancement("refinement"))
    assert_equal [5, 1, 4], [q["moved"], q["lost"], q["to_after"]], "20% of 5 lost"
    seen = watch(:advancement_transferred)
    @g.transfer_advancement(a, s1, s2, "refinement")
    assert_equal [0, 4], [lvl(s1, "refinement"), lvl(s2, "refinement")]
    assert_equal [0.0, 0.0, 90.0], [essence(s1), essence(s2), essence(a)], "the dagger stores nothing: 90 (10% lost) goes to Ana"
    assert_equal 1, seen[:advancement_transferred].size
    h = give(a, "armory:mail_hauberk")
    err = assert_raises(ValidationError) { @g.transfer_advancement(a, s2, h, "refinement") }
    assert_match(/aren't compatible/, err.message)
    err = assert_raises(ValidationError) { @g.transfer_advancement(a, s2, s2, "refinement") }
    assert_match(/two different items/, err.message)
    Gear::ItemData.change(s1) { |g| g["own"] = { "mode" => "character", "id" => "Bram" } }
    err = assert_raises(ValidationError) { @g.transfer_advancement(a, s2, s1, "refinement") }
    assert_match(/bound to someone else/, err.message)
  end

  def test_transfer_with_destruction_and_fee_is_all_or_nothing
    pack("xfer", <<~RUBY)
      enhancement :bond, max_level: 9, transfer: { allowed: true, compatible: :any, destroy_source: true, fee: { crowns: 30 } }
    RUBY
    adv_boot(%w[xfer])
    a = hero("Ana")
    s1 = give(a, "armory:steel_sword")
    s2 = give(a, "armory:mail_hauberk")
    Gear::ItemData.change(s1) { |g| g["enh"] = { "bond" => 4 } }
    money(a, 10)
    assert_raises(ValidationError) { @g.transfer_advancement(a, s1, s2, "bond") }
    assert s1.world
    assert_equal [4, 0, 10], [lvl(s1, "bond"), lvl(s2, "bond"), crowns(a)], "nothing moved, nothing paid"
    money(a, 30)
    @g.transfer_advancement(a, s1, s2, "bond")
    refute s1.world, "the source is consumed"
    assert_equal [4, 10], [lvl(s2, "bond"), crowns(a)]
  end

  # -- stacks, trading, collateral ------------------------------------------------------------------

  def test_stacks_split_on_advancement_and_never_merge_across_states
    pack("stacky", <<~RUBY)
      enhancement :charge, max_level: 3, applies: %w[consumable], uses_capacity: false
    RUBY
    adv_boot(%w[stacky])
    a = hero("Ana")
    give(a, "forgehall:essence_shard", 5)
    stack = a.items.find { |i| i.proto_id == "forgehall:essence_shard" }
    r = @g.advance(a, stack, "charge")
    one = @world.find(r["item"])
    refute_equal stack, one
    assert_equal [4, 1, 1], [Gear::ItemData.qty(stack), Gear::ItemData.qty(one), lvl(one, "charge")]
    @g.merge_stack(a, one)
    assert one.world, "a charged shard doesn't join plain ones"
    assert_equal 5, count(a, "forgehall:essence_shard")
    jar = give(a, "forgehall:soul_jar")
    @g.deposit_resource(jar, "essence", 10)
    refute @g.view(jar).stackable, "an item holding resources never stacks"
  end

  def test_advancement_belongs_to_the_item_through_trades_and_pledges
    adv_boot
    a = hero("Ana")
    b = hero("Bram")
    s = sword_for(a)
    @g.advance(a, s, "refinement", seed: 1)
    Gear::ItemData.change(s) { |g| g["advr"] = { "essence" => 7.0 } }
    proto_before = @world.prototype("armory:steel_sword").data.to_s
    tr = @eco.trades
    tr.invite(a, b)
    tr.invite(b, a)
    tr.offer_item(a, s)
    err = assert_raises(ValidationError) { @g.advance(a, s, "refinement") }
    assert_match(/being used|reserved|crafting/i, err.message, "offered in a trade: not advanced meanwhile")
    tr.accept(a)
    tr.accept(b)
    assert_equal b, s.location
    assert_equal [1, 7.0], [lvl(s, "refinement"), essence(s)], "levels and stored essence go with the item"
    assert_equal proto_before, @world.prototype("armory:steel_sword").data.to_s, "the prototype never changes"
    fresh = give(a, "armory:steel_sword")
    assert_equal 0, lvl(fresh, "refinement")
  end

  # -- vehicles ---------------------------------------------------------------------------------------

  def test_vehicle_components_improve_the_vehicle_not_the_pilot
    adv_boot
    a = hero("Ana")
    vs = @engine.vehicles
    core = give(a, "motorpool:fusion_core")
    t = @g.defs.enhancement("augmentation")
    assert @g.eligible?(core, t).first
    refute @g.eligible?(give(a, "armory:steel_sword"), t).first, "a sword is not a component"
    @g.deposit_resource(a, "ember", 100)
    str = stat(a, :strength)
    @g.advance(a, core, "augmentation")
    @g.advance(a, core, "augmentation")
    assert_in_delta 40 * 1.2, vs.component_data(core)["power"], 1e-6, "+10% power a level"
    assert_equal str, stat(a, :strength), "the pilot is unchanged"
    assert_equal 75.0, @g.resource_balance(a, "ember"), "10 + 15"
  end

  # -- lifecycle --------------------------------------------------------------------------------------

  def test_break_salvage_repair_and_transform
    pack("life", <<~RUBY)
      enhancement :fragile, max_level: 5, lifecycle: { on_break: :level_down }
    RUBY
    adv_boot(%w[life])
    a = hero("Ana")
    s = give(a, "armory:steel_sword")
    Gear::ItemData.change(s) { |g| g["enh"] = { "fragile" => 3, "refinement" => 4 } }
    @g.degrade(s, 10_000)
    assert_equal [2, 4], [lvl(s, "fragile"), lvl(s, "refinement")], "fragile loses a level; refinement keeps (on_break keep)"
    Gear::ItemData.change(s) { |g| g.delete("dur") }
    assert_equal 4, lvl(s, "refinement"), "repair keeps advancement"
    # transform: compatible tracks kept, stored resources moved
    jar = give(a, "forgehall:soul_jar")
    Gear::ItemData.change(jar) { |g| g["advr"] = { "essence" => 30.0 } }
    dagger = @g.transform_item(a, s, "armory:iron_dagger")
    refute s.world
    assert_equal [4, 2], [lvl(dagger, "refinement"), lvl(dagger, "fragile")], "both tracks suit a dagger (on_transform keep)"
    # salvage: stored essence × 0.8, and 25% of the refinement levels' essence (none below adept)
    @g.salvage(a, jar)
    assert_in_delta 24.0, essence(a), 1e-6
  end

  # -- persistence --------------------------------------------------------------------------------------

  def test_state_survives_a_restart_and_bonuses_are_derived_again
    adv_boot
    npc = @world.spawn("armory:bandit", into: room)
    @rpg.ensure_stats(npc, nil)
    @rpg.set_base(npc, :strength, 20)
    sword = @world.spawn("armory:steel_sword", into: npc)
    mail = @world.spawn("armory:mail_hauberk", into: npc)
    jar = @world.spawn("forgehall:soul_jar", into: npc)
    [sword, mail].each { |i| @g.change_item(i) { |g| g["enh"] = { "refinement" => 3 } } }
    @g.equip(npc, sword)
    @g.equip(npc, mail)
    @g.deposit_resource(npc, "essence", 42)
    @g.deposit_resource(jar, "essence", 12)
    info = @g.resonance(npc)["attunement"]
    assert_equal 12.5, info["points"], "sword 3 + 2 (tier) in a hand, hauberk (3 + 2) × 1.5 on the chest"
    assert_equal ["10"], info["thresholds"]
    str = stat(npc, :strength)
    dmg_before = dmg(sword)
    id = npc.id
    @engine.shutdown!
    adv_boot
    again = @world.find(id)
    assert_equal str, stat(again, :strength), "the resonance bonus is derived again (never saved)"
    assert_equal 12.5, @g.resonance(again)["attunement"]["points"]
    s2 = again.items.find { |i| i.proto_id == "armory:steel_sword" }
    j2 = again.items.find { |i| i.proto_id == "forgehall:soul_jar" }
    assert_equal [3, dmg_before], [lvl(s2, "refinement"), dmg(s2)]
    assert_equal [42.0, 12.0], [essence(again), essence(j2)]
    assert_empty @rpg.block(again).to_h.fetch("mods", []).select { |m| m["src"].to_s.start_with?("resonance:") }, "resonance bonuses are not saved"
  end

  def test_migration_to_schema_9
    store = Store.new(tmpdir)
    store.write_json("meta.json", { "schema" => 8, "snapshot_seq" => 1 })
    m = Migrator.new(store)
    assert_operator Migrator::CURRENT, :>=, 9 # (0.29.0: 10, companions; this test no longer pins the current schema)
    assert_equal (8...Migrator::CURRENT).to_a, m.migrate!
    assert_equal Migrator::CURRENT, m.schema
  end

  # -- backward compatibility -------------------------------------------------------------------------

  def test_0_13_enhancements_work_as_before
    adv_boot
    a = hero("Ana")
    s = give(a, "armory:steel_sword")
    give(a, "armory:whetstone", 3)
    before = stat(a, :strength)
    @g.equip(a, s)
    @g.enhance(a, s, "sharpen", seed: 1)
    assert_equal 1, lvl(s, "sharpen")
    assert_equal 2, count(a, "armory:whetstone")
    assert_in_delta before + 2 + 1 * @g.view(s).power, stat(a, :strength), 1e-6, "the item's +2 and sharpen's +1"
    plain = give(a, "armory:iron_dagger")
    assert @g.shareable?(plain), "an item without state still shares its prototype's view"
  end

  # -- commands -----------------------------------------------------------------------------------------

  def test_commands
    adv_boot
    a = hero("Ana")
    s = sword_for(a)
    @g.deposit_resource(a, "essence", 50)
    assert_match(/No advancement yet.*Can take: .*Refinement/m, act(a, "enhance inspect sword"))
    out = act(a, "enhance requirements sword refinement")
    assert_match(/Refinement 0 -> 1/, out)
    assert_match(/Tier: Novice/, out)
    assert_match(/Materials: 1 x an iron ingot\n/, out)
    assert_match(/You can do this now/, out)
    out = act(a, "enhance preview sword refinement")
    assert_match(/weapon\.slash\.damage: 4-9 -> 4\.16-9\.36/, out)
    refute_match(/Service:/, out, "a novice level needs no service, and none is used")
    act(a, "enhance sword refinement")
    assert_equal 1, lvl(s, "refinement")
    assert_match(/Refinement 1\/15 \(Novice\)/, act(a, "enhance inspect sword"))
    assert_match(/Essence: 50 \/ 1000/, act(a, "advancement resources"))
    assert_match(/a steel sword: Refinement 1/, act(a, "advancement"))
    give(a, "forgehall:essence_shard", 2)
    assert_match(/You absorb an essence shard: 25 Essence/, act(a, "advancement absorb shard"))
    give(a, "forgehall:soul_jar")
    assert_match(/You store 30 Essence in a soul jar/, act(a, "advancement deposit 30 essence into jar"))
    assert_match(/You draw 5 Essence from a soul jar/, act(a, "advancement withdraw 5 essence from jar"))
    assert_match(/Attunement: 0 points/, act(a, "resonance"))
    d = give(a, "armory:iron_dagger")
    out = act(a, "enhance transfer refinement from sword to dagger")
    assert_match(/Type the same with 'confirm'/, out)
    assert_equal 0, lvl(d, "refinement")
    act(a, "enhance transfer refinement from sword to dagger confirm")
    assert_equal 1, lvl(d, "refinement")
  end
end
