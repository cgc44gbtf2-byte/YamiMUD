# frozen_string_literal: true

# Territorial claims and sovereignty (docs/TERRITORY.md). This pack switches
# the territory system on with a small, genre-neutral set, demonstrated in
# The Marches (an area of this pack): a region held by the Wardens, the
# walled town of Highwater inside it (an entry fee for outsiders, no
# fighting among players, its keep for its own people), a protected
# shrine nobody may claim or fight in, the Wildwood for sale, and open
# fields where anyone may found a homestead and grow it room by room
# (with upkeep, paid from its treasury, or it falls into abandonment).
#
# It works with any other packs. With `economy`, costs, fees and upkeep
# are in its currency; with `extraction`, the policies' extraction rules
# (and royalties) apply to deposits in claimed land. A game renames,
# removes or adds anything here (configure_territory_type,
# remove_territory... or records in the Studio's Territory tab) and sets
# its own territory_policy. Without this pack, or with every definition
# removed, the system stays dormant.

territory_policy sweep: 60, member_standing: 200, officer_ranks: %w[Captain Marshal],
                 defaults: { claims: :members, construction: :members, machines: :members }

# -- kinds of territory, outermost first ------------------------------------------------------
territory_type :region, name: "Region", level: 1, claimable: false, controllers: %w[faction org alliance],
                        description: "A great stretch of land under one authority.",
                        policies: { claims: :public }

territory_type :sanctuary, name: "Sanctuary", level: 2, claimable: false,
                           description: "A place no one may hold, where no one may fight.",
                           policies: { combat: :none, pvp: :none, hunting: :none, abilities: :none, claims: :none }

territory_type :estate, name: "Estate", level: 2, parents: %w[region], cost: { amount: 50 }, limit: 3,
                        description: "A tract of land a single holder may buy or claim.",
                        upkeep: { amount: 5, every: 24, grace: 24, failures: { influence: -10, suspend_after: 2, abandon_after: 4 } },
                        policies: { extraction: :members, hunting: :members }

territory_type :settlement, name: "Settlement", level: 3, foundable: true, contiguous: true, max_rooms: 12,
                            parents: %w[region estate], cost: { amount: 25 }, expand_cost: { amount: 10 }, materials: { "marches:survey_stake" => 1 },
                            description: "A settlement, founded where a holder stands and grown room by room.",
                            upkeep: { amount: 2, every: 24, grace: 24, failures: { influence: -10, stability: -5, suspend_after: 2, abandon_after: 4 } },
                            stats: { influence: 20, stability: 40 },
                            rules: [{ on: "territory_upkeep_paid", stat: "stability", amount: 1 },
                                    { on: "territory_upkeep_failed", stat: "prosperity", amount: -5 }],
                            policies: { construction: :members, machines: :members }

territory_type :district, name: "District", level: 4, claimable: false, parents: %w[settlement],
                          description: "A part of a settlement with rules of its own."

# -- the Marches ------------------------------------------------------------------------------------
territory :the_marches, type: :region, name: "The Marches", areas: %w[marches], controller: "faction:wardens", treasury: "wardens",
                        description: "Borderlands the Wardens keep, open to anyone willing to settle them."

territory :highwater, type: :settlement, name: "Highwater", parent: :the_marches, rooms: %w[marches:gate marches:market marches:keep],
                      seat: "marches:keep", controller: "faction:wardens", treasury: "wardens",
                      description: "A walled market town, the Wardens' seat in the Marches.",
                      upkeep: { amount: 0 },
                      policies: { entry: { default: "allow", deny: %w[hostile], fee: { amount: 1 }, exempt: %w[members allies] },
                                  pvp: :none, claims: :none, extraction: :members }

territory :wardens_keep, type: :district, name: "The Wardens' Keep", parent: :highwater, rooms: %w[marches:keep],
                         controller: "faction:wardens", treasury: "wardens",
                         policies: { entry: { default: "deny", allow: %w[members allies permit],
                                              message: "Wardens bar the door: the keep is for their own." } }

territory :quiet_shrine, type: :sanctuary, name: "The Quiet Shrine", parent: :the_marches, rooms: %w[marches:shrine], protected: true,
                         description: "Standing stones no one may claim, and where no one may fight."

territory :wildwood, type: :estate, name: "The Wildwood", parent: :the_marches, rooms: %w[marches:wildwood], price: 40,
                     description: "Old woodland, for sale to whoever can pay."

territory_alliance :river_pact, name: "The River Pact", members: %w[faction:wardens org:ferrymen]
