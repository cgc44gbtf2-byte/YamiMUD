# frozen_string_literal: true

# Vehicles and mechs (data/vehicles.yml; docs/VEHICLES.md): two more
# categories (hovercraft, aircraft), the desert terrains added to the
# bundled movement modes, the movement profiles of each kind of machine,
# and control policies under which a pilot's proficiency matters, a little,
# through the engine's own "controller." weights: never the pilot's
# strength or durability.

vehicle_category :hovercraft, name: "Hovercraft", nature: :mechanical, scale: :light_vehicle, controller: :required,
                              verbs: { board: "climb aboard" }, order: 20
vehicle_category :aircraft, name: "Aircraft", nature: :mechanical, scale: :light_vehicle, controller: :required,
                            verbs: { board: "climb into" }, order: 21

AD_TERRAINS = %w[dunes salt_flat badlands canyon ruins aether_field].freeze
# Capital terrains every machine may enter (hangars, streets, plazas).
AD_CITY = %w[road street plaza hangar default].freeze

configure_movement_mode :offroad, terrains: %w[plains clearing hills road street plaza beach desert forest runway hangar default] + AD_TERRAINS
configure_movement_mode :tracked, terrains: %w[plains clearing hills road street plaza beach desert forest swamp runway hangar default] + AD_TERRAINS
configure_movement_mode :mech_walk, terrains: %w[plains clearing hills road street plaza beach desert forest mountain swamp stream runway hangar
                                                 building default] + AD_TERRAINS
movement_mode :ad_skim, name: "Skimming", verb: "skims", medium: :ground, indoors: false, terrains: AD_CITY + AD_TERRAINS - %w[canyon ruins]
movement_mode :ad_flight, name: "Flying", verb: "flies", medium: :air, deny: %w[cave dungeon corridor building stairs ruins],
                          weather: { sandstorm: false, aetherstorm: false, storm: false }

# (1.0.9) the tunnel crawler follows the old tramways into the caverns
movement_mode :ad_tunnel, name: "Tunnelling", verb: "grinds", medium: :ground, terrains: AD_CITY + AD_TERRAINS + %w[cave]

movement_profile :ad_tunneler do
  default :ad_tunnel
  mode :ad_tunnel, time: 1.6, cost: { fuel: 1.0 }, accel: 0.3
end

movement_profile :ad_sandbike do
  default :offroad
  mode :offroad, time: 0.7, cost: { fuel: 0.5 }, accel: 0.6
end
movement_profile :ad_transport do
  default :offroad
  mode :offroad, time: 1.4, cost: { fuel: 1.2 }, accel: 0.3
end
movement_profile :ad_crawler do
  default :tracked
  mode :tracked, time: 2.4, cost: { fuel: 2 }, accel: 0.25
end
movement_profile :ad_hover do
  default :ad_skim
  mode :ad_skim, time: 0.6, cost: { fuel: 0.8 }, accel: 0.6
end
movement_profile :ad_glider do
  default :ad_flight
  mode :ad_flight, time: 0.4, cost: { fuel: 0.6 }, accel: 0.7
  mode :offroad, time: 2.0, cost: { fuel: 0.3 }, accel: 0.2
end
movement_profile :ad_mech do
  default :mech_walk
  mode :mech_walk, time: 1.8, cost: { reactor_energy: 2 }, accel: 0.5
end

# Pilot skill: a share of the pilot's reflexes and a small weight of their
# proficiency (skills are statistics) in the machine's reactions, and in
# how economically it is driven. The machine's own statistics stay its own.
control_policy :ad_vehicle do
  stats strength: { actuator_strength: 1.0 },
        speed: { mobility: 1.0 },
        durability: { structural_durability: 1.0 },
        reflexes: { responsiveness: 0.7, "controller.reflexes" => 0.2, "controller.driving" => 0.01 },
        perception: { sensor_performance: 1.0 },
        energy_control: { energy_efficiency: 1.0 },
        ability_output: { reactor_output: 1.0 },
        intelligence: { processing_power: 1.0 }
  movement "controller.reflexes" => 0.002, "controller.driving" => 0.0002
end
control_policy :ad_mech do
  stats strength: { actuator_strength: 1.0 },
        speed: { mobility: 1.0 },
        durability: { structural_durability: 1.0 },
        reflexes: { responsiveness: 0.7, "controller.reflexes" => 0.2, "controller.mech_piloting" => 0.01 },
        perception: { sensor_performance: 0.9, "controller.perception" => 0.1 },
        energy_control: { energy_efficiency: 1.0 },
        ability_output: { reactor_output: 1.0 },
        intelligence: { processing_power: 1.0 }
  movement "controller.reflexes" => 0.002, "controller.mech_piloting" => 0.0002
end

# Garages, hangars and fuel stations are room flags in data/world.yml
# (garage, hangar, fuel_station, charging_station; fuel_price per room).
