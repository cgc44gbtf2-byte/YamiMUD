# frozen_string_literal: true

require_relative "../test_helper"
require "ashen_dominion_support"

# (1.0.39) A weapon profile may name the statistics its damage grows with
# (`stats:`). In the Ashen Dominion a pistol, a rifle, a sniper rifle and a
# bow grow with Perception; cannons, scattergun and blades with Strength.
class TestWeaponStats < Minitest::Test
  include AshenDominionSupport

  AIMED = { "pistol" => %w[pistol_mastery meridian_sidearm], "rifle" => %w[rifle_mastery collective_carbine],
            "sniper_rifle" => %w[sniper_mastery longshot_rifle], "bow" => %w[archery dune_bow] }.freeze
  HEAVY = { "heavy_gun" => %w[heavy_weapons thresher_cannon], "shotgun" => %w[shotgun_mastery scrap_scattergun],
            "sword" => %w[swordsmanship ashsteel_longsword] }.freeze

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(ROOT, "content"), @root)
    @t = 0
    ad_boot({ "combat" => { "mode" => "ad_rounds" } })
  end

  def teardown
    @engine&.shutdown!
    super
  end

  def armed(prof, item)
    @made = @made.to_i + 1
    c = prepare!(ad_char("Arm#{(96 + @made).chr}", profs: [prof]))
    w = @world.spawn("ad_catalog:#{item}", into: c)
    @g.inventory_changed(c)
    @g.worn_items(c).keys.select { |i| @g.view(i).weapon }.each { |i| @g.unequip(c, i) }
    @g.equip(c, w, force: true)
    c
  end

  # A real fight: what each of someone's blows grew with, by action.
  # => { "shoot" => [the statistics asked, the bonus they gave] }
  def blows_of(who, rounds: 8, lines: [], wait_for: nil)
    foe = @world.spawn("ad_catalog:reaver_captain", into: room)
    @world.place_character(who, room)
    seen = {}
    @c.define_singleton_method(:damage_components) do |ctx, *a|
      super(ctx, *a).tap { |comps| (seen[ctx.act.actor] ||= {})[ctx.act.defn.id.to_s] ||= [comps.first["_stat"], comps.first["_bonus"]] unless comps.empty? }
    end
    @c.engage(who, foe)
    @c.kick_auto(who)
    @c.kick_auto(foe)
    (rounds * 8).times do |i|
      # (now and again until it lands: a miss does no damage to look at)
      if (i % 24).zero?
        # (and neither out of rounds nor crippled by then)
        who.items.each { |x| @g.change_item(x) { |g| g["n"] = 40 } if x.proto_id.to_s.end_with?("_rounds") && Gear::ItemData.qty(x) < 20 }
        @rpg.remove_modifiers(who, category: "injury")
        lines.each { |l| @engine.dispatcher.dispatch(FakeSession.new(who, "player"), l) }
      end
      [who, foe].each { |x| @rpg.set_resource(x, :health, @rpg.resource_max(x, :health)) if x.world }
      advance(0.25)
      @c.run_timeline
      break if wait_for && seen[who]&.key?(wait_for)
    end
    @c.leave(who, reason: :left)
    @world.destroy(foe) if foe.world
    @c.singleton_class.remove_method(:damage_components)
    seen[who] || {}
  end

  def room = @world.room("ad_wastes:old_highway")
  def bonus(value) = 1.5 * value / (value + @c.ref)

  def test_aimed_weapons_grow_with_perception
    AIMED.each do |cls, (prof, item)|
      c = armed(prof, item)
      @rpg.set_base(c, "perception", 40)
      @rpg.set_base(c, "strength", 10)
      stats, n = blows_of(c)["shoot"]
      assert_equal({ "perception" => 1.5 }, stats, cls)
      assert_in_delta bonus(@rpg.value(c, "perception")), n, 0.001, cls
    end
  end

  def test_the_heavy_ones_and_blades_still_grow_with_strength
    HEAVY.each do |cls, (prof, item)|
      c = armed(prof, item)
      @rpg.set_base(c, "perception", 40)
      @rpg.set_base(c, "strength", 12)
      seen = blows_of(c)
      stats, n = seen.fetch(cls == "sword" ? "attack" : "shoot") { flunk "#{cls}: #{seen} #{c.heard.last(6)}" }
      assert_equal ["strength"], stats.keys, cls
      assert_in_delta bonus(@rpg.value(c, "strength")), n, 0.001, cls
    end
  end

  def test_a_rifle_technique_follows_the_rifle
    c = armed(*AIMED["rifle"])
    # (1.0.42) as long as it takes one to land: in 40 rounds a wounded
    # marksman missed them all one time in five
    seen = blows_of(c, rounds: 600, lines: ["steady shot"], wait_for: "ad_steady_shot")
    assert_equal ["perception"], seen.fetch("ad_steady_shot")[0].keys, seen.inspect
  end

  def test_who_steadies_a_long_preparation
    d = @rpg.technique_actions.keys.filter_map { |id| @c.defs.action(id) }.find { |x| x["kind"] == "attack" && x["uses"] == "ranged" && !(x["costs"] || {}).key?("energy") && !x["preparation_stat"] }
    act = ->(stats) { Struct.new(:defn, :profile).new(d, stats ? { "stats" => stats } : {}) }
    assert_equal "perception", @c.send(:prep_stat, act.call({ "perception" => 1.5 }))
    assert_equal "strength", @c.send(:prep_stat, act.call(nil))
  end

  def test_players_are_told
    c = armed(*AIMED["rifle"])
    out = ->(line) { s = FakeSession.new(c, "player"); @engine.dispatcher.dispatch(s, line); ANSI.strip(s.lines.join("\n")).gsub(/\s+/, " ") }
    assert_match(/Grows with +Perception/, out.call("inspect carbine"))
    assert_match(/adds to your damage with a bow, pistol, rifle or sniper rifle\./, out.call("help perception"))
    assert_match(/physical damage, but not with a bow, pistol, rifle or sniper rifle\./, out.call("help strength"))
    assert_match(/Perception adds to the damage/, out.call("help steady shot"))
    @g.worn_items(c).keys.select { |i| @g.view(i).weapon }.each { |i| @g.unequip(c, i) }
    assert_match(/Perception adds to the damage/, out.call("help steady shot"), "nor when it isn't in hand")
    assert_match(/Strength adds to the damage/, out.call("help braced fire"))
  end

  def test_the_field_is_checked_and_shared_by_every_type_of_damage
    ok = { "damage" => [2, 4], "types" => { "piercing" => 1, "fire" => 1 }, "stats" => { "perception" => 1.5 } }
    assert_equal ok, Gear.check_profile!(ok, "x", {})
    [{}, [], "perception", { "perception" => "much" }, { "perception" => -1 }, { "Per ception" => 1 }].each do |bad|
      assert_raises(ValidationError, bad.inspect) { Gear.check_profile!(ok.merge("stats" => bad), "x", {}) }
    end
    comps = @c.send(:components, {}, ok)
    assert_equal [{ "perception" => 1.5 }] * 2, comps.map { |x| x["stat"] }
    assert(@c.send(:components, {}, ok.except("stats")).none? { |x| x.key?("stat") })
  end
end
