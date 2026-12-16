# frozen_string_literal: true

# The combat actions of the `skills` pack's techniques (docs/SKILLS.md):
# load after `combat` and `skills`. Kept apart so that the skills pack
# never switches combat on for a game without it, and so that these may
# use the combat pack's patterns (room, blast), projectiles (arrow,
# firebolt) and states (guarding). Damage components scale with skills,
# which are statistics (`stat: { fire_manipulation: 0.01 }`).

# Swordsmanship, rank by rank
combat_action :quick_slash, name: "Quick Slash", category: :quick_attack, kind: :attack, uses: :weapon, exec: 0.2,
                            recovery: 0.3, mult: 0.7, flat_accuracy: 0.08, costs: { stamina: 2 }, order: 40
combat_action :basic_thrust, name: "Basic Thrust", category: :basic_attack, kind: :attack, uses: :weapon, mult: 1.05,
                             costs: { stamina: 2 }, order: 41
combat_action :sweeping_cut, name: "Sweeping Cut", category: :heavy_attack, kind: :attack, uses: :weapon, pattern: :room,
                             prep: 0.5, mult: 0.8, cooldown: 6, costs: { stamina: 5 }, order: 42
combat_action :defensive_stance, name: "Defensive Stance", category: :defend, kind: :defense, defense: :guard,
                                 sets_state: :guarding, cooldown: 15, costs: { stamina: 3 }, order: 43
combat_action :crescent_strike, name: "Crescent Strike", category: :heavy_attack, kind: :attack, uses: :weapon, prep: 0.6,
                                mult: 1.6, costs: { stamina: 6 }, order: 44
combat_action :blade_counter, name: "Blade Counter", category: :counter, kind: :attack, uses: :weapon, exec: 0.15,
                              recovery: 0.3, mult: 1.4, flat_accuracy: 0.15, cooldown: 4, costs: { stamina: 3 }, order: 45
combat_action :phantom_cut, name: "Phantom Cut", category: :quick_attack, kind: :attack, uses: :weapon, exec: 0.15,
                            mult: 1.3, flat_accuracy: 0.3, crit: 0.15, cooldown: 8, costs: { stamina: 5 }, order: 46
combat_action :sovereign_blade, name: "Sovereign Blade", category: :heavy_attack, kind: :attack, uses: :weapon, prep: 1.0,
                                mult: 2.6, crit: 0.1, stagger: 0.5, cooldown: 30, costs: { stamina: 12 }, order: 47

# Combinations
combat_action :shield_bash, name: "Shield Bash", category: :heavy_attack, kind: :attack, uses: :unarmed, prep: 0.3,
                            damage: [{ type: "blunt", base: [3, 6], stat: { strength: 0.5, shield_mastery: 0.01 } }],
                            stagger: 0.6, cooldown: 8, costs: { stamina: 4 }, order: 50
combat_action :guarded_counter, name: "Guarded Counter", category: :counter, kind: :attack, uses: :weapon, exec: 0.2,
                                mult: 1.2, flat_accuracy: 0.1, cooldown: 6, costs: { stamina: 3 }, order: 51
combat_action :guardian_stance, name: "Guardian Stance", category: :defend, kind: :defense, defense: :block, window: 4,
                                sets_state: :guarding, cooldown: 20, costs: { stamina: 6 }, order: 52
combat_action :flame_blade, name: "Flame-Infused Blade", category: :heavy_attack, kind: :attack, uses: :weapon, prep: 0.5,
                            damage: [{ type: "slashing", base: [4, 8], stat: { strength: 0.5, swordsmanship: 0.005 } },
                                     { type: "fire", base: [3, 7], stat: { ability_output: 0.5, fire_manipulation: 0.008 } }],
                            costs: { stamina: 3, energy: 4 }, order: 53
combat_action :burning_crescent, name: "Burning Crescent", category: :heavy_attack, kind: :attack, uses: :weapon, prep: 0.7,
                                 damage: [{ type: "slashing", base: [6, 10], stat: { strength: 0.6, swordsmanship: 0.006 } },
                                          { type: "fire", base: [5, 9], stat: { ability_output: 0.6, fire_manipulation: 0.01 } }],
                                 cooldown: 10, costs: { stamina: 6, energy: 8 }, order: 54
combat_action :crimson_blade_storm, name: "Crimson Blade Storm", category: :heavy_attack, kind: :attack, uses: :weapon,
                                    pattern: :room, prep: 1.2, hits: 3,
                                    damage: [{ type: "fire", base: [4, 8], stat: { ability_output: 0.6, fire_manipulation: 0.01 } }],
                                    cooldown: 30, costs: { stamina: 10, energy: 20 }, order: 55
combat_action :charged_arrow, name: "Charged Arrow", category: :ranged_attack, kind: :attack, uses: :ranged, projectile: :arrow,
                              damage: [{ type: "piercing", base: [4, 8], stat: { perception: 0.4, archery: 0.005 } },
                                       { type: "lightning", base: [3, 6], stat: { ability_output: 0.4, lightning_manipulation: 0.008 } }],
                              prep: 0.6, cooldown: 5, costs: { stamina: 2, energy: 5 }, order: 56
combat_action :thunder_volley, name: "Thunder Volley", category: :ranged_attack, kind: :attack, uses: :ranged, projectile: :arrow,
                               pattern: :blast, prep: 1.2,
                               damage: [{ type: "lightning", base: [5, 9], stat: { ability_output: 0.5, lightning_manipulation: 0.01 } }],
                               cooldown: 20, costs: { stamina: 4, energy: 15 }, order: 57
combat_action :reinforced_strike, name: "Reinforced Strike", category: :unarmed_attack, kind: :attack, uses: :unarmed, mult: 1.5,
                                  costs: { stamina: 2, energy: 3 }, order: 58
combat_action :steady_aim, name: "Steady Aim", category: :aim, kind: :utility, prep: 1.0, aim: 0.35, order: 59

# Spells (their healing is the techniques' effects)
combat_action :restorative_pulse, name: "Restorative Pulse", category: :special, kind: :utility, prep: 1.0, cooldown: 8,
                                  costs: { energy: 10 }, order: 60
combat_action :regenerative_aura, name: "Regenerative Aura", category: :special, kind: :utility, prep: 1.5, cooldown: 30,
                                  costs: { energy: 20 }, order: 61
combat_action :flame_bolt, name: "Flame Bolt", category: :special, kind: :attack, uses: :none, projectile: :firebolt,
                           range: { rooms: 2, effective: 1 }, prep: 0.8, cooldown: 4,
                           damage: [{ type: "fire", base: [5, 10], stat: { ability_output: 0.8, flame_projection: 0.01 } }],
                           accuracy: { energy_control: 0.6, perception: 0.4 }, costs: { energy: 10 }, order: 62
