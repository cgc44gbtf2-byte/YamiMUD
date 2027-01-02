# frozen_string_literal: true

# space: from the launch pad to orbit, to a station, an asteroid field, a
# derelict ship and a moon, and to a far beacon with a jump drive.
#
# Add it to game.content_packs after "environments" and "vehicles". It works
# without "aquatic" and "aviation". Its area Starport (world/starport.json) can
# be left out by removing the file. Technologies are only definitions: a game
# takes those that fit it (a portal is a vehicle_drive as well as a warp drive).
depends_on "worldkit", "environments", "equipment", "combat", "vehicles"

# -- places ------------------------------------------------------------------------------------------------
terrain(:launch_site)   { name "Launch site"; symbol "="; color "bwhite" }
terrain(:ascent_path)   { name "Upper atmosphere"; symbol "'"; color "bblue"; layer "atmosphere" }
terrain(:low_orbit)     { name "Low orbit"; symbol "."; color "bcyan"; layer "orbit" }
terrain(:high_orbit)    { name "High orbit"; symbol "."; color "cyan"; layer "orbit" }
terrain(:open_space)    { name "Open space"; symbol "."; color "dim"; layer "space" }
terrain(:asteroid_field) { name "Asteroid field"; symbol "o"; color "yellow"; layer "space"; cover 50; movement_cost 2; visibility 60 }
terrain(:debris_field)  { name "Debris field"; symbol "*"; color "white"; layer "space"; cover 30; movement_cost 2 }
terrain(:nebula)        { name "Nebula"; symbol "%"; color "bmagenta"; layer "space"; visibility 20; cover 60 }
terrain(:moon_dust)     { name "Moon dust"; symbol ","; color "white"; movement_cost 2 }
terrain(:station_deck)  { name "Station deck"; symbol "#"; color "bwhite" }

map_space :starport_system, name: "The Starport System", scale: "one step is as far as it takes", description: "The Starport, the sky above it, and the ways between the worlds.",
                            floors: { "0" => "Ground", "1" => "Upper atmosphere", "2" => "Low orbit", "3" => "High orbit", "4" => "Space", "5" => "Outer space" }
map_space :small_moon, name: "The Moon", scale: "a room is about 1 km", description: "Grey dust under a black sky."

# -- proficiencies -------------------------------------------------------------------------------------------
{
  spacecraft_piloting: ["Spacecraft Piloting", "You fly spacecraft, from the launch pad to the dock.", { reflexes: 0.25, intelligence: 0.15 }, nil],
  orbital_navigation: ["Orbital Navigation", "You plan ways between worlds and find your place among the stars.", { intelligence: 0.35 }, nil],
  zero_gravity_maneuvering: ["Zero-Gravity Maneuvering", "You move and work without weight.", { reflexes: 0.25, perception: 0.1 }, { categories: %w[zero_g], xp: 3 }],
  asteroid_prospecting: ["Asteroid Prospecting", "You find ore and ice in floating rock.", { perception: 0.25, intelligence: 0.1 }, nil],
  space_salvaging: ["Space Salvaging", "You take apart what drifts in space and find what is worth keeping.", { intelligence: 0.2, strength: 0.1 }, nil],
  aerospace_engineering: ["Aerospace Engineering", "You build and mend what flies.", { intelligence: 0.3 }, nil]
}.each_with_index do |(id, (name, text, scaling, way)), i|
  next if id == :aerospace_engineering && pack?(:aviation) # (that pack has it)

  rpg_skill id, name: name, category: :environment, description: text, order: 50 + i do
    scaling(**scaling)
    methods %w[trainer practice training book scroll quest achievement instructor exploration]
    if way
      auto true
      practice on: :custom, event: :environment_way, xp: way[:xp], when: { categories: way[:categories] }
    end
  end
end
fee = ->(n) { pack?(:economy) ? { fee: { crowns: n } } : {} }
skill_trainer :space_school, name: "The astronaut trainer", npcs: %w[starport:trainer],
                             skills: { zero_gravity_maneuvering: { max: 500, xp: 60, **fee.(10) }, spacecraft_piloting: { max: 500, xp: 40, **fee.(25) },
                                       orbital_navigation: { max: 400, xp: 40, **fee.(20) }, environmental_survival: { max: 300, xp: 40, **fee.(10) },
                                       life_support_engineering: { max: 300, xp: 40, **fee.(20) } }
skill_trainer :station_chief, name: "The station chief", npcs: %w[starport:chief],
                              skills: { asteroid_prospecting: { max: 500, xp: 40, **fee.(15) }, space_salvaging: { max: 500, xp: 40, **fee.(15) },
                                        hull_engineering: { max: 400, xp: 40, **fee.(20) }, aerospace_engineering: { max: 400, xp: 40, **fee.(25) },
                                        ship_weapons_operation: { max: 400, xp: 40, **fee.(20) }, sensor_operation: { max: 400, xp: 40, **fee.(15) } }

# -- hulls (docs/ENVIRONMENTS.md#hulls) --------------------------------------------------------------------------
hull_profile :pod, name: "Escape pod", media: %w[air space], sealed: true, hovers: true, max_altitude: 200_000, breach_at: 25, shielding: { radiation: 0.5 }, order: 40
hull_profile :shuttle, name: "Shuttle", media: %w[air space], sealed: true, hovers: true, max_altitude: 200_000, max_wind: 120, breach_at: 30, shielding: { radiation: 0.8 }, order: 41
hull_profile :spacecraft, name: "Spacecraft", media: %w[air space], sealed: true, hovers: true, max_altitude: 200_000, max_wind: 150, breach_at: 30, leak: 0.7,
                          shielding: { radiation: 0.9 }, order: 42
hull_profile :deep_space_ship, name: "Deep-space ship", media: %w[space], sealed: true, hovers: true, breach_at: 25, leak: 0.5, shielding: { radiation: 0.95 }, order: 43

life_support_system :ship_life_support, name: "Life support", resource: :oxygen, per_person: 0.01, power: { reactor_energy: 0.05 }, reserve: 420, restores: 4, loses: 0.25,
                                        env: { pressure: 1, oxygen: 100, temperature: 20, gravity: 1 }, protects: { radiation: 0.5 }, order: 40
life_support_system :cabin_air, name: "Cabin air", resource: :oxygen, per_person: 0.02, reserve: 180, restores: 3, loses: 0.3,
                                env: { pressure: 0.9, oxygen: 100, temperature: 20 }, order: 41

# -- drives: ways far away (docs/ENVIRONMENTS.md#long-ways) ------------------------------------------------------------
vehicle_drive :jump_drive, name: "Jump drive", kind: :jump, from: %w[space], flags: %w[jump_point], charge: 12, cooldown: 60, cost: { reactor_energy: 120 },
                           requires: { skill: "orbital_navigation", min: 10 }, message: "The stars jump. You are somewhere else.", order: 1
vehicle_drive :warp_drive, name: "Warp drive", kind: :warp, from: %w[space orbit], to: %w[space orbit], flags: [], range: 6, charge: 20, cooldown: 120, cost: { reactor_energy: 200 }, order: 2
vehicle_drive :portal_key, name: "Portal key", kind: :portal, flags: %w[jump_point], charge: 5, cooldown: 300, message: "A circle of light opens around you and closes behind you.", order: 3

# -- how spacecraft move -------------------------------------------------------------------------------------------------
movement_mode :thrusters, name: "On thrusters", verb: "drifts", medium: :ground, indoors: true, terrains: %w[launch_site runway hangar station_deck moon_dust]
movement_mode :atmospheric, name: "Through the air", verb: "climbs", medium: :air, deny: %w[cave dungeon corridor building]
movement_mode :spaceflight, name: "Through space", verb: "flies", medium: :space
movement_mode :ion_cruise, name: "On the ion drive", verb: "glides", medium: :space

movement_profile :shuttle do
  default :atmospheric
  mode :thrusters, time: 3, cost: { reactor_energy: 0.5 }
  mode :atmospheric, time: 2, cost: { reactor_energy: 3 }, accel: 0.5
  mode :spaceflight, time: 1.6, cost: { reactor_energy: 1.5 }, accel: 0.5
end
movement_profile :space_freighter do
  default :spaceflight
  mode :thrusters, time: 5, cost: { reactor_energy: 1 }
  mode :atmospheric, time: 4, cost: { reactor_energy: 6 }, accel: 0.2
  mode :spaceflight, time: 2.5, cost: { reactor_energy: 2 }, accel: 0.25
  mode :ion_cruise, time: 5, cost: { reactor_energy: 0.4 }, accel: 0.1
end

power_system :ship_reactor, name: "Ship's reactor", channels: %w[propulsion weapons shields sensors life_support], resource: :reactor_energy, heat: :heat,
                            default: { propulsion: 35, weapons: 20, shields: 15, sensors: 10, life_support: 20 }, overheat: 85, shutdown: 98, base: 14

stat_profile :shuttlecraft, name: "Shuttle", progression: :upgrades, exclusive: true,
                            stats: { mobility: 50, structural_durability: 35, responsiveness: 40, sensor_performance: 45, energy_efficiency: 35, reactor_output: 40,
                                     maneuverability: 45, max_speed: 90, acceleration: 50, payload: 50, signature: 50 },
                            resources: { hull: { max: 300 }, reactor_energy: { max: 220 }, oxygen: { max: 120 }, shield: { max: 60 }, heat: { max: 100, start: 0 } }
stat_profile :space_freighter, name: "Space freighter", progression: :upgrades, exclusive: true,
                               stats: { mobility: 25, structural_durability: 80, responsiveness: 20, sensor_performance: 60, energy_efficiency: 40, reactor_output: 80,
                                        processing_power: 40, maneuverability: 15, max_speed: 70, acceleration: 20, payload: 200, signature: 110 },
                               resources: { hull: { max: 900 }, reactor_energy: { max: 500 }, oxygen: { max: 400 }, shield: { max: 200 }, heat: { max: 100, start: 0 } }

vehicle_category :shuttle, name: "Shuttle", nature: :mechanical, scale: :starfighter, controller: :required, noun: "shuttle", verbs: { board: "climb into" }, order: 40
vehicle_category :space_freighter, name: "Space freighter", nature: :mechanical, scale: :capital, controller: :required, noun: "ship", verbs: { board: "board" }, order: 41

crew_role :shuttle_pilot, name: "Shuttle pilot", capabilities: %w[control steer pilot navigate sensors gunner dock eject engineer], controls: true, order: 40
crew_role :ship_captain, name: "Space captain", capabilities: %w[control steer pilot navigate command sensors comms dock cargo], controls: true, order: 41
crew_role :space_engineer, name: "Reactor engineer", capabilities: %w[engineer operate], order: 42
crew_role :medical_officer, name: "Medical officer", capabilities: %w[medical passenger], order: 43
crew_role :cargo_master, name: "Cargo master", capabilities: %w[cargo], order: 44

vehicle_interior :space_freighter, name: "Space freighter" do
  room :airlock, name: "Airlock", description: "A small white chamber. A red lamp is lit while the outer hatch opens.", exits: { fore: :spine }, flags: %w[airlock],
                 doors: { fore: { name: "inner door" } }
  room :spine, name: "Spine Corridor", description: "A long corridor with handrails on all four sides.", exits: { aft: :airlock, fore: :bridge, port: :medbay, starboard: :quarters, down: :hold },
               doors: { fore: { name: "bridge door", closed: false }, down: { name: "cargo hatch", closed: false } }
  room :bridge, name: "Bridge", description: "Two seats, a hundred lights, and the stars.", exits: { aft: :spine }
  room :medbay, name: "Medical Bay", description: "Two beds with straps and a cabinet with a red cross.", exits: { starboard: :spine }
  room :quarters, name: "Crew Quarters", description: "Four bunks and a machine that makes something like coffee.", exits: { port: :spine }
  room :hold, name: "Cargo Hold", description: "A cold, wide space with nets on the walls.", exits: { up: :spine, aft: :reactor }, attrs: { size: :large }
  room :reactor, name: "Reactor Room", description: "Blue light falls through a thick window.", exits: { fore: :hold }
  hatch :airlock
  station :captain, :bridge
  station :gunner, :bridge
  station :engineer, :reactor
  bay :hold, capacity: 1, max_scale: :light_vehicle
end

sensor_type :deep_scan, name: "Deep scan", detects: %w[mechanical biological], medium: :any, range: 6, acquisition: 0.65, lock: 2, countered_by: %w[ecm]
sensor_profile :space_suite, sensors: { visual: { range: 2 }, deep_scan: { range: 6 } }

damage_policy :spacecraft do
  effect :hull, below: 25, state: :hull_breach
  effect :engines, below: 30, mobility: 0.3, message: "The engines are failing."
  effect :engines, below: 5, disable: %w[move], message: "The engines are dead!"
  effect :weapons, below: 30, disable: %w[attack], message: "The weapons are out of action."
  occupants penetration: 0.0, cockpit: 0.1, impact: 0.05, decompression: 0.0
  destroy eject: true, cargo: :drop, keep_interior: true
end
body_layout(:shuttle_frame) { name "Shuttle"; slot :ship_engine; slot :ship_system, 2; slot :fighter_gun }
body_layout(:space_freighter_frame) { name "Space freighter"; slot :ship_engine, 2; slot :ship_system, 4; slot :ship_turret }

weapon_class :sidearm_recoilless, category: :weapon, hands: 1, damage: %w[energy] do
  profile :fire, noun: "energy bolt", damage: [7, 12], types: %w[energy], range: [1, 60], interval: 1.6
end
projectile_type :missile, noun: "missile", behavior: :homing, speed: 60, visibility: 70, sound: 70, tracking: { rooms: 5, seconds: 15, turns: 3 }
weapon_class :missile_rack, category: :weapon, hands: 1, damage: %w[explosive] do
  profile :launch, noun: "missile", damage: [90, 140], types: %w[explosive], range: [10, 5000], interval: 7, projectile: :missile, penetration: 12
end

# -- what there is to find -----------------------------------------------------------------------------------------------------
if pack?(:extraction)
  vacuum = { requires: { pressure: { max: 0.1 } } }
  extraction_resource :space_ice, name: "Space ice", category: :volatile, item: "starport:space_ice", difficulty: 10, yield: [1, 3], **vacuum
  extraction_resource :platinum, name: "Platinum ore", category: :ore, rarity: :rare, item: "starport:platinum", difficulty: 45, yield: [1, 1], **vacuum
  extraction_resource :nickel_iron, name: "Nickel iron", category: :ore, item: "starport:nickel_iron", difficulty: 25, yield: [1, 3], **vacuum
  extraction_resource :ship_parts, name: "Ship parts", category: :scrap, item: "starport:ship_parts", difficulty: 30, yield: [1, 2], **vacuum
  extraction_resource :helium_three, name: "Helium-3", category: :gas, item: "starport:helium", difficulty: 40, yield: [1, 1], **vacuum
  extraction_activity :asteroid_mining, name: "Asteroid mining", command: :asteroidmine, verb: "mine", categories: %w[ore volatile gas], skill: :perception, seconds: 10, repeat: 10,
                                        costs: { stamina: 4 }, vehicle: true, message: "You set the drill against the rock.", help: "take ore and ice in space and on moons", **vacuum
  extraction_activity :space_salvage, name: "Space salvage", command: :spacesalvage, verb: "salvage", categories: %w[scrap], skill: :perception, seconds: 10, repeat: 10,
                                      costs: { stamina: 4 }, vehicle: true, message: "You look for parts that still work.", help: "take useful parts out of wrecks in space", **vacuum
  deposit_type :metal_asteroid, name: "a metal asteroid", kind: :nonrenewable, resources: { nickel_iron: 8, platinum: 1 }, capacity: 300
  deposit_type :ice_asteroid, name: "a ball of dirty ice", kind: :nonrenewable, resources: { space_ice: 1 }, capacity: 200
  deposit_type :derelict_parts, name: "the wreck's machinery", kind: :exhaustible, resources: { ship_parts: 1 }, capacity: 40, machines: false
  deposit_type :moon_soil, name: "a field of loose dust", kind: :renewable, resources: { helium_three: 1 }, capacity: 40, regen: { model: :interval, every: 1800, amount: 2 }
  deposit :starport_metal, type: :metal_asteroid, room: "starport:asteroids"
  deposit :starport_ice, type: :ice_asteroid, room: "starport:asteroid_core"
  deposit :starport_parts, type: :derelict_parts, room: "starport:derelict_engine"
  deposit :starport_dust, type: :moon_soil, room: "starport:crater"
end

if pack?(:construction)
  construction_zone :moon_grounds, name: "Moon Grounds", rooms: %w[starport:moon_pad starport:crater], public: true, wilderness: true, description: "Free ground on the moon."
  construction_zone :orbit_grounds, name: "Free Orbit", rooms: %w[starport:high_orbit], public: true, wilderness: true, description: "A free place in high orbit."
  sealed = { indoors: true, map_layer: "building", oxygen: 100, pressure: 1, temperature: 20, atmosphere: "normal" }
  construction_blueprint :moon_habitat, name: "Moon Habitat", category: :residential, order: 50, materials: { "starport:hull_plate" => 12 }, work: 14, durability: 300,
                                        site: { requires: { gravity: { max: 0.5 }, pressure: { max: 0.1 }, medium: "ground" } }, door: { name: "outer door" },
                                        rooms: [{ key: "lock", name: "A Habitat Airlock", attrs: sealed, exits: { north: "dome" }, flags: %w[airlock air_station],
                                                  description: "A small chamber. Dust lies on the floor in spite of the brushes." },
                                                { key: "dome", name: "A Moon Dome", attrs: sealed, flags: %w[bed], description: "A round room under a dome of thick glass." }],
                                        description: "A dome with air and warmth on the surface of a moon."
  construction_blueprint :orbital_module, name: "Orbital Module", category: :industrial, order: 51, materials: { "starport:hull_plate" => 20 }, work: 24, durability: 400,
                                          site: { requires: { environment: "orbit" } }, requires: { skill: "aerospace_engineering", min: 100 }, door: { name: "docking hatch" },
                                          rooms: [{ key: "dock", name: "A Docking Module", attrs: sealed.merge(gravity: 0), flags: %w[handholds airlock air_station landing_pad],
                                                    exits: { north: "lab" }, description: "Straps, handholds and a round hatch." },
                                                  { key: "lab", name: "An Orbital Laboratory", attrs: sealed.merge(gravity: 0), flags: %w[handholds],
                                                    description: "Four walls of cabinets. None of them is the floor." }],
                                          description: "The first module of a station of one's own."
end

if pack?(:companions)
  companion_template :survey_drone, name: "Survey drone", proto: "starport:survey_drone", category: :construct, behavior: :defensive, recovery: :rebuild, transferable: true,
                                    description: "A small robot that needs no air and flies in space."
  companion_acquisition :buy_survey_drone, name: "Buying a survey drone", method: :purchase, templates: %w[survey_drone], npcs: %w[starport:outfitter],
                                           **(pack?(:economy) ? { costs: { money: { crowns: 300 } } } : {})
end

# For those without a ship: up to the station and back.
transport_service :station_shuttle, name: "The Station Shuttle", kind: :shuttle, stops: %w[starport:concourse starport:station_hub], every: 90, boarding: 30, duration: 20, capacity: 16,
                                    movement: %w[foot walking], description: "Flies between the Starport and the station.", **(pack?(:economy) ? { fare: 10, currency: :crowns } : {})

include_file "help.rb"

STARPORT_FLEET = { "starport:shuttle" => "starport:pad", "starport:freighter" => "starport:pad", "starport:tug" => "starport:low_orbit" }.freeze
on :boot do |event|
  engine = event[:engine]
  vs = engine.vehicles
  next unless vs.enabled?

  STARPORT_FLEET.each do |proto, room|
    here = engine.world.room(room)
    next if here.nil? || engine.world.prototype(proto).nil? || vs.vehicles.any? { |v| v.proto_id == proto }

    vs.prepare(engine.world.spawn(proto, into: here))
  end
end
