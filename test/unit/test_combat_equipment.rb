# frozen_string_literal: true

require "test_helper"
require_relative "../combat_support"

# Phase 2: weapons, armor, shields, equipment modifiers and sets, wear;
# dodging, blocking, parrying, counters, interception (deterministic: the
# "fixed" pack sets combat_policy random 0, so every roll is 0.5).
class TestCombatEquipment < Minitest::Test
  include CombatSupport

  def strike_log(att, d, part: nil, action: "attack")
    @c.engage(att, d) unless @c.hostile?(att, d)
    @c.hold(att)
    @c.hold(d)
    @c.act(att, action, target: d, data: part ? { part: part } : nil)
    run_for(4)
    @c.history(att, 50).reverse.find { |e| e["combatant"] == att.id && e["action"] == action }
  end

  def dur(item) = @g.view(item).durability

  def quick_char(name, stats = {})
    c = char(name)
    stats.each { |k, v| set_stat(c, k, v) }
    c
  end

  # -- weapons ------------------------------------------------------------------------

  def test_weapon_profiles_two_handed_natural_and_unarmed
    boot
    a = char
    assert_equal "fist", @c.attack_profile(a, @c.defs.action("attack"))["class"], "no weapon: unarmed"
    wield(a, "armory:war_hammer")
    prof = @c.attack_profile(a, @c.defs.action("attack"))
    assert_equal ["hammer", 2], [prof["class"], prof["hands"]]
    assert_equal "blunt", prof["components"].first["type"]
    wolf = npc("arena:wolf")
    assert_equal ["natural", "bite"], @c.attack_profile(wolf, @c.defs.action("bite")).values_at("class", "profile"),
                 "natural weapons need no item"
  end

  def test_dual_wielding_alternates_hands
    boot
    a = char
    d1 = @world.spawn("armory:iron_dagger", into: a)
    d2 = @world.spawn("armory:iron_dagger", into: a)
    @g.equip(a, d1, at: "primary_hand", force: true)
    @g.equip(a, d2, at: "secondary_hand", force: true)
    used = 4.times.map { @c.attack_profile(a, @c.defs.action("attack"))["item"] }
    assert_equal [d1.id, d2.id].sort, used.uniq.sort, "both blades strike in turn"
  end

  def test_equipment_modifiers_and_sets_feed_combat
    fixed
    att = npc
    d = npc("arena:dummy")
    with = strike_log(att, d)["raw"]
    sword = @c.wielded_weapons(att).first
    @g.change_item(sword) { |g| (g["o"] ||= {})["mods"] = [] }
    without = strike_log(att, d)["raw"]
    assert_operator with, :>, without, "the sword's +2 Strength adds to its damage"
    a = char
    act = Combat::Act.new(id: "x", seq: 1, defn: @c.defs.action("attack"), actor: a, declared: 0)
    act.profile = @c.attack_profile(a, act.defn)
    before = @c.hit_chance(@c.context_for(act, d), nil)
    %w[shadow_hood shadow_mask shadow_cloak shadow_gloves shadow_boots].each { |k| wield(a, "armory:#{k}") }
    refute_empty @g.active_sets(a), "the set is active"
    after = @c.hit_chance(@c.context_for(act, d), nil)
    assert_operator after, :>, before, "set bonuses (Perception) sharpen accuracy"
  end

  def test_broken_weapons_are_no_longer_used_and_wear_is_recorded
    fixed
    att = npc
    d = npc("arena:dummy")
    sword = @c.wielded_weapons(att).first
    d0 = dur(sword)
    strike_log(att, d)
    assert_equal d0, dur(sword), "wear gathers below one point"
    @c.flush_wear(att)
    assert_operator dur(sword), :<, d0, "each hit wears the weapon (through the equipment system)"
    @g.degrade(sword, 10_000)
    refute @g.view(sword).functional
    assert_equal "fist", @c.attack_profile(att, @c.defs.action("attack"))["class"], "a broken weapon is not used"
  end

  # -- armor ------------------------------------------------------------------------------

  def test_armor_protects_the_parts_it_covers_with_layers_and_a_cap
    fixed
    att = npc
    d = npc("arena:dummy")
    head = strike_log(att, d, part: "head")
    wield(d, "armory:mail_hauberk")
    torso = strike_log(att, d, part: "torso")
    head2 = strike_log(att, d, part: "head")
    assert_equal head["raw"], torso["raw"]
    assert_operator torso["final"], :<, head2["final"], "the hauberk covers the chest (torso), not the head"
    assert_equal head["final"], head2["final"]
    # A second layer counts for half.
    coat = @world.spawn("armory:leather_coat", into: d)
    @g.change_item(coat) { |g| (g["o"] ||= {})["layer"] = 3 }
    @g.equip(d, coat, force: true)
    prot, = @c.armor_at(d, %w[chest])
    assert_equal [6.0, 3.0], prot.map(&:first)
    layered = strike_log(att, d, part: "torso")
    assert_operator layered["final"], :<=, torso["final"]
    # However much armor: something gets through (policy mitigation.max).
    @g.change_item(coat) { |g| (g["o"] ||= {})["armor"] = { "protection" => { "chest" => 10_000 } } }
    capped = strike_log(att, d, part: "torso")
    assert_operator capped["final"], :>=, (capped["raw"] * (1 - @c.policy("mitigation")["max"])).floor
    assert_operator capped["final"], :>, 0
  end

  def test_immunity_only_when_explicit
    fixed
    att = npc
    d = npc("arena:dummy")
    assert_operator strike_log(att, d)["final"], :>, 0
    d["immune"] = %w[slashing]
    assert_equal 0, strike_log(att, d)["final"], "an explicit immunity"
  end

  # -- defenses -----------------------------------------------------------------------------

  def test_blocking_with_a_shield_and_shield_wear
    fixed
    att = npc
    d = quick_char("Brea", reflexes: 40, speed: 40, strength: 20)
    sh = @world.spawn("arena:buckler", into: d)
    @g.equip(d, sh, force: true)
    @c.engage(att, d)
    d.fighter.stance = "block"
    s0 = dur(sh)
    e = strike_log(att, d)
    assert_equal "blocked", e["contact"]
    @c.leave(d)
    assert_operator dur(sh), :<, s0, "the shield took the blow (landing when its holder leaves combat)"
  end

  def test_parrying_opens_a_counter_and_counters_do_not_chain
    fixed
    att = npc
    d = quick_char("Pia", reflexes: 40, speed: 40)
    wield(d, "armory:steel_sword")
    @c.engage(att, d)
    @c.hold(att)
    @c.hold(d)
    d.fighter.stance = "parry"
    @c.act(att, "attack", target: d)
    run_for(1.0)
    e = @c.history(att).last
    assert_equal "parried", e["contact"]
    f = d.fighter
    assert_operator f.counter_until, :>, @c.clock_now, "an opening, for a moment"
    assert_equal att, f.counter_against
    att.fighter.stance = "parry"
    att.fighter.counter_until = nil
    c = @c.act(d, "counter", target: att, data: { counter: true })
    run_for(3)
    assert c.data[:counter]
    assert_nil att.fighter.counter_until, "a counter opens no counter for its target"
    @t += 5
    assert_raises(ValidationError) { @c.act(d, "counter", target: att) }
  end

  def test_dodging_costs_stamina_and_too_many_attacks_overwhelm
    fixed
    d = quick_char("Dax", speed: 60, reflexes: 60)
    d.fighter&.stance = "dodge"
    attackers = 4.times.map { npc }
    attackers.each { |x| @c.engage(x, d) }
    d.fighter.stance = "dodge"
    d.fighter.auto = false
    st = sta(d)
    attackers.each { |x| x.fighter.auto = false }
    attackers.each { |x| @c.act(x, "attack", target: d) }
    run_for(3)
    entries = @c.history(d, 20).select { |e| e["target"] == d.id }
    assert_equal 4, entries.size
    assert_operator sta(d), :<, st, "dodging costs stamina"
    assert_includes entries.map { |e| e["defense"] }, nil, "beyond the defense limit, no defense"
  end

  def test_an_ally_intercepts_an_attack
    fixed
    att = npc
    ward = npc("arena:dummy")
    guard = quick_char("Gil", reflexes: 200, perception: 200)
    @c.engage(att, ward)
    @c.act(guard, "intercept", target: ward)
    run_for(1)
    assert_equal ward, guard.fighter.guarding
    e = strike_log(att, ward)
    assert_equal guard.id, e["intercepted_by"]
    assert_equal guard.id, e["target"]
  end

  def test_no_equipment_swaps_in_the_middle_of_an_attack
    boot
    a = char
    wield(a, "armory:steel_sword")
    d = npc("arena:dummy")
    @c.engage(a, d)
    a.fighter.auto = false
    act = @c.act(a, "attack", target: d)
    run_until(act.exec_start + 0.01)
    assert_equal "executing", act.phase
    err = assert_raises(ValidationError) { @g.unequip(a, @c.wielded_weapons(a).first) }
    assert_match(/Not while/, err.message)
  end
end
