# frozen_string_literal: true

# Skills (docs/SKILLS.md): an optional, genre-neutral example of the
# classless skill framework. Nothing here is engine code: every name,
# number and rank below is content, and a game may change any of it with
# configure_rpg_skill, configure_skill_technique, ... or in the Studio's
# Skills workspace, or leave this pack out entirely.
#
#   ranks       I Novice, II Apprentice, III Adept, IV Expert, V Master
#   categories  combat, defensive, energy and magical, elemental, sensory
#               and stealth, crafting and gathering, companion and
#               transportation, knowledge and social
#   hierarchy   Weapon Mastery > Swordsmanship > its styles; Elemental
#               Magic > Fire Manipulation > its branches; Unarmed Combat >
#               striking, kicking, grappling, joint locks, counters;
#               specializations that ask for an Expert first
#   techniques  each Swordsmanship rank opens some (learned at once, from a
#               trainer, a book or a quest, or used only with a sword in
#               hand); combinations of two skills (AND), or either of two
#               (OR); spells and abilities as kinds of technique
#   practice    weapons by their class in real fights, defending, each
#               craft, mining, logging, fishing and gathering, treating
#               injuries, exploring
#   trainers    the Training Grounds (an area of this pack): a village
#               swordsman, a guard captain, a travelling blade, a hermit,
#               a physician; a training post; books and a scroll
#
# Skills are statistics of scope "skill": they never raise the eight
# statistics, and their passive effects are ordinary modifiers.

rank_ladder :skill_ranks do
  name "Skill ranks"
  rank "Novice", 0
  rank "Apprentice", 200
  rank "Adept", 400
  rank "Expert", 650
  rank "Master", 900
end

skill_policy ladder: :skill_ranks, max: 1000, temporary_progress: :none, temporary_stacking: :highest,
             practice_cooldown: 2, practice_daily: 400, repeat_window: 300, repeat_decay: 0.6

{
  combat: "Combat", defensive: "Defensive", magic: "Energy and Magical", elemental: "Elemental",
  stealth: "Sensory and Stealth", crafting: "Crafting and Gathering", companion: "Companion and Transportation",
  knowledge: "Knowledge and Social"
}.each_with_index { |(id, name), i| skill_category id, name: name, order: 10 + i }

# -- the skills, as data ---------------------------------------------------------------------------
# [category, [names], stats they scale with]. Each skill: learned from a
# trainer, a book or scroll, a quest or an achievement, by practice, or
# granted by a script; scales with its statistics.
SKILL_TABLE = [
  [:combat, ["Weapon Mastery", "Swordsmanship", "Spearmanship", "Staff Mastery", "Dagger Mastery", "Axe Mastery",
             "Hammer Mastery", "Scythe Mastery", "Whip Mastery", "Chain Mastery", "Archery", "Crossbow Mastery",
             "Throwing Weapons", "Firearms", "Unarmed Combat", "Grappling", "Shield Mastery", "Dual Wielding",
             "Mounted Combat"], { strength: 0.2, reflexes: 0.2, speed: 0.1 }],
  [:defensive, ["Evasion", "Parrying", "Blocking", "Counterattacking", "Light Armor Mastery", "Medium Armor Mastery",
                "Heavy Armor Mastery", "Damage Mitigation", "Energy Resistance", "Mental Resistance"],
   { durability: 0.2, reflexes: 0.2 }],
  [:magic, ["Energy Manipulation", "Energy Reinforcement", "Energy Projection", "Energy Absorption", "Elemental Magic",
            "Illusion", "Restoration", "Conjuration", "Summoning", "Necromancy", "Enchantment", "Binding",
            "Barrier Magic", "Spatial Magic", "Temporal Magic", "Transformation", "Suppression", "Divination",
            "Ritual Magic", "Curse Magic"], { energy_control: 0.25, ability_output: 0.2, intelligence: 0.1 }],
  [:elemental, ["Fire Manipulation", "Water Manipulation", "Earth Manipulation", "Wind Manipulation",
                "Lightning Manipulation", "Ice Manipulation", "Light Manipulation", "Darkness Manipulation",
                "Metal Manipulation", "Gravity Manipulation", "Poison Manipulation", "Sound Manipulation"],
   { energy_control: 0.2, ability_output: 0.25 }],
  [:stealth, ["Stealth", "Camouflage", "Concealment", "Disguise", "Tracking", "Heightened Senses", "Energy Sensing",
              "Energy Concealment", "Appraisal", "Investigation", "Trap Detection", "Lockpicking", "Sleight of Hand",
              "Assassination"], { speed: 0.15, perception: 0.25, reflexes: 0.15 }],
  [:crafting, ["Blacksmithing", "Weaponsmithing", "Armorsmithing", "Leatherworking", "Tailoring", "Jewelcrafting",
               "Alchemy", "Cooking", "Carpentry", "Engineering", "Inscription", "Gemcutting", "Mining", "Logging",
               "Herbalism", "Fishing", "Hunting", "Skinning", "Farming", "Construction"],
   { intelligence: 0.15, perception: 0.15, strength: 0.1 }],
  [:companion, ["Animal Handling", "Beast Taming", "Beast Training", "Familiar Bonding", "Riding", "Flying", "Sailing",
                "Piloting", "Driving", "Mechanical Operation"], { reflexes: 0.15, perception: 0.15, intelligence: 0.1 }],
  [:knowledge, ["Medicine", "Anatomy", "Herbal Medicine", "History", "Arcane Knowledge", "Monster Knowledge",
                "Survival", "Navigation", "Tactics", "Leadership", "Diplomacy", "Persuasion", "Intimidation",
                "Deception", "Commerce", "Negotiation", "Teaching"], { intelligence: 0.3, perception: 0.1 }]
].freeze

SKILL_ID = ->(name) { name.downcase.gsub(/[^a-z0-9]+/, "_").sub(/_+\z/, "").to_sym }

# Statistics some skills scale with instead (docs/SKILLS.md#statistics).
SKILL_SCALING = {
  swordsmanship: { strength: 0.2, reflexes: 0.2, perception: 0.1 },
  archery: { perception: 0.25, reflexes: 0.2, strength: 0.1 },
  restoration: { intelligence: 0.2, energy_control: 0.2, ability_output: 0.1 },
  stealth: { speed: 0.2, perception: 0.2, reflexes: 0.15 }
}.freeze

# Practice: what the engine's own events give (a rule per skill; the
# policy above limits it all). Each skill with a rule and no trainer is begun
# by doing it (SKILL_AUTO), or the rule could never give anything.
WITH_WEAPON = ->(*classes) { [{ on: :combat_hit, xp: 4, when: { weapon_classes: classes } }] }
BY_CRAFT = ->(*disciplines) { [{ on: :craft, xp: 6, fail_xp: 2, when: { disciplines: disciplines } }] }
SKILL_PRACTICE = {
  weapon_mastery: [{ on: :combat_hit, xp: 2, when: { uses: %w[weapon] } }],
  swordsmanship: WITH_WEAPON.("sword"),
  spearmanship: WITH_WEAPON.("spear", "polearm"),
  staff_mastery: WITH_WEAPON.("staff"),
  dagger_mastery: WITH_WEAPON.("dagger"),
  axe_mastery: WITH_WEAPON.("axe"),
  hammer_mastery: WITH_WEAPON.("hammer", "mace"),
  whip_mastery: WITH_WEAPON.("whip"),
  archery: WITH_WEAPON.("bow"),
  crossbow_mastery: WITH_WEAPON.("crossbow"),
  throwing_weapons: [{ on: :combat_hit, xp: 4, when: { uses: %w[throw] } }],
  firearms: WITH_WEAPON.("firearm"),
  unarmed_combat: [{ on: :combat_hit, xp: 3, when: { uses: %w[unarmed] } }],
  evasion: [{ on: :combat_defense, xp: 3, when: { defense: %w[dodged evaded] } }],
  parrying: [{ on: :combat_defense, xp: 3, when: { defense: %w[parried] } }],
  blocking: [{ on: :combat_defense, xp: 3, when: { defense: %w[blocked] } }],
  # (metal of any kind teaches the smith; the finer arts only their own)
  blacksmithing: BY_CRAFT.("blacksmithing", "weaponsmithing", "armorsmithing"),
  weaponsmithing: BY_CRAFT.("weaponsmithing"),
  armorsmithing: BY_CRAFT.("armorsmithing"),
  leatherworking: BY_CRAFT.("leatherworking"),
  tailoring: BY_CRAFT.("tailoring"),
  jewelcrafting: BY_CRAFT.("jewelcrafting"),
  alchemy: BY_CRAFT.("alchemy"),
  cooking: BY_CRAFT.("cooking"),
  carpentry: BY_CRAFT.("woodworking"),
  engineering: BY_CRAFT.("engineering"),
  mining: [{ on: :extract, xp: 3, when: { categories: %w[ore stone gem] } }],
  logging: [{ on: :extract, xp: 3, when: { categories: %w[wood] } }],
  fishing: [{ on: :extract, xp: 3, when: { categories: %w[fish] } }],
  herbalism: [{ on: :harvest, xp: 3 }, { on: :extract, xp: 3, when: { categories: %w[plant] } }],
  medicine: [{ on: :treat, xp: 5 }, *BY_CRAFT.("medicine")],
  restoration: [{ on: :technique, xp: 5, when: { techniques: %w[restorative_pulse regenerative_aura] } }],
  navigation: [{ on: :explore, xp: 1 }]
}.freeze

# Skills that are begun simply by doing them: all with a practice rule but
# those a trainer begins.
SKILL_AUTO = (SKILL_PRACTICE.keys - %i[swordsmanship medicine restoration]).freeze

SKILL_TABLE.each do |cat, names, scaling|
  names.each_with_index do |name, i|
    id = SKILL_ID.(name)
    rpg_skill id, name: name, category: cat, order: i do
      scaling(**(SKILL_SCALING[id] || scaling))
      methods %w[trainer practice combat crafting gathering exploration training book scroll quest achievement instructor]
      auto true if SKILL_AUTO.include?(id)
      Array(SKILL_PRACTICE[id]).each { |r| practice(**r) }
    end
  end
end

# -- hierarchy ------------------------------------------------------------------------------------
# A branch names its parent; learning it needs the parent at some level
# first (prereq). A parent's progress never gives its branches anything.

configure_rpg_skill :swordsmanship do
  parent :weapon_mastery
  prereq :weapon_mastery, 50
  stats strength: 8
  instructor min: 400, share: 0.5, xp: 20, cooldown: 3600
  passive at: "Apprentice", name: "Sword accuracy", mods: [{ stat: :perception, op: :add, value: 1 }]
  passive at: "Adept", name: "Sword parrying", mods: [{ stat: :reflexes, op: :add, value: 2 }]
  milestone at: "Master", name: "Sword Master", message: "You have mastered the sword."
  mastery "Master"
  # Rank I-V opens these (the unlock is the technique; mode says how it is learned):
  unlock :quick_slash, at: "Novice", mode: :auto, action: :quick_slash, description: "A fast, light cut with your sword."
  unlock :basic_thrust, at: "Novice", mode: :auto, action: :basic_thrust, description: "A straight stab with your sword."
  unlock :sweeping_cut, at: "Apprentice", mode: :trainer, action: :sweeping_cut, description: "A wide cut that hits several opponents."
  unlock :defensive_stance, description: "You stand so that you are harder to hurt.", at: "Apprentice", mode: :trainer, kind: :stance, action: :defensive_stance,
                            effects: [{ modifier: { stat: :durability, op: :add, value: 4 }, duration: 20, message: "You settle into a defensive stance." }]
  unlock :crescent_strike, description: "A strong, curved cut from below.", at: "Adept", mode: :book, action: :crescent_strike
  unlock :blade_counter, description: "A cut right after you avoid an attack.", at: "Adept", mode: :trainer, action: :blade_counter
  unlock :phantom_cut, description: "A cut that is too fast to see.", at: "Expert", mode: :quest, quest: "skills:the_phantom_blade", action: :phantom_cut
  unlock :sovereign_blade, description: "One very strong cut that only a master can make.", at: "Master", mode: :trainer, action: :sovereign_blade
end

[["One-Handed Swordsmanship", 100], ["Two-Handed Swordsmanship", 100], ["Dual Swordsmanship", 200],
 ["Sword and Shield", 150], ["Quickdraw Swordsmanship", 250]].each_with_index do |(name, need), i|
  rpg_skill SKILL_ID.(name), name: name, category: :combat, order: 50 + i do
    parent :swordsmanship
    prereq :swordsmanship, need
    prereq :shield_mastery, 50 if name == "Sword and Shield"
    scaling strength: 0.2, reflexes: 0.2
    methods %w[trainer practice combat book instructor]
  end
end

configure_rpg_skill(:shield_mastery) { passive at: "Apprentice", name: "Blocking effectiveness", mods: [{ stat: :durability, op: :add, value: 2 }] }
configure_rpg_skill(:stealth) { passive at: "Adept", name: "Harder to notice", effects: [{ id: "harder_to_detect", amount: 10 }] }
configure_rpg_skill(:restoration) { passive at: "Adept", name: "Healing efficiency", effects: [{ id: "healing_bonus", amount: 10 }] }
configure_rpg_skill(:blacksmithing) { passive at: "Adept", name: "Crafting quality", effects: [{ id: "craft_quality", amount: 1 }] }
configure_rpg_skill(:riding) { passive at: "Apprentice", name: "Mounted control", effects: [{ id: "mount_control", amount: 10 }] }
# Piloting improves handling where a vehicle's content says so; it never
# changes a vehicle's own statistics (they belong to the vehicle).
configure_rpg_skill(:piloting) { passive at: "Adept", name: "Handling", effects: [{ id: "vehicle_handling", amount: 10 }] }

configure_rpg_skill(:elemental_magic) { stats energy_control: 10 }
%i[fire_manipulation water_manipulation earth_manipulation wind_manipulation lightning_manipulation ice_manipulation].each do |el|
  configure_rpg_skill(el) do
    parent :elemental_magic
    prereq :elemental_magic, 100
  end
end
[["Flame Projection", :energy_projection], ["Flame Reinforcement", :energy_reinforcement], ["Flame Constructs", :conjuration]].each_with_index do |(name, also), i|
  rpg_skill SKILL_ID.(name), name: name, category: :elemental, order: 60 + i do
    parent :fire_manipulation
    prereq :fire_manipulation, 200
    prereq also, 100
    scaling energy_control: 0.2, ability_output: 0.25
    methods %w[trainer practice book scroll]
  end
end

%w[Striking Kicking Joint\ Manipulation].each_with_index do |name, i|
  rpg_skill SKILL_ID.(name), name: name, category: :combat, order: 70 + i do
    parent :unarmed_combat
    prereq :unarmed_combat, 50
    scaling strength: 0.2, speed: 0.2
    methods %w[trainer practice combat instructor]
  end
end
%i[grappling counterattacking].each do |id|
  configure_rpg_skill(id) do
    parent :unarmed_combat
    prereq :unarmed_combat, 50
  end
end

# Specializations: open to an Expert, several may be learned; none is a
# permanent choice unless a game gives them an exclusive group.
[["Defensive Swordsmanship", :swordsmanship], ["Offensive Swordsmanship", :swordsmanship],
 ["Precision Swordsmanship", :swordsmanship], ["Offensive Manipulation", :elemental_magic],
 ["Defensive Manipulation", :elemental_magic], ["Construct Manipulation", :elemental_magic],
 ["Utility Manipulation", :elemental_magic]].each_with_index do |(name, of), i|
  rpg_skill SKILL_ID.(name), name: name, category: of == :swordsmanship ? :combat : :magic, order: 80 + i do
    parent of
    prereq of, 650
    specialization true
    methods %w[trainer book quest]
  end
end

# -- techniques -----------------------------------------------------------------------------------
# Kinds are content too ("technique", "stance", "ability", "spell" are this
# pack's). Every technique here names a combat action of its own, defined
# in the companion pack `skill_combat` (load it after `combat`), and run by
# the combat system like any other; "effects" add what an action cannot say
# itself: healing, timed modifiers and combat states, applied when the
# action completes. Without combat, techniques are still learned and shown.

# Swordsmanship, rank by rank

# Combinations: two skills together (AND), with equipment in hand.
# Spells: their healing and fire are effects and damage.

skill_technique :shield_bash, name: "Shield Bash", description: "You hit your opponent with your shield.",
                              skills: { swordsmanship: "Apprentice", shield_mastery: "Apprentice" }, mode: :trainer,
                              action: :shield_bash, equipment: { wielding: "shield" }
skill_technique :guarded_counter, name: "Guarded Counter", description: "You stop an attack and hit back at once.",
                                  skills: { swordsmanship: "Adept", shield_mastery: "Adept" }, mode: :trainer,
                                  action: :guarded_counter
skill_technique :guardian_stance, name: "Guardian Stance", description: "You protect yourself and everyone on your side.",
                                  kind: :stance, skills: { swordsmanship: "Adept", shield_mastery: "Expert" },
                                  mode: :trainer, action: :guardian_stance,
                                  effects: [{ modifier: { stat: :durability, op: :add, value: 6 }, duration: 20, to: :allies,
                                              message: "You stand guard over your companions." }]
skill_technique :flame_infused_blade, name: "Flame-Infused Blade", description: "An attack with a burning sword.",
                                      skills: { swordsmanship: "Adept", fire_manipulation: "Adept" },
                                      mode: :equipment, equipment: { wielding: "sword" }, action: :flame_blade
skill_technique :burning_crescent, name: "Burning Crescent", description: "A strong, curved cut with a burning sword.",
                                   skills: { swordsmanship: "Adept", fire_manipulation: "Adept" }, mode: :trainer,
                                   action: :burning_crescent
skill_technique :crimson_blade_storm, name: "Crimson Blade Storm", description: "Many burning cuts in every direction.",
                                      skills: { swordsmanship: "Expert", fire_manipulation: "Expert" },
                                      mode: :trainer, action: :crimson_blade_storm
skill_technique :charged_arrow, name: "Charged Arrow", description: "An arrow filled with lightning.",
                                skills: { archery: "Apprentice", lightning_manipulation: "Apprentice" }, mode: :auto,
                                action: :charged_arrow
skill_technique :thunder_volley, name: "Thunder Volley", description: "Many arrows filled with lightning.",
                                 skills: { archery: "Expert", lightning_manipulation: "Adept" }, mode: :trainer,
                                 action: :thunder_volley
skill_technique :restorative_pulse, name: "Restorative Pulse", description: "A spell that heals you and your allies at once.",
                                    kind: :spell, skills: { restoration: "Apprentice" },
                                    requires: { stat: :energy_control, min: 20 }, mode: :trainer, action: :restorative_pulse,
                                    effects: [{ restore: :health, amount: 6, scale: { restoration: 0.02, ability_output: 0.2 }, to: :allies,
                                                message: "A pulse of warmth closes wounds around you." }]
skill_technique :regenerative_aura, name: "Regenerative Aura", description: "A spell that heals you and your allies over time.",
                                    kind: :spell, skills: { restoration: "Adept" },
                                    requires: { stat: :energy_control, min: 40 }, mode: :book, action: :regenerative_aura,
                                    effects: [{ restore: :health, amount: 4, scale: { restoration: 0.01 }, to: :allies },
                                              { modifier: { resource: :health, target: :regen, op: :percent, value: 50 }, duration: 30, to: :allies,
                                                message: "A soft light lingers about you and yours." }]
skill_technique :reinforced_strikes, name: "Reinforced Strikes", description: "A bare-handed attack made stronger with energy.",
                                     kind: :ability, mode: :auto, action: :reinforced_strike,
                                     skills: { unarmed_combat: "Apprentice", energy_reinforcement: "Novice" }
# OR: either path opens it.
skill_technique :steady_hands, name: "Steady Hands", description: "You aim carefully before you shoot.",
                               kind: :ability, mode: :auto, action: :steady_aim,
                               any_skills: [{ archery: "Adept" }, { crossbow_mastery: "Adept" }]
skill_technique :flame_bolt, name: "Flame Bolt", description: "You shoot a bolt of fire at an opponent.",
                             kind: :spell, skills: { flame_projection: "Novice" }, mode: :book, action: :flame_bolt

# -- trainers -------------------------------------------------------------------------------------
# Each teaches some skills up to a point (max), for a fee (a formula of
# the student's current proficiency) and sometimes materials; some only
# to those who meet requirements.

skill_trainer :village_swordsman, name: "Village swordsman", npcs: %w[skills:swordsman],
                                  skills: { weapon_mastery: { max: 300, xp: 40, fee: { crowns: "5 + level / 20" } },
                                            swordsmanship: { max: 300, xp: 40, fee: { crowns: "10 + level / 10" } } },
                                  techniques: %w[sweeping_cut defensive_stance]
skill_trainer :guard_captain, name: "Guard captain", npcs: %w[skills:captain],
                              requires: { stat: :durability, min: 20 },
                              skills: { shield_mastery: { max: 500, xp: 40, fee: { crowns: 20 } },
                                        sword_and_shield: { max: 600, xp: 40, fee: { crowns: 30 }, min: 0 },
                                        swordsmanship: { max: 650, min: 200, xp: 40, fee: { crowns: 40 },
                                                         materials: [{ item: "skills:whetstone", qty: 1 }] } },
                              techniques: %w[blade_counter shield_bash guarded_counter guardian_stance]
skill_trainer :wandering_blade, name: "Travelling swordsman", npcs: %w[skills:wanderer],
                                skills: { quickdraw_swordsmanship: { max: 800, xp: 50, fee: { crowns: 60 } },
                                          swordsmanship: { max: 1000, min: 650, xp: 30, fee: { crowns: 100 } } },
                                techniques: %w[sovereign_blade burning_crescent crimson_blade_storm]
skill_trainer :hermit, name: "Mountain hermit", npcs: %w[skills:hermit],
                       requires: { stat: :energy_control, min: 30 },
                       skills: { energy_manipulation: { max: 900, xp: 50, fee: {} },
                                 elemental_magic: { max: 600, xp: 40 }, fire_manipulation: { max: 600, xp: 40 },
                                 lightning_manipulation: { max: 400, xp: 40 }, energy_reinforcement: { max: 400, xp: 40 } },
                       techniques: %w[thunder_volley]
skill_trainer :physician, name: "Physician", npcs: %w[skills:physician],
                          skills: { medicine: { max: 400, xp: 40, fee: { crowns: 15 } }, restoration: { max: 400, xp: 40, fee: { crowns: 15 } },
                                    anatomy: { max: 300, xp: 40, fee: { crowns: 10 } } },
                          techniques: %w[restorative_pulse]

# -- quests, achievements and other sources -------------------------------------------------------

configure_rpg_skill(:history) { grant on: :quest, id: "skills:the_phantom_blade" }
configure_rpg_skill(:monster_knowledge) { grant on: :achievement, id: "first_victory" }

# Access lent by something the character has, for as long as it lasts
# (titles here; transformations use their own "skills" field, worn items
# theirs): never learned, never lost when it ends.
skill_source :titled do |entity, api|
  ach = api.achievements
  ach.enabled? && entity.is_a?(YamiMUD::Character) && ach.holds_title?(entity, "laurel_bearer") ? { "leadership" => 50 } : nil
rescue StandardError
  nil
end

# Dialogue: {"action": "swordsman_trains"} from a trainer's conversation.
world_action :swordsman_trains do
  run do |api, npc, player|
    api.rpg.train(player, "swordsmanship", npc: npc)
  rescue YamiMUD::ValidationError => e
    player.send_text(e.message)
  end
end

# -- what each skill is, in a line --------------------------------------------------------------------
include_file "descriptions.rb"
SKILL_DESCRIPTIONS.each { |id, text| configure_rpg_skill(id) { description text } }

include_file "help.rb"
