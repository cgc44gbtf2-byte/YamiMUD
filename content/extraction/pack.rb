# frozen_string_literal: true

# Resource extraction and regeneration (docs/EXTRACTION.md). This pack
# switches the extraction system on with a small, genre-neutral set,
# demonstrated in The Wilds (an area of this pack): ore, stone, timber,
# fish, herbs, scrap and gems; mining, quarrying, logging, fishing,
# foraging, salvaging, replanting, surveying and prospecting; renewable,
# nonrenewable and exhaustible deposits with every regeneration model; a
# concealed gem pocket (a map shows it), a licensed quarry face with a
# fee, deforestation and muddy water from overwork; and a steam drill that
# works a vein by itself.
#
# It works with any other packs. With `equipment`, tools wear down, stacks
# and qualities are the equipment system's own (fine ore is fine for
# crafting); with `rpg` and `resources`, skill comes from statistics and
# effort costs Stamina. A game renames, removes or adds anything here
# (configure_extraction_resource, remove_deposit... or records in the
# Studio's Extraction tab) and sets its own extraction_policy. Without this
# pack, or with every definition removed, the system stays dormant.

extraction_policy overflow: :drop, downtime_regen: true, estimate_skill: :perception, degradation: 0.2

# -- what there is ------------------------------------------------------------------------
{ ore: "Ore", stone: "Stone", gem: "Gems", wood: "Timber", fish: "Fish", plant: "Plants", scrap: "Salvage" }.each_with_index do |(id, name), i|
  extraction_category id, name: name, order: i + 1
end

[[:poor, -1, :poor, 0.6], [:common, 0, :standard, 1.0], [:fine, 1, :fine, 1.5], [:superior, 2, :superior, 2.2],
 [:pristine, 3, :exceptional, 3.5]].each do |id, rank, gear, value|
  extraction_quality id, name: id.to_s.capitalize, rank: rank, gear: gear, value: value
end

extraction_resource :iron_ore, name: "Iron ore", category: :ore, rarity: :common, item: "wilds:iron_ore",
                               difficulty: 10, yield: [1, 3], purity: [40, 85], qualities: { poor: 2, common: 6, fine: 2 },
                               byproducts: [{ item: "wilds:slag", chance: 0.3 }],
                               rare: [{ resource: :gemstone, chance: 0.01, message: "Something glints in the rubble: a rough gem!" }],
                               hazards: [{ chance: 0.02, on: :any, message: "Loose rock tumbles down on you!", damage: { health: 8 } }],
                               processing: { refines_to: "wilds:scrap", note: "smelted at a forge" }
extraction_resource :copper_ore, name: "Copper ore", category: :ore, item: "wilds:copper_ore", difficulty: 20, yield: [1, 2],
                                 purity: [30, 80]
extraction_resource :granite, name: "Granite", category: :stone, item: "wilds:granite", difficulty: 5, yield: [1, 1]
extraction_resource :gemstone, name: "Rough gems", category: :gem, rarity: :rare, item: "wilds:rough_gem", difficulty: 40,
                               yield: [1, 1], qualities: { common: 4, fine: 3, superior: 2, pristine: 1 }
extraction_resource :oak, name: "Oak timber", category: :wood, item: "wilds:oak_log", difficulty: 5, yield: [1, 2]
extraction_resource :silverleaf, name: "Silverleaf", category: :plant, item: "wilds:silverleaf", yield: [1, 4],
                                 environment: { modifiers: { weather: { rain: 1.5 } } }
extraction_resource :trout, name: "River trout", category: :fish, item: "wilds:trout", difficulty: 15, yield: [1, 1],
                            environment: { modifiers: { weather: { rain: 1.3, storm: 0.5 }, seasons: { winter: 0.5 } } },
                            contamination: { chance: 0.0, item: "wilds:muddy_trout", conditions: { muddy: 0.6 } }
extraction_resource :scrap, name: "Scrap metal", category: :scrap, item: "wilds:scrap", yield: [1, 3],
                            byproducts: [{ item: "wilds:gear_part", chance: 0.15 }],
                            hazards: [{ chance: 0.03, message: "You cut your hand on a jagged edge.", damage: { health: 3 } }]

# -- how it is taken ------------------------------------------------------------------------
extraction_activity :mining, name: "Mining", command: :mine, verb: "mine", categories: %w[ore gem], tools: %w[pick],
                             skill: :strength, seconds: 6, repeat: 10, costs: { stamina: 6 }, wear: 1,
                             advance: { stat: :strength, amount: 0.05 }, vehicle: true,
                             message: "You set to work on $d with your pick.", room_message: "$n starts mining.",
                             help: "dig ore or gems out of a vein here"
extraction_activity :quarrying, name: "Quarrying", command: :quarry, verb: "quarry", categories: %w[stone], tools: %w[pick],
                                skill: :strength, seconds: 8, repeat: 10, costs: { stamina: 8 },
                                help: "cut stone out of a rock face here"
extraction_activity :logging, name: "Logging", command: :chop, verb: "chop", categories: %w[wood], tools: %w[axe],
                              skill: :strength, seconds: 8, repeat: 10, costs: { stamina: 8 }, mounted: true,
                              help: "cut down trees here for timber"
extraction_activity :fishing, name: "Fishing", command: :fish, verb: "fish", categories: %w[fish], tools: %w[rod], skill: :perception,
                              seconds: 10, repeat: 20, consumes: { "wilds:bait" => 1 }, wear: 0.5,
                              message: "You cast your line into the water.", help: "catch fish here"
extraction_activity :foraging, name: "Foraging", command: :gather, aliases: %w[harvest forage], verb: "gather",
                               categories: %w[plant], skill: :perception, seconds: 4, repeat: 10, costs: { stamina: 2 },
                               help: "pick plants here"
extraction_activity :salvaging, name: "Salvaging", command: :salvage, verb: "salvage", categories: %w[scrap], tools: %w[pry],
                                skill: :intelligence, seconds: 6, repeat: 10, costs: { stamina: 4 },
                                help: "take scrap apart here for metal and parts"
extraction_activity :replanting, name: "Replanting", command: :replant, aliases: %w[plant], verb: "replant", mode: :restore,
                                 tools: %w[shovel], seconds: 6, restores: [10, 20], consumes: { "wilds:sapling" => 1 },
                                 message: "You dig in a sapling.", help: "plant a sapling where trees were cut down"
extraction_activity :surveying, name: "Surveying", command: :survey, verb: "survey", mode: :survey, skill: :perception, seconds: 3,
                                help: "find out how much is left in the deposits here"
extraction_activity :prospecting, name: "Prospecting", command: :prospect, verb: "prospect", mode: :prospect, skill: :perception,
                                  seconds: 8, costs: { stamina: 3 }, help: "search for hidden deposits"

# -- deposit types --------------------------------------------------------------------------
deposit_type :iron_vein, name: "an iron vein", kind: :nonrenewable, resources: { iron_ore: 9, copper_ore: 1 }, capacity: 120,
                         quality: { poor: 2, common: 6, fine: 2 }, difficulty: 5, extractors: 3, low: 0.2,
                         description: "A rust-red seam of ore in the rock."
deposit_type :granite_face, name: "a granite face", kind: :renewable, resources: { granite: 1 }, capacity: 60,
                            regen: { model: :interval, every: 1800, amount: 5 }
deposit_type :gem_pocket, name: "a gem pocket", kind: :exhaustible, resources: { gemstone: 1 }, capacity: 8, visibility: :concealed,
                          discovery: { methods: %w[prospecting], tools: %w[detector], difficulty: 40,
                                       message: "Behind a crack in the rock you find a pocket of rough gems!" }
deposit_type :oak_grove, name: "an oak grove", kind: :renewable, resources: { oak: 1 }, capacity: 80, restorable: true,
                         regen: { model: :continuous, rate: 4, delay: 600, seasons: { winter: 0.25 } },
                         effects: [{ below: 0.3, condition: "deforested", intensity: 60, quality_decline: 1,
                                     message: "The grove is thinned to stumps; the woods feel bare." }],
                         description: "Old oaks, straight and broad."
deposit_type :herb_patch, name: "a patch of silverleaf", kind: :renewable, resources: { silverleaf: 1 }, capacity: 30,
                          regen: { model: :seasonal, rate: 10, seasons: { spring: 2, summer: 1.5, autumn: 0.5, winter: 0 } }
deposit_type :river_shoal, name: "the river shoals", kind: :renewable, resources: { trout: 1 }, capacity: 40, extractors: 4,
                           regen: { model: :percent, every: 900, percent: 10, weather: { rain: 1.5 } },
                           effects: [{ below: 0.2, condition: "muddy", intensity: 40, message: "The overfished shallows turn murky." }]
deposit_type :berry_brambles, name: "berry brambles", kind: :renewable, resources: { silverleaf: 1 }, capacity: 50,
                              regen: { model: :environmental, rate: 6, weather: { rain: 2, clear: 1, storm: 0 } }
deposit_type :wreck, name: "a wrecked cart", kind: :exhaustible, resources: { scrap: 1 }, capacity: 12, machines: false

# -- where ------------------------------------------------------------------------------------
deposit :quarry_vein, type: :iron_vein, room: "wilds:quarry", name: "the rust-red vein"
deposit :quarry_face, type: :granite_face, room: "wilds:quarry", name: "the licensed granite face",
                      access: { license: "wilds:licence" }, fee: { amount: 1, per: :unit }
deposit :gem_pocket, type: :gem_pocket, room: "wilds:quarry", name: "a hidden gem pocket"
deposit :oakwood, type: :oak_grove, room: "wilds:forest", name: "the oak grove"
deposit :silverleaf, type: :herb_patch, room: "wilds:forest", name: "the silverleaf patch"
deposit :shoals, type: :river_shoal, room: "wilds:riverbank", name: "the river shoals"
deposit :brambles, type: :berry_brambles, area: "wilds", name: "wild silverleaf",
                   description: "Silverleaf grows wild all over the wilds."

# -- machines ---------------------------------------------------------------------------------
extraction_machine :steam_drill, name: "Steam drill", items: %w[wilds:drill], activity: :mining, categories: %w[ore],
                                 rate: 12, storage: 60, fuel: { item: "wilds:coal", per_hour: 2, capacity: 10 },
                                 wear: 5, durability: 300, repair: { "wilds:scrap" => 3 }, skill: 20

help_topic :extraction, summary: "Mining, logging, fishing, foraging and other ways to take resources.", category: :crafting,
                        keywords: %w[extraction resources deposit mine mining chop logging fish fishing gather forage harvest
                                     salvage quarry replant survey prospect stop],
                        commands: [["deposits", "what you know of here and roughly how much (also 'resources here')"],
                                   ["deposits inspect <deposit>", "licence, fee and more"], ["mine [<deposit>] [x<times>]", "work one, with the right tool"],
                                   ["chop | quarry | fish | gather | salvage [<deposit>]", "the same, for other kinds"], ["survey", "judge how much is left"],
                                   ["prospect", "search for what is hidden"], ["replant [<deposit>]", "restore one that can be"], ["stop", "stop working"]],
                        examples: [["mine iron x5", "five turns at the iron vein"], ["survey", "is it worth it?"]],
                        text: <<~TEXT
  The world holds deposits: veins of ore, stands of trees, fish in a
  river, scrap in a wreck. Each turn costs effort; moving, fighting or
  'stop' ends it. What you take is real: a deposit holds only so much,
  everyone shares it, and some never grow back. Overworked land shows it.
  See also: help machines.
TEXT

help_topic :machines, summary: "Extraction machines: drills, pumps, harvesters.", category: :crafting,
                      keywords: %w[machine machines drill install refuel collect],
                      commands: [["machine install <machine> [on <deposit>]", "set it to work a deposit"], ["machine refuel <machine>", "give it fuel"],
                                 ["machine start | stop <machine>", "run it"], ["machine collect <machine>", "take what it gathered"],
                                 ["machine repair <machine>", "mend it"], ["machine status <machine>", "how it's doing"]],
                      examples: [["machine install drill", "by the deposit"], ["machine refuel drill", "then fuel it"], ["machine start drill", "and start it"]],
                      text: <<~TEXT
  A machine works a deposit for you while it has fuel, room to store what
  it takes and something to take. It wears down as it goes.
TEXT

# -- the commands of the activities above, on their help pages ---------------------------------------
help_details :command,
             mine: "You need a pick in your hand and a vein here. Use 'resources' to see what there is. The ore goes into your pack, so leave room for it. A better pick lasts longer. Use 'stop' to end early.",
             chop: "You need an axe and a place with trees. The timber goes into your pack and is heavy, so check how much you can carry. The trees grow back slowly. You can plant new ones with 'replant'.",
             quarry: "You need a pick and a rock face. Blocks of stone are heavy, so check how much you can carry before you start. Use 'resources' to see what there is here.",
             fish: "You need a fishing rod, bait and water with fish in it. What you catch depends on the place. If too many fish are caught in one place, you catch less until they come back.",
             gather: "You pick herbs and other wild plants. You do not need a tool. If a place is picked empty, the plants need time to grow back, so leave some or go somewhere else.",
             salvage: "You take wrecks and scrap apart to get metal and parts. You need a tool such as a crowbar. You may cut yourself on sharp metal while you work.",
             prospect: "You search the ground for hidden deposits. Those you find are listed under 'resources' from then on. High Perception helps you to find them.",
             survey: "You find out roughly how much is left in a deposit and how good it is, before you start working. The better your skill, the more exact the answer is. It does not use anything up.",
             replant: "You need a sapling and a shovel. Each sapling gives back a part of what was cut, but it takes time to grow. It keeps a forest from running out of trees."
