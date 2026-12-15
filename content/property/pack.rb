# frozen_string_literal: true

# Property ownership and real estate (docs/PROPERTY.md). This pack switches
# the property system on with a small, genre-neutral set, demonstrated on
# Tanners' Lane (an area of this pack): Rose Cottage (a two-room house with
# tiers and room to extend), the Corner Shop (premises for a business), the
# Old Warehouse, the Coach House (vehicles and mounts), an empty plot, and
# the estate office where the clerk sells them. Keys, codes, guests,
# furniture that gives a room what it is for (a bed, a workbench, a
# counter, a stall), leases with deposits, taxes to the territory the lane
# is in, maintenance and insurance.
#
# It works with any other packs: with `economy`, prices are in its
# currency; with `territory`, taxes go to the territory's treasury and its
# construction policy governs remodelling; with `vehicles`, the Coach House
# parks them. A game renames, removes or adds anything here
# (configure_property_type, remove_property... or records in the Studio's
# Property tab) and sets its own property_policy. Without this pack, or
# with every definition removed, the system stays dormant.

property_policy fee: 2, fee_to: "territory", buy_at: :property, agents: %w[estates:agent], key: "estates:key", keys: 5,
                guest_hours: 24, code_minutes: 10, auction_hours: 24

# -- what can furnish a property ----------------------------------------------------------------
furnishing_category :furniture, name: "Furniture", tags: %w[furniture], slots: 1
furnishing_category :beds, name: "Beds", tags: %w[bed], slots: 2, max: 4, flags: %w[bed]
furnishing_category :lighting, name: "Lighting", tags: %w[lighting], slots: 1
furnishing_category :storage, name: "Storage", tags: %w[storage], slots: 1
furnishing_category :workstations, name: "Workstations", tags: %w[workstation], slots: 3, max: 2, flags: %w[workshop]
furnishing_category :counters, name: "Counters", tags: %w[counter], slots: 2, max: 1, flags: %w[premises]
furnishing_category :stables, name: "Stalls", tags: %w[stable], slots: 2, flags: %w[stable]

# -- tiers ----------------------------------------------------------------------------------------
property_tier :modest, name: "Modest", rank: 1
property_tier :improved, name: "Improved", rank: 2, cost: { amount: 200 }, materials: { "estates:plank" => 5 }, seconds: 3600,
                         rooms: 1, storage: 40, furnishing: 4, value: 1.3, security: 1
property_tier :fine, name: "Fine", rank: 3, cost: { amount: 600 }, materials: { "estates:plank" => 20 }, seconds: 7200,
                     rooms: 3, storage: 120, furnishing: 10, occupancy: 6, value: 1.8, security: 2, access: %w[code]

# -- leases and services ------------------------------------------------------------------------------
lease_template :weekly, name: "Weekly lease", period: 168, periods: 4, deposit: 1, grace: 24, late_fee: 5, renew: true, evict_after: 2
lease_template :lodging, name: "Lodging", period: 24, periods: 0, deposit: 1, grace: 12, late_fee: 1, sublease: true, evict_after: 3
property_service :utilities, name: "Water and light", kind: :utility, amount: 1, every: 24
property_service :insurance, name: "Insurance", kind: :insurance, amount: 2, every: 24, covers: 50, to: "lane_insurers"
property_service :trade_licence, name: "Trade licence", kind: :business, amount: 3, every: 24, to: "lane_guild"

# -- remodelling ----------------------------------------------------------------------------------------
remodel_template :rename_room, name: "Rename a room", action: :rename, permit: false
remodel_template :describe_room, name: "Describe a room", action: :describe, permit: false
remodel_template :brighten, name: "Better lighting", action: :environment, attrs: { lighting: 80 }, cost: { amount: 20 }
remodel_template :extension, name: "Build an extension", action: :extension, cost: { amount: 150 }, materials: { "estates:plank" => 10 },
                             seconds: 1800, room_name: "A new room", room_description: "A plain new room, still smelling of sawdust.",
                             attrs: { indoors: true }
remodel_template :demolish, name: "Take down an extension", action: :remove_extension, cost: { amount: 50 }, seconds: 600
remodel_template :connect_rooms, name: "Knock through", action: :connect, cost: { amount: 60 }, materials: { "estates:plank" => 2 }
remodel_template :add_door, name: "Hang a door", action: :door, cost: { amount: 25 }, materials: { "estates:plank" => 2 }
remodel_template :shelving, name: "Shelving", action: :storage, amount: 40, cost: { amount: 40 }
remodel_template :refit, name: "Refit", action: :furnishing, amount: 4, cost: { amount: 60 }

home = %w[rename_room describe_room brighten extension demolish connect_rooms add_door shelving refit].freeze
upkeep = { tax: { rate: 1, every: 24, grace: 48, to: :territory, exempt: %w[gov] },
           maintenance: { amount: 2, every: 24, grace: 48, failures: { condition: -10 } } }.freeze

# -- kinds of property (residential, commercial, industrial, agricultural, military, recreational...) -------
property_type :house, name: "House", category: :residential, max_rooms: 4, storage: 60, furnishing: 10, price: 400, rent: 25,
                      tiers: %w[modest improved fine], remodels: home, lease: :weekly, services: %w[utilities insurance], **upkeep
property_type :apartment, name: "Apartment", category: :residential, max_rooms: 2, storage: 30, furnishing: 6, price: 200, rent: 12,
                          tiers: %w[modest improved], remodels: %w[rename_room describe_room brighten], lease: :lodging, **upkeep
property_type :mansion, name: "Mansion", category: :residential, max_rooms: 20, storage: 300, furnishing: 40, price: 5000, rent: 200,
                        tiers: %w[modest improved fine], remodels: home, lease: :weekly, services: %w[utilities insurance], **upkeep
property_type :shop, name: "Shop", category: :commercial, max_rooms: 3, storage: 120, furnishing: 8, price: 600, rent: 35,
                     furnishings: %w[furniture lighting storage counters], remodels: home, lease: :weekly,
                     services: %w[utilities trade_licence], **upkeep
property_type :market_hall, name: "Market hall", category: :commercial, max_rooms: 8, storage: 300, furnishing: 20, price: 2500, **upkeep
property_type :workshop, name: "Workshop", category: :industrial, max_rooms: 3, storage: 150, furnishing: 10, price: 500,
                         furnishings: %w[furniture lighting storage workstations], remodels: home, lease: :weekly, **upkeep
property_type :warehouse, name: "Warehouse", category: :industrial, max_rooms: 4, storage: 400, furnishing: 4, price: 300, rent: 20,
                          furnishings: %w[storage lighting], remodels: %w[rename_room shelving extension demolish], lease: :weekly, **upkeep
property_type :farm, name: "Farm", category: :agricultural, max_rooms: 12, storage: 200, furnishing: 12, price: 800, **upkeep
property_type :mine, name: "Mine", category: :industrial, max_rooms: 6, storage: 200, furnishing: 4, price: 1200, **upkeep
property_type :guild_hall, name: "Guild hall", category: :organisational, max_rooms: 10, storage: 250, furnishing: 30, price: 3000, **upkeep
property_type :garage, name: "Coach house", category: :vehicles, max_rooms: 2, storage: 40, furnishing: 6, price: 250, rent: 15,
                       furnishings: %w[storage lighting stables], remodels: %w[rename_room brighten extension demolish], lease: :weekly,
                       roles: { tenant: %w[enter doors storage deposit withdraw park mounts furnish] }, **upkeep
property_type :inn, name: "Inn", category: :hospitality, max_rooms: 12, storage: 150, furnishing: 30, price: 2000, lease: :lodging, **upkeep
property_type :dock, name: "Private dock", category: :vehicles, max_rooms: 2, storage: 80, furnishing: 4, price: 900, **upkeep
property_type :land, name: "Vacant land", category: :land, max_rooms: 6, storage: 20, furnishing: 2, price: 150,
                     remodels: %w[rename_room describe_room extension demolish], tax: upkeep[:tax]

# -- Tanners' Lane -------------------------------------------------------------------------------------
property :rose_cottage, type: :house, name: "Rose Cottage", rooms: %w[estates:cottage estates:cottage_loft],
                        entrances: %w[estates:cottage:south], tier: :modest, listed: true, price: 400,
                        description: "A thatched two-room cottage with a loft."
property :corner_shop, type: :shop, name: "The Corner Shop", rooms: %w[estates:shop], entrances: %w[estates:shop:west], listed: true,
                       description: "A shopfront on the lane, fit for a business."
property :old_warehouse, type: :warehouse, name: "The Old Warehouse", rooms: %w[estates:warehouse], entrances: %w[estates:warehouse:north],
                         listed: true, price: 300
property :coach_house, type: :garage, name: "The Coach House", rooms: %w[estates:garage], entrances: %w[estates:garage:east], listed: true
property :empty_plot, type: :land, name: "The Empty Plot", rooms: %w[estates:plot], listed: true
