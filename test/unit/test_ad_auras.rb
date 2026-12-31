# frozen_string_literal: true

require_relative "../test_helper"
require "ashen_dominion_support"

# (1.0.38) Elemental auras (data/auras.yml, lib/auras.rb), and creatures
# with guns that fire them.
class TestADAuras < Minitest::Test
  include AshenDominionSupport

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(ROOT, "content"), @root)
    @t = 0
    ad_boot({ "combat" => { "mode" => "ad_rounds" } })
    @cfg = ad_data("auras")
    @aura = @c.defs.hooks.dig(:formulas, :cooldown).first.binding.eval("ADAuras")
    @fair = @aura.method(:roll).unbind
    @road = @world.room("ad_wastes:old_highway")
    @ice = prepare!(ad_char("Icy", profs: %w[cryokinesis swordsmanship]))
    @foe = prepare!(ad_char("Foe", profs: %w[swordsmanship rifle_mastery]))
    [@ice, @foe].each { |x| @world.place_character(x, @road) }
    @road.set_flag("arena") # (they may fight each other)
  end

  def teardown
    @engine&.shutdown!
    super
  end

  # Clad in a technique, as using it leaves one.
  def clad!(who, id)
    a = @c.defs.hooks.dig(:formulas, :cooldown).first.binding.eval("AD_TECH")[id]
    Array(a["effects"]).each_with_index do |e, i|
      m = e["modifier"] or next
      @rpg.apply_modifier(who, stat: m["stat"], op: m["op"], value: m["value"], id: "t#{i}#{id}", source: "technique:#{id}", duration: e["duration"].to_f)
    end
    @aura.forget(who)
  end

  # Blows traded for some rounds, with the luck decided.
  def trade(a, b, rounds: 6, lucky: true)
    @aura.define_singleton_method(:roll) { |_act| lucky ? 0.0 : 0.9999 }
    @c.engage(a, b)
    @c.kick_auto(a)
    @c.kick_auto(b)
    seen = []
    (rounds * 8).times do
      [a, b].each { |x| @rpg.set_resource(x, :health, @rpg.resource_max(x, :health)) if x.world }
      advance(0.25)
      @c.run_timeline
      seen |= [a, b].flat_map { |x| @c.states(x).keys.map { |s| [x, s] } }
    end
    seen
  ensure
    @c.leave(a, reason: :left) if a.fighter&.engagement
    @aura.define_singleton_method(:roll, @fair)
  end

  def test_everything_the_data_names_exists
    @cfg["gear"].each_key { |id| assert @world.prototype("ad_catalog:#{id}"), "gear #{id}" }
    @cfg["creatures"].each_key { |id| assert @world.prototype("ad_catalog:#{id}"), "creature #{id}" }
    @cfg["techniques"].each_key { |id| assert @rpg.defs.techniques[id], "technique #{id}" }
    used = @cfg.values_at("techniques").flat_map(&:values) + @cfg.values_at("gear", "creatures").flat_map(&:values).map(&:first)
    assert_empty used.uniq - @cfg["elements"].keys
    assert_empty @cfg["elements"].keys - used, "an element nothing has"
    @cfg["elements"].each do |id, e|
      assert e["state"] || e["dot"], id
      assert @c.defs.state(e["state"]), id if e["state"]
      assert @c.defs.injury("ad_dot_#{e['dot']}_1"), id if e["dot"]
    end
  end

  def test_ice_armour_chills_who_comes_close
    clad!(@ice, "ad_ice_armour")
    assert_equal ["cold"], @aura.of(@ice, @engine.api).keys
    speed = @rpg.value(@foe, "speed")
    seen = trade(@ice, @foe)
    assert_includes seen, [@foe, "chilled"]
    refute_includes seen, [@ice, "chilled"], "never the one who wears it"
    @c.set_state(@foe, "chilled", source: "test")
    assert_operator @rpg.value(@foe, "speed"), :<, speed
    assert(@foe.heard.any? { |l| l.match?(/You are chilled by .*Ice Armour: slower blows.*\(6s\)/) }, @foe.heard.last(30).join("\n"))
    assert(@ice.heard.any? { |l| l.match?(/Your Ice Armour catches .*: chilled \(6s\)\./) })
  end

  def test_it_is_a_matter_of_chance_and_ends_with_the_technique
    clad!(@ice, "ad_ice_armour")
    refute_includes trade(@ice, @foe, lucky: false), [@foe, "chilled"]
    @rpg.remove_modifiers(@ice, source: "technique:ad_ice_armour")
    advance(1)
    assert_empty @aura.of(@ice, @engine.api)
    refute_includes trade(@ice, @foe), [@foe, "chilled"]
  end

  def test_a_gun_keeps_its_distance
    outcome = lambda do |uses, profile, via: nil, rooms: 0|
      act = Struct.new(:defn, :profile).new({ "uses" => uses }, profile)
      Struct.new(:act, :projectile, :rooms).new(act, via, rooms)
    end
    assert @aura.close?(outcome.call("weapon", { "class" => "sword", "reach_m" => 1 }))
    assert @aura.close?(outcome.call("unarmed", { "class" => "fist" }))
    refute @aura.close?(outcome.call("ranged", { "class" => "rifle", "ammo" => {}, "range" => [1, 50] }))
    refute @aura.close?(outcome.call("weapon", { "class" => "spear" }, via: { id: 1 })), "thrown"
    refute @aura.close?(outcome.call("none", {})), "an art from where one stands"
  end

  def test_the_same_element_and_its_opposite_protect
    clad!(@ice, "ad_ice_armour")
    clad!(@foe, "ad_ash_cloak")
    seen = trade(@ice, @foe)
    refute_includes seen, [@foe, "chilled"]
    refute(@c.injuries(@ice).any? { |i| i["type"].start_with?("ad_dot_fire") })
  end

  def test_the_chilled_are_slower_and_their_techniques_come_back_later
    @c.engage(@ice, @foe)
    rate = -> { @c.basic_attacks_of(@foe)[:rate] }
    was = rate.call
    d = @c.defs.action("ad_riving_cut")
    cool = lambda do
      @foe.combat_data.delete("cd")
      @c.set_cooldown(@foe, d)
      @c.cooldown_left(@foe, d)
    end
    free = cool.call
    assert @c.set_state(@foe, "chilled", source: "test")
    assert_operator rate.call, :<, was * 0.85
    assert_operator cool.call, :>, free
    @c.clear_state(@foe, "chilled")
    assert_in_delta was, rate.call, 0.01
    assert_in_delta free, cool.call, 0.05
  end

  def test_a_jolt_can_break_off_what_is_prepared
    @c.engage(@ice, @foe)
    broken = []
    @c.define_singleton_method(:interrupt) { |who, **| broken << who }
    @aura.define_singleton_method(:roll) { |_act| 0.0 }
    assert @aura.hold!(@ice, @foe, "lightning", "Static Field", @engine.api)
    assert_equal [@foe], broken
    assert @c.states(@foe).key?("jolted")
  ensure
    @aura.define_singleton_method(:roll, @fair)
  end

  def test_gear_and_creatures_have_them_too
    heart = @world.spawn("ad_catalog:frostbound_heart", into: @ice)
    @g.inventory_changed(@ice)
    @ice.heard.clear
    @g.equip(@ice, heart, force: true)
    assert_equal({ "cold" => 0.12 }, @aura.of(@ice, @engine.api).transform_values { |v| v[0].round(2) })
    assert(@ice.heard.any? { |l| l.include?("Cold gathers around you") }, @ice.heard.inspect)
    clad!(@ice, "ad_ice_armour")
    assert_in_delta 0.296, @aura.of(@ice, @engine.api)["cold"][0], 0.001, "they add up"
    engine = @world.spawn("ad_catalog:frostbound_engine", into: @road)
    assert_equal ["cold"], @aura.of(engine, @engine.api).keys
    assert_empty @aura.of(@world.spawn("ad_catalog:sand_jackal", into: @road), @engine.api)
  end

  def test_burning_catches_less_often_than_what_only_weakens
    fire = @aura.const_get(:TECHNIQUES)["technique:ad_ash_cloak"][1]
    cold = @aura.const_get(:TECHNIQUES)["technique:ad_ice_armour"][1]
    assert_in_delta 0.2, cold, 0.001
    assert_operator fire, :<, cold * 0.75
  end

  def test_one_sees_what_someone_is_clad_in
    clad!(@ice, "ad_ice_armour")
    assert_match(/Frost smokes off/, run_line(@foe, "look icy"))
    @c.set_state(@ice, "sand_blind", source: "test")
    assert_match(/sand-reddened eyes/, run_line(@foe, "look icy"))
  end

  def test_help_says_so
    assert_match(/Techniques: Ice Armour, Heart of Winter\./, run_line(@ice, "help auras").gsub(/\s+/, " "))
    assert_match(/20% chance\s+a round to be chilled/, run_line(@ice, "help ice armour"))
    assert_match(/an 18% chance/, run_line(@ice, "help static field").gsub(/\s+/, " "))
  end

  def run_line(c, line)
    s = FakeSession.new(c, "player")
    @engine.dispatcher.dispatch(s, line)
    ANSI.strip(s.lines.join("\n"))
  end

  # -- creatures with guns ------------------------------------------------------------------

  GUNS = %w[claim_jumper highway_bandit reaver_raider reaver_scout reaver_sentry reaver_sapper bandit_chief claim_baron
            ashsteel_deserter sapper_chief reaver_siegemaster signal_tyrant quartermaster_vex].freeze

  def test_every_creature_with_only_a_gun_shoots_it_and_leaves_no_rounds
    GUNS.each do |id|
      e = @world.spawn("ad_catalog:#{id}", into: @road)
      had = e.items.map(&:proto_id)
      @c.engage(e, @foe)
      acts = 20.times.map { @c.ai_basic_action(e, @foe, basic: true) }.compact.uniq
      assert_equal ["shoot"], acts, id
      assert @c.ammo_supplied?(e)
      assert_empty(had.grep(/round|slug|shell/), "#{id} carries rounds")
      @c.leave(e, reason: :left)
      @world.destroy(e)
    end
  end

  # (every attack of its list on cooldown: it had none to choose from, and
  # choosing divided by zero)
  def test_a_creature_with_nothing_ready_chooses_nothing
    e = @world.spawn("ad_catalog:bandit_chief", into: @road)
    @c.engage(e, @foe)
    @c.define_singleton_method(:cooldown_left) { |*_| 5.0 }
    assert_nil @c.ai_basic_action(e, @foe)
    assert_nil @c.ai_basic_action(e, @foe, special: true)
  end

  def test_players_and_companions_still_need_rounds
    refute @c.ammo_supplied?(@foe)
    comp = @engine.companions.companions_of(@foe).first
    refute @c.ammo_supplied?(comp)
  end
end
