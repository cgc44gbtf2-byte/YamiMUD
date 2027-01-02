# frozen_string_literal: true

# environments: what the packs aquatic, aviation and space share, and enough
# by itself for cold, heat, bad air, radiation and gravity on land.
#
# Add it to game.content_packs after "worldkit" (and after "rpg", "resources",
# "equipment", "combat" and "vehicles", those of them that the game uses),
# before "aquatic", "aviation" and "space". It has no area of its own.
#
# Nothing happens to a room that says nothing about itself: an ordinary room
# has air, one atmosphere, normal gravity and 15 degrees. What a place does is
# decided by its attributes (temperature, oxygen, gravity, radiation ...) and
# its map layer (water, orbit ...). Each mechanic can be switched off in the
# configuration (environments: ...). docs/ENVIRONMENTS.md explains all of it.

depends_on "rpg", "resources"

# -- kinds of environment (the ten layers of the map) ----------------------------------------------
environment_type :surface, name: "Open land", medium: :ground, order: 1
environment_type :building, name: "Indoors", medium: :ground, order: 2
environment_type :vehicle, name: "Aboard", medium: :ground, order: 3
environment_type :subterranean, name: "Underground", medium: :ground, env: { temperature: 11 }, order: 4
environment_type :water_surface, name: "On the water", medium: :water, system: :aquatic, order: 5,
                                 needs: %w[swim walk_on_water hover fly teleport], refuse: "You would have to swim there.",
                                 warning: "Deep water. You will have to swim."
environment_type :underwater, name: "Under water", medium: :underwater, system: :aquatic, order: 6, env: { temperature: 12 },
                              needs: %w[dive teleport], refuse: "You cannot dive there.",
                              warning: "Water over your head: you can only hold your breath."
environment_type :atmosphere, name: "In the air", medium: :air, system: :aviation, order: 7, env: { temperature: 5 },
                              needs: %w[fly glide hover teleport], refuse: "There is nothing under your feet there. You would have to fly."
environment_type :orbit, name: "In orbit", medium: :space, system: :space, order: 8,
                         env: { gravity: 0, pressure: 0, oxygen: 0, temperature: -100, radiation: 1 },
                         needs: %w[zero_g teleport], refuse: "You have nothing to move with out there."
environment_type :space, name: "In space", medium: :space, system: :space, order: 9,
                         env: { gravity: 0, pressure: 0, oxygen: 0, temperature: -150, radiation: 2 },
                         needs: %w[zero_g teleport], refuse: "You have nothing to move with out there."
environment_type :interdimensional, name: "Between the worlds", medium: :ground, order: 10

# -- air ---------------------------------------------------------------------------------------------
atmosphere :normal, name: "Air", composition: { nitrogen: 78, oxygen: 21, argon: 1 }
atmosphere :thin, name: "Thin air", composition: { nitrogen: 78, oxygen: 21, argon: 1 }, env: { oxygen: 60, pressure: 0.5 }
atmosphere :foul, name: "Foul air", composition: { nitrogen: 80, oxygen: 14, carbon_dioxide: 6 }, env: { oxygen: 50, toxicity: 8 }
atmosphere :toxic, name: "Poisonous air", composition: { nitrogen: 70, oxygen: 18, chlorine: 12 }, env: { toxicity: 40 }
atmosphere :corrosive, name: "Corrosive air", composition: { carbon_dioxide: 90, sulfuric_acid: 10 }, env: { oxygen: 0, corrosion: 40, toxicity: 30 }
atmosphere :carbon_dioxide, name: "Carbon dioxide", composition: { carbon_dioxide: 96, nitrogen: 4 }, env: { oxygen: 0 }
atmosphere :hydrogen, name: "Hydrogen", composition: { hydrogen: 90, helium: 10 }, env: { oxygen: 0 }
atmosphere :none, name: "Vacuum", composition: {}, env: { oxygen: 0, pressure: 0 }

# -- gravity (1 = that of the Earth) --------------------------------------------------------------------
# cost and time: of a step. melee: blows. recoil: hits of guns without a hold.
# range: of shots. falls: damage of a fall.
gravity_profile :zero, name: "Weightless", max: 0.01, needs: %w[zero_g magnetic_walk teleport], cost: 0.5, time: 1.0, melee: 0.4, recoil: 0.5, range: 2, falls: 0,
                       refuse: "You float, and there is nothing to push off from."
gravity_profile :micro, name: "Almost weightless", min: 0.01, max: 0.1, cost: 0.5, time: 1.2, melee: 0.5, recoil: 0.6, range: 1.5, falls: 0.05
gravity_profile :low, name: "Low", min: 0.1, max: 0.7, cost: 0.7, melee: 0.8, recoil: 0.85, range: 1.25, falls: 0.4
gravity_profile :normal, name: "Normal", min: 0.7, max: 1.3
gravity_profile :high, name: "High", min: 1.3, max: 2.5, cost: 1.6, time: 1.3, melee: 1.1, range: 0.75, falls: 1.8
gravity_profile :crushing, name: "Crushing", min: 2.5, cost: 3, time: 2, melee: 1.2, range: 0.5, falls: 3

# -- ways of moving -----------------------------------------------------------------------------------
# everyone: all have it. Otherwise it comes from a flag of that name, equipment,
# a trait (below), a spell or a script (environs.grant).
movement_capability :walk, name: "Walking", verb: "walk", media: %w[ground], everyone: true, gait: true, order: 1
movement_capability :run, name: "Running", verb: "run", media: %w[ground], everyone: true, gait: true, speed: 1.7, cost: { stamina: 2 },
                          gravity: [0.3, 2.5], load: 0.75, order: 2
movement_capability :crawl, name: "Crawling", verb: "crawl", media: %w[ground], everyone: true, gait: true, speed: 0.4, satisfies: %w[crawl], order: 3
movement_capability :climb, name: "Climbing", verb: "climb", media: %w[ground], everyone: true, speed: 0.5, cost: { stamina: 3 }, satisfies: %w[climb],
                            load: 0.75, order: 4
movement_capability :swim, name: "Swimming", verb: "swim", media: %w[water], system: :aquatic, everyone: true, skill: :swimming, skill_speed: 0.001,
                           speed: 0.6, cost: { stamina: 2 }, satisfies: %w[swim], lifts: true, load: 0.9, order: 10
movement_capability :dive, name: "Diving", verb: "dive", media: %w[underwater], system: :aquatic, everyone: true, skill: :diving, skill_speed: 0.001,
                           speed: 0.5, cost: { stamina: 2 }, max_depth: 12, depth_skill: 0.05, satisfies: %w[swim dive], lifts: true, load: 0.9, order: 11
movement_capability :walk_on_water, name: "Walking on water", verb: "walk on water", media: %w[water], satisfies: %w[swim], lifts: true, order: 12
movement_capability :fly, name: "Flying", verb: "fly", media: %w[air ground water], system: :aviation, speed: 2, cost: { stamina: 1 },
                          satisfies: %w[fly flight climb swim], gravity: [0.05, 2.5], pressure: [0.2, nil], max_altitude: 6000, lifts: true, load: 0.75, order: 20
movement_capability :hover, name: "Hovering", verb: "hover", media: %w[air ground water], system: :aviation, speed: 0.8, satisfies: %w[flight swim climb],
                            max_altitude: 500, lifts: true, order: 21
movement_capability :glide, name: "Gliding", verb: "glide", media: %w[air], system: :aviation, speed: 1.5, glides: true, gravity: [0.1, 1.5],
                            pressure: [0.4, nil], order: 22
movement_capability :burrow, name: "Burrowing", verb: "burrow", media: %w[ground], types: %w[subterranean surface], speed: 0.3, cost: { stamina: 4 },
                             satisfies: %w[burrow], order: 30
movement_capability :zero_g, name: "Weightless maneuvering", verb: "maneuver", media: %w[space ground], system: :space, gravity: [nil, 0.1],
                             skill: :zero_gravity_maneuvering, skill_speed: 0.001, speed: 0.7, cost: { stamina: 0.5 }, lifts: true, order: 40
movement_capability :magnetic_walk, name: "Walking with magnetic boots", verb: "walk with magnetic boots", media: %w[ground], types: %w[building vehicle surface],
                                    system: :space, gravity: [nil, 0.1], speed: 0.9, cost: { stamina: 1 }, satisfies: %w[climb], lifts: true, order: 41
movement_capability :teleport, name: "Teleporting", verb: "teleport", satisfies: %w[teleport swim climb flight], speed: 5, lifts: true, order: 50

# -- what someone is -------------------------------------------------------------------------------------
# A trait holds while its condition does: a flag, a species' flag, a skill, a
# transformation, a combat state, something equipment unlocks.
environment_trait :gills, name: "Gills", when: { any: [{ flag: "gills" }, { flag: "aquatic" }, { transformation: "aquatic" }] },
                          breathes: %w[water air], grants: %w[swim dive], protects: { pressure: 20, cold: 15 }, swim: 1.6
environment_trait :wings, name: "Wings", when: { any: [{ flag: "wings" }, { transformation: "winged" }] }, grants: %w[fly glide]
environment_trait :flight, name: "Flight", when: { any: [{ flag: "flying" }, { combat_state: "flying" }] }, grants: %w[fly]
environment_trait :needs_no_air, name: "Needs no air", when: { flag: "no_breath" }, breathes: %w[none]
environment_trait :cold_blooded, name: "Used to the cold", when: { flag: "cold_adapted" }, protects: { cold: 60 }
environment_trait :heat_adapted, name: "Used to the heat", when: { flag: "heat_adapted" }, protects: { heat: 60 }
environment_trait :void_adapted, name: "At home in the void", when: { flag: "void_adapted" }, breathes: %w[none], grants: %w[zero_g],
                                 protects: { cold: 300, vacuum: 1 }, blocks: { radiation: 0.9 }
environment_trait :heavy_worlder, name: "From a heavy world", when: { flag: "heavy_worlder" }, protects: { gravity: 2 }
environment_trait :hardened, name: "Survival experience", when: { skill: "environmental_survival", min: 200 }, protects: { cold: 8, heat: 5 },
                             blocks: { toxic: 0.1, radiation: 0.1 }
environment_trait :survivor, name: "Survival mastery", when: { skill: "environmental_survival", min: 600 }, protects: { cold: 12, heat: 8, gravity: 0.5 },
                             blocks: { toxic: 0.2, radiation: 0.15 }
environment_trait :weightless_training, name: "Weightless training", when: { skill: "zero_gravity_maneuvering", min: 100 }, grants: %w[zero_g]
environment_trait :warded, name: "Warded", when: { combat_state: "warded" }, protects: { cold: 80, heat: 80 }, blocks: { toxic: 0.8, corrosion: 0.8, radiation: 0.8 }

# -- what places do ------------------------------------------------------------------------------------------
# strength: how far past the limit, by `per`. protect: which protection moves
# the limit (cold: degrees, pressure: atmospheres, gravity: g) or blocks it.
exposure :drowning, name: "Drowning", system: :oxygen, when: { breathing: false, medium: "underwater" }, uses: { breath: 4 }, order: 1,
                    severity: :death, message: "You hold your breath.", ends: "You draw breath again.",
                    stages: [{ at: 0, name: "out of breath", every: 2, message: "You are drowning!", notice: "$n is drowning!", consume: { health: 8 } }]
exposure :suffocation, name: "Suffocation", system: :oxygen, when: { breathing: false, medium: %w[ground air water space] }, uses: { breath: 4 }, order: 2,
                       severity: :death, message: "There is nothing to breathe! You hold your breath.", ends: "You draw breath again.",
                       stages: [{ at: 0, name: "suffocating", every: 2, message: "You are suffocating!", notice: "$n gasps for air.", consume: { health: 7 } }]
exposure :thin_air, name: "Thin air", system: :oxygen, when: { thin: true }, delay: 20, order: 3, severity: :penalty,
                    stages: [{ at: 0, name: "short of breath", message: "The air is thin. You are short of breath.", every: 5, consume: { stamina: 3 } },
                             { at: 240, name: "light-headed", message: "You feel light-headed.", every: 5, consume: { stamina: 5 },
                               mods: [{ stat: :perception, op: :percent, value: -15 }] }],
                    ends: "You can breathe freely again."
exposure :vacuum, name: "Vacuum", system: :pressure, measure: { attribute: :pressure, below: 0.15 }, protect: :vacuum, delay: 2, order: 4, severity: :death,
                  message: "{red}There is no air around you!{x}",
                  stages: [{ at: 0, name: "in vacuum", every: 2, message: "The vacuum tears at you!", consume: { health: 9 } }]
exposure :pressure, name: "Pressure", system: :pressure, measure: { attribute: :pressure, above: 5, per: 5, max: 6 }, protect: :pressure, delay: 4, order: 5,
                    severity: :death, message: "The pressure squeezes your chest.",
                    stages: [{ at: 0, name: "crushed", every: 3, consume: { health: 4 }, message: "The pressure is crushing you!" }], ends: "The pressure eases."
exposure :decompression, name: "Decompression sickness", system: :pressure, when: { event: "decompression" }, order: 6, severity: :damage,
                         accumulate: { rate: 9, fade: 0.4, max: 100 },
                         stages: [{ at: 15, name: "aching", message: "Your joints ache. You came up too fast.", mods: [{ stat: :speed, op: :percent, value: -10 }] },
                                  { at: 45, name: "the bends", message: "Pain shoots through your limbs!", every: 5, consume: { health: 3 },
                                    mods: [{ stat: :speed, op: :percent, value: -25 }, { stat: :reflexes, op: :percent, value: -20 }] }]
exposure :cold, name: "Cold", system: :temperature, when: { medium: %w[ground air space] }, measure: { attribute: :temperature, below: -5, per: 25, max: 5 },
                protect: :cold, delay: 20, order: 7, severity: :death, message: "It is freezing.", ends: "You begin to feel warm again.",
                stages: [{ at: 0, name: "shivering", message: "You shiver.", every: 6, consume: { stamina: 2 } },
                         { at: 90, name: "numb", message: "Your fingers are numb.", every: 6, consume: { stamina: 4 }, mods: [{ stat: :reflexes, op: :percent, value: -15 }] },
                         { at: 240, name: "hypothermia", message: "You are freezing to death!", every: 5, consume: { health: 3 },
                           mods: [{ stat: :reflexes, op: :percent, value: -30 }, { stat: :speed, op: :percent, value: -20 }] }]
exposure :cold_water, name: "Cold water", system: :temperature, when: { medium: %w[water underwater] }, measure: { attribute: :temperature, below: 8, per: 8, max: 4 },
                      protect: :cold, delay: 30, order: 8, severity: :death, message: "The water is bitterly cold.", ends: "You begin to feel warm again.",
                      stages: [{ at: 0, name: "shivering", message: "You shiver in the cold water.", every: 5, consume: { stamina: 3 } },
                               { at: 60, name: "numb", message: "You can hardly feel your arms.", every: 5, consume: { stamina: 5 }, mods: [{ stat: :speed, op: :percent, value: -20 }] },
                               { at: 180, name: "hypothermia", message: "The cold is killing you!", every: 5, consume: { health: 4 }, mods: [{ stat: :speed, op: :percent, value: -35 }] }]
exposure :heat, name: "Heat", system: :temperature, measure: { attribute: :temperature, above: 42, per: 15, max: 6 }, protect: :heat, delay: 20, order: 9,
                severity: :death, message: "The heat is stifling.", ends: "You cool down.",
                stages: [{ at: 0, name: "sweating", message: "Sweat runs down your face.", every: 6, consume: { stamina: 3 } },
                         { at: 120, name: "heat stroke", message: "Your head swims in the heat!", every: 5, consume: { health: 3, stamina: 3 },
                           mods: [{ stat: :perception, op: :percent, value: -20 }] }]
exposure :radiation, name: "Radiation", system: :radiation, measure: { attribute: :radiation, above: 0, per: 10, max: 10 }, protect: :radiation, order: 10,
                     severity: :death, accumulate: { rate: 0.5, fade: 0.03, max: 100 },
                     stages: [{ at: 1, name: "exposed" },
                              { at: 25, name: "nauseous", message: "You feel sick.", every: 10, consume: { stamina: 4 } },
                              { at: 50, name: "radiation sickness", message: "Your skin burns, and you retch.", every: 8, consume: { health: 2 },
                                mods: [{ stat: :durability, op: :percent, value: -15 }] },
                              { at: 85, name: "severe radiation sickness", message: "The radiation is killing you!", every: 5, consume: { health: 5 },
                                mods: [{ stat: :durability, op: :percent, value: -35 }, { stat: :strength, op: :percent, value: -20 }] }]
exposure :toxic, name: "Poison", system: :atmosphere, when: { inhaled: true }, measure: { attribute: :toxicity, above: 0, per: 25, max: 4 }, protect: :toxic, order: 11,
                 severity: :death, accumulate: { rate: 1, fade: 0.5, max: 100 }, message: "The air burns in your throat.",
                 stages: [{ at: 10, name: "coughing", message: "You cough.", every: 6, consume: { stamina: 3 } },
                          { at: 40, name: "poisoned", message: "Your lungs burn!", every: 4, consume: { health: 3 }, mods: [{ stat: :durability, op: :percent, value: -10 }] },
                          { at: 80, name: "badly poisoned", message: "The poison is killing you!", every: 3, consume: { health: 5 } }]
exposure :corrosion, name: "Corrosion", system: :atmosphere, measure: { attribute: :corrosion, above: 0, per: 30, max: 4 }, protect: :corrosion, delay: 3, order: 12,
                     severity: :death, message: "Your skin begins to sting.",
                     stages: [{ at: 0, name: "stinging", every: 4, consume: { health: 2 }, message: "It eats at your skin!" }]
exposure :heavy_gravity, name: "Heavy gravity", system: :gravity, measure: { attribute: :gravity, above: 1.6, per: 1, max: 5 }, protect: :gravity, delay: 5, order: 13,
                         severity: :damage, uses: { stamina: 1.2 }, message: "Your own weight pulls you down.", ends: "The weight falls from you.",
                         stages: [{ at: 0, name: "strained", every: 6, message: "Your body gives way under its weight!", consume: { health: 2 } }]
exposure :treading, name: "Treading water", system: :aquatic, when: { medium: "water" }, protect: :treading, uses: { stamina: 0.4 }, delay: 5, order: 14,
                    severity: :death,
                    stages: [{ at: 0, name: "exhausted", every: 3, message: "You can hardly keep your head above water!", notice: "$n struggles to stay above water.",
                               consume: { health: 4 } }]

# -- weapons elsewhere ------------------------------------------------------------------------------------------
# An item made for it says so: "environment": {"weapon": {"works": ["underwater"]}}.
combat_environment :underwater, name: "Under water", media: %w[underwater], accuracy: -0.05, time: 1.35, range: 0.4,
                                weapons: [{ classes: %w[bow crossbow firearm], forbid: true, message: "That does not shoot under water." },
                                          { projectiles: %w[bullet arrow bolt], forbid: true, message: "That does not shoot under water." },
                                          { damage: %w[fire], factor: 0.2, accuracy: -0.1 },
                                          { damage: %w[lightning], factor: 1.4 },
                                          { damage: %w[slashing blunt], factor: 0.6, accuracy: -0.05 },
                                          { damage: %w[piercing], factor: 0.95 }]
combat_environment :in_water, name: "In the water", media: %w[water], accuracy: -0.05, time: 1.15,
                              weapons: [{ damage: %w[slashing blunt], factor: 0.85 }]
combat_environment :vacuum, name: "In space", media: %w[space], accuracy: 0, range: 2,
                            weapons: [{ damage: %w[fire], factor: 0.3 }]

# -- breath ---------------------------------------------------------------------------------------------------------
regen_policy :lungs, rate: 15, delay: 2, offline: true, offline_factor: 1
rpg_resource :breath do
  name "Breath"
  abbrev "BRT"
  description "How long you can go without air. It runs out while you hold your breath and comes back at once when you breathe."
  max 100
  color "bcyan"
  order 9
  regen :lungs
  capacity_policy :percent
  threshold :short, below: "40%", name: "short of breath", flags: %w[short_of_breath], message: "Your lungs begin to burn."
  threshold :gone, below: "15%", name: "out of breath", flags: %w[out_of_breath], message: "You need air now!"
end

# -- room flags ---------------------------------------------------------------------------------------------------------
environment_policy room_grants: { handholds: %w[zero_g] }
%i[air_station handholds runway landing_pad jump_point airlock decontamination bed].each { |f| room_flag f }

# Kinds of raw material that only these places have.
if pack?(:extraction)
  extraction_category :gas, name: "Gases", order: 60
  extraction_category :liquid, name: "Liquids", order: 61
  extraction_category :volatile, name: "Frozen volatiles", order: 62
end

# -- proficiencies that more than one of the packs uses ------------------------------------------------------------------
skill_category :environment, name: "Environments and Vessels", order: 40
include_file "skills.rb"
include_file "help.rb"

# Swimming teaches swimming: what someone does with a way of moving is a kind
# of practice (a skill asks for it with practice on: :custom, event:
# :environment_way, when: { categories: %w[swim] }).
practice_event(:environment_way) { |x, _api| { actor: x[:entity], attrs: { categories: [x[:capability]] } } }
practice_event(:breach_patched) { |x, _api| { actor: x[:by] } }
practice_event(:exposure_ended) { |x, _api| { actor: x[:entity] } }
