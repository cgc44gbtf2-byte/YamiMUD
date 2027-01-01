# frozen_string_literal: true

# Universal Mount, Vehicle and Mechanical Entity System: example definitions.
#
# Add "vehicles" to game.content_packs after "worldkit", "rpg", "resources",
# "equipment" and "combat". Nothing here is built into the engine: a game
# renames, reconfigures or removes any of it in its own pack (listed after
# this one) or in the World Building Studio (Vehicles and Mounts).
#
# The seed area "motorpool" (world/motorpool.json) has a stable with a
# horse and a griffin, a garage with a motorcycle, a jeep and a tank, a mech
# bay with a customizable mech and its parts, a spaceport with a corvette
# (an interior you walk around in, a hangar bay) and a starfighter, and a
# patrol drone.

# -- terrains vehicles need ------------------------------------------------------------
help_topic :vehicles, summary: "Piloting, driving and looking after vehicles.",
                      commands: [["pilot <vehicle>", "take the controls ('board' to ride as a passenger)"], ["start", "power it up"],
                                 ["<direction>", "drive one room"], ["navigate <room>", "drive a whole route"], ["accelerate | brake", "the throttle"],
                                 ["vehicle", "its state ('crew', 'cargo', 'components', 'diagnostics')"], ["refuel | recharge", "at a station"],
                                 ["park", "in a garage"], ["dismount", "get out"], ["gun <target>", "fire its weapons in a fight ('eject' to bail out)"],
                                 ["vehicle list", "yours, and what is for sale ('vehicle buy', 'vehicle rent')"]],
                      examples: [["pilot jeep", "take the wheel"], ["navigate market", "drive to the market"], ["park", "leave it safely"]],
                      text: <<~TEXT
  See also: help mounts.
TEXT
help_topic :mounts, summary: "Taming, riding and feeding mounts.",
                    commands: [["mount <animal>", "ride it (tame it first: 'tame')"], ["feed <mount> <food>", "builds trust and keeps it fed"],
                               ["mounted auto | rider | mount", "who fights when you ride"], ["dismount", "get off"], ["park", "in a stable, to leave it safely"]],
                    examples: [["mount horse", "climb on"], ["mounted rider", "you always fight, armed or not"]],
                    text: <<~TEXT
  Directions move your mount; it may balk if it doesn't trust you yet.
  Tired or hungry mounts refuse more often, and frightened ones may throw
  you. With 'mounted auto' you fight if you hold a weapon when the fight
  starts, your mount otherwise; your spells and kicks are always yours,
  its bites always its.
TEXT

terrain(:runway) { name "Runway"; symbol "="; color "bwhite"; movement_cost 1 }
terrain(:sky) { name "Open sky"; symbol " "; color "bblue"; movement_cost 1; layer "atmosphere" }
terrain(:orbit) { name "Orbit"; symbol "."; color "blue"; movement_cost 1; temperature(-100); layer "orbit" }
terrain(:hangar) { name "Hangar"; symbol "H"; color "dim"; movement_cost 1 }

# Room flags vehicles read: where they are stored, repaired and refuelled,
# and where none may go.
%i[garage stable hangar shipyard repair fuel_station charging_station no_vehicles].each { |f| room_flag f }

# -- statistics of machines (scope: profile) -------------------------------------------
# Only entities whose stat profile lists them have them: no character ever
# gets a reactor output, and no machine gets Intelligence.
stat_category :mechanical, name: "Mechanical", order: 10,
                           description: "What a machine is built to do. Raised by upgrades, never by training."
{
  actuator_strength: ["Actuator Strength", "ACT", "How strong the machine's arms are: hitting, lifting and breaking."],
  mobility: ["Mobility", "MOB", "How fast the machine moves its parts."],
  structural_durability: ["Structural Durability", "STR", "How well the machine withstands damage."],
  responsiveness: ["Responsiveness", "RSP", "How soon the machine reacts to its pilot."],
  sensor_performance: ["Sensor Performance", "SEN", "How well the machine finds and follows other vehicles."],
  energy_efficiency: ["Energy Efficiency", "EFF", "How well the machine saves energy."],
  reactor_output: ["Reactor Output", "RCT", "How much power the reactor makes for the other systems."],
  processing_power: ["Processing Power", "CPU", "How well the machine's computer works."],
  maneuverability: ["Maneuverability", "MAN", "How well the vehicle turns."],
  max_speed: ["Maximum Speed", "VMX", "The highest speed the vehicle can reach."],
  acceleration: ["Acceleration", "ACC", "How quickly the vehicle gets faster."],
  payload: ["Payload", "PAY", "How much weight the vehicle can carry."],
  signature: ["Signature", "SIG", "How easily sensors can find the vehicle."]
}.each_with_index do |(id, (name, abbrev, description)), i|
  statistic id, name: name, abbrev: abbrev, category: :mechanical, description: description, scope: :profile,
                start: 10, min: 0, max: 1000, ranks: :letters, order: 100 + i
end

# -- resources of machines ----------------------------------------------------------------
# (players false: until 0.28.0 every player also had a hull, fuel and so on,
# shown by `resources` and computed for every vitals update and prompt)
rpg_resource :hull do
  players false # (0.28.0: a machine's, not a player's)
  name "Hull"
  abbrev "HUL"
  description "How much damage the machine can take. At 0 it is a wreck."
  max 200
  color "white"
  order 20
  capacity_policy :value
  threshold :critical, below: "20%", name: "critical", flags: %w[critical]
end
rpg_resource :fuel do
  players false # (0.28.0: a machine's, not a player's)
  name "Fuel"
  abbrev "FUL"
  description "Fuel for the engine. You fill it at a station or from a can."
  max 100
  color "yellow"
  order 21
  capacity_policy :value
end
rpg_resource :battery do
  players false # (0.28.0: a machine's, not a player's)
  name "Battery"
  abbrev "BAT"
  description "Stored electricity. You fill it at a charging station."
  max 100
  color "blue"
  order 22
  capacity_policy :value
end
rpg_resource :reactor_energy do
  players false # (0.28.0: a machine's, not a player's)
  name "Reactor Energy"
  abbrev "RCT"
  description "Energy that the reactor makes for the other systems."
  max 200
  color "bblue"
  order 23
  capacity_policy :value
end
rpg_resource :heat do
  players false # (0.28.0: a machine's, not a player's)
  name "Heat"
  abbrev "HT"
  description "How hot the machine is. If it gets too hot, its systems stop working."
  max 100
  start 0
  color "red"
  order 24
  capacity_policy :value
end
rpg_resource :shield do
  players false # (0.28.0: a machine's, not a player's)
  name "Shield"
  abbrev "SHD"
  description "An energy shield around the machine."
  max 100
  color "bblue"
  order 25
  capacity_policy :value
end
rpg_resource :oxygen do
  players false # (0.28.0: a machine's, not a player's)
  name "Oxygen"
  abbrev "O2"
  description "Air to breathe inside a closed vehicle."
  max 100
  color "bwhite"
  order 26
  capacity_policy :value
end

# -- statistic profiles ---------------------------------------------------------------------
# A machine has only its own statistics and resources (exclusive): pilots'
# Strength, Speed and Durability never become the machine's.
stat_profile :ground_vehicle, name: "Ground vehicle", progression: :upgrades, exclusive: true,
                              stats: { mobility: 30, structural_durability: 40, responsiveness: 20, max_speed: 60, acceleration: 40,
                                       maneuverability: 30, payload: 40, signature: 40, energy_efficiency: 30 },
                              resources: { hull: { max: 150 }, fuel: { max: 100 } }
stat_profile :armored_vehicle, name: "Armored vehicle", progression: :upgrades, exclusive: true,
                               stats: { actuator_strength: 60, mobility: 15, structural_durability: 120, responsiveness: 15,
                                        sensor_performance: 30, max_speed: 30, acceleration: 15, maneuverability: 10, payload: 80,
                                        signature: 80, energy_efficiency: 20 },
                               resources: { hull: { max: 600 }, fuel: { max: 150 }, heat: { max: 100, start: 0 } }
stat_profile :mech, name: "Mech", progression: :upgrades, exclusive: true,
                    stats: { actuator_strength: 80, mobility: 25, structural_durability: 90, responsiveness: 30, sensor_performance: 40,
                             energy_efficiency: 30, reactor_output: 60, processing_power: 30, maneuverability: 25, max_speed: 25,
                             acceleration: 25, payload: 60, signature: 70 },
                    resources: { hull: { max: 500 }, reactor_energy: { max: 200 }, heat: { max: 100, start: 0 } }
stat_profile :spacecraft, name: "Spacecraft", progression: :upgrades, exclusive: true,
                          stats: { mobility: 40, structural_durability: 80, responsiveness: 35, sensor_performance: 60,
                                   energy_efficiency: 40, reactor_output: 80, processing_power: 50, maneuverability: 30, max_speed: 90,
                                   acceleration: 40, payload: 100, signature: 90 },
                          resources: { hull: { max: 900 }, reactor_energy: { max: 300 }, shield: { max: 200 }, oxygen: { max: 100 },
                                       heat: { max: 100, start: 0 } }
stat_profile :fighter_craft, name: "Starfighter", progression: :upgrades, exclusive: true,
                             stats: { mobility: 70, structural_durability: 30, responsiveness: 60, sensor_performance: 50,
                                      reactor_output: 40, maneuverability: 80, max_speed: 120, acceleration: 80, signature: 30 },
                             resources: { hull: { max: 200 }, reactor_energy: { max: 120 }, shield: { max: 60 } }
stat_profile :drone, name: "Drone", progression: :upgrades, exclusive: true,
                     stats: { mobility: 50, structural_durability: 10, sensor_performance: 70, processing_power: 50, maneuverability: 60,
                              max_speed: 60, signature: 10 },
                     resources: { hull: { max: 40 }, battery: { max: 100 } }

# Living mounts keep living statistics (strength, speed, durability: their
# own, never their rider's) and stamina.
stat_profile :mount, name: "Mount", progression: :training,
                     stats: { strength: 40, speed: 50, durability: 30, reflexes: 20, perception: 30 },
                     resources: { health: { max: 150 }, stamina: { max: 150 } }

# -- scales: only these numbers make size matter --------------------------------------------
vehicle_scale :human, name: "Personal", rank: 1, size: 1, signature: 1
vehicle_scale :mount, name: "Mount", rank: 1, size: 2, signature: 2
vehicle_scale :light_vehicle, name: "Light vehicle", rank: 2, size: 3, room_size: :medium, signature: 4
vehicle_scale :heavy_vehicle, name: "Heavy vehicle", rank: 3, size: 6, room_size: :large, signature: 8
vehicle_scale :mech, name: "Mech", rank: 4, size: 8, room_size: :large, signature: 10
vehicle_scale :starfighter, name: "Starfighter", rank: 4, size: 8, room_size: :large, signature: 8
vehicle_scale :capital, name: "Capital ship", rank: 7, size: 200, room_size: :huge, signature: 60

# -- categories: what players call them; never what code checks -------------------------------
vehicle_category :riding_animal, name: "Riding animal", nature: :biological, scale: :mount, controller: :optional, noun: "mount",
                                 verbs: { board: "mount", rider: "mount" }, order: 1
vehicle_category :flying_mount, name: "Flying mount", nature: :biological, scale: :mount, controller: :optional, noun: "mount",
                                verbs: { board: "mount" }, order: 2
vehicle_category :motorcycle, name: "Motorcycle", nature: :mechanical, scale: :human, controller: :required, noun: "bike",
                              verbs: { board: "get on" }, order: 3
vehicle_category :car, name: "Car", nature: :mechanical, scale: :light_vehicle, controller: :required, verbs: { board: "get in" }, order: 4
vehicle_category :tank, name: "Tank", nature: :mechanical, scale: :heavy_vehicle, controller: :required, verbs: { board: "climb into" }, order: 5
vehicle_category :mech, name: "Mech", nature: :mechanical, scale: :mech, controller: :required, verbs: { board: "climb into" }, order: 6
vehicle_category :starship, name: "Starship", nature: :mechanical, scale: :capital, controller: :required, verbs: { board: "board" }, order: 7
vehicle_category :starfighter, name: "Starfighter", nature: :mechanical, scale: :starfighter, controller: :required,
                               verbs: { board: "climb into" }, order: 8
vehicle_category :drone, name: "Drone", nature: :mechanical, scale: :human, controller: :optional, autonomous: true, order: 9
vehicle_category :summoned_steed, name: "Summoned steed", nature: :supernatural, scale: :mount, controller: :optional,
                                  noun: "steed", verbs: { board: "mount" }, order: 10

# -- movement ---------------------------------------------------------------------------------
movement_mode :walking, name: "Walking", verb: "walks", medium: :ground, indoors: true,
                        terrains: %w[plains forest clearing hills road street plaza beach desert stream hangar runway building corridor default]
movement_mode :galloping, name: "Galloping", verb: "gallops", medium: :ground,
                          terrains: %w[plains clearing hills road street plaza beach desert runway default]
movement_mode :road, name: "Road driving", verb: "drives", medium: :ground, indoors: false,
                     terrains: %w[road street plaza runway hangar default]
movement_mode :offroad, name: "Off-road", verb: "rumbles", medium: :ground,
                        terrains: %w[plains clearing hills road street plaza beach desert forest runway hangar default]
movement_mode :tracked, name: "Tracked", verb: "grinds", medium: :ground, indoors: true,
                        terrains: %w[plains clearing hills road street plaza beach desert forest swamp runway hangar default],
                        deny: %w[water]
movement_mode :mech_walk, name: "Walking (mech)", verb: "strides", medium: :ground, indoors: true,
                          terrains: %w[plains clearing hills road street plaza beach desert forest mountain swamp stream runway hangar building default]
movement_mode :flight, name: "Flying", verb: "flies", medium: :air,
                       deny: %w[cave dungeon corridor building], weather: { storm: false }
movement_mode :space, name: "Spaceflight", verb: "flies", medium: :space, terrains: %w[orbit sky runway]
movement_mode :hover, name: "Hovering", verb: "hovers", medium: :air, indoors: true, deny: %w[orbit]

movement_profile :horse do
  default :walking
  mode :walking, time: 2, cost: { stamina: 1 }
  mode :galloping, time: 0.8, cost: { stamina: 3 }, accel: 0.5
end
movement_profile :griffin do
  default :walking
  mode :walking, time: 2.5, cost: { stamina: 1 }
  mode :flight, time: 1.2, cost: { stamina: 3 }
end
movement_profile :motorcycle do
  default :road
  mode :road, time: 0.6, cost: { fuel: 0.4 }, accel: 0.6
  mode :offroad, time: 1.2, cost: { fuel: 0.7 }, accel: 0.5
end
movement_profile :car do
  default :road
  mode :road, time: 0.8, cost: { fuel: 0.8 }, accel: 0.4
  mode :offroad, time: 1.6, cost: { fuel: 1.2 }, accel: 0.3
end
movement_profile :tank do
  default :tracked
  mode :tracked, time: 2.5, cost: { fuel: 2 }, accel: 0.3
end
movement_profile :biped_mech do
  default :mech_walk
  mode :mech_walk, time: 2.0, cost: { reactor_energy: 2 }, accel: 0.5
end
movement_profile :spacecraft do
  default :space
  mode :space, time: 1.5, cost: { reactor_energy: 3 }, accel: 0.3
  mode :flight, time: 2, cost: { reactor_energy: 2 }, accel: 0.4
end
movement_profile :fighter do
  default :flight
  mode :flight, time: 0.7, cost: { reactor_energy: 1 }, accel: 0.7
  mode :space, time: 0.5, cost: { reactor_energy: 1 }, accel: 0.7
end
movement_profile :drone do
  default :hover
  mode :hover, time: 1.0, cost: { battery: 0.5 }
end

# -- crew roles: capabilities, never kinds ---------------------------------------------------------
crew_role :rider, name: "Rider", capabilities: %w[control steer ride], controls: true, order: 1
crew_role :passenger, name: "Passenger", capabilities: %w[passenger], order: 2
crew_role :driver, name: "Driver", capabilities: %w[control steer drive navigate], controls: true, order: 3
crew_role :pilot, name: "Pilot", capabilities: %w[control steer pilot navigate sensors gunner dock eject], controls: true, order: 4
crew_role :gunner, name: "Gunner", capabilities: %w[gunner sensors], order: 5
crew_role :engineer, name: "Engineer", capabilities: %w[engineer operate], order: 6
crew_role :sensor_officer, name: "Sensor officer", capabilities: %w[sensors comms], order: 7
crew_role :commander, name: "Commander", capabilities: %w[command sensors comms navigate], order: 8

# -- interiors: real rooms that travel with the vehicle ------------------------------------------
vehicle_interior :corvette, name: "Corvette" do
  room :airlock, name: "Airlock", description: "A cramped airlock. The outer hatch leads outside.", exits: { fore: :corridor }
  room :corridor, name: "Main Corridor", description: "A narrow corridor running the length of the ship.",
                  exits: { fore: :bridge, aft: :airlock, port: :engineering, starboard: :hangar, down: :cargo }
  room :bridge, name: "Bridge", description: "Consoles glow around the pilot's and gunners' stations.", exits: { aft: :corridor }
  room :engineering, name: "Engineering", description: "The reactor hums behind its shielding.", exits: { starboard: :corridor }
  room :cargo, name: "Cargo Hold", description: "Racks and tie-downs.", exits: { up: :corridor }
  room :hangar, name: "Hangar Bay", description: "A small bay with room for a couple of fighters.", exits: { port: :corridor },
                attrs: { size: :large }
  hatch :airlock
  station :pilot, :bridge
  station :gunner, :bridge
  station :engineer, :engineering
  bay :hangar, capacity: 2, max_scale: :starfighter
end

# -- sensors --------------------------------------------------------------------------------------
sensor_type :visual, name: "Eyes and optics", detects: %w[biological mechanical supernatural hybrid], medium: :any, range: 1,
                     acquisition: 0.6, lock: 3
sensor_type :radar, name: "Radar", detects: %w[mechanical], medium: :air, range: 5, acquisition: 0.7, lock: 2,
                    countered_by: %w[ecm]
sensor_type :thermal, name: "Thermal", detects: %w[biological mechanical], medium: :any, range: 3, acquisition: 0.5, lock: 2
sensor_type :lidar, name: "Lidar", detects: %w[mechanical biological], medium: :ground, range: 4, acquisition: 0.8, lock: 1.5
sensor_profile :animal, sensors: { visual: { range: 2 } }
sensor_profile :vehicle, sensors: { visual: { range: 1 } }
sensor_profile :combat_suite, sensors: { visual: { range: 2 }, thermal: { range: 3 }, radar: { range: 5 } }
sensor_profile :ship_suite, sensors: { visual: { range: 2 }, radar: { range: 8 }, lidar: { range: 4 } }
sensor_profile :drone, sensors: { visual: { range: 3 }, thermal: { range: 3 } }

# -- control: how pilots matter (and how they never do) -------------------------------------------
# Combat's formulas ask for statistics (strength, speed, reflexes...). For a
# machine they read these weights of the machine's own statistics; a pilot
# contributes only where an explicit "controller." weight says so.
control_policy :machine do
  stats strength: { actuator_strength: 1.0 },
        speed: { mobility: 1.0 },
        durability: { structural_durability: 1.0 },
        reflexes: { responsiveness: 0.75, "controller.reflexes" => 0.25 },
        perception: { sensor_performance: 1.0 },
        energy_control: { energy_efficiency: 1.0 },
        ability_output: { reactor_output: 1.0 },
        intelligence: { processing_power: 1.0 }
  movement "controller.reflexes" => 0.002
end
control_policy :mount do
  stats reflexes: { reflexes: 0.8, "controller.reflexes" => 0.2 }
  cooperation base: 0.85, trust: 0.004, loyalty: 0.002, fear: -0.006
end

# -- damage: components degrade and functions fail ---------------------------------------------------
vehicle_state :powered_off, name: "Powered off", priority: 10, restricts: %w[move attack sensors], operational: false
vehicle_state :operational, name: "Running", priority: 5, operational: true, excludes: %w[powered_off]
vehicle_state :moving, name: "Moving", priority: 6, moving: true
vehicle_state :overheated, name: "Overheated", priority: 80, restricts: %w[attack], duration: 15,
                           mods: [{ stat: :mobility, op: :percent, value: -30 }], message: "Warning: overheating!"
vehicle_state :emergency_shutdown, name: "Emergency shutdown", priority: 90, restricts: %w[move attack sensors], duration: 20,
                                   message: "Emergency shutdown!"
vehicle_state :hull_breach, name: "Hull breach", priority: 70, drain: { oxygen: 2 }, message: "Hull breach! Air is venting."
vehicle_state :immobilized, name: "Immobilized", priority: 75, restricts: %w[move], message: "The drive system fails."
vehicle_state :destroyed, name: "Destroyed", priority: 100, restricts: %w[all]

damage_policy :mech do
  effect :left_arm, below: 30, weapons: %w[mech_left_arm], message: "The left arm seizes up."
  effect :right_arm, below: 30, weapons: %w[mech_right_arm], message: "The right arm seizes up."
  effect :legs, below: 50, mobility: 0.5, message: "The legs are damaged; movement slows."
  effect :legs, below: 10, state: :immobilized
  effect :reactor, below: 40, leak: { reactor_energy: 2 }, heat: 3, message: "Reactor containment is failing."
  effect :head, below: 30, sensors: 0.4, message: "Sensors are degraded."
  occupants cockpit: 0.3, cockpit_parts: %w[cockpit], impact: 0.1, impact_at: 0.25
  destroy eject: true, cargo: :drop
end
damage_policy :ship do
  effect :hull, below: 25, state: :hull_breach
  effect :engines, below: 30, mobility: 0.3, message: "Engines are failing."
  effect :weapons, below: 30, disable: %w[attack], message: "Weapon systems are offline."
  occupants penetration: 0.0, cockpit: 0.1, impact: 0.05, decompression: 0.05
  destroy eject: true, cargo: :drop
end
damage_policy :vehicle do
  effect :engine, below: 25, mobility: 0.4, message: "The engine is sputtering."
  occupants penetration: 0.05, impact: 0.1
  destroy cargo: :drop
end

power_system :reactor, name: "Reactor", channels: %w[propulsion weapons shields sensors], resource: :reactor_energy, heat: :heat,
                       default: { propulsion: 40, weapons: 30, shields: 20, sensors: 10 }, overheat: 85, shutdown: 98, base: 1
power_system :engine, name: "Combustion engine", resource: :fuel, heat: :heat, overheat: 90, shutdown: 99, base: 0.05
power_system :electric, name: "Electric", resource: :battery, base: 0.05

# -- mounts and drones ----------------------------------------------------------------------------
mount_behavior :horse, name: "Horse", temperament: :steady, tame: 0.35, foods: %w[hay apple carrot], hunger: :stamina,
                       trust: { feed: 3, ride: 0.05, start: 20 }, loyalty: { feed: 1, start: 10 }, fear: { hit: 0.5, decay: 1 },
                       refuse: 0.05, flee_at: 25, recognizes: true
mount_behavior :griffin, name: "Griffin", temperament: :wild, tame: 0.15, foods: %w[meat], independent: true, fights: true,
                         trust: { feed: 2, start: 0 }, loyalty: { feed: 1 }, fear: { hit: 0.3, decay: 1 }, refuse: 0.15, flee_at: 10
autonomy_profile :drone, name: "Drone AI", modes: %w[manual autonomous remote], orders: %w[hold follow escort patrol guard return wander],
                         aggression: 0.4, resource: :battery, return_at: 20, interval: 3, weapons: true
autonomy_profile :copilot, name: "Flight computer", modes: %w[manual assisted remote], orders: %w[hold follow return]

# -- weapons built for machines ---------------------------------------------------------------
weapon_class :mech_melee, category: :weapon, hands: 1, damage: %w[blunt] do
  profile :crush, damage: [20, 40], types: %w[blunt], interval: 2.5, execution: 0.6, recovery: 0.8, reach: 4
end
weapon_class :autocannon, category: :weapon, hands: 1, damage: %w[piercing] do
  profile :shoot, noun: "cannon burst", damage: [30, 50], types: %w[piercing], range: [1, 300], interval: 1.5
end
weapon_class :heavy_cannon, category: :weapon, hands: 2, damage: %w[piercing explosive] do
  profile :shoot, noun: "shell", damage: [80, 120], types: %w[explosive], range: [5, 2000], interval: 6, penetration: 20
end
weapon_class :machine_gun, category: :weapon, hands: 1, damage: %w[piercing] do
  profile :shoot, noun: "burst", damage: [8, 14], types: %w[piercing], range: [1, 200], interval: 0.8
end
weapon_class :ship_laser, category: :weapon, hands: 1, damage: %w[energy] do
  profile :shoot, noun: "laser bolt", damage: [60, 100], types: %w[energy], range: [1, 5000], interval: 2
end
weapon_class :stunner, category: :weapon, hands: 1, damage: %w[energy] do
  profile :shoot, noun: "stun bolt", damage: [3, 6], types: %w[energy], range: [1, 30], interval: 2
end

# -- hardpoints and component slots (equipment slots with vehicle fields) ----------------------------
# A slot's part is the combat part whose hits wear what is installed there.
equip_slot :mech_left_arm, name: "Left arm hardpoint", part: :left_arm, hardpoint: true, size: :large, channel: :weapons, order: 400
equip_slot :mech_right_arm, name: "Right arm hardpoint", part: :right_arm, hardpoint: true, size: :large, channel: :weapons, order: 401
equip_slot :mech_shoulder, name: "Shoulder hardpoint", part: :torso, hardpoint: true, size: :medium, channel: :weapons, order: 402
equip_slot :mech_head, name: "Head module", part: :head, accepts: %w[sensor], order: 403
equip_slot :mech_torso, name: "Torso armor", part: :torso, accepts: %w[armor plating], order: 404
equip_slot :mech_reactor, name: "Reactor", part: :reactor, accepts: %w[reactor], order: 405
equip_slot :mech_legs, name: "Leg actuators", part: :legs, accepts: %w[actuator], order: 406
equip_slot :mech_utility, name: "Utility slot", part: :torso, accepts: %w[utility sensor shield cooling ecm], order: 407
equip_slot :ship_turret, name: "Turret", part: :weapons, hardpoint: true, size: :huge, channel: :weapons, order: 420
equip_slot :ship_engine, name: "Engine mount", part: :engines, accepts: %w[engine thruster], order: 421
equip_slot :ship_system, name: "System bay", part: :hull, accepts: %w[shield sensor cooling ecm utility reactor], order: 422
equip_slot :fighter_gun, name: "Wing gun", part: :weapons, hardpoint: true, size: :large, channel: :weapons, order: 430
equip_slot :vehicle_engine, name: "Engine bay", part: :engine, accepts: %w[engine], order: 440
equip_slot :vehicle_mount, name: "Weapon mount", part: :body, hardpoint: true, size: :medium, channel: :weapons, order: 441
equip_slot :tank_turret, name: "Main turret", part: :turret, hardpoint: true, size: :huge, channel: :weapons, order: 442
equip_slot :drone_mount, name: "Drone mount", part: :body, hardpoint: true, size: :small, order: 450
equip_slot :barding, name: "Barding", part: :body, order: 460

body_layout :mech_frame do
  name "Bipedal mech"
  %i[mech_left_arm mech_right_arm mech_head mech_torso mech_reactor mech_legs].each { |s| slot s }
  slot :mech_shoulder, 2
  slot :mech_utility, 2
end
body_layout :corvette_hull do
  name "Corvette hull"
  slot :ship_turret, 2
  slot :ship_engine, 2
  slot :ship_system, 3
end
body_layout :fighter_hull do
  name "Starfighter"
  slot :fighter_gun, 2
  slot :ship_system
end
body_layout :ground_vehicle do
  name "Ground vehicle"
  slot :vehicle_engine
  slot :vehicle_mount
end
body_layout :tank_hull do
  name "Tank"
  slot :vehicle_engine
  slot :tank_turret
  slot :vehicle_mount
end
body_layout :drone_body do
  name "Drone"
  slot :drone_mount
end
body_layout :steed, inherits: :quadruped, name: "Riding animal", slots: { barding: 1 }

# -- where machines are hit ---------------------------------------------------------------------
hit_anatomy :mech, name: "Mech" do
  part :cockpit, weight: 0.6, vital: true, covers: %w[mech_head]
  part :head, weight: 0.8, covers: %w[mech_head]
  part :torso, weight: 4, covers: %w[mech_torso mech_shoulder mech_utility]
  part :reactor, weight: 1, vital: true, covers: %w[mech_reactor]
  part :left_arm, weight: 1.5, limb: true, covers: %w[mech_left_arm]
  part :right_arm, weight: 1.5, limb: true, covers: %w[mech_right_arm]
  part :legs, weight: 2.5, limb: true, covers: %w[mech_legs], required_for: %w[flee reposition]
end
hit_anatomy :starship, name: "Starship" do
  part :hull, weight: 6, covers: %w[ship_system]
  part :engines, weight: 2, covers: %w[ship_engine]
  part :weapons, weight: 2, covers: %w[ship_turret fighter_gun]
  part :bridge, weight: 0.5, vital: true
end
hit_anatomy :ground_vehicle, name: "Ground vehicle" do
  part :body, weight: 5, covers: %w[vehicle_mount drone_mount]
  part :engine, weight: 1.5, covers: %w[vehicle_engine]
  part :turret, weight: 1.5, covers: %w[tank_turret]
  part :cockpit, weight: 0.5
end

# -- construction ---------------------------------------------------------------------------------
vehicle_blueprint :scout_mech, name: "Scout mech", chassis: "motorpool:mech_frame", station: :workbench do
  component :mech_right_arm, "motorpool:autocannon"
  component :mech_head, "motorpool:sensor_pod"
  stage "Frame", seconds: 30, materials: { "armory:iron_ingot" => 2 }
  stage "Systems", seconds: 30
end

vehicle_policy collision: { damage: 1.0, mass_ref: 2000, self: 0.4 }

# -- machines' statistics and resources, on their help pages -----------------------------------------
help_details :statistic,
             acceleration: "It decides how quickly a vehicle gets faster. This matters more than its top speed in a fight and in narrow streets. Weight makes it worse, so an empty vehicle is quicker.",
             actuator_strength: "It works for a machine as Strength does for a person. It does not depend on the Strength of the pilot. Mechs need it most, and other vehicles hardly use it.",
             energy_efficiency: "With a high value you go farther on the same battery or tank, and your shields and weapons can stay on longer. It is most useful on long trips.",
             maneuverability: "A machine with a high value turns quickly and is harder to hit while it moves. Large and heavily loaded vehicles turn slowly, even with a strong engine.",
             max_speed: "The vehicle cannot go faster than this, however good the pilot is. How soon it gets there depends on its Acceleration, and it needs enough open space.",
             mobility: "It works for a machine as Speed does for a person. It is not how fast the machine travels, but how fast it moves its arms, turns its turret and acts.",
             payload: "It counts passengers, cargo, armor and extra parts together. If you load more than this, the vehicle becomes slow and uses more fuel, or it does not move at all.",
             processing_power: "A machine uses it to aim, to steer by itself and to help the pilot. Drones depend on it completely, because nobody sits inside them.",
             reactor_output: "Shields, weapons, engines and sensors share this power, and there is often not enough for all of them. Use 'power' to decide which system gets how much.",
             responsiveness: "It works for a machine as Reflexes do for a person: how soon it moves after the pilot gives an order. Even a good pilot cannot make a slow machine react faster.",
             sensor_performance: "It decides how far away and how clearly you can see others, also in the dark and through smoke. Targets with a low Signature are harder to find. Use 'sensors' to see them.",
             signature: "A low value is better. Heat, power, size and shooting make you easier to find. Turn off the systems you do not need if you want to stay hidden.",
             structural_durability: "It works for a machine as Durability does for a person. With a high value the hull and the parts take less damage when the machine crashes or is hit."
help_details :resource,
             battery: "It powers the electrical systems and, in some machines, the engine. Speed, shields and weapons use it up faster. When it is empty, those systems stop. Use 'recharge' to fill it.",
             fuel: "Speed, weight and rough ground use more of it. When it is gone, the engine stops where you are, so check it before you leave. Use 'refuel' to fill it.",
             heat: "Engines, reactors and weapons make heat, and it goes down slowly by itself. If it gets too high, stop shooting, slow down or turn something off. Good cooling helps.",
             hull: "It is the health of the machine. It does not come back by itself. Repair it with 'vehicle repair' at a workshop, or with the right materials.",
             oxygen: "You need it under water, in space and wherever you cannot breathe the air outside. Everyone aboard uses it, and a hole in the hull makes it run out faster. Fill it before you leave.",
             reactor_energy: "It fills up while the reactor runs and goes down while systems use it. If shields, weapons and engines use more than the reactor makes, it runs out. Turn something off to let it fill up again.",
             shield: "It takes the damage before the hull does. It comes back by itself if nothing hits it for a while and there is enough power. When it is gone, every hit damages the hull."

help_details :topic,
             vehicles: "Get in, take the controls and start it; then a direction moves the vehicle instead of you. It needs fuel or charge, wears out, and can be repaired, improved and shared."
