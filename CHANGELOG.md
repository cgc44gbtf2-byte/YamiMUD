# Changelog

Each system has its own document in [docs/](docs/README.md), with its design, configuration, measured performance and tests.

## 0.15.8 — Integration tests fail on swallowed server errors

- **Gap closed**: errors the server catches, logs and carries on from (`Log.exception`, `best_effort`) were only checked in a few hand-written places. A real server started by an integration test could log one and the test would still pass.
- Every integration test now fails on any such error:
  - in-process servers (the `IntegrationHelpers` harness, 17 files): every `Log.exception` during the test;
  - real servers in child processes (`TestCrash` and its subclasses: world, vehicle, RPG, resources, gear and combat processes; `TestCopyover`, `TestSandbox`, `TestCapacity`): their `server.log` is scanned for incidents after the server stops.
- The check runs after teardown, so cleanup always happens. Tests that cause such errors on purpose (content that raises, calls `exit` or recurses forever, a full disk, failed reloads, unapproved pinned content: 8 tests) declare them with `expect_swallowed(/pattern/)`; any other error in them still fails, and a declared pattern that matches nothing fails too, so declarations can't go stale.
- Result: apart from those 8 declared cases, no integration test (133) logs a swallowed error, real servers included. A planted error in the vehicle system fails both a real-server test and an in-process one.

## 0.15.7 — Leak coverage: crafting, Studio, world building, copyover

**New tests**
- `test/unit/test_leaks.rb`: four scenarios (play: combat, gear, vehicles, remote control, challenges and logouts; crafting and vehicle construction; world building: publishing areas that add and remove rooms; the Studio: sessions, drafts, room create/delete, validation, publish, discard), each run for 4 warm-up rounds and two measured batches of 12 (`LEAK_ROUNDS`). Before each measurement two simulated hours pass and everything is saved, so what is bounded by time or by the next save has settled. Checked: what the rounds created and removed (characters, NPCs, items, vehicles, rooms, drafts, Studio sessions) is garbage-collected, and no Hash/Array/Set reachable from the engine grows with the number of rounds (every collection is measured, by path). Collections bounded by design are listed with their bound (metric reservoirs, the combat log archive, the rewarded-defeats guard).
- `test_repeated_copyovers_accumulate_nothing`: six copyovers of the real server with a plain, a Mudlet-like (MCCP) and a TLS player connected; after each, the process's open descriptors, threads, child processes, the TLS front process's descriptors, files in data/ and memory must hold steady.

**Leaks they found, fixed**
- **Copyover left hash workers behind**: the password-hash worker processes weren't stopped before exec. Their pipes closed on exec, so they exited, but nobody waited for them: two zombie processes per copyover, forever. The first boot's workers never exited at all, because the TLS front process, forked after them, held copies of their pipes. Copyover now stops and reaps the workers before exec (and starts new ones if the exec fails); after six copyovers there are exactly the TLS front and two live workers.
- **Decayed corpses were never forgotten**: combat kept every corpse (and what was in it) in its corpse map after it decayed or was destroyed. They are forgotten when they leave the world.
- **Removed rooms stayed in the save caches**: a room removed by publishing kept its dirty mark and its cached save fragment (the JSON of its contents) forever. Both go with the room.

Tests: 6 new. Full suite 580 runs on both reactors.

## 0.15.6 — Code review: errors and performance

**Errors fixed**
- **Unequip calls that always failed**: combat called `gear.unequip(..., force: true)`, a keyword `unequip` doesn't take, so the call raised and was swallowed every time. A crippled hand kept wielding its weapon (the player was told "You can no longer hold X!"), and a thrown weapon landed still marked as worn. (On defeat the later system move removed worn items anyway.) The calls now pass a reason (`:injury`, `:thrown`, `:defeat`), which is what overrides a refusing `before_unequip`.
- **The test suite could miss swallowed errors**: `best_effort` logs each kind of error only a few times per process, and that count was never reset between tests, so the first test to hit an error used up the logging and later tests saw nothing (this is how the bug above passed the suite). The budget now resets for every test, and the error capture covers vehicles, conditions, crafting and gear as well as combat.
- **Fallbacks that hid bugs**: vehicle `eject … rescue leave` and `transfer … rescue move_to` rescued every StandardError, so a real bug would have taken the fallback silently. They now fall back only when the game refuses (ValidationError).

**Leaks fixed**
- **Combat challenges and consents** were never removed: a challenge nobody accepted stayed forever, keyed by the characters themselves (keeping logged-out characters in memory), and each duel/spar consent stayed after its hour ran out. Expired ones are pruned as new ones are made, and an entity's offers go when it leaves the world.
- **Cancelled scheduler tasks** kept their closure and owner until their original time came round (up to an hour for decay and long timers), and stayed in the heap. A cancelled task now lets go of both at once, finished tasks let go of their work, and the heap is compacted when cancelled entries outnumber live ones.

**Performance** (measured; base = 0.15.5 on the same machine, runs interleaved)
- **Removing an entity scanned every pending timer**: `World#unregister` calls `cancel_owner`, which walked the whole heap, once per entity and per item inside it. Tasks are now indexed by owner: with 20,000 pending timers, 1,563 µs → 0.5 µs per removal (destroying a chest of 100 items: ~156 ms → 0.05 ms). `Scheduler#size` is O(1) (was 4.6 ms with 70,000 entries).
- **Undefined statistics raised an exception on every use**: vehicles look up `payload_capacity`, which the shipped packs don't define, on every engineering calculation and movement step. Each lookup scanned every statistic by name, raised `ValidationError` and rescued it. Unknown statistics are now 0 without a search or an exception (vehicles, combat, equipment conditions), and statistic name lookups are remembered per registry version.
- Combat extension hooks: which extensions implement a hook is worked out once (not `respond_to?` on every call), and guarded-section labels are no longer built on every call. Gear views set their attributes without building a symbol per attribute.
- 1,000 active vehicles (bench/vehicles.rb, two interleaved runs each): CPU 74–75% → 65–66%, pulse p99 165–174 → 111–114 ms, GC 66 → 34 runs (2.8 → 1.7 s), with slightly more work done (1,183 → 1,206 steps/s). The large combat benchmark (bench/combat.rb, 1,200 engagements) shows no difference outside run-to-run noise (strikes/s 636–708 for both).

**Checked, nothing found**: every Ruby file parses without warnings (one unused variable in bench/autonomy.rb removed) and the whole suite runs clean under `-w`; a whole-codebase check of keyword arguments against method definitions (Prism) finds no other mismatches; no bare `rescue`, no leftover debug output, every data write is atomic; a leak probe (fights, gear, vehicles, remote control, logouts, repeated 20 rounds) finds nothing that accumulates.

Tests: 7 new (thrown weapon and crippled hand, expired challenges, scheduler ×4). Full suite 574 runs on both reactors; stability runs at `FUZZ_SEEDS=15 FUZZ_OPS=400` pass (6.4 million assertions).

## 0.15.5 — Cross-room shots and copyover

- **Projectile capacity bypass**: whether an attack launches was decided again at release. A shot committed against someone in the same room (no projectile, so no place in the air claimed) whose target stepped out before it was loosed launched anyway, past `max_active`/`per_actor`. The decision is now made at commit together with the place in the air; such a shot misses ("X is no longer there.").
- **Copyover and construction**: timed construction stages resumed only on login; players restored by a copyover don't log in, so their build stopped for good. They resume on restoration too, and a stage is never scheduled twice.
- **Copyover and remote control**: a character's remote control was dropped by a copyover although their session carried on. The link now waits through the boot and comes back with the session; one whose session doesn't return lapses when boot completes, as before.
- Tests: an integration test runs a live copyover with a docked fighter, a jeep with cargo driving a route with its driver, a drone under remote control and a build in progress, and checks all of it carries on (and nothing is saved twice); unit tests for the shot and for a remote link nobody returns for. Full suite 567 runs on both reactors.

## 0.15.4 — Construction, projectiles, crash recovery and benchmark labels

**Vehicle construction**
- **Materials reserved, not spent**: a stage's materials were destroyed the moment it started, so cancelling, a crash or a lost project meant lost materials. They are now reserved for the stage (exactly the units it needs; stacks are split) with the Equipment System's own reservations: they can't be dropped, given, sold, worn or used elsewhere, are consumed only when the stage completes, and come back on `construct cancel`. A reserved material taken away by the system (a death, staff) stops the project and releases the rest. The Equipment System now accepts other reservation owners (`register_reservation_owner`), so its guards, its moved-item handling and the stability run's invariants know construction reservations.
- **Recipe stages matched by job id**: a recipe stage was matched to any `item_crafted` of that recipe (and the handler wasn't subscribed, so a recipe stage never completed). It now follows its own crafting job's id: another craft of the same recipe can't advance it or lose its output. A failed craft or a cancelled job puts the stage back; after a restart or at login a recipe stage whose job finished meanwhile moves on, and timed stages resume (they weren't resumed before).
- **Components that can't be installed**: a component that failed to install was left loose inside the new vehicle with only a log line. Blueprints are now checked before anything is reserved (every component must physically fit the chassis, with the Studio designer's checks; power and heat are the owner's to balance later), and a part that still can't be fitted at assembly goes to the builder, who is told, and is recorded on the project.
- `construct status` and `construct cancel`; event `vehicle_construction_cancelled`.

**Combat**
- **Projectile capacity checked before anything is spent**: `projectiles.max_active` and `per_actor` were checked at launch, after the ammunition, stamina and costs had been committed, so a shot refused for lack of room in the air cost the shooter anyway. The check is now part of validation; a place is claimed at commit (two shots can't both take the last one) and given back at launch, cancellation or recovery.

**Crash recovery**
- `test/integration/test_vehicle_crash.rb` kills the real launcher with SIGKILL with a carrier and a docked fighter, a jeep on a route, a drone under remote control and a build in progress, and checks the data files and the restarted game: nothing saved twice, docking intact, the route carrying on, remote control lapsed, reservations intact and the build finishing exactly once; and kills it again the moment a build finishes. (A driver in an outside seat whose session died with the server is treated as logged out at that moment: they step off where they were saved, consistently on both sides.)

**Benchmarks**
- The vehicle results said `"version": "0.14.0"` (measured during 0.15.0 development before the bump). Re-measured as 0.15.4 (1,000 active: CPU 67%, p99 156 ms; 100 active: 10%, p99 24 ms; 0 duplicates on reload) and docs/VEHICLES.md updated. Older files with a series/version mismatch are kept as measured and listed in the new bench/results/README.md; `test_bench_results.rb` fails on any new mismatch.

Tests: 12 new (construction ×7, projectile capacity, crash recovery ×2, benchmark labels ×2). Full suite 564 runs on both reactors; stability runs at `FUZZ_SEEDS=15 FUZZ_OPS=400` pass (6.5 million assertions).

## 0.15.3 — World building stabilization

A fourth randomized run drives world building through the builders' own commands (areas, rooms, `dig`, `link`/`unlink`, doors, exit fields, room fields, deletions, prototypes, spawning, resets, templates, cloning, generation, bulk edits, zones and reparenting, area and geography drafts, publishing and rollback, forced and not, in the foreground and as background jobs, walkers moving about, saves and restarts). After every step: every room registered once and in its area, every exit leading to a room that exists, nobody and nothing in a room that's gone, drafts never registered live, the zone tree acyclic with every parent existing, every area in an existing zone, no duplicate ids; after every restart every area definition and every draft equal to what it was; after every rollback the area equal to its revision. Background and foreground publishing give identical results. Fixed:

- **Exits to nowhere**: deleting a room (live, or by publishing a draft without it) left every exit into it from other rooms and areas in place. Players got "That way leads nowhere", maps drew them, and the next draft of the other area couldn't publish ("leads to missing"). They are now dropped with the room, in one pass over the world however many rooms go, and saved.
- **Forced publish and rollback** could bring back exits to rooms that had been deleted since, and an area's zone that had been deleted since. Dangling exits are dropped (logged) and such an area becomes top level.
- **Forced geography rollback** could leave areas inside zones that no longer exist. They become top level.

Tests: `test_stability.rb` gains the world-building run (`FUZZ_SEEDS=25 FUZZ_OPS=500`: 12.6 million assertions; all-background and all-foreground publishing runs too) and a regression test for each fix. Full suite 552 runs on both reactors.

## 0.15.2 — Equipment stabilization

A third randomized run, for equipment (spawning, giving, dropping, bags, wearing, wear and breakage, repair, enhancement, sockets, crafting and cancelling, stack splitting, salvage, loot, binding, deaths with corpses, logouts and logins, saves and restarts), checking after every step that every item is where its holder says, worn only on a real slot of its holder, never inside itself, in valid stacks, reserved only for a job its owner has, that every crafting job's materials are reserved for it, that worn items' modifiers are present and no modifier outlives its item, that no id is duplicated, and that a restart loses no item and invents none. Fixed:

- **Materials stuck reserved forever**: a crafter killed mid-job left the job's materials in the corpse reserved for a job that no longer existed, so nobody could take, use or sell them. Moving a reserved item by system (death, staff) now cancels its job and releases the rest; an orphaned reservation is cleared.
- **Combat wear lost at shutdown**: wear below the batching threshold, held in memory, was dropped by a shutdown or copyover. A full save now asks systems to flush batched changes first (event `saving_all`).

Tests: `test_stability.rb` gains the equipment run (`FUZZ_SEEDS=25 FUZZ_OPS=500` passes, 3.8 million assertions) and a regression test for each fix. Full suite 548 runs on both reactors.

## 0.15.1 — Vehicle and combat stabilization

Randomized operation sequences (vehicles, mounts, crews, docking, towing, remote control and fights together; and combat alone), with invariants checked after every step, plus a review of restarts and edge cases. Fixed:

**Combat**
- After a restart, hits and costs could silently not happen: act numbers restart with the process while entities remember recent resource operation ids (saved with them), so a new act could look like an old one. Operation ids now carry a per-boot prefix.
- NPCs defeated with a recovery (incapacitated) before a restart stayed helpless forever; timed states and bleeding of NPCs didn't resume either. NPCs now resume at start as players do at login.
- Bleeding after a restart showed "You bleed." without bleeding (tick numbers restarted at 1). Ticks are numbered from the injury's time.
- Fleeing and pursuit moved a vehicle combatant without its crew. They now go through an extension (`exit_usable?`, `move_combatant`): the whole vehicle moves, only through exits it can take.

**Vehicles**
- Occupants: someone enclosed in a vehicle can't strike out or be targeted (fights started against them are with the vehicle; area attacks hit the vehicle); climbing in mid-fight hands the fight to the vehicle. Riders and open positions stay exposed.
- A vehicle locked in melee can't drive off: it flees (combat's rules).
- A pilot knocked out or killed lets go of the controls (seat kept); `pilot` takes them back.
- A destroyed or dead mount (an NPC) stayed in the vehicle index.
- A wrecked carrier evacuated docked vehicles' crews out of their cockpits; docked vehicles now leave with their crews aboard, and items in its rooms are moved out.
- Docked mounts could wander off (their AI and routines now hold) and stayed "docked" when moved.
- Remote control: ends with the operator's session; after a restart a character's lapses (the vehicle returns to its autonomy) and an NPC's resumes.
- Restarts: a step under way is not resumed and the vehicle isn't left "moving"; autopilot routes resume from where the vehicle is (a step leaves the route on arrival); movement operation ids are unique across restarts (they collided and stopped every resumed route).
- Client updates were attempted for NPC remote operators (an error every protocol tick).

**Tests**: `test/unit/test_stability.rb` (21 tests: both randomized runs, `FUZZ_SEEDS`/`FUZZ_OPS` to widen them, and a regression test for each fix). Full suite 545 runs on both reactors; 25 seeds × 600 operations each of the randomized runs pass.

## 0.15.0 — Universal Mount, Vehicle and Mechanical Entity System

New, optional (pack `vehicles`; nothing changes for worlds without it). See [VEHICLES.md](docs/VEHICLES.md).

**Model**
- `YamiMUD::Vehicle`, an independent persistent entity (never an item), saved in its room's area state with its components and cargo inside it; living mounts are NPCs with a `"vehicle"` prototype field.
- Configurable categories with natures biological, mechanical, supernatural and hybrid; scales with explicit size rules (no absolute immunity unless a policy says so).
- Owner, co-owners, access lists, renters, controller, remote operator, combatant, crew positions and autonomous AI are separate relationships.

**Statistics and resources**
- RPG library: statistics with `scope: :profile` and `stat_profile` (statistics, resources, caps, progression `training | upgrades | none`, `exclusive`). Machines are upgraded, not trained. A pilot's attributes never become a vehicle's; only explicit control-policy weights (`"controller.reflexes"`) let a pilot contribute.
- Machine resources (hull, fuel, battery, reactor energy, heat, shield, oxygen) in the example pack; costs fall on the entity that pays them.

**Components, power, damage**
- Components and hardpoint weapons are Equipment items with `"vehicle"` data; slots gain `hardpoint`, `size`, `accepts`, `channel`. Engineering totals (mass, power and draw per channel, heat, cooling, cargo, thrust, protection) limit installation.
- Power systems with channels and allocation, a scheduled power tick per powered vehicle, heat, overheating, emergency shutdown; operational states with restrictions, modifiers, drains, durations and exclusions.
- Damage policies turn component condition into disabled systems and hardpoints, lost mobility or sensors, leaks and states; occupants are hurt only by explicit rules; wrecks resolve occupants, interiors, cargo and tows.

**Movement, interiors, sensors**
- Movement modes and profiles (terrains, indoors, media, conditions, weather), room-size and exit restrictions, throttle and acceleration, A* autopilot routes with waypoints and replanning.
- Interiors: per-vehicle areas built from templates that travel by reference; stations; bays; docking, landing and takeoff; no containment cycles.
- Sensors with ranges, acquisition, locks, stealth and ECM; Perception never extends range.

**Combat (no separate engine)**
- Combat extension API (`Combat::System#extend_with`): authorization, weapon channels (concurrent actions on separate channels, per-channel cooldowns), per-entity vital resource, statistic maps, scale, damage and hit factors, weapon items, occupants, listeners, defeat, action restrictions, injuries and costs. Turrets per gunner, ramming, boarding, locks, component targeting through hit anatomies. Machines are not wounded.
- Melee weapon choice now tries every wielded weapon with a melee profile (a mech with a cannon and a claw uses the claw).

**Mounts, drones, economy, construction**
- Mount behaviour: taming, trust, loyalty, fear, feeding, hunger, refusal, panic, independence; a ridden mount's own AI and routines pause.
- Autonomy profiles: manual, assisted, autonomous, remote; orders hold, follow, escort, pursue, patrol, guard, return, wander; return when low.
- Dealers (buy, rent), selling, registration, shared and faction ownership, garages/stables/hangars, fuel and charging stations, cans, towing, repair, salvage.
- Blueprints with material and crafting-recipe stages; crash-safe projects.

**Interfaces**
- 36 player commands (with aliases for the names in the spec) and `vehicleadmin` (see [docs/COMMANDS.md](docs/COMMANDS.md)); none abbreviable; `exit` outside a vehicle still lists exits.
- `Char.Vehicle` GMCP (change-only, only to those aboard), MSDP `VEHICLE*`, a web-client vehicle line, room views with vehicles and riders.
- Studio **Vehicles & Mounts** tab: designer through the geography draft, vehicle preview (statistics, power, mass, movement, armour, weapon compatibility, cargo, pilot contribution) computed from data, live view for admins.
- DSL: every kind with `configure_` and `remove_`, `vehicle_policy`, `vehicle_formula` (move_time, occupant_damage, cooperation, sensor, fuel), `vehicle_requirement`, `on_vehicle_event`; `api.vehicles`, `api.weather`.

**Persistence**
- Schema 7 → 8. Vehicles registered with dedupe on load (a vehicle saved in two places comes back once), seats and NPC crews reconciled, power ticks, routes, autonomy and states resumed after restarts and copyover.

**Measured** (bench/vehicles.rb, 2 vCPUs): 10,000 persistent + 100 active vehicles 9.5% of one core, pulse p99 16 ms; 10,000 + 1,000 active (1,200 steps/s, 250 mechs fighting) 68%, p99 135 ms; reload of 11,272 vehicles with no duplicates. See [docs/VEHICLES.md](docs/VEHICLES.md#performance-measured).

**Tests**: 44 unit tests and 2 integration tests for the milestone, covering every required property. Full suite: 524 runs, 8,426 assertions, 0 failures on both the epoll and the select reactor; the existing tests pass unchanged except one migration expectation made relative to `Migrator::CURRENT`.

## 0.14.0 — Universal Combat and Projectile System

Optional pack `combat` ([docs/COMBAT.md](docs/COMBAT.md)): engagements of timed actions on a deterministic event timeline; one resolution pipeline for hybrid (default), automatic, manual, real-time and turn-based modes; dodge, block, parry, counter, intercept, guard and cover; range bands inside rooms; ranged attacks across rooms with separate line of sight and line of effect; projectiles that travel room by room (direct, arcing, homing, piercing, area, ricochet, continuous, returning); area patterns; hit locations, injuries and states; grappling; defeat without permanent death; rewards; NPC combat AI and threat; PvP and logout rules; separate controller, combatant and target identities; structured logs; a deterministic headless simulator with balance reports and replays; change-only GMCP/MSDP; a web-client combat line; a Combat tab in the Studio (designer, previews, simulator in a separate process). No races, classes, skills or spells.

## 0.13.0 — Universal Equipment, Crafting and Item Set System

Optional pack `equipment` ([docs/EQUIPMENT.md](docs/EQUIPMENT.md)): item categories, slots and body layouts, materials, quality and rarity, durability, weapon and armour data, damage types, requirements, equipment modifiers with sources, item sets, encumbrance, containers and stacks, binding, crafting jobs on the scheduler with reservations and seeded outcomes, components, enhancements, sockets, repair, salvage, loot tables, merchant services, change-only GMCP/MSDP and an Equipment tab in the Studio.

## 0.12.0 — Universal Resource System

[docs/RESOURCES.md](docs/RESOURCES.md): Health, Stamina and Energy by default (independent of the statistics) and any resource a pack defines (Mana, Chakra, Rage, Hunger...); capacity policies, reservations, all-or-nothing multi-entity transactions with duplicate protection, lazy event-driven recovery and decay, thresholds with restrictions instead of death, movement costs, the `resources` command, prompt bars, change-only GMCP/MSDP and web-client bars, safe offline inspection and editing of characters, and a Resource Designer in the Studio.

## 0.11.0 — Universal RPG Library

[docs/RPG.md](docs/RPG.md): eight configurable, independent default statistics (Strength, Speed, Durability, Reflexes, Perception, Energy Control, Ability Output, Intelligence) in a content pack, with progression, modifiers (sources, stacking, expiry, persistence policies), rank ladders, the players' `stats` command, GMCP/MSDP and a Statistics Designer in the Studio.

## 0.10.0 — World Building Studio

[docs/STUDIO.md](docs/STUDIO.md): a browser-based graphical editor and administration tool (explorer, map editor, NPC, dialogue, quest, mechanism, economy and environment designers, drafts, undo/redo, review, publishing and rollback) on the same validation, permission, persistence and publishing services as the in-game commands.

## 0.9.0 — Autonomous world

[docs/AUTONOMY.md](docs/AUTONOMY.md): NPCs with needs, personalities, memory, relationships, knowledge and occupations deciding by utility; branching dialogue; a dynamic economy; interactive mechanisms and structures; regenerating resources and spreading environmental conditions. Measured: 10,000 NPCs and 25,700 rooms on 2 vCPUs at 19% CPU, loop p99 6 ms.

## 0.8.0 — Gameplay services

Draft-aware building commands, geography drafts and revisions, engine-run shops, factions and quests, large publishes as background jobs, per-NPC pace and guaranteed-shortest paths ([docs/WORLD_BUILDING.md](docs/WORLD_BUILDING.md)).

## 0.7.0 — World building

[docs/WORLD_BUILDING.md](docs/WORLD_BUILDING.md): a geography above areas (universes, worlds, continents, regions) with inherited environment, rules and restrictions; terrain; conditional, secret, temporary, destructible and dynamic exits; time, seasons and weather; NPC routines; maps; procedural generation; a draft-based building workflow.

## Up to 0.6 — Engine and hardening

The engine: single-threaded event loop, transactional JSON persistence with a write-ahead journal, durable acknowledgement, backups and crash recovery, hot reboot (copyover) with TLS players kept connected, Telnet with GMCP/MSDP/MSSP/MCCP2/MXP/MTTS/CHARSET/NAWS, TLS and WebSocket listeners, a browser client, Mudlet integration, scrypt passwords in worker processes, rate limits, a Landlock sandbox and content pinning ([docs/HARDENING.md](docs/HARDENING.md), [docs/CAPACITY.md](docs/CAPACITY.md): 4,000 concurrent players on 2 CPUs, p99 under 30 ms).
