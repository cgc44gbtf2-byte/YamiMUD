# frozen_string_literal: true

# Proficiencies, abilities and trainers (data/proficiencies.yml).
#
# Proficiencies are skills of the classless skill system (docs/SKILLS.md):
# reused bundled skills are renamed and re-categorised for this setting with
# configure_rpg_skill (the bundled pack's techniques, passives and
# trainers stay as they are); the rest are new skills. Abilities are
# standalone techniques, each with a combat action built from its `type`,
# so the combat system resolves them like any other action.

# -- firearms: weapon classes, ammunition -----------------------------------------
# Each firearm class draws ammunition of its own type from the carrier's
# packs (no magazine to reload: an Ashen Dominion choice, kept simple).
#
# (1.0.39) Aim, not muscle: what a pistol, a rifle, a sniper rifle or a bow
# does grows with Perception, for basic attacks and techniques alike. The
# heavy gun and the scattergun grow with Strength like any other blow
# (someone has to hold them down), energy weapons with Ability Output.
AD_AIMED = { perception: 1.5 }.freeze
weapon_class :pistol, category: :weapon, hands: 1, damage: %w[piercing] do
  # (1.0.12 balance: each firearm has its own cadence, its damage set to it)
  profile :fire, noun: "shot", damage: [3, 6], types: %w[piercing], range: [1, 25], interval: 1.2, execution: 0.3, recovery: 0.45,
                 ammo: { type: "pistol_round", per_shot: 1 }, stats: AD_AIMED, penetration: 6 # (1.0.36: 3 before; its light rounds lost most to armour)
end
weapon_class :rifle, category: :weapon, hands: 2, damage: %w[piercing] do
  profile :fire, noun: "shot", damage: [4, 8], types: %w[piercing], range: [1, 50], interval: 1.6, execution: 0.4, recovery: 0.6,
                 ammo: { type: "rifle_round", per_shot: 1 }, stats: AD_AIMED, penetration: 5
end
weapon_class :sniper_rifle, name: "Sniper rifle", category: :weapon, hands: 2, damage: %w[piercing] do
  profile :fire, noun: "shot", damage: [15, 26], types: %w[piercing], range: [3, 90], interval: 3.0, execution: 0.8, recovery: 1.6,
                 ammo: { type: "rifle_round", per_shot: 1 }, stats: AD_AIMED, penetration: 8
end
weapon_class :heavy_gun, name: "Heavy weapon", category: :weapon, hands: 2, damage: %w[piercing explosive] do
  profile :fire, noun: "burst", damage: [9, 16], types: %w[piercing explosive], range: [1, 40], interval: 2.4, execution: 0.7, recovery: 1.3,
                 ammo: { type: "heavy_slug", per_shot: 1 }, penetration: 7
end

# -- categories ---------------------------------------------------------------------
# (1.0.13) seven categories (was four: combat, supernatural, technical,
# survival). Categories are definitions only: nothing a character has
# records one.
{ ad_melee: "Melee Combat", ad_ranged: "Ranged Combat", ad_tactical: "Tactical Combat", ad_supernatural: "Supernatural",
  ad_technology: "Technology", ad_survival: "Survival", ad_production: "Production" }
  .each_with_index { |(id, name), i| skill_category id, name: name, order: 1 + i }

# (1.0.13) Mastery has six stages: the bundled five, and Grandmaster at the
# maximum. A stage is mastery of one proficiency, never a character level.
configure_rank_ladder :skill_ranks do
  rank "Novice", 0
  rank "Apprentice", 200
  rank "Adept", 400
  rank "Expert", 650
  rank "Master", 900
  rank "Grandmaster", 1000
end

# (1.0.13) Practice by use: an aether art, a device or a utility is
# practised by using its techniques. Each proficiency without a practice
# rule of its own, and each whose rule is its techniques, gets all of its
# techniques (the newer ones too); (1.0.36) so does each that no blow of a
# weapon practises (mech piloting, survival, tracking).
AD_PRACTICE = lambda do |p|
  rules = Array(p["practice"]).map(&:dup)
  ids = Array(p["abilities"]).map { |a| a["id"] }
  tech = rules.find { |r| r["on"].to_s == "technique" }
  if tech
    tech["when"] = { "techniques" => (Array(tech.dig("when", "techniques")) + ids).uniq }
  elsif rules.none? { |r| r["on"].to_s == "combat_hit" } || %w[weapon shot unarmed].none? { |st| ADLib::TECHNIQUES.dig(p["category"], p["id"], "style") == st }
    rules << { "on" => "technique", "xp" => 4, "when" => { "techniques" => ids } }
  end
  rules
end

# (1.0.13) Weapons for the new proficiencies: the scattergun (Shotgun
# Mastery), the bow (Archery) and thrown knives from a harness (Throwing
# Weapons), each drawing its own ammunition, like the firearms above.
weapon_class :shotgun, category: :weapon, hands: 2, damage: %w[piercing] do
  profile :fire, noun: "blast", damage: [6, 12], types: %w[piercing], range: [1, 12], interval: 2.0, execution: 0.5, recovery: 0.9,
                 ammo: { type: "shotgun_shell", per_shot: 1 }, penetration: 2
end
configure_weapon_class :bow do
  profile :shoot, noun: "arrow", damage: [4, 9], types: %w[piercing], range: [3, 60], interval: 1.8, execution: 0.5, recovery: 0.7,
                  ammo: { type: "arrow", per_shot: 1 }, stats: AD_AIMED, penetration: 3
end
configure_weapon_class :thrown do
  profile :throw, noun: "knife", damage: [3, 6], types: %w[piercing], range: [1, 15], interval: 1.2, execution: 0.3, recovery: 0.4,
                  ammo: { type: "throwing_knife", per_shot: 1 }, penetration: 2
end

# -- the proficiencies ------------------------------------------------------------------
# Bundled skills used under another name or category: only those fields
# (and practice, where this setting adds its own) are changed.
#
# (1.2.0) Fire, ice, lightning and stone asked for 100 in Elemental Magic,
# which nobody in this world teaches (it is out of play, below): only who
# chose one of them at creation had it, and every trainer turned the others
# away. They ask for their statistics, as the other arts do.
AD_ELEMENTS = %w[fire_manipulation ice_manipulation lightning_manipulation earth_manipulation].freeze
ADLib::PROFS.each_with_index do |(id, p), i|
  category = :"ad_#{p['category']}"
  if p["reuse"]
    name = p["name"]
    practice = AD_PRACTICE.(p)
    configure_rpg_skill p["reuse"].to_sym, **{ name: name, category: category, order: 100 + i }.compact do
      if AD_ELEMENTS.include?(p["reuse"])
        prereq :elemental_magic, nil
        parent nil
      end
      Array(practice).each { |r| practice(**r.transform_keys(&:to_sym)) }
      mastery "Master" # (as the others)
    end
  else
    rpg_skill id.to_sym, name: p["name"] || id.split("_").map(&:capitalize).join(" "), category: category, order: 100 + i do
      parent p["parent"].to_sym if p["parent"]
      Hash(p["prereqs"]).each { |skill, min| prereq skill.to_sym, min }
      stats(**Hash(p["stats"]).transform_keys(&:to_sym)) if p["stats"]
      scaling(**Hash(p["scaling"]).transform_keys(&:to_sym)) if p["scaling"]
      methods %w[trainer practice combat crafting gathering exploration training book quest achievement instructor]
      AD_PRACTICE.(p).each { |r| practice(**r.transform_keys(&:to_sym)) }
      milestone at: "Master", name: "Master of #{id.split('_').map(&:capitalize).join(' ')}"
      mastery "Master"
    end
  end
end

# -- abilities ---------------------------------------------------------------------------
# A combat action per ability, from its type. Damage and accuracy come
# from the data; an ability without damage is a utility whose technique
# effects do the work.
AD_ACTION = lambda do |a, order|
  type = a["type"].to_s
  base = { name: a["name"], description: a["description"], order: order }
  base[:prep] = a["prep"] if a["prep"]
  base[:cooldown] = a["cooldown"] if a["cooldown"]
  base[:costs] = a["costs"].transform_keys(&:to_sym) if a["costs"]
  base[:hits] = a["hits"] if a["hits"]
  base[:crit] = a["crit"] if a["crit"]
  base[:stagger] = a["stagger"] if a["stagger"]
  base[:pattern] = a["pattern"].to_sym if a["pattern"]
  case a["accuracy"]
  when Numeric then base[:flat_accuracy] = a["accuracy"]
  when Hash then base[:accuracy] = a["accuracy"]
  end
  damage = a["damage"]
  mult = a.key?("mult") ? a["mult"] : nil
  case type
  when "strike"
    # (1.0.13) a counter answers through the opening a parry or dodge gave
    base.merge(category: a["counter"] ? :counter : :heavy_attack, kind: :attack, uses: :weapon, mult: mult || 1.0)
  when "unarmed"
    cat = a["counter"] ? :counter : :unarmed_attack
    damage ? base.merge(category: cat, kind: :attack, uses: :unarmed, damage: damage)
           : base.merge(category: cat, kind: :attack, uses: :unarmed, mult: mult || 1.0)
  when "shot"
    h = base.merge(category: :ranged_attack, kind: :attack, uses: :ranged, projectile: :bullet, mult: mult || 1.0)
    # (1.0.13) a shot into the rooms beyond (reach techniques)
    h[:range] = { rooms: a["range"].to_i, effective: [a["range"].to_i - 1, 1].max } if a["range"].to_i.positive?
    h[:category] = :counter if a["counter"]
    h
  when "area"
    if damage
      base.merge(category: :special, kind: :attack, uses: :none, damage: damage, pattern: base[:pattern] || :room)
    else
      base.merge(category: :heavy_attack, kind: :attack, uses: :weapon, mult: mult || 1.0, pattern: base[:pattern] || :room)
    end
  when "blast", "debuff"
    h = base.merge(category: :special, kind: :attack, uses: :none, damage: damage || [{ "type" => "psychic", "base" => [1, 2] }])
    h[:accuracy] ||= { "perception" => 0.5, "intelligence" => 0.5 }
    if a["range"].to_i.positive?
      h[:projectile] = :beam
      h[:range] = { rooms: a["range"].to_i, effective: [a["range"].to_i - 1, 0].max }
    end
    h
  when "stance"
    base.merge(category: :defend, kind: :defense, defense: :guard, sets_state: :guarding, window: 3)
  else # heal, buff
    base.merge(category: :special, kind: :utility)
  end
end

AD_REQUIRES = lambda do |req|
  conds = Hash(req).map { |stat, min| { stat: stat.to_sym, min: min } }
  case conds.size
  when 0 then nil
  when 1 then conds.first
  else { all: conds }
  end
end

# (1.0.13) How a technique is learned (data/techniques.yml; lib/techniques.rb):
#   trainer, reputation  from a trainer (reputation: once standing with one
#                        of the civilizations whose trainers teach the
#                        proficiency is Honoured; any of them will do)
#   milestone            at once, on reaching its stage
#   research, relic, codex_*  taught by this game's scripts (lib/techniques.rb)
AD_TECH_MODE = lambda do |a|
  next :auto if a["starter"]

  case a["learn"].to_s
  when "", "trainer", "reputation" then :trainer
  when "milestone" then :auto
  else :script
  end
end
# (1.0.13) Reputation techniques: standing with any civilization that teaches
# the proficiency, to learn (learn_requires); once learned, they stay usable
# whatever happens to that standing.
AD_REPUTATION = lambda do |civs|
  need = ADLib.setting(:techniques, :reputation_standing) || 400
  rep = civs.uniq.map { |c| { faction: ADLib.civ(c)["faction"], min: need } }
  rep.size == 1 ? rep.first : { any: rep }
end
AD_TECH_LEARN_REQUIRES = ->(p, a) { a["learn"].to_s == "reputation" ? AD_REPUTATION.(Hash(p["trainers"]).keys) : nil }

AD_EFFECTS = lambda do |list|
  Array(list).map do |e|
    e = e.transform_keys(&:to_sym)
    e[:modifier] = e[:modifier].transform_keys(&:to_sym) if e[:modifier].is_a?(Hash)
    e
  end
end

# (1.0.12) How an ability is headed when used (data/combat_presentation.yml):
# by its proficiency's category, an ultimate by its long cooldown, a
# stance as a defense. Words only.
AD_PRES = ADLib.load("combat_presentation").then do |pres|
  # (1.0.13) the roster's own build-ups (data/technique_buildups.yml)
  more = ADLib.load("technique_buildups").transform_values { |line| { "activate" => line } }
  ADLib::COMBINED.merge(ADLib::SYNC).each_value { |a| more[a["id"]] = { "activate" => a["line"] } if a["line"] }
  pres.merge("abilities" => more.merge(Hash(pres["abilities"])))
end.freeze
AD_KIND = lambda do |category, a|
  next "defense" if a["type"] == "stance"
  # (1.0.13) a staged technique is an ultimate at Grandmaster only (a long
  # summon or fortification is not); older abilities by their cooldown
  if a["stage"]
    next "ultimate" if a["stage"].to_i == 6
  elsif a["cooldown"].to_f >= AD_PRES["ultimate_cooldown"].to_f && AD_PRES["ultimate_cooldown"].to_f.positive?
    next "ultimate"
  end

  (AD_PRES.dig("kinds", category.to_s) || "ability").to_s
end
AD_ACTION_PRES = lambda do |category, a|
  out = { presentation: { kind: AD_KIND.(category, a) } }
  # (1.0.12) a ranged art is carried as a beam (AD_ACTION); only an energy
  # one is told as a beam: a drone strike or a kinetic lance by its name
  if %w[blast debuff].include?(a["type"]) && a["range"].to_i.positive? &&
     !Array(a["damage"]).any? { |d| %w[energy lightning].include?(d["type"].to_s) }
    out[:presentation][:noun] = a["name"].to_s
  end
  msgs = AD_PRES.dig("abilities", a["id"].to_s)
  out[:messages] = msgs if msgs
  out
end

order = 900
ADLib::PROFS.each do |id, p|
  skill = ADLib.skill_of(id)
  Array(p["abilities"]).each do |a|
    order += 1
    combat_action a["id"].to_sym, **AD_ACTION.(a, order).merge(AD_ACTION_PRES.(p["category"], a))
    equipment = a["wielding"] ? { wielding: a["wielding"] } : nil
    starter = a["starter"]
    skill_technique a["id"].to_sym, **{
      name: a["name"], description: a["description"], kind: (%w[buff heal stance].include?(a["type"]) ? :ability : :technique),
      skills: { skill.to_sym => a["rank"] || "Novice" },
      requires: AD_REQUIRES.(a["requires"]),
      learn_requires: AD_TECH_LEARN_REQUIRES.(p, a),
      mode: AD_TECH_MODE.(a),
      hint: %w[script trainer].include?(AD_TECH_MODE.(a).to_s) && !["", "trainer"].include?(a["learn"].to_s) ? ADTechGen.learn_words(a) : nil,
      action: a["id"].to_sym,
      equipment: equipment,
      effects: a["effects"] ? AD_EFFECTS.(a["effects"]) : nil
    }.compact
  end
end

# (1.0.13) Combined techniques: every proficiency at its stage (all of them,
# never a class), the base proficiency's statistic and the others', and
# the way each is learned (lib/techniques.rb teaches the script routes).
AD_COMBINED_MODE = lambda do |a|
  r = Array(a["learn"])
  if r.include?("trainer") || r.include?("reputation") then :trainer
  elsif r.include?("milestone") then :auto
  elsif r.include?("manual") then :book
  elsif r.include?("equipment") then :equipment
  else :script
  end
end
AD_COMBINED_LEARN_REQUIRES = lambda do |a|
  next nil unless Array(a["learn"]).include?("reputation")

  AD_REPUTATION.(a["combined"].keys.flat_map { |pid| Hash(ADLib::PROFS.dig(pid, "trainers")).keys })
end
ADLib::COMBINED.each_value do |a|
  order += 1
  cat = ADLib::PROFS.dig(a["prof"], "category")
  pres = AD_ACTION_PRES.(cat, a)
  pres[:presentation][:kind] = "combined" unless %w[ultimate defense].include?(pres[:presentation][:kind].to_s)
  combat_action a["id"].to_sym, **AD_ACTION.(a, order).merge(pres)
  mode = AD_COMBINED_MODE.(a)
  equipment = [a["wielding"] && { wielding: a["wielding"] }, a["equipment_route"]].compact
  equipment = equipment.size > 1 ? { all: equipment } : equipment.first
  skill_technique a["id"].to_sym, **{
    name: a["name"], description: a["description"], kind: (%w[buff heal stance].include?(a["type"]) ? :ability : :technique),
    skills: a["combined"].to_h { |pid, st| [ADLib.skill_of(pid).to_sym, ADTechGen::STAGES[st - 1]] },
    requires: AD_REQUIRES.(a["requires"]),
    learn_requires: AD_COMBINED_LEARN_REQUIRES.(a),
    mode: mode,
    hint: %i[script trainer book equipment].include?(mode) ? ADTechGen.learn_words(a) : nil,
    action: a["id"].to_sym,
    equipment: equipment ? equipment.transform_keys(&:to_sym) : nil,
    effects: a["effects"] ? AD_EFFECTS.(a["effects"]) : nil
  }.compact
end

# (1.0.13) Synchronized techniques: the character's half (lib/core.rb
# ADLib::SYNC), learned only together with a companion that fits
# (lib/synchronized.rb teaches them; its action check keeps them for when
# that companion is beside you and able).
ADLib::SYNC.each_value do |a|
  order += 1
  cat = ADLib::PROFS.dig(a["prof"], "category")
  pres = AD_ACTION_PRES.(cat, a)
  pres[:presentation][:kind] = "synchronized"
  combat_action a["id"].to_sym, **AD_ACTION.(a, order).merge(pres)
  w = a.dig("sync", "with")
  who = Array(w["roles"]).first || Array(w["kinds"]).first || Array(w["category"]).join(" or ")
  skill_technique a["id"].to_sym, **{
    name: a["name"], description: a["description"], kind: (%w[buff heal stance].include?(a["type"]) ? :ability : :technique),
    skills: a["combined"].to_h { |pid, st| [ADLib.skill_of(pid).to_sym, ADTechGen::STAGES[st - 1]] },
    requires: AD_REQUIRES.(a["requires"]),
    mode: :script,
    hint: "learned beside #{who.to_s.match?(/\A[aeiou]/) ? 'an' : 'a'} #{who.to_s.empty? ? 'companion' : who} you trust (bond #{a.dig('sync', 'bond')})"[0, 160],
    action: a["id"].to_sym,
    effects: a["effects"] ? AD_EFFECTS.(a["effects"]) : nil
  }.compact
end

# General abilities: no proficiency needed; a script teaches them (new
# characters whose proficiencies leave them short of four; trainers too).
ADLib::GENERAL_ABILITIES.each do |a|
  order += 1
  combat_action a["id"].to_sym, **AD_ACTION.(a, order).merge(AD_ACTION_PRES.("survival", a))
  skill_technique a["id"].to_sym, **{
    name: a["name"], description: a["description"], kind: :ability, mode: :script, action: a["id"].to_sym, hint: "from any civilization's instructors",
    requires: AD_REQUIRES.(a["requires"]), effects: a["effects"] ? AD_EFFECTS.(a["effects"]) : nil
  }.compact
end

# Starting abilities are this game's introductory abilities (1.0.12: up to
# eight; settings character.minimum_abilities): the bundled Swordsmanship's
# two Novice techniques, learned at once in its own game, are taught by
# trainers here instead, so that a new swordsman starts with this game's.
# (configure_rpg_skill replaces a skill's whole unlock list, so the
# bundled list is repeated here with only those two modes changed.)
configure_rpg_skill :swordsmanship do
  unlock :quick_slash, at: "Novice", mode: :trainer, action: :quick_slash, description: "A fast, light cut."
  unlock :basic_thrust, at: "Novice", mode: :trainer, action: :basic_thrust, description: "A straight thrust."
  unlock :sweeping_cut, at: "Apprentice", mode: :trainer, action: :sweeping_cut, description: "A wide cut at everyone in front of you."
  unlock :defensive_stance, description: "A guard that gives nothing away.", at: "Apprentice", mode: :trainer, kind: :stance, action: :defensive_stance,
                            effects: [{ modifier: { stat: :durability, op: :add, value: 4 }, duration: 20, message: "You settle into a defensive stance." }]
  unlock :crescent_strike, description: "A rising, curved cut that carries all your weight.", at: "Adept", mode: :trainer, action: :crescent_strike
  unlock :blade_counter, description: "Turn their missed blow into your cut.", at: "Adept", mode: :trainer, action: :blade_counter
  unlock :phantom_cut, description: "A cut nobody sees until it has already landed.", at: "Expert", mode: :trainer, action: :phantom_cut
  unlock :sovereign_blade, description: "The master's cut: everything you know of the sword in one stroke.", at: "Master", mode: :trainer, action: :sovereign_blade
end

# (1.0.37) The bundled techniques whose teacher, book, scroll or relic
# isn't in this world: the capitals' trainers teach them, wherever the first
# proficiency of each is taught.
AD_BUNDLED = %i[shield_bash guarded_counter guardian_stance flame_infused_blade burning_crescent crimson_blade_storm thunder_volley
                restorative_pulse regenerative_aura flame_bolt].freeze
AD_BUNDLED_OF = { swordsmanship: %w[shield_bash guarded_counter guardian_stance flame_infused_blade burning_crescent crimson_blade_storm],
                  archery: %w[thunder_volley], restoration: %w[restorative_pulse regenerative_aura], fire_manipulation: %w[flame_bolt] }.freeze
AD_BUNDLED.each { |id| configure_skill_technique id, mode: :trainer }
configure_skill_technique :flame_bolt, skills: { fire_manipulation: "Novice" }
# (1.0.42) Asked for and priced like this game's own of their rank: Adepts
# need 14 of a statistic here, not 40; a Novice's fire costs 3, not 10.
configure_skill_technique :restorative_pulse, requires: { stat: :energy_control, min: 12 }
configure_skill_technique :regenerative_aura, requires: { stat: :energy_control, min: 14 }
{ flame_bolt: { cooldown: 6, costs: { energy: 3 } }, burning_crescent: { costs: { stamina: 5, energy: 4 } },
  crimson_blade_storm: { costs: { stamina: 9, energy: 6 } }, charged_arrow: { costs: { stamina: 3, energy: 2 } },
  thunder_volley: { costs: { stamina: 8, energy: 6 } }, restorative_pulse: { costs: { energy: 6 } },
  regenerative_aura: { costs: { energy: 12 } } }.each { |id, attrs| configure_combat_action id, **attrs }
configure_skill_technique :steady_hands, name: "Steady Aim" # (Ashen Dominion has a Steady Hands of its own)

# (1.0.37) The bundled skills with no part in this game: nothing teaches,
# practises or asks for them, and 'skill tree' offered them as "open to
# learn". Whoever has one keeps it.
skill_policy out_of_play: %w[
  beast_taming camouflage water_manipulation beast_training concealment energy_projection herbal_medicine counterattacking disguise
  energy_absorption familiar_bonding history leatherworking staff_mastery wind_manipulation arcane_knowledge light_armor_mastery riding
  tailoring flying jewelcrafting medium_armor_mastery monster_knowledge energy_sensing heavy_armor_mastery light_manipulation sailing
  conjuration cooking damage_mitigation darkness_manipulation energy_concealment piloting scythe_mastery appraisal carpentry
  energy_resistance metal_manipulation summoning whip_mastery chain_mastery investigation leadership mechanical_operation necromancy
  diplomacy enchantment inscription poison_manipulation trap_detection binding gemcutting lockpicking persuasion sound_manipulation
  barrier_magic intimidation sleight_of_hand deception logging spatial_magic temporal_magic fishing grappling negotiation transformation
  hunting suppression teaching divination skinning farming mounted_combat ritual_magic curse_magic one_handed_swordsmanship
  two_handed_swordsmanship dual_swordsmanship flame_reinforcement flame_constructs striking kicking joint_manipulation
  defensive_swordsmanship offensive_swordsmanship precision_swordsmanship offensive_manipulation defensive_manipulation
  construct_manipulation utility_manipulation sword_and_shield quickdraw_swordsmanship elemental_magic anatomy firearms
  flame_projection
]

# -- trainers -------------------------------------------------------------------------------
# (1.2.0) The engine's own example trainers stand in its training area, where
# nobody in this world can go, and help pages sent people to them. The
# trainers below teach all they did.
%i[village_swordsman guard_captain wandering_blade hermit physician].each { |id| remove_skill_trainer id }

# One trainer hall per capital: it teaches every proficiency its
# civilization's trainers teach, up to the depth in the data. Outsiders
# may train there too once the civilization thinks well enough of them
# (standing `cross_training_standing`); nobody is ever locked out of a
# proficiency for good.
ADLib.civ_ids.each do |civ|
  cdef = ADLib.civ(civ)
  skills = {}
  techniques = []
  ADLib::PROFS.each do |id, p|
    max = Hash(p["trainers"])[civ]
    next unless max

    fee = (ADLib.setting(:training, :fee) || "5 + level / 10").to_s
    skills[ADLib.skill_of(id).to_sym] = { max: [max.to_i, 1000].min, xp: 40, fee: { ADLib.currency.to_sym => fee } }
    # (1.0.13) only what trainers teach (others: milestones, research,
    # codices, relics; lib/techniques.rb)
    techniques.concat(Array(p["abilities"]).reject { |a| a["starter"] || !%w[trainer reputation].include?((a["learn"] || "trainer").to_s) }
                                           .map { |a| a["id"] })
  end
  # Prerequisite skills a proficiency needs (Weapon Mastery before Swordsmanship).
  skills[:weapon_mastery] ||= { max: 300, xp: 40, fee: { ADLib.currency.to_sym => "5 + level / 20" } } if skills.key?(:swordsmanship)
  techniques.concat(%w[quick_slash basic_thrust sweeping_cut defensive_stance crescent_strike blade_counter phantom_cut sovereign_blade]) if skills.key?(:swordsmanship)
  AD_BUNDLED_OF.each { |sid, ids| techniques.concat(ids) if skills.key?(sid) }
  techniques.concat(ADLib::GENERAL_ABILITIES.map { |a| a["id"] })
  # (1.0.13) combined techniques, wherever any of their proficiencies is taught
  techniques.concat(ADLib::COMBINED.values.select { |a| (Array(a["learn"]) & %w[trainer reputation]).any? && a["combined"].keys.any? { |pid| ADLib::PROFS.dig(pid, "trainers", civ) } }
                                          .map { |a| a["id"] })
  npcs = Array(cdef["trainers"]).map { |t| "#{cdef['area']}:#{t}" }
  skill_trainer :"#{civ}_trainers", name: "#{cdef['adjective']} instructors", npcs: npcs, skills: skills,
                                    requires: { faction: cdef["faction"], min: ADLib.setting(:training, :cross_training_standing) || 50 },
                                    techniques: techniques.uniq
end

# Mech Piloting is practised by piloting a mech from room to room (the
# vehicle system's own movement event; the skill policy limits it). Only
# mechs count: other vehicles train Vehicle Operation (the bundled
# driving skill's own practice).
practice_event(:vehicle_moved) do |payload, api|
  pilot = payload[:by]
  vehicle = payload[:vehicle]
  next nil unless pilot.is_a?(YamiMUD::Character) && vehicle
  next nil unless api.vehicles.spec(vehicle)&.[]("category").to_s == "mech"

  { actor: pilot, key: "#{vehicle.id}:#{payload[:to]&.id}" }
end
