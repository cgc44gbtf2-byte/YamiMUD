# Property ownership and real estate

*(1.0.0)* Who owns which rooms, and what that lets them do there. A property is one room, or several connected rooms, of a property type: a house, an apartment, a shop, a warehouse, a farm, a mine, a guild hall, a hangar, a dock, vacant land, or anything else a game names. It has owners, a price, rent and an appraisal. It also has roles and permissions, keys and codes, furnishings, remodelling, tiers, taxes, maintenance, an account and a history.

The system is pure Ruby, optional, classless and genre-independent. Every type, tier, category, template and policy is a definition. Without definitions it is dormant, and a game without the `property` pack is exactly as it was.

**Ownership is not sovereignty.** A territory decides what may be done on its land (see [TERRITORY.md](TERRITORY.md)). A change of a territory's controller never touches the properties inside it. Precedence is fixed: the world first, then territories from the outermost in, then the property. This system has no full construction, siege or warfare features.

- [Enabling](#enabling)
- [Definitions](#definitions)
- [Owners](#owners)
- [Real estate](#real-estate)
- [Transactions](#transactions)
- [Leases](#leases)
- [Permissions](#permissions)
- [Security](#security)
- [Furnishing](#furnishing)
- [Remodelling](#remodelling)
- [Taxes and maintenance](#taxes-and-maintenance)
- [Integration](#integration)
- [Persistence](#persistence)
- [Commands](#commands)
- [Configuration](#configuration)
- [Script API](#script-api)
- [Events](#events)
- [GMCP](#gmcp)
- [Studio](#studio)
- [Tests](#tests)

## Enabling

To enable the system, add the `property` pack to `game.content_packs`. Put it after `economy`, and after `territory` if you use that. The pack demonstrates the system on **Tanners' Lane** (`estates:*`):

| Property | Type | What it shows |
|---|---|---|
| Rose Cottage | house, two rooms | tiers, extensions, furniture, a weekly lease |
| The Corner Shop | shop | premises for a business (a counter makes the room `premises`) |
| The Old Warehouse | warehouse | storage |
| The Coach House | garage | parking vehicles and stabling mounts |
| The Empty Plot | vacant land | building rooms on land |

The estate office's clerk (`estates:agent`) is an agent. Properties are bought on the spot, or anywhere with `buy_at: :agent` when an agent is present.

`property.enabled: false` keeps definitions and saved state but switches the system off. So does `property_policy enabled: false`.

## Definitions

Packs declare definitions with `Property::PackDSL`. Builders refine them as global records in the Studio, where they can add, change or disable a definition (`enabled: false`). Each kind also has `configure_<kind>` and `remove_<kind>`.

| Kind | DSL | Record |
|---|---|---|
| property type | `property_type` | `property_type` |
| property | `property` | `property` |
| tier | `property_tier` | `property_tier` |
| furnishing category | `furnishing_category` | `furnishing_category` |
| lease template | `lease_template` | `lease_template` |
| service (utilities, insurance, licences) | `property_service` | `property_service` |
| remodelling template | `remodel_template` | `remodel_template` |
| policy | `property_policy` | `property_policy` (id `default`) |

Hooks: `property_condition :name { |ctx| true/false }` defines custom roles (`condition:<name>`). `property_access :name { |ctx| true/false }` defines custom ways in, alongside the built-in `key`, `code` and `guest`.

```ruby
property_type :house, name: "House", category: :residential, max_rooms: 4, storage: 60, furnishing: 10, price: 400, rent: 25,
                      tiers: %w[modest improved fine], remodels: %w[rename_room extension demolish], lease: :weekly,
                      services: %w[utilities insurance],
                      tax: { rate: 1, every: 24, grace: 48, to: :territory, exempt: %w[gov] },
                      maintenance: { amount: 2, every: 24, grace: 48, failures: { condition: -10 } }
property :rose_cottage, type: :house, name: "Rose Cottage", rooms: %w[estates:cottage estates:cottage_loft],
                        entrances: %w[estates:cottage:south], tier: :modest, listed: true, price: 400
```

A room belongs to at most one property, and a property's rooms must be connected. Entrances (`area:room:direction`) are the exits from outside. When none are given, every exit leading out counts as an entrance. Validation reports overlaps, gaps, unknown references and shares that don't add up to 100.

A property's own fields override its type's: price, rent, appraisal, storage, furnishing, max_rooms, tax, maintenance, services, roles and access. `attrs` holds anything else a game wants to keep with it.

## Owners

Owners are references, each holding a share. Shares add up to 100.

| Reference | Who |
|---|---|
| `c:<character id>` | a player character |
| `npc:<id>` | an NPC (by prototype or id) |
| `faction:<id>` | a faction: its members act for it |
| `org:<name>` | an organisation (a guild, through the territory system's membership) |
| `biz:<id>` | a business: its owners act for it, and its account pays |
| `gov:<id>` | a government, often exempt from tax |

Ownership comes about in several ways:
- **Purchase:** buying a listing, an offer or an auction.
- **Grant:** by staff, or by a script with `properties.grant!`.
- **Transfer:** a gift, or shares passed on (`property transfer rose to bob share 25`).
- **Inheritance:** a script calls `transfer!` or `grant!`.
- **Release:** back to unowned.

Changing owners clears the listing, offers, guests, roles, groups, custom permissions and the code. It also voids a lease offer the old owners made (a tenant's sublease offer stands), ends a running auction with its highest bid paid back, turns every key (keys carry a version), resets the charges' due dates to a period from now, and [holds the belongings](#real-estate) of everyone who may no longer take them out.

A share changing hands without a complete change of owners (`property transfer rose to bob share 25`) is reconciled at once:
- Anyone left owning no share loses what came with it. The locks change: no key says whose it is, so every key is replaced, and the code is cleared. Their own role, group places and invitation go too.
- Whatever they, or anyone else who may no longer take things out, left there is held for them.
- A listing, offer or auction started by someone who may no longer sell is withdrawn, or called off with its bid paid back. So is a lease offer whose maker may no longer let the property. Listings by staff, or from the property's definition, stand.

Some decisions need the majority share, exactly as configured (`majority`, 51 by default): selling, listing, offering, auctioning, upgrading, setting a role's permissions, and appointing or dismissing managers. However many owners there are, nobody below it qualifies. Three owners holding 40, 30 and 30 have no majority owner, until shares change hands. Smaller shareholders are co-owners: they still use and manage the property, but can't sell it.

## Real estate

Properties change hands in these ways:

- **Buying a listing:** `property buy rose`. The price goes to the owners, split by their shares. If there are no owners, it goes to the territory or out of the economy.
- **Selling:** `property sell rose for 500` lists it, and `property unlist rose` takes it off the market.
- **Private offers:** `property offer rose to bob for 450`, then `property accept rose`. Offers expire after `offer_hours`.
- **Auctions:** `property auction rose from 300 [hours 24]`. Each bid is held in escrow (`t:property_escrow`). The outbid bidder is refunded at once, and the highest bid wins at the end. If nobody bids, the auction ends quietly.
  - While an auction runs, nothing else can sell the property: listing, offers, accepting an earlier offer, buying, and transferring shares are all refused.
  - If the owners change anyway (a grant by staff or a script, release, or removal), the auction ends and the highest bid goes back to its bidder. Staff may cancel an auction with bids; the bid is paid back the same way.
  - An auction started by someone who may no longer sell (shares given away, a rank lost) is called off when it is next bid on or ends, with its bid paid back. A listing is checked the same way when someone buys.
  - Settlement is one transaction with operation ids of its own. If it fails, nothing is paid, the owners don't change and the auction stays (its `failed` note says why) until a later sweep settles it. A restart never settles it twice.
- **Fees:** the policy's `fee` (a percentage) and `agent_fee` are taken from the price. They go to `fee_to`: `territory` (the treasury of the territory the property is in), a named treasury, or `none` (out of the economy).

Every transaction is all or nothing ([Transactions](#transactions)). `before_property_purchase` can cancel a purchase. Two buyers cannot both buy a property, and a repeated operation is never paid twice.

**Belongings are never destroyed.** When owners change, a lease ends or staff remove a property, everything left there by someone who may no longer take it out is marked as held for them. That covers loose items, furniture, and items inside containers at any depth.
- Nobody else may take a held item, a container holding one, or anything out of a held container. Nobody may put things into someone else's held container.
- The protection reads only the items' own marks. It holds after the property is removed, and while the property system is switched off.
- Stacks marked for different people never merge (gear's `stack_apart`).
- The owner gets held items back with `property reclaim` from anywhere, or by picking them up. Anything inside that is held for someone else stays behind.

## Transactions

Every change that moves money, ownership, items or rooms is one economy unit, using the economy's own guard and rollback (`economy.atomic`, `guard`, `on_rollback`, `after_commit`). If anything in it fails, even after the owners have already changed, everything is put back:
- the money
- the property's state: owners, listing, offers, auction, lease, roles, groups, permissions, keys, furniture records, jobs, history and statement
- held belongings
- the audit log
- every item touched: its marks, `no_take`, and where it was
- every person it moved (shown out, or out of a room taken away)
- every room changed: name, description, attributes, flags, exits and doors. Rooms the change created are removed. Rooms it removed come back: the same room, in its area and the world's index, with the ways into it from other rooms, what was in it (furniture included) and who was there
- refunds: items made for a refund are unmade, and reserved materials go back into escrow

Removing a property is one unit too: refunds, the lease's end, owners, belongings, the rooms it added, the people in it and its definition record either all happen or none do. Definitions are rebuilt only once it has committed.

Events about the change are published only once the outermost unit has committed. A property change inside a script's own `economy.atomic` announces nothing if that unit fails. The cancellable `before_` events are published at once.

## Leases

Lease templates set the period (in hours), the number of periods (0 means open-ended), the deposit (in multiples of the rent), grace, a late fee, renewal, subletting, and `evict_after` (how many periods in arrears before eviction).

- `property lease rose to bob for 25 [every 168] [periods 4] [deposit 25]` offers the lease, and `property rent rose` accepts it.
- An offer is checked again when it is accepted. Whoever made it must still have the `tenants` permission (an offline offerer is checked as saved), and the property must still be owned and unleased. An offer the old owners made is void once the owners change. A sublease offer needs the very lease it was made under, still sublettable and not yet sublet, with its maker still the tenant. An offer that fails the check is withdrawn and nothing is paid.
- When the tenant accepts, the deposit goes into escrow and the first rent is paid. After that, rent is paid each period, exactly once, from the tenant's wallet (or purse while offline).
- Late rent adds the late fee to what is owed. After `evict_after` periods in arrears, the tenant is evicted.
- A lease ends by expiring, by `property lease rose end` (the tenant gives it up, or the owners end it), or by `property lease rose evict`. The owners can only evict a tenant who is in arrears.
- When a lease ends, the deposit is returned less anything owed, the tenant is shown out, and their belongings are held for them.
- A tenant may sublet only where the template allows it (`sublease: true`). The subtenant pays the tenant.
- While a property is leased, its owners keep only `tenants`, `finances` and `sell`. The tenant has the run of it.

## Permissions

There are 16 permissions: `enter invite doors storage deposit withdraw furnish install business craft extract park mounts remodel tenants finances sell`.

| Role | By default |
|---|---|
| owner | everything |
| co_owner | everything but `sell` |
| manager | everything but `remodel` and `sell` |
| tenant | the use of it, but not `remodel`, `tenants`, `finances` or `sell` |
| subtenant | enter, doors, storage, deposit, withdraw, craft, park, mounts |
| employee | enter, doors, storage, deposit, business, craft |
| member (of an owning faction, organisation or business) | enter, doors, storage, deposit, craft |
| guest | enter |
| public | nothing |

- Types and properties can override a role's permissions (`roles:`). Owners can too: `property permissions rose guest enter,storage`, or `default` to reset.
- Custom groups: `property group rose friends add bob`, then `property group rose friends perms enter,deposit`.
- Roles: `property role rose bob manager|employee|none`.
- Nobody below the majority can give more than they have. A manager or co-owner can't give a group, or a role they appoint, any permission they don't hold themselves, nor `sell`. Joining a group that has more is refused too. Only the majority appoints or dismisses managers, and a manager can't change their own role.
- Every change is checked in full before anything changes. A refused change leaves no half-made group behind.
- Conditions: `condition:<id>` roles from `property_condition` hooks.

World and territory rules always come first. If a territory forbids crafting, a property in it cannot allow it. Staff (the policy's `staff_role`) pass every check.

## Security

Entering takes a role, an invitation, a key, the code, or a custom access hook.

- **Guests:** `property invite bob to rose [hours 4]` and `property revoke bob from rose`. An invitation lasts `guest_hours`.
- **Keys:** `property key rose` makes a key, up to `keys` per property. Only the `doors` permission can make keys. `property rekey rose` changes the locks, so every old key stops working.
- **Codes:** `property code rose set 1234` sets the code, and `property code rose 1234` enters it. A correct code lets you in for `code_minutes`. Codes are stored salted and hashed.
- **Doors:** a property's doors open, close, lock and unlock (`property lock rose`, or the usual door commands) for those with `doors` or a valid key.

Every way in is checked: walking, driving a vehicle, riding (vehicles need `park`), companions (`mounts`), alternate entrances, and arrivals by teleport, script or summons. Any arrival that wasn't checked on the way is turned back, unless the type allows teleporting in (`teleport: true`).

## Furnishing

Furnishing categories name the items that may furnish a property. They do this by prototype (`items`) or by tag (`tags`, read from the item's `furniture` property or prop). Each category also sets the slots each piece takes, a per-property maximum (`max`), and the room flags it gives (`flags`).

- `property furnish bed` places the very item you carry, never a copy, and it can't then be picked up (`no_take`).
- `property unfurnish bed` returns it to you, and its flags go with it. A flag a builder set on the room is never removed.
- Capacity is the type's `furnishing`, plus the tier's bonus, plus refits. The pack's flags give functional benefits: a bed makes `bed`, a workbench `workshop`, a counter `premises` (for businesses), stalls `stable`.
- Storage (`storage` capacity) counts every item kept in the property, including what containers hold (furniture and fixtures themselves don't count). Dropping and putting things into a container both count against it.
- Leaving things needs `deposit`, and taking them needs `withdraw`. Containers standing in the property also need `storage`, both ways. A bag someone carries is theirs.
- If a piece of furniture is destroyed, the property forgets it.

## Remodelling

Remodel templates set the action, the cost, any materials and `requires` conditions, the time it takes (`seconds`), and whether the territory's `construction` policy must allow it (`permit`, true by default).

| Action | What it does |
|---|---|
| `rename` / `describe` | a room's name or description |
| `environment` | room attributes (lighting, indoors...) |
| `extension` | builds a new room in a free direction (`property expand east Pantry`), linked both ways, within `max_rooms` |
| `remove_extension` | takes down an added room. Its contents and occupants move to the room it joined, and it is refused if it would cut off other rooms |
| `connect` | knocks through between two of the property's rooms |
| `door` | hangs a door between two of its rooms. Entrances belong to the builders |
| `storage` / `furnishing` | adds capacity |

Work that takes time is queued and completed by the sweep, and the queue survives restarts.
- **Payment:** the money is held in escrow when the work is ordered, and paid on (to the template's `to`, or out of the economy) only when the work is done.
- **Materials:** the very units the work needs are reserved when it is ordered. They are split off their stacks and put in the economy's escrow (the vault), inside the order's unit. Reserved units are nobody else's, so two jobs can never spend the same materials, even inside one larger unit. When the work is done they are used up, once its unit has committed. When it is cancelled, the same units come back. If a unit fails, the vault puts them back where they were. Nothing is lost and nothing is made.
- **Checked again at completion:** whoever ordered the work must still have the authority (`remodel`, or the majority for an upgrade; an offline character is checked as saved), and the territory's construction policy must still allow it. The work must also still fit the property (say, a builder may have used that direction since).
- **If the check fails:** nothing changes, the money goes back to whoever paid, and the materials go back to them, or are held for them in the property while they are offline. This raises `property_remodel_failed`, with `refunded`.
- Work done at once that can't be done is simply refused.
- Work saved by earlier versions has no escrowed payment, so cancelling it refunds no money. Its materials were used up when it was ordered, so a cancellation makes them again; if that unit then fails, they are unmade.

**Tiers** (`property upgrade rose`) are configurable steps, with rank, cost, materials, time and requirements. Each tier adds rooms, storage, furnishing, occupancy, a value multiplier, security, access methods and facilities.

## Taxes and maintenance

Charges are paid from the property's account. Owners fund it with `property finances rose deposit 50` and draw on it with `withdraw` (which needs `finances`).

| Charge | Defined by | Paid to |
|---|---|---|
| tax | `tax: { rate: % of the appraisal \| amount:, every:, grace:, to:, exempt: }` | the territory's treasury by default (`to: :territory`) |
| maintenance | `maintenance: { amount:, every:, grace:, failures: { condition: -10 } }` | out of the economy |
| services | `property_service` (utilities, insurance, licences) | their `to` treasury, or out of the economy |

- Every period is charged once. Each charge has its own operation id, so a restart, a hot reboot or a crash after payment never charges twice. New owners' charges fall due one period after they take over.
- If a charge goes unpaid past its grace period, failures apply. For maintenance, the property's condition falls, and the appraisal falls with it. **Insurance** (a service with `covers`) pays failed maintenance up to that amount.
- Owner kinds listed in `exempt` pay no tax (in the pack, governments).
- Downtime is not charged unless `downtime_charges` is set. At most `max_catchup` periods are settled at once.
- `property taxes rose`, `property maintenance rose` and `property finances rose` show the charges and the statement.

## Integration

- **Territories:** a territory's policies are checked first for each permission. These include entry, construction, crafting, extraction, machines and parking. Taxes and fees go to its treasury. A change of controller never affects ownership.
- **Economy and businesses:** every payment uses the economy's ledger. A business that owns property pays from its account, and a business's premises check accepts property it owns or leases.
- **Inventory:** storage capacity, deposit and withdraw, and held belongings.
- **Crafting and extraction:** `before_craft`, `before_harvest` and `before_extract` need `craft`, `extract` or `install` (for machines).
- **Vehicles and companions:** `park` and `mounts`.
- **Doors:** the `:before_door` event (actor, room, exit, action, `has_key` mutable) lets properties grant door access.
- **Rooms:** room annotations show the property and its state, and the prompt can include it.
- **Scripts:** NPCs, quests and notes use the script API and events.

## Persistence

- Each property's state is saved in `property/state/<id>.json`. It holds owners, listing, offers, auction, lease, roles, groups, guests, permissions, the code hash, key version, furniture, jobs, charges, condition, history and statement.
- The global document `property/global.json` holds held belongings and the heartbeat, and the audit log is `property/audit.json`.
- Added rooms are saved with their area.
- Writes go through the world's write queue, so state is consistent across restarts and hot reboots.
- The save format (schema 10) is unchanged.

Room → property lookups are indexed. The benchmark (3,000 properties) boots in under half a second. In it, 60,000 room lookups take under 10 ms, 3,000 permission checks about 40 ms, and a full sweep about 12 ms.

## Commands

`property` (by itself, `here`) takes these words:

| Command | |
|---|---|
| `property list [mine\|sale\|auctions\|leased\|<type>]` | properties |
| `property inspect <p>` | its details |
| `property buy <p>` / `sell <p> for <price>` / `unlist <p>` | the market |
| `property offer <p> to <who> for <price>` / `accept <p>` | private sales |
| `property auction <p> from <price> [hours <n>]` / `bid <p> <amount>` | auctions |
| `property transfer <p> to <who> [share <percent>]` | gifts and shares |
| `property lease <p> to <who> for <rent> [every <h>] [periods <n>] [deposit <n>]` / `lease <p> end\|evict` / `rent <p>` | leases |
| `property invite <who> to <p> [hours <n>]` / `revoke <who> from <p>` | guests |
| `property permissions <p> [<role> <perm,...>\|default]` / `role <p> <who> <role>` / `group <p> <name> add\|remove <who>\|perms <perm,...>` | permissions |
| `property lock\|unlock <p>` / `key <p>` / `rekey <p>` / `code <p> <code>\|set <code>\|clear` | security |
| `property furnish <item>` / `unfurnish <item>` | furnishing |
| `property remodel <template> [<direction>] [<text>]` / `expand <direction> [<name>]` / `upgrade <p>` | remodelling and tiers |
| `property taxes <p>` / `maintenance <p>` / `finances <p> [deposit\|withdraw <amount>]` / `history <p>` | money and records |
| `property reclaim` | your held belongings |

The staff command is `propertyadmin assign <p> <owner|none> | list <p> <price> | endlease <p> | repair <p> | delete <p> | validate | audit [p] | sweep`. Staff changes are audited. `delete` shows occupants out, holds their belongings, removes added rooms and disables the definition. Nothing is destroyed.

## Configuration

```yaml
property:
  enabled: true
  commands: {}     # renames: {"property": "home"}
  aliases: {}      # extra aliases: {"property": ["estate"]}
```

The policy (`property_policy`, or the Studio's Policy record) holds:

| Setting | Default | What it controls |
|---|---|---|
| `sweep` | 60 seconds | sweep interval |
| `fee` / `fee_to` / `agent_fee` | | sale fees and where they go |
| `buy_at` | `property` | where buying happens: `property`, `agent` or `anywhere` |
| `agents` | | the agents' prototypes |
| `key` | | the key prototype |
| `recovery_room` | | where people are shown out to when a property has no way out |
| `teleport` | | whether teleporting in is allowed |
| `staff_role` | | the role that passes every check |
| `history_size` / `audit_size` / `statement_size` | | record lengths |
| `offer_hours` / `guest_hours` / `code_minutes` / `auction_hours` | | durations |
| `max_catchup` | | most periods settled at once |
| `downtime_charges` | | whether downtime is charged |
| `majority` | 51 | share needed for majority decisions |
| `keys` | 5 | keys per property |
| `show_in_room` / `announce` / `protocol` | | room annotations, announcements and GMCP |

## Script API

`properties` (`engine.properties`):
- Queries: `property(id)`, `property_at(room)`, `owners_of(id)`, `owned_by(ref)`, `owns?(character, id)`, `permit?(character, perm, room)`.
- Changes: `buy!`, `grant!(by, p, owners)`, `transfer!`, `release!`, `list!`, `offer_lease!`, `accept_lease!`, `end_lease!`, `invite!`, `set_role!`, `furnish!`, `remodel!`, `upgrade!`, `deposit!`, `withdraw!`.
- Reports: `appraisal(p)`, `capacity(p, what)`, `validate`, `stats_h`.

Changes raise `ValidationError` with a player-facing reason and leave everything as it was.

## Events

All are published after the change commits.

- `before_property_purchase` (cancellable)
- Sales: `property_purchased`, `property_sold`, `property_transferred`, `property_listed`, `property_offered`, `property_auction_started`, `property_bid`, `property_auction_ended`
- Leases: `property_lease_offered`, `property_leased`, `property_lease_renewed`, `property_lease_expired`, `property_rent_paid`, `property_rent_late`, `property_rent_due`, `property_evicted`
- Access: `property_entered`, `property_access_denied`, `property_guest_invited`, `property_guest_revoked`, `property_rekeyed`, `property_permissions_changed`
- Furnishing: `before_property_furnish`, `property_furnished`, `property_unfurnished`
- Remodelling: `before_property_remodel`, `property_remodeled`, `property_remodel_failed`, `property_expanded`, `property_upgraded`
- Charges: `property_tax_paid`, `property_charge_paid`, `property_charge_due`, `property_maintenance_failed`
- Other: `property_belongings_reclaimed`, `property_deleted`

## GMCP

`Property.Here` is sent on entering a room: `{ room, property: { id, name, type, state, owners, roles, permissions } | null }`. `owners` is a list of owner references, and `roles` and `permissions` are the receiving character's own. `property` is `null` outside any property.

## Studio

The **Property** tab has four views:
- **Properties:** filter by type and state, then open a property to see its rooms, entrances, permissions, charges, furniture, statement and history. Admins can also assign, release, list, unlist, end a lease, set permissions, add or remove rooms, repair and remove.
- **Definitions:** every kind, with the policy and the default permissions.
- **Validation**
- **Audit:** admins only.

The room inspector shows the room's property and lets admins add the room to one. Builders can read; changes are for admins, and every change is audited with who made it.

## Tests

`test/integration/test_property*.rb` covers:
- the market, rollback and access (`test_property.rb`)
- leases (`_leasing`)
- furnishing, storage, remodelling and tiers (`_furnishing`)
- taxes, maintenance, insurance and restarts (`_upkeep`)
- concurrency, persistence, safe removal, validation and the 3,000-property benchmark (`_hardening`)
- the Studio (`_studio`)
- the final hardening (`_final`): rooms, occupants and furniture restored when a removal fails, refunds unmade, deletion all or nothing, materials reserved and conserved, partial transfers reconciled
- the hardening regressions (`_regressions`): majority and escalation, auctions and escrow, rollback after the owners changed, nested belongings and storage, pending offers and work
