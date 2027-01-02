# frozen_string_literal: true

# aviation: the air above, and what flies in it.
#
# Add it to game.content_packs after "environments" and "vehicles". It works
# without "aquatic" and "space". Its area Skyfield (world/skyfield.json) has an
# airfield with a hangar, two levels of flight corridors, a highland that is
# reached through the air, and a landing platform on a cliff. Leave the area
# out by removing the file.
depends_on "worldkit", "environments", "equipment", "combat", "vehicles"

# -- ground and air ------------------------------------------------------------------------------------
terrain(:tarmac)       { name "Tarmac"; symbol "="; color "white" }
terrain(:air_corridor) { name "Flight corridor"; symbol " "; color "bcyan"; layer "atmosphere" }
terrain(:cloud)        { name "Cloud"; symbol "%"; color "white"; layer "atmosphere"; visibility 25; cover 40 }
terrain(:high_air)     { name "Thin upper air"; symbol " "; color "bblue"; layer "atmosphere" }
terrain(:highland)     { name "Highland"; symbol "^"; color "green"; movement_cost 2 }
terrain(:sky_platform) { name "Platform"; symbol "+"; color "bwhite" }

map_space :skyfield_air, name: "Skyfield", scale: "a room is about 2 km", description: "The airfield, the corridors above it and the highland.",
                         floors: { "0" => "Ground", "1" => "Low corridor (800 m)", "2" => "High corridor (3,000 m)", "3" => "Upper air (9,000 m)" }

# -- proficiencies ---------------------------------------------------------------------------------------
{
  aviation: ["Aviation", "You understand flight: with wings, with gliders and with machines.", { reflexes: 0.2, perception: 0.15 }, { categories: %w[fly glide hover], xp: 3 }],
  atmospheric_piloting: ["Atmospheric Piloting", "You fly aircraft well, also in wind and bad weather.", { reflexes: 0.25, perception: 0.15 }, nil],
  aerospace_engineering: ["Aerospace Engineering", "You build and mend what flies.", { intelligence: 0.3 }, nil]
}.each_with_index do |(id, (name, text, scaling, way)), i|
  rpg_skill id, name: name, category: :environment, description: text, order: 40 + i do
    scaling(**scaling)
    methods %w[trainer practice training book scroll quest achievement instructor exploration]
    if way
      auto true
      practice on: :custom, event: :environment_way, xp: way[:xp], when: { categories: way[:categories] }
    end
  end
end
fee = ->(n) { pack?(:economy) ? { fee: { crowns: n } } : {} }
skill_trainer :flight_school, name: "The flight instructor", npcs: %w[skyfield:instructor],
                              skills: { aviation: { max: 500, xp: 40, **fee.(10) }, atmospheric_piloting: { max: 500, xp: 40, **fee.(20) },
                                        aerospace_engineering: { max: 300, xp: 40, **fee.(25) } }

# -- hulls (docs/ENVIRONMENTS.md#hulls) --------------------------------------------------------------------
# vertical: false needs a runway. min_speed: below that share of its speed it
# stalls. hovers: it needs no speed. glides: without power it comes down gently.
hull_profile :airplane, name: "Airplane", media: %w[air], vertical: false, min_speed: 35, max_altitude: 4500, max_wind: 80, glides: true, breach_at: 30, order: 20
hull_profile :high_flyer, name: "Pressurized airplane", media: %w[air], vertical: false, min_speed: 40, max_altitude: 12_000, max_wind: 110, glides: true, sealed: true,
                          breach_at: 30, order: 21
hull_profile :glider, name: "Glider", media: %w[air], engine: false, vertical: false, min_speed: 0, max_altitude: 4000, max_wind: 45, glides: true, order: 22
hull_profile :helicopter, name: "Helicopter", media: %w[air ground], hovers: true, max_altitude: 4000, max_wind: 60, breach_at: 30, order: 23
hull_profile :airship, name: "Airship", media: %w[air], hovers: true, max_altitude: 3500, max_wind: 50, glides: true, order: 24
hull_profile :flying_drone, name: "Drone", media: %w[air ground], hovers: true, max_altitude: 1500, max_wind: 35, order: 25

life_support_system :cabin_pressure, name: "Cabin pressure", power: { fuel: 0.005 }, reserve: 240, restores: 5, loses: 0.05,
                                     env: { pressure: 0.85, oxygen: 100, temperature: 20 }, order: 20

# -- how aircraft move ---------------------------------------------------------------------------------------
movement_mode :taxiing, name: "Taxiing", verb: "rolls", medium: :ground, indoors: true, terrains: %w[runway hangar tarmac sky_platform]
movement_mode :powered_flight, name: "Under power", verb: "flies", medium: :air, deny: %w[cave dungeon corridor building], weather: { storm: false }
movement_mode :soaring, name: "Soaring", verb: "soars", medium: :air, deny: %w[cave dungeon corridor building], weather: { storm: false, rain: false }
movement_mode :rotor_flight, name: "Rotor flight", verb: "flies", medium: :air, indoors: false, deny: %w[cave dungeon corridor building], weather: { storm: false }

movement_profile :airplane do
  default :taxiing
  mode :taxiing, time: 3, cost: { fuel: 0.2 }
  mode :powered_flight, time: 1.0, cost: { fuel: 0.8 }, accel: 0.5
end
movement_profile :glider do
  default :taxiing
  mode :taxiing, time: 6
  mode :soaring, time: 2.5, accel: 0.5
end
movement_profile :helicopter do
  default :rotor_flight
  mode :rotor_flight, time: 1.6, cost: { fuel: 1.2 }, accel: 0.6
end
movement_profile :airship do
  default :powered_flight
  mode :powered_flight, time: 4, cost: { fuel: 0.4 }, accel: 0.2
end

power_system :aero_engine, name: "Aircraft engine", channels: %w[propulsion weapons sensors life_support], resource: :fuel, base: 2,
                           default: { propulsion: 55, weapons: 15, sensors: 15, life_support: 15 }

stat_profile :aircraft, name: "Aircraft", progression: :upgrades, exclusive: true,
                        stats: { mobility: 45, structural_durability: 25, responsiveness: 35, sensor_performance: 35, max_speed: 100, acceleration: 50,
                                 maneuverability: 45, payload: 40, signature: 50, energy_efficiency: 30 },
                        resources: { hull: { max: 160 }, fuel: { max: 120 } }
stat_profile :airship, name: "Airship", progression: :upgrades, exclusive: true,
                       stats: { mobility: 15, structural_durability: 40, responsiveness: 10, sensor_performance: 40, max_speed: 30, acceleration: 10,
                                maneuverability: 10, payload: 120, signature: 120, energy_efficiency: 60 },
                       resources: { hull: { max: 400 }, fuel: { max: 300 } }

vehicle_category :aircraft, name: "Aircraft", nature: :mechanical, scale: :heavy_vehicle, controller: :required, noun: "aircraft", verbs: { board: "climb into" }, order: 30
vehicle_category :airship, name: "Airship", nature: :mechanical, scale: :capital, controller: :required, noun: "airship", verbs: { board: "board" }, order: 31

crew_role :aviator, name: "Aviator", capabilities: %w[control steer pilot navigate sensors gunner dock eject], controls: true, order: 30
crew_role :copilot, name: "Copilot", capabilities: %w[control steer pilot navigate sensors comms engineer], controls: true, order: 31
crew_role :airship_captain, name: "Airship captain", capabilities: %w[control steer pilot navigate command comms dock cargo], controls: true, order: 32
crew_role :flight_engineer, name: "Flight engineer", capabilities: %w[engineer operate], order: 33

vehicle_interior :airship, name: "Airship" do
  room :gangway, name: "Gangway", description: "A light bridge with ropes for rails. Wind hums in the wires.", exits: { fore: :gondola }
  room :gondola, name: "Gondola", description: "Large windows, wicker chairs and a brass compass.", exits: { aft: :gangway, down: :hold, up: :engine_deck }
  room :engine_deck, name: "Engine Deck", description: "Two engines tick quietly under the great envelope.", exits: { down: :gondola }
  room :hold, name: "Cargo Hold", description: "Mail bags and crates, tied down with care.", exits: { up: :gondola }
  hatch :gangway
  station :captain, :gondola
  station :engineer, :engine_deck
end

sensor_type :weather_radar, name: "Weather radar", detects: %w[mechanical], medium: :air, range: 6, acquisition: 0.6, lock: 2, countered_by: %w[ecm]
sensor_profile :aircraft, sensors: { visual: { range: 3 }, weather_radar: { range: 6 } }

damage_policy :aircraft do
  effect :engine, below: 30, mobility: 0.4, message: "The engine coughs and loses power."
  effect :engine, below: 5, disable: %w[move], message: "The engine has stopped!"
  effect :hull, below: 20, state: :hull_breach
  occupants penetration: 0.05, impact: 0.15, impact_at: 0.25
  destroy eject: true, cargo: :drop
end
hit_anatomy :aircraft, name: "Aircraft" do
  part :hull, weight: 5, covers: %w[ship_system]
  part :engine, weight: 2, covers: %w[vehicle_engine ship_engine]
  part :wings, weight: 3, covers: %w[fighter_gun]
end
body_layout(:aircraft_frame) { name "Aircraft"; slot :vehicle_engine; slot :fighter_gun, 2; slot :ship_system }
body_layout(:airship_frame) { name "Airship"; slot :ship_engine, 2; slot :ship_system, 2 }

# -- what the air holds -----------------------------------------------------------------------------------------
if pack?(:extraction)
  extraction_resource :cloud_water, name: "Cloud water", category: :liquid, item: "skyfield:cloud_water", difficulty: 5, yield: [1, 3], requires: { medium: "air" }
  extraction_resource :light_gas, name: "Light gas", category: :gas, item: "skyfield:light_gas", difficulty: 30, yield: [1, 2], requires: { medium: "air" }
  extraction_activity :cloud_harvest, name: "Cloud harvest", command: :skim, verb: "skim", categories: %w[liquid gas], skill: :perception, seconds: 8, repeat: 10,
                                      requires: { medium: "air" }, costs: { stamina: 2 }, vehicle: true, message: "You hold the net into the cloud.",
                                      help: "collect water and gas from clouds"
  deposit_type :cloud_bank, name: "a bank of heavy cloud", kind: :renewable, resources: { cloud_water: 4, light_gas: 1 }, capacity: 80, regen: { model: :continuous, rate: 20 }
  deposit :skyfield_clouds, type: :cloud_bank, room: "skyfield:clouds"
end

if pack?(:construction)
  construction_zone :skyfield_grounds, name: "Skyfield Grounds", rooms: %w[skyfield:apron skyfield:meadow skyfield:highland skyfield:cliff], public: true, wilderness: true,
                                       description: "Open ground around the airfield and on the highland."
  construction_blueprint :field_hangar, name: "Field Hangar", category: :industrial, order: 45, materials: { "skyfield:strut" => 12 }, work: 10, durability: 240,
                                        requires: { any: [{ room_flag: "runway" }, { terrain: "tarmac" }, { terrain: "highland" }] }, door: { name: "sliding door" },
                                        rooms: [{ key: "hangar", name: "A Field Hangar", attrs: { indoors: true, size: "huge", terrain: "hangar" }, flags: %w[hangar garage repair],
                                                  description: "A wide hall of struts and canvas." }], description: "A hangar for one or two aircraft."
  construction_blueprint :landing_platform, name: "Landing Platform", category: :infrastructure, kind: :fixture, order: 46, materials: { "skyfield:strut" => 8 }, work: 6,
                                            durability: 200, requires: { medium: "ground" }, description: "A flat platform with lights, where aircraft that rise straight up can land."
end

if pack?(:companions)
  companion_template :field_hawk, name: "Field hawk", proto: "skyfield:hawk", category: :beast, bond: :beast_bond, behavior: :defensive, recovery: :beast_rest,
                                  transferable: true, description: "A hawk that flies ahead of you."
  companion_acquisition :tame_hawk, name: "Taming a hawk", method: :tame, templates: %w[field_hawk], targets: %w[skyfield:hawk], bait: %w[skyfield:dried_meat], chance: 0.5,
                                    duration: 5, trust: { gain: 1, needed: 3 }, interrupt: %w[move combat damage],
                                    failure: { trust_loss: 1, message: "The hawk beats its wings and turns away." }
end

# The mail airship: to the highland without an aircraft of one's own.
transport_service :mail_airship, name: "The Mail Airship", kind: :airship, stops: %w[skyfield:apron skyfield:highland], every: 90, boarding: 30, duration: 15, capacity: 16,
                                 movement: %w[foot walking], description: "Flies between the airfield and the highland.", **(pack?(:economy) ? { fare: 5, currency: :crowns } : {})

include_file "help.rb"

SKYFIELD_FLEET = { "skyfield:trainer" => "skyfield:hangar", "skyfield:glider" => "skyfield:hangar", "skyfield:helicopter" => "skyfield:hangar",
                   "skyfield:courier" => "skyfield:hangar", "skyfield:airship" => "skyfield:apron" }.freeze
on :boot do |event|
  engine = event[:engine]
  vs = engine.vehicles
  next unless vs.enabled?

  SKYFIELD_FLEET.each do |proto, room|
    here = engine.world.room(room)
    next if here.nil? || engine.world.prototype(proto).nil? || vs.vehicles.any? { |v| v.proto_id == proto }

    vs.prepare(engine.world.spawn(proto, into: here))
  end
end
