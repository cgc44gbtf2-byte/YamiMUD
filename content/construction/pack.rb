# frozen_string_literal: true

# Player construction and base building (docs/CONSTRUCTION.md). This pack
# switches the construction system on with a small, genre-neutral
# demonstration in Fallow Reach (an area of this pack): a river landing,
# a commons and the lots around it, where players build
#
#   residential   a basic shelter that grows into a reinforced shelter and
#                 a fortified residence without being rebuilt; a cottage
#                 raised in six stages; a cellar and an upper floor added
#                 to either
#   commercial    a market stall (business premises, open to the public)
#                 that becomes a trading house
#   industrial    a workshop (a crafting station that needs power), a
#                 water wheel (which makes it), a storehouse, a kitchen
#                 garden that grows grain from seed, an infirmary
#   defensive     a palisade and a gate on the way to the verge, a watch
#                 tower with a watchman, a command post: for a faction,
#                 they are objectives of the warfare system
#   infrastructure  a footbridge over the river, and a public well on the
#                 commons that anyone may help to build
#
# Materials (timber, stone, iron fittings) lie at the Landing for the
# taking in this demonstration; a game sells, crafts or extracts its own.
#
# Nothing here is genre-specific: rename everything with configure_* or
# records in the Studio's Construction tab. With `property`, building on a
# property asks its owners and what is built belongs to it; with
# `territory`, the land's construction policy and permits apply; with
# `warfare`, a faction's defensive works can be besieged. Without this
# pack (or any construction definitions) the system stays dormant.

construction_policy tick: 10, key: "reach:key", keys: 4, max_structures_per_owner: 10, max_projects_per_character: 3,
                    work_seconds: 6, abandon_days: 30, claim_days: 7, project_idle_days: 14, recover_percent: 50

construction_category :residential, name: "Residential", order: 1, description: "Homes and shelters."
construction_category :commercial, name: "Commercial", order: 2, description: "Stalls, shops and trading houses."
construction_category :industrial, name: "Industrial", order: 3, description: "Workshops, stores and what feeds them."
construction_category :agricultural, name: "Agricultural", order: 4, description: "Gardens and farms."
construction_category :defensive, name: "Defensive", order: 5, military: true, description: "Walls, gates, towers and posts."
construction_category :infrastructure, name: "Infrastructure", order: 6, description: "Bridges, wells and what a settlement shares."

construction_utility :power, name: "Mill power", unit: "turns", description: "What a wheel gives and a workshop's machines use."

construction_worker :labourers, name: "Labourers", kind: :npc, rate: 6, wage: { amount: 3 }, max_per_project: 2, max_hours: 12,
                                description: "A gang of hired hands."
construction_worker :master_builder, name: "Master builder", kind: :contractor, rate: 15, wage: { amount: 10 }, max_hours: 8,
                                     description: "A contractor who brings a crew.", categories: %w[residential commercial industrial defensive]
construction_worker :tackle, name: "Block and tackle", kind: :equipment, rate: 4, item: "reach:tackle",
                             description: "Lifting gear that works as long as it is left at the site."

# -- where what may be built ----------------------------------------------------------------------
construction_zone :lots, name: "The Lots", rooms: %w[reach:north_lot reach:east_lot], wilderness: true, links: true,
                         categories: %w[residential agricultural infrastructure], max_structures: 12,
                         description: "Private plots for homes and gardens."
construction_zone :market, name: "Market Row", rooms: %w[reach:market_row], wilderness: true, categories: %w[commercial],
                           description: "Ground for trade."
construction_zone :works, name: "The Works", rooms: %w[reach:works], wilderness: true, categories: %w[industrial agricultural],
                          description: "Ground for workshops, stores and wheels."
construction_zone :defences, name: "The Palisade Line", rooms: %w[reach:palisade], wilderness: true, barriers: true,
                             categories: %w[defensive], description: "The settlement's edge."
construction_zone :verge, name: "The Wild Verge", rooms: %w[reach:wilds], barriers: true, categories: %w[defensive],
                          description: "Outside the line: nothing is built here, but the settlement's walls may close it off."
construction_zone :commons, name: "The Commons", rooms: %w[reach:commons], public: true, categories: %w[infrastructure],
                            description: "Shared ground: public works only."
construction_zone :far_side, name: "The Far Bank", rooms: %w[reach:far_bank], wilderness: true, links: true,
                             categories: %w[infrastructure residential], description: "Across the river."

# -- residential -----------------------------------------------------------------------------------
construction_blueprint :shelter, name: "Basic Shelter", category: :residential, order: 1,
                                 description: "Four posts, a roof and a door flap: somewhere dry.",
                                 materials: { "reach:timber" => 4 }, work: 3, tools: %w[tag:hammer], durability: 80, material: "timber",
                                 rooms: [{ key: "room", name: "A Shelter", attrs: { indoors: true },
                                           description: "A low roof of split timber over a floor of beaten earth." }],
                                 decay: { amount: 2, every: 24, weather: { storm: 3, rain: 1.5 } }, resistances: { fire: -50 },
                                 upgrades: %w[reinforced_shelter], recover: 60
construction_blueprint :reinforced_shelter, name: "Reinforced Shelter", category: :residential, order: 2,
                                            description: "Braced walls, a plank door and a sleeping loft.",
                                            materials: { "reach:timber" => 8, "reach:fittings" => 2 }, work: 6, tools: %w[tag:hammer],
                                            upgrade_stages: [{ id: :bracing, name: "Bracing", materials: { "reach:timber" => 4, "reach:fittings" => 2 }, work: 3,
                                                               tools: %w[tag:hammer] }],
                                            durability: 160, material: "braced timber", door: { name: "plank door" },
                                            rooms: [{ key: "room", name: "A Reinforced Shelter", attrs: { indoors: true }, exits: { up: "loft" },
                                                      description: "Braced timber walls and a plank door that shuts properly." },
                                                    { key: "loft", name: "A Sleeping Loft", attrs: { indoors: true }, flags: %w[bed], restricted: "tenant",
                                                      description: "A boarded loft under the roof, just high enough to sit up in." }],
                                            decay: { amount: 1, every: 24, weather: { storm: 2 } }, upgrades: %w[fortified_residence]
construction_blueprint :fortified_residence, name: "Fortified Residence", category: :residential, order: 3,
                                             description: "Stone to the eaves, shuttered windows and a door with a lock.",
                                             materials: { "reach:stone" => 12, "reach:timber" => 8, "reach:fittings" => 4 }, work: 12,
                                             upgrade_stages: [{ id: :stonework, name: "Stonework", materials: { "reach:stone" => 8 }, work: 5 },
                                                              { id: :ironwork, name: "Ironwork", materials: { "reach:fittings" => 2 }, cost: { amount: 20 }, seconds: 60 }],
                                             durability: 360, material: "stone", resistances: { fire: 40, weather: 50 },
                                             door: { name: "iron-bound door", locked: true },
                                             rooms: [{ key: "room", name: "A Fortified Hall", attrs: { indoors: true }, exits: { up: "loft" }, fixtures: %w[reach:hearth],
                                                       description: "Thick stone walls, a hearth and shutters barred from inside." },
                                                     { key: "loft", name: "A Bedchamber", attrs: { indoors: true }, flags: %w[bed], restricted: "tenant",
                                                       description: "A chamber under the roof beams, with a narrow window over the lots." }],
                                             maintenance: { amount: 2, every: 24, grace: 48, decay: 5 }
construction_blueprint :cottage, name: "Cottage", category: :residential, order: 4,
                                 description: "A three-room cottage, raised in stages.",
                                 stages: [{ id: :planning, name: "Planning", cost: { amount: 10 } },
                                          { id: :foundation, name: "Foundation", materials: { "reach:stone" => 6 }, work: 4 },
                                          { id: :framework, name: "Structural framework", materials: { "reach:timber" => 10 }, work: 6, tools: %w[tag:hammer] },
                                          { id: :exterior, name: "Exterior construction", materials: { "reach:timber" => 6, "reach:fittings" => 2 }, work: 4 },
                                          { id: :interior, name: "Interior construction", materials: { "reach:fittings" => 2 }, seconds: 120 },
                                          { id: :completion, name: "Completion", cost: { amount: 5 } }],
                                 durability: 240, material: "timber on stone", door: { name: "front door" },
                                 rooms: [{ key: "hall", name: "A Cottage Hall", attrs: { indoors: true }, exits: { north: "kitchen", up: "loft" },
                                           description: "A square room with a swept floor and pegs by the door." },
                                         { key: "kitchen", name: "A Cottage Kitchen", attrs: { indoors: true }, fixtures: %w[reach:hearth],
                                           description: "A lean-to kitchen with a hearth and a stone sink." },
                                         { key: "loft", name: "A Cottage Loft", attrs: { indoors: true }, flags: %w[bed], restricted: "tenant",
                                           description: "A boarded loft with a dormer window." }],
                                 entrance: "hall", max_rooms: 6,
                                 room_functions: { study: { name: "Study" }, pantry: { name: "Pantry" }, bedroom: { name: "Bedroom", flags: %w[bed] } }
construction_blueprint :cellar, name: "Cellar", category: :residential, kind: :expansion, order: 5, directions: %w[down],
                                description: "An underground room dug beneath a house.",
                                materials: { "reach:stone" => 4, "reach:timber" => 2 }, work: 5,
                                rooms: [{ key: "cellar", name: "A Cellar", attrs: { indoors: true }, flags: %w[dark],
                                          description: "A cool, stone-lined room under the floor." }],
                                expands: %w[shelter reinforced_shelter fortified_residence cottage trading_house]
construction_blueprint :upper_floor, name: "Upper Floor", category: :residential, kind: :expansion, order: 6, directions: %w[up],
                                     description: "Another floor, with a passage and a room off it.",
                                     materials: { "reach:timber" => 8, "reach:fittings" => 2 }, work: 6,
                                     rooms: [{ key: "passage", name: "An Upstairs Passage", attrs: { indoors: true }, exits: { east: "chamber" },
                                               description: "A narrow passage at the head of the stairs." },
                                             { key: "chamber", name: "An Upper Chamber", attrs: { indoors: true },
                                               description: "A square room with a window on two sides." }],
                                     expands: %w[cottage trading_house]

# -- commercial ------------------------------------------------------------------------------------
construction_blueprint :market_stall, name: "Market Stall", category: :commercial, order: 1,
                                      description: "A counter under an awning: business premises, open to all.",
                                      materials: { "reach:timber" => 3 }, work: 2, cost: { amount: 5 }, durability: 60,
                                      rooms: [{ key: "stall", name: "A Market Stall", description: "A plank counter under a striped awning." }],
                                      functions: { flags: %w[premises] }, access: { roles: { public: %w[enter use] } },
                                      tax: { amount: 1, every: 24, grace: 72 }, upgrades: %w[trading_house]
construction_blueprint :trading_house, name: "Trading House", category: :commercial, order: 2,
                                       description: "A shop with a store room behind, kept for those who work there.",
                                       materials: { "reach:timber" => 10, "reach:stone" => 4, "reach:fittings" => 3 }, work: 8, cost: { amount: 30 },
                                       upgrade_stages: [{ id: :walls, name: "Walls", materials: { "reach:timber" => 6, "reach:stone" => 4 }, work: 5 },
                                                        { id: :fitting, name: "Fitting out", materials: { "reach:fittings" => 3 }, cost: { amount: 20 } }],
                                       durability: 220, max_rooms: 6,
                                       rooms: [{ key: "stall", name: "A Trading House", attrs: { indoors: true }, exits: { north: "store" },
                                                 description: "A shop floor with a long counter and shelves to the ceiling." },
                                               { key: "store", name: "A Store Room", attrs: { indoors: true }, restricted: "employee",
                                                 description: "Shelves, bins and a ledger desk behind the shop." }],
                                       functions: { flags: %w[premises], storage: { capacity: 30 } },
                                       access: { roles: { public: %w[enter use] } }, tax: { amount: 3, every: 24, grace: 72 }

# -- industrial and agricultural ---------------------------------------------------------------
construction_blueprint :water_wheel, name: "Water Wheel", category: :industrial, kind: :fixture, order: 1,
                                     description: "An undershot wheel on the leat: it gives the yard its power.",
                                     materials: { "reach:timber" => 8, "reach:fittings" => 3 }, work: 6, durability: 150,
                                     utilities: { produces: { power: 6 }, stores: { power: 12 } },
                                     decay: { amount: 1, every: 24 }, ownership: { max_per_owner: 2 }
construction_blueprint :workshop, name: "Small Workshop", category: :industrial, order: 2,
                                  description: "A bench, a vice and a roof: a crafting station. Its lathe needs the wheel.",
                                  materials: { "reach:timber" => 6, "reach:fittings" => 2 }, work: 5, tools: %w[tag:hammer], durability: 140,
                                  rooms: [{ key: "shop", name: "A Small Workshop", attrs: { indoors: true }, fixtures: %w[reach:workbench],
                                            description: "Shavings on the floor, tools on the wall and a bench under the window." }],
                                  functions: { flags: %w[workshop], props: { station: { type: "workbench" } } },
                                  utilities: { consumes: { power: 2 } }, upgrades: %w[advanced_workshop]
construction_blueprint :advanced_workshop, name: "Advanced Workshop", category: :industrial, order: 3,
                                           description: "Two rooms, a forge-hearth and better tools.",
                                           materials: { "reach:timber" => 10, "reach:stone" => 6, "reach:fittings" => 5 }, work: 10,
                                           upgrade_stages: [{ id: :extension, name: "Extension", materials: { "reach:timber" => 4, "reach:stone" => 6, "reach:fittings" => 3 }, work: 6 }],
                                           durability: 260,
                                           rooms: [{ key: "shop", name: "An Advanced Workshop", attrs: { indoors: true }, exits: { east: "forge" },
                                                     description: "A long shop with a treadle lathe and benches down both walls." },
                                                   { key: "forge", name: "A Forge Room", attrs: { indoors: true }, fixtures: %w[reach:hearth],
                                                     description: "A stone room with a raised hearth and a quenching trough." }],
                                           functions: { flags: %w[workshop], props: { station: { type: "workbench", quality: "fine" } }, facility: { smithing: 2 } },
                                           utilities: { consumes: { power: 4 } }
construction_blueprint :storehouse, name: "Storehouse", category: :industrial, order: 4,
                                    description: "A dry, barred store for goods.",
                                    materials: { "reach:timber" => 8, "reach:stone" => 2 }, work: 5, durability: 180, door: { name: "store door" },
                                    rooms: [{ key: "store", name: "A Storehouse", attrs: { indoors: true }, description: "Racks and bins under a tight roof." }],
                                    functions: { storage: { capacity: 40 } }
construction_blueprint :infirmary, name: "Infirmary", category: :industrial, order: 5,
                                   description: "Cots and clean water: those who rest here mend.",
                                   materials: { "reach:timber" => 6, "reach:stone" => 2 }, work: 5, cost: { amount: 15 }, durability: 120,
                                   rooms: [{ key: "ward", name: "An Infirmary", attrs: { indoors: true }, description: "A quiet room of cots under clean linen." }],
                                   functions: { flags: %w[infirmary], healing: { amount: 3, every: 10 } }, access: { roles: { public: %w[enter use] } }
construction_blueprint :kitchen_garden, name: "Kitchen Garden", category: :agricultural, kind: :fixture, order: 1,
                                        description: "Dug beds behind a wattle fence: seed in, grain out.",
                                        materials: { "reach:timber" => 2 }, work: 2, durability: 40, site: { indoors: false },
                                        functions: { production: { item: "reach:grain", count: 2, every: 600, max: 8, inputs: { "reach:seed" => 1 } } }

# -- defensive ---------------------------------------------------------------------------------------
construction_blueprint :palisade, name: "Palisade", category: :defensive, kind: :barrier, order: 1,
                                  description: "A wall of sharpened stakes across a way. Only those it belongs to pass.",
                                  materials: { "reach:timber" => 8 }, work: 5, durability: 200, resistances: { fire: -25, siege: 20 },
                                  warfare: { kind: :wall, points: 1, value: 20 }, repair: { materials: { "reach:timber" => 1 } }
construction_blueprint :timber_gate, name: "Timber Gate", category: :defensive, kind: :barrier, order: 2,
                                     description: "A barred gate across a way.",
                                     materials: { "reach:timber" => 6, "reach:fittings" => 2 }, work: 4, durability: 150,
                                     door: { name: "gate", locked: true }, upgrades: %w[reinforced_gate],
                                     warfare: { kind: :gate, requires: %w[combat], value: 25, recover_seconds: 1800 },
                                     repair: { materials: { "reach:timber" => 1 } }
construction_blueprint :reinforced_gate, name: "Reinforced Gate", category: :defensive, kind: :barrier, order: 3,
                                         description: "The same gate, doubled and cross-braced.",
                                         materials: { "reach:timber" => 10, "reach:fittings" => 4 }, work: 8,
                                         upgrade_stages: [{ id: :bracing, name: "Bracing", materials: { "reach:timber" => 4, "reach:fittings" => 2 }, work: 4 }],
                                         durability: 300, door: { name: "gate", locked: true }, upgrades: %w[armored_gate],
                                         warfare: { kind: :gate, requires: %w[combat], value: 40, recover_seconds: 1800 },
                                         repair: { materials: { "reach:timber" => 1 } }
construction_blueprint :armored_gate, name: "Armored Gate", category: :defensive, kind: :barrier, order: 4,
                                      description: "Iron plate over oak: it takes an engine to break it.",
                                      materials: { "reach:timber" => 10, "reach:fittings" => 10 }, work: 12,
                                      upgrade_stages: [{ id: :plating, name: "Plating", materials: { "reach:fittings" => 6 }, work: 6, cost: { amount: 40 } }],
                                      durability: 600, resistances: { fire: 60, siege: 25 }, door: { name: "gate", locked: true },
                                      warfare: { kind: :gate, requires: %w[combat], value: 80, recover_seconds: 3600 },
                                      repair: { materials: { "reach:fittings" => 1 } }
construction_blueprint :watch_tower, name: "Watch Tower", category: :defensive, kind: :fixture, order: 5,
                                     description: "A timber tower with a platform, a horn and a watchman.",
                                     materials: { "reach:timber" => 10, "reach:fittings" => 2 }, work: 6, durability: 180,
                                     functions: { housing: { proto: "reach:watchman", count: 1, respawn_seconds: 600 }, facility: { lookout: 1 } },
                                     warfare: { kind: :fortification, points: 1, value: 30 }
construction_blueprint :command_post, name: "Command Post", category: :defensive, order: 6,
                                      description: "A faction's headquarters: a map table behind a guarded door.",
                                      materials: { "reach:timber" => 10, "reach:stone" => 6, "reach:fittings" => 3 }, work: 10, durability: 300,
                                      ownership: { owners: %w[faction] }, door: { name: "guarded door", locked: true },
                                      rooms: [{ key: "post", name: "A Command Post", attrs: { indoors: true }, description: "A map table, a strongbox and a rack of banners." }],
                                      functions: { headquarters: true }, warfare: { kind: :command_post, points: 3, value: 100, requires: %w[occupation] }

# -- infrastructure ----------------------------------------------------------------------------
construction_blueprint :footbridge, name: "Footbridge", category: :infrastructure, kind: :link, order: 1, size: 1,
                                    description: "Planks on trestles: a way over the water.",
                                    materials: { "reach:timber" => 6 }, work: 4, durability: 120, decay: { amount: 1, every: 24, weather: { storm: 4 } }
construction_blueprint :public_well, name: "Public Well", category: :infrastructure, kind: :fixture, order: 2,
                                     description: "A well for the commons, dug and paid for by whoever will help.",
                                     stages: [{ id: :digging, name: "Digging", work: 6 },
                                              { id: :lining, name: "Lining", materials: { "reach:stone" => 6 }, cost: { amount: 12 } }],
                                     durability: 200, ownership: { on: %w[public], owners: %w[gov faction org] }, fixtures: %w[reach:well_head],
                                     functions: { facility: { water: 1 } }
