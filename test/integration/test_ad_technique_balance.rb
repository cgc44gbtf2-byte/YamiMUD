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
#   single target (strike, unarmed, shot, blast)  Novice 0.25, Adept 0.35
#   area (one target here; more on groups)         Novice 0.15, Adept 0.22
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
             "heavy_gun" => "ad_catalog:thresher_cannon" }.freeze
  AMMO = { "pistol" => "ad_catalog:pistol_rounds", "rifle" => "ad_catalog:rifle_rounds", "sniper_rifle" => "ad_catalog:rifle_rounds",
           "heavy_gun" => "ad_catalog:heavy_slugs" }.freeze
  TARGET = { "single" => { "Novice" => 0.25, "Adept" => 0.35 }, "area" => { "Novice" => 0.15, "Adept" => 0.22 } }.freeze
  ROLE = { "strike" => "single", "unarmed" => "single", "shot" => "single", "blast" => "single", "area" => "area" }.freeze
  SECONDS = 180
  # A technique is used 4 to 35 times in a fight and its target dodges about
  # half of them: twelve fights give an average within about 15% (the tuning
  # used 24 to 120); the band below is wide enough for that and narrow
  # enough to catch a technique at half or double what it should add.
  SEEDS = (1..12).to_a.freeze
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
    def fight(att, tech: nil, seeds: SEEDS)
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
        while @now < SECONDS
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
      out.merge("seconds" => (SECONDS * seeds.size).to_f)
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
  def autos(weapon, skills = {})
    f = (@many ||= {})[[weapon, skills]] ||= sim.fight(attacker(weapon, skills), seeds: MANY)
    f["auto_damage"] / f["seconds"]
  end

  # What a technique adds per second: its own damage, less the auto-attacks
  # it took the place of (valued at their average hit, not that fight's
  # luck).
  def added(weapon, tech)
    base = autos_fight(weapon)
    f = sim.fight(attacker(weapon), tech: tech)
    per_hit = base["auto_damage"] / [base["auto_uses"], 1].max
    [(f["tech_damage"] - ((base["auto_uses"] - f["auto_uses"]) * per_hit)) / f["seconds"], f["tech_uses"]]
  end

  def techniques
    p = YAML.load_file(File.join(YamiMUD::ROOT, "content", "ashen_dominion", "data", "proficiencies.yml"))
    # (1.0.13) the seven categories; these are the hand-balanced abilities
    # (the generated ones are held to them by test_ad_progression's envelope)
    p.reject { |c, _| c == "general" }.flat_map { |_, list| list.flat_map { |k, x| (x["abilities"] || []).map { |a| a.merge("prof" => k) } } }
  end

  def weapon_for(a)
    w = a["wielding"] || (a["type"] == "shot" ? "pistol" : (%w[strike area].include?(a["type"]) && !a["damage"] ? "sword" : nil))
    w = "heavy_gun" if a["type"] == "shot" && a["wielding"].nil? && a["prof"] == "heavy_weapons"
    w
  end

  def test_auto_attacks_are_fair_across_weapons_and_specialists_attack_more
    sword = autos("sword")
    assert_operator sword, :>, 0
    { "spear" => 0.85..1.1, "pistol" => 0.8..1.0, "rifle" => 0.85..1.05, "sniper_rifle" => 0.85..1.05, "heavy_gun" => 0.85..1.05,
      nil => 0.65..0.9 }.each do |w, band|
      share = autos(w) / sword
      assert_includes band, share.round(3), "#{w || 'bare hands'}: #{(share * 100).round}% of a sword's auto-attacks"
    end
    master_fist = autos(nil, { "unarmed_combat" => 900 })
    master_sword = autos("sword", { "swordsmanship" => 900 })
    assert_operator master_fist, :>, master_sword, "a Master of unarmed combat out-damages a Master swordsman with auto-attacks"
    assert_operator master_fist / autos(nil), :>, 1.6, "and attacks far more often than an untrained fighter"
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
      off << "#{a['id']} #{share.round(2)} (#{want})" unless (want * (1 - BAND)..want * (1 + BAND)).cover?(share)
    end
    assert_empty off, "techniques outside their role's band (share of a sword's auto-attacks, target in brackets)"
  end
end
