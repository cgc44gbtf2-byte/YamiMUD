# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../ashen_dominion_support"

# (1.0.12) The Ashen Dominion's balance rules (data/balance.yml,
# lib/balance.rb): free auto-attacks, quick fists, close-combat
# specialists who attack more often with their own weapons, companions
# whose damage follows their role, and healers and medics that heal.
# How each number was set: docs/games/ASHEN_DOMINION.md#balance; the
# fights that hold them: test/integration/test_ad_technique_balance.rb.
class TestAdBalance < Minitest::Test
  include AshenDominionSupport

  Act = Struct.new(:defn, :profile, :actor)

  def test_auto_attacks_are_free_and_fists_are_quick
    ad_boot
    d = @engine.combat.defs
    assert_empty d.action("attack")["costs"].to_h, "an auto-attack costs no stamina: stamina is the techniques' budget"
    assert_empty d.action("shoot")["costs"].to_h
    punch = @engine.gear.defs.weapon_class("fist")["profiles"]["punch"]
    sword = @engine.gear.defs.weapon_class("sword")["profiles"]["slash"]
    assert_operator punch["execution"].to_f + punch["recovery"].to_f, :<, sword["execution"].to_f + sword["recovery"].to_f,
                    "a punch comes round sooner than a sword cut"
    %w[pistol rifle sniper_rifle heavy_gun].each do |cls|
      p = @engine.gear.defs.weapon_class(cls)["profiles"]["fire"]
      assert p["execution"] && p["recovery"], "#{cls} has a cadence of its own"
    end
  end

  # (1.0.23) firearms here have no magazine: 'load' says so at once (it
  # used to fail silently two seconds later)
  def test_load_explains_that_guns_fire_from_what_you_carry
    ad_boot
    c = ad_char("Vex", civ: "meridian_collective", profs: %w[pistol_mastery cybernetics])
    run = lambda do |line|
      s = FakeSession.new(c, "player")
      @engine.dispatcher.dispatch(s, line)
      YamiMUD::ANSI.strip(s.lines.join("\n"))
    end
    gun = c.items.find { |i| i.name =~ /sidearm/ }
    @engine.gear.equip(c, gun, force: true)
    held = @engine.combat.wielded_weapons(c).first
    out = run.("load")
    assert_match(/\A#{Regexp.escape(YamiMUD::ANSI.strip(held.name).sub(/\A./, &:upcase))} has no magazine: it fires straight from the pistol rounds you carry \(40 left\)\. There is nothing to load\.\z/, out)
    assert_equal out, run.("reloadweapon")
    assert_empty @engine.combat.engagements.to_a, "nothing started"
  end

  # (1.0.23) every character starts ready to fire: each weapon that uses
  # ammunition (a proficiency's kit or a heirloom) comes with its own
  RANGED = %w[pistol_mastery rifle_mastery shotgun_mastery sniper_mastery heavy_weapons energy_weapons archery throwing_weapons].freeze

  def test_every_starting_weapon_comes_with_its_ammunition
    ad_boot
    g = @engine.gear
    every = ->(h) { h.items.flat_map { |i| [i] + (i.container? ? every.(i) : []) } }
    needs = lambda do |i|
      w = g.view(i).weapon or next nil
      w["profiles"].values.filter_map { |p| p["ammo"].is_a?(Hash) ? p["ammo"]["type"] : nil }.first
    end
    n = 0
    checked = 0
    ad_data("civilizations").each do |civ, cd|
      starts = cd["heirlooms"].map { |h| [h, %w[swordsmanship engineering]] } + RANGED.map { |p| [cd["heirlooms"].first, ["medicine", p]] }
      starts.each do |heir, profs|
        c = ad_char("Recruit#{n += 1}", civ: civ, profs: profs, heirloom: heir)
        every.(c).each do |i|
          type = needs.(i) or next
          have = every.(c).select { |x| (a = g.view(x).ammo) && a["type"] == type }.sum { |x| YamiMUD::Gear::ItemData.qty(x) }
          assert_operator have, :>=, 20, "#{civ}, #{heir}, #{profs.join(' + ')}: #{YamiMUD::ANSI.strip(i.name)} starts with no #{type}"
          checked += 1
        end
      end
    end
    assert_operator checked, :>=, 30, "starting guns, bows and throwing harnesses checked"
  end

  def test_close_combat_specialists_attack_more_often_with_their_own_weapons
    ad_boot
    kael = ad_char("Kael", profs: %w[unarmed_combat engineering])
    basic = @engine.combat.defs.action("attack")
    fist = { "class" => "fist" }
    sword = { "class" => "sword" }
    hook = @engine.combat.defs.hooks.dig(:formulas, :timing).first
    out = { prep: 0.0, exec: 0.6, recovery: 0.8, factor: 1.0 }
    bonus = ->(c, prof, act = basic) { (out[:exec] / hook.call(out, Act.new(act, prof, c), @engine.api)[:exec]) - 1.0 }
    @rpg.learn_skill(kael, "unarmed_combat", via: "admin", start: 0, force: true)
    @rpg.set_skill(kael, "unarmed_combat", 0) if @rpg.respond_to?(:set_skill)
    low = bonus.(kael, fist)
    @rpg.award_skill_xp(kael, "unarmed_combat", 900, source: "test")
    master = bonus.(kael, fist)
    assert_operator master, :>, low, "the bonus grows with the proficiency"
    assert_in_delta 0.8, master, 0.05, "a Master of unarmed combat: 80% more auto-attacks"
    assert_in_delta 0.0, bonus.(kael, sword), 1e-9, "not with another weapon class"
    assert_in_delta 0.0, bonus.(kael, fist, @engine.combat.defs.action("ad_palm_of_stone")), 1e-9, "auto-attacks only, not techniques"
  end

  def test_companion_damage_follows_its_role
    ad_boot
    data = YAML.load_file(File.join(AD_DATA, "balance.yml"))
    roles = data["companion_roles"]
    comps = data["companions"]
    assert_equal 28, comps.size, "every companion has its number"
    by_role = comps.values.group_by { |c| c["role"] }
    assert_equal %w[guard hunt strike tend], by_role.keys.sort
    assert_operator roles["strike"], :>, roles["hunt"]
    assert_operator roles["hunt"], :>, roles["guard"]
    assert_operator roles["guard"], :>, roles["tend"]
    comps.each { |id, c| assert_operator c["evolved"], :>=, 1.0, "#{id}: an evolved form is never weaker" }
    owner = ad_char("Tamer", civ: "iron_dominion", companion: "bulwark_hound")
    hound = @engine.companions.companions_of(owner).first
    hook = @engine.combat.defs.hooks.dig(:formulas, :damage).reverse.find { |h| h.source_location.first.end_with?("lib/balance.rb") }
    dealt = ->(who) { hook.call([{ "type" => "piercing", "raw" => 10.0 }], Struct.new(:combatant, :target).new(who, nil), @engine.api).first["raw"] }
    assert_in_delta 10.0 * comps["bulwark_hound"]["mult"], dealt.(hound), 1e-9, "a real companion's damage is scaled"
    assert_in_delta 10.0, dealt.(owner), 1e-9, "never a player's"
  end

  def test_healers_and_medics_tend_their_owner
    ad_boot
    owner = ad_char("Mender", civ: "veiled_covenant", companion: "echo_wisp")
    wisp = @engine.companions.companions_of(owner).first
    assert_equal "ad_echo_wisp", @engine.companions.template_of(wisp).id.to_s
    @rpg.set_resource(owner, :health, 20)
    act = Struct.new(:defn).new(@engine.combat.defs.action("ad_soothing_echo"))
    @engine.events.publish(:combat_action_performed, act: act, actor: wisp)
    after = @rpg.resource_value(owner, :health).to_f
    assert_operator after, :>=, 40, "its technique heals its owner (it did nothing before 1.0.12)"
    assert(owner.heard.any? { |l| l.include?("tends your wounds") }, owner.heard.last(3).inspect)
  end

  # (1.0.39: measured here, over many tries, not once in a live fight)
  def test_a_new_player_can_get_away_from_an_elite_and_a_fast_one_more_often
    @t = 0
    ad_boot({ "combat" => { "mode" => "ad_rounds" } })
    c = ad_char("Runner", profs: %w[swordsmanship engineering])
    c["ad_newcomer_until"] = nil
    road = @world.room("ad_wastes:old_highway")
    elite = @world.spawn("ad_catalog:reaver_captain", into: road)
    share = lambda do
      away = Array.new(300) do |i|
        @world.place_character(c, road)
        @c.engage(c, elite)
        act = YamiMUD::Combat::Act.new(id: "f#{i}", seq: i, defn: @c.defs.action(@c.flee_action), actor: c, declared: @c.clock_now, controller: c)
        act.rng = Random.new(i)
        @c.flee!(act)
        c.room.equal?(road) ? 0 : 1
      ensure
        @c.leave(c, reason: :left) if c.fighter&.engagement
      end
      away.sum / 300.0
    end
    new_player = share.call
    assert_includes 0.25..0.5, new_player, "about two tries in five"
    @rpg.set_base(c, "speed", 40)
    assert_operator share.call, :>, new_player + 0.15, "speed gets one away"
  end

end
