# frozen_string_literal: true

# Resource extraction (docs/EXTRACTION.md): the ten resources of the waste,
# the deposits that hold them, how they regenerate, and condensing water.
# Deposits are shared and finite; some grow back (crystal, fibre, water),
# some never do (iron seams), some must be found first (ancient caches).
# Practice: mining, salvaging and prospecting train their proficiencies
# (data/proficiencies.yml), and the activities lean on those skills.

extraction_category :crystal, name: "Crystal", order: 20
extraction_category :fibre, name: "Fibre", order: 21
extraction_category :relic, name: "Relics", order: 22
extraction_category :water, name: "Water", order: 23

AD_RES = {
  aetherite: { name: "Aetherite", category: :crystal, item: "aetherite_shard", difficulty: 30, yield: [1, 2], rarity: :rare,
               hazards: [{ chance: 0.05, message: "A crystal shatters and sprays you with glittering dust!", damage: { health: 6 } }] },
  ore_iron: { name: "Iron ore", category: :ore, item: "iron_ore", difficulty: 10, yield: [1, 3] },
  ore_copper: { name: "Copper", category: :ore, item: "copper_ore", difficulty: 15, yield: [1, 2] },
  silicon: { name: "Silicon", category: :crystal, item: "silicon_crystal", difficulty: 15, yield: [1, 2] },
  carbon_composites: { name: "Carbon composites", category: :fibre, item: "carbon_composite", difficulty: 15, yield: [1, 2] },
  biological_materials: { name: "Biological materials", category: :plant, item: "biomatter", difficulty: 5, yield: [1, 3] },
  alloy_scrap: { name: "Alloy scrap", category: :scrap, item: "alloy_scrap", difficulty: 5, yield: [1, 3],
                 byproducts: [{ item: "ad_catalog:electronic_component", chance: 0.15 }],
                 hazards: [{ chance: 0.03, message: "A jagged edge opens your palm.", damage: { health: 3 } }] },
  electronic_components: { name: "Electronic components", category: :scrap, item: "electronic_component", difficulty: 20, yield: [1, 1] },
  ancient_fragments: { name: "Ancient tech fragments", category: :relic, item: "ancient_fragment", difficulty: 35, yield: [1, 1], rarity: :rare },
  water: { name: "Water", category: :water, item: "condensed_water", difficulty: 5, yield: [1, 2] }
}.freeze

AD_RES.each do |id, r|
  extraction_resource id, name: r[:name], category: r[:category], item: "ad_catalog:#{r[:item]}", difficulty: r[:difficulty],
                          yield: r[:yield], rarity: r[:rarity] || :common, qualities: { poor: 2, common: 6, fine: 2 },
                          **r.slice(:byproducts, :hazards)
end

# The bundled activities work these categories too, leaning on the
# proficiencies; condensing is this setting's own.
configure_extraction_activity :mining, categories: %w[ore gem crystal], skill: :mining
configure_extraction_activity :salvaging, categories: %w[scrap relic], skill: :salvaging
configure_extraction_activity :foraging, categories: %w[plant fibre], skill: :survival
configure_extraction_activity :prospecting, skill: :prospecting
configure_extraction_activity :surveying, skill: :prospecting
extraction_activity :condensing, name: "Condensing", command: :condense, verb: "condense", categories: %w[water], tools: %w[condenser],
                                 skill: :survival, seconds: 10, repeat: 6, costs: { stamina: 1 },
                                 message: "You set up the condenser and wait for the cold to bead on its vanes.",
                                 help: "condense [x<times>] with a field condenser, where the air or rock holds water"

# -- deposit kinds ------------------------------------------------------------------------------------------
deposit_type :ad_crystal_fissure, name: "an Aetherite fissure", kind: :renewable, resources: { aetherite: 1 }, capacity: 40, extractors: 4,
                                  regen: { model: :continuous, rate: 2, delay: 600 }, difficulty: 10,
                                  description: "Blue crystal lines a crack in the ground, humming faintly."
deposit_type :ad_iron_seam, name: "an iron seam", kind: :nonrenewable, resources: { ore_iron: 9, ore_copper: 1 }, capacity: 300, extractors: 5,
                            description: "A rust-red seam in the quarry wall."
deposit_type :ad_copper_crust, name: "a copper crust", kind: :renewable, resources: { ore_copper: 1 }, capacity: 60,
                               regen: { model: :interval, every: 1800, amount: 10 }, description: "Green crust weeping from the rock."
deposit_type :ad_salt_crystals, name: "silicon salt crystals", kind: :renewable, resources: { silicon: 1 }, capacity: 80,
                                regen: { model: :continuous, rate: 3, delay: 300 }
deposit_type :ad_wreck_field, name: "a field of wrecks", kind: :renewable, resources: { alloy_scrap: 6, electronic_components: 1 }, capacity: 120,
                              regen: { model: :interval, every: 3600, amount: 20 }, extractors: 6,
                              description: "Wrecked machines half-buried in sand; the wind uncovers more every storm."
deposit_type :ad_carbon_stand, name: "a stand of carbon stalks", kind: :renewable, resources: { carbon_composites: 1 }, capacity: 70,
                               restorable: true, regen: { model: :continuous, rate: 3, delay: 600 }
deposit_type :ad_biolume_growth, name: "biolume growth", kind: :renewable, resources: { biological_materials: 1 }, capacity: 80,
                                 regen: { model: :environmental, rate: 5, weather: { aetherstorm: 2, clear: 1, sandstorm: 0.5 } }
deposit_type :ad_ancient_cache, name: "an ancient cache", kind: :exhaustible, resources: { ancient_fragments: 1 }, capacity: 6,
                                visibility: :concealed,
                                discovery: { methods: %w[prospecting], tools: %w[detector], difficulty: 40,
                                             message: "Your scanner crackles: behind a false wall lies a cache of the old world's machines!" }
deposit_type :ad_night_air, name: "cold night air", kind: :renewable, resources: { water: 1 }, capacity: 30, extractors: 8,
                            regen: { model: :continuous, rate: 6, delay: 120 }

# -- the deposits of the waste ----------------------------------------------------------------------------------
deposit :ad_fissures, type: :ad_crystal_fissure, room: "ad_fields:aetherite_fissures", name: "the glowing fissures"
deposit :ad_shardfall, type: :ad_crystal_fissure, room: "ad_contested:shardfall_plateau", name: "the fallen sky-shard"
deposit :ad_quarry, type: :ad_iron_seam, room: "ad_fields:iron_teeth_quarry", name: "the iron teeth"
deposit :ad_seep, type: :ad_copper_crust, room: "ad_fields:copper_seep", name: "the copper crust"
deposit :ad_pans, type: :ad_salt_crystals, room: "ad_fields:silicon_salt_pans", name: "the salt crystals"
deposit :ad_graveyard, type: :ad_wreck_field, room: "ad_fields:scrappers_graveyard", name: "the scrappers' graveyard"
deposit :ad_caravan_wrecks, type: :ad_wreck_field, room: "ad_wastes:caravan_way", name: "the wrecked transports"
deposit :ad_thicket, type: :ad_carbon_stand, room: "ad_fields:carbon_thicket", name: "the carbon stalks"
deposit :ad_sinks, type: :ad_biolume_growth, room: "ad_fields:biolume_sinks", name: "the biolume growth"
deposit :ad_oasis_growth, type: :ad_biolume_growth, room: "ad_wastes:mirage_oasis", name: "the oasis growth"
deposit :ad_spindle_cache, type: :ad_ancient_cache, room: "ad_ruins:archive_spindle", name: "a cache behind the shelves"
deposit :ad_engines_cache, type: :ad_ancient_cache, room: "ad_ruins:hall_of_silent_engines", name: "a cache in a dead engine"
deposit :ad_glass_air, type: :ad_night_air, room: "ad_wastes:glassfields", name: "the cold air over the glass"
deposit :ad_canyon_air, type: :ad_night_air, room: "ad_wastes:windbreak_canyon", name: "the canyon's cold shadow"
deposit :ad_dunes_air, type: :ad_night_air, area: "ad_wastes", name: "the night air"

# Extraction milestones give Legacy (settings legacy.extraction_milestone,
# every 50 units).
on(:resource_extracted) do |e|
  c = e[:character]
  next unless c.is_a?(YamiMUD::Character) && e[:amount].to_i.positive?

  before = c["ad_extracted"].to_i
  after = before + e[:amount].to_i
  c["ad_extracted"] = after
  next unless after / 50 > before / 50

  api = ADHooks.api(c) or next
  ADLegacy.award(c, api, ADLib.setting(:legacy, :extraction_milestone).to_i, "#{after / 50 * 50} resources extracted")
end
