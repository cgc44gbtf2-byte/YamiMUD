# frozen_string_literal: true

# Factions, territory and warfare (docs/TERRITORY.md, docs/WARFARE.md).
#
# Reputation: the three civilizations and the Dune Reavers are the engine's
# gameplay factions (records in ad_catalog). Territory: the capitals are
# protected (no PvP, no claims, no sieges); the waste is open to claims and
# player settlements; the contested reach holds the war's objectives.
# Warfare is objective-based: capture points, a control point, a supply
# depot and the Reavers' stronghold, under a war rule that never touches a
# capital. Player organizations are the bundled "company" faction type.

WAR = ADLib.setting(:warfare) || {}
CURSYM = ADLib.currency.to_sym

# -- territory kinds ----------------------------------------------------------------------------------------
territory_type :ad_capital, name: "Capital", level: 1, claimable: false, controllers: %w[faction],
                            description: "A civilization's capital: protected ground. No one may claim it, besiege it or fight other players in it.",
                            policies: { pvp: :none, claims: :none, construction: :none }
territory_type :ad_waste, name: "Wasteland", level: 1, claimable: false, controllers: %w[faction org alliance],
                          description: "Open desert. Anyone may claim ground and found a settlement.",
                          policies: { claims: :public, construction: :public, extraction: :public }
territory_type :ad_settlement, name: "Settlement", level: 2, foundable: true, contiguous: true, max_rooms: 6,
                               parents: %w[ad_waste], cost: { amount: WAR["settlement_cost"] || 400 }, expand_cost: { amount: WAR["settlement_expand"] || 100 },
                               description: "An outpost founded in the waste, grown room by room, taxed by its holder.",
                               upkeep: { amount: WAR["settlement_upkeep"] || 10, every: 24, grace: 24,
                                         failures: { influence: -10, stability: -5, suspend_after: 2, abandon_after: 4 } },
                               stats: { influence: 20, stability: 40 },
                               rules: [{ on: "territory_upkeep_paid", stat: "stability", amount: 1 }],
                               policies: { construction: :members, machines: :members, extraction: :members }
territory_type :ad_holding, name: "Holding", level: 2, claimable: false, parents: %w[ad_waste], controllers: %w[faction],
                            description: "A place worth fighting over, taken and held through objectives.",
                            stats: { stability: 60, influence: 50 }, policies: { pvp: :public, combat: :public, claims: :none }

ADLib.civ_ids.each do |civ|
  c = ADLib.civ(civ)
  territory :"#{civ}_capital", type: :ad_capital, name: c["capital"], areas: [c["area"]], controller: "faction:#{c['faction']}",
                                treasury: civ, protected: true, description: "#{c['capital']}, capital of the #{c['name']}."
end
territory :ashen_waste, type: :ad_waste, name: "The Ashen Waste", areas: %w[ad_wastes ad_fields ad_ruins ad_caverns],
                        description: "The open desert between the capitals: no one's, and anyone's."
territory :contested_reach, type: :ad_waste, name: "The Contested Reach", areas: %w[ad_contested],
                            description: "The disputed lands of the south, where the civilizations fight for water and crystal."
territory :shardfall, type: :ad_holding, name: "Shardfall", parent: :contested_reach, rooms: %w[ad_contested:shardfall_plateau],
                      controller: "faction:dune_reavers", description: "The fallen sky-shard and its beacon."
territory :aqueduct, type: :ad_holding, name: "The Aqueduct", parent: :contested_reach,
                     rooms: %w[ad_contested:broken_aqueduct ad_contested:old_pumping_station], controller: "faction:dune_reavers",
                     description: "The last free water in the reach, and the pumps that move it."
# (1.0.9) two more holdings: the signal heights and the supply depot
territory :signal_heights, type: :ad_holding, name: "The Signal Heights", parent: :contested_reach,
                           rooms: %w[ad_contested:signal_hill ad_contested:relay_ridge], controller: "faction:dune_reavers",
                           description: "Signal Hill and its relay ridge: whoever holds them sees the whole reach."
territory :reach_depot, type: :ad_holding, name: "The Reach Depot", parent: :contested_reach, rooms: %w[ad_contested:supply_depot],
                        controller: "faction:dune_reavers", description: "The supply depot that feeds the aqueduct's holders."
# (1.0.10) the reach ground (the construction zone by the checkpoints):
# a holding of its own, so the fortifications built there are in play in
# the war (structures are fought over in the territories of a war's zone)
territory :reach_ground, type: :ad_holding, name: "The Reach Ground", parent: :contested_reach,
                         rooms: %w[ad_contested:redline_outpost ad_contested:cinder_pass],
                         description: "Disputed ground by the checkpoints, where only fortifications last."
territory :thornwall, type: :ad_holding, name: "Thornwall", parent: :contested_reach, rooms: %w[ad_contested:thornwall_fort],
                      seat: "ad_contested:thornwall_fort", controller: "faction:dune_reavers",
                      description: "The Reavers' stronghold."

# -- war factions ----------------------------------------------------------------------------------------------------
ADLib.civ_ids.each do |civ|
  c = ADLib.civ(civ)
  war_faction civ.to_sym, name: c["name"], type: :host, npc: true, open: true, hq: c["home"],
                          description: "#{c['summary']} Enlist to fight for it in the contested reach."
end
war_faction :dune_reavers, name: "Dune Reavers", type: :host, npc: true, open: false, hq: "ad_contested:thornwall_fort",
                           description: "Raiders who hold the reach by force. Everyone's enemy."
ADLib.civ_ids.combination(2).each { |a, b| war_relation :"#{a}_#{b}", a: a.to_sym, b: b.to_sym, state: :rival }
ADLib.civ_ids.each { |civ| war_relation :"#{civ}_reavers", a: civ.to_sym, b: :dune_reavers, state: :hostile }

# (1.0.10) The war's logistics are paid in the reach's own supplies (the
# bundled warfare pack's sample asks for rations, which no one in the
# Ashen Dominion can make or buy): holding an objective costs water, and
# fortifying one costs water.
war_policy logistics: { objective_upkeep: { "water" => (WAR["upkeep_water"] || 1) },
                        reinforce_cost: { "water" => (WAR["fortify_water"] || 2) }, repair_cost: {} }

war_supply :water, name: "Water", unit: "cell", items: { "ad_catalog:water_cell" => 1 }, max: 5000
war_supply :crystal, name: "Aetherite", unit: "shard", items: { "ad_catalog:aetherite_shard" => 1 }, max: 2000

war_objective :shardfall_beacon, name: "the Shardfall beacon", kind: :capture_point, room: "ad_contested:shardfall_plateau",
                                 territory: :shardfall, requires: %w[occupation], capture_seconds: 60, points: 3, value: 60
war_objective :aqueduct_valves, name: "the aqueduct valves", kind: :control_point, room: "ad_contested:broken_aqueduct",
                                territory: :aqueduct, requires: %w[interaction], capture_seconds: 90, points: 2, value: 50
war_objective :pumping_station, name: "the pumping station", kind: :supply_depot, room: "ad_contested:old_pumping_station",
                                territory: :aqueduct, depot: true, requires: %w[occupation], capture_seconds: 90, points: 1, value: 25,
                                holds_territory: false
war_objective :signal_mast, name: "the Signal Hill mast", kind: :capture_point, room: "ad_contested:signal_hill",
                            territory: :signal_heights, requires: %w[occupation], capture_seconds: 60, points: 2, value: 50
war_objective :relay_huts, name: "the relay huts", kind: :control_point, room: "ad_contested:relay_ridge", territory: :signal_heights,
                           requires: %w[interaction], capture_seconds: 60, points: 1, value: 30
war_objective :reach_depot_stores, name: "the reach depot", kind: :supply_depot, room: "ad_contested:supply_depot", territory: :reach_depot,
                                   depot: true, requires: %w[occupation], capture_seconds: 90, points: 2, value: 40
war_objective :thornwall_keep, name: "Thornwall Fort", kind: :stronghold, room: "ad_contested:thornwall_fort", territory: :thornwall,
                               requires: %w[occupation combat], capture_seconds: 120, points: 5, value: 200,
                               garrison: { proto: "ad_catalog:reaver_sentry", count: 2, respawn_seconds: 600, supply: "water", amount: 1 }

war_reward :ad_victors, name: "The reach's spoils",
                        entries: [{ type: :currency, amount: WAR["victory_drams"] || 150, who: :winners },
                                  { type: :reputation, amount: 100, who: :winners },
                                  { type: :treasury, amount: 500, who: :winners },
                                  { type: :territory_stat, stat: "influence", amount: 10, who: :winners }]
war_reward :ad_service, name: "Service pay", entries: [{ type: :currency, amount: WAR["service_drams"] || 25, who: :contributors }]

war_rule :aetherite_war, name: "The Aetherite War", preparation_hours: WAR["preparation_hours"] || 0.5, max_hours: WAR["max_hours"] || 72,
                         declare: { min_members: 1, cooldown_hours: 12, from: %w[neutral rival hostile] },
                         territories: %w[shardfall aqueduct thornwall signal_heights reach_depot reach_ground],
                         participation: { allies: true, max_allies: 1 },
                         victory: { score: WAR["victory_score"] || 1200, territories: 3 },
                         surrender: { allowed: true, after_hours: 0 },
                         pvp: { enabled: true },
                         capture: { duration: 1 },
                         contribution: { min_score: 5 },
                         rewards: { winners: :ad_victors, contributors: :ad_service },
                         consequences: [{ type: :stability, amount: -10, on: :losers }],
                         peace: { state: :ceasefire, hours: 48 }
