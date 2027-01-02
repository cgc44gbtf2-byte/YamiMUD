# frozen_string_literal: true

# aquatic: water one can swim in, dive into, sail over and sink in.
#
# Add it to game.content_packs after "environments" and "vehicles". It works
# without "aviation" and "space". Its area Saltmere (world/saltmere.json) has a
# harbor, open water with currents, an island with a reef, a wreck, a trench and
# a research station on the sea floor. Leave the area out by removing the file.
depends_on "worldkit", "environments", "equipment", "combat", "vehicles"

# -- ground and water ---------------------------------------------------------------------------------
terrain(:shallows)     { name "Shallows";     symbol "~"; color "bcyan"; movement_cost 2; visibility 90 }
terrain(:river_water)  { name "River";        symbol "~"; color "bblue"; movement_cost 2; layer "water_surface" }
terrain(:lake_water)   { name "Lake";         symbol "~"; color "bblue"; movement_cost 2; layer "water_surface" }
terrain(:harbor_water) { name "Harbor water"; symbol "~"; color "blue";  movement_cost 2; layer "water_surface" }
terrain(:open_sea)     { name "Open sea";     symbol "~"; color "blue";  movement_cost 3; layer "water_surface" }
terrain(:marsh_water)  { name "Marsh";        symbol "&"; color "green"; movement_cost 3; layer "water_surface"; visibility 50 }
terrain(:midwater)     { name "Open water";   symbol ":"; color "blue";  movement_cost 2; layer "underwater"; visibility 70 }
terrain(:sea_floor)    { name "Sea floor";    symbol "."; color "cyan";  movement_cost 2; layer "underwater"; visibility 60 }
terrain(:reef)         { name "Reef";         symbol "%"; color "bmagenta"; movement_cost 2; layer "underwater"; cover 40; visibility 80 }
terrain(:kelp)         { name "Kelp forest";  symbol "|"; color "green"; movement_cost 3; layer "underwater"; cover 60; visibility 40 }
terrain(:trench)       { name "Trench";       symbol "V"; color "dim";   movement_cost 3; layer "underwater"; lighting(-90); visibility 20 }
terrain(:submerged_ruin) { name "Sunken ruin"; symbol "#"; color "dim";  movement_cost 3; layer "underwater"; lighting(-70); cover 50 }
%i[slipway dock pier].each { |f| room_flag f }

map_space :saltmere_sea, name: "Saltmere", scale: "a room is about 200 m", description: "The harbor of Saltmere, its bay and what lies under it.",
                         floors: { "0" => "Sea level", "-1" => "Below the surface", "-2" => "The sea floor", "-3" => "The trench" }

# -- proficiencies -----------------------------------------------------------------------------------------
{
  swimming: ["Swimming", "You swim faster and tire less.", { strength: 0.15, durability: 0.15, speed: 0.1 }, [:swim, 2]],
  diving: ["Diving", "You hold your breath longer and go deeper.", { durability: 0.25, perception: 0.1 }, [:dive, 3]],
  sailing: ["Sailing", "You handle a boat under sail.", { perception: 0.15, reflexes: 0.15 }, nil],
  seamanship: ["Seamanship", "You know how to work aboard a ship in any weather.", { durability: 0.15, perception: 0.1 }, nil],
  maritime_navigation: ["Maritime Navigation", "You find your way at sea.", { intelligence: 0.3, perception: 0.1 }, nil],
  submarine_operation: ["Submarine Operation", "You take a submarine down and up again safely.", { intelligence: 0.2, perception: 0.15 }, nil],
  marine_engineering: ["Marine Engineering", "You keep the engines and pumps of a ship going.", { intelligence: 0.3 }, nil],
  underwater_salvaging: ["Underwater Salvaging", "You bring up what others have lost to the sea.", { perception: 0.2, strength: 0.1 }, nil]
}.each_with_index do |(id, (name, text, scaling, way)), i|
  next if id == :sailing && pack?(:skills) # (that pack has it)

  rpg_skill id, name: name, category: :environment, description: text, order: 20 + i do
    scaling(**scaling)
    methods %w[trainer practice training book scroll quest achievement instructor exploration]
    if way
      auto true
      practice on: :custom, event: :environment_way, xp: way[1], when: { categories: [way[0].to_s] }
    end
    if id == :diving
      passive at: 50, name: "Deep breath", mods: [{ resource: :breath, op: :add, value: 40 }]
      passive at: 300, name: "Trained lungs", mods: [{ resource: :breath, op: :add, value: 80 }]
      passive at: 700, name: "Free diver", mods: [{ resource: :breath, op: :add, value: 150 }]
    end
  end
end

fee = ->(n) { pack?(:economy) ? { fee: { crowns: n } } : {} }
skill_trainer :swimming_school, name: "The Swimming School", npcs: %w[saltmere:swimming_teacher],
                                skills: { swimming: { max: 500, xp: 40, **fee.(5) }, diving: { max: 400, xp: 40, **fee.(10) }, underwater_salvaging: { max: 300, xp: 40, **fee.(15) } }
skill_trainer :harbor_office, name: "The harbor master", npcs: %w[saltmere:harbor_master],
                              skills: { sailing: { max: 400, xp: 40, **fee.(10) }, seamanship: { max: 500, xp: 40, **fee.(10) }, maritime_navigation: { max: 400, xp: 40, **fee.(15) },
                                        submarine_operation: { max: 400, xp: 40, **fee.(25) }, marine_engineering: { max: 400, xp: 40, **fee.(20) } }

# -- hulls (docs/ENVIRONMENTS.md#hulls) -----------------------------------------------------------------------
hull_profile :raft, name: "Raft", media: %w[water], engine: false, buoyancy: 40, draft: 0.2, max_waves: 1, leak: 0.5, sink_at: 95, sinks: :strand, order: 1
hull_profile :rowboat, name: "Rowboat", media: %w[water], engine: false, buoyancy: 40, draft: 0.4, max_waves: 1.5, leak: 2, breach_at: 40, sink_at: 80, anchor: true, order: 2
hull_profile :sailboat, name: "Sailing boat", media: %w[water], engine: false, sail: 1.2, buoyancy: 55, draft: 1.2, max_waves: 4, leak: 1.5, breach_at: 40,
                        sink_at: 75, anchor: true, order: 3
hull_profile :motorboat, name: "Motorboat", media: %w[water], buoyancy: 50, draft: 0.8, max_waves: 2.5, leak: 1.5, breach_at: 40, pumps: 1, sink_at: 75, anchor: true, order: 4
hull_profile :ship, name: "Ship", media: %w[water], buoyancy: 65, draft: 4, max_waves: 9, leak: 0.8, breach_at: 35, pumps: 1.2, list_at: 8, sink_at: 60, sinks: :wreck,
                    anchor: true, shielding: { radiation: 0.2 }, order: 5
hull_profile :warship, name: "Warship", media: %w[water], buoyancy: 60, draft: 5, max_waves: 10, leak: 0.7, breach_at: 30, pumps: 2, list_at: 8, sink_at: 65, sinks: :wreck,
                       anchor: true, shielding: { radiation: 0.4 }, order: 6
hull_profile :submarine, name: "Submarine", media: %w[water underwater], sealed: true, max_depth: 400, crush: 6, buoyancy: 50, ballast: 80, draft: 3, max_waves: 8,
                         leak: 1, breach_at: 35, pumps: 2, list_at: 10, sink_at: 70, sinks: :wreck, anchor: true, shielding: { radiation: 0.7 }, order: 7
hull_profile :bathyscaphe, name: "Deep-sea vessel", media: %w[water underwater], sealed: true, max_depth: 6000, crush: 10, buoyancy: 45, ballast: 90, draft: 3, max_waves: 5,
                           leak: 0.6, breach_at: 30, pumps: 1, sink_at: 80, sinks: :wreck, anchor: true, shielding: { radiation: 0.8 }, order: 8

life_support_system :submarine_air, name: "Submarine air system", resource: :oxygen, per_person: 0.02, power: { battery: 0.05 }, reserve: 300, restores: 4, loses: 0.25,
                                    env: { pressure: 1, oxygen: 100, temperature: 19 }, order: 1

# -- how vessels move --------------------------------------------------------------------------------------------
movement_mode :rowing, name: "Rowing", verb: "glides", medium: :water
movement_mode :sailing, name: "Sailing", verb: "sails", medium: :water
movement_mode :cruising, name: "Under engine", verb: "steams", medium: :water, indoors: true
movement_mode :submerged, name: "Submerged", verb: "glides", medium: :underwater, indoors: true

movement_profile(:rowboat)   { default :rowing;   mode :rowing, time: 5, accel: 1.0 }
movement_profile(:sailboat)  { default :sailing;  mode :sailing, time: 3, accel: 0.5 }
movement_profile(:motorboat) { default :cruising; mode :cruising, time: 1.2, cost: { fuel: 0.6 }, accel: 0.5 }
movement_profile(:ship)      { default :cruising; mode :cruising, time: 2.4, cost: { fuel: 1.2 }, accel: 0.25 }
movement_profile :submarine do
  default :cruising
  mode :cruising, time: 2.4, cost: { battery: 0.5 }, accel: 0.3
  mode :submerged, time: 3, cost: { battery: 1 }, accel: 0.3
end

power_system :marine_engine, name: "Marine engine", channels: %w[propulsion weapons sensors life_support], resource: :fuel, base: 4,
                             default: { propulsion: 50, weapons: 15, sensors: 15, life_support: 20 }
power_system :submarine_power, name: "Batteries", channels: %w[propulsion weapons sensors life_support], resource: :battery, base: 6,
                               default: { propulsion: 45, weapons: 15, sensors: 15, life_support: 25 }

stat_profile :boat, name: "Boat", progression: :upgrades, exclusive: true,
                    stats: { mobility: 25, structural_durability: 25, responsiveness: 20, max_speed: 35, acceleration: 25, maneuverability: 35, payload: 30, signature: 30 },
                    resources: { hull: { max: 120 }, fuel: { max: 80 } }
stat_profile :seagoing_ship, name: "Seagoing ship", progression: :upgrades, exclusive: true,
                             stats: { mobility: 15, structural_durability: 90, responsiveness: 10, sensor_performance: 40, max_speed: 40, acceleration: 10,
                                      maneuverability: 10, payload: 150, signature: 100, energy_efficiency: 30 },
                             resources: { hull: { max: 900 }, fuel: { max: 400 } }
stat_profile :submarine, name: "Submarine", progression: :upgrades, exclusive: true,
                         stats: { mobility: 20, structural_durability: 100, responsiveness: 15, sensor_performance: 60, max_speed: 35, acceleration: 15,
                                  maneuverability: 20, payload: 80, signature: 25, energy_efficiency: 40, reactor_output: 30 },
                         resources: { hull: { max: 700 }, battery: { max: 500 }, oxygen: { max: 200 } }

vehicle_category :boat, name: "Boat", nature: :mechanical, scale: :light_vehicle, controller: :required, noun: "boat", verbs: { board: "climb into" }, order: 20
vehicle_category :ship, name: "Ship", nature: :mechanical, scale: :capital, controller: :required, noun: "ship", verbs: { board: "board" }, order: 21
vehicle_category :submarine, name: "Submarine", nature: :mechanical, scale: :capital, controller: :required, noun: "submarine", verbs: { board: "board" }, order: 22

crew_role :captain, name: "Captain", capabilities: %w[control steer pilot navigate command sensors comms dock cargo], controls: true, order: 20
crew_role :helmsman, name: "Helmsman", capabilities: %w[control steer pilot navigate dock], controls: true, order: 21
crew_role :ship_engineer, name: "Chief engineer", capabilities: %w[engineer operate], order: 22
crew_role :deckhand, name: "Deckhand", capabilities: %w[cargo passenger], order: 23
crew_role :navigator, name: "Navigator", capabilities: %w[navigate sensors comms], order: 24
crew_role :communications_officer, name: "Communications officer", capabilities: %w[comms sensors], order: 25
crew_role :ships_doctor, name: "Ship's doctor", capabilities: %w[medical passenger], order: 26

vehicle_interior :freighter, name: "Freighter" do
  room :deck, name: "Main Deck", description: "Coils of rope, a winch, and the sea on both sides.", exits: { up: :bridge, down: :passage }, attrs: { indoors: false }
  room :bridge, name: "Bridge", description: "A wheel, a compass and wide windows over the deck.", exits: { down: :deck }
  room :passage, name: "Lower Passage", description: "A narrow passage with a watertight door at each end.", exits: { up: :deck, fore: :hold, aft: :engine_room, port: :cabin },
                 doors: { fore: { name: "watertight door", closed: false }, aft: { name: "watertight door", closed: false } }
  room :hold, name: "Cargo Hold", description: "Crates are lashed to the frames of the hull.", exits: { aft: :passage }, attrs: { size: :large }
  room :engine_room, name: "Engine Room", description: "The engine fills the room with noise and warmth.", exits: { fore: :passage }
  room :cabin, name: "Crew Cabin", description: "Four bunks and a small table.", exits: { starboard: :passage }
  hatch :deck
  station :captain, :bridge
  station :engineer, :engine_room
end
vehicle_interior :submarine, name: "Submarine" do
  room :airlock, name: "Airlock", description: "A narrow steel chamber. The outer hatch is above your head.", exits: { aft: :control }, flags: %w[airlock],
                 doors: { aft: { name: "inner door" } }
  room :control, name: "Control Room", description: "Depth gauges, valves and the periscope.", exits: { fore: :airlock, aft: :quarters, starboard: :torpedo_room },
                 doors: { aft: { name: "bulkhead", closed: false }, starboard: { name: "bulkhead", closed: false } }
  room :torpedo_room, name: "Torpedo Room", description: "Two tubes and the racks that feed them.", exits: { port: :control }
  room :quarters, name: "Crew Quarters", description: "Bunks in three tiers and a tiny galley.", exits: { fore: :control, aft: :engine_room },
                  doors: { aft: { name: "bulkhead", closed: false } }
  room :engine_room, name: "Engine Room", description: "Electric motors hum between banks of batteries.", exits: { fore: :quarters }
  hatch :airlock
  station :captain, :control
  station :gunner, :torpedo_room
  station :engineer, :engine_room
end

sensor_type :sonar, name: "Sonar", detects: %w[mechanical biological], medium: :water, range: 5, acquisition: 0.7, lock: 2, through_walls: true, countered_by: %w[ecm]
sensor_profile :ship_watch, sensors: { visual: { range: 3 }, sonar: { range: 4 } }
sensor_profile :submarine_suite, sensors: { visual: { range: 1 }, sonar: { range: 7 } }

damage_policy :watercraft do
  effect :engine, below: 30, mobility: 0.4, message: "The engine is failing."
  effect :hull, below: 20, state: :hull_breach
  effect :superstructure, below: 25, disable: %w[attack], message: "The weapons are out of action."
  occupants penetration: 0.02, impact: 0.05
  destroy eject: false, cargo: :drop, keep_interior: true
end
hit_anatomy :watercraft, name: "Watercraft" do
  part :hull, weight: 6, covers: %w[ship_system]
  part :engine, weight: 2, covers: %w[ship_engine vehicle_engine]
  part :superstructure, weight: 2, covers: %w[deck_gun torpedo_tube]
end
equip_slot :deck_gun, name: "Deck gun mount", part: :superstructure, hardpoint: true, size: :huge, channel: :weapons, order: 470
equip_slot :torpedo_tube, name: "Torpedo tube", part: :superstructure, hardpoint: true, size: :huge, channel: :weapons, order: 471
body_layout(:boat_hull) { name "Boat"; slot :vehicle_engine }
body_layout(:ship_hull) { name "Ship"; slot :ship_engine; slot :ship_system, 3; slot :deck_gun, 2 }
body_layout(:submarine_hull) { name "Submarine"; slot :ship_engine; slot :ship_system, 4; slot :torpedo_tube, 2 }

projectile_type :torpedo, noun: "torpedo", behavior: :homing, speed: 20, visibility: 40, sound: 80, tracking: { rooms: 4, seconds: 12, turns: 2 }
projectile_type :harpoon, noun: "harpoon", behavior: :direct, speed: 30, visibility: 60, sound: 25, recover: 0.7
weapon_class :torpedo_launcher, category: :weapon, hands: 1, damage: %w[explosive] do
  profile :launch, noun: "torpedo", damage: [120, 180], types: %w[explosive], range: [10, 3000], interval: 8, projectile: :torpedo, penetration: 15
end
weapon_class :naval_gun, category: :weapon, hands: 1, damage: %w[explosive] do
  profile :shoot, noun: "shell", damage: [70, 110], types: %w[explosive], range: [10, 3000], interval: 5, penetration: 15
end
weapon_class :harpoon_gun, category: :weapon, hands: 2, damage: %w[piercing] do
  profile :shoot, noun: "harpoon", damage: [9, 16], types: %w[piercing], range: [1, 30], interval: 3.5, projectile: :harpoon
end

# -- what the sea holds ------------------------------------------------------------------------------------------------
if pack?(:extraction)
  extraction_resource :reef_fish, name: "Reef fish", category: :fish, item: "saltmere:reef_fish", difficulty: 20, yield: [1, 2], requires: { medium: "underwater" }
  extraction_resource :pearl, name: "Pearls", category: :gem, rarity: :rare, item: "saltmere:pearl", difficulty: 45, yield: [1, 1], requires: { medium: "underwater" }
  extraction_resource :sea_kelp, name: "Kelp", category: :plant, item: "saltmere:kelp", difficulty: 5, yield: [1, 3], requires: { medium: "underwater" }
  extraction_resource :manganese, name: "Manganese nodules", category: :ore, item: "saltmere:manganese", difficulty: 35, yield: [1, 3], requires: { medium: "underwater" }
  extraction_resource :sunken_goods, name: "Sunken cargo", category: :scrap, item: "saltmere:sunken_goods", difficulty: 25, yield: [1, 2], requires: { medium: "underwater" }
  extraction_activity :spearfishing, name: "Spearfishing", command: :spearfish, verb: "spearfish", categories: %w[fish], skill: :perception, seconds: 8, repeat: 10,
                                     requires: { medium: "underwater" }, costs: { stamina: 4 }, message: "You wait for a fish to come close.", help: "catch fish under water"
  extraction_activity :pearl_diving, name: "Pearl diving", command: :pearldive, verb: "dive for", categories: %w[gem ore], skill: :perception, seconds: 10, repeat: 10,
                                     requires: { medium: "underwater" }, costs: { stamina: 5 }, vehicle: true, message: "You search the sea floor.",
                                     help: "take pearls and nodules from the sea floor"
  deposit_type :fish_school, name: "a school of reef fish", kind: :renewable, resources: { reef_fish: 1 }, capacity: 40, regen: { model: :continuous, rate: 6 }
  deposit_type :oyster_bed, name: "an oyster bed", kind: :renewable, resources: { pearl: 1 }, capacity: 6, regen: { model: :interval, every: 3600, amount: 1 }
  deposit_type :kelp_stand, name: "a stand of kelp", kind: :renewable, resources: { sea_kelp: 1 }, capacity: 60, regen: { model: :continuous, rate: 8 }
  deposit_type :nodule_field, name: "a field of nodules", kind: :nonrenewable, resources: { manganese: 1 }, capacity: 200
  deposit_type :ship_wreck, name: "the cargo of the wreck", kind: :exhaustible, resources: { sunken_goods: 1 }, capacity: 25, machines: false
  deposit :saltmere_fish, type: :fish_school, room: "saltmere:reef"
  deposit :saltmere_oysters, type: :oyster_bed, room: "saltmere:reef_wall"
  deposit :saltmere_kelp, type: :kelp_stand, room: "saltmere:bay_floor"
  deposit :saltmere_nodules, type: :nodule_field, room: "saltmere:trench"
  deposit :saltmere_cargo, type: :ship_wreck, room: "saltmere:wreck_hold"
end

include_file "building.rb" if pack?(:construction)
if pack?(:companions)
  companion_template :river_otter, name: "River otter", proto: "saltmere:otter", category: :beast, bond: :beast_bond, behavior: :defensive,
                                   recovery: :beast_rest, transferable: true, description: "A playful otter that swims and dives with you."
  companion_acquisition :tame_otter, name: "Taming a river otter", method: :tame, templates: %w[river_otter], targets: %w[saltmere:otter],
                                     bait: %w[saltmere:reef_fish], chance: 0.6, duration: 4, trust: { gain: 1, needed: 2 }, interrupt: %w[move combat damage],
                                     failure: { trust_loss: 1, message: "The otter slips under the water and comes up a little further away." }
end

# A ferry with a timetable: across the strait without swimming.
transport_service :heron_ferry, name: "The Heron Ferry", kind: :ferry, stops: %w[saltmere:quay saltmere:heron_beach], every: 60, boarding: 25, duration: 10, capacity: 12,
                                movement: %w[foot walking], description: "Crosses to Heron Island all day.", **(pack?(:economy) ? { fare: 3, currency: :crowns } : {})

include_file "help.rb"

# The harbor's boats: one of each, where nobody has one yet.
SALTMERE_FLEET = { "saltmere:raft" => "saltmere:basin", "saltmere:rowboat" => "saltmere:basin", "saltmere:sloop" => "saltmere:basin", "saltmere:launch" => "saltmere:basin",
                   "saltmere:freighter" => "saltmere:basin", "saltmere:submarine" => "saltmere:basin" }.freeze
on :boot do |event|
  engine = event[:engine]
  vs = engine.vehicles
  next unless vs.enabled?

  SALTMERE_FLEET.each do |proto, room|
    here = engine.world.room(room)
    next if here.nil? || engine.world.prototype(proto).nil? || vs.vehicles.any? { |v| v.proto_id == proto }

    vs.prepare(engine.world.spawn(proto, into: here))
  end
end
