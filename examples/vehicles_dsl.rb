# frozen_string_literal: true

# Mounts, vehicles and mechs (0.15.0): DSL examples for a content pack.
#
# Put these in your own pack (listed after "vehicles" in
# game.content_packs) to add to, change or remove the example definitions,
# or start from nothing: the engine defines no vehicle of its own. Ruby
# here is trusted pack code; builders change the same definitions as data
# (global records) in the Studio, never as code.

# -- a genre of its own: a fantasy setting ------------------------------------------------
vehicle_scale :giant, name: "Giant", rank: 3, size: 6, room_size: :large
vehicle_category :warbeast, name: "War beast", nature: :biological, scale: :giant, controller: :optional,
                            noun: "beast", verbs: { board: "climb onto" }
vehicle_category :golem, name: "Golem", nature: :supernatural, scale: :giant, controller: :required,
                         verbs: { board: "step into" }
vehicle_category :clockwork_horse, name: "Clockwork horse", nature: :hybrid, scale: :mount, controller: :optional

# A howdah on an elephant: one driver (the mahout) and archers.
crew_role :mahout, capabilities: %w[control steer ride], controls: true
crew_role :archer, capabilities: %w[gunner passenger]
movement_profile :elephant do
  default :walking
  mode :walking, time: 4, cost: { stamina: 2 }
  stats speed: 1.0 # the beast's own Speed; a rider's never counts
end
mount_behavior :war_elephant, temperament: :steady, tame: 0.6, foods: %w[hay fruit], hunger: :stamina,
                              trust: { feed: 2, start: 5 }, fear: { hit: 0.2 }, flee_at: 15, fights: true

# A golem driven by a rune-bound operator, powered by mana instead of fuel.
power_system :rune_core, channels: %w[propulsion weapons], resource: :energy, default: { propulsion: 50, weapons: 50 }
control_policy :golem do
  stats strength: { actuator_strength: 1.0 },
        reflexes: { responsiveness: 0.6, "controller.reflexes" => 0.4 } # the bond lets more of the operator through
end

# -- science fiction: a carrier, its fighters, a boarding action ------------------------------
vehicle_interior :carrier, name: "Carrier" do
  room :hangar, name: "Flight Deck", exits: { fore: :bridge, aft: :engines }, attrs: { size: :huge }
  room :bridge, name: "Bridge", exits: { aft: :hangar }
  room :engines, name: "Engine Room", exits: { fore: :hangar }
  hatch :hangar
  station :pilot, :bridge
  station :gunner, :bridge
  station :engineer, :engines
  bay :hangar, capacity: 12, max_scale: :starfighter
end
damage_policy :carrier do
  effect :hull, below: 50, state: :hull_breach, message: "Decks are depressurising!"
  effect :engines, below: 20, mobility: 0.1
  occupants decompression: 0.1, impact: 0.05
  destroy eject: true, cargo: :drop
end

# -- drones -----------------------------------------------------------------------------------
autonomy_profile :sentry, modes: %w[manual autonomous remote], orders: %w[guard patrol return],
                          aggression: 0.95, resource: :battery, return_at: 15, interval: 2

# -- construction: a blueprint in stages, one of them a crafting recipe ---------------------
vehicle_blueprint :ironclad_golem, chassis: "foundry:golem_frame", station: :forge do
  component :mech_right_arm, "foundry:stone_fist"
  stage "Carve the body", seconds: 120, materials: { "quarry:granite_block" => 12 }
  stage "Inscribe the runes", recipe: "rune_inscription" # a Gear crafting job: stations, tools, outcome
  stage "Awaken", seconds: 30
end

# -- policies: scale, occupants, movement -----------------------------------------------------
vehicle_policy scale: { down: 0.25, min_factor: 0.02, immune_ranks: 0 },   # no absolute immunity
               occupants: { cockpit: 0.2, impact: 0.15 },
               movement: { time: 2.5 },
               control: { linkdead: "autopilot" }                           # link-dead pilots hand over to autonomy

# -- changing or removing the example definitions ---------------------------------------------
configure_vehicle_category :mech, name: "Battle Frame"
configure_movement_profile :biped_mech, modes: { mech_walk: { time: 1.5, cost: { reactor_energy: 1.5 } } }
remove_vehicle_category :summoned_steed

# -- hooks (trusted Ruby) ------------------------------------------------------------------------
# A requirement kind of your own ("skill:piloting>=3" until a skills system answers it).
vehicle_requirement(:skill) do |actor, _vehicle, value, op, number, api|
  have = api.rpg.value(actor, value).to_f
  op == ">=" ? have >= number : true
end

# Storms slow every flying thing by half.
vehicle_formula(:move_time) do |seconds, vehicle, _exit, api|
  storm = api.weather(vehicle.room) == "storm"
  api.vehicles.current_mode(vehicle) == "flight" && storm ? seconds * 2 : seconds
end

# Mounts trust riders who wear the stable's colours.
vehicle_formula(:cooperation) do |chance, _mount, rider, _api|
  rider.items.any? { |i| i.flag?("stable_colours") } ? [chance + 0.1, 1.0].min : chance
end

# Every vehicle event is an engine event (vehicle_<name>): moved, boarded,
# left, destroyed, docked, powered, state_changed, refuelled, bought, ...
on_vehicle_event(:destroyed) do |e|
  e[:vehicle].room&.broadcast("Smoke and sparks pour from the wreck of #{e[:vehicle].name}.")
end
