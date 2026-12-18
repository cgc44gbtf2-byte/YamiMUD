# frozen_string_literal: true

# The 1.0.9 expansion's systems (data/world_expansion.yml): Concord
# Crossing, the neutral settlement; the caverns' and fields' new deposits
# and extraction machines; the ruins' Prism Lock; the reach's new war
# objectives; new trainers, warehouses, banks, properties and boards. The
# rooms, NPCs, shops and quests themselves are data (the generator).

# -- the Prism Lock (ad_ruins:prism_lock) ----------------------------------------------------------
# The obelisks name three glyphs in order; the Lexicon gives each glyph's
# colour. 'align <c1> <c2> <c3>' in the right order attunes everyone in the
# room (a character flag): the light lets them, and only them, pass east.
# A wrong order burns. Nothing is shared: no door stays open for others.
PRISM = %w[amber violet green].freeze
PRISM_COLOURS = %w[amber silver violet red green white blue].freeze

exit_condition :ad_prism_attuned do
  message "A curtain of white fire bars the way. The prisms must be aligned first ('align <colour> <colour> <colour>')."
  check { |actor, _exit, _room, _api| actor.flag?("ad_prism_attuned") }
end

command "align", category: "ashen dominion", usage: "align <colour> <colour> <colour>",
                 help: "Turn the Prism Lock's three prisms to colours of light (in the ruins of Ammar-Tal)." do |ctx|
  me = ctx.actor
  ctx.fail!("There is nothing here to align.") unless me.room&.id == "ad_ruins:prism_lock"
  words = ctx.args.downcase.split
  ctx.fail!("Align the three prisms to three colours: #{PRISM_COLOURS.join(', ')}.") unless words.size == 3 && (words - PRISM_COLOURS).empty?
  if words == PRISM
    attuned = me.room.actors.select { |a| a.is_a?(YamiMUD::Character) }
    attuned.each do |c|
      c.set_flag("ad_prism_attuned")
      ctx.api.achievements.record!(c, "ad_prism", 1) rescue nil
    end
    me.room.broadcast("The prisms turn to amber, violet and green. The white fire bends aside for those who stand here.")
    attuned.each { |c| c.send_text("{bcyan}The light knows you now: the way east is open to you.{x}") }
  else
    ctx.api.rpg.consume(me, :health, 8, partial: true)
    ctx.reply("The prisms flare and a lance of light sears your hand. That is not the order the Lock was taught.")
  end
end

# -- deposits and machines -------------------------------------------------------------------------------
extraction_resource :voidstone, name: "Voidstone", category: :crystal, item: "ad_catalog:voidstone", difficulty: 40, yield: [1, 1],
                                rarity: :rare, qualities: { poor: 2, common: 6, fine: 2 }
extraction_resource :glow_spores, name: "Glow spores", category: :plant, item: "ad_catalog:glow_spores", difficulty: 5, yield: [1, 3],
                                  qualities: { poor: 2, common: 6, fine: 2 }

deposit_type :ad_contaminated_seam, name: "a contaminated seam", kind: :nonrenewable, resources: { ore_iron: 6, ore_copper: 4 }, capacity: 400,
                                    extractors: 4, description: "Rich ore in a poisoned cut. The fumes rise as you dig."
deposit_type :ad_groundwater, name: "a groundwater reserve", kind: :renewable, resources: { water: 1 }, capacity: 200, extractors: 6,
                              regen: { model: :continuous, rate: 4, delay: 120 },
                              description: "Clean water far below the sand: a pump draws it, a condenser at the wellhead too."
deposit_type :ad_voidstone_geode, name: "a voidstone geode", kind: :renewable, resources: { voidstone: 1 }, capacity: 12, extractors: 2,
                                  regen: { model: :interval, every: 3600, amount: 2 }, difficulty: 20,
                                  description: "Black veins in violet crystal; the stone grows back, slowly."
deposit_type :ad_fungal_bloom, name: "a fungal bloom", kind: :renewable, resources: { glow_spores: 1 }, capacity: 90,
                               regen: { model: :continuous, rate: 4, delay: 300 }, description: "Glowing caps shedding spores at a touch."
deposit_type :ad_reservoir, name: "an underground reservoir", kind: :renewable, resources: { water: 1 }, capacity: 300, extractors: 8,
                            regen: { model: :continuous, rate: 8, delay: 60 }

deposit :ad_crystal_spires, type: :ad_crystal_fissure, room: "ad_fields:crystal_spires", name: "the crystal spires"
deposit :ad_crystal_gardens, type: :ad_crystal_fissure, room: "ad_caverns:crystal_gardens", name: "the crystal gardens"
deposit :ad_blighted_seam, type: :ad_contaminated_seam, room: "ad_fields:blighted_seams", name: "the blighted seam"
deposit :ad_rigworks_seam, type: :ad_iron_seam, room: "ad_fields:abandoned_rigworks", name: "the rigworks seam"
deposit :ad_pumpjack_aquifer, type: :ad_groundwater, room: "ad_fields:pumpjack_field", name: "the pumpjack aquifer"
deposit :ad_aquifer_well, type: :ad_groundwater, room: "ad_fields:aquifer_well", name: "the aquifer"
deposit :ad_silicon_dunes, type: :ad_salt_crystals, room: "ad_fields:silicon_dunes", name: "the silicon crust"
deposit :ad_copper_terraces, type: :ad_copper_crust, room: "ad_fields:copper_terraces", name: "the copper terraces"
deposit :ad_geode_vein, type: :ad_voidstone_geode, room: "ad_caverns:geode_hall", name: "the voidstone veins"
deposit :ad_fungal_forest, type: :ad_fungal_bloom, room: "ad_caverns:fungal_forest", name: "the glowing caps"
deposit :ad_still_reservoir, type: :ad_reservoir, room: "ad_caverns:still_reservoir", name: "the still reservoir"
deposit :ad_starliner_wreck, type: :ad_wreck_field, room: "ad_wastes:starliner_wreck", name: "the liner's holds"
deposit :ad_salvage_heaps, type: :ad_wreck_field, room: "ad_wastes:salvage_heaps", name: "the salvage heaps"
deposit :ad_collapsed_tram, type: :ad_wreck_field, room: "ad_caverns:collapsed_tram", name: "the crushed tram cars"
deposit :ad_reliquary_cache, type: :ad_ancient_cache, room: "ad_ruins:sealed_reliquary", name: "the reliquary niches"
deposit :ad_skyship_cache, type: :ad_ancient_cache, room: "ad_wastes:fallen_skyship", name: "a sealed gun-deck locker"

# Mechanized extraction: machines that work a deposit while they have fuel
# (the extraction pack's 'machine' commands). The mining drill was a tool
# before 1.0.9; it is now a machine too.
extraction_machine :ad_mining_drill, name: "Portable mining drill", items: %w[ad_catalog:mining_drill], activity: :mining,
                                     categories: %w[ore crystal], rate: 10, storage: 60,
                                     fuel: { item: "ad_catalog:fuel_cell", per_hour: 2, capacity: 8 }, wear: 4, durability: 300,
                                     repair: { "ad_catalog:spirealloy_bar" => 1 }, skill: 20
extraction_machine :ad_water_pump, name: "Portable water pump", items: %w[ad_catalog:water_pump], activity: :condensing,
                                   categories: %w[water], rate: 12, storage: 40, fuel: { item: "ad_catalog:fuel_cell", per_hour: 1, capacity: 8 },
                                   wear: 3, durability: 300, repair: { "ad_catalog:copper_ore" => 2 }, skill: 10
extraction_machine :ad_salvage_harvester, name: "Salvage harvester", items: %w[ad_catalog:salvage_harvester], activity: :salvaging,
                                          categories: %w[scrap], rate: 10, storage: 60,
                                          fuel: { item: "ad_catalog:fuel_cell", per_hour: 2, capacity: 8 }, wear: 4, durability: 300,
                                          repair: { "ad_catalog:alloy_scrap" => 4 }, skill: 20

# -- Concord Crossing: territory, economy, property, boards, trainers ----------------------------------------
territory_type :ad_neutral, name: "Neutral ground", level: 1, claimable: false, controllers: %w[faction],
                            description: "Ground all three civilizations agree no one owns: no claims, no sieges, no fighting.",
                            policies: { pvp: :none, claims: :none, construction: :none }
territory :concord_crossing, type: :ad_neutral, name: "Concord Crossing", areas: %w[ad_frontier], protected: true,
                             description: "The neutral settlement at the crossroads, kept by treaty among the three civilizations."

bank :concord_bank, name: "The Concord Bank", rooms: %w[ad_frontier:concord_bank], keepers: %w[ad_frontier:concord_steward],
                    currencies: [CUR], interest: "1", kinds: %w[personal joint business], region: :concord
tax_policy :concord_levy, name: "Concord levy", kind: :sales, rate: "2", treasury: "frontier", currencies: [CUR]
economic_region :concord, name: "Concord Crossing", scale: :settlement, parent: :ashen_dominion, areas: %w[ad_frontier], currency: CUR.to_sym,
                          taxes: %w[concord_levy], treasury: "frontier"

warehouse :kharn_depot, name: "The Iron Depot", rooms: %w[ad_kharn:iron_depot], fee: 1, currency: CUR, capacity: 500, treasury: "iron_dominion"
warehouse :hollow_undervault, name: "The Undervault", rooms: %w[ad_hollowmere:undervault], fee: 1, currency: CUR, capacity: 500,
                              treasury: "veiled_covenant"
warehouse :meridian_bonded, name: "The Bonded Warehouses", rooms: %w[ad_meridian:bonded_warehouses], fee: 2, currency: CUR, capacity: 1000,
                            treasury: "meridian_collective"
warehouse :concord_common, name: "The Common Warehouse", rooms: %w[ad_frontier:common_warehouse], fee: 1, currency: CUR, capacity: 600,
                           treasury: "frontier"

# The Concord's shelves stay full whoever is online: its water tower and a
# caravan from each capital (NPC-supported markets).
production_facility :concord_condensers, name: "The water tower", room: "ad_frontier:water_tower", operator: "ad_frontier:frontier_trader",
                                          recipes: %w[ad_condense_water], every: 600, storage: 120, supplies: %w[ad_frontier:concord_market]
trade_route :concord_supply, name: "The Concord supply run", from: "ad_meridian:meridian_rations", to: "ad_frontier:concord_market",
                             goods: %w[ad_catalog:water_cell ad_catalog:trail_ration ad_catalog:power_cell ad_catalog:fuel_cell], every: 1200,
                             travel: 300, capacity: 30, keep: 10, margin: "8", risk: "2", cost: 4, method: "cargo hauler"
trade_route :concord_ore, name: "The Concord ore wagons", from: "ad_frontier:concord_contracts", to: "ad_kharn:kharn_foundry",
                          goods: %w[ad_catalog:iron_ore ad_catalog:copper_ore], every: 1800, travel: 300, capacity: 20, keep: 5,
                          margin: "10", risk: "3", cost: 6, method: "ore wagon"

# Residential property in each capital and at the Crossing (the property
# pack's types; the estate clerks are agents).
property :ad_officers_terrace, type: :house, name: "An Officer's Terrace House", rooms: %w[ad_kharn:officers_terrace],
                               entrances: %w[ad_kharn:officers_terrace:north], tier: :modest, listed: true, price: 900,
                               description: "A stone terrace house on Veterans' Row, Bastion Kharn."
property :ad_quiet_house, type: :house, name: "A Quiet House", rooms: %w[ad_hollowmere:quiet_house],
                          entrances: %w[ad_hollowmere:quiet_house:west], tier: :modest, listed: true, price: 850,
                          description: "A rock-hewn house in the Lamplit Burrows, Hollowmere."
property :ad_spire_apartment, type: :apartment, name: "A Spire Apartment", rooms: %w[ad_meridian:spire_apartment],
                              entrances: %w[ad_meridian:spire_apartment:north], tier: :modest, listed: true, price: 600,
                              description: "A compact apartment on the Glasshouse Terraces, Meridian Spire."
property :ad_lodging_house, type: :apartment, name: "The Lodging House", rooms: %w[ad_frontier:lodging_house],
                            entrances: %w[ad_frontier:lodging_house:east], tier: :modest, listed: true, price: 500,
                            description: "Rooms by the night or the week at Concord Crossing, for anyone."

note_board :ad_recruitment, name: "The recruitment board", category: :world, class: :ic, scope: :object,
                            objects: %w[ad_catalog:recruitment_board], anonymous: :allowed, archive_days: 14, max_length: 2000,
                            description: "Companies looking for hands, and hands looking for a company.", types: %w[recruitment], order: 20
note_board :ad_notices, name: "The Concord notice wall", category: :world, class: :ic, scope: :object,
                        objects: %w[ad_catalog:concord_notice_wall], anonymous: :allowed, archive_days: 30, max_length: 3000,
                        description: "Contracts, bounties and requests for help, posted by anyone.", types: %w[bounty contract quest property], order: 21

# A trainer at the Crossing teaches every proficiency's foundations to
# anyone, whatever their standing (up to Apprentice); the capitals teach
# the rest, as before.
frontier_skills = ADLib::PROFS.keys.to_h do |id|
  [ADLib.skill_of(id).to_sym, { max: 200, xp: 40, fee: { CUR.to_sym => (ADLib.setting(:training, :fee) || "5 + level / 10").to_s } }]
end
skill_trainer :frontier_trainers, name: "Frontier instructors", npcs: %w[ad_frontier:frontier_instructor], skills: frontier_skills,
                                  techniques: ADLib::GENERAL_ABILITIES.map { |a| a["id"] }

# -- construction opportunities in the expanded waste and the reach -------------------------------------------------
construction_zone :ad_palm_lots, name: "The palm terrace lots", rooms: %w[ad_wastes:palm_terraces ad_wastes:wayhouse_ruins],
                                 wilderness: true, links: true, categories: %w[residential agricultural commercial infrastructure], max_structures: 10,
                                 description: "Unclaimed ground by the oasis and the old wayhouse, surveyed for settlers."
construction_zone :ad_reach_lines, name: "The reach's defensive lines",
                                   rooms: %w[ad_contested:trench_line ad_contested:minefield_flats ad_contested:relay_ridge],
                                   wilderness: true, barriers: true, categories: %w[defensive industrial], max_structures: 8,
                                   description: "Old trench and relay ground, worth fortifying for whoever holds the reach."

# -- the expanded world's records (achievements) --------------------------------------------------------------
AD_BOUNTY_QUESTS = %w[concord_bounty_vultures concord_bounty_lurkers concord_bounty_captain concord_bounty_lithovore concord_bounty_storm
                      concord_bounty_leviathan kharn_ridge_raptors].freeze
AD_CONTRACT_QUESTS = %w[concord_water_contract concord_crystal_contract meridian_heavy_haul].freeze

on(:quest_completed) do |e|
  c = e[:actor]
  next unless c.is_a?(YamiMUD::Character)

  api = ADHooks.api(c) or next
  api.achievements.record!(c, "ad_bounties", 1) if AD_BOUNTY_QUESTS.include?(e[:quest].to_s)
  api.achievements.record!(c, "ad_contracts", 1) if AD_CONTRACT_QUESTS.include?(e[:quest].to_s)
rescue StandardError => err
  YamiMUD::Log.info("[ashen_dominion] quest record: #{err.message}")
end

on(:resource_extracted) do |e|
  c = e[:character]
  next unless c.is_a?(YamiMUD::Character) && e[:resource].to_s == "voidstone" && e[:amount].to_i.positive?

  api = ADHooks.api(c) or next
  api.achievements.record!(c, "ad_voidstone", e[:amount].to_i) rescue nil
end

on(:combat_reward_distributed) do |e|
  victim = e[:victim]
  next unless victim.respond_to?(:proto_id) && victim.proto_id.to_s == "ad_catalog:starfall_dreadnought"

  api = ADHooks.api or next
  ids = Hash(e[:shares]).keys
  api.engine.world.players.each { |c| api.achievements.record!(c, "ad_starfall", 1) if ids.include?(c.id) }
rescue StandardError => err
  YamiMUD::Log.info("[ashen_dominion] starfall record: #{err.message}")
end
