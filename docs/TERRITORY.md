# Territorial claims and sovereignty

*(1.0.0)* Who governs which part of the world, and what that allows. A territory is a set of rooms with a holder, a state, statistics, policies, a treasury, upkeep and a history. Territories nest: a region holds provinces, a province holds settlements, a settlement holds districts. Two territories of the same level never share a room.

The system is pure Ruby, optional, classless and genre-independent. No kind of territory, ruler or rank is built in: everything is a definition. Without definitions it is dormant, and a game without the `territory` pack is exactly as it was.

Sovereignty is not property. *(1.0.0)* Who owns houses, shops and land is the property system's ([PROPERTY.md](PROPERTY.md)): its permissions ask territories first, its taxes go to their treasuries, and a change of controller never takes property. Who owns a building, a vehicle, a deposit or an item is decided by those systems. A territory decides what may be done in its rooms. Property, construction, bases, warfare and sieges are later systems: the hooks for them are here (see [Later systems](#later-systems)).

- [Enabling](#enabling)
- [Definitions](#definitions)
- [Territories and boundaries](#territories-and-boundaries)
- [Controllers](#controllers)
- [States](#states)
- [Claiming](#claiming)
- [Policies](#policies)
- [Resource rights](#resource-rights)
- [Money](#money)
- [Statistics](#statistics)
- [Upkeep](#upkeep)
- [Diplomacy](#diplomacy)
- [Persistence](#persistence)
- [Security](#security)
- [Commands](#commands)
- [Configuration](#configuration)
- [Script API](#script-api)
- [Events](#events)
- [GMCP](#gmcp)
- [Studio](#studio)
- [Later systems](#later-systems)
- [Tests](#tests)

## Enabling

Add the `territory` pack to `game.content_packs` (best after `economy`, and after `extraction` if you use it). It demonstrates the system in **The Marches** (`marches:*`):

| Territory | Kind | What it shows |
|---|---|---|
| The Marches | region (level 1), the whole area | held by the Wardens (`faction:wardens`); anyone may claim land in it |
| Highwater | settlement (level 3) | an entry fee for outsiders (members and allies pass free), hostile visitors turned away, no fighting between players, extraction for its people |
| The Wardens' Keep | district (level 4) inside Highwater | only the Wardens, their allies (the River Pact) and permit holders may enter |
| The Quiet Shrine | sanctuary, protected | nobody may claim it or fight in it |
| The Wildwood | estate, for sale (40) | buying land |
| the fields | (unclaimed) | anyone may found a settlement (`territory found settlement <name>`) with a survey stake, and grow it room by room |

Settlements cost upkeep (2 a day from their treasury). Unpaid, they lose influence, their policies are suspended after two missed days, and they are abandoned after four.

`territory.enabled: false` keeps definitions and saved state but switches the system off. So does `territory_policy enabled: false`.

## Definitions

Packs declare them (`Territory::PackDSL`). Builders refine them as global records in the Studio, which add, change or disable (`enabled: false`). Each kind has `configure_<kind>` and `remove_<kind>`.

```ruby
territory_type :settlement, name: "Settlement", level: 3, foundable: true, contiguous: true, max_rooms: 12,
                            parents: %w[region estate], cost: { amount: 25 }, expand_cost: { amount: 10 },
                            materials: { "marches:survey_stake" => 1 },
                            upkeep: { amount: 2, every: 24, grace: 24, failures: { influence: -10, suspend_after: 2, abandon_after: 4 } },
                            rules: [{ on: "territory_upkeep_paid", stat: "stability", amount: 1 }],
                            policies: { construction: :members }
territory :highwater, type: :settlement, parent: :the_marches, rooms: %w[marches:gate marches:market marches:keep],
                      controller: "faction:wardens", treasury: "wardens",
                      policies: { entry: { default: "allow", deny: %w[hostile], fee: { amount: 1 }, exempt: %w[members allies] } }
territory_alliance :river_pact, members: %w[faction:wardens org:ferrymen]
territory_policy sweep: 60, member_standing: 200, officer_ranks: %w[Captain]
```

| Record | Fields |
|---|---|
| `territory_type` | `name`, `description`, `level` (0-50; deeper is higher), `claimable`, `foundable`, `parents` (types it may lie in), `contiguous`, `max_rooms`, `requires` (a condition), `cost`, `materials`, `markers`, `min_members`, `adjacent`, `limit` (per controller), `establish` (seconds a claim takes), `price`, `expand_cost`, `upkeep`, `stats`, `policies`, `rules`, `controllers` (kinds allowed), `tags` (underground, underwater, air, space, anything) |
| `territory` | `name`, `description`, `type`, `parent`, `rooms`, `areas`, `zones`, `seat` (where its stores are), `controller`, `state`, `protected`, `price`, `treasury`, `policies`, `stats`, `upkeep`, `requires`, `cost`, `rules`, `tags`. A territory's own fields win over its type's. `controller` and `state` are its starting values: once it has a saved state, changes go through claims, transfers or staff. |
| `territory_alliance` | `name`, `description`, `members` (controllers) |
| `territory_policy` | see [Configuration](#configuration) |

Pack hooks (trusted code; builders never run code):

| Hook | Called with | Returns |
|---|---|---|
| `territory_condition(:id)` | character, territory, topic, api | true to match a `condition:<id>` subject |
| `territory_membership(:kind)` | character, id, api | false, true or a rank name (a controller kind of the pack's own, such as `guild`) |
| `territory_rule(:id)` | territory, event, api | `{stat => change}` (influence rules) |
| `territory_upkeep_rule(:id)` | territory, due, api | the due upkeep, changed; or false to waive this period |

Invalid definitions are left out and reported (Studio, content checker, log): unknown types, parents or hooks, a parent of the same or a deeper level, a parent of a type the child's `parents` doesn't list, circular parents, two territories of one level sharing a room, area or zone, a controller kind nobody defines, malformed policies.

## Territories and boundaries

A territory's rooms are its `rooms`, every room of its `areas`, and every room of the areas in its `zones` (geography zones: continents, regions). Rooms added later (expansion) and rooms given up (contraction) are kept in its state, over its definition. New rooms built in a territory's area belong to it at once.

Finding the territories of a room is a few hash lookups: an index from rooms, areas and zones to territories, rebuilt when boundaries change, with a cache per room cleared when they or the geography change. It doesn't depend on how many territories there are (see [Tests](#tests) for 3,000 territories).

- **Nesting.** `parent` names the territory a territory lies in. Its level must be deeper, and (if its type lists `parents`) its parent's type must be one of them. Expanding never leaves the parent.
- **Contiguous** types grow only into rooms that border them, and never give up a room that would split them. Others may be scattered (enclaves, islands, outposts).
- **Borders** are a territory's rooms with a way out of it. `territory borders` lists them and the neighbours across them; the Studio marks them.
- **Enclaves and subordinates.** A subdivision held by someone other than its parent's holder is shown as held by others within it.
- **Protected** territories (`protected: true`, or the `protected` state) can't be claimed, and nothing of their level or above can be claimed in them. A room flagged `no_claim` (or restricted `no_claim`, or a rule `claims: false` on its area or zone) can't be claimed at all.

## Controllers

A controller is `kind:id`:

| Kind | Members | Who acts for it |
|---|---|---|
| `c:<character id>` | that character | the character |
| `faction:<id>` | characters whose `faction` (or `factions`) property names it, or whose standing reaches `member_standing`; NPCs of that faction | members whose faction rank is among `officer_ranks` |
| `org:<name>` | characters whose `org` (or `orgs`) property names it | members whose `org_rank` is among `officer_ranks` |
| `alliance:<id>` | members of any of its members | anyone who acts for one of its members |
| a pack's kind | its `territory_membership` hook | members whose returned rank is among `officer_ranks` |

`officer_ranks` may also name `faction:<id>:<rank>`. A holder can delegate one territory to officers (`territory delegate`): they govern it (policies, permits, expansion, upkeep, diplomacy) but can't transfer, relinquish or grant within it, or appoint officers. Sovereignty must be given explicitly (`territory delegate <player> in <t> with sovereignty`): it lets an officer transfer and relinquish the territory and grant land within it, never appoint others. A type's `controllers` limits which kinds may hold it. "Unclaimed" means no controller.

## States

| State | Meaning |
|---|---|
| `unclaimed` | nobody holds it; it can be claimed |
| `pending` | a claim is being established (`establish` seconds) |
| `claimed` | held; its policies apply |
| `protected` | can't be claimed; its definition's policies apply |
| `contested`, `occupied`, `disputed` | held, under challenge (for later systems: warfare, sieges, courts) |
| `abandoned` | its holder lost it (upkeep); it can be claimed |
| `restricted` | staff hold it closed; its definition's policies apply |

Valid changes (`Territory::TRANSITIONS`, `api.territories.transitions(state)`):

| From | To |
|---|---|
| unclaimed | pending, claimed, protected, restricted |
| pending | claimed, unclaimed, contested |
| claimed | contested, disputed, occupied, abandoned, unclaimed, protected, restricted |
| protected | unclaimed, claimed, restricted |
| contested | claimed, occupied, disputed, unclaimed |
| occupied | claimed, contested, disputed, unclaimed |
| disputed | claimed, contested, unclaimed |
| abandoned | unclaimed, pending, claimed |
| restricted | unclaimed, claimed, protected |

`change_state!(territory, to, by:, why:)` refuses anything else; staff and `force: true` may make any change. Leaving the held states clears the holder, its officers, permits, offers and policies.

## Claiming

| Method | How |
|---|---|
| unoccupied | `territory claim` where it is: an unclaimed or abandoned territory of a claimable type |
| purchase | `territory claim` on land with a `price` (paid to the treasury of the territory it lies in). Land with a price is always bought: naming another method doesn't skip it |
| marker | the type's `markers`: one must stand in the room |
| founding | `territory found <type> <name>`: a new territory of a foundable type, starting with this room, inside a territory of one of its `parents` |
| negotiated transfer | `territory transfer <t> to <controller> [for <price>]`, then `territory accept <t>` |
| grant | `territory grant <t> to <controller>`: whoever acts for the holder of the territory above (or an officer with sovereignty) gives a subdivision that is unheld or the holder's own. The grantee's kind must be one the type allows, its `limit` (pending claims included) must allow it, and protected, restricted and pending land is never granted, not even by staff (they assign instead) |
| quest, contract | the game's to award: `api.territories.claim!(character, t, method: "quest", requirements: false)` (or `authorized: true`). Refused otherwise |
| admin | staff (`territoryadmin assign`, the Studio) |
| conquest | refused: for warfare, later |

Players choose only `unoccupied`, `purchase` and `marker` (`territory claim ... by <method>`). `grant` and `transfer` are never claims: they go through `territory grant` and `territory transfer`/`accept`.

Requirements, all from definitions: `requires` (any condition: statistics, skills, faction standing or rank, reputation, flags), `cost`, `materials` (used up), `markers`, `min_members` (members of the controller in the world), `adjacent` (must border land the controller holds of that type), `limit`, `establish`. Claiming inside another territory needs its `claims` policy (by default: its members). `before_territory_claim` may refuse any claim. A claim made for a faction, an organisation or an alliance needs someone who acts for it.

Claims are made where the claimant stands. What a claim needs is shown by `territory inspect`.

**All of its land, first.** Before anything is paid, used up or changes hands, a claim (by players, or a game's award) and a grant check every room of the territory: none may be closed to claims (`no_claim`, world rules), lie under protected or restricted land at its level or above, be held by another territory of its level, or lie outside its parent. One protected shrine inside an estate's area means the estate can't be bought, claimed or granted. Staff assignment (`method: "admin"`, `territoryadmin assign`, the Studio) still overrides.

**Claims that take time** (`establish`) are checked again when they complete: the claimant must still act for the controller (a demoted officer's claim for a faction fails), the controller's kind and the type's `limit` must still allow it, none of its land, room by room (named rooms, whole areas, whole zones, rooms added; with or without a `seat`), may have become closed to claims (`no_claim`, world rules), protected, held by another territory of its level or left outside its parent, the `claims` policy of the land around it must still allow it, and `before_territory_claim` is asked again (with `completing: true`). An offline claimant is checked as saved, so restarts and hot reboots change nothing. A claim saved before claimants' names were kept finds its claimant's name from the saved characters (once), and fails safely if there is none. A claim that fails goes back to unclaimed (`territory_claim_failed`; what was paid isn't returned). Pending claims count toward a type's `limit`, so several can't be started at once to pass it.

**Boundaries.** `territory expand [<t>]` adds the room you stand in (it must be free at the territory's level, inside its parent, within `max_rooms`, bordering it if contiguous; `expand_cost`). `territory contract <t>` gives the room up. `territory relinquish <t>` gives up the whole territory: unclaimed again, or gone if it was founded and has no subdivisions. Its treasury stays with the land.

## Policies

What a territory allows, topic by topic:

`entry` (coming in from outside), `passage` (moving within), `extraction`, `machines`, `hunting` (attacking creatures), `harvesting` (gathering from resource nodes), `construction`, `trade` (buying and selling), `vehicles`, `parking`, `combat`, `pvp`, `abilities` (combat actions other than attacks and moves, or the policy's `ability_categories`), `mounts`, `pets` (companions following their owners), `claims` (claiming and founding within it).

A rule is a word or an object:

| Word | Means |
|---|---|
| `public` | everyone |
| `members` | the controller's members |
| `allies` | members and allies (alliances, and agreements that open the topic) |
| `controller`, `none` | only those who act for the controller |

```json
{"default": "deny", "allow": ["members", "allies", "permit", "faction:rangers:Scout"], "deny": ["hostile"],
 "fee": {"amount": 2}, "royalty": {"amount": 1}, "tax": "market_tax", "treasury": "crown",
 "exempt": ["members"], "quota": 50, "reserved": ["quarry_vein"], "message": "The gate is shut."}
```

Subjects: `public`, `controller`, `officers`, `members`, `allies`, `neutral`, `hostile`, `permit` (a permit for the topic), `name:<character>`, `faction:<id>[:<rank>]` (that rank or above), `standing:<faction>:<min>`, `flag:<flag>`, `prop:<key>=<value>`, `role:<role>`, `license:<prototype or flag>`, `condition:<hook>`, or any controller (`org:ferrymen`).

Within a rule: those who act for the controller always may; then a `deny` subject refuses; then an `allow` subject permits; then the `default` (allow). A territory's rule for a topic is its holder's (`territory policy`), else its definition's, else its type's, else the policy's `defaults`, else public.

**Precedence** is fixed, and nothing later undoes an earlier "no":

1. **The world.** A room's `no_<topic>` flag or restriction, or a rule `"<topic>": false` on its area or zone; and every system's own world checks (safe rooms, `no_extraction`, PvP areas). Staff are bound by these too.
2. **Territories, outermost first.** A region, then the province in it, then the settlement. Each may only restrict: a settlement can't allow what its kingdom forbids.
3. **Property** (later).

Staff pass step 2 when `staff_bypass` is on (the default). A territory applies no policy while it is unclaimed, pending or abandoned, or while its upkeep is suspended.

**Permits.** `territory invite <player> [<topic>|all] [for <hours>] to <t>` gives a permit (`permit` subjects match it); `territory revoke <player> [<topic>] from <t>` takes it back. They expire by themselves.

Where it is checked: walking (entry, passage; mounts, vehicles and pets), driving or riding, extraction and machines, combat (attacks, PvP, hunting, abilities), shops (trade), resource nodes (harvesting). Later systems ask `permit`.

**Combat is checked at both ends.** An attack, a shot, a projectile on impact, an area blast and an ability must be allowed in the attacker's room and in each target's. For anyone in or on a vehicle (a pilot on the bridge, a gunner, a passenger walking its interior, a target inside it, the vehicle itself), the room the vehicle stands in counts too, and outwards for a vehicle docked in another. Vehicles are found through the vehicle system (`vehicle_of` for those seated aboard, `vehicle_of_room` for those inside an interior), never from a character's stored `aboard` data. A shot from open land into a sanctuary, from a town into the fields, or across a border at range is refused if either side forbids it. The permission is the character's who decides: a vehicle's pilot, a companion's owner.

## Resource rights

With the `extraction` system:

- **Extraction and machines policies** are checked for every manual cycle and every time a machine is worked out (and when it starts). A territory that changes hands, changes its policy, or is suspended reaches running machines at their next settlement, whether their owner is online or not. `activity_topics` maps extraction activities to topics (`{fishing: hunting}`).
- **Royalties** (`royalty: {amount, currency}` per unit) go to the territory's treasury (or the rule's `treasury`). By hand, they are paid in the same transaction as the delivery: if they can't be paid, nothing is delivered and nothing leaves the deposit. Machines pay them with their running costs. Those the rule `exempt`s (by default its members) pay none.
- **Quotas** (`quota`: units per character per `quota_window` seconds) stop manual extraction once reached.
- **Reserved deposits** (`reserved`: deposit ids) are for the controller's members and the rule's `allow` subjects.
- **Temporary rights** are permits for `extraction` or `machines`.

Control never touches resources: claims, transfers, state changes and abandonment leave deposit quantities, regeneration, machines' durability, fuel and stores exactly as they were.

Extraction exposes this to any system: `engine.extraction.register_fee_source(:name) { |character, deposit, units, room, machine| [[amount, currency, payee, sink, label], ...] }`.

## Money

Everything goes through the economy's transactions, so nothing is paid twice or made from nothing:

| Money | Where it goes |
|---|---|
| claim cost, price | the treasury the cost names (`to`), else the treasury of the territory it lies in, else out of the economy |
| expansion cost | the same |
| transfer price | the seller (a character's purse; a faction's or an organisation's territory's treasury) |
| entry fee (`fee` in `entry` or `vehicles`) | the territory's treasury: an economy toll, paid at the border with the others, so a refused move pays nothing |
| royalties | the territory's treasury (above) |
| trade tax (`tax` in `trade`: a tax policy id) | the rule's `treasury`, else the territory's own (never another territory's, nor the tax policy's): an economy tax, paid with the sale. Nested territories each collect their own; the same tax reaching the same treasury from two rules is collected once |
| upkeep | out of the territory's treasury (or to `upkeep.to`) |

A territory's treasury is the ledger account `t:<treasury>` (by default `territory_<id>`). Anyone may pay in (`territory treasury <t> deposit <amount>`); those who govern it may take out. Every payment has an operation id, so a retried or replayed payment is never taken twice.

The economy exposes this to any system: `economy.tolls.register_toll_source(:name) { |actor, from, to, how| [toll, ...] }`, and policy sources may take the room and actor and return one policy per jurisdiction: `economy.register_policy_source(:name) { |region, room, actor| [{"taxes" => [...], "treasury" => "...", "override" => true, "jurisdiction" => "..."}] }`.

## Statistics

Every territory has `influence`, `control`, `stability`, `security`, `prosperity`, `population` and `importance` (and any a game adds), from its type's and its own `stats` over the defaults (50; population and importance 0). `population` shown to players is who is there now. Bounded by `stat_max` (100) and 0.

They change only through events and scripts: there is no decay built in.

- `rules` on a type or territory: `{on: "<event>", stat: "stability", amount: 1}` or `{on: "<event>", rule: :hook}` (a `territory_rule`). Any event that names a `territory`, a `room` or a character applies to the innermost territory there.
- Upkeep failures (`failures: {influence:, stability:, control:}`).
- Upkeep paid with influence.
- `api.territories.adjust_stat!(t, stat, delta)`, `set_stat!`; staff (`territoryadmin stat`, the Studio).

## Upkeep

`upkeep: {amount, currency, every (hours, 24), grace (hours, 24), influence, activity, markers, resources, rule, to, failures}`:

| Kind | Paid by |
|---|---|
| currency | `amount` from the treasury |
| influence | `influence` from the statistic |
| activity | one of the controller's people present within `activity` hours (or there now) |
| infrastructure | one of `markers` standing in one of its rooms |
| resources | `{prototype: count}` stocked at its `seat` (used up) |
| a rule | `territory_upkeep_rule` changes what is due, or waives it |

No territory has a timer of its own. One sweep (every `sweep` seconds) works everything out, and a territory is worked out when it is looked at. A period falls due `every` hours after the last; what can't be paid is retried until `grace` has passed, then the period has failed: `failures` apply (statistics fall); after `suspend_after` failures in a row its policies are suspended; after `abandon_after` it is abandoned. A payment restores it.

Each period is paid exactly once: its payment has an operation id the economy never takes twice, and the period moves on in the same snapshot. **Downtime doesn't count**: when the game starts, due times move on by the time it was down (measured by a heartbeat the sweep writes), so a restart neither skips upkeep nor makes periods fall due at once. Hot reboots and quick restarts lose nothing. With `downtime_upkeep: true` the downtime is charged, at most `max_catchup` periods per sweep.

## Diplomacy

Controllers declare relations (`allied`, `neutral`, `hostile`) and agreements (`passage`, `trade`, `resource_sharing`, `non_aggression`) to one another: `territory relation <t> <controller> <relation>`, `territory agree <t> <controller> <agreement> [<hours>|end]`.

- **Hostility** takes one side. **Alliance** and **agreements** take both: each holds while both sides keep it.
- Without declarations: co-members of a `territory_alliance` are allied; factions follow their records' `allies` and `rivals`; everyone else is `default_relation` (neutral).
- `allies` subjects match allies, and members of a side whose agreement opens the topic (passage: entry, passage, mounts, pets, vehicles; trade: trade, parking; resource sharing: extraction, machines, hunting, harvesting). `hostile` subjects match enemies.
- `non_aggression` and the contested states are there for warfare, which this version doesn't have.

## Persistence

| File | Holds |
|---|---|
| `territory/state/<id>.json` | one territory's state: holder, state, rooms added and given up, policies, statistics, officers, permits, pending claim, offer, upkeep, quotas, presence, history (capped), and a founded territory's definition |
| `territory/global.json` | the founding sequence, the heartbeat, diplomacy |
| `territory/audit.json` | every change of hands, state, boundary, policy, statistic, permit and diplomacy, with who made it (capped at `audit_size`) |

Every change is written in the world's next snapshot (`World#queue_write`), in the same transaction as the money paid and the items used: a crash can't keep one without the other. Pending claims, offers and permits keep their times and resume after restarts and hot reboots. A territory whose definition is removed keeps its saved state; it comes back with it. Existing worlds are untouched: nothing is saved until a territory exists.

## Security

| Threat | Answer |
|---|---|
| duplicate claims | a territory is claimable only while unclaimed or abandoned; a claim moves it on at once |
| bypassing a price | land with a price is always bought; players claim only by unoccupied, purchase or marker; quests and contracts only as the game's awards; grants and transfers only through their own commands |
| unauthorized claims, transfers, grants | each needs someone who acts for the controller (for grants, for the parent's holder); officers need explicit sovereignty to give land away; offers are to one controller and run out |
| land with protected or restricted rooms | every room is checked before an immediate claim or a grant takes or pays anything |
| claims that outlive their right | pending claims are checked again on completion (authority, kind, limits, protection, the land's policy), with offline claimants as saved |
| fighting across a border | combat, PvP, hunting and abilities are checked in the attacker's and every target's room |
| taxes in the wrong place, or twice | each territory's tax goes to its own treasury; the same tax to the same treasury is collected once |
| protected or forbidden land | protected territories, `no_claim` rooms, world rules, the `claims` policy of the land around |
| permission escalation | officers govern but can't transfer, relinquish or delegate; policies are validated; builders read, admins change |
| money made or paid twice | economy transactions with unique operation ids; treasuries can't go below zero; amounts are whole and positive |
| unauthorized extraction | policies re-checked each cycle and each machine settlement |
| claim conflicts | no two territories of one level share a room (definitions, founding, expansion, the Studio) |
| upkeep avoided by restarts | only real downtime moves due times, by exactly its length |
| circular hierarchies, invalid references | refused at definition; `territoryadmin validate` and the Studio report missing rooms, areas and zones, overlaps, rooms outside their parents, broken contiguity and impossible states; `repair` mends them |

Every change is audited (`territoryadmin audit`, the Studio, `Log.audit`).

## Commands

| Command | What it does |
|---|---|
| `territory` | the territories here (outermost first), what you may not do, what could be claimed or founded |
| `territory list [mine\|claimable\|<type>]` | territories |
| `territory inspect [<t>]` | one territory: holder, state, nesting, extent, statistics, policies, upkeep, what claiming it needs |
| `territory map [<t>]` | its places, borders marked |
| `territory borders <t>` | its border places and neighbours |
| `territory permissions [for <player>]` | what you (or, for those who govern here, another) may do here |
| `territory claim [<t>] [as <controller>] [by <method>]` | claim |
| `territory found <type> <name> [as <controller>]` | found a territory here |
| `territory expand [<t>]`, `territory contract <t>` | add or give up the room you stand in |
| `territory relinquish <t>`, `territory cancel <t>` | give it up; abandon a claim in progress |
| `territory transfer <t> to <controller> [for <price>]`, `accept <t>`, `decline <t>` | negotiated transfers |
| `territory grant <t> to <controller>` | give a subdivision |
| `territory policy <t> [<topic> <rule>]` | read or set policies (a word, `default`, or JSON) |
| `territory invite <player> [<topic>] [for <hours>] to <t>`, `revoke <player> [<topic>] from <t>` | permits |
| `territory delegate <player> in <t> [with sovereignty]`, `dismiss <player> in <t>` | officers (sovereignty: they may also give the land away) |
| `territory treasury <t> [deposit\|withdraw <amount>]` | the treasury |
| `territory upkeep <t> [pay]` | upkeep, and paying it early |
| `territory relation <t> <controller> [<relation>]`, `agree <t> <controller> <agreement> [<hours>\|end]` | diplomacy |
| `territory history <t>` | its history |
| `territoryadmin assign\|state\|addroom\|removeroom\|stat\|repair\|validate\|audit\|sweep` | staff (admin), audited |

Rooms show the innermost territory under their title (`show_in_room`), entering and leaving one is announced (`announce`), and prompts have `%{territory}` ([PRESENTATION.md](PRESENTATION.md#prompts)). Help: `help territory`, `help territory_basics`.

## Configuration

`config/yamimud.yml`:

```yaml
territory:
  enabled: true              # false: keep definitions and states but switch the system off
  commands: {}               # rename: {territory: land, territoryadmin: landadmin}
  aliases: {}                # extra aliases: {territory: [realm]}
```

`territory_policy` (pack DSL, or the Studio's policy record):

| Setting | Default | |
|---|---|---|
| `enabled` | true | |
| `sweep` | 60 | seconds between sweeps (upkeep, pending claims, offers, permits, quotas) |
| `member_standing` | none | standing that makes a character a member of a faction |
| `officer_ranks` | [] | ranks that act for factions and organisations |
| `defaults` | `{claims: members}` | rules for topics nobody set |
| `activity_topics` | {} | extraction activity → topic |
| `ability_categories` | all but attacks and moves | combat action categories that are "abilities" |
| `staff_role`, `staff_bypass` | admin, true | who is staff, and whether staff pass territories' policies |
| `history_size`, `audit_size` | 200, 5000 | |
| `downtime_upkeep`, `max_catchup` | false, 3 | |
| `stat_max` | 100 | |
| `default_relation` | neutral | |
| `offer_hours`, `permit_hours` | 24, 24 | how long offers and permits last |
| `show_in_room`, `announce`, `protocol` | true | |
| `quota_window` | 86400 | seconds |

## Script API

`api.territories` is the system.

| Purpose | Methods |
|---|---|
| Queries | `territory(id)`, `territories_at(room)`, `at(room)`, `innermost(room)`, `holdings`, `held_by(controller)`, `controller_of(id)`, `state_of(id)`, `transitions(state)`, `room_ids(t)`, `borders(t)`, `children(t)`, `parent(t)`, `includes?(t, room)` |
| Permissions | `permit(actor, topic, room)` → `[ok, why, territory]`, `permit?`, `permissions_at(actor, room)`, `rule_for(t, topic)`, `member?(actor, controller)`, `acts_for?(actor, controller)`, `authority?(actor, t)`, `standing_with(actor, t)` |
| Claims | `claim!(actor, t, as:, method:, requirements:)`, `found!(actor, type, name, as:)`, `expand!`, `contract!`, `relinquish!`, `offer_transfer!`, `accept_transfer!`, `grant!`, `assign!(by, t, controller)`, `change_state!(t, state, by:, why:, force:)`, `unmet(actor, t)` |
| Policies and permits | `set_policy!(by, t, topic, rule)`, `grant_permit!(by, t, who, topic, hours:)`, `revoke_permit!` |
| Diplomacy | `relation(a, b)`, `agreement?(a, b, kind)`, `declare!(by, t, other, relation:, agreement:, hours:)` |
| Money and statistics | `deposit!`, `withdraw!`, `treasury_balance(t, currency)`, `adjust_stat!`, `set_stat!`, `settle_upkeep!`, `pay_upkeep_now!` |
| Staff | `validate`, `repair!(by, t)`, `audit_log(n, territory:)`, `sweep!`, `stats_h` |

A territory (`Holding`) answers `id`, `name`, `type`, `level`, `controller`, `state`, `held?`, `governing?`, `protected?`, `suspended?`, `stats`, `stat(name)`, `treasury`, `founded?`, `[field]`.

## Events

| Event | Data |
|---|---|
| `before_territory_claim` (cancellable) | territory, character, controller, method (and room, for expansion; completing: true when a pending claim completes) |
| `territory_claim_failed` | territory, controller, character, why (a pending claim refused on completion) |
| `territory_claimed`, `territory_transferred` | territory, controller, from, by, method |
| `territory_founded` | territory, character, type, room |
| `territory_expanded`, `territory_contracted` | territory, room, by |
| `territory_relinquished` | territory, controller, by, removed |
| `territory_state_changed` | territory, from, to, by, why |
| `territory_abandoned`, `territory_suspended`, `territory_restored` | territory, controller / arrears / period |
| `territory_entered`, `territory_exited` | territory, actor, room |
| `territory_policy_changed` | territory, topic, from, to, by |
| `territory_permission_denied` | territory, actor, topic, room |
| `territory_permission_granted`, `territory_permission_revoked` | territory, character, topic, hours, by |
| `territory_transfer_offered` | territory, to, price, by |
| `territory_upkeep_due`, `territory_upkeep_paid`, `territory_upkeep_failed` | territory, due / amount, currency, period / arrears, why |
| `territory_influence_changed`, `territory_stat_changed` | territory, (stat,) from, to, reason, by |
| `territory_treasury_changed` | territory, amount, currency, by |
| `territory_relation_changed`, `territory_agreement_changed` | territory, controller, other, declared/agreement, from/to/in_force, by |

## GMCP

| Package | Sent | Holds |
|---|---|---|
| `Territory.Here` | on entering a room | `room`, `territories` (`id`, `name`, `type`, `level`, `state`, `controller`, `holder`), outermost first |

## Studio

The **Territory** tab has four views:

- **Territories.** Every territory with its type, level, state, holder, parent and extent, filtered by type and state. Opening one shows its statistics, the policies in force (and which are its holder's), its upkeep, officers, pending claim and offer, its boundary with its border rooms marked, and its history. Admins assign a holder, set a state, a statistic or a policy, add or remove a room, repair it, or sweep everything now. Every change is audited.
- **Definitions.** Territory types, territories, alliances and the policy, as global records, edited through the geography draft (drafts, publishing, rollback, validation), live and draft side by side with their problems; the valid state changes.
- **Validation.** Conflicts and broken references (see [Security](#security)).
- **Audit** (admins).

The **room inspector** lists the territories that hold the room, outermost first, and whether it is on their border; admins add the room to a territory or take it out.

| Route | Who |
|---|---|
| `GET /api/territory/defs`, `/list`, `/show`, `/room`, `/validate` | builders |
| `GET /api/territory/audit`, `POST /api/territory/admin` | admins |

## Later systems

- **Property** decides ownership inside territories; it is step 3 of the precedence and asks `permit` for what a territory allows.
- **Construction** asks `permit(actor, "construction", room)`; bases can be `markers` for claims and upkeep.
- **Warfare and sieges** move territories through `contested`, `occupied` and `disputed` (`change_state!`), and use `claim!(..., method: "conquest")` once they exist; `non_aggression` agreements and hostility are already kept.
- **Parking** asks `permit(actor, "parking", room)`.

## Tests

| File | Covers |
|---|---|
| `test/integration/test_territory.rb` | dormancy, definitions and their problems, nesting, room display and prompts, claiming (purchase, requirements, markers, members, adjacency, limits, factions and organisations, pending and downtime), founding, boundaries, borders, persistence, transfers, states, policies and their precedence, permits, diplomacy, combat, trade and harvesting, the treasury, statistics, the API and the commands |
| `test/integration/test_territory_upkeep.rb` | upkeep each period, exactly once, at any sweep interval and across restarts and hot reboots; grace, failures, suspension, abandonment and restoration; downtime; influence, activity, markers and resources; upkeep rules |
| `test/integration/test_territory_extraction.rb` | extraction and machine policies re-checked during work, royalties in the delivery's transaction, quotas, reserved deposits, control changes that leave resources untouched |
| `test/integration/test_territory_hardening.rb` | duplicate claims, operation ids, officers, grants, treasury arithmetic, restarts, invalid references, overlaps, and 3,000 territories and rooms |
| `test/integration/test_territory_regressions.rb` | claim methods and price bypasses, pending claims re-checked (demoted officers, offline claimants, restarts, limits, protection, the land's policy), grants (kinds, limits, protection, restriction, sovereignty), combat at both ends (borders, range, vehicles, targets aboard, abilities, impact), nested trade taxes |
| `test/integration/test_territory_vehicles.rb` | combat by and against pilots, gunners, passengers inside interiors and the vehicles themselves, with real vehicles and interiors |
| `test/integration/test_territory_pending.rb` | pending claims re-checking the whole of area, zone and seatless territories; claims saved before claimant names (online, offline after a restart, claimant gone) |
| `test/integration/test_territory_boundaries.rb` | immediate claims, awards and grants refused for land with protected, restricted or no_claim rooms, with nothing paid or used up; staff overrides |
| `test/integration/test_territory_studio.rb` | the endpoints and their permissions, audited admin actions, and the tab and room panel in the real front end |
