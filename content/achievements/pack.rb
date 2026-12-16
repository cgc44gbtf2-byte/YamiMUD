# frozen_string_literal: true

# Achievements, titles, records and leaderboards (docs/ACHIEVEMENTS.md).
# This pack switches the system on with a small, genre-neutral
# demonstration:
#
#   records       what the engine's own events count: opponents defeated,
#                 rooms travelled and found, things made and gathered,
#                 money earned, structures built, war contribution,
#                 companions, conversation, world events
#   achievements  incremental (a hundred victories), hidden (the name
#                 shows, the rest doesn't), secret (not listed until
#                 earned), repeatable, unique (one holder in the world),
#                 world-first, account-wide, seasonal, staff-given and
#                 staff-reviewed
#   titles        prefix, suffix and standalone; an office that comes and
#                 goes with a faction rank; a temporary one for a season;
#                 an exclusive one that can be passed on; none has any
#                 mechanical effect
#   leaderboards  lifetime, weekly, monthly and seasonal; for characters,
#                 accounts and factions; one for a single region
#   a season      started and ended by staff ('achadmin season start first laurels')
#
# Every record here is fed by a built-in source (an engine event), so the
# pack needs no other: what a world doesn't have simply stays at zero.
# Nothing is genre-specific: rename anything with configure_* or records
# in the Studio's Achievements tab. Without this pack (or any definitions
# of its kinds) the system stays dormant.
#
# The Hall of Laurels (an area of this pack) is somewhere to read it all.

achievement_policy tick: 30, page_size: 10, repeat_window: 3600, social_cooldown: 60, announce: :self

# -- records ---------------------------------------------------------------------------------------

record_category :combat, name: "Combat", order: 1
record_category :travel, name: "Travel", order: 2
record_category :works, name: "Works", order: 3
record_category :fortune, name: "Fortune", order: 4
record_category :war, name: "War", order: 5
record_category :company, name: "Company", order: 6

record_stat :foes_defeated, name: "Opponents defeated", category: :combat, source: :kills, regional: true, order: 1
record_stat :great_foes, name: "Great opponents defeated", category: :combat, source: :boss_kills, order: 2
record_stat :duels_won, name: "Players defeated", category: :combat, source: :player_defeats, order: 3
record_stat :times_defeated, name: "Times defeated", category: :combat, source: :defeats, order: 4
record_stat :deaths, name: "Deaths", category: :combat, source: :deaths, order: 5
record_stat :damage_dealt, name: "Damage dealt", category: :combat, source: :damage_dealt, order: 6
record_stat :damage_taken, name: "Damage taken", category: :combat, source: :damage_taken, visibility: :private, order: 7
record_stat :healing_done, name: "Healing given", category: :combat, source: :healing_done, order: 8

record_stat :rooms_travelled, name: "Distance travelled", category: :travel, source: :distance, unit: "rooms", regional: true, order: 1
record_stat :places_found, name: "Places found", category: :travel, source: :rooms_discovered, regional: true, order: 2

record_stat :tasks_completed, name: "Tasks completed", category: :works, source: :quests_completed, order: 1
record_stat :items_made, name: "Items made", category: :works, source: :items_crafted, order: 2
record_stat :improvements, name: "Improvements made", category: :works, source: :items_enhanced, order: 3
record_stat :resources_gathered, name: "Resources gathered", category: :works, source: :resources_gathered, order: 4
record_stat :structures_built, name: "Structures built", category: :works, source: :structures_built, faction: true, order: 5

record_stat :money_earned, name: "Money earned", category: :fortune, source: :wealth_earned, order: 1
record_stat :money_spent, name: "Money spent", category: :fortune, source: :wealth_spent, visibility: :private, order: 2
record_stat :purchases, name: "Purchases", category: :fortune, source: :purchases, order: 3
record_stat :businesses_founded, name: "Businesses founded", category: :fortune, source: :businesses_founded, order: 4
record_stat :properties_bought, name: "Properties bought", category: :fortune, source: :properties_bought, order: 5

record_stat :war_contribution, name: "War contribution", category: :war, source: :war_contribution, faction: true, order: 1
record_stat :objectives_taken, name: "Objectives taken", category: :war, source: :objectives_captured, faction: true, order: 2
record_stat :territories_taken, name: "Territories taken", category: :war, source: :territories_captured, faction: true, order: 3
record_stat :territories_founded, name: "Territories founded", category: :war, source: :territories_founded, order: 4

record_stat :companions_gained, name: "Companions gained", category: :company, source: :companions_acquired, order: 1
record_stat :best_companion, name: "Highest companion level", category: :company, source: :companion_level, aggregate: :max, order: 2
record_stat :conversations, name: "Conversations", category: :company, source: :social, order: 3
record_stat :events_witnessed, name: "World events witnessed", category: :company, source: :world_events, order: 4
# (nothing counts this one: staff and scripts do)
record_stat :commendations, name: "Commendations", category: :company, order: 5

# -- titles ----------------------------------------------------------------------------------------

title :proven, name: "Proven", text: "the Proven", position: :suffix, kind: :feat, rarity: :common,
               description: "Has won a fight."
title :wayfarer, name: "Wayfarer", text: "the Wayfarer", position: :suffix, kind: :feat, rarity: :common,
                 description: "Has gone a long way on foot."
title :pathfinder, name: "Pathfinder", text: "Pathfinder", position: :prefix, kind: :feat, rarity: :uncommon,
                   description: "Has found places few have seen."
title :master_maker, name: "Master Maker", text: "Master", position: :prefix, kind: :profession, rarity: :uncommon,
                     description: "A trade learned by doing it two hundred and fifty times."
title :magnate, name: "Magnate", text: "Magnate of the Exchange", position: :standalone, kind: :reputation, rarity: :rare,
                description: "A fortune earned, not given."
title :laureate, name: "Laureate", text: "the Laureate", position: :suffix, kind: :honorary, rarity: :rare, scope: :account,
                 description: "A hundred points of achievement, on every character of the account."
title :first_of_all, name: "First of All", text: "First of All", position: :standalone, kind: :feat, rarity: :legendary,
                     description: "Found five hundred places before anyone else did. Only one may hold it."
title :seasons_best, name: "Season's Best", text: "Season's Best", position: :standalone, kind: :event, rarity: :epic,
                     duration: 7_776_000, description: "Fifty victories in a single season. It fades after ninety days."
# (an office, not an honour: it is held while the rank is, and no longer)
title :officer, name: "Officer", text: "Officer", position: :prefix, kind: :rank, rarity: :uncommon, auto: true, lapse: true,
                requires: [{ faction_rank: 50 }], description: "An officer of a faction, for as long as they are one."
# (staff give these: nothing qualifies for them automatically)
title :storyteller, name: "Storyteller", text: "the Storyteller", position: :suffix, kind: :honorary, rarity: :rare, staff: true,
                    description: "For roleplay others remember."
title :first_citizen, name: "First Citizen", text: "First Citizen", position: :standalone, kind: :honorary, rarity: :legendary,
                      staff: true, exclusive: true, transferable: true,
                      description: "One holder at a time, named by staff; the holder may pass it on."

# -- achievements ----------------------------------------------------------------------------------

achievement_category :combat, name: "Combat", order: 1, description: "Fights won."
achievement_category :journeys, name: "Journeys", order: 2, description: "Ground covered and places found."
achievement_category :works, name: "Works", order: 3, description: "Things made, gathered and built."
achievement_category :fortune, name: "Fortune", order: 4, description: "Money and what it buys."
achievement_category :renown, name: "Renown", order: 5, description: "Company kept, and what staff saw fit to honour."
achievement_category :seasons, name: "Seasons", order: 6, description: "Earned again each season."

achievement :first_victory, name: "First Victory", category: :combat, points: 5, order: 1,
                            description: "Defeat an opponent.", criteria: [{ record: :foes_defeated, min: 1 }],
                            rewards: { titles: %w[proven] }
achievement :hundred_victories, name: "A Hundred Victories", category: :combat, points: 20, order: 2, requires: %w[first_victory],
                                description: "Defeat a hundred opponents.", criteria: [{ record: :foes_defeated, min: 100 }],
                                rewards: { items: [{ item: "laurels:medal" }] }
# (hidden: its name is listed, what it asks is not, until it is earned)
achievement :giant_feller, name: "Giant Feller", category: :combat, points: 25, order: 3, hidden: true, first: true,
                           description: "Defeat a great opponent.", criteria: [{ record: :great_foes, min: 1 }]

achievement :wayfarer, name: "Wayfarer", category: :journeys, points: 10, order: 1,
                       description: "Travel two hundred and fifty rooms.", criteria: [{ record: :rooms_travelled, min: 250 }],
                       rewards: { titles: %w[wayfarer] }
achievement :pathfinder, name: "Pathfinder", category: :journeys, points: 15, order: 2,
                         description: "Find fifty different places.", criteria: [{ record: :places_found, min: 50 }],
                         rewards: { titles: %w[pathfinder] }
achievement :laurel_visitor, name: "Among the Laurels", category: :journeys, points: 5, order: 3,
                             description: "Find every room of the Hall of Laurels.",
                             criteria: [{ record: :places_found, min: 3, region: "laurels" }], rewards: { unlocks: %w[laurel_gallery] }
# (unique and world-first: one holder, and the hall of fame remembers who)
achievement :first_of_all, name: "First of All", category: :journeys, points: 50, order: 4, unique: true, first: true, announce: :world,
                           description: "Be the first to find five hundred places.", criteria: [{ record: :places_found, min: 500 }],
                           rewards: { titles: %w[first_of_all] }
# (secret: not listed at all until earned)
achievement :restless, name: "Restless", category: :journeys, points: 10, order: 5, secret: true,
                       description: "Travel five thousand rooms.", criteria: [{ record: :rooms_travelled, min: 5000 }]

achievement :maker, name: "Maker", category: :works, points: 5, order: 1,
                    description: "Make ten items.", criteria: [{ record: :items_made, min: 10 }]
achievement :master_maker, name: "Master Maker", category: :works, points: 30, order: 2, requires: %w[maker],
                           description: "Make two hundred and fifty items.", criteria: [{ record: :items_made, min: 250 }],
                           rewards: { titles: %w[master_maker] }
achievement :gatherer, name: "Gatherer", category: :works, points: 10, order: 3,
                       description: "Gather a hundred resources.", criteria: [{ record: :resources_gathered, min: 100 }]
achievement :builder, name: "Builder", category: :works, points: 10, order: 4,
                      description: "Build a structure.", criteria: [{ record: :structures_built, min: 1 }]
# (repeatable: every five tasks, up to ten times, a medal each time)
achievement :dependable, name: "Dependable", category: :works, points: 5, order: 5, repeatable: { max: 10 },
                         description: "Complete five tasks. It can be earned ten times.", criteria: [{ record: :tasks_completed, min: 5 }],
                         rewards: { items: [{ item: "laurels:medal" }] }
# (staff-reviewed: when the criteria are met, staff approve or deny it)
achievement :settlement_founder, name: "Settlement Founder", category: :works, points: 40, order: 6, review: true, hall: true,
                                 description: "Build ten structures that staff agree make a settlement.",
                                 criteria: [{ record: :structures_built, min: 10 }]

achievement :first_earnings, name: "First Earnings", category: :fortune, points: 5, order: 1,
                             description: "Earn a hundred in money.", criteria: [{ record: :money_earned, min: 100 }]
achievement :magnate, name: "Magnate", category: :fortune, points: 40, order: 2, requires: %w[first_earnings],
                      description: "Earn a hundred thousand in money.", criteria: [{ record: :money_earned, min: 100_000 }],
                      rewards: { titles: %w[magnate] }
achievement :proprietor, name: "Proprietor", category: :fortune, points: 15, order: 3, any: true,
                         description: "Buy a property or found a business.",
                         criteria: [{ record: :properties_bought, min: 1 }, { record: :businesses_founded, min: 1 }]

achievement :good_company, name: "Good Company", category: :renown, points: 5, order: 1,
                           description: "Hold twenty-five conversations with others present.", criteria: [{ record: :conversations, min: 25 }]
achievement :for_the_cause, name: "For the Cause", category: :renown, points: 20, order: 2,
                            description: "Earn a hundred points of war contribution.", criteria: [{ record: :war_contribution, min: 100 }]
achievement :well_rounded, name: "Well Rounded", category: :renown, points: 15, order: 3,
                           description: "Earn First Victory, Wayfarer and Maker.",
                           criteria: [{ achievements: %w[first_victory wayfarer maker] }], rewards: { items: [{ item: "laurels:wreath" }] }
# (account-wide: earned once for every character of the account)
achievement :laureate, name: "Laureate", category: :renown, points: 0, order: 4, scope: :account,
                       description: "Reach a hundred achievement points.", criteria: [{ points: 100 }], rewards: { titles: %w[laureate] }
# (staff-given: roleplay and world-level feats; nothing earns it automatically)
achievement :storyteller, name: "Storyteller", category: :renown, points: 25, order: 5, manual: true, hall: true,
                          description: "Given by staff for roleplay others remember.", rewards: { titles: %w[storyteller] }

# (seasonal: earned again each season, from that season's records)
achievement :seasons_best, name: "Season's Best", category: :seasons, points: 20, order: 1, season: true,
                           description: "Defeat fifty opponents in one season.", criteria: [{ record: :foes_defeated, min: 50 }],
                           rewards: { titles: %w[seasons_best] }

# -- leaderboards ----------------------------------------------------------------------------------

leaderboard :victors, name: "Victors", category: :combat, order: 1, source: { record: :foes_defeated }, hall: true,
                      description: "Opponents defeated, for all time."
leaderboard :victors_week, name: "Victors of the Week", category: :combat, order: 2, source: { record: :foes_defeated }, period: :weekly
leaderboard :victors_season, name: "Victors of the Season", category: :combat, order: 3, source: { record: :foes_defeated }, period: :season,
                             min_participants: 3
leaderboard :travellers, name: "Far Travelled", category: :travel, order: 1, source: { record: :places_found }, minimum: 10
leaderboard :hall_visitors, name: "Friends of the Hall", category: :travel, order: 2, source: { record: :rooms_travelled }, region: "laurels",
                            description: "Distance travelled within the Hall of Laurels."
leaderboard :makers, name: "Makers", category: :works, order: 1, source: { record: :items_made }
leaderboard :builders, name: "Builders", category: :works, order: 2, source: { record: :structures_built }
leaderboard :earners, name: "Earners of the Month", category: :fortune, order: 1, source: { record: :money_earned }, period: :monthly
leaderboard :laurels, name: "Laurels", category: :renown, order: 1, source: { achievements: :points }, ties: :earliest,
                      description: "Achievement points. Ties go to whoever got there first."
leaderboard :houses, name: "Laurels by Account", category: :renown, order: 2, source: { achievements: :points }, subject: :account
leaderboard :war_effort, name: "War Effort", category: :war, order: 1, source: { record: :war_contribution }, subject: :faction
leaderboard :musters, name: "Musters", category: :war, order: 2, source: { faction: :members }, subject: :faction,
                      description: "Factions by the number of their members."
leaderboard :holdings, name: "Holdings", category: :war, order: 3, source: { faction: :territories }, subject: :faction

# -- seasons ---------------------------------------------------------------------------------------

# (no dates: staff start and end it; give it `starts:` and `ends:` and it runs by itself)
ranking_season :first_laurels, name: "The First Laurels", description: "The first season of the Hall."
