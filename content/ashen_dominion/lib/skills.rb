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
weapon_class :pistol, category: :weapon, hands: 1, damage: %w[piercing] do
  profile :fire, noun: "shot", damage: [5, 10], types: %w[piercing], range: [1, 25], interval: 1.2,
                 ammo: { type: "pistol_round", per_shot: 1 }, penetration: 3
end
weapon_class :rifle, category: :weapon, hands: 2, damage: %w[piercing] do
  profile :fire, noun: "shot", damage: [7, 13], types: %w[piercing], range: [1, 50], interval: 1.6,
                 ammo: { type: "rifle_round", per_shot: 1 }, penetration: 5
end
weapon_class :sniper_rifle, name: "Sniper rifle", category: :weapon, hands: 2, damage: %w[piercing] do
  profile :fire, noun: "shot", damage: [12, 20], types: %w[piercing], range: [3, 90], interval: 3.0,
                 ammo: { type: "rifle_round", per_shot: 1 }, penetration: 8
end
weapon_class :heavy_gun, name: "Heavy weapon", category: :weapon, hands: 2, damage: %w[piercing explosive] do
  profile :fire, noun: "burst", damage: [10, 18], types: %w[piercing explosive], range: [1, 40], interval: 2.4,
                 ammo: { type: "heavy_slug", per_shot: 1 }, penetration: 7
end

# -- categories ---------------------------------------------------------------------
{ ad_combat: "Combat", ad_supernatural: "Supernatural", ad_technical: "Technical", ad_survival: "Survival" }
  .each_with_index { |(id, name), i| skill_category id, name: name, order: 1 + i }

# -- the proficiencies ------------------------------------------------------------------
# Bundled skills used under another name or category: only those fields
# (and practice, where this setting adds its own) are changed.
ADLib::PROFS.each_with_index do |(id, p), i|
  category = :"ad_#{p['category']}"
  if p["reuse"]
    name = p["name"]
    practice = p["practice"]
    configure_rpg_skill p["reuse"].to_sym, **{ name: name, category: category, order: 100 + i }.compact do
      Array(practice).each { |r| practice(**r.transform_keys(&:to_sym)) }
    end
  else
    rpg_skill id.to_sym, name: id.split("_").map(&:capitalize).join(" "), category: category, order: 100 + i do
      parent p["parent"].to_sym if p["parent"]
      Hash(p["prereqs"]).each { |skill, min| prereq skill.to_sym, min }
      stats(**Hash(p["stats"]).transform_keys(&:to_sym)) if p["stats"]
      scaling(**Hash(p["scaling"]).transform_keys(&:to_sym)) if p["scaling"]
      methods %w[trainer practice combat crafting gathering exploration training book quest achievement instructor]
      Array(p["practice"]).each { |r| practice(**r.transform_keys(&:to_sym)) }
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
    base.merge(category: :heavy_attack, kind: :attack, uses: :weapon, mult: mult || 1.0)
  when "unarmed"
    damage ? base.merge(category: :unarmed_attack, kind: :attack, uses: :unarmed, damage: damage)
           : base.merge(category: :unarmed_attack, kind: :attack, uses: :unarmed, mult: mult || 1.0)
  when "shot"
    base.merge(category: :ranged_attack, kind: :attack, uses: :ranged, projectile: :bullet, mult: mult || 1.0)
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

AD_EFFECTS = lambda do |list|
  Array(list).map do |e|
    e = e.transform_keys(&:to_sym)
    e[:modifier] = e[:modifier].transform_keys(&:to_sym) if e[:modifier].is_a?(Hash)
    e
  end
end

order = 900
ADLib::PROFS.each do |id, p|
  skill = ADLib.skill_of(id)
  Array(p["abilities"]).each do |a|
    order += 1
    combat_action a["id"].to_sym, **AD_ACTION.(a, order)
    equipment = a["wielding"] ? { wielding: a["wielding"] } : nil
    starter = a["starter"]
    skill_technique a["id"].to_sym, **{
      name: a["name"], description: a["description"], kind: (%w[buff heal stance].include?(a["type"]) ? :ability : :technique),
      skills: { skill.to_sym => a["rank"] || "Novice" },
      requires: AD_REQUIRES.(a["requires"]),
      mode: starter ? :auto : :trainer,
      action: a["id"].to_sym,
      equipment: equipment,
      effects: a["effects"] ? AD_EFFECTS.(a["effects"]) : nil
    }.compact
  end
end

# General abilities: no proficiency needed; a script teaches them (new
# characters whose proficiencies leave them short of four; trainers too).
ADLib::GENERAL_ABILITIES.each do |a|
  order += 1
  combat_action a["id"].to_sym, **AD_ACTION.(a, order)
  skill_technique a["id"].to_sym, **{
    name: a["name"], description: a["description"], kind: :ability, mode: :script, action: a["id"].to_sym,
    requires: AD_REQUIRES.(a["requires"]), effects: a["effects"] ? AD_EFFECTS.(a["effects"]) : nil
  }.compact
end

# Starting abilities are four (settings character.abilities): the bundled
# Swordsmanship's two Novice techniques, learned at once in its own game,
# are taught by trainers here instead, so that a new swordsman's four are
# this game's.
# (configure_rpg_skill replaces a skill's whole unlock list, so the
# bundled list is repeated here with only those two modes changed.)
configure_rpg_skill :swordsmanship do
  unlock :quick_slash, at: "Novice", mode: :trainer, action: :quick_slash, description: "A fast, light cut."
  unlock :basic_thrust, at: "Novice", mode: :trainer, action: :basic_thrust, description: "A straight thrust."
  unlock :sweeping_cut, at: "Apprentice", mode: :trainer, action: :sweeping_cut, description: "A wide cut at everyone in front of you."
  unlock :defensive_stance, at: "Apprentice", mode: :trainer, kind: :stance, action: :defensive_stance,
                            effects: [{ modifier: { stat: :durability, op: :add, value: 4 }, duration: 20, message: "You settle into a defensive stance." }]
  unlock :crescent_strike, at: "Adept", mode: :book, action: :crescent_strike
  unlock :blade_counter, at: "Adept", mode: :trainer, action: :blade_counter
  unlock :phantom_cut, at: "Expert", mode: :quest, quest: "skills:the_phantom_blade", action: :phantom_cut
  unlock :sovereign_blade, at: "Master", mode: :trainer, action: :sovereign_blade
end

# -- trainers -------------------------------------------------------------------------------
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
    techniques.concat(Array(p["abilities"]).reject { |a| a["starter"] }.map { |a| a["id"] })
  end
  # Prerequisite skills a proficiency needs (Weapon Mastery before Swordsmanship).
  skills[:weapon_mastery] ||= { max: 300, xp: 40, fee: { ADLib.currency.to_sym => "5 + level / 20" } } if skills.key?(:swordsmanship)
  techniques.concat(%w[quick_slash basic_thrust sweeping_cut defensive_stance blade_counter sovereign_blade]) if skills.key?(:swordsmanship)
  skills[:firearms] ||= { max: 300, xp: 40, fee: { ADLib.currency.to_sym => "5 + level / 20" } }
  techniques.concat(ADLib::GENERAL_ABILITIES.map { |a| a["id"] })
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
