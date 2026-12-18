# frozen_string_literal: true

# The economy (docs/ECONOMY.md): one currency, three banks, regional prices
# and demand, sales taxes into each civilization's treasury, a waste-wide
# marketplace, warehouses, trade routes between the capitals and the
# extraction camp, tolls on the roads out of the fields, and businesses.
# Everything players buy is made or dug by someone: shops restock from
# production facilities and trade routes, and buy what players bring in.

ECO = ADLib.setting(:economy) || {}
CUR = ADLib.currency

currency CUR.to_sym, name: "dram", plural: "drams", representation: :digital, symbol: "dr", aliases: %w[dram dr],
                     order: 1, description: "The drams of water-scrip every civilization honours: once a measure of water, now money."

# -- banks ---------------------------------------------------------------------------------------------
bank :ironbank, name: "The Ironbank of Kharn", rooms: %w[ad_kharn:ironbank_vault], keepers: %w[ad_kharn:iron_banker],
                currencies: [CUR], interest: "1", kinds: %w[personal joint business], region: :iron_reach
bank :covenant_treasury, name: "The Covenant Treasury", rooms: %w[ad_hollowmere:covenant_treasury], keepers: %w[ad_hollowmere:treasury_keeper],
                         currencies: [CUR], interest: "1", kinds: %w[personal joint business], region: :hollow_reach
bank :collective_bank, name: "The Collective Bank", rooms: %w[ad_meridian:exchange_floor], keepers: %w[ad_meridian:collective_banker],
                       currencies: [CUR], interest: "2", kinds: %w[personal joint business], region: :meridian_reach

# -- taxes and regions ----------------------------------------------------------------------------------------
ADLib.civ_ids.each do |civ|
  tax_policy :"#{civ}_sales", name: "#{ADLib.civ(civ)['name']} sales tax", kind: :sales,
                              rate: (ECO.dig("sales_tax", civ) || 5).to_s, treasury: civ, currencies: [CUR]
end
tax_policy :reach_levy, name: "Reach levy", kind: :sales, rate: (ECO["frontier_tax"] || 8).to_s, treasury: "frontier", currencies: [CUR]

# Prices: a fraction of the catalog value ("2" doubles it, "1/2" halves it).
# Each capital is cheap in what it makes and dear in what it lacks; the
# frontier is dear in everything but what is dug there.
economic_region :ashen_dominion, name: "The Ashen Dominion", scale: :kingdom,
                                 areas: %w[ad_wastes ad_ruins ad_caverns], currency: CUR.to_sym, currencies: [CUR], treasury: "frontier"
ECO_REGIONS = {
  iron_reach: { name: "The Iron Reach", areas: %w[ad_kharn], civ: :iron_dominion },
  hollow_reach: { name: "The Hollow Reach", areas: %w[ad_hollowmere], civ: :veiled_covenant },
  meridian_reach: { name: "The Meridian Reach", areas: %w[ad_meridian], civ: :meridian_collective },
  frontier: { name: "The Frontier", areas: %w[ad_fields ad_contested], civ: nil }
}.freeze
ECO_REGIONS.each do |id, r|
  prices = Hash(ECO.dig("prices", id.to_s)).transform_keys { |k| "ad_catalog:#{k}" }
  demand = Hash(ECO.dig("demand", id.to_s)).transform_keys { |k| "ad_catalog:#{k}" }
  economic_region id, name: r[:name], scale: :settlement, parent: :ashen_dominion, areas: r[:areas], currency: CUR.to_sym,
                      taxes: [r[:civ] ? "#{r[:civ]}_sales" : "reach_levy"], treasury: (r[:civ] || "frontier").to_s,
                      prices: prices, demand: demand
end

# -- marketplace, warehouses, businesses -------------------------------------------------------------------------
marketplace :waste_exchange, name: "The Waste Exchange", scope: :global, currencies: [CUR], listing_fee: "1", commission: "3",
                             kinds: %w[fixed auction buy private], deliver: :auto, treasury: "meridian_collective"
warehouse :meridian_warehouses, name: "The Meridian Warehouses", rooms: %w[ad_meridian:warehouse_district], fee: 2, currency: CUR,
                                capacity: 1000, treasury: "meridian_collective"
warehouse :kharn_stores, name: "The Barracks Stores", rooms: %w[ad_kharn:barracks], fee: 1, currency: CUR, capacity: 300, treasury: "iron_dominion"
warehouse :hollow_cells, name: "The Cell Stores", rooms: %w[ad_hollowmere:meditation_cells], fee: 1, currency: CUR, capacity: 300,
                         treasury: "veiled_covenant"
warehouse :camp_depot, name: "The Drillers' Depot", rooms: %w[ad_fields:drillers_camp], fee: 3, currency: CUR, capacity: 400, treasury: "frontier"
economy_policy business: { create_cost: ECO["business_cost"] || 800, create_currency: CUR, upkeep: ECO["business_upkeep"] || 25,
                           treasury: "meridian_collective" }

# -- production: what keeps the shelves full ------------------------------------------------------------------------
craft_discipline :condensing, name: "Condensing"
recipe :ad_condense_water do
  discipline :condensing
  duration 30
  output item: "ad_catalog:water_cell", qty: 6
end
recipe :ad_bake_rations do
  discipline :cooking
  duration 30
  input item: "ad_catalog:biomatter", qty: 1
  output item: "ad_catalog:trail_ration", qty: 4
end
{ "ad_kharn" => %w[water_citadel water_warden kharn_commissary], "ad_meridian" => %w[condenser_tower ration_officer meridian_rations],
  "ad_hollowmere" => %w[pilgrims_rest pilgrim_host covenant_rest] }.each do |area, (room, keeper, shop)|
  production_facility :"#{area}_condensers", name: "The condensers", room: "#{area}:#{room}", operator: "#{area}:#{keeper}",
                                              recipes: %w[ad_condense_water], every: 600, storage: 120, supplies: ["#{area}:#{shop}"]
end

# -- trade routes and tolls --------------------------------------------------------------------------------------------
# Caravans carry what the fields dig to the capitals, and water out to the
# fields. Their freight shows in the prices at the far end.
trade_route :ore_caravan, name: "The ore caravan", from: "ad_fields:drillers_exchange", to: "ad_kharn:kharn_builders",
                          goods: %w[ad_catalog:iron_ore ad_catalog:carbon_composite], every: 1800, travel: 600, capacity: 20, keep: 5,
                          margin: "10", risk: "8", cost: 10, method: "sand crawler", tolls: %w[sunscar_toll]
trade_route :crystal_caravan, name: "The crystal caravan", from: "ad_fields:drillers_exchange", to: "ad_meridian:meridian_exchange",
                              goods: %w[ad_catalog:aetherite_shard ad_catalog:copper_ore ad_catalog:silicon_crystal], every: 1800,
                              travel: 600, capacity: 15, keep: 3, margin: "12", risk: "10", cost: 12, method: "armoured transport",
                              tolls: %w[sunscar_toll]
trade_route :water_train, name: "The water train", from: "ad_meridian:meridian_rations", to: "ad_fields:drillers_exchange",
                          goods: %w[ad_catalog:water_cell ad_catalog:trail_ration], every: 1200, travel: 600, capacity: 30, keep: 10,
                          margin: "15", risk: "5", cost: 6, method: "water crawler", tolls: %w[sunscar_toll]
toll :sunscar_toll, name: "The Sunscar toll", exits: %w[ad_wastes:sunscar_ridge:south], amount: ECO["toll"] || 3, currency: CUR.to_sym,
                    per: :both, treasury: "frontier", exempt: %w[flag:ad_caravan_pass]
