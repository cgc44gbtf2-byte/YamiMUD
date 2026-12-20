# Universal RPG Library: statistics (0.11.0)

YamiMUD 0.11.0 adds a statistics foundation for future RPG systems. It is **optional**: the library stays dormant until a content pack declares statistics, and the engine runs exactly as before without it. It is **universe-independent**: the engine knows no statistics of its own. The eight defaults live in the `rpg` content pack, as plain data that a game can rename, reconfigure, extend or replace.

What this milestone does **not** contain, by design:
- combat, damage or attack resolution;
- health, stamina, energy reserves, experience;
- races, classes, skills, abilities, traits, transformations;
- any lore.

It provides the statistics those systems will build on, and the extension points they will use.

**0.14.0:** the optional combat system ([COMBAT.md](COMBAT.md)) reads statistics through policy weights (`speed`, or explicitly `controller.reflexes`), adds injury and state modifiers (sources `injury:<id>`, `state:<id>`, `penalty`), and never copies a controller's statistics to the combatant it operates.

**0.13.0:** equipment modifiers (category `equipment`, sources `item:<id>`, `set:<id>`, `encumbrance`, transient) come from the equipment system; see [EQUIPMENT.md](EQUIPMENT.md).

**0.12.0:** health, stamina and energy reserves (and any other resource) are now the Universal Resource System, in [RESOURCES.md](RESOURCES.md). They share this library (definitions, modifiers with a `target`, transactions, persistence), but stay independent of the statistics. Also changed for statistics in 0.12.0:
- the saved block is format v2 (v1 is migrated on load);
- an NPC with no prototype statistics keeps its statistics once given (the `st` flag);
- transactions can span several entities (`rpg.atomic`) and take an `op_id` (at-most-once);
- admins can inspect and change offline players with `rpgstat` and in the Studio;
- the saved form is built once per change.

## Contents

1. [Using it](#using-it)
2. [The eight default statistics](#the-eight-default-statistics)
3. [How values are calculated](#how-values-are-calculated)
4. [Modifiers](#modifiers)
5. [Ranks](#ranks)
6. [Players and NPCs](#players-and-npcs)
7. [Persistence](#persistence)
8. [Content-pack DSL](#content-pack-dsl)
9. [Ruby API (content packs and future systems)](#ruby-api)
10. [Players: commands, GMCP, MSDP](#players-commands-gmcp-msdp)
11. [Staff command](#staff-command)
12. [World Building Studio: Statistics Designer](#statistics-designer)
13. [Security](#security)
14. [Performance (measured)](#performance-measured)
15. [Tests](#tests)
16. [Architectural decisions](#architectural-decisions)
17. [Limitations](#limitations)

## Using it

Add `rpg` to `game.content_packs` (the sample `config/yamimud.yml` does). Every player then gets the eight statistics at their next login, and NPCs whose prototype has a `stats` field have them too. Remove `rpg` and the library goes dormant again; saved statistics are kept untouched.

```yaml
game:
  content_packs: [example, worldkit, rpg, mygame]   # mygame may rename or change rpg's statistics
rpg:
  command: stats
  format: table            # or compact
  show_sources: true
```

## The eight default statistics

The default ids, names and abbreviations:

| Category | Id | Name | Abbreviation |
| --- | --- | --- | --- |
| Physical | `strength` | Strength | STR |
| Physical | `speed` | Speed | SPD |
| Physical | `durability` | Durability | DUR |
| Sensory and Reactive | `reflexes` | Reflexes | REF |
| Sensory and Reactive | `perception` | Perception | PER |
| Energy and Ability | `energy_control` | Energy Control | ENC |
| Energy and Ability | `ability_output` | Ability Output | ABO |
| Cognitive | `intelligence` | Intelligence | INT |

What each one measures, and what it deliberately does not:

- **Strength** is physical force. It is not speed, reaction time or resilience.
- **Speed** is how quickly actions are carried out once begun. It is not reaction time or awareness.
- **Durability** is withstanding physical damage and strain. It is not health, stamina, regeneration or specialised resistances.
- **Reflexes** is how soon a response to a detected stimulus begins. It cannot react to what is not perceived.
- **Perception** is detecting and interpreting sensory information. It grants no senses a character lacks.
- **Energy Control** is the efficiency and precision of energy use. It is not reserves or raw potency.
- **Ability Output** is the raw potency of special abilities. It is not reserves, mastery or physical strength.
- **Intelligence** is learning, analysis and planning. It is not knowledge, experience or mastery.

All eight default to start 10, range 0–1000, and the letter ladder below. The full descriptions are in `content/rpg/pack.rb`; the Studio and `stats <statistic>` show them.

**Independence.**
- No statistic is computed from another.
- Categories only organise; they create no mathematical links.
- Modifiers are numbers, never formulas over other statistics, so circular dependencies are impossible by construction.
- There is no overall power rating and no Luck.

The tests set each of the required lopsided combinations, such as high Strength with low Speed, and check that changing one statistic never moves another.

**Separate mechanics** are not statistics and are not implemented here: health, stamina, energy reserves and capacity, regeneration, accuracy, evasion, critical chance, weapon and technique mastery, resistances, experience, races, classes, traits and transformations. Their future systems connect through:

- **Modifier source categories.** `equipment`, `passive`, `trait`, `race`, `class`, `transformation`, `ability`, `environment`, `temporary`, `permanent`, `admin` and `companion` (0.26.0: the companion system's abilities, mastery, milestones, evolution, rebirth, synchronization); packs may add more with `modifier_source`. A system applies its modifiers under its category and removes them by source, as in `remove_modifiers(entity, source: "item:n-12")`.
- **Events.** `:stat_changed` and `:stat_rank_changed`.
- **Hooks.** `progression_rule`, `starting_stats` and `migrate_stats`.
- **API.** `api.rpg` (below).

## How values are calculated

```
natural   = clamp(base + progression), rounded
effective = natural → stacking → operations in policy order → clamp → round
```

The stages, in order:

1. **Base.** For players, their own stored starting point. For NPCs, the prototype's default, unless the NPC overrides it; otherwise the definition's `start`.
2. **Progression.** Permanent development, which can be negative. Natural and effective values are always kept apart.
3. **Stacking.** Modifiers are grouped by statistic, operation, stacking policy and the policy's group. Each group keeps what its mode says:
   - `stack`: all of them, or the newest `max_stacks`.
   - `highest` / `lowest`: one by value.
   - `latest`: the most recently applied.
   - `unique`: the first; a second is refused when applied.
4. **Operations**, in the policy's `order` (default add → percent → mult → override). Within one operation they go by priority, then id, so the result never depends on storage order.
   - `add` adds the sum of the values.
   - `percent` multiplies by (1 + Σ/100), or by each (1 + p/100) with `percent_mode: compound`.
   - `mult` multiplies by each value.
   - `override` replaces the value; the highest priority wins.
5. **Clamp** to the statistic's `min..max`, then **round** (`round`, `floor`, `ceil` or `none`, to the policy's decimals or the statistic's own).

Every step can be shown: the `rpgstat <who> <statistic>` command, the Studio's preview and inspector, and `api.rpg.explain`.

## Modifiers

Each modifier carries:

| Attribute | Meaning |
| --- | --- |
| `id` | Unique per entity. Default `<definition or category>:<source>:<stat>`, so the same source applying the same thing again **replaces** it instead of doubling. |
| `stat` | Target statistic. |
| `source` | What applied it: `item:n-12`, `spell:haste`, `admin:alice`… |
| `category` | Source category (see above). |
| `op` | `add`, `percent`, `mult` or `override`. |
| `value` | Finite and within ±10¹². Percent is ≥ −100; mult is 0–10⁶. |
| `stacking` | Policy id: `stack`, `highest`, `lowest`, `latest`, `unique`, or a pack or Studio policy. |
| `priority` | −1000…1000. |
| `duration` / `expires_at` | Wall-clock expiry. |
| `persistence` | See [Persistence](#persistence). |
| `definition` | The modifier definition it came from, if any. |

**Modifier definitions** (`stat_modifier`) are reusable templates. They set the statistic, operation, value, category, stacking, priority, duration and persistence; a call can override any of them.

**Expiry is event-driven.** Modifiers with an expiry go into one min-heap, and a task every 0.25 s pops only those due, spending at most `expiry_budget_ms` (5 ms) per check. Entities are never scanned. A value read in between already ignores an expired modifier: each cached value records when its next modifier expires.

**Where a modifier comes from, as players see it** (1.0.11). Commands
name sources in words (`Presentation::Sources`): an item by its name, a
set, a technique, a gear rank ("your weapon rank"), a state, an injury,
encumbrance ("what you carry"). A pack names its own:

```ruby
modifier_source_label(:my_blessings) { |source, modifier_id, entity, api| "the Saint's blessing" }
```

(nil falls back to the source's words). Staff see the ids as well.

## Ranks

Ranks are names for ranges of numbers. Numbers stay authoritative, and ranks never add power.

- **Threshold ladders.** Named ranks with their lowest values, such as the example E, E+, D, …, SSS+, Z, Z+ (`letters` in `content/rpg`).
- **Level ladders.** `start`, `step`, `max_level` and a `label` such as `"Level %d"`.
- **Per statistic.** Each statistic names its own ladder, or none.
- **Natural and effective ranks** are computed from the natural and the effective value. A temporary modifier changes only the effective rank.
- **Transitions.** Every promotion or demotion publishes `:stat_rank_changed` with `kind` (natural or effective), `from`, `to` and `promoted`.

**Skills** (1.0.0) are statistics of scope `skill`, with ranks, progression, modifiers and transactions from this library and their own commands, sheet and GMCP package. See [SKILLS.md](SKILLS.md).

## Players and NPCs

- **Shared framework.** Players and NPCs use the same framework (`Entity#stats`).
- **Players** get the statistics at their first login under the library, or at creation. They start from the definitions' start values plus any `starting_stats` hooks, and keep their own base values afterwards.
- **NPCs** have statistics when their prototype has a `stats` field, for example `{"strength": 40, "intelligence": null}`. `null` means this kind of NPC lacks that statistic.
  - Changing the prototype's defaults (draft → publish) moves every NPC that does not override them.
  - Individual NPCs can override their base, progression and modifiers.
- **Other NPCs and items** have no statistics unless given some (`ensure_stats`). Nothing in the world is required to have statistics.
- **Optional per entity.** A statistic can be removed from one entity (`omit`) and given back (`restore`).
- **Transactions.** Every change goes through one, `rpg.transaction(entity) { |tx| … }`. Each operation is checked; if any fails, an undo log puts back exactly what had changed. On success:
  - the entity is saved (players' changes, and any change made by an admin or the Studio, are on disk before the change is acknowledged);
  - events are published;
  - clients are updated.

## Persistence

Statistics are an optional `"stats"` object on characters and NPCs, written by the existing transactional snapshot. That means the same journal, crash recovery, backups, fallback storage and copyover handling as everything else.

```json
"stats": {"v": 1, "base": {"strength": 12}, "prog": {"speed": 3},
          "mods": [{"stat": "speed", "src": "potion:haste", "cat": "temporary", "op": "percent", "val": 50,
                    "at": 1796442249.6, "exp": 1796442549.6}],
          "omit": ["intelligence"]}
```

Modifier persistence policies:

| Policy | Saved | After copyover | After restart or crash |
| --- | --- | --- | --- |
| `permanent` | yes | kept | kept |
| `persistent` (has an expiry) | yes | kept; expiry continues | kept, unless it expired while the server was down |
| `session` | yes | kept (the copyover hands over a lineage id) | dropped |
| `transient` | no | dropped | dropped |

**Migrations:**

- **Schema 4 → 5.** This bump rewrites nothing. It stops an older engine from loading the data and silently dropping statistics when it saves.
- **Per block.** Each stats block carries its own format version `v`. Blocks older than the current version pass through the packs' `migrate_stats` hooks, which can map legacy data (say a `props["str"]`) into the current shape.
- **Kept as is.** Unknown keys written by a newer library are preserved. While the library is dormant, saved statistics are kept byte for byte.

## Content-pack DSL

```ruby
stat_category :physical, name: "Physical", order: 1

rank_ladder :letters do
  rank "E", 0
  rank "D", 20
  rank "C", 50
end
rank_ladder :levels do
  levels start: 0, step: 10, max_level: 100, label: "Level %d"
end

statistic :strength do
  name "Strength"; abbrev "STR"; category :physical
  start 10; min 0; max 1000; ranks :letters; decimals 0
  description "Physical force."
end

# Later packs change earlier ones (packs merge in game.content_packs order):
rename_statistic :energy_control, "Chakra Control", abbrev: "CHC"   # or Mana / Ki / Spiritual Energy Control
configure_statistic :strength, max: 5000, ranks: :levels
remove_statistic :intelligence
statistic :willpower, name: "Willpower", abbrev: "WIL", category: :cognitive

stat_modifier :blessing, stat: :strength, op: :percent, value: 10, duration: 600, stacking: :highest
stacking_policy :strongest_aura, mode: :highest, group_by: :source
stat_policy order: %i[add percent mult override], percent_mode: :additive, rounding: :round, decimals: 0
modifier_source :artifact                                   # a new source category
enable_statistics                                           # switch on without declaring any here

progression_rule { |entity, stat, amount, api| stat == "intelligence" ? amount * 0.5 : amount }  # number, or false to refuse
starting_stats   { |entity, api| entity.is_a?(YamiMUD::Character) ? { strength: 12 } : {} }
migrate_stats    { |entity, data, from_version, api| data }  # legacy data into the current shape
on_stat_change   { |event| ... }                             # = on(:stat_changed)
on_rank_change   { |event| ... }                             # = on(:stat_rank_changed)
```

**Pack rules and checks:**

- **Redefining** an existing id is an error; use `configure_*`, `rename_*` or `remove_*`. Ids are stable, so renaming never invalidates saved data.
- **Checked at load time:** ids, names, ranges (min < max, start inside), categories and ladders that exist, ladder ordering, unique rank names, operations and values, stacking and policies.
- **Refused packs change nothing.** A pack that would introduce a problem is refused before anything is registered, and reloads are transactional, as for all content.

## Ruby API

`engine.rpg`, which content packs reach as `api.rpg`:

```ruby
rpg.enabled?                       # a pack declared statistics (and rpg.enabled)
rpg.defs                           # merged definitions: stats, categories, ladders, modifiers, stacking, policy
rpg.stats?(entity); rpg.block(entity)          # nil if none
rpg.value(entity, :strength)                   # effective (or :natural)
rpg.rank(entity, :strength, :natural)          # .name, .floor, .next_at
rpg.sheet(entity)                              # every value of every statistic
rpg.explain(entity, :strength)                 # the calculation, step by step
rpg.ensure_stats(entity, strength: 40)         # give statistics (optionally set some bases)

rpg.transaction(entity, by: "admin:x") do |tx|  # all or nothing; by: → audit log
  tx.set_base(:strength, 40); tx.clear_base(:speed)
  tx.progress(:speed, 5); tx.set_progression(:speed, 0)
  tx.apply(stat: :speed, op: "percent", value: -20, source: "spell:slow", duration: 30)
  tx.remove("temporary:spell:slow:speed"); tx.remove_where(source: "item:n-12")
  tx.reset(:modifiers, stat: :speed); tx.omit(:intelligence)
end
rpg.set_base / progress / apply_modifier / remove_modifier / remove_modifiers / reset   # one-operation shortcuts
rpg.bulk(entities) { |tx, entity| ... }        # one transaction each; returns [done, failures]
```

Events:
- `:stat_changed` carries `entity, stat, natural, effective, was_natural, was_effective, reason`.
- `:stat_rank_changed` carries `entity, stat, kind, from, to, promoted`.

Before-values are only computed when someone listens.

## Players: commands, GMCP, MSDP

The player command `stats` is configurable as `rpg.command` / `rpg.aliases`, so a game can call it `score`:

- `stats`: a table by category. Each line shows the effective value and rank; when they differ, the natural value and rank; progression; and the modifier count.
- `stats <statistic>` (name, id or abbreviation): base, progression, natural and rank; each modifier with its operation, source (if `show_sources`) and time left; effective value and rank; the next rank.
- `stats compact` or `stats table` sets the player's format. Compact is one line (`STR 10 E+ | SPD 60 C | …`), suited to small screens, screen readers and Mudlet triggers.
- Output uses the engine's colour codes, so it renders on plain Telnet, Mudlet and the browser client alike.

**GMCP `Char.Stats`** goes to the player's own client only:

```json
{"stats": [{"id": "strength", "name": "Strength", "abbrev": "STR", "category": "physical",
            "natural": 10, "effective": 50, "natural_rank": "E+", "effective_rank": "C",
            "progression": 0, "modifiers": 1, "sources": ["ring"]}],
 "categories": [{"id": "physical", "name": "Physical"}]}
```

It is sent at login and reconnect. After a change it is sent at most every `protocol_interval`, and only if what the player would see differs from what was last sent. Unchanged values never cause an update, and no other character's or NPC's data is ever sent.

**MSDP `STATS`** (REPORT-able) is `{ABBREV: {NAME, NATURAL, EFFECTIVE, RANK, NATURAL_RANK}}` for the player's own character. MSDP itself only sends variables whose value changed.

## Staff command

`rpgstat` (alias `rstat`). The existing `stat` is still the builders' raw-data command.

```
rpgstat <who>                         all statistics (NPC here or a player by name)
rpgstat <who> <statistic>             with the calculation step by step
rpgstat <who> base <statistic> <n>
rpgstat <who> progress <statistic> <n>
rpgstat <who> mod <statistic> <add|percent|mult|override> <n> [seconds] [persistence] [id]
rpgstat <who> unmod <id> | reset [progression|modifiers|base|all] [statistic] | omit|restore <statistic>
rpgstat defs                          the definitions in force (and any problems)
```

Builders may inspect and change NPCs of areas they build; players' statistics are for admins. Every change is a transaction recorded in the audit log, for example `STATS n-12 +rage percent 50 by olga (owner)`.

## Statistics Designer

The World Building Studio gains a **Statistics** tab with three views.

**Definitions.** Statistics, categories, rank ladders (with a thresholds table editor), modifier definitions, stacking policies and the calculation policy. Each entry shows its origin (engine, pack, `pack+studio`, studio).
- **Editing.** Studio edits are global records (`statistic`, `stat_category`, `rank_ladder`, `stat_modifier`, `stacking_policy`, `stat_policy`). They go to the geography draft and are validated, reviewed, published, revised and rolled back with it (admins).
- **Overlay.** A record overrides or adds the definition of its id; `enabled: false` removes one.
- **Draft view.** When a draft exists, the view shows what it would put in force, with the problems it would introduce. A broken definition blocks publishing.

**Calculation preview.** A statistic, a natural value (or an entity's), and a list of modifiers, using the live or the draft definitions. It shows the result, both ranks, which modifiers counted and every step, and changes nothing.

**Live inspector.** For an NPC (from the NPCs tab, "Statistics…") or a player (admins), it shows per statistic:
- base (overridden or default) and progression;
- natural value and rank;
- active modifiers with source, category, stacking and time left;
- effective value and rank;
- the calculation.

Edits there (base, progression, apply or remove a modifier, reset) are one audited transaction each.

NPC prototypes get a `stats` field (area draft, validated against the definitions in force). API routes:

| Method | Path | Purpose |
| --- | --- | --- |
| GET | `/api/stats/defs` | Definitions in force, and as the geography draft would make them (with new problems). |
| GET | `/api/stats/entity?id=` | Live inspector data. |
| POST | `/api/stats/preview` | Calculation preview; changes nothing. |
| POST | `/api/stats/entity` | `{"id", "changes": [{"op": "base"/"clear_base"/"progress"/"set_progression"/"apply"/"remove"/"reset"/"omit"/"restore", ...}]}`, applied as one transaction. |

The Studio now has 73 routes.

## Security

- **No Ruby through builder interfaces.** Content packs (trusted, pinnable files) are the only place for hooks; the Studio and the commands edit data only.
- **Authorization on the server.**
  - Definitions are global records (admins).
  - NPC statistics belong to the builders of the NPC's area; players' statistics are admin-only.
  - Studio reads and writes follow the same rules.
- **Validation everywhere.**
  - Numbers must be finite, within ±10¹², and within the statistic's range for bases.
  - Ids and sources follow fixed patterns.
  - Operations, stacking policies, persistence and source categories must be known.
  - Ladder ordering is checked, and an entity holds at most 256 modifiers.
- **Bounded recursion.** Content hooks that keep changing statistics are cut off after 8 nested changes, besides the event bus's own recursion limits.
- **Audit.** Every change made by a person (command or Studio) is audited.

## Performance (measured)

`bench/stats.rb` ran on 2 vCPUs with Ruby 3.3.6, on the 0.10.0 benchmark world: 25,689 rooms and 10,000 NPCs (4,000 with minds), with the autonomous simulation running. It added 1,000 player characters, eight statistics each for all 11,000 entities, and three modifiers per statistic: 264,000 modifiers, 88,000 of them expiring. Results are in `bench/results/stats-0.11*.json`. All figures are measurements from these runs, not estimates.

| Operation | Measured |
| --- | --- |
| Bulk initialisation (8 statistics) | 62 µs per entity (11,000 in 0.68 s) |
| Applying modifiers in bulk | 16 µs per modifier (264,000 in 4.3 s) |
| Calculation with a cold cache | 13.3 µs per statistic |
| Cached retrieval | 1.5 µs (`api.rpg.value`); about 0.4–0.7 µs in a small world |
| Full sheet, 8 statistics with ranks and modifiers | 174 µs |
| Apply a modifier (transaction, save marking) | p50 38 µs, p99 148 µs |
| Remove a modifier | p50 20 µs, p99 98 µs |
| The same with change listeners | apply p50 56 µs, remove p50 36 µs |
| Progression causing rank changes, with events | 60 µs each (5,591 rank transitions) |
| Cache invalidation: definitions rebuilt (a publish) | 0.75 ms; each value recomputes lazily on next read |
| Expiry | 35 µs per removed modifier; at most 5 ms per 0.25 s check |
| 8 threads submitting transactions concurrently | 7,579 transactions/s, all applied |
| Memory | +62 MB RSS for 11,000 entities with 264,000 modifiers (about 5.9 KB per entity) |

**Steady state**, 60 s with the simulation running. The library-off rows are the 0.10.0 behaviour on the same code and world. The "changes" rows add about 500 modifier changes and about 420 expiries a second.

| Run | CPU | Loop probe p50 / p99 / max | GC |
| --- | --- | --- | --- |
| Library off | 21.2% | 0.25 / 4.6 / 50 ms | 32 runs |
| Statistics held, no changes | 22.5% | 0.28 / 7.2 / 37 ms | 29 runs, 1.9 s |
| Statistics + changes | 28.9% | 0.27 / 26.1 / 135 ms | 52 runs, 3.4 s |
| Library off, production GC settings | 21.7% | 0.27 / 2.6 / 17.5 ms | 18 runs, 1.6 s |
| Statistics + changes, production GC settings | 27.3% | 0.24 / 9.4 / 34 ms | 22 runs, 2.3 s |

The production GC settings are those of `contrib/yamimud.service`. The change rate in these runs is far above what normal play produces.

- **Holding statistics costs little:** +1.3 points of CPU, with the p99 within noise.
- **The heavy change stream costs about 6–8 points of CPU.** Its p99 is dominated by GC pauses on the larger heap. With the production GC settings the p99 is 9.4 ms and the maximum 34 ms.
- **Engine regression check.** `bench/autonomy.rb` with the library off measured 24.8% CPU and loop p99 6.4 ms, against 26.0% and 8.2 ms in 0.10.0.

**Persistence**, from the same runs:

| | Library off | With statistics |
| --- | --- | --- |
| Full snapshot, serialised from scratch | 0.59 s, 8.0 MB | 2.4 s, 43 MB |
| Full save until durable | 1.7 s | 3.3 s |
| Data directory | 29 MB | 62 MB |
| Restart boot | 1.7 s | 3.1 s |

The 264,000 saved modifiers account for most of the extra size. Normal autosaves stay incremental: only entities whose statistics changed are serialised again. After the restart, the first read of a restored entity took 0.6 ms, and its values matched those before the restart.

Optimisations made from these measurements:
- **Burst expiry is budgeted.** 5,000 modifiers expiring together took 355 ms in one step before.
- **Rollback uses an undo log** instead of copying the modifier table.
- **No unneeded work.** Before-values and audit text are only built when needed.
- **Fewer strings.** Modifier strings are interned (−33% memory).
- **Less sorting.** The calculator skips grouping and sorting when nothing competes.
- **Compact saves.** The saved form leaves out defaults (−25% size).

Together these halved allocations per change (114 → 54 objects).

## Tests

The full suite passes on both I/O reactors (`rake test` and `YAMIMUD_TEST_SELECTOR=select rake test`); the counts are in [TESTING.md](TESTING.md). New tests:

**`test/unit/test_rpg.rb`** (22 tests) covers:
- the eight defaults; running without the library;
- renaming, configuring, adding and removing across packs; content-pack isolation and refused packs; invalid definitions;
- independence; base, progression, natural and effective values; calculation order, priorities, policies, compound percent and rounding;
- stacking (stack, max_stacks, highest, lowest, unique) and duplicate prevention; event-driven expiry;
- min and max; invalid numbers, operations, sources and categories;
- natural and effective ranks with promotion and demotion events; per-statistic ladders and levels;
- prototype defaults, overrides and optional statistics; starting values and progression hooks;
- all-or-nothing transactions and hook recursion; bulk changes; cache invalidation;
- persistence policies and lineage; legacy migration; Studio records overriding packs; the prototype `stats` field and validator checks;
- performance regression bounds.

**`test/integration/test_rpg.rb`** (5 tests) covers:
- the player command (table, compact, detail, persistence across a restart);
- staff command permissions (player, builder, admin), audit and durable NPC changes;
- GMCP (initial send, change-only updates, never another character's data) and MSDP REPORT;
- persistent, expired, session and transient modifiers across a restart;
- the Statistics Designer: builder refused for definitions and NPCs outside their areas, the preview, an audited live transaction (with rollback of a failing one), draft definitions not live until published, a broken definition blocking publishing, publishing, rollback, and prototype statistics through the area draft.

**`test/integration/test_rpg_processes.rb`** (2 tests, real launcher in a child process) covers acknowledged statistic changes surviving SIGKILL, and session and transient modifiers through a real copyover and a cold restart.

`test_hardening_storage` was updated for migration step 4→5.

The Studio front end was also exercised in headless Chrome: definitions, editing a statistic into the geography draft, the preview, and the live inspector giving statistics and applying a modifier. There were no page errors and no CSP violations.

## Architectural decisions

- **Statistics are data in a content pack, not engine code.** The engine stays universe-independent, and a game replaces or renames them without touching it.
- **The library is dormant unless a pack declares statistics.** Studio records refine what a pack enabled but cannot switch it on by themselves. Builders cannot change a game's ruleset without the operator.
- **Studio definitions are global records.** They reuse the geography draft's validation, revisions, publishing and rollback instead of a parallel system.
- **Modifiers are numbers.** No statistic is a function of another, so there are no dependency graphs, no cycles, and caches per statistic suffice.
- **Values are cached per entity and statistic.** A cache entry is invalidated only when its inputs change (base, progression, modifiers of that statistic, definitions version, prototype defaults) or when a modifier on it expires. Nothing recalculates per tick.
- **Wall-clock expiry,** so persistent modifiers count down while the server is down. A future option could count only online time.
- **Statistics are saved with the entity, in its existing transaction.** No new storage path, and the existing crash-recovery and copyover guarantees apply unchanged.

## Limitations

- **Offline players** cannot be inspected or changed from the Studio or with `rpgstat`; their statistics load with them.
- **Online-time expiry** (pausing while a player is offline) is not offered; expiry is wall-clock only.
- **Derived values** (accuracy, evasion and so on) are deliberately absent, so there is no formula language. Future systems compute them in content packs from `api.rpg` values.
- **GC pressure at heavy change rates.** Very high rates (hundreds of modifier changes a second on hundreds of thousands of modifiers) raise GC pauses; use the production GC settings.
- **Large saves.** Worlds with very many saved modifiers per entity have larger full snapshots (2.4 s for 264,000 modifiers).
- **Builders can only read definitions in the Studio.** They can preview and inspect, but changing definitions needs an admin because they are global records. Zone-level statistic definitions are not supported.
- **Copyover lineage is all-or-nothing.** The lineage id travels in the copyover state. If a copyover fails and the server cold-starts instead, session modifiers are dropped, as for any restart.
