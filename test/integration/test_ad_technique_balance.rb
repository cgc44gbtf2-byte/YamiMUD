# frozen_string_literal: true

require_relative "../test_helper"
require "yaml"

# (1.0.12) The Ashen Dominion's technique balance, held in real fights
# (Combat::Simulation: the game's own code on a virtual clock). A fighter
# with statistics 25 and a player's pools (stamina and energy 100) fights a
# passive dummy for three minutes as a player would: the engine's
# auto-attacks going, the technique commanded whenever it is ready and
# affordable. What a technique adds is its damage per second less the
# auto-attacks it took the place of (valued at their average hit with that
# weapon), as a share of a sword's auto-attacks (docs/games/ASHEN_DOMINION.md#balance):
#
#   single target (strike, unarmed, shot)          Novice 0.25, Adept 0.35
#   an art (blast)                                 Novice 0.33 (1.0.42; 0.25 before)
#   area (one target here; more on groups)         Novice 0.15, Adept 0.22
#
# (1.0.42) An art's first strikes cost a third of what they did, as the later
# schools' always have, and add what those do: who fights with one has
# little else. The rest of the roster is held to its own kind by samples.
#
# and every weapon's auto-attacks are within reach of a sword's (ranged a
# little lower), a Master of unarmed combat ahead of a Master swordsman.
class TestAdTechniqueBalance < Minitest::Test
  PACKS = %w[example worldkit rpg resources equipment combat vehicles economy advancement appearance effects ranks skills
             skill_combat ascension companions parties notes extraction territory property warfare construction achievements
             ashen_dominion].freeze
  STATS = %w[strength reflexes durability perception speed intelligence ability_output energy_control].freeze
  WEAPON = { "sword" => "ad_catalog:vibro_saber", "spear" => "ad_catalog:glassfang_spear", "pistol" => "ad_catalog:meridian_sidearm",
             "rifle" => "ad_catalog:collective_carbine", "sniper_rifle" => "ad_catalog:longshot_rifle",
             "heavy_gun" => "ad_catalog:thresher_cannon", "dagger" => "ad_catalog:glass_kris", "axe" => "ad_catalog:reaver_cleaver",
             "hammer" => "ad_catalog:prospector_pick", "bow" => "ad_catalog:dune_bow", "shotgun" => "ad_catalog:scrap_scattergun",
             "energy" => "ad_catalog:arc_pistol", "thrown" => "ad_catalog:throwing_harness", "polearm" => "ad_catalog:bridgekeeper_halberd" }.freeze
  AMMO = { "pistol" => "ad_catalog:pistol_rounds", "rifle" => "ad_catalog:rifle_rounds", "sniper_rifle" => "ad_catalog:rifle_rounds",
           "heavy_gun" => "ad_catalog:heavy_slugs", "bow" => "ad_catalog:bone_arrows", "shotgun" => "ad_catalog:shotgun_shells",
           "thrown" => "ad_catalog:throwing_knives" }.freeze
  TARGET = { "art" => { "Novice" => 0.33, "Adept" => 0.35 }, "single" => { "Novice" => 0.25, "Adept" => 0.35 }, "area" => { "Novice" => 0.15, "Adept" => 0.22 } }.freeze
  ROLE = { "strike" => "single", "unarmed" => "single", "shot" => "single", "blast" => "art", "area" => "area" }.freeze
  SECONDS = 180
  # A technique is used 4 to 35 times in a fight and its target dodges about
  # half of them: twelve fights give an average within about 15% (the tuning
  # used 24 to 120); the band below is wide enough for that and narrow
  # enough to catch a technique at half or double what it should add.
  SEEDS = (1..12).to_a.freeze
  # (1.0.42) Whatever seems outside its limits is measured again with many
  # more fights, and that is what counts: a few fights are luck one time in
  # twenty, and there are a hundred and fifty measurements here.
  AGAIN = (101..172).to_a.freeze
  BAND = 0.4

  # The sandbox, with a fight driven as a player plays it.
  module Driver
    def make_proto(key, side)
      data = { "name" => key, "stats" => side["stats"], "equip" => [side["weapon"]].compact,
               "resources" => { @sys.vital_id => { "max" => 5000.0 }, "stamina" => { "max" => 100.0 }, "energy" => { "max" => 100.0 } },
               "combat" => { "behavior" => side["behavior"] || "balanced", "death" => "sim_down", "actions" => [] } }
      @engine.world.create_prototype(@area, key, "npc", data)
    end

    def fighters(side, index, rooms)
      list = super
      Hash(side["skills"]).each do |sk, lv|
        list.each { |f| @engine.rpg.learn_skill(f, sk, via: "admin", start: lv.to_f, force: true) unless @engine.rpg.value(f, sk).to_f == lv.to_f }
      end
      list
    end

    # Damage per second to the dummy, and the technique's uses per minute.
    def fight(att, tech: nil, seeds: SEEDS, seconds: SECONDS)
      dummy = { "stats" => STATS.to_h { |s| [s, 20] }, "behavior" => "passive" }
      sc = { "rooms" => 0, "sides" => [att.merge("name" => "attacker"), dummy.merge("name" => "dummy")] }
      rooms = layout(sc)
      td = tech && @sys.defs.action(tech)
      out = Hash.new(0.0) # damage and uses by action
      seeds.each do |sd|
        @now = 0.0
        @entries = []
        @sys.seed_source = ->(_id) { 5000 + sd }
        @act_base = @sys.act_count
        a = fighters(sc["sides"][0], 0, rooms).first
        t = fighters(sc["sides"][1], 1, rooms).first
        [a, t].each { |f| reset(f) }
        @sys.engage(a, t, quiet: true)
        @sys.hold(t)
        fa = @sys.fighter(a)
        fa.auto = true
        @sys.kick_auto(a)
        next_try = 0.0
        while @now < seconds
          # (1.0.35: in rounds a player chooses the next action during the one under way)
          free = @sys.rounds?(fa.engagement) ? fa.queue.empty? && !fa.current&.defn.equal?(td) : !fa.busy?
          if td && @now >= next_try && free && @sys.cooldown_left(a, td).zero?
            next_try = @now + 1.0
            begin
              @sys.act(a, td, target: t, by: :player)
            rescue YamiMUD::ValidationError, YamiMUD::RPG::InsufficientResource
              nil
            end
          end
          n = @sys.timeline.next_at
          @now = n && n > @now && n <= @now + 0.25 ? n : @now + 0.25
          @sys.run_timeline(@now)
          @sys.kick_auto(a)
        end
        mine = @entries.select { |x| x["combatant"] == a.id && x["target"] == t.id }
        mine.group_by { |x| x["action"] == tech ? "tech" : "auto" }.each do |k, l|
          out["#{k}_damage"] += l.sum { |x| x["final"].to_f }
          out["#{k}_uses"] += l.map { |x| x["act"] }.uniq.size
        end
        cleanup([a, t])
      end
      out.merge("seconds" => (seconds * seeds.size).to_f)
    end
  end

  def self.sim
    @sim ||= YamiMUD::Combat::Simulation::Runner.new(nil, packs: PACKS).tap { |r| r.singleton_class.prepend(Driver) }
  end
  Minitest.after_run { @sim&.close }

  def sim = self.class.sim

  def attacker(weapon, skills = {})
    ammo = AMMO[weapon]
    { "stats" => STATS.to_h { |s| [s, 25] }, "weapon" => WEAPON[weapon], "skills" => skills,
      "ammo" => ammo && { "proto" => ammo, "count" => 400 } }.compact
  end

  def autos_fight(weapon, skills = {}) = (@autos ||= {})[[weapon, skills]] ||= sim.fight(attacker(weapon, skills))
  # (1.0.36) Weapons against each other over many more fights: heavy shots are
  # few and big, and with SEEDS alone a weapon's share moved by a tenth with
  # the order the tests ran in, as wide as the bands below.
  MANY = (1..(SEEDS.size * 5)).to_a.freeze
  LATER = %w[dagger axe hammer polearm shotgun energy thrown bow].freeze # (wider bands, fewer fights)
  def autos(weapon, skills = {})
    f = (@many ||= {})[[weapon, skills]] ||= sim.fight(attacker(weapon, skills), seeds: LATER.include?(weapon) ? MANY.first(20) : MANY)
    f["auto_damage"] / f["seconds"]
  end

  # The same over many more fights.
  def autos_again(weapon, skills = {})
    f = (@long ||= {})[[weapon, skills]] ||= sim.fight(attacker(weapon, skills), seeds: (201..500).to_a)
    f["auto_damage"] / f["seconds"]
  end

  # What a technique adds per second: its own damage, less the auto-attacks
  # it took the place of (valued at their average hit, not that fight's
  # luck).
  def added(weapon, tech, seeds: SEEDS)
    base = seeds.size > SEEDS.size ? (@base ||= {})[weapon] ||= sim.fight(attacker(weapon), seeds: seeds) : autos_fight(weapon)
    f = sim.fight(attacker(weapon), tech: tech, seeds: seeds)
    per_hit = base["auto_damage"] / [base["auto_uses"], 1].max
    autos = base["auto_uses"] * f["seconds"] / base["seconds"]
    [(f["tech_damage"] - ((autos - f["auto_uses"]) * per_hit)) / f["seconds"], f["tech_uses"]]
  end

  def techniques
    p = YAML.load_file(File.join(YamiMUD::ROOT, "content", "ashen_dominion", "data", "proficiencies.yml"))
    # (1.0.13) the seven categories; these are the hand-balanced abilities
    # (the generated ones are held to them by test_ad_progression's envelope)
    p.reject { |c, _| c == "general" }.flat_map { |_, list| list.flat_map { |k, x| (x["abilities"] || []).map { |a| a.merge("prof" => k) } } }
  end

  def weapon_for(a)
    # (for any of several kinds: the first. Bare hands were measured before,
    # and two thirds of what the technique does.)
    w = Array(a["wielding"]).first || (a["type"] == "shot" ? "pistol" : (%w[strike area].include?(a["type"]) && !a["damage"] ? "sword" : nil))
    w = "heavy_gun" if a["type"] == "shot" && a["wielding"].nil? && a["prof"] == "heavy_weapons"
    w
  end

  def test_auto_attacks_are_fair_across_weapons_and_specialists_attack_more
    sword = autos("sword")
    assert_operator sword, :>, 0
    { "spear" => 0.85..1.1, "pistol" => 0.8..1.0, "rifle" => 0.85..1.05, "sniper_rifle" => 0.85..1.05, "heavy_gun" => 0.85..1.05,
      # (1.0.42) the weapons that came after the first six: daggers did 143%,
      # energy weapons 124%, polearms 120%
      "dagger" => 0.85..1.1, "axe" => 0.85..1.1, "hammer" => 0.7..0.95, "polearm" => 0.8..1.05, "shotgun" => 0.85..1.05,
      "energy" => 0.95..1.25, "thrown" => 0.9..1.15, "bow" => 0.6..0.85, # (an archer's techniques do the more)
      nil => 0.65..0.9 }.each do |w, band|
      share = autos(w) / sword
      share = autos_again(w) / autos_again("sword") unless band.cover?(share.round(3))
      assert_includes band, share.round(3), "#{w || 'bare hands'}: #{(share * 100).round}% of a sword's auto-attacks"
    end
    master_fist = autos(nil, { "unarmed_combat" => 900 })
    master_sword = autos("sword", { "swordsmanship" => 900 })
    assert_operator master_fist, :>, master_sword, "a Master of unarmed combat out-damages a Master swordsman with auto-attacks"
    gain = master_fist / autos(nil)
    gain = autos_again(nil, { "unarmed_combat" => 900 }) / autos_again(nil) unless gain > 1.6 # (1.65 over hundreds of fights)
    assert_operator gain, :>, 1.6, "and attacks far more often than an untrained fighter"
  end

  def test_every_damage_technique_adds_what_its_role_and_rank_promise
    ref = autos("sword")
    off = []
    techniques.each do |a|
      role = ROLE[a["type"]] or next
      w = weapon_for(a)
      gain, uses = added(w, a["id"])
      assert_operator uses, :>, 0, "#{a['id']} is used"
      share = gain / ref
      want = TARGET[role][a["rank"] || "Novice"]
      band = (want * (1 - BAND)..want * (1 + BAND))
      share = added(w, a["id"], seeds: AGAIN).first / ref unless band.cover?(share)
      off << "#{a['id']} #{share.round(2)} (#{want})" unless band.cover?(share)
    end
    assert_empty off, "techniques outside their role's band (share of a sword's auto-attacks, target in brackets)"
  end

  # (1.0.42) The generated roster, sampled. A weapon technique is a multiple
  # of the weapon's own damage, so those of light weapons did a third to a
  # half of what others of their kind and rank do.
  LIGHT = { "ad_quick_stab" => ["dagger", 0.38], "ad_backstab" => ["dagger", 0.32], "ad_throat_cut" => ["dagger", 0.42], "ad_vital_point" => ["dagger", 0.48],
            "ad_death_blossom" => ["dagger", 0.55], "ad_blade_cyclone" => ["thrown", 0.44], "ad_double_toss" => ["thrown", 0.48],
            "ad_quickdraw_shot" => ["pistol", 0.38], "ad_bullet_ballet" => ["pistol", 0.44], "ad_aimed_arrow" => ["bow", 0.38],
            "ad_arrow_rain" => ["bow", 0.38], "ad_room_clearer" => ["shotgun", 0.44], "ad_aether_lance_volley" => ["energy", 0.44],
            "ad_cleave" => ["axe", 0.38] }.freeze

  def test_light_weapons_techniques_keep_up_with_their_kind
    ref = autos("sword")
    off = LIGHT.filter_map do |id, (w, want)|
      band = (want * 0.6..want * 1.5)
      share = added(w, id).first / ref
      share = added(w, id, seeds: AGAIN).first / ref unless band.cover?(share)
      "#{id} #{share.round(2)} (#{want})" unless band.cover?(share)
    end
    assert_empty off
  end

  # A Grandmaster's technique waits ninety seconds or more: whatever its
  # school, it is worth the wait. (24 to 137 before.)
  def test_every_ultimate_is_one
    data = YAML.load_file(File.join(YamiMUD::ROOT, "content", "ashen_dominion", "data", "techniques.yml"))
    hurts = %w[heavy flurry area reach cc]
    off = data.flat_map { |_, l| l.to_a }.filter_map do |pid, spec|
      id, _, stage, kind = spec["techniques"].last
      next unless stage == 6 && hurts.include?(kind)

      w = Array(spec["wielding"]).first || (pid == "dual_wielding" || spec["style"] == "weapon" ? "sword" : nil)
      # (used once a fight, so the fights are short and many)
      blow = lambda do |seeds|
        f = sim.fight(attacker(w), tech: id, seeds: seeds, seconds: 16)
        f["tech_damage"] / [f["tech_uses"], 1].max
      end
      band = kind == "area" || kind == "cc" ? 35..130 : 55..170
      n = blow.call((1..50).to_a)
      n = blow.call((1001..1300).to_a) unless band.cover?(n)
      "#{id} #{n.round}" unless band.cover?(n)
    end
    assert_empty off, "damage of one use"
  end
end
