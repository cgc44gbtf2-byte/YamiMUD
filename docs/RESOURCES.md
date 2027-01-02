# Universal Resource System (0.12.0)

Resources are the values an entity spends and recovers: Health, Stamina
and Energy by default, and anything a game adds (Mana, Chakra, Ki, Rage,
Blood, Essence, Faith, Spirit, Focus, Hunger, Thirst...). They are part
of the Universal RPG Library (docs/RPG.md) and share its definitions,
modifiers, transactions, persistence and Studio integration. They are not
statistics, and nothing ties the two together unless a content pack says
so.

This milestone adds no combat, damage formulas, attack resolution,
character death, races, classes, skills, abilities, traits or
transformations. Reaching zero only crosses thresholds. Those may restrict
a few activities, set flags and print a message; what else that means is
for a game's own systems, built on the APIs below.

**0.14.0:** the optional combat system ([COMBAT.md](COMBAT.md)) spends
action costs through reservations and `rpg.atomic` with op ids, applies
damage as `consume(health, partial: true)`, and treats exhaustion of its
`vital` resource (Health) as defeat by its death policies. Without the
`combat` pack nothing of that applies.

## Contents

- [Using it](#using-it)
- [The default resources](#the-default-resources)
- [How a resource works](#how-a-resource-works)
- [Recovery and decay](#recovery-and-decay)
- [Operations and transactions](#operations-and-transactions)
- [Thresholds, exhaustion and costs](#thresholds-exhaustion-and-costs)
- [Statistics: only explicit links](#statistics-only-explicit-links)
- [Players and NPCs](#players-and-npcs)
- [Persistence](#persistence)
- [Offline characters](#offline-characters)
- [Content-pack DSL](#content-pack-dsl)
- [Ruby API](#ruby-api)
- [Players: commands, prompt, GMCP, MSDP, web client](#players-commands-prompt-gmcp-msdp-web-client)
- [Staff command](#staff-command)
- [Resource Designer (Studio)](#resource-designer-studio)
- [Security](#security)
- [Performance (measured)](#performance-measured)
- [Tests](#tests)
- [Limitations](#limitations)

## Using it

Add `resources` to `game.content_packs`. It works with or without `rpg`,
the statistics pack. The shipped `config/yamimud.yml` lists both. A game's
own pack, listed after it, refines it:

```ruby
rename_rpg_resource :energy, "Chakra", abbrev: "CHK"
configure_rpg_resource :health, max: 500, npcs: true
remove_rpg_resource :stamina
```

The DSL word is `rpg_resource` because `resource` already declares
gathering nodes (0.9.0). The Studio's record type is `rpg_resource` for the
same reason. Without any pack declaring resources, nothing in this document
runs: no entity gets resources, the prompt is unchanged and no protocol
message is sent.

## The default resources

| | Health (HP) | Stamina (STA) | Energy (ENG) |
|---|---|---|---|
| Maximum | 100 | 100 | 100 |
| Recovery | 0.5/s after 6 s without use; ×2 sitting, ×3 resting, ×5 asleep | 2/s after 2 s; ×1.5 / ×2 / ×3 | 0.25/s after 4 s; ×2 resting, ×3 asleep |
| Offline | full rate | full rate | half rate |
| Capacity policy | keep percentage | keep percentage | keep value |
| Thresholds | `wounded` < 25%; `spent` < 1 (no `move`) | `winded` < 20%; `exhausted` < 1 (no `move`) | `drained` < 10% |
| Costs | | `move`: 1 × the terrain and exit movement cost | |

They are independent of the eight statistics:

- Health is not derived from Durability.
- Stamina is not derived from Strength, Speed or Durability.
- Energy capacity is not derived from Energy Control or Ability Output.

The tests check this both ways: statistics change, resources do not; and
resources work in a game with no statistics at all.

## How a resource works

Each resource an entity has keeps:

| | |
|---|---|
| current value | between the minimum and the effective maximum |
| base maximum | the definition's, the NPC prototype's, or the entity's own |
| capacity progression | permanent increases (or decreases) of the maximum |
| natural maximum | base + progression, clamped to `min..limit` (and through a pack's `capacity_rule`, if any) |
| effective maximum | the natural maximum with `max` modifiers (the statistics' modifier engine: operations, stacking, priorities, expiry, persistence) |
| reservations | amounts set aside under a token (with an optional expiry) |
| last use | for the recovery delay |

A **capacity policy** says what the current value does when the maximum
changes (a modifier, progression, an equipment change):

- `value` keeps the value (clamped to the new maximum).
- `percent` keeps the fraction: 50/100 becomes 100/200.
- `difference` applies the change: 50/100 becomes 150/200.

Modifiers on resources use the statistics' modifier engine with a `target`:
`max`, `regen` (the recovery amount) or `decay`. An `override 0` on `regen`
suppresses recovery. An expiring modifier counts exactly until it expires:
a projection across an expiry uses each rate for its own stretch of time.

## Recovery and decay

Nothing is ticked. A resource stores its value at its last settle, the time
of that settle, and its maximum then. Its value at any moment is computed
from those and the rates in force. A value is written back (settled) only
when an operation changes it, or when something its rates depend on
changes:

- it moved (environment factors);
- it sat, rested, slept or stood up (rest factors);
- a `max`, `regen` or `decay` modifier was added, removed or expired;
- it logged in or out;
- a pack calls `api.rpg.resettle(entity)` because one of its conditions changed.

So 33,000 recovering values cost nothing until they are looked at.

A **recovery policy** (`regen_policy`) has:

| | |
|---|---|
| `rate` | per second, or `interval` + `amount`: so much every so many seconds |
| `delay` | seconds after the last use before recovery starts |
| `rest` | factors by position: `sit`, `rest`, `sleep`. On the ground (1.0.33) half of what furniture adds, unless the room has the flag `bed` |
| `environment` | factors for `terrain:<id>`, `flag:<room or entity flag>`, `indoors`, `condition:<pack condition>` |
| `requires` | conditions that must all hold, else no recovery (`resting`, `!indoors`, `flag:sanctuary`...) |
| `decay` | per second, always (hunger, rage cooling down) |
| `offline` | true: time away counts, times `offline_factor`; false: online-only (the time away counts for nothing) |

Rates are decided when a resource settles and kept until the next settle.
A projection never applies a later room's factors to time spent in an
earlier one. Interval recovery keeps its rhythm across spending (the
anchor is kept), does not bank up while full, and restarts after the
delay. Before the delay ends only decay runs; after it, recovery and decay
run together. Each piece is linear, so clamping at its end is exact.

## Operations and transactions

Every change is a transaction: all of it happens or none of it does.

| operation | |
|---|---|
| `consume(entity, res, n, partial: false)` | spends `n` ≥ 0 from what is available (current − reserved − minimum); not enough raises `RPG::InsufficientResource` (`resource`, `needed`, `available`) unless `partial: true` |
| `restore(entity, res, n)` | up to the effective maximum, never above it; returns what was added |
| `set_resource(entity, res, v)` | within minimum..maximum |
| `reserve(entity, res, n, token:, ttl:)` | sets aside `n`: it stays in the value but cannot be spent elsewhere |
| `release(entity, res, token)` | gives the reservation back |
| `commit_reservation(entity, res, token, n = all)` | spends it (or part of it; the rest is released) |
| `transfer(from, to, res, n, to_resource:, rate: 1, exact: false)` | moves `n`; the receiver gets `n × rate` (0 < rate ≤ 1: nothing is created); only what fits is taken, or `exact: true` refuses |
| `modify_max(entity, res, base:, progression:, add_progression:)` | the individual base maximum (`false`: back to the default) and capacity progression; the capacity policy applies |
| `apply_regeneration(entity, res, seconds)` / `apply_decay(...)` | explicit pulses ("a potion worth 30 seconds of recovery") |
| `exert(entity, activity, scale:)` | pays an activity's costs from every resource that charges for it |
| `atomic { \|a\| a.on(x).consume(...); a.on(y).restore(...) }` | any of the above, and statistics changes, across several entities, all or nothing |

Every amount is checked: it must be a finite number within ±10¹², and
amounts spent, restored, reserved or moved cannot be negative. Unknown
resources, and resources the entity lacks, are refused.

`op_id:` (on every operation, or on `atomic`) makes a change at-most-once.
Each entity keeps its last 64 operation ids, saved with it, so a retried
operation (a lost acknowledgement, a duplicated request) raises
`DuplicateOperation` and changes nothing, also after a restart.

## Thresholds, exhaustion and costs

A threshold is `below:` or `above:` a value or a percentage of the
effective maximum. While inside it, an entity:

- has its `flags` (`api.rpg.resource_flag?(entity, "exhausted")`);
- cannot use the commands or activities in `restrict` (`move` is
  movement; `all` is every command except `rpg.unrestricted_commands`);
- got the `message` when it entered.

Crossings publish `:resource_threshold` (entity, resource, threshold,
entered, value, max). Crossings caused by recovery or decay are
*scheduled* (one look ahead for each character, called off when they leave): the time the value will cross the next threshold is computed
and queued, never polled. This happens only when something listens for the
event, or for players whose thresholds have messages.

There is no death and no damage. A game decides what `spent` means, for
example a pack handler that makes the character fall unconscious.

**Costs** are per activity (`cost :move, 1`). Movement pays them
automatically:

- the cost is the resource cost times the terrain and exit movement cost;
- a move is refused when it cannot be afforded or a threshold restricts `move`;
- it is paid after the move.

A game's own activities use `api.rpg.exert(entity, :swim)`.

## Statistics: only explicit links

Nothing is derived from statistics by default. A pack that wants such a
link declares it:

```ruby
capacity_rule { |entity, resource, natural_max, api| resource == "health" ? natural_max + api.rpg.value(entity, :durability).to_f * 2 : natural_max }
regen_rule    { |entity, resource, per_second, api| per_second }
cost_rule     { |entity, resource, activity, amount, api| resource == "stamina" && activity == "move" ? amount / 2 : amount }
```

When any capacity or recovery rule exists, a statistics change first
settles that entity's resources and then refreshes their maxima and rates.
Hooks run guarded: an exception is logged and ignored.

## Players and NPCs

**Players** have every resource defined with `players: true` (the
default). **NPCs** have:

- those their prototype lists in its `resources` field;
- those defined with `npcs: true`;
- any given to them individually (`rpgres <npc> give health`).

A prototype entry is `{"max": 200, "start": "full" | "50%" | 120}`, a plain
maximum, or `null` (this kind of NPC lacks it). Individual overrides (base
maximum, progression, omit/give) are saved with the NPC.

Entities without resources, and saves from earlier versions, keep working
unchanged. NPCs that have resources but no statistics do not gain
statistics.

## Persistence

A resource is saved inside the entity's `stats` block (format v2;
v1 blocks are migrated on load):

```json
"res": {"health": {"v": 80.0, "t": 1796442249.6, "m": 120.0, "u": 1796442200.0, "a": 1796442240.0,
                   "base": 150, "prog": 10, "rsv": {"cast-7": [20.0, 1796442260.0]}}},
"romit": ["energy"], "st": 1, "ops": ["pay-77"]
```

Values are wall-clock based, so a restart, crash recovery or copyover
continues them where they were. A player's resources are settled as they
log out, and recovered by the policy's offline rules as they log in.

Durability follows the statistics' rules:

- a change to a player, or a change with `by:` (staff, Studio), is durable
  before it is acknowledged;
- an NPC's own changes go with the next snapshot.

Backups, the fallback store and the journal are the engine's own.

The saved form of a block is built once per change, and frozen. Snapshots
and the fragment audit reuse it (see [Performance](#performance-measured)).

## Offline characters

Admins may inspect and change the statistics and resources of players who
are not in the game. This goes through `rpgstat`, `rpgres`, the Studio
inspectors, or `engine.offline` in Ruby. It is built so that:

- **it never conflicts with a session.** A character in the world
  (playing, link-dead, or being saved on logout) is refused: use the live
  tools. While an edit runs, the character is locked, and logging in
  answers "being updated by staff; try again in a moment". Locks are held
  for at most 30 s.
- **it never writes stale data.** The save file is read, recovered to now
  (offline recovery, as a login would), changed in one RPG transaction,
  then read again just before writing. If it is not exactly what the edit
  started from, nothing is written.
- **the write is atomic.** One storage transaction, journaled like every
  other. The reply (and the Studio's response) comes when it is written,
  and every edit is audited (`OFFLINE <name> changed by <who>`).

## Content-pack DSL

```ruby
regen_policy :meditation, rate: 1, requires: %w[resting], environment: { "flag:shrine" => 2 }, offline: false
rpg_resource :mana do
  name "Mana"; abbrev "MP"; max 100; start "40%"; decimals 1; color "blue"; order 4
  description "Magical reserve."
  regen :meditation
  capacity_policy :percent            # value | percent | difference
  limit 5000                          # highest the maximum can ever become
  threshold :drained, below: "10%", restrict: %w[cast], flags: %w[drained], message: "Your mana is gone."
  cost :cast, 8
end
rpg_resource :rage, abbrev: "RG", max: 100, start: 0, npcs: true, regen: :cooling
regen_policy :cooling, decay: 2
regen_condition(:in_temple) { |entity, api| entity.room&.flag?("temple") }   # "condition:in_temple"
on_resource_change { |e| ... }        # = on(:resource_changed)
on_resource_threshold { |e| ... }     # = on(:resource_threshold)
configure_rpg_resource / rename_rpg_resource / remove_rpg_resource
configure_regen_policy / remove_regen_policy
capacity_rule / regen_rule / cost_rule
```

Definitions are validated when a pack loads. A pack with an invalid
resource is refused whole, as for statistics. Checked:

- max > min; limit ≥ max; start is full, a value in range or a percentage;
- decimals 0–6; the capacity policy;
- the recovery policy exists; rates are non-negative and bounded;
- interval and amount come together;
- factors are 0–1000; environment and `requires` use the documented keys;
- thresholds: a direction, a value or 0–100%, at most 16;
- costs are non-negative.

## Ruby API

`api.rpg` (content packs) and `engine.rpg`:

```ruby
rpg.resource_value(e, :health); rpg.resource_max(e, :health); rpg.resource_sheet(e)
rpg.consume(e, :stamina, 5); rpg.restore(e, :health, 10); rpg.set_resource(e, :energy, 0)
rpg.reserve(e, :energy, 30, token: "spell-42", ttl: 10); rpg.commit_reservation(e, :energy, "spell-42")
rpg.transfer(a, b, :energy, 20, rate: 0.8)
rpg.modify_max(e, :health, add_progression: 10)
rpg.apply_modifier(e, resource: :health, target: "max", op: "percent", value: 20, source: "item:ring", duration: 600)
rpg.atomic(by: "skill:drain", op_id: "drain-#{id}") { |a| a.on(caster).consume(:energy, 20); a.on(target).consume(:health, 5) }
rpg.exert(e, :swim, scale: 2); rpg.exertion_costs(e, :swim); rpg.can_afford?(e, costs)
rpg.thresholds_of(e); rpg.resource_flags(e); rpg.restriction(e, "cast")
rpg.resettle(e)                                   # a regen condition of yours changed
engine.offline.edit("Name", by: "admin") { |char, rpg| rpg.set_resource(char, :health, 50) }
```

Events: `:resource_changed` (entity, resource, value, was, max, reason, by: who made the change when the caller passed `by:`; 1.0.0, used to credit a party's healers)
and `:resource_threshold`. Both are published only when something
subscribes.

These are the interfaces future systems use:

- combat costs and damage: `atomic`, `consume`;
- equipment and traits: `max`/`regen` modifiers with sources;
- skills and abilities: `exert`, `cost_rule`, reservations;
- transformations: `modify_max`, modifiers, capacity policies.

## Players: commands, prompt, GMCP, MSDP, web client

- `resources [resource]` (aliases `vitals`, `res`; configurable with
  `rpg.resource_command` and `rpg.resource_aliases`) shows bars, values,
  maxima, reservations, net recovery and thresholds. One resource shows its
  maximum (base, progression, natural, effective), recovery (rate,
  interval, delay, decay), thresholds and modifiers (sources if
  `rpg.show_sources`).
- **Prompt**: `rpg.prompt: off | numbers | bars`, with
  `rpg.prompt_resources` and `rpg.bar_width`. For example
  `<HP 80/100 STA 100/100 ENG 45/100> >`.
- **GMCP**, to the player's own client only:
  - `Char.Vitals {"health": 80, "health_max": 100, ...}` (`rpg.vitals`,
    `rpg.vitals_all`);
  - `Char.Resources {"resources": [{id, name, abbrev, color, value, max, min, reserved, per_second, thresholds, modifiers, load}]}`. `load` (true) is there for a resource that starts empty, such as heat: it is well when it is low *(1.2.0)*.
  - Both are sent on login and after a change, and only when they differ
    from the last ones sent.
  - While values recover or decay, only `Char.Vitals` is refreshed, at
    most once per `rpg.vitals_interval` (1 s), and only if a displayed
    (rounded) value moved.
  - These refreshes are spread round-robin over ten runs per interval.
  - A player who is full and idle gets nothing; neither does a player with
    no connection.
- **MSDP**: `HEALTH`, `HEALTH_MAX`, `STAMINA`, ... (one pair per
  resource), and `RESOURCES` (`{ABBREV: {NAME, VALUE, MAX}}`).
- **Classic web client** (`/classic`; the [new one](WEB_CLIENT.md) has a panel) draws a bar per resource from
  `Char.Resources` (colour, value/max, reserved part hatched, ↑/↓ while
  recovering or decaying).

## Staff command

```
rpgres <who> [resource]                      all, or one in detail
rpgres <who> set|consume|restore <resource> <n>
rpgres <who> max <resource> <n|default>      individual base maximum
rpgres <who> progress <resource> <n>         capacity progression
rpgres <who> mod <resource> <max|regen|decay> <add|percent|mult|override> <n> [seconds] [id]
rpgres <who> unmod <modifier id>
rpgres <who> reset <resource>                back to its starting value and maximum
rpgres <who> omit|give <resource>
```

Permissions:

- builders: NPCs in areas they build;
- admins: players, including players who are not in the game (the save
  file; see above).

`rpgstat` gained the same offline support. Changes are audited
(`RESOURCES <who> <what> by <who>`).

## Resource Designer (Studio)

The **Resources** tab in the Studio:

- **Definitions**: resources and recovery policies, with their origin.
  They are global records, edited by admins in the geography draft, and
  validated, published, revised and rolled back with it. A broken
  definition blocks publishing. NPC prototype resources are the prototype
  field `resources` (area drafts).
- **Simulation**: a resource over time on a stand-in, with no world change.
  It uses the engine's own projection, from a chosen start, position,
  environment factor, "just used" delay, draft or live definitions, and
  modifiers.
- **Live inspector**: the values, maxima, recovery, thresholds, flags and
  modifiers of an NPC, an online player or (admins) an offline player.
  Each edit is one audited transaction: set, consume, restore, base
  maximum, progression, reserve, release, commit, modifiers, reset,
  omit/give.

Endpoints:

- `GET /api/resources/defs`
- `GET /api/resources/entity?id=`
- `POST /api/resources/entity` (`{"id", "changes": [...]}`)
- `POST /api/resources/simulate`

The statistics endpoints accept offline players too.

## Security

- No Ruby from builders or players. Definitions from the Studio are data.
  Capacity, cost and recovery rules and conditions come only from content
  packs.
- Every operation validates its numbers, and nothing is created by
  transfers.
- Reservations are bounded (32 per resource), as are modifiers (as for
  statistics) and recent operation ids (64).
- Who may change what:
  - NPCs: their area's builders;
  - players: admins;
  - definitions: admins, through drafts.
- Every staff and Studio change is audited.
- GMCP and MSDP carry only the player's own values.

## Performance (measured)

`bench/stats.rb` ran in the same world and conditions as 0.11.0:
25,689 rooms, 10,000 NPCs (4,000 with minds) and the autonomous
simulation, on 2 vCPUs with Ruby 3.3.6. The run had:

- 1,000 players, with the eight statistics and 264,000 modifiers;
- Health, Stamina and Energy for all 11,000 entities (33,000 values), all
  started below their maximum so that every one of them is recovering.

Results are in `bench/results/resources-0.12*.json` and
`stats-0.12*.json`. Everything below is measured on this machine, not
estimated. Runs on a shared 2-vCPU machine vary: in repeated runs of the
same configuration the loop p99 differed by up to about 2×.

**Operations** (one entity, inside the running game; µs):

| | p50 | p99 |
|---|---|---|
| read a value (recovery computed lazily) | 4.0 (mean) | |
| `api.rpg.resource_value` | 6.9 (mean) | |
| consume | 27 | 95 |
| restore | 21 | 83 |
| consume with `op_id` | 26 | 59 |
| consume with change and threshold listeners | 41 | 85 |
| reserve + commit | 55 | 177 |
| transfer between two entities | 55 | 184 |
| atomic change across three entities | 67 | 228 |
| resettle three resources (after a move) | 32 | 89 |
| command restriction check | 14 (mean) | |

| Other measurements | |
|---|---|
| Initialisation | 129 µs per entity (three resources each). |
| Memory | +15 MB RSS for 33,000 values (1.4 KB per entity). |
| Players' resources sheet | 30–56 µs (two runs). |

**Steady state**, 60 s. The "resources" rows also stream about 980
resource operations a second (consume, restore, movement exertion) on top
of 0.11.0's change stream: about 490 statistic modifier changes and 365
expiries a second.

| Run | CPU | Loop probe p50 / p99 / max | GC |
|---|---|---|---|
| Library off | 22.1% | 0.28 / 3.2 / 35 ms | 23 runs, 1.6 s |
| Statistics + changes (0.11.0 workload) | 28.1% | 0.27 / 10.8 / 59 ms | 36 runs, 2.6 s |
| + resources, players without connections | 34.8% | 0.31 / 26.7 / 51 ms | 35 runs, 3.2 s |
| + resources, 1,000 connected players receiving updates | 41.2% | 0.30 / 44.4 / 305 ms | 50 runs, 5.2 s |
| Library off, production GC settings | 23.0% | 0.31 / 3.9 / 28 ms | 14 runs, 1.5 s |
| Statistics + changes, production GC settings | 28.9% | 0.28 / 13.9 / 86 ms | 19 runs, 2.7 s |
| + resources, no connections, production GC | 32.8% | 0.26 / 21.1 / 130 ms | 17 runs, 2.7 s |
| + resources, connected, production GC | 39.9% | 0.34 / 35.3 / 150 ms | 15 runs, 3.3 s |

In the connected runs each player has a stand-in session that takes GMCP
and text without a network. 965 of the 1,000 were recovering at any time;
they received 873 GMCP messages (255 KB) a second in all. The
"players without connections" runs were taken before the final changes to
client refreshes (below); those changes do not affect players without a
connection.

- **Holding and recovering 33,000 values costs nothing per tick.** No
  timer looks at them. The cost of the resource rows is the operation
  stream and, with connections, the client updates.
- **The client updates were the largest cost found, and were reduced.**
  - The first measurement sent both GMCP packages on every refresh, in
    four bursts per second. That gave 1,495 messages and 550 KB a second,
    45.5% CPU, a loop p99 of 96 ms and a maximum of 311 ms.
  - Now periodic refreshes send only `Char.Vitals`, in ten smaller
    batches. `Char.Resources` follows actual changes only.
  - Players without a connection are not refreshed, and get no threshold
    scheduling.
- **The p99 and maximum are GC pauses.** The heap holds about 2.8 million
  live objects, mostly the 264,000 modifiers. Production GC settings
  (`contrib/yamimud.service`) cut GC runs to about a third, and lowered
  the maximum pause in the connected run from 305 to 150 ms.
- **The stream rates are deliberately far above normal play.** 980
  resource operations and 490 modifier changes a second across 11,000
  entities is a stress load, not an estimate of real usage.

**Persistence:**

| | Library off | Statistics | Statistics + resources |
|---|---|---|---|
| Full snapshot, serialised from scratch | 0.70 s, 7.9 MB | 2.7 s, 43.4 MB | 2.4–3.7 s, 47.3 MB |
| Full save until durable | 1.4–1.8 s | 2.8–3.1 s | 3.0–4.4 s |
| Data directory | 29 MB | 63 MB | 66 MB |
| Restart boot | 1.6–2.1 s | 2.6–3.2 s | 3.1–3.6 s |

Ranges are the normal and production-GC runs. After the restart, statistics
matched their values before it. Every resource had the same maximum and a
value no lower than before (they kept recovering while the server was
down).

### The GC pressure and snapshot cost found in 0.11.0

**Allocations per operation**, measured with `GC.stat` (objects; µs where
timed):

| | before | after |
|---|---|---|
| consume / restore | 74 | 30 |
| resource read | 5 | 2 |
| apply a statistic modifier | 47 | 44 |
| a block's saved form | 59 (22.6 µs) | 0 (0.04 µs: cached until the next change) |
| an entity's JSON | 138 (86 µs) | 79 (47 µs) |
| threshold check | arrays per check | none (bit masks) |

How:

- the saved form is built once per change, frozen and shared;
- the undo log copies a resource's state once per transaction;
- a value change no longer recomputes recovery rates;
- the key strings are built once;
- transaction collections are created only when needed;
- reads return a value without arrays.

What these changes do in the running game:

- The fragment audit (250 entities a second) and every re-serialisation of
  an NPC now reuse the cached stats form.
- Autosaves stay incremental: only entities that changed are serialised
  again.

What remains:

- **A full snapshot is still dominated by the 264,000 saved modifiers.**
  Their JSON accounts for about 35 of the 47 MB. That is the data itself;
  a smaller encoding would mean a new save format, left for a later
  milestone. Resources add 3.9 MB for 33,000 values.
- **GC time grows with the number of live objects and the change rate.**
  The production GC settings are the practical remedy measured here.


## Tests

- `test/unit/test_resources.rb` (24 tests):
  - the defaults and their independence from statistics;
  - resources without statistics and statistics without resources;
  - custom resources;
  - validation;
  - consume, restore and set; invalid numbers;
  - reservations; atomic multi-entity transactions; duplicate operations;
  - transfers;
  - lazy recovery with delay; interval recovery; suppression, expiry and
    environment; decay and pulses;
  - capacity policies; optional statistic links;
  - thresholds and scheduled crossings; movement costs;
  - NPC prototypes; persistence and migration; offline and online-only
    recovery; Studio records.
- `test/integration/test_resources.rb` (7 tests):
  - the players' command and prompt; movement and exhaustion;
  - staff commands with permissions and audit;
  - GMCP and MSDP change-only updates;
  - restart with offline recovery;
  - offline inspection and editing: locks, refusal while online, the
    stale-write check;
  - the Resource Designer: authorization, simulation, live transactional
    edits, drafts, publishing, rollback, prototype resources, offline edits.
- `test/integration/test_rpg_processes.rb` (`TestResourceProcesses`): the
  real launcher, with acknowledged changes surviving SIGKILL, and copyover.

**Result (measured):** the whole suite passed on both reactors with
`RUBYOPT=-W2`: 362 runs, 4,894 assertions, 0 failures, 0 errors, 0 skips
(130 s). No warnings, including method redefinitions; the two the 0.11.0
suite produced were removed (a test helper that redefined a singleton
method, and an unused variable in the Studio's room-move endpoint).

## Limitations

- Conditions (`condition:<name>`) are read when a resource settles. A pack
  whose condition changes on its own calls `api.rpg.resettle(entity)`.
- Offline recovery uses the rates of the place and posture at login (rest
  factors do not apply while away; `offline_factor` does).
- Expired modifiers of a player who is offline are dropped at login. Their
  effect on offline recovery stops at logout, not at their expiry.
- Thresholds crossed while offline are not announced; the next crossing is.
- Interval recovery is scheduled for thresholds as an average rate, then
  re-checked (at most one check every 0.25 s per entity).
