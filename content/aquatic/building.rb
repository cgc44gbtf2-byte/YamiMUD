# frozen_string_literal: true

# What can be built at and under the sea. A blueprint's `site: { requires: }`
# asks what the place is like when somebody plans it, `requires` what the
# builder can do; the rooms it makes have an environment of their own.
construction_zone :saltmere_front, name: "Saltmere Waterfront", rooms: %w[saltmere:quay saltmere:boatyard saltmere:heron_beach], public: true, wilderness: true,
                                   description: "The harbor office lets anyone build here who pays for it."
construction_zone :saltmere_waters, name: "Saltmere Waters", rooms: %w[saltmere:bay saltmere:lagoon saltmere:reef saltmere:bay_floor], wilderness: true,
                                    description: "Open water and the sea floor."

construction_blueprint :jetty, name: "Jetty", category: :infrastructure, kind: :fixture, order: 40, materials: { "saltmere:timber" => 6 }, work: 4, durability: 150,
                               site: { requires: { any: [{ medium: "water" }, { room_flag: "dock" }, { room_flag: "slipway" }] } }, description: "A wooden jetty where boats can tie up."
construction_blueprint :floating_house, name: "Floating House", category: :residential, order: 41, materials: { "saltmere:timber" => 14, "saltmere:plate" => 2 }, work: 10,
                                        site: { requires: { medium: "water", depth: { max: 60 } } }, durability: 180, door: { name: "cabin door" },
                                        rooms: [{ key: "deck", name: "A Floating Deck", attrs: { indoors: false, map_layer: "surface" }, exits: { south: "cabin" }, flags: %w[dock],
                                                  description: "Planks on barrels, moored at four corners." },
                                                { key: "cabin", name: "A Floating Cabin", attrs: { indoors: true, map_layer: "building" }, flags: %w[bed],
                                                  description: "A snug cabin that rocks with the waves." }],
                                        description: "A house on floats, moored in calm water."
construction_blueprint :underwater_dome, name: "Underwater Dome", category: :industrial, order: 42, materials: { "saltmere:plate" => 16 }, work: 20, durability: 400,
                                         site: { requires: { medium: "underwater", depth: { max: 120 } } }, requires: { skill: "marine_engineering", min: 100 }, door: { name: "airlock door" },
                                         rooms: [{ key: "lock", name: "A Dome Airlock", attrs: { indoors: true, map_layer: "building", oxygen: 100, pressure: 1, temperature: 16 },
                                                   exits: { north: "dome" }, flags: %w[airlock air_station], description: "Water drains through the grating under your feet." },
                                                 { key: "dome", name: "An Underwater Dome", attrs: { indoors: true, map_layer: "building", oxygen: 100, pressure: 1, temperature: 19 },
                                                   description: "Fish swim past above the glass." }],
                                         description: "A dome on the sea floor with air inside."
