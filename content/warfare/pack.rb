# frozen_string_literal: true

# Faction warfare (docs/WARFARE.md). This pack switches the warfare system
# on with a small, genre-neutral demonstration in The Contested Front (an
# area of this pack): two rival factions - the Ashford League in the north
# and the Vale Compact in the south - and Stonebridge between them, a
# territory the Compact holds, with
#
#   the Ford          a capture point (being there is enough)
#   the Watchpost     a control point (someone has to work it: `war capture`)
#   Stonebridge Gate  a gate with a structure (break it with combat or
#                     `war siege` and a battering ram; repair it with timber);
#                     while it stands, the Compact's enemies don't pass east
#   Stonebridge Keep  the stronghold: its garrison must be beaten first
#   the Supply Depot  where crates of rations are handed in as supplies
#
# Take the Ford, the Watchpost and the Keep and hold them: Stonebridge
# changes hands (the territory system's conquest). A war is declared with
# `war declare <faction>`, fought under the border_war rule, won on score
# or territory, and ended with a negotiated ceasefire (`war ceasefire`, or
# `diplomacy propose <faction> ceasefire`) or a victory, after which
# contributors are paid and the winners honoured.
#
# Nothing here is genre-specific: rename everything with configure_* or
# records in the Studio's Warfare tab. With `combat`, the garrison fights
# and gates take damage from attacks; with `economy`, costs and rewards are
# in its currency. Without this pack (or any warfare definitions) the
# warfare system stays dormant.

war_policy tick: 5, max_factions_per_character: 1,
           protection: { new_faction_hours: 24, offline: true, capture_cooldown: 120, declare_cooldown_hours: 12, max_wars: 2 },
           contribution: { min_score: 5, same_target_max: 3 },
           logistics: { objective_upkeep: { "rations" => 1 }, reinforce_cost: { "rations" => 2 }, repair_cost: {} },
           npc: { max_units: 40, max_per_objective: 3 }

# -- the land ---------------------------------------------------------------------------------------
territory_type :front_region, name: "Frontier", level: 1, claimable: false, controllers: %w[faction],
                              description: "Disputed borderland."
territory_type :front_holding, name: "Holding", level: 2, claimable: false, parents: %w[front_region], controllers: %w[faction],
                               description: "A defended place worth fighting over.", stats: { stability: 60, influence: 50 },
                               policies: { pvp: :public, combat: :public }

territory :the_front, type: :front_region, name: "The Contested Front", areas: %w[front],
                      description: "Open country between the League's camp and the Vale."
territory :stonebridge, type: :front_holding, name: "Stonebridge", parent: :the_front,
                        rooms: %w[front:ford front:watchpost front:depot front:gate front:keep], seat: "front:keep",
                        controller: "faction:valecompact", tags: %w[river],
                        description: "The bridge, its ford and its keep: the Compact's, for now."

# -- the factions -----------------------------------------------------------------------------------
war_faction_type :company, name: "Company", player: true, max_members: 60, open: false,
                           description: "A band founded by players."
war_faction_type :host, name: "Host", player: false, npc: true, max_members: 500,
                        description: "A faction of this world, with its own soldiers; players may enlist."

war_faction :ashford, name: "Ashford League", type: :host, npc: true, open: true, hq: "front:camp_north",
                      description: "Northern towns bound together against the Compact's tolls."
war_faction :valecompact, name: "Vale Compact", type: :host, npc: true, open: true, hq: "front:camp_south",
                          description: "The southern valleys' merchants and their hired guard."
war_relation :old_feud, a: :ashford, b: :valecompact, state: :rival

# A pack's own diplomatic state: a truce, by agreement, that lapses back into rivalry.
war_diplomacy_state :truce, name: "Truce", relation: :neutral, non_aggression: true, proposal: true, hours: 24, after: :rival

# -- what is fought over ------------------------------------------------------------------------
war_objective :ford, name: "the Ford", kind: :capture_point, room: "front:ford", territory: :stonebridge,
                     requires: %w[occupation], capture_seconds: 60, points: 3, value: 50
war_objective :watchpost, name: "the Watchpost", kind: :control_point, room: "front:watchpost", territory: :stonebridge,
                          requires: %w[interaction], capture_seconds: 90, points: 2, value: 50
war_objective :gate, name: "Stonebridge Gate", kind: :gate, room: "front:gate", territory: :stonebridge, exit: "east",
                     durability: 300, repair: { "front:timber" => 1 }, holds_territory: false, capture_seconds: 30,
                     requires: %w[combat], value: 25, recover_seconds: 1800
war_objective :keep, name: "Stonebridge Keep", kind: :stronghold, room: "front:keep", territory: :stonebridge,
                     requires: %w[occupation combat], capture_seconds: 120, points: 5, value: 200,
                     garrison: { proto: "front:keep_guard", count: 2, respawn_seconds: 300, supply: "rations", amount: 1 }
war_objective :depot, name: "the Supply Depot", kind: :supply_depot, room: "front:depot", territory: :stonebridge, depot: true,
                      requires: %w[occupation], capture_seconds: 90, points: 1, value: 25, holds_territory: false

war_supply :rations, name: "Rations", unit: "crate", items: { "front:ration_crate" => 10 }, generated: { river: 6 }, max: 5000
war_supply :timber, name: "Timber", unit: "bundle", items: { "front:timber" => 5 }, max: 2000

# -- how the war is fought ------------------------------------------------------------------------
war_reward :victors_spoils, name: "Victor's spoils",
                            entries: [{ type: :currency, amount: 50, who: :winners },
                                      { type: :reputation, amount: 100, who: :winners },
                                      { type: :title, title: "of Stonebridge", who: :winners },
                                      { type: :discount, flag: "war_victor_stonebridge", who: :winners },
                                      { type: :treasury, amount: 200, who: :winners },
                                      { type: :territory_stat, stat: "influence", amount: 10, who: :winners }]
war_reward :service_pay, name: "Service pay", entries: [{ type: :currency, amount: 10, who: :contributors },
                                                        { type: :supply, supply: :rations, amount: 50, who: :losers }]
war_reward :honours, name: "Honours", entries: [{ type: :achievement, achievement: "stonebridge_hero", who: :top },
                                                { type: :item, item: "front:victory_medal", who: :top }]

war_rule :border_war, name: "Border war", preparation_hours: 0.05, max_hours: 72,
                      declare: { min_members: 1, cooldown_hours: 12, from: %w[neutral rival hostile] },
                      territories: %w[stonebridge],
                      participation: { allies: true, max_allies: 2 },
                      victory: { score: 1500, territories: 1 },
                      surrender: { allowed: true, after_hours: 0 },
                      pvp: { enabled: true },
                      capture: { duration: 1 },
                      contribution: { min_score: 5 },
                      rewards: { winners: :victors_spoils, contributors: :service_pay, top: :honours },
                      consequences: [{ type: :treasury_penalty, percent: 10, on: :losers }, { type: :stability, amount: -10, on: :losers }],
                      peace: { state: :ceasefire, hours: 48 }
