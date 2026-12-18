# Player construction and base building

*(1.0.0)* Players build things that stay: shelters and houses, shops, workshops, stores, farms, walls, gates, towers, bridges. A **blueprint** says what can be built and what it takes. A **project** is a blueprint planned at a site, built in stages with materials, money, work and time, by one person or many. A **structure** is what stands when the project is done: rooms and exits of its own, doors and locks, things it does, durability, upkeep and upgrades.

The system is pure Ruby, optional, classless and genre-independent. Every category, blueprint, zone, utility, worker, function and limit is a definition. Without definitions it is dormant, and a game without the `construction` pack is exactly as it was.

**It owns no land, no money and no fighting.**
- Who may build where is the [property](PROPERTY.md) system's and the [territory](TERRITORY.md) system's.
- Materials are items, held in the [economy](ECONOMY.md)'s escrow until a stage uses them. Money is ledger operations with one-time ids.
- Rooms are the world's own rooms, saved with their area.
- A wall under siege is an objective of the [warfare](WARFARE.md) system.

## Contents

- [For players](#for-players)
- [Enabling](#enabling)
- [Blueprints](#blueprints)
- [Land and property](#land-and-property)
- [Projects](#projects)
- [Rooms and exits](#rooms-and-exits)
- [Functions](#functions)
- [Utilities](#utilities)
- [Durability](#durability)
- [Upgrades](#upgrades)
- [Access and security](#access-and-security)
- [Warfare](#warfare)
- [Maintenance and abandonment](#maintenance-and-abandonment)
- [Commands](#commands)
- [DSL reference](#dsl-reference)
- [Hooks](#hooks)
- [Script API](#script-api)
- [Events](#events)
- [GMCP](#gmcp)
- [The Studio](#the-studio)
- [Configuration](#configuration)
- [Persistence, recovery and security](#persistence-recovery-and-security)
- [Performance](#performance)
- [The example pack](#the-example-pack)
- [Limitations](#limitations)
- [Tests](#tests)

## For players

1. `build blueprints` lists what can be built. `build inspect <blueprint>` shows what one takes, and whether you could plan it where you stand.
2. `build plan <blueprint> <direction>` plans it there. Nothing is paid yet; the spot is yours.
3. `build start` begins the work.
4. `build contribute` hands in everything you carry that the current stage needs, materials and money. `build work` does a spell of work (you may need a tool). `build hire <worker>` pays someone else to do it.
5. `build status` shows what is still needed. When the last stage is done, the structure stands.

After that: `build upgrade`, `build repair`, `build lock`, `build key`, `build invite <player>`, `build name <text>` and `build describe <text>` in your rooms, `build dismantle` (some materials come back). `structures` lists what is yours.

The player help topic is `help construction`.

## Enabling

Add the `construction` pack to `game.content_packs`, after `economy` (and after `territory`, `property` and `warfare` if you use them). The pack is a demonstration: see [The example pack](#the-example-pack).

`construction.enabled: false` keeps definitions and saved state but switches the system off. So does `construction_policy enabled: false`.

Other systems are optional:

| With | You get |
|---|---|
| `property` | building on a property asks its owners; what is built belongs to the property |
| `territory` | the land's construction policy and permits decide who may build on open land |
| `warfare` | a faction's military structures are objectives that can be besieged |

## Blueprints

Packs declare definitions with `Construction::PackDSL`. Builders refine them as global records in the Studio, where they can add, change or disable a definition (`enabled: false`). Each kind also has `configure_<kind>` and `remove_<kind>`. New structure types need no engine code.

| Kind | DSL | Record |
|---|---|---|
| category | `construction_category` | `construction_category` |
| blueprint | `construction_blueprint` | `construction_blueprint` |
| zone | `construction_zone` | `construction_zone` |
| utility | `construction_utility` | `construction_utility` |
| worker | `construction_worker` | `construction_worker` |
| policy | `construction_policy` | `construction_policy` (id `default`) |

**Categories** are names of your own: residential, commercial, workshops, storage, processing, military, defensive, farms, research, garages and hangars, shelters, utilities, roads. None is built in. A category can be `military` (see [Warfare](#warfare)) and can limit how many an owner has (`max_per_owner`).

A blueprint's `kind` says what it makes:

| Kind | Makes | Planned with |
|---|---|---|
| `building` (default) | rooms of its own, joined to the site by an entrance | a direction |
| `expansion` | more rooms for a structure that stands: floors, cellars, corridors | standing in one of its rooms |
| `fixture` | something in a room that is already there: a generator, a tower, a garden | nothing more |
| `barrier` | something on a way out of the site: a wall, a gate, a barricade | the direction of that way |
| `link` | a way between two rooms that are already there: a road, a bridge, a tunnel | a direction and `to <room>` |

```ruby
construction_blueprint :cottage, name: "Cottage", category: :residential,
                                 stages: [{ id: :planning, name: "Planning", cost: { amount: 10 } },
                                          { id: :foundation, name: "Foundation", materials: { "reach:stone" => 6 }, work: 4 },
                                          { id: :framework, name: "Structural framework", materials: { "reach:timber" => 10 }, work: 6, tools: %w[tag:hammer] },
                                          { id: :interior, name: "Interior construction", materials: { "reach:fittings" => 2 }, seconds: 120 }],
                                 durability: 240, material: "timber on stone", door: { name: "front door" },
                                 rooms: [{ key: "hall", name: "A Cottage Hall", exits: { north: "kitchen", up: "loft" } },
                                         { key: "kitchen", name: "A Cottage Kitchen", fixtures: %w[reach:hearth] },
                                         { key: "loft", name: "A Cottage Loft", flags: %w[bed], restricted: "tenant" }],
                                 entrance: "hall", max_rooms: 6, upgrades: %w[manor]
```

Blueprint fields:

| Field | Meaning |
|---|---|
| `name`, `description`, `category`, `kind`, `tags`, `order` | what it is |
| `stages` | the stages, in order (at most 12). Each has `id`, `name`, `materials`, `cost`, `work`, `seconds`, `tools`, `requires` |
| `materials`, `cost`, `work`, `seconds`, `tools`, `requires` | a blueprint with no `stages` has one stage made of these |
| `upgrade_stages` | what it takes to reach this blueprint by upgrading (else its `stages`) |
| `site` | where it can stand: `terrain`, `not_terrain`, `indoors`, `flags`, `not_flags`, `requires` (a condition on the place) |
| `rooms`, `entrance`, `directions` | the rooms it makes, the one joined to the site, and the directions it may be built in (`%w[down]` for a cellar) |
| `max_rooms` | how many rooms the structure may come to have, with expansions |
| `size` | for a link, how many map squares it may span |
| `durability`, `material`, `resistances`, `decay`, `repair`, `recover` | see [Durability](#durability) |
| `ownership` | `owners` (kinds of owner), `on` (`property`, `wilderness`, `public`), `property_categories`, `permit`, `max_per_owner`, `max_per_site`, `majority` |
| `upgrades` | blueprints it can become |
| `expands` | for an expansion, the blueprints it extends (any, if empty) |
| `maintenance`, `tax` | see [Maintenance and abandonment](#maintenance-and-abandonment) |
| `functions`, `room_functions` | see [Functions](#functions) |
| `utilities` | see [Utilities](#utilities) |
| `warfare` | see [Warfare](#warfare) |
| `access`, `door` | default permissions by role; the door on its entrance (`name`, `locked`) |
| `fixtures` | items that stand in it for as long as it does |
| `workers` | the workers that may be hired for it (any, if empty) |

`requires` is a condition as the rest of the engine uses them: statistics, ranks, resources, flags, reputation, quests. A stage's `requires` is asked of whoever works on it; the blueprint's is asked of whoever starts the project. Tools are prototype ids, or `tag:<name>` for any item whose `construction_tool` property lists that name. Tools are needed to work and are not used up.

Validation leaves a bad definition out and reports it (`buildadmin validate`, the Studio). It refuses, among other things: an exit to a room that isn't in the blueprint, a direction with no way back, rooms sharing a key, an upgrade to a blueprint of another kind, and an upgrade path that leads back to where it began.

## Land and property

Precedence is fixed: the world first, then territories from the outermost in, then the property. **Holding a territory gives no right to build in someone's property, and none past what the zone and the blueprint allow.**

**The world's own prohibition binds everyone.** A room, area or zone flagged `no_construction`, or with the rule `construction: false`, takes no building at all. Nothing excuses anyone from it: not a permit, not a blueprint that needs no permit, not holding the land or owning the property, not being staff. It is asked at every site and at both ends of a barrier or a link, when a project is planned, started and completed, and when a structure is claimed. A territory's policy is a separate matter: a blueprint with `ownership: { permit: false }`, and staff, are excused the territory's policy and permits, and nothing else.

| Where | Who may build | Whose it is |
|---|---|---|
| on a property | whoever holds the property's `remodel` permission (which asks the territory too) | the property's: it follows the property when it is sold, let or granted |
| in a room of a structure | whoever holds that structure's `build` permission | that structure's owner |
| on open land | anyone the zone, the blueprint and the territory's construction policy allow | whoever it was planned for |

**Owners** are the property system's references: `c:<character>`, `faction:<id>`, `org:<name>`, `biz:<id>`, `gov:<id>`. `build plan <blueprint> <direction> for faction` plans for your faction (with the warfare system, your rank needs `objectives` or `headquarters`). You can only plan for an owner you act for. A structure on open land can have co-owners (`build role <structure> <player> co_owner`).

**Zones** say what open land takes. A zone names rooms, areas or a room flag; the zone naming the room wins, then one whose flag the room has, then one naming its area.

| Zone field | Meaning |
|---|---|
| `rooms`, `areas`, `room_flag` | the land it covers |
| `categories`, `deny_categories` | what may be built there (anything, if both are empty) |
| `wilderness` | private building is allowed |
| `public` | public works are allowed |
| `owners` | the kinds of owner it is open to |
| `barriers`, `links` | walls and gates on its ways; bridges and roads from its rooms |
| `max_structures`, `max_rooms` | how much it holds |

Land in no zone takes no building, unless the policy says `unzoned: :allow`. A zone still limits categories on a property that lies in it.

**On a property:** the blueprint must allow it (`ownership.on`), the property's type must be one it names (`property_categories`), and the property must have room (`max_rooms`). A tenant builds only if the owners give tenants `remodel`. Taking a structure down takes the majority owner. The policy's `property_building: false` forbids it everywhere.

**Leased property** is the property system's lease: what a tenant builds belongs to the property, and stays when the lease ends.

**Public works:** `build plan <blueprint> public for gov:<id>` (or a faction or organisation you act for; staff for a government). Anyone may contribute materials, money and work. A public work is never abandoned.

**Permits:** a territory whose construction policy allows the `permit` subject lets its holders give one (see [TERRITORY.md](TERRITORY.md)). A blueprint with `ownership: { permit: false }` doesn't ask the territory.

## Projects

A project is `planned`, `active`, `completed` or `cancelled`.

- **Planned:** nothing is paid. The site, the direction and the ground its rooms would take are reserved.
- **Active** (`build start`): its stages are done in order. What was checked at planning is checked again.
- A stage needs, in this order: its **materials** and **money**, then its **work**, then its **time** (`seconds`, which starts when the rest is in). With none of them it completes at once.
- **Completed:** the last stage and the structure it makes are one unit.

A project records its owner, who planned it, who may contribute, what each stage needs and has, its progress, an estimated completion time, what was spent, its site and its status (`build status`).

| Completes by | Declare |
|---|---|
| instantly | materials or money only: done when they are in |
| time | `seconds` |
| work | `work` (units of labour) |

**Materials.** `build contribute [<material> [quantity]]` takes the very units from you, never copies, and never more than the current stage still needs. They are held in the economy's escrow until the stage completes, then used up in the same unit that marks the stage done. Reserved, worn and already-escrowed items are not materials.

**Money.** `build contribute money [amount]` pays into escrow. When the stage completes it goes to the stage's `to` (`territory`: the governing territory's treasury; a named treasury; none: out of the economy).

**Cooperation.** The owner's side and the planner manage a project. `build allow <player>` lets someone else contribute and work; a public work takes anyone. Everyone's contribution is recorded. Helping gives no ownership.

**Work.** `build work` does one spell (the policy's `work_amount`, once per `work_seconds`), at the site, with the stage's tools and requirements, once its materials and money are in.

**Workers** do work without you:

| Worker kind | How |
|---|---|
| `npc`, `contractor` | hired by the hour, paid up front (`build hire <worker> [hours]`); they work at their `rate` until their time is up |
| `equipment` | an item you leave at the site (`build hire <equipment>`); it works at its `rate` until the project ends, then comes back to you |

**Cancelling** (`build cancel`): the money of the unfinished stage goes back to whoever paid it. Its materials go back to whoever delivered them: into their hands if they are in the game, otherwise they wait (`build reclaim`). Equipment comes back. Finished stages are spent.

**Checked again.** Everything that had to hold when a project was planned is asked again when it starts (of whoever starts it) and when it completes (of its planner):
- the property's current owners and permissions;
- the territory's construction policy and permits;
- the authority to act for the faction, organisation, business or government it is built for;
- the host structure's `build` permission;
- the blueprint's requirements (`requires`, `site`, `construction_requirement` hooks);
- the zone as it is now;
- whose the land is and what it is: a project planned on open land is not finished on what has become a property, nor one planned for an owner finished for another;
- for an upgrade, that the structure is still what it was, still stands and can still become that; for a rebuilding, that it is still in ruins;
- where it would go, and both ends of a barrier or a link.

**A planner who is away still answers for their project.** They are checked as saved. Others can go on contributing and working, and the project completes if its planner still has the right to have it built.

**Held up.** If the last stage can't complete, nothing is used and nothing is made: what the project holds stays in escrow, exactly as it was. The project says why (`build status`, validation) and is asked again once a minute. Cancelling it gives everything back.

**Taking over** (`build takeover`): someone else who manages the project (an officer of the faction, the property's new owner, the host's owner) answers for it from then on. They must pass every check themselves, as the land is now.

- **A takeover that fails changes nothing.** Every check is made first, and none of them writes. Only when all have passed are the project's owner, place and property updated, together with who answers for it. Its reserved ground, held materials and escrowed money are as they were.
- **Upgrades and rebuilding answer to the land too.** Planning, starting and completing one asks the world's prohibition and the territory's construction policy again (through the property's `remodel`, for a structure on one). Owning the structure, or holding its `build`, excuses nobody: a builder whose permit was withdrawn waits, with everything held, until it is given back.
- **What staff's force does not excuse.** `buildadmin complete` sets aside the planner's authority, nothing else. A forced project still waits while the world forbids building at its site or its far end, while an upgrade's structure lies in ruins (or is no longer what it was planned from), while a rebuilding's structure stands again, and while its way, rooms or limits don't fit.

**Idle projects** are cancelled after `project_idle_days`, so a site is never reserved for ever.

## Rooms and exits

Rooms are made in the site's area, with ids `<area>:<structure>_<key>`, and are saved with it. If the site has coordinates, the new rooms take theirs from the blueprint's layout.

What construction can make:
- persistent rooms, joined both ways, with their own attributes, flags and properties;
- more rooms for a building: floors (`directions: %w[up]`), underground levels (`%w[down]`), corridors;
- doors, gates and locks (`door`, `build door <direction>`, `build lock`);
- fixtures and furniture (`fixtures`; on a property, the property's own furnishing too);
- ways between existing rooms (`link`).

What owners change in their rooms (the `manage` permission):

| Command | Effect |
|---|---|
| `build name <text>`, `build describe <text>` | the room's name and description (plain text; no colour or control codes) |
| `build function <name>` | one of the blueprint's `room_functions` (its flags and properties) |
| `build door <direction> [name]`, `build undoor <direction>` | a door on a way inside the structure, or on its entrance |
| `build restrict <role>` | keeps the room for a role (`none` opens it) |

`construction_policy descriptions:` is `free` (default), `approval` (texts wait for staff: `buildadmin texts`, the Studio) or `off`.

**Geography is kept valid:**
- An entrance needs a free direction with a way back. Nothing may stand, or be planned, where its rooms would lie.
- **A barrier closes both sides of a way, so both ends are checked.** Unless the far room is part of the same property or structure, building one needs the same authority there: the property's `remodel`, the structure's `build`, or a zone with `barriers` (and the territory's leave). Nobody walls off a neighbour's property, or a public way that takes no barriers. The world's own prohibition is asked at the far end even inside one property or structure.
- **A link needs the same at both ends:** the property's `remodel`, the structure's `build`, or a zone with `links`. The world's prohibition is asked at both ends, whoever they belong to.
- A barrier is only ever on the way it was built on. The way back counts only if it really leads to the site; an exit that leads somewhere else is never given a door and never barred. If the way is later changed to lead elsewhere, the barrier no longer bars it.
- Where a barrier or a link leads is checked again when it completes.
- A link joins rooms that lie that way from each other: with coordinates, in a straight line within the blueprint's `size`; without, in the same area.
- A structure only removes rooms and exits it made itself, so no way that was there before can be lost.
- Taking one down is refused while another structure stands in it, while a project is being built in it, or while it would cut off someone else's structure or anyone standing beyond it.
- Staff protect a structure outright (`buildadmin protect`): it can be neither damaged nor taken down.

## Functions

A blueprint's `functions` give its structure work to do, through the systems that already exist.

| Function | Configuration | What it does |
|---|---|---|
| `flags` | a list of room flags | what other systems read: `premises` (business), `workshop`, `repair` and `stable` (vehicles and mounts), `infirmary`, `bed`, `safe`, or flags of your own |
| `props` | `{property: value}` | room properties: `station: { type: "forge" }` makes a crafting station |
| `storage` | `{capacity: n}` | on a property, adds to the property's storage; on open land, items may be left and taken with `storage`, up to the capacity |
| `healing` | `{amount:, every:, resource:}` | restores those inside who may `use` it |
| `production` | `{item:, count:, every:, max:, inputs: {item: n}}` | makes goods over time, kept for `build collect`; inputs come from its stock (`build supply`) |
| `housing` | `{proto:, count:, respawn_seconds:}` | NPC personnel, kept at their number |
| `research` | `{level: n}` | a facility level scripts read |
| `facility` | `{kind: level}` | named facility levels scripts read (`facility_level(room, kind)`) |
| `headquarters` | `true` | the owning faction's headquarters |

Any other name is a pack's own function (`construction_function`, see [Hooks](#hooks)).

Functions stop while a structure is in ruins or lacks a utility it needs, and start again when it doesn't. Only what a structure set itself is taken away: a flag a builder gave the room stays.

So: a workshop is a crafting station, a warehouse stores, a hospital heals, a laboratory raises a research level, a farm produces, a generator makes power, a garage has `repair`, a barracks houses soldiers, a market hall is premises, a headquarters is a faction's seat.

## Utilities

Optional. A world that declares no `construction_utility` has none, and nothing asks for them.

```ruby
construction_utility :power, name: "Power", unit: "kW"
construction_blueprint :generator, kind: :fixture, utilities: { produces: { power: 6 }, stores: { power: 12 } }, ...
construction_blueprint :workshop, utilities: { consumes: { power: 2 }, priority: 5 }, ...
```

Utilities are names of your own: electricity, water, heating, ventilation, fuel, waste, magical energy, communications.

- Structures `produce`, `consume` and `store` them, as rates per hour and amounts.
- Structures of one owner in one **network** share them. The policy's `utility_scope` sets the network: `area` (the default), `property`, or `owner` (everywhere).
- Each tick, consumers are served in `priority` order from production, then from what is stored. Surplus is stored, up to the capacity.
- A structure that goes without stops working (its functions are suspended) until there is enough.

## Durability

A structure has durability, up to a maximum set by its blueprint (`durability`), its **quality** (0–100: half the design at the worst, all of it at the best) and its reinforcement.

| State | When |
|---|---|
| standing | at least half |
| damaged | under half |
| ruined | none: its functions stop and its doors stand open; its rooms remain |

- **Resistances** (`resistances: { fire: 40, siege: 20, all: 10 }`) are percentages by kind of damage; a negative one is a weakness.
- **Decay** (`decay: { amount:, every:, weather: { storm: 3 }, conditions: { flood: 2 } }`) wears it down, faster in the weather and conditions it names.
- **Players can't damage structures directly.** Wear, weather, hazards, neglect and scripts (`damage!`) can. A military structure is damaged through the warfare system, under its rules.

| Command | Effect | Cost |
|---|---|---|
| `build repair` | one step (`repair_step` percent of the maximum) | the blueprint's `repair`, else a share of what it took to build |
| `build reinforce` | raises the maximum by a tenth of the design, up to `reinforce_max` times it | two steps |
| `build renovate` | restores the quality lost to ruin | three steps |
| `build rebuild` | a project that raises a ruin again | `rebuild_percent` of the blueprint |
| `build dismantle` | takes it down; `recover` percent of its materials come back, by its condition | - |

A ruin loses ten points of quality, and the maximum that goes with them.

## Upgrades

`build upgrade <structure> [<blueprint>]` plans the upgrade to one of its blueprint's `upgrades`. It is a project like any other, with the target's `upgrade_stages`.

When it completes, the structure becomes the new blueprint **without being rebuilt**:
- its rooms stay (the same rooms, with what and who is in them); new ones are added;
- names and descriptions follow the new blueprint, except those the owner wrote;
- its damage stays, and the gain in maximum is added;
- capacity, functions, utilities, upkeep and its warfare objective follow the new blueprint.

```
Basic shelter -> Reinforced shelter -> Fortified residence
Small workshop -> Advanced workshop
Timber gate -> Reinforced gate -> Armored gate
```

Upgrade paths are content. They may branch, and never loop.

## Access and security

A structure **on a property** asks the property: its owners, tenants, roles, guests, keys and codes are the property's own (`property permissions`).

A structure **on open land** has roles of its own:

| Role | Who | By default |
|---|---|---|
| owner | whoever acts for its owner | everything |
| co_owner | appointed by the owner | everything but `demolish` |
| tenant | appointed | enter, use, storage, collect |
| employee | appointed | enter, use, storage |
| faction | members of the owning faction, organisation or business | enter, use |
| party | the party of an owner who is in the game | enter |
| guest | invited, for a time (`guest_hours`) | enter |
| public | everyone | nothing |

The seven permissions: `enter use storage collect build manage demolish`.

- A blueprint sets other defaults (`access: { roles: { public: %w[enter use] } }` for a shop).
- The owner changes a role's permissions: `build permissions <structure> <role> <permissions|default>`.
- `build role <structure> <player> <co_owner|tenant|employee|none>`, `build invite <structure> <player> [hours]`, `build revoke`.
- **Nobody gives what they don't hold**, by any route: setting a role's permissions, putting them back to `default`, appointing someone to a role, or inviting a guest (who gets whatever guests may do there).
- **Rank.** The roles above are in rank order. Only someone who stands above a role decides about it: who holds it and what it may do. An equal can't, and nobody can change, remove or cut down a role above their own. The owner is never given another role.
- Only the owner decides who may `demolish`. Nobody changes their own role.
- A room kept for a role is opened or re-assigned only by someone who may enter it.
- **Restricted rooms** (`restricted` in the blueprint, `build restrict <role>`) are kept for a role and those above it.
- **Locks and keys:** `build lock`, `build unlock`, `build key` (up to the policy's `keys`), `build rekey` (every old key stops working). A key, or `manage`, works the lock. A change of owner changes the locks.
- **Custom mechanisms:** a `construction_access` hook lets a pack allow entry its own way (a badge, a pass, a spell).
- Every way in is checked. An arrival nobody checked (a teleport, a summons) into a private structure is turned back to its site.
- Staff (the policy's `staff_role`) pass every check.

## Warfare

A blueprint with `warfare` is military. When such a structure belongs to a **faction**, it is registered as an objective of the warfare system (`register_structure!`) for as long as it stands.

```ruby
construction_blueprint :timber_gate, kind: :barrier, category: :defensive, durability: 150, door: { name: "gate", locked: true },
                                     warfare: { kind: :gate, requires: %w[combat], value: 25, recover_seconds: 1800 }
```

`warfare` takes the objective's own fields: `kind`, `points`, `value`, `capture_seconds`, `requires`, `holds_territory` (false by default), `garrison`, `repair`, `cooldown_seconds`, `recover_seconds`, `depot`, `supplies`. And `capture`: `none`, `transfer` or `destroy`.

- **Walls, gates, towers, depots, headquarters and strongholds** are objective kinds. A barrier's objective holds its exit: the warfare system's gate rule applies.
- **One durability and one maximum.** Siege damage to the objective is damage to the structure, and repairs flow both ways (`build repair`, `war repair`). A breached wall is a ruin: it bars nobody.
- **Fortifying and reinforcing raise the same maximum.** The objective's design is the structure's (its blueprint at its quality). `build reinforce` raises the maximum up to `reinforce_max` times the design; `war fortify` up to twice. What either added stays through an upgrade.
- **A ruin's maximum is the objective's too.** A structure that falls into ruin loses quality, and its maximum with it. Whatever ruined it (a siege, a storm, decay), the objective is given that final maximum at once; ticks, rebuilding and restarts keep it.
- **Neither overwrites the other.** `war fortify` publishes `war_objective_fortified`, and the structure takes the new maximum at once, without waiting for a tick. Whenever construction writes to the objective, it first adds whatever warfare changed since the two last agreed. A reinforcement straight after a fortification (or the other way round, or with the event missed) keeps both.
- **Changes update the objective in place.** An upgrade, a reinforcement, a new name or a new owner never takes it out of its war: its holder, capture progress and cooldowns stay. A new owner holds the objective too, unless someone else took it.
- **States agree.** A structure that falls for any reason disables its objective; one that is rebuilt puts it back in play. When the warfare system raises a breached or captured objective to a quarter, the structure stands again at the same durability. A ruin's quality falls, and the one maximum with it, on both sides.
- After a restart, whichever side changed last is kept.
- **The warfare system's rules stand:** only in a war being fought, only by the holder's enemies, never in safe rooms or protected territories, never against a side with nobody online. Construction adds no other way for players to damage a structure.
- **A war over its ground is fought over it:** a structure in a war's zone is one of its objectives, including one raised while the war is fought.
- **It can't be dismantled while it is fought over.**
- A structure that is not a faction's is nobody's objective.

**Conquest changes who holds the objective, never who owns the structure**, unless a rule says so:

| Rule | Effect when its objective is taken |
|---|---|
| blueprint `warfare: { capture: :transfer }` | it passes to the faction that took it |
| blueprint `warfare: { capture: :destroy }` | it falls into ruin |
| policy `war: { transfer: [...], destroy: [...] }` | the same, for categories (or `military` for every military category) |
| none of these | nothing |

A structure on a property is never touched by conquest. A territory changing hands changes no structure's owner.

Other integration: `headquarters` makes its room the owning faction's headquarters (and gives the old one back when it is taken down); `housing` fields personnel.

## Maintenance and abandonment

| Charge | Blueprint | Paid |
|---|---|---|
| maintenance | `maintenance: { amount:, currency:, every:, grace:, materials:, decay:, to: }` | from the property's account, a faction's treasury, or the owner's purse (also while they are away) |
| tax | `tax: { amount:, every:, grace:, to: }` | to the governing territory's treasury by default |

- Each period is charged once, with its own operation id: a restart never charges twice. At most `max_catchup` periods are settled at once.
- Upkeep in `materials` comes from the structure's stock (`build supply`).
- A charge unpaid past its `grace` costs durability (`decay`) each period.

**Abandonment** keeps inactive players from holding ground for ever. It applies to structures on open land (a property has its own upkeep), not to public works, governments' or protected structures.

1. An owner's login, or anything they do at it, counts as being there.
2. After `abandon_days` without that, the structure is **abandoned**: its doors open and anyone may enter.
3. After `claim_days` more, anyone who could own one may take it (`build claim`). The locks change.
4. With `demolish_days`, it is cleared away after that long (what is in it goes to its site; nothing is recovered).

An owner who comes back before it is claimed keeps it.

**Dismantling** recovers `recover` percent of the blueprint's materials (the policy's `recover_percent` by default), scaled by its condition.

## Commands

| Command | Does |
|---|---|
| `build` | what is here and what is yours |
| `build blueprints [category]`, `build inspect <blueprint>` | what can be built |
| `build plan <blueprint> [direction] [to <room>] [for <owner>] [public] [as <name>]` | plans a project where you stand |
| `build start`, `build status`, `build projects`, `build cancel`, `build takeover` | a project's life |
| `build contribute [<material> [n] \| money [n] \| all]`, `build work`, `build reclaim` | materials, money and labour |
| `build workers`, `build hire <worker> [hours]`, `build dismiss <worker>` | hired work |
| `build allow <player>`, `build disallow <player>` | who may contribute |
| `build upgrade`, `build repair`, `build reinforce`, `build renovate`, `build rebuild`, `build dismantle`, `build claim` | a structure's life |
| `build permissions`, `build role`, `build invite`, `build revoke`, `build lock`, `build unlock`, `build key`, `build rekey` | access |
| `build name`, `build describe`, `build function`, `build door`, `build undoor`, `build restrict`, `build rename` | rooms and names |
| `build supply <item> [n]`, `build collect` | stock and produce |
| `build give <structure> to <owner>` | a new owner |
| `structures [here]`, `structure inspect <structure>` | what stands |
| `buildadmin ...` (admins) | every structure and project, validation, the audit, finishing and cancelling projects, removing, protecting and re-owning structures, reviewing texts |

A project or structure can be left out when there is only one where you stand. Names are configuration: `construction.commands` and `construction.aliases`. The full list is in [COMMANDS.md](COMMANDS.md).

## DSL reference

```ruby
construction_category :residential, name: "Residential", order: 1
construction_category :defensive, name: "Defensive", military: true
construction_utility :power, name: "Mill power", unit: "turns"
construction_worker :labourers, name: "Labourers", kind: :npc, rate: 6, wage: { amount: 3 }, max_per_project: 2, max_hours: 12
construction_worker :tackle, name: "Block and tackle", kind: :equipment, rate: 4, item: "reach:tackle"
construction_zone :lots, name: "The Lots", rooms: %w[reach:north_lot reach:east_lot], wilderness: true, links: true,
                         categories: %w[residential agricultural infrastructure], max_structures: 12
construction_blueprint :shelter, name: "Basic Shelter", category: :residential,
                                 materials: { "reach:timber" => 4 }, work: 3, tools: %w[tag:hammer], durability: 80,
                                 rooms: [{ key: "room", name: "A Shelter", attrs: { indoors: true } }],
                                 decay: { amount: 2, every: 24, weather: { storm: 3 } }, upgrades: %w[reinforced_shelter]
construction_policy tick: 10, key: "reach:key", max_structures_per_owner: 10

configure_construction_blueprint :shelter, durability: 100
remove_construction_blueprint :shelter
```

A blueprint room: `key`, `name`, `description`, `attrs`, `flags`, `props`, `function`, `restricted`, `fixtures`, and `exits` (`{direction: key}` or `{direction: {to: key, door: "name", locked: true}}`).

## Hooks

Trusted pack code. Builders never run code.

| DSL | Called with | Returns |
|---|---|---|
| `construction_function :name` | `(structure, event, data, api)` | a building function of the pack's own. Events: `completed`, `tick`, `damaged`, `repaired`, `ruined`, `upgraded`, `removed`. `data["config"]` is the blueprint's configuration |
| `construction_requirement :name` | `(character, blueprint, site, api)` | nil, or why it can't be planned there |
| `construction_labor :name` | `(character, project, amount, api)` | the work one `build work` gives |
| `construction_quality :name` | `(project, api)` | the finished structure's quality (1–100) |
| `construction_access :name` | `(character, structure, permission, api)` | true to allow |

```ruby
construction_function(:beacon) do |structure, event, data, api|
  api.broadcast(api.world.room(structure["site"]), "The beacon flares!") if event == "damaged"
end
construction_labor(:skilled) { |c, project, amount, api| c["master_builder"] ? amount * 2 : nil }
```

## Script API

`api.construction` is the system. What scripts usually call:

| Call | Does |
|---|---|
| `plan!(character, blueprint, room, dir:, owner:, target:, public:, name:)` | plans a project |
| `start!`, `contribute!(c, p, proto:, qty:, money:)`, `work!`, `hire!`, `cancel!`, `take_over!` | a project's life |
| `revalidate!(project, character)` | asks everything again of a character (raises why not) |
| `plan_upgrade!(c, structure, blueprint)`, `plan_rebuild!` | upgrades and rebuilding |
| `damage!(structure, amount, type:, by:, source:)` | damages a structure (resistances apply) |
| `repair!`, `reinforce!`, `renovate!`, `dismantle!`, `claim!`, `transfer!` | a structure's life |
| `structure_at(room)`, `structures_on(room)`, `structures_near(room)`, `owned_by(ref)` | what stands where, and whose |
| `can?(character, structure, permission)`, `roles_of`, `perms_for` | access |
| `facility_level(room, kind)` | the level of a named facility there |
| `structure(id)`, `project(id)`, `structure_view`, `project_view` | records and copies of them |
| `site_context!(character, blueprint, room, dir:)` | whether (and why not) it could be planned |

Refusals raise `ValidationError` with the reason a player would see.

## Events

Events about a change are published once it has committed.

| Event | Payload |
|---|---|
| `construction_planned` | project, blueprint, site, owner, by, kind |
| `construction_started` | project, by |
| `construction_contributed` | project, by, materials, money, stage |
| `construction_worked` | project, by, amount, stage |
| `construction_worker_hired` | project, worker, by |
| `construction_stage_completed` | project, stage, index, last |
| `construction_blocked` | project, reason |
| `construction_completed` | project, structure, blueprint, kind, owner, by |
| `construction_cancelled` | project, by, why |
| `construction_taken_over` | project, by, from, owner |
| `construction_upgraded` | structure, from, to, by |
| `construction_rebuilt` | structure |
| `construction_damaged` | structure, amount, type, durability, by, source |
| `construction_ruined` | structure, by, type |
| `construction_repaired`, `construction_reinforced`, `construction_renovated` | structure, by (and amount, durability or max) |
| `construction_dismantled` | structure, blueprint, owner, site, by, recovered, why |
| `construction_owner_changed` | structure, from, to, how, by |
| `construction_protection_changed` (1.0.9) | structure, protected, by (staff's `buildadmin protect` or a script's `admin_protect!`) |
| `construction_abandoned`, `construction_reoccupied` | structure, owner or by |
| `construction_access_changed`, `construction_access_denied` | structure, and who or what |
| `construction_room_changed`, `construction_text_submitted` | structure, room, what, by |
| `construction_produced`, `construction_collected` | structure, item and count, or items |
| `construction_utility_changed` | structure, short |
| `construction_charge_paid`, `construction_charge_missed` | structure, kind, amount |

## GMCP

| Package | Sent | Holds |
|---|---|---|
| `Construction.Here` | when you enter a room, and when something there changes | the structures there (with what you may do) and the projects being built |
| `Construction.Projects` | at login, and when one changes | the projects you manage or contribute to |
| `Construction.Structures` | at login, and when one changes | your structures |

`construction_policy protocol: false` switches them off.

## The Studio

The **Construction** workspace (under Organizations and warfare) has six views.

| View | Shows |
|---|---|
| Structures | every structure: owner, place, state, condition; details (rooms and exits, permissions, utilities, history) |
| Projects | every project in progress: stage, progress, what holds it up; details (stages, contributions, workers) |
| Blueprints | a preview: what a blueprint costs in all, the rooms and exits it would make (with a plan), its functions, utilities, terrain, ownership and upgrade path |
| Definitions | categories, blueprints, zones, utilities, workers and the policy, live or in the geography draft, with the problems a draft would add |
| Validation | problems in definitions and in live state |
| Audit | every audited change |

- **Definitions are records.** They are edited, validated, reviewed, published and rolled back with the Studio's records and drafts. The record form applies construction's own rules.
- **Authorization.** Builders read; they see structures and projects only in areas they may build in (an id they may not see answers as not found). Admins see everything, change things, and read the audit.
- **Admin actions** (audited, each naming who made it): finish or cancel a project, remove, protect or re-own a structure, set its durability, approve or reject room texts.
- **The map.** Rooms players built are the world's own rooms, so they are on the Studio map at their coordinates. With Overlays on, the map marks them, what stands at a site, and what is being built there.

## Configuration

`config/yamimud.yml`:

```yaml
construction:
  enabled: true     # false: keep structures, projects and their state but switch the system off
  commands: {}      # rename a command: {build: construct, structures: buildings, buildadmin: constructadmin}
  aliases: {}       # extra aliases: {build: [construct]}
```

`construction_policy` (a pack, or the `construction_policy` record `default`):

| Setting | Default | Meaning |
|---|---|---|
| `tick` | 30 | seconds between ticks |
| `staff_role` | admin | who passes every check |
| `unzoned` | deny | whether land in no zone takes building |
| `property_building` | true | whether anything is built on properties |
| `max_projects_per_character` | 3 | projects one character may have under way |
| `max_structures_per_owner` | 12 | structures one owner may have |
| `max_structures_per_site` | 4 | structures and projects at one room |
| `max_rooms_per_structure` | 12 | rooms a structure may come to have |
| `max_rooms_per_area`, `max_rooms_total` | 300, 5000 | rooms construction may make (0: no limit) |
| `max_contributors` | 50 | players allowed on one project |
| `work_seconds`, `work_amount` | 10, 1 | the breather between spells of work, and what one gives |
| `project_idle_days` | 14 | when an untouched project is cancelled (0: never) |
| `abandon_days`, `claim_days`, `demolish_days` | 30, 7, 0 | see [Maintenance and abandonment](#maintenance-and-abandonment) (0: never) |
| `recover_percent`, `rebuild_percent` | 50, 50 | materials back from dismantling; the cost of rebuilding |
| `repair_step`, `reinforce_max` | 10, 1.5 | percent a repair restores; how far reinforcement goes |
| `descriptions` | free | `free`, `approval` or `off` |
| `utility_scope` | area | `area`, `property` or `owner` |
| `war` | none | `{ transfer: [...], destroy: [...] }` by category |
| `key`, `keys`, `guest_hours` | none, 5, 24 | the key prototype, keys per structure, how long an invitation lasts |
| `announce`, `protocol` | true | messages and GMCP |
| `audit_size`, `history_size`, `max_catchup` | 5000, 100, 10 | record keeping and catching up after downtime |

## Persistence, recovery and security

Files, written through the world's write queue with the rooms, items and money they go with:

| File | Holds |
|---|---|
| `construction/projects/<id>.json` | one project: its stages, what was delivered, worked and paid, its contributors and workers |
| `construction/structures/<id>.json` | one structure: owners, the rooms, exits, doors and fixtures it made, durability, access, stock, upkeep, history |
| `construction/state.json` | the sequence, texts awaiting review, stored utilities |
| `construction/audit.json` | the audit |

Rooms are saved with their area. Materials in escrow are the economy's. The save format (schema 10) is unchanged.

**Units.** Every change that moves money, items, rooms or ownership is one economy unit. If anything in it fails, the records, the rooms (made ones are removed, removed ones come back with their exits and contents), the items and the money are put back, and its events are dropped.

**Restarts and hot reboots** bring everything back: projects with their escrowed materials and equipment, timed stages, charges due, objectives (registered again), utilities stored.

What is prevented:

| Risk | How |
|---|---|
| resource duplication | materials are the very units, moved into escrow and used up once; a stage never takes more than it needs; reserved and worn items are not materials |
| repeated consumption | a stage's materials, its payment and its completion are one unit |
| negative balances | payments are ledger operations; a payer who can't pay is refused before anything changes |
| unauthorized construction | every check made at planning is made again at starting and at completion, of a planner who may be away; a project that fails them is held up with its escrow untouched |
| obstruction of others | a barrier or a link needs authority at both ends; a way back that leads elsewhere is never touched |
| bypassing the world's rules | the world's `no_construction` binds everyone, whatever excuses them the territory's policy |
| unauthorized demolition | the `demolish` permission (the majority owner on a property); staff protection |
| duplicate completion | a project completes inside one unit that checks its status; a handler that calls completion again changes nothing |
| infinite room generation | limits per structure, owner, site, zone, area and world; rooms a blueprint may have |
| permission escalation | nobody gives what they don't hold, by setting, resetting, appointing or inviting; only someone above a role decides about it; nobody changes their own role |
| invalid geography | free directions with a way back, free coordinates, links that lie the right way |
| overlapping structures | reservations for planned projects; occupied coordinates refused |
| destruction of world infrastructure | only what a structure made is removed; nothing that cuts others off; staff protection |
| obstruction by inactive players | idle projects cancelled; abandonment, claiming and clearing |
| hostile text | names and descriptions are plain text, with length limits; optional staff approval |

**The audit** records planning, starting, completing, cancelling and taking over projects, invitations, changes of owner, roles and permissions, room texts, ruin, abandonment, dismantling and every staff action, with who did it.

## Performance

Lookups are indexed: room to structure, site to structures and projects, owner to structures, door to structure, objective to structure. The tick looks at projects in progress and at structures with functions, upkeep or wear.

`bin/bench-construction [sites] [projects] [players] [ticks]` measures a world under load. On the development machine:

| World | Tick (median) | 200,000 room lookups | A move into a structure |
|---|---|---|---|
| 1,200 structures, 600 built rooms, 200 projects with hired workers | 11 ms | 40 ms | 0.17 ms |
| 3,600 structures, 1,800 built rooms, 500 projects with hired workers | 28 ms | 56 ms | 0.20 ms |

The tick runs every `tick` seconds (10 in the example pack).

## The example pack

`content/construction` is an original demonstration set in **Fallow Reach** (`reach:*`): a river landing, a commons and the lots around it.

| Kind | Blueprints | What they show |
|---|---|---|
| Residential | Basic Shelter → Reinforced Shelter → Fortified Residence; Cottage; Cellar; Upper Floor | upgrades without rebuilding; six stages; expansions down and up; restricted rooms; maintenance |
| Commercial | Market Stall → Trading House | business premises open to the public; tax; storage |
| Industrial | Water Wheel; Small Workshop → Advanced Workshop; Storehouse; Infirmary; Kitchen Garden | utilities; a crafting station; storage; healing; production from inputs |
| Defensive | Palisade; Timber Gate → Reinforced Gate → Armored Gate; Watch Tower; Command Post | barriers; warfare objectives; NPC personnel; a faction's headquarters |
| Infrastructure | Footbridge; Public Well | a link over the river; a public work anyone may help build |

Seven zones (the Lots, Market Row, the Works, the Palisade Line, the Wild Verge, the Commons, the Far Bank) show zoning. The Palisade Line may be closed off from the Verge, but not from the Works Yard, which takes no barriers. Three workers (labourers, a master builder, a block and tackle) show hired work. Materials are `reach:timber`, `reach:stone` and `reach:fittings`; a game sells, crafts or extracts its own.

Nothing is genre-specific. Rename everything with `configure_*` or records.

## Limitations

- A room belongs to at most one structure, and a structure's rooms are in its site's area.
- Expansions add rooms and doors; a structure's functions are its blueprint's (an expansion's rooms can carry flags and properties of their own).
- Utilities are shared within a network at once; there are no cables or pipes to lay.
- Hired workers are not NPCs in the room: they are a rate of work. (`housing` personnel are real NPCs.)
- Players damage structures only through the warfare system.
- A structure on a property has no access roles of its own; the property's apply.
- Quality is 100 unless a pack's `construction_quality` hook says otherwise.

## Tests

| File | Covers |
|---|---|
| `test/unit/test_construction_rules.rb` | definitions, validation, packs and records |
| `test/integration/test_construction.rb` | the project lifecycle, materials, cooperation, rooms and exits, access, upgrades, repair and demolition, functions, utilities, upkeep, abandonment, commands |
| `test/integration/test_construction_integrity.rb` | duplication, completion exactly once, transaction failures, restarts and hot reboots, limits, geography, authority, the audit |
| `test/integration/test_construction_hardening.rb` | permission resets and role ranks, projects checked again (with their planner away), both ends of barriers and links, the world's prohibitions, one durability with warfare |
| `test/integration/test_construction_final_hardening.rb` | the territory asked again for upgrades and rebuilding, the world's prohibition inside one property or structure and for forced projects, takeovers that fail, fortifying and reinforcing in either order |
| `test/integration/test_construction_warfare.rb` | warfare objectives, siege, conquest rules; building on properties |
| `test/integration/test_construction_studio.rb` | the Studio's authorization, records and drafts, previews, the map, every view |
| `test/integration/test_construction_performance.rb` | hundreds of structures: ticks, lookups, moves, restart |
