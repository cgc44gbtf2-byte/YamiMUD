# frozen_string_literal: true

require "test_helper"
require_relative "../advancement_support"

# Cumulative equipment resonance (0.23.0): points from worn items, slot
# weights, thresholds, progressive and per-item bonuses, events only for
# what happened, and no duplicates.
class TestResonance < Minitest::Test
  include AdvancementSupport

  def wearer(name = "Ana")
    hero(name, stats: { strength: 40 })
  end

  def refined(a, proto, level)
    i = give(a, proto)
    @g.change_item(i) { |g| g["enh"] = { "refinement" => level } }
    i
  end

  def points(a, cat = "attunement") = @g.resonance(a)[cat]&.[]("points") || 0.0

  # {stat => total} of the resonance modifiers an actor has
  def res_mods(a, cat = "attunement")
    (@rpg.block(a)&.modifiers || []).select { |m| m.source == "resonance:#{cat}" }
                                     .group_by(&:stat).transform_values { |l| l.sum(&:value) }
  end

  def test_points_weights_and_thresholds
    adv_boot
    a = wearer
    str = stat(a, :strength)
    sword = refined(a, "armory:steel_sword", 3) # 3 + 2 (tier 1) = 5, one hand
    @g.equip(a, sword)
    str = stat(a, :strength) # (with the sword's own +2)
    assert_equal [5.0, false], [points(a), @g.resonance(a)["attunement"]["active"]], "one item: counted, but under min_items"
    assert_empty res_mods(a)
    mail = refined(a, "armory:mail_hauberk", 3) # 5 × 1.5 on the chest
    @g.equip(a, mail)
    assert_equal 12.5, points(a)
    assert_equal str + 1, stat(a, :strength), "10: +1 strength"
    @g.unequip(a, mail)
    assert_equal str, stat(a, :strength), "taking it off takes the bonus"
    3.times { @g.refresh(a) }
    @g.equip(a, mail)
    3.times { @g.refresh(a) }
    assert_equal str + 1, stat(a, :strength), "refreshing never stacks it"
    mods = @rpg.block(a).modifiers.select { |m| m.source.start_with?("resonance:") }
    assert_equal 1, mods.size
  end

  def test_a_two_handed_weapon_counts_both_hands_once
    adv_boot
    a = wearer
    hammer = refined(a, "armory:war_hammer", 2) # 2 + 2 = 4
    @g.equip(a, hammer)
    worn = @g.worn_items(a)[hammer]
    assert_equal 2, worn.size, "both hands"
    mail = refined(a, "armory:mail_hauberk", 1) # (1 + 2) × 1.5
    @g.equip(a, mail)
    info = @g.resonance(a)["attunement"]
    assert_equal 2, info["items"].size, "the hammer counts once"
    h = info["items"].find { |x| x["item"] == hammer.id }
    assert_equal [4.0, 2.0], [h["points"], h["weight"]], "its points × both hands' weights"
    assert_equal 4 * 2 + 4.5, info["points"]
  end

  def test_dual_wielding_counts_each_weapon
    adv_boot
    a = wearer
    s1 = refined(a, "armory:steel_sword", 1)
    s2 = refined(a, "armory:iron_dagger", 1)
    @g.equip(a, s1)
    @g.equip(a, s2)
    assert_equal 2, @g.resonance(a)["attunement"]["items"].size
    assert_equal 6.0, points(a)
  end

  def test_per_item_progressive_and_unlocks
    adv_boot
    a = wearer
    spd = stat(a, :speed)
    dur = stat(a, :durability)
    sword = refined(a, "armory:steel_sword", 12) # 12 + 3 × 2 = 18
    mail = refined(a, "armory:mail_hauberk", 6) # (6 + 4) × 1.5 = 15
    [sword, mail].each { |i| @g.equip(a, i) }
    assert_equal 33.0, points(a)
    assert_equal %w[10 25], @g.resonance(a)["attunement"]["thresholds"]
    assert_equal({ "strength" => 1.0, "reflexes" => 2.0, "speed" => 1.0, "durability" => 1.0 }, res_mods(a),
                 "10 and 25; +1 speed for the one weapon among them; one step of 20")
    _ = [spd, dur]
    refute_includes @g.unlocks(a), "resonant_strike"
    # sword: 18 levels (15 + 3) + 3 tiers × 2 + ascension 3 × 3 = 33; hauberk (15 + 6) × 1.5 = 31.5
    @g.change_item(sword) { |g| g["enh"] = { "refinement" => 15, "ascension" => 3 } }
    @g.change_item(mail) { |g| g["enh"] = { "refinement" => 15 } }
    assert_equal 64.5, points(a)
    assert_includes @g.unlocks(a), "resonant_strike"
    assert(@g.effects_for(a).any? { |e| e["id"] == "resonant_echo" && e["source"] == "resonance:attunement" })
    assert_equal 3.0, res_mods(a)["durability"], "three steps of 20"
  end

  def test_broken_items_stop_counting
    adv_boot
    a = wearer
    sword = refined(a, "armory:steel_sword", 3)
    mail = refined(a, "armory:mail_hauberk", 3)
    [sword, mail].each { |i| @g.equip(a, i) }
    assert_equal({ "strength" => 1.0 }, res_mods(a))
    @g.degrade(mail, 100_000)
    assert_equal 5.0, points(a), "a broken hauberk counts for nothing"
    assert_empty res_mods(a), "and one item is under the minimum"
  end

  def test_events_only_for_what_happened
    adv_boot
    a = wearer
    sword = refined(a, "armory:steel_sword", 3)
    mail = refined(a, "armory:mail_hauberk", 3)
    give(a, "armory:iron_ingot", 5)
    seen = watch(:resonance_changed, :resonance_threshold_reached)
    @g.equip(a, sword)
    @g.equip(a, mail)
    assert_equal 1, seen[:resonance_threshold_reached].size
    str = stat(a, :strength)
    pts = points(a)
    begin
      @eco.atomic do
        @g.advance(a, sword, "refinement", seed: 1) # 4 + 2 = 6 → 13.5
        assert_equal pts + 1, points(a), "inside the unit it counts already"
        raise ValidationError, "no"
      end
    rescue ValidationError
      nil
    end
    assert_equal pts, points(a), "rolled back"
    assert_equal str, stat(a, :strength)
    changed = seen[:resonance_changed].size
    @g.advance(a, sword, "refinement", seed: 1)
    assert_equal changed + 1, seen[:resonance_changed].size, "one event, after the commit"
    assert_equal pts + 1, seen[:resonance_changed].last[:points]
  end

  def test_categories_are_independent_and_can_require
    pack("more", <<~RUBY)
      resonance_category :menace, applies: %w[weapon], requires: { stat: :strength, min: 50 } do
        points({ base: 2, tags: { blade: 3 } }); min_items 1
        threshold 2, mods: [{ stat: :perception, op: :add, value: 3 }]
      end
    RUBY
    adv_boot(%w[more])
    a = wearer
    per = stat(a, :perception)
    sword = give(a, "armory:steel_sword")
    @g.equip(a, sword)
    info = @g.resonance(a)["menace"]
    assert_equal [2.0, false], [info["points"], info["active"]]
    assert_equal per, stat(a, :perception), "Ana isn't strong enough yet"
    @rpg.set_base(a, :strength, 60)
    assert_equal per + 3, stat(a, :perception)
    assert_nil @g.resonance(a)["attunement"], "attunement counts only advanced items"
  end

  def test_vehicles_resonate_with_their_own_components
    pack("mechres", <<~RUBY)
      resonance_category :harmonics, applies: %w[component weapon] do
        points({ tracks: { augmentation: 2 } }); min_items 1
        slot_weights({ mech_reactor: 3 })
        threshold 6, mods: [{ stat: :structural_durability, op: :add, value: 5 }]
      end
    RUBY
    adv_boot(%w[mechres])
    vs = @engine.vehicles
    mech = @world.spawn("motorpool:mech_frame", into: room)
    core = @world.spawn("motorpool:fusion_core", into: mech)
    @g.equip(mech, core, at: "mech_reactor", force: true)
    assert_includes vs.installed(mech).keys, core
    pilot = hero("Pia", stats: { durability: 10 })
    @engine.vehicles.board(pilot, mech)
    before_pilot = stat(pilot, :durability)
    sd = stat(mech, :structural_durability)
    @g.change_item(core) { |g| g["enh"] = { "augmentation" => 1 } }
    assert_equal 6.0, @g.resonance(mech)["harmonics"]["points"], "2 a level × the reactor slot's 3"
    assert_equal sd + 5, stat(mech, :structural_durability), "the mech's own statistic"
    assert_equal before_pilot, stat(pilot, :durability), "the pilot gets nothing"
    assert_empty res_mods(pilot, "harmonics")
  end
end
