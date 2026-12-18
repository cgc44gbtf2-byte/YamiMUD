# frozen_string_literal: true

require "test_helper"
require_relative "../advancement_support"

# Equipment ascension (1.0.0, docs/ASCENSION.md): tiers built on
# advancement tracks, requirements and costs, attribute capacities,
# specializations, sets, resonance and ranks, appearance, reversion,
# atomic units, repeated requests, persistence and legacy items.
class TestAscension < Minitest::Test
  include AdvancementSupport

  XPACKS = %w[appearance effects ascension].freeze

  # A track of the test's own: materials and money per tier, every
  # capacity, every kind of bonus, a fee and what reverting keeps.
  OVERCLOCK = <<~RUBY
    configure_enhancement :ascension, applies: %w[jewelry] # (the example's track: not on the weapons tested here)
    ascension_track :overclock, name: "Overclock", description: "Past its specification." do
      applies %w[weapon armor]; chance 1; on_failure :none
      capacity attributes: 2, specialized: 1, sockets: 1, enchantments: 1, effects: 1, abilities: 1
      ascension_tier "Mk I", materials: [{ item: "armory:iron_ingot", qty: 2 }], money: { crowns: 100 },
                     capacity: { attributes: 1 }, mods: [{ stat: :speed, op: :add, value: 1 }],
                     attributes: [{ path: "durability", op: :percent, value: 10 }], hook: :tier_hook
      ascension_tier "Mk II", materials: [{ item: "armory:steel_ingot", qty: 1 }], money: { crowns: 200 },
                     requires: { stat: :strength, min: 50 }, item: { tracks: { refinement: 2 } },
                     capacity: { sockets: 1, effects: 1, abilities: 1 }, sockets: { gem: 1 }, enhancement_capacity: 2,
                     effects: [{ id: :overdrive, description: "Overdrive" }, { id: :surge, description: "Surge" }, { id: :flare, description: "Flare" }],
                     unlocks: %w[surge blink dash],
                     variants: [{ if: { categories: %w[armor] }, attributes: [{ path: "armor.protection.*", op: :add, value: 3 }] }]
      ascension_tier "Mk III", money: { crowns: 400 }, irreversible: true, looks: %w[ascended_flames]
      reversion allowed: true, materials: 0.5, money: 0.5, fee: { crowns: 25 },
                keep: { sockets: false, specializations: false, attributes: true, enchantments: true }
    end
    specialization :tuned, name: "Tuned", applies: %w[weapon], tracks: %w[overclock], group: :core, max_rank: 2,
                           mods: [{ stat: :perception, op: :add, value: 2 }], money: { crowns: { type: :linear, base: 0, per: 50 } },
                           materials: [{ item: "armory:iron_ingot", qty: 1 }], remove: { refund: 1, fee: { crowns: 10 } }, hook: :spec_hook
    specialization :honed, name: "Honed", applies: %w[weapon], tracks: %w[overclock], group: :core, mods: [{ stat: :speed, op: :add, value: 2 }]
    specialization :braced, name: "Braced", applies: %w[weapon], tracks: %w[overclock], mods: [{ stat: :durability, op: :add, value: 2 }],
                            replace: { refund: 0.5 }
    specialization :plated, name: "Plated", applies: %w[armor], tracks: %w[overclock], min_tier: 2
    ascension_hook(:tier_hook) { |kind, data, _api| (TestAscension::HOOKS << [kind, data[:tier]]) }
    ascension_hook(:spec_hook) { |kind, data, _api| (TestAscension::HOOKS << [kind, data[:specialization]]) }
    equipment_rank :edge, name: "Edge", measures: :weapon, applies: %w[weapon] do
      factor :base, 10; factor :per_level, 1; factor :ascension, 20; factor :specializations, { "*" => 5 }
      rank :keen, min: 30, name: "Keen"
      rank :fabled, min: 60, name: "Fabled"
    end
    resonance_category :overflow, name: "Overflow" do
      points({ per_level: 1, ascension: 10, specializations: { tuned: 3 } })
      threshold 10, name: "Spark"
      threshold 30, name: "Blaze", looks: %w[ascendant_halo]
    end
  RUBY

  HOOKS = []

  def setup
    super
    HOOKS.clear
  end

  # (1.0.9) Controlled outcomes: every roll that isn't given a seed uses
  # seed 1 (rand 0.417), so the master's 95% ascension always succeeds here
  # and no test depends on the clock. Tests of failure set another source.
  SUCCEED = 1 # rand 0.417
  FAIL = 4    # rand 0.967: above 0.95

  def adv_boot(*)
    super.tap { @g.seed_source = -> { SUCCEED } }
  end

  def oboot(extra = [])
    pack("asc_test", OVERCLOCK)
    adv_boot(XPACKS + %w[asc_test] + extra)
  end

  def smith_hero(name = "Ann", str: 80)
    hero(name, stats: { strength: str })
  end

  def overclock_ready(a, tiers = 1)
    s = give(a, "armory:steel_sword")
    give(a, "armory:iron_ingot", 2)
    give(a, "armory:steel_ingot", 1)
    money(a, 1000)
    @g.change_item(s) { |g| g["enh"] = { "refinement" => 2 } }
    tiers.times { @g.ascend(a, s, "overclock") }
    s
  end

  def tier(item, track = "overclock") = @g.ascension_tier(item, @g.defs.enhancement(track))
  def mods_of(item) = @g.view(item).mods.map { |m| [m["stat"] || m["resource"], m["value"], m["label"]] }

  # -- definitions ------------------------------------------------------------------------------

  def test_the_example_pack_loads_clean_with_named_tiers
    adv_boot(XPACKS)
    assert_empty @g.defs.problems
    t = @g.defs.enhancement("ascension")
    assert Gear.ascension_track?(t), "the advancement pack's track, given ascension tiers"
    assert_equal ["Ascension I", "Ascension II", "Ascension III"], @g.ascension_tiers(t).map { |x| x["name"] }
    assert_equal %w[Stirring Wakeful Unbound], @g.ascension_tiers(@g.defs.enhancement("awakening")).map { |x| x["name"] }
    assert_equal 3, @g.track_max(@g.defs.enhancement("awakening")), "its most level is its number of tiers"
    assert_equal "Unascended", @g.ascension_tier_label(t, 0)
    assert_includes @g.defs.ids(:specialization), "rupture"
    assert_equal %w[guarded thrifty veiled sovereign], @g.defs.set("shadowstalker")["ascension"]["thresholds"].map { |x| x["key"] }
    # without the ascension pack, the old Ascension track is an ascension
    # track too, with the policy's default names
    @engine.shutdown!
    adv_boot
    t = @g.defs.enhancement("ascension")
    assert_equal ["Ascension I", "Ascension II", "Ascension III"], @g.ascension_tiers(t).map { |x| x["name"] }
    assert_empty @g.defs.problems
  end

  def test_bad_definitions_are_refused_with_reasons
    adv_boot(XPACKS)
    records = {
      "enhancement" => {
        "bad_cap" => { "ascension" => { "capacity" => { "wings" => 2 } } },
        "bad_tier" => { "ascension" => { "tiers" => [{ "name" => "X", "speed" => 4 }] } },
        "bad_share" => { "ascension" => { "reversion" => { "allowed" => true, "money" => 2 } } },
        "bad_keep" => { "ascension" => { "reversion" => { "keep" => { "souls" => true } } } },
        "bad_rank" => { "ascension" => { "tiers" => [{ "item" => { "min_rank" => { "nope" => "gold" } } }] } },
        "timed" => { "duration" => 5, "ascension" => {} }
      },
      "equipment_specialization" => {
        "lost" => { "tracks" => ["refinement"] },
        "badsvc" => { "services" => ["nobody"] },
        "badfilter" => { "eligible" => { "props" => "edged" } }
      },
      "item_set" => {
        "s1" => { "pieces" => ["armory:steel_sword"], "bonuses" => { "1" => {} }, "ascension" => { "thresholds" => [{ "name" => "nothing" }] } },
        "s2" => { "pieces" => ["armory:steel_sword"], "bonuses" => { "1" => {} }, "ascension" => { "thresholds" => [{ "pieces" => 1, "specialization" => "nope" }] } }
      },
      "resonance_category" => { "r1" => { "points" => { "ascension" => "lots" }, "thresholds" => { "1" => {} } } },
      "equipment_rank" => { "k1" => { "factors" => { "specializations" => [] }, "ranks" => [{ "id" => "a", "min" => 0 }] } }
    }
    probs = @g.check_records(records).join("\n")
    assert_match(/bad_cap: ascension.capacity: unknown capacity wings/, probs)
    assert_match(/bad_tier: ascension.tiers\[0\]: unknown fields speed/, probs)
    assert_match(/bad_share: ascension.reversion.money is 0-1/, probs)
    assert_match(/bad_keep: ascension.reversion.keep: unknown fields souls/, probs)
    assert_match(/bad_rank: ascension tier 1: unknown equipment_rank nope/, probs)
    assert_match(/timed: an ascension track can't be a crafting job/, probs)
    assert_match(/lost: tracks: refinement is not an ascension track/, probs)
    assert_match(/badsvc: services: unknown advancement_service nobody/, probs)
    assert_match(/badfilter: eligible.props must be an object/, probs)
    assert_match(/s1: ascension.thresholds\[0\] needs pieces, points, specialization or complete/, probs)
    assert_match(/s2: ascension.thresholds\[0\].specialization: unknown nope/, probs)
    assert_match(/r1: points.ascension/, probs)
    assert_match(/k1: factors.specializations must be an object/, probs)
    assert_raises(ValidationError) { Gear.check_item!({ "ascension" => { "capacity" => { "attributes" => 99 } } }) }
    assert_raises(ValidationError) { Gear.check_item!({ "ascension" => { "tiers" => { "0" => {} } } }) }
    assert Gear.check_item!({ "ascension" => { "capacity" => { "attributes" => 9 }, "tiers" => { "2" => { "mods" => [{ "stat" => "speed", "value" => 1 }] } } } })
  end

  # -- requirements, costs and progression ------------------------------------------------------------

  def test_ascending_takes_the_tiers_materials_and_money_and_records_them
    oboot
    a = smith_hero
    s = overclock_ready(a, 0)
    seen = watch(:ascension_completed, :equipment_advanced)
    t = @g.defs.enhancement("overclock")
    _, q, = @g.advancement_check(a, s, t)
    assert_equal({ "tier" => 1, "name" => "Mk I" }, q["ascension"])
    assert_equal [["armory:iron_ingot", 2]], q["materials"].map { |m| [m["item"], m["qty"]] }
    assert_equal({ "crowns" => 100 }, q["money"])
    dur = @g.view(s).max_durability
    r = @g.ascend(a, s, "overclock")
    assert_equal [1, 1], [r["tier"], tier(s)]
    assert_equal [0, 900], [count(a, "armory:iron_ingot"), crowns(a)]
    paid = s.gear["asc"]["paid"]["overclock"]["1"]
    assert_equal [[["armory:iron_ingot", 2]], { "crowns" => 100 }], [paid["m"], paid["$"]], "what was really used, kept with the item"
    assert_equal 1, seen[:ascension_completed].size
    e = seen[:ascension_completed].first
    assert_equal ["overclock", 1, "Mk I"], [e[:track], e[:tier], e[:name]]
    assert_in_delta dur / 1.04 * 1.14, @g.view(s).max_durability, 1e-6, "a tier's attribute scaling, added to refinement's 2 × 2%"
    assert_includes mods_of(s), ["speed", 1.0, "Mk I"]
    assert_equal({ "attributes" => 3, "specialized" => 1, "sockets" => 1, "enchantments" => 1, "effects" => 1, "abilities" => 1 },
                 @g.view(s).ascension["capacity"])
    assert_equal [[:ascended, 1]], HOOKS
    # Mk II: a statistic and the item's own refinement
    weak = smith_hero("Bob", str: 20)
    s2 = overclock_ready(weak, 1)
    @g.change_item(s2) { |g| g["enh"]["refinement"] = 1 }
    problems, = @g.advancement_check(weak, s2, t)
    assert(problems.any? { |p| p.match?(/strength 50/i) }, problems.inspect)
    assert(problems.any? { |p| p.match?(/needs Refinement 2 first/) }, problems.inspect)
    err = assert_raises(ValidationError) { @g.ascend(weak, s2, "overclock") }
    assert_match(/strength|Refinement/i, err.message)
    assert_equal 1, tier(s2), "nothing happened"
  end

  def test_an_example_ascension_needs_refinement_and_a_master_and_can_fail
    adv_boot(XPACKS)
    a = smith_hero
    s = give(a, "armory:steel_sword")
    @g.deposit_resource(a, "essence", 1000, source: "admin")
    err = assert_raises(ValidationError) { @g.ascend(a, s) }
    assert_match(/Refinement 5/, err.message)
    @g.change_item(s) { |g| g["enh"] = { "refinement" => 5 } }
    seen = watch(:ascension_failed, :ascension_completed)
    r = @g.ascend(a, s, seed: 4) # (rand 0.967: above 0.95)
    assert_equal "failed", r["outcome"]
    assert_equal 1, seen[:ascension_failed].size
    assert_equal [1, "Ascension I"], [seen[:ascension_failed].first[:tier], seen[:ascension_failed].first[:name]]
    assert_equal 0, tier(s, "ascension")
    assert_equal 1000.0, essence(a), "on_failure none: nothing spent"
    r = @g.ascend(a, s, seed: 1)
    assert_equal ["success", 1], [r["outcome"], tier(s, "ascension")]
    assert_equal "master_smithing", seen[:ascension_completed].first[:service], "the master's service, found here"
    assert_equal 900.0, essence(a)
    # an achievement requirement (Gear::Conditions "achievement")
    fake = Object.new
    fake.define_singleton_method(:enabled?) { true }
    fake.define_singleton_method(:earned?) { |who, id| who.name == "Ann" && id == "forged" }
    fake.define_singleton_method(:defs) { nil }
    @engine.define_singleton_method(:achievements) { fake }
    assert Gear::Conditions.met?(@engine, a, { "achievement" => "forged" })
    ok, why = Gear::Conditions.check(@engine, smith_hero("Cid"), { "achievement" => "forged" })
    refute ok
    assert_match(/achievement forged/, why)
  end

  # -- capacities -----------------------------------------------------------------------------------

  def test_attribute_capacities_are_enforced_where_things_are_added_and_by_the_view
    oboot
    a = smith_hero
    s = overclock_ready(a, 0)
    v = @g.view(s)
    assert_equal({ "attributes" => 2, "specialized" => 1, "sockets" => 1, "enchantments" => 1, "effects" => 1, "abilities" => 1 },
                 v.ascension["capacity"], "an unascended item has the track's base capacities")
    assert_equal 1, v.ascension["used"]["attributes"], "strength"
    # an affix with a new statistic fits (2/2); a gem with another doesn't
    @g.change_item(s) { |g| g["aff"] = ["keen"] }
    assert_equal 2, @g.view(s).ascension["used"]["attributes"]
    gem = give(a, "armory:ruby")
    @g.change_item(gem) { |g| g["o"] = { "attachment" => { "type" => "gem", "mods" => [{ "stat" => "speed", "value" => 2 }] } } }
    err = assert_raises(ValidationError) { @g.attach(a, s, gem) }
    assert_match(/can hold no more attributes \(2\/2\)/, err.message)
    # (a gem put in behind its back: counted first, so the affix after it
    # is over the capacity, dormant, and gives nothing)
    @g.change_item(s) { |g| g["sock"] = [{ "type" => "gem", "item" => @g.embed(give(a, "armory:ruby")).tap { |h| h["gear"] = { "o" => { "attachment" => { "type" => "gem", "mods" => [{ "stat" => "speed", "value" => 2 }] } } } } }] }
    assert_equal ["Keen"], @g.view(s).ascension["dormant"]["attributes"]
    refute(mods_of(s).any? { |m| m[0] == "perception" })
    assert(mods_of(s).any? { |m| m[0] == "speed" })
    @g.change_item(s) { |g| g.delete("sock") }
    @g.ascend(a, s, "overclock") # Mk I: attributes 3
    @g.attach(a, s, gem)
    assert_includes mods_of(s), ["speed", 2.0, "a ruby"]
    # a second gem socket (Mk II, and room for a second attachment); a
    # prototype allowing none of its own leaves room for one
    @g.ascend(a, s, "overclock")
    assert_equal [{ "gem" => 2 }, 2], [@g.view(s).sockets, @g.view(s).ascension["capacity"]["sockets"]]
    @g.change_item(s) { |g| g["o"] = { "ascension" => { "capacity" => { "sockets" => 0 } } } }
    ruby2 = give(a, "armory:ruby")
    err = assert_raises(ValidationError) { @g.attach(a, s, ruby2) }
    assert_match(/can hold no more attachments \(1\/1\)/, err.message)
    # effects and abilities over capacity are dormant (2 each at Mk II)
    v = @g.view(s)
    assert_equal %w[overdrive surge], v.effects.map { |e| e["id"] }
    assert_equal %w[surge blink], v.unlocks
    assert_equal ["Flare"], v.ascension["dormant"]["effects"]
    assert_equal ["dash"], v.ascension["dormant"]["abilities"]
    assert_equal 2, v.capacity - @g.view(give(a, "armory:steel_sword")).capacity, "enhancement capacity, kept apart"
    @g.equip(a, s, force: true)
    assert_equal %w[blink surge], (@g.unlocks(a) & %w[surge blink dash]).sort
    # one enchantment: a second advancement track is refused, and one added
    # behind its back is dormant
    t = @g.defs.enhancement("sharpen")
    _, q, = @g.advancement_check(a, s, t)
    problems, = @g.advancement_check(a, s, t)
    assert(problems.any? { |p| p.include?("can hold no more enchantments (1/1)") }, problems.inspect)
    assert_equal 0, q["current"]
    str = mods_of(s).select { |m| m[0] == "strength" }
    @g.change_item(s) { |g| g["enh"]["sharpen"] = 2 }
    assert_equal ["Sharpen"], @g.view(s).ascension["dormant"]["enchantments"]
    assert_equal str, mods_of(s).select { |m| m[0] == "strength" }, "a dormant enchantment gives nothing"
  end

  def test_a_prototypes_own_capacity_and_tier_bonuses
    oboot
    a = smith_hero
    s = overclock_ready(a, 0)
    @g.change_item(s) do |g|
      g["o"] = { "ascension" => { "capacity" => { "attributes" => 5 }, "tiers" => { "1" => { "mods" => [{ "stat" => "reflexes", "value" => 4 }] } },
                                   "specializations" => ["honed"] } }
    end
    assert_equal 5, @g.view(s).ascension["capacity"]["attributes"]
    @g.ascend(a, s, "overclock")
    assert_equal 6, @g.view(s).ascension["capacity"]["attributes"]
    assert_includes mods_of(s), ["reflexes", 4.0, "Mk I"]
    ok, why = @g.specialization_compatible?(s, @g.defs.specialization("tuned"))
    refute ok
    assert_match(/can't take Tuned/, why)
    assert @g.specialization_compatible?(s, @g.defs.specialization("honed")).first
    @g.change_item(s) { |g| g["o"]["ascension"]["exclude"] = ["overclock"] }
    refute @g.eligible?(s, @g.defs.enhancement("overclock")).first
  end

  # -- specializations --------------------------------------------------------------------------------

  def test_specializations_apply_improve_replace_and_come_off
    oboot
    a = smith_hero
    s = give(a, "armory:steel_sword")
    tuned = @g.defs.specialization("tuned")
    ok, why = @g.specialization_compatible?(s, tuned)
    refute ok
    assert_match(/must reach Ascension I first/, why)
    s = overclock_ready(a, 1)
    give(a, "armory:iron_ingot", 3)
    seen = watch(:specialization_applied, :specialization_removed)
    assert_equal %w[braced honed tuned], (@g.specializations_for(s).map(&:id) & %w[braced honed tuned plated]).sort, "Plated is armor's"
    money_before = crowns(a)
    @g.specialize(a, s, "tuned")
    assert_equal({ "tuned" => 1 }, @g.view(s).specializations)
    assert_equal money_before - 50, crowns(a)
    assert_includes mods_of(s), ["perception", 2.0, "Tuned"]
    @g.specialize(a, s, "tuned") # rank II
    assert_equal({ "tuned" => 2 }, @g.view(s).specializations)
    assert_equal money_before - 150, crowns(a)
    assert_equal 2, mods_of(s).count { |m| m == ["perception", 2.0, "Tuned"] }, "a rank's bonuses add up"
    err = assert_raises(ValidationError) { @g.specialize(a, s, "tuned") }
    assert_match(/already at its most \(2\)/, err.message)
    # one "specialized" slot: another of a different group must name what it replaces
    err = assert_raises(ValidationError) { @g.specialize(a, s, "braced") }
    assert_match(/can hold no more specializations \(1\/1\)/, err.message)
    # (what goes is never guessed) and one of the same group replaces it
    q = @g.specialization_quote(a, s, @g.defs.specialization("honed"))
    assert_equal ["tuned"], q["replaces"], "same group"
    @g.specialize(a, s, "honed")
    assert_equal({ "honed" => 1 }, @g.view(s).specializations)
    assert_equal [["tuned", "replaced"]], seen[:specialization_removed].map { |e| [e[:specialization], e[:reason]] }
    assert_equal crowns(a), money_before - 150, "Tuned's replace policy gives nothing back"
    @g.specialize(a, s, "braced", replace: "honed")
    assert_equal({ "braced" => 1 }, @g.view(s).specializations)
    # removal: a fee and everything it cost back (Tuned: refund 1)
    @g.specialize(a, s, "tuned", replace: "braced")
    iron = count(a, "armory:iron_ingot")
    cash = crowns(a)
    rq = @g.specialization_removal_quote(a, s, tuned)
    assert_equal({ "crowns" => 10 }, rq["fee"])
    assert_equal({ "materials" => [["armory:iron_ingot", 1]], "money" => { "crowns" => 50 }, "resources" => {} }, rq["refund"].slice("materials", "money", "resources"))
    @g.unspecialize(a, s)
    assert_empty @g.view(s).specializations
    assert_equal [iron + 1, cash - 10 + 50], [count(a, "armory:iron_ingot"), crowns(a)]
    assert_equal 5, seen[:specialization_applied].size
    assert_includes HOOKS, [:applied, "tuned"]
    assert_includes HOOKS, [:removed, "tuned"]
  end

  def test_a_specialization_that_needs_a_service
    adv_boot(XPACKS)
    a = smith_hero
    s = give(a, "armory:steel_sword")
    @g.deposit_resource(a, "essence", 1000, source: "admin")
    @g.change_item(s) { |g| g["enh"] = { "refinement" => 5, "ascension" => 2 } }
    rupture = @g.defs.specialization("rupture")
    pair = @g.find_specialization_service(a, rupture)
    assert_equal "master_smithing", pair&.first&.id, "the forgehall's master offers it"
    r = @g.specialize(a, s, "rupture")
    assert_equal 1, r["rank"]
    assert_equal 850.0, essence(a)
    far = hero("Dee", "sanctum:hall", stats: { strength: 10 })
    s2 = give(far, "armory:steel_sword")
    @g.deposit_resource(far, "essence", 500, source: "admin")
    @g.change_item(s2) { |g| g["enh"] = { "refinement" => 5, "ascension" => 2 } }
    err = assert_raises(ValidationError) { @g.specialize(far, s2, "rupture") }
    assert_match(/needs someone who offers Master smithing/, err.message)
  end

  # -- sets, resonance and ranks --------------------------------------------------------------------------

  def test_sets_reward_ascended_pieces
    adv_boot(XPACKS)
    a = smith_hero
    @g.deposit_resource(a, "essence", 1000, source: "admin")
    seen = watch(:ascension_set_threshold_reached)
    pieces = %w[hood mask cloak gloves boots blade].map { |k| give(a, "armory:shadow_#{k}") }
    pieces.each { |i| @g.equip(a, i, force: true) }
    dur = stat(a, :durability)
    @g.ascend(a, pieces[0], "awakening")
    assert_equal [], @g.state(a).sets["shadowstalker"]["ascension"]["thresholds"], "one ascended piece"
    @g.ascend(a, pieces[1], "awakening")
    info = @g.state(a).sets["shadowstalker"]["ascension"]
    assert_equal [["guarded"], 2, 2], [info["thresholds"], info["pieces"], info["points"]]
    assert_equal dur + 3 + 1, stat(a, :durability), "Guarded, and Ascendance's Kindred (2 tiers × 4 points)"
    assert_equal ["guarded"], seen[:ascension_set_threshold_reached].map { |e| e[:threshold] }
    # matching specializations
    @g.specialize(a, pieces[0], "evasion")
    refute_includes @g.state(a).sets["shadowstalker"]["ascension"]["thresholds"], "veiled"
    @g.specialize(a, pieces[1], "evasion")
    assert_includes @g.state(a).sets["shadowstalker"]["ascension"]["thresholds"], "veiled"
    # the complete set at Wakeful or better: not every tier the same
    pieces.drop(2).each { |i| @g.ascend(a, i, "awakening") }
    refute_includes @g.state(a).sets["shadowstalker"]["ascension"]["thresholds"], "sovereign"
    @g.deposit_resource(a, "essence", 1000 - essence(a), source: "admin")
    pieces.each { |i| @g.ascend(a, i, "awakening") }
    @g.ascend(a, pieces[0], "awakening") # (one at Unbound)
    assert_includes @g.state(a).sets["shadowstalker"]["ascension"]["thresholds"], "sovereign"
    assert_includes @g.unlocks(a), "shadow_sovereignty"
    assert_includes @engine.appearance.visible_effects(a, a).map { |x, _| x.id }, "sovereign_shroud", "a complete set's look"
    # replace mode keeps only the last reached
    @engine.shutdown!
    pack("replace", "configure_item_set :shadowstalker, ascension: { track: :awakening, mode: :replace, thresholds: [{ pieces: 1, mods: [{ stat: :speed, value: 1 }] }, { pieces: 2, mods: [{ stat: :speed, value: 5 }] }] }\n")
    adv_boot(XPACKS + %w[replace])
    a = smith_hero
    @g.deposit_resource(a, "essence", 1000, source: "admin")
    two = %w[hood mask].map { |k| give(a, "armory:shadow_#{k}") }
    two.each { |i| @g.equip(a, i, force: true) && @g.ascend(a, i, "awakening") }
    assert_equal ["a2"], @g.state(a).sets["shadowstalker"]["ascension"]["thresholds"]
    @g.unequip(a, two[1])
    assert_equal ["a1"], @g.state(a).sets["shadowstalker"]["ascension"]["thresholds"], "one ascended piece worn: the first only"
  end

  def test_resonance_and_ranks_count_ascension_once_and_follow_every_change
    oboot
    a = smith_hero
    s = overclock_ready(a, 0)
    @g.equip(a, s, force: true)
    edge = @g.defs.rank("edge")
    score = ->(i) { @g.item_rank_score(edge, i) }
    assert_equal 12.0, score.(s), "base 10, refinement 2"
    @g.ascend(a, s, "overclock")
    assert_equal 32.0, score.(s), "+20 for the tier, and its level not counted again as a level"
    assert_equal "keen", @g.ranks(a)["edge"]["rank"]
    give(a, "armory:iron_ingot", 1)
    @g.specialize(a, s, "tuned")
    assert_equal 37.0, score.(s)
    res = @g.resonance(a)["overflow"]
    assert_equal 2 + 10 + 3.0, res["points"], "refinement levels 2, a tier 10, Tuned 3: the tier's level not again"
    assert_equal ["10"], res["thresholds"]
    @g.unequip(a, s)
    assert_nil @g.ranks(a)["edge"]&.[]("rank"), "unequipped: no weapon rank"
    @g.equip(a, s, force: true)
    assert_equal "keen", @g.ranks(a)["edge"]["rank"]
    money(a, 1000)
    @g.revert(a, s, "overclock")
    assert_equal 12.0, score.(s), "back after reverting (Tuned went with the tier: keep specializations false)"
    assert_nil @g.ranks(a)["edge"]["rank"]
  end

  # -- appearance -------------------------------------------------------------------------------------

  def test_looks_are_cosmetic_and_follow_the_appearance_rules
    adv_boot(XPACKS)
    a = smith_hero
    s = give(a, "armory:steel_sword")
    @g.deposit_resource(a, "essence", 1000, source: "admin")
    @g.change_item(s) { |g| g["enh"] = { "refinement" => 5 } }
    @g.equip(a, s, force: true)
    @g.ascend(a, s, seed: 1)
    mods1 = mods_of(s)
    str1 = stat(a, :strength)
    @g.ascend(a, s, seed: 1)
    v = @g.view(s)
    assert_equal ["ascended_runes"], v.looks
    fx = @engine.appearance.item_effects(s)
    runes = fx.find { |x| x.id == "ascended_runes" }
    assert runes, fx.map(&:id).inspect
    assert_includes runes.sources, "ascension"
    gained = mods_of(s).tally.to_a - mods1.tally.to_a
    assert_equal [[["strength", 1.0, "Ascension"], 2]], gained, "only the track's own level bonus (advancement); the tier gives a weapon looks and capacity"
    assert_equal str1 + 1, stat(a, :strength)
    card = ANSI.strip(act(a, "inspect sword"))
    assert_match(/runes pulse across it/i, card, "the item's appearance on its card")
    assert_match(/ASCENSION II/, card)
    bob = hero("Bob")
    seen = @engine.appearance.visible_effects(a, bob).map { |x, _| x.id }
    assert_includes seen, "ascended_runes", "others see it as any item effect"
    # carried in a closed pack it is not seen on its wearer
    @g.unequip(a, s)
    pack = give(a, "armory:backpack")
    @world.transfer(s, pack)
    refute_includes @engine.appearance.visible_effects(a, bob).map { |x, _| x.id }, "ascended_runes"
  end

  # -- reversion ------------------------------------------------------------------------------------------

  def test_reverting_gives_back_a_share_of_what_was_paid_and_keeps_or_removes
    oboot
    a = smith_hero
    s = overclock_ready(a, 2)
    gem = give(a, "armory:ruby")
    @g.attach(a, s, gem)
    give(a, "armory:iron_ingot", 1)
    @g.specialize(a, s, "tuned")
    cash = crowns(a)
    seen = watch(:equipment_reverted, :specialization_removed)
    pv = @g.revert_preview(a, s, "overclock")
    assert_empty pv["problems"]
    assert_equal [2, 1, "Mk II", "Mk I"], [pv["from"], pv["to"], pv["from_name"], pv["to_name"]]
    assert_equal({ "materials" => [], "money" => { "crowns" => 100 }, "resources" => {} }, pv["refund"].slice("materials", "money", "resources"), "half of Mk II's 200; half of 1 steel ingot is none")
    assert_equal({ "crowns" => 25 }, pv["fee"])
    assert_equal({}, pv["removed"], "Mk I keeps one attachment and one specialization")
    r = @g.revert(a, s, "overclock")
    assert_equal ["reverted", 1], [r["outcome"], tier(s)]
    assert_equal cash - 25 + 100, crowns(a)
    assert_equal({ "gem" => 1 }, @g.view(s).sockets)
    assert_equal 1, seen[:equipment_reverted].size
    assert_equal [2, 1], [seen[:equipment_reverted].first[:from], seen[:equipment_reverted].first[:to]]
    # to nothing: the specialization (keep false) and the gem (sockets false)
    # come off; the gem comes back whole, Tuned's cost by its own policy
    pv = @g.revert_preview(a, s, "overclock")
    assert_equal ["Tuned"], pv["removed"]["specializations"]
    rubies = count(a, "armory:ruby")
    iron = count(a, "armory:iron_ingot")
    cash = crowns(a)
    @g.revert(a, s, "overclock")
    assert_equal 0, tier(s)
    assert_empty @g.view(s).specializations
    assert_equal rubies, count(a, "armory:ruby"), "the base capacity still holds one gem"
    assert_equal iron + 1 + 1, count(a, "armory:iron_ingot"), "1 of Mk I's 2, and Tuned's 1 (refund 1)"
    assert_equal cash - 25 + 50 + 50, crowns(a), "fee, half of Mk I's 100, Tuned's 50"
    assert_equal ["tuned"], seen[:specialization_removed].map { |e| e[:specialization] }
    assert_empty s.gear["asc"]["paid"]["overclock"], "nothing left to give back twice"
    err = assert_raises(ValidationError) { @g.revert(a, s, "overclock") }
    assert_match(/has not ascended/, err.message)
  end

  def test_irreversible_tiers_full_reversion_and_sockets_given_back
    oboot
    a = smith_hero
    s = overclock_ready(a, 2)
    2.times { @g.attach(a, s, give(a, "armory:ruby")) }
    assert_equal [2, nil], [@g.view(s).socketed.size, @g.view(s).ascension["dormant"]["sockets"]], "Mk II: two gem sockets, two attachments"
    # (one put in behind the capacity's back is dormant)
    @g.change_item(s) { |g| g["sock"] << { "type" => "gem", "item" => g["sock"].first["item"].merge("id" => "i-extra-ruby") } }
    assert_equal ["a ruby"], @g.view(s).ascension["dormant"]["sockets"], "over capacity: dormant"
    @g.change_item(s) { |g| g["sock"].pop }
    money(a, 1000)
    pv = @g.revert_preview(a, s, "overclock", full: true)
    assert_equal [2, 0], [pv["from"], pv["to"]]
    assert_equal ["a ruby"], pv["removed"]["sockets"], "the base capacity holds one; the other comes back"
    rubies = count(a, "armory:ruby")
    @g.revert(a, s, "overclock", full: true)
    assert_equal [0, rubies + 1, 1], [tier(s), count(a, "armory:ruby"), @g.view(s).socketed.size]
    # Mk III is permanent
    give(a, "armory:iron_ingot", 2)
    give(a, "armory:steel_ingot", 1)
    3.times { @g.ascend(a, s, "overclock") }
    assert_equal 3, tier(s)
    pv = @g.revert_preview(a, s, "overclock")
    assert_match(/Mk III can't be undone/, pv["problems"].join)
    assert_raises(ValidationError) { @g.revert(a, s, "overclock", full: true) }
    assert_equal 3, tier(s)
    # an example track with no reversion
    @engine.shutdown!
    adv_boot
    a = smith_hero
    s = give(a, "armory:steel_sword")
    @g.change_item(s) { |g| g["enh"] = { "ascension" => 1 } }
    assert_match(/can't be undone/, @g.revert_preview(a, s)["problems"].join)
    err = assert_raises(ValidationError) { @g.revert_enhancement(a, s, "ascension") }
    assert_match(/undone with 'revert'/, err.message)
    err = assert_raises(ValidationError) { @g.transfer_advancement(a, s, give(a, "armory:steel_sword"), "ascension") }
    assert_match(/can't be moved to another item/, err.message)
  end

  # -- atomic units and repeated requests ---------------------------------------------------------------------

  def test_a_failure_part_way_changes_nothing
    oboot
    a = smith_hero
    s = overclock_ready(a, 0)
    snap = ->() { [Gear.deep_copy(s.gear), crowns(a), count(a, "armory:iron_ingot"), count(a, "armory:ruby")] }
    before = snap.()
    @g.define_singleton_method(:note_ascension_paid) { |*| raise ValidationError, "boom" }
    assert_raises(ValidationError) { @g.ascend(a, s, "overclock") }
    assert_equal before, snap.(), "ascension: materials, money and the item as they were"
    @g.singleton_class.remove_method(:note_ascension_paid)
    @g.ascend(a, s, "overclock")
    give(a, "armory:iron_ingot", 1)
    before = snap.()
    @g.define_singleton_method(:note_ascension_op) { |*| raise ValidationError, "boom" }
    assert_raises(ValidationError) { @g.specialize(a, s, "tuned", op: "x") }
    assert_equal before, snap.(), "specialization"
    @g.singleton_class.remove_method(:note_ascension_op)
    before = snap.()
    @g.define_singleton_method(:give_goods) { |*| raise ValidationError, "boom" }
    assert_raises(ValidationError) { @g.revert(a, s, "overclock") }
    assert_equal before, snap.(), "reversion: no fee, no refund, the tier and its record kept"
    @g.singleton_class.remove_method(:give_goods)
    assert_equal 1, tier(s)
    assert @g.view(s).ascension, "the view follows the restored state"
  end

  def test_repeated_requests_change_nothing
    oboot
    a = smith_hero
    s = overclock_ready(a, 0)
    give(a, "armory:steel_ingot", 2)
    r1 = @g.ascend(a, s, "overclock", op: "req-1")
    r2 = @g.ascend(a, s, "overclock", op: "req-1")
    assert_equal [1, true], [tier(s), r2["duplicate"]]
    assert_equal r1["level"], r2["level"]
    give(a, "armory:iron_ingot", 1)
    cash = crowns(a)
    @g.specialize(a, s, "tuned", op: "req-2")
    assert @g.specialize(a, s, "tuned", op: "req-2")["duplicate"]
    assert_equal [{ "tuned" => 1 }, cash - 50], [@g.item_specializations(s), crowns(a)]
    cash = crowns(a)
    @g.revert(a, s, "overclock", op: "req-3")
    assert @g.revert(a, s, "overclock", op: "req-3")["duplicate"]
    assert_equal cash - 25 + 50 + 50, crowns(a), "one fee, one refund"
    # players: a confirmation is used once
    s2 = overclock_ready(a, 0)
    out = act(a, "ascend 2.sword overclock")
    assert_match(/Type 'ascend .* confirm' to do it/, out)
    cmd = out[/Type '(.+) confirm'/, 1]
    act(a, "#{cmd} confirm")
    assert_equal 1, tier(s2)
    out = act(a, "#{cmd} confirm")
    assert_match(/Nothing to confirm/, out)
    assert_equal 1, tier(s2), "the same confirmation twice ascends once"
    out = act(a, "revert 2.sword confirm")
    assert_match(/Nothing to confirm/, out)
    assert_equal 1, tier(s2)
  end

  # -- persistence ------------------------------------------------------------------------------------------

  def test_state_survives_restart_hot_reboot_trade_storage_containers_and_repair
    oboot
    npc = @world.spawn("armory:bandit", into: room)
    @rpg.ensure_stats(npc, nil)
    @rpg.set_base(npc, :strength, 80)
    s = overclock_ready(npc, 2)
    give(npc, "armory:iron_ingot", 1)
    @g.specialize(npc, s, "tuned")
    @g.equip(npc, s, force: true)
    view = ->(i) { v = @g.view(i); [v.ascension["tracks"]["overclock"]["tier"], v.specializations, v.ascension["capacity"]["attributes"], v.max_durability] }
    want = view.(s)
    per = stat(npc, :perception)
    paid = Gear.deep_copy(s.gear["asc"]["paid"])
    id = npc.id
    sid = s.id
    @engine.shutdown!
    oboot
    npc = @world.find(id)
    s = @world.find(sid)
    assert_equal want, view.(s), "after a restart"
    assert_equal paid, s.gear["asc"]["paid"]
    assert_equal per, stat(npc, :perception), "bonuses derived again"
    @engine.shutdown!
    pack("asc_test", OVERCLOCK)
    @engine = Engine.new(build_config(@root, Config.deep_merge({ "game" => { "content_packs" => APACKS + XPACKS + %w[asc_test], "start_room" => "sanctum:hall" } }, {})))
    @engine.define_singleton_method(:resuming_copyover?) { true }
    @engine.boot!
    @g = @engine.gear
    @world = @engine.world
    @rpg = @engine.rpg
    @eco = @engine.economy
    s = @world.find(sid)
    npc = @world.find(id)
    assert_equal want, view.(s), "after a hot reboot"
    assert_equal per, stat(npc, :perception)
    # moved: unequipped, into a container, to another holder, into escrow and out, repaired
    @g.unequip(npc, s)
    pack = give(npc, "armory:backpack")
    @world.transfer(s, pack)
    assert_equal want, view.(s)
    other = hero("Ola", stats: { strength: 80 })
    @world.transfer(s, other)
    @eco.atomic { @eco.vault.put(s, ref: "test-hold", owner: other.id) }
    @engine.shutdown!
    oboot
    s = @world.find(sid)
    other = hero("Ola", stats: { strength: 80 })
    @eco.atomic { @eco.vault.release(s, other) }
    assert_equal want, view.(s), "out of storage after a restart"
    @g.degrade(s, 20)
    money(other, 500)
    @g.repair(other, s) rescue nil # rubocop:disable Style/RescueModifier
    assert_equal want.first(3), view.(s).first(3), "repair keeps it"
    # and the record still says what reverting gives back
    cash = crowns(other)
    @g.revert(other, s, "overclock")
    assert_equal cash - 25 + 100, crowns(other)
  end

  def test_a_transformed_item_keeps_its_ascension_whole
    adv_boot(XPACKS)
    a = smith_hero
    s = give(a, "armory:steel_sword")
    @g.deposit_resource(a, "essence", 1000, source: "admin")
    @g.change_item(s) { |g| g["enh"] = { "refinement" => 5 } }
    @g.ascend(a, s, seed: 1)
    @g.specialize(a, s, "precision")
    paid = Gear.deep_copy(s.gear["asc"]["paid"])
    fresh = @g.transform_item(a, s, "armory:war_hammer")
    assert_equal [1, { "precision" => 1 }], [tier(fresh, "ascension"), @g.view(fresh).specializations]
    assert_equal paid, fresh.gear["asc"]["paid"], "what it cost moves with it (reverting gives back the same)"
    assert_in_delta 50.0, @g.revert_preview(a, fresh)["refund"]["resources"]["essence"], 1e-9
    before = essence(a)
    @g.revert(a, fresh)
    assert_in_delta before + 50.0, essence(a), 1e-9, "half of Ascension I's 100 essence back"
  end

  def test_items_from_before_ascension_still_work
    adv_boot(XPACKS)
    a = smith_hero
    s = give(a, "armory:steel_sword")
    # saved by 1.0: a level on the Ascension track, no ascension record
    s.gear = Gear::ItemData.load({ "enh" => { "refinement" => 5, "ascension" => 2 }, "spec" => { "brutality" => "x", "precision" => 2 }, "asc" => "junk" })
    assert_equal({ "precision" => 2 }, s.gear["spec"], "malformed parts dropped on load")
    refute s.gear.key?("asc")
    @g.item_changed(s)
    assert_equal "Ascension II", @g.ascension_label(s)
    pv = @g.revert_preview(a, s)
    assert_equal({ "materials" => [], "money" => {}, "resources" => {} }, pv["refund"].slice("materials", "money", "resources"), "nothing recorded: nothing given back")
    @g.revert(a, s)
    assert_equal "Ascension I", @g.ascension_label(s)
    # an item the system never touched still shares its prototype's view
    plain = give(a, "armory:iron_dagger")
    assert @g.shareable?(plain)
    assert_nil @g.ascension_label(plain)
  end

  def test_npcs_and_dialogue_use_the_same_operations
    adv_boot(XPACKS)
    a = smith_hero
    s = give(a, "armory:steel_sword")
    @g.deposit_resource(a, "essence", 1000, source: "admin")
    @g.change_item(s) { |g| g["enh"] = { "refinement" => 5 } }
    @g.equip(a, s, force: true)
    smith = room.contents.find { |e| e.is_a?(Mobile) && e.proto_id == "forgehall:master_smith" }
    seen = watch(:ascension_completed)
    act = @engine.content.get(:world_action, "master_ascends")
    act.hook(:run).call(@engine.api, smith, a) until tier(s, "ascension").positive?
    assert_equal ["master_smithing", smith.id], [seen[:ascension_completed].last[:service], seen[:ascension_completed].last[:provider]]
    assert_operator essence(a), :<, 1000.0, "the player paid, as for 'ascend'"
  end

  # -- outcomes (1.0.9: deterministic) ---------------------------------------------------------------------------

  def refined_sword(a)
    s = give(a, "armory:steel_sword")
    @g.change_item(s) { |g| g["enh"] = { "refinement" => 5 } }
    s
  end

  # Through the players' command: a success, and a failure with
  # on_failure none (nothing spent, the tier unchanged).
  def test_ascend_command_succeeds_and_fails_as_rolled
    adv_boot(XPACKS)
    a = smith_hero
    @g.deposit_resource(a, "essence", 1000, source: "admin")
    s = refined_sword(a)
    @g.seed_source = -> { FAIL }
    act(a, "ascend sword")
    a.heard.clear
    out = ANSI.strip(act(a, "ascend sword confirm") + a.heard.join("\n"))
    assert_match(/fail/i, out)
    assert_equal 0, tier(s, "ascension")
    assert_equal 1000.0, essence(a)
    @g.seed_source = -> { SUCCEED }
    act(a, "ascend sword")
    act(a, "ascend sword confirm")
    assert_equal "Ascension I", @g.ascension_label(s)
    assert_equal 900.0, essence(a)
  end

  # The gameplay chance is unchanged: 95% at the master's. A fixed sequence
  # of seeds (a seeded generator, as the clock would give varied seeds)
  # over 400 attempts lands within three standard deviations of 95%, and
  # the same sequence always gives the same count.
  def test_success_probability_is_preserved
    adv_boot(XPACKS)
    a = smith_hero
    counts = Array.new(2) do
      gen = Random.new(2026)
      @g.seed_source = -> { gen.rand(0x7fffffff) }
      Array.new(400) do
        @g.deposit_resource(a, "essence", 1000 - essence(a), source: "admin") if essence(a) < 500
        @g.ascend(a, refined_sword(a))["outcome"]
      end.count("success")
    end
    assert_equal counts.first, counts.last, "repeatable"
    sd = Math.sqrt(400 * 0.95 * 0.05)
    assert_in_delta 380, counts.first, 3 * sd
    assert_match(/95%/, ANSI.strip(act(a, "ascension preview #{refined_sword(a) && 'sword'}")))
  end

  # In play (no seed source) seeds still come from the clock: they vary.
  def test_play_still_rolls_fresh_seeds
    adv_boot(XPACKS)
    @g.seed_source = nil
    seeds = Array.new(20) { @g.send(:job_seed) }
    assert_operator seeds.uniq.size, :>, 15
  end

  # -- players' commands, GMCP and presentation -----------------------------------------------------------------

  def test_commands_cards_comparison_sets_and_gmcp
    adv_boot(XPACKS)
    a = smith_hero
    s = give(a, "armory:steel_sword")
    @g.deposit_resource(a, "essence", 1000, source: "admin")
    @g.change_item(s) { |g| g["enh"] = { "refinement" => 5 } }
    assert_match(/a steel sword\s+Unascended\s+1\/6/, ANSI.strip(act(a, "ascension")))
    pv = ANSI.strip(act(a, "ascension preview sword"))
    assert_match(/Ascension: Unascended -> Ascension I/, pv)
    assert_match(/specialized capacity: 0 -> 1/, pv)
    out = ANSI.strip(act(a, "ascend sword"))
    assert_match(/Resources: 100 Essence/, out)
    act(a, "ascend sword confirm")
    assert_equal "Ascension I", @g.ascension_label(s)
    assert_match(/Brutality\s+suits it/, ANSI.strip(act(a, "specializations sword")))
    assert_match(/Rupture\s+a steel sword must reach Ascension II first/, ANSI.strip(act(a, "specializations sword")))
    act(a, "specialize sword brutality")
    act(a, "specialize sword brutality confirm")
    assert_equal({ "brutality" => 1 }, @g.view(s).specializations)
    card = ANSI.strip(act(a, "inspect sword"))
    assert_match(/ASCENSION I · STANDARD QUALITY/, card)
    assert_match(/Attributes\s+1\/7/, card)
    assert_match(/Specialization\s+Brutality/, card)
    assert_match(/Ascension\s+Ascension I \(1\/3\)/, card)
    other = give(a, "armory:steel_sword")
    cmp = ANSI.strip(act(a, "compare 2.sword with 1.sword"))
    assert_match(/ascension\s+Ascension I/, cmp)
    assert_match(/specialization\s+Brutality/, cmp)
    @g.equip(a, s, force: true)
    assert_match(/a steel sword .*Ascension I/, ANSI.strip(act(a, "equipment")))
    payload = @g.equipment_payload(a)
    item = payload["slots"].flat_map { |x| x["items"] }.find { |x| x["id"] == s.id }
    assert_equal({ "tier" => 1, "name" => "Ascension I", "track" => "ascension", "specializations" => { "brutality" => 1 } },
                 item["ascension"].slice("tier", "name", "track", "specializations"))
    assert_nil payload["slots"].flat_map { |x| x["items"] }.find { |x| x["id"] == other.id }
    out = ANSI.strip(act(a, "revert preview sword"))
    assert_match(/Ascension I -> Unascended/, out)
    assert_match(/Given back: 50 Essence/, out)
    assert_match(/Kept but dormant specializations: Brutality/, out)
    assert_match(/This game has no equipment ascension|Unascended/, ANSI.strip(act(a, "ascension"))) # (still listed)
  end
end
