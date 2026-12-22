# Testing

The whole suite runs with the Ruby standard library (`minitest`, `rake`).

```sh
rake test               # everything (1.0.12: ~2,950 s on 2 CPUs, 2,243 runs, about 1,128,000 assertions)
YAMIMUD_TEST_SELECTOR=select rake test   # same suite on the IO.select fallback reactor
rake test:unit          # subsystems in isolation
rake test:integration   # real TCP clients against a live engine
rake test:parallel      # the same suite split over one process per CPU (~320 s on 2 CPUs)
rake test:parallel[4]   # ...or over 4
rake test:timings       # refresh test/timings.json (per-file seconds) from a verbose run
```

`rake test:parallel` *(0.28.0)*:
- It deals files out longest first, by `test/timings.json`, or by size for a file not listed there.
- Each worker runs only the test classes its own files define. Some test files require others to reuse their classes, and would otherwise run those tests twice.
- Output goes to `tmp/test-worker-N.log`, and the task fails if any worker fails.
- Measured on 2 CPUs: 1,052 runs in 316 s of wall time, against about 580 s for `rake test`.
- `rake test` remains the reference run for releases.

Protocol tests use a scripted client that behaves like Mudlet: it answers negotiation, cycles MTTS, decompresses MCCP2 and collects GMCP, MSDP and MSSP. They cover negotiation, every GMCP message, GMCP auto-login, MSDP reporting, MSSP over Telnet and plain text, TLS sessions and garbage handshakes, and malformed GMCP/MSDP payloads. Copyover tests run the real launcher as a child process. They check that a Mudlet-style client, a plain client and a not-yet-logged-in client survive a hot reboot with new code loaded and MCCP renegotiated, that a TLS player reconnects to their link-dead character, that a broken content pack aborts the copyover safely, and that nothing is logged as an error.

Vehicles (docs/VEHICLES.md#tests) are tested at unit level (every required property of the milestone), over Telnet/GMCP, through the Studio, and with the real launcher (SIGKILL with vehicles in play: docking, routes, remote control, construction). Every integration test fails if the server caught an error and carried on (`Log.exception`), whether it ran in the test process or as a real server in a child process (whose log is scanned after it stops); a test that causes such errors on purpose declares them with `expect_swallowed(/pattern/)`, and a declared pattern that matches nothing fails too. Leaks are tested in-process (`test_leaks.rb`: play, crafting and construction, world building, the Studio; see the file) and across repeated copyovers of the real server (`test_copyover.rb`). Benchmark result files are checked to carry a version of the series in their name (`test_bench_results.rb`; bench/results/README.md). Combat (docs/COMBAT.md#tests) is tested at unit level (including property, fault-injection and stress tests and the controller/combatant separation), over Telnet/GMCP, through the Studio, and with the real launcher (SIGKILL recovery, copyover). Resources (docs/RESOURCES.md#tests) are tested at unit level, over Telnet/GMCP/MSDP, through the Studio, offline, and with the real launcher (SIGKILL recovery, copyover). Statistics (docs/RPG.md#tests) are tested at unit level, over Telnet/GMCP/MSDP, through the Studio, and with the real launcher (SIGKILL recovery, copyover). The World Building Studio is tested over real HTTP: authentication, CSRF, authorization across universes, draft isolation, concurrent editing, undo/redo, publishing, rollback and the background paths ([docs/STUDIO.md](STUDIO.md#testing)). Other integration tests cover account and character creation, multi-player communication, doors, containers, online building that survives a restart, crashing commands (exceptions, `exit`, stack overflow) not affecting other players, garbage, flood and oversized input, abrupt disconnects, link-dead and reconnect, session takeover, login lockout, permission enforcement, kick and ban, graceful shutdown, journal crash recovery and the data-directory lock.

## Randomized stability runs

`test/unit/test_stability.rb` drives combat alone; vehicles, mounts, crews, docking, towing, remote control and fights together; world building through the builders' commands (areas, rooms, exits, doors, exit fields, prototypes, spawning, resets, templates, cloning, generation, bulk edits, zones, area and geography drafts, publishing and rollback, forced and not, in the foreground and as background jobs) with every area and draft compared across each restart and each rollback compared with its revision; and equipment (spawning, giving, dropping, bags, wearing, wear and breakage, repair, enhancement, sockets, crafting and cancelling, splitting stacks, salvage, loot, binding, deaths with corpses, logouts and logins) with item conservation checked across each restart, through random sequences of operations (including saves and restarts), checking invariants after every step: no exception, no reference to anything gone, every occupant listed where its own record says, combat and vehicle control agreeing, engagements consistent, nobody enclosed in a vehicle engaged as a person, resources within bounds, no duplicate entity. On a failure it prints the last operations. Widen the runs with `FUZZ_SEEDS=25 FUZZ_OPS=600 ruby -Ilib -Itest test/unit/test_stability.rb`. The same file holds a regression test for each problem those runs found.

Equipment advancement (0.23.0) has `test/unit/test_advancement.rb` (tracks, tiers, formulas, attribute scaling, atomic advancement and savepoints, resources, services, transfer, stacks, trades, vehicles, lifecycle, a real restart, commands), `test_resonance.rb` (points, slot weights, thresholds, events, vehicles), `test_advancement_fuzz.rb` (randomized advancement, resource movement, transfers, trades and nested rollbacks with resources, materials and events reconciled after every step; `FUZZ_SEED`, `FUZZ_STEPS`, `FUZZ_VERBOSE`) and `test/integration/test_advancement_studio.rb` (the real front end's Advancement and Resonance views under Node, previews, permissions, drafts, publishing, rollback). `bench/advancement_bench.rb` measures views, refreshes and operations. See [ADVANCEMENT.md](ADVANCEMENT.md#tests).

Equipment appearance effects (0.24.0) have `test/unit/test_effects.rb` (validation, activation, stacking, per-instance state, events after commit, every visibility rule, display modes, customization through the economy, temporary effects, unlocks, combined set and resonance effects, scores, environment, persistence, commands, vehicles, GMCP, and a randomized sequence test, `FX_SEED`), `test/integration/test_effects_studio.rb` (the real front end's Equipment effects view, previews, drafts, permissions) and a round in `test_leaks.rb`. `test/unit/test_effects_review.rb` (0.24.1) reproduces each issue of the 0.24.0 review and runs randomized transformations, transfers, light changes, stacks, temporary effects and failed units (`FX_SEED`, `FX_STEPS`).

Entity appearance effects (0.25.0) have:

- `test/unit/test_effects_entities.rb`: roles, sources, attachment points, intensity, states, movement and action lines, observers and disguises, ownership, events and savepoints, persistence, and a randomized test of entity changes;
- `test/integration/test_effects_scene_studio.rb`: the Studio's Scene view and API;
- a round in `test_leaks.rb`.

`bench/effects_bench.rb` measures them, including a busy 15-entity room. Shared helpers are in `test/effects_support.rb`. See [EFFECTS.md](EFFECTS.md#tests).

Companions (0.26.0) have `test/unit/test_companions.rb` (definitions, acquisition, ownership, care, bond, progression, abilities, evolution, rebirth, fusion, breeding, and rollback of failed units), `test/unit/test_companions_world.rb` (following, modes, combat and player-versus-player rules, recovery, summons, synchronization, mounts, stables, logout, restarts with timers once, GMCP, commands), `test/unit/test_companions_review.rb` (0.26.1 review fixes: fusion ingredients, synchronization cleanup, damage sharing, temporary control, capacity, offer revalidation), `test/unit/test_companions_random.rb` (randomized operations with invariants after every step; `COMPANION_SEEDS`, `COMPANION_STEPS`, `COMPANION_REPORT`), `test/integration/test_companions_studio.rb` (the Companions tab and its API) and a round in `test_leaks.rb`. `bench/companions_bench.rb` measures idle cost, owner actions and scale (`COMPANIONS_BENCH_OWNERS`). Shared helpers are in `test/companion_support.rb`. See [COMPANIONS.md](COMPANIONS.md#tests).

Appearance and identity have three files: `test/unit/test_appearance.rb` (data, templates, descriptions, layers, visibility, caching, persistence, permissions, rollback), `test_appearance_identity.rb` (recognition, introductions, aliases, disguises and detection, transformations, person references, targeting, commands, GMCP security, pilots and mechs) and `test_appearance_integration.rb` (pack hooks, the Studio preview, combat narration, real sessions, `who`, events). `test_appearance_visibility_vehicles.rb` (0.22.2) covers vehicles in the dark, hidden and in dim light, sensors (contact labels, locks by what shows, in the dark), crew lists and the GMCP lock, combat condition at each level and at range, and combat history. `test_appearance_visibility.rb` (0.22.1) checks that GMCP and targeting follow perception exactly as text does. `test/integration/test_appearance_studio.rb` runs the Studio's real front end (`public/studio/studio.js`) under Node in a small fake DOM (`test/studio_harness.js`) against a real Studio server: the Appearance tab's views, editing a prototype through the UI, the preview, draft definitions, publishing and rollback, permissions and validation. It is skipped when `node` isn't installed. `bench/appearance_bench.rb` measures names, descriptions, listings and resolution. See [APPEARANCE.md](APPEARANCE.md#tests).

The economy has randomized runs of its own, each auditing the ledger, coins, holds, escrow and the vault as it goes: `test/unit/test_economy.rb` (600 steps of money), `test_economy_commerce.rb` (800 steps of shops and trades), `test_economy_services.rb` (500 steps of markets, contracts and businesses) and `test_economy_logistics.rb` (400 steps of the whole economy with production and freight, ending with a restart that must reproduce it exactly) and `test_economy_finance_fuzz.rb` (400 steps of player banks, secured loans, liens, foreclosures, trades of vehicles and businesses and tolls, also ending with a restart). `test_economy_savepoints.rb` (0.22.1) covers savepoints: guarded records and vehicle ownership at several depths, rollback order, events of failed units, change, partial-stack trades and event suppression during refunds. It includes 300 random nested payments. `test_economy_savepoint_fuzz.rb` runs 250 random steps: nested units that fail at random depths, guarded records checked against a model, partial-stack trades opened, refused, cancelled and completed inside failing units, and appearance changes. After every step it checks the ledger, coins, holds, reservations and goods conservation. Pick a seed with `FUZZ_SEED=n`. See [ECONOMY.md](ECONOMY.md#tests).

## Integration and security tests (0.27.0)

- `test/integration/test_permission_audit.rb` holds who may do what as tables: every command's capability and every Studio route's level (anyone, area builders, admins), each with a real request.
  - Everyone below a route's level must be refused (401 or 403) and someone allowed must succeed.
  - Staff commands are tried inside and outside their user's areas.
  - A new staff command, route or shared alias fails until it is classified.
- `test/integration/test_whole_engine_random.rb` runs three players over telnet through every system at once.
  - After every burst it checks world integrity, the ledger, companions, combat and resources.
  - Every second burst it restarts the engine and compares each player's money, items, room and companions.
  - Settings: `WHOLE_SEEDS` (e.g. `1-6`), `WHOLE_STEPS` (default 120), `WHOLE_REPORT=1` to print the events seen.
- `test/integration/test_hostile_input.rb` fuzzes the telnet parser, real hostile connections (after which a clean player must still play) and every Studio route. Settings: `HOSTILE_ROUNDS`, `HOSTILE_SEED`.
- `test/integration/test_hostile_content.rb` sends 27 kinds of misbehaving content code through an event handler, a scheduled task and a pack command. The server must keep serving, the world must stay whole, and each failure must be logged against its content.
- `YAMIMUD_SWALLOWED=path` writes every error the engine caught and carried on from, with a backtrace, to `path`. Integration tests already fail on any such error. This is for finding the cause in long randomized runs.

See [reports/0.27.0-integration-security.md](reports/0.27.0-integration-security.md) for what these found.

## Upgrades, backups, content and docs (0.29.0)

- **Saved fields:** `test/unit/test_save_format.rb` pins each kind of entity's saved fields to the data schema, read from the `to_h` source. Adding a field fails it until the schema is bumped with a migration.
- **Upgrades:** `test/integration/test_upgrades.rb` boots this engine on data written by earlier releases (`test/fixtures/saves/`, with how to add one). Players log in with their old passwords, and money, worn equipment, companions and vehicles must come through. The test also runs the world integrity check, the ledger audit and `fsck`, and restarts on the migrated data.
- **Backups:** `test/integration/test_backups.rb` drives the real launcher: list, check, a restore refused while the server runs, a restore, then a login. A backup from a newer engine must be refused with nothing changed.
- **Content:** `test/unit/test_content_checker.rb` keeps the bundled packs clean under `--check-content --strict`, and checks that every kind of mistake is reported.
- **Docs:** `test/unit/test_docs.rb` checks that:
  - every relative link and heading anchor in the docs resolves;
  - every setting is in `config/yamimud.yml`;
  - every launcher option is in OPERATIONS.md;
  - `docs/COMMANDS.md` matches the code;
  - the README names this version.

## Presentation (1.0.0)

- **Unit** (`test/unit/test_presentation.rb`): headers, tables, bars, wrapping and pages measured without colour tags, in Unicode, ASCII and screen-reader modes; themes and their validation; preferences stored, validated, reset and saved with the character; server defaults; prompts from the game's own resources, with sections that disappear out of combat; message templates (engine, pack, Studio record); help (categories, aliases, commands from their metadata, search, permissions, compact mode, pack topics and categories); combat lines by viewpoint, role and mode; HTML previews.
- **Over real connections** (`test/integration/test_presentation_clients.rb`): widths from NAWS and from the preference; a client that refuses UTF-8 and announces a screen reader; preferences and a custom prompt kept across logins; brief room views; help by role and paging; WebSocket with GMCP unchanged.
- **The Studio** (`test/integration/test_presentation_studio.rb`): the Presentation tab in the real front end under Node (help, themes, messages, prompt designer, output preview), and admins' help files and message records through drafts, validation and publishing. The new routes are in the permission audit and the hostile-input sweep.

## Stability (1.0.0)

- **The public surface:** `test/unit/test_public_api.rb` compares it with `test/fixtures/api.json` ([STABILITY.md](STABILITY.md)). Anything removed or renamed fails it as a breaking change. Anything added fails it until recorded with `bin/gen-api-manifest`. Deprecated settings must still work and warn.
- **Minitest 6:** `test/test_helper.rb` behaves as Minitest 6 does where 5 only warns. `assert_equal` with a `nil` expected value fails; use `assert_nil`.


## Expansions, recovery and the Ashen Dominion (1.0.10)

| File | What it proves |
|---|---|
| `unit/test_seed_expansion.rb` | expansions: dependencies, conflicts and their dependents, identical vs different, intra-expansion collisions, version order, unreachable rooms, all-or-nothing on interruption, invalid plans refused, repairs, a read-only preview (file contents compared before and after, with primary and fallback recovery pending), copyover refused while one is pending |
| `integration/test_fallback_isolation.rb` | fallback identity: renamed, moved, cloned and restored data directories, changed fallback location, foreign, damaged and unowned journals, adoption (confirmation, duplicates, interruption, ledger) |
| `integration/test_ashen_dominion_deployment.rb` | real supervisor: AD 1.0.8 and 1.0.9 universes upgraded through validation, approval, maintenance (verified backup, expansion, validation, verification); hot reboot, unapproved apply and rollback past the expansion refused. `YAMIMUD_RELEASE_TREE_1_0_8=<dir>` / `..._1_0_9` seed the universe with that release's own engine |
| `unit/test_ashen_dominion_world_upgrade.rb` | the offline upgrade of 1.0.8 and 1.0.9 worlds (fixtures `test/fixtures/ad_seeds/`), builders' edits and players' things kept |
| `integration/test_ashen_dominion_balance.rb` | every elite, regional and world boss at its own prototype's strength in the headless simulation, against prepared characters: elites for two, regional bosses for three, world bosses for six (and not fewer) |
| `integration/test_ashen_dominion_multiplayer.rb` | 1, 2, 6 and 10 real Telnet clients at once: co-op with companions, a regional boss and a world boss at full strength with contribution and support rewards, retreat, defeat and recovery, concurrent extraction, buying and selling, payments, gifts, deposits and withdrawals; restarts, copyover, a content reload, SIGKILL and a restored backup |
| `unit/test_ashen_dominion_warfare.rb` | a whole war through players' commands: companies, declaration, preparation, captures, a stronghold's garrison beaten at its strength, holdings changing hands, victory and rewards paid once, a fortification built, fortified and besieged, offline protection, capitals and the Concord protected |
| `unit/test_ashen_dominion_campaign.rb` | 139 quests, 51 elites, 23 regional and 6 world bosses: placement, playability, branches, resets, hidden quests, abilities, phases, spawn conditions, support recognised at a boss's full strength |

(1.0.11)

| File | What it proves |
|---|---|
| `integration/test_fallback_isolation.rb` (16) | recovery generations: the same backup restored twice, different backups, an interrupted restoration, a pre-1.0.9 backup |
| `unit/test_ashen_dominion_branches.rb` | every branching civilization storyline: one path, both locks, abandoning, completion checked again, rewards once, restart and copyover, existing characters reconciled |
| `unit/test_combat_contribution.rb` | merged engagements, several enemies, strangers, enemies, bystanders, bounds on support, companions and owners, a disconnect |
| `unit/test_ashen_dominion_bosses.rb` | all 29 bosses: record, achievement once, title of its own, records counting every defeat, a restart |
| `unit/test_content_names.rb` | name resolution: the place's pack, choices elsewhere, namespaced ids, validation's list |
| `unit/test_ashen_dominion_playtest.rb` | the playtest reports: the abilities heading, one Combat heading, light at night, the wake-up first, chargen text |
| `integration/test_ashen_dominion_deployment.rb` (3) | 1.0.8, 1.0.9 and 1.0.10 universes upgraded through the supervisor |

(1.0.12)

| File | What it proves |
|---|---|
| `unit/test_combat_feed.rb` (14) | the same seeded fight read by nobody and in every mode with every option comes out the same (every strike, resource, cooldown, state, AI action and reward); each mode tells the logged amounts; condensed party lines add up to the log; filters never hide what matters; ability headers, costs, cooldowns and healing amounts; Ashmaw's announcement, telegraph timing, phase and victory, and the HUD's data; effects, stacks, endings and abilities ready; summaries against the log; ASCII, screen readers, monochrome and the colour-blind theme; builders' templates and settings; preferences through a restart and a copyover; commands; a mech's system damage and recovery; transformations; the surroundings |
| `integration/test_ashen_dominion_multiplayer.rb` | four of the six fighting the Starfall Dreadnought over Telnet read it cinematic, compact, with a summary and with the combat line |
| `integration/test_presentation_studio.rb` | the Combat view of the Presentation tab in the real front end |
| `unit/test_webclient_hud.rb` | the web client's combat HUD under Node (`test/webclient_harness.js`): a boss's bar, phase, target and notes, effects with time left and stacks, cooldowns by name, party vitals and companions' health, text size kept in the browser, from GMCP alone |
| `unit/test_ad_equipment_sets.rb` (19) | the eighteen sets: four to six pieces, cumulative bonuses, classless requirements (another civilization's set works in full), mixing and Panoply, every full-set ability through the real combat formula hooks and only under its condition, ascended sets a quarter stronger, the complete set's look, merchants' standing per piece, every acquisition route and its loot, regional recipes, relic surveys, `gearsets`/`inspect`/`sets` in words; the banner for allies with no set, cooldowns across a real restart, Rebirth at 1 health, Panoply set pieces only, Soul Tether by health lost, Riposte on parry or dodge only |
| `unit/test_ad_companion_paths.rb` (13) | (1.0.13) evolution paths and companion proficiencies: a path for every companion, the same total statistics shaped differently, its own look; both forms offered in words; path forms' passive, ultimate and modes against its own form's; access by category, role and form; practice by use and rank-ups told in words; damage, cooldowns, stamina, healing and control by rank, never the owner's; saved, and caught up at login |
| `unit/test_ad_interactions.rb` (2) | (1.0.13) the framework beside what was there: an equipment set, a transformation, a character's passives, a companion's passives and technique boosts, each its own part under its own source, coming off on its own; companion passives apart from a character's and under their cap |
| `unit/test_ad_synchronized.rb` (16) | (1.0.13) synchronized techniques and behaviour modes: every bonus and penalty named in words in `stats`; `mastery synchronized`; 20–30, the spec's eight, names of their own, learned only together (never at creation or from a trainer; readiness, bond, practice and presence each needed), lighter and slower than the same row as a combined technique; both act and both pay, once per use; refused in words and at no cost when the partner is away, stunned, tired, passive, distrustful, stowed or down, or doesn't fit; an absent companion uses nothing; every companion's modes; each mode's choices; protective targeting; the stamina reserve and the weather; no spam; companion cooldowns across a restart and a copyover; a party fight against a world boss with techniques, aid and a synchronized move |
| `unit/test_ad_companion_techniques.rb` (14) | (1.0.13) companion techniques: six per companion, unique names, creature-only actions paid in the companion's stamina; beginner pair, learning by level and bond, the ultimate only by evolving; healers' aid heals once and is used; healing from the companion's statistics, never the owner's; defence shields for a while; signature marks once, boss control windows; choosing by health and rank; one at a time, cooldowns and stamina; modes (manual, passive); a real world-boss fight; catching up at login; `tactics` in words and orders |
| `unit/test_ad_companion_passives.rb` (13) | (1.0.13) companion passives: every companion's own innate and evolution passive, all ten kinds, curated traits (the same every time), slot-free; owner gains only while together, never saved, never adding up; owner statistics never feeding the companion; survival protection, resources, regeneration, repair and spotting with their waits; bond and evolution passives; migration at login; `passives` in words; persistence |
| `unit/test_ad_combined.rb` (14) | (1.0.13) combined techniques: about fifty needing two proficiencies each, with actions, names and build-ups of their own; routes spread (quests always with research); the balance envelope and costs from both; both stages needed; trainers and reputation through any teaching civilization; manuals, equipment, quests, codices; `mastery` in words; Inferno Blade in combat; one transformation at a time |
| `unit/test_ad_progression.rb` (25) | (1.0.13) the progression framework: 58 proficiencies in seven categories, renamed ones keeping their ids and old names; twelve techniques each split 3/2/2/2/2/1, each a technique with a combat action and requirements; variety within a stage; noncombat proficiencies mostly utility; damage within 1.0.12's balanced envelope; Grandmaster reachable; starters and milestones, trainers, reputation through any civilization, codices (deterministic, kept when too early), data cores, relic-site cores, research; announcements in the game's words; former names in creation; existing characters keeping their techniques across a restart; damage over time refreshing in its own words, capped healing over time, summon limits, one transformation, timed protection and discounts; the copyover preflight checking every pack in slices and still aborting on a broken one; standing lost after learning; burns told to the attacker; boss control immunity; per-entity state surviving garbage collection |
| `unit/test_ashen_dominion_world_upgrade.rb` | also a 1.0.11 world taking the `1.0.12` expansion alone |
| `integration/test_ashen_dominion_deployment.rb` (4) | also a 1.0.11 universe upgraded through the supervisor |

**Natural difficulty.** No test lowers a creature's health or statistics to make a fight pass. Players are *prepared* instead (`prepare!`: every statistic 22, 150 health, a longsword and plate, worn by their own commands), the encounter sizes the game promises are measured against.
