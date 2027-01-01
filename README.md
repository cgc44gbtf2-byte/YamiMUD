# YamiMUD

A modular, content-agnostic MUD engine in pure Ruby.

YamiMUD keeps the live world in memory, serves many players from a single non-blocking event loop, and persists everything to flat JSON files through a write-ahead journal. The engine itself ships with **no gameplay**: statistics, resources, equipment, combat and vehicles are optional systems switched on by content packs written in a Ruby DSL, so one engine can host very different universes.

- **Version:** 1.0.42 (every technique, passive and weapon type measured, priced and made to do what it says: [CHANGELOG.md](CHANGELOG.md)), on 1.0.41 (1.0.37 to 1.0.40 hot-boot from 1.0.36 again: [CHANGELOG.md](CHANGELOG.md)), on 1.0.40 (whoever falls in a boss fight their party wins still gets their share: [CHANGELOG.md](CHANGELOG.md)), on 1.0.39 (pistols, rifles, sniper rifles and bows hit harder with Perception, not Strength: [CHANGELOG.md](CHANGELOG.md)), on 1.0.38 (elemental auras: clad in ice, fire or lightning, you are dangerous to stand next to; creatures shoot the guns they carry; beginners can win with their fists: [CHANGELOG.md](CHANGELOG.md)), on 1.0.37 (hardening: memory that logged-out characters kept, faster skill lists and fights, skills nobody could learn, and text: [CHANGELOG.md](CHANGELOG.md)), on 1.0.36 (basic attacks every round beside techniques, a help page for everything in the game, starter goods and first vehicles in every capital: [CHANGELOG.md](CHANGELOG.md)), on 1.0.35 (round-based combat, a mode any game can choose and the Ashen Dominion now fights in: [CHANGELOG.md](CHANGELOG.md)), on 1.0.34 (no wait for the prompt when connecting, and `quit` disconnects after a hot update too: [CHANGELOG.md](CHANGELOG.md)), on 1.0.33 (sit, rest and sleep anywhere, and homestead dug-outs are furnished and have a hatch: [CHANGELOG.md](CHANGELOG.md)), on 1.0.32 (Ashen Dominion statistics grow with use, plain blows practise the weapon in hand, and the documentation tools protect what they empty: [CHANGELOG.md](CHANGELOG.md)), on 1.0.31 (character creation keeps its shape on narrow screens, exhaustion weakens techniques in the Ashen Dominion, and `score` and mistyped commands answer several times faster: [CHANGELOG.md](CHANGELOG.md)), on 1.0.30 (a shorter welcome for new characters, and tools for developers: [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)), on 1.0.29 (updates no longer leave the deployment lock held, an old copy refuses to start beside a newer release, and staff can watch GMCP: [CHANGELOG.md](CHANGELOG.md)), on 1.0.28 (experimental: the server tells GMCP clients which packages it supports: [docs/PROTOCOLS.md](docs/PROTOCOLS.md#what-the-server-supports)), on 1.0.27 (updating a plain installation from GitHub works without workarounds: [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md#first-update)), on 1.0.26 (Ashen Dominion helps new players: a guide, hints as much as you want, directions, recommendations, training grounds, mentors: [docs/games/ASHEN_DOMINION.md](docs/games/ASHEN_DOMINION.md#new-player-assistance-1026); mistyped commands are answered with near ones), on 1.0.25 (the self-signed certificate can be for an IP address: no domain needed), on 1.0.24 (a reload loads the weapon it began on, and one that fails is cancelled), on 1.0.23 ('load' says why a weapon can't be loaded instead of doing nothing; deployment on in the bundled configurations), on 1.0.22 (Ashen Dominion's detailed score sheet: no standing with other civilizations, no item list), on 1.0.21 (Ashen Dominion's score sheet is the character alone: identity, vitals, statistics, survival, condition, progression and an equipment summary; companions, money, property and the homestead keep their own commands), on 1.0.20 (fixes: `update fetch` under Landlock on Ubuntu, a dead worker's error shown, ambiguous score section names named back, places outside the sheet refused, web client countdowns), on 1.0.19 (the score sheet: `score` puts your character on one sheet, sections from every system, customizable, extensible by packs: [docs/SCORE.md](docs/SCORE.md); cleaner help, skills and techniques: every help topic rewritten with a commands table and examples that say what they do; `techniques` as a table with shortcut, cost, cooldown and ready; `techniques <name>` for one in full), on 1.0.18 (fixes to automatic techniques: area attacks land only on the fight, PvP counts companions as their owners', companion reserves, unreachable foes, fresh web client buttons, rotation names never guessed), on 1.0.17 (help pages laid out like the handbook: short, one level at a time, every entry a link: [docs/HELP.md](docs/HELP.md)), on 1.0.16 (Combat shortcuts and automatic techniques: `tf bandit` for Twin Fang, `alias`, `autotech` with conditions, targets, reserves and priorities, saved `rotation`s, companions' own lists, GMCP and web client buttons, every use through the combat system's own checks: [docs/AUTOMATION.md](docs/AUTOMATION.md)), on 1.0.15 (Staff tools for fair testing: `max` raises nothing beyond what is named unless told `meet`, `restore` clears every cooldown, `goto #0` refused: [CHANGELOG.md](CHANGELOG.md)), on 1.0.14 (Staff tools and polish: `goto` anything by id or name with numbered matches, `where`, `rooms`, `restore`, Ashen Dominion's `max` and `profset` for testing, a who list with each player's civilization and mastery, a title screen, and a tidier character creation: [CHANGELOG.md](CHANGELOG.md)), on 1.0.13 (Classless progression framework: 58 proficiencies in seven categories, six mastery stages to Grandmaster, twelve techniques each, 52 combined techniques, and companions with passives, techniques, their own proficiencies, evolution paths, 26 synchronized techniques with their owners, and behaviour modes: [docs/games/ASHEN_DOMINION.md](docs/games/ASHEN_DOMINION.md#the-progression-framework-1013)), on 1.0.12 (Combat presentation: display modes, narration, ability headers, a damage breakdown, filters and condensed party lines, boss announcements, telegraphs and phases, effects, summaries and a combat HUD, none of it changing a fight: [docs/PRESENTATION.md](docs/PRESENTATION.md#combat-presentation)), on 1.0.11 (Stability: unique recovery generations for restored backups, exclusive quest branches, contribution kept through merged engagements, every boss recognised, names several packs define resolved by place), 1.0.10 (expansion-safe deployments and the Ashen Dominion campaign), 1.0.9 (stability and the 200-room Ashen Dominion), 1.0.8 (settlement fixes), 1.0.7 (starter settlements and the Frontier Survival Handbook), 1.0.6 (Ashen Dominion, a complete game as a content pack: [docs/games/ASHEN_DOMINION.md](docs/games/ASHEN_DOMINION.md)), 1.0.5, 1.0.4, 1.0.3, 1.0.2, 1.0.1 (Deployment Reliability) and 1.0.0, the first stable release: the pack DSL, script API, events, GMCP, settings, commands and data format are kept through 1.x ([stability](docs/STABILITY.md), [changelog](CHANGELOG.md))
- **Requires:** Ruby 3.1+ and its standard library only. No database, no gems ([some are used for development](docs/DEVELOPMENT.md)).
- **Clients:** any Telnet MUD client (Mudlet gets GMCP, maps and auto-login), TLS, WebSocket and a built-in browser client.

## Quick start

```sh
bin/yamimud                    # Ashen Dominion: telnet :4000, TLS :4443, WebSocket and browser client :4080
telnet localhost 4000          # or Mudlet, TinTin++, ...
open http://localhost:4080/    # browser client
rake test                      # the full test suite
```

By default (`config/yamimud.yml`) the server runs Ashen Dominion: all 24 bundled packs, then the game. To run only the engine's small demo world, set `content_packs` to `[example, worldkit, rpg, resources]` and `start_room` to `sanctum:hall` in a config of your own.

On first start the server prints a one-time owner token (also in `data/bootstrap_token`): log in and type `bootstrap <token>`. The World Building Studio (builders' web editor) is at `http://127.0.0.1:4100/` once `studio.enabled: true` is set. In the game, `help` lists your commands and `help newbie` is a first guide.

More: [running a server](docs/OPERATIONS.md) (launcher options, hot reboot, [backups and restores](docs/OPERATIONS.md#backups-and-restores), [upgrading](docs/OPERATIONS.md#upgrading), benchmarks).

**Release plan:** 1.0.2 closes the last open deployment findings. From 1.0.3 on, releases are maintenance only: bug fixes and performance improvements as needed, with the 1.x compatibility promise kept.

**Updating from GitHub:** with `deployment.enabled`, run the server under `bin/yamimud-supervisor` and use the admin `update` commands or the Studio's Updates & Deployment view. Fetching and validation run in background workers. A candidate is tested on copies of the data, without credentials and inside its own sandbox. Activation is bound to the validated tree, recorded, and undone if interrupted. A release counts as good only after its health window. Rollback never downgrades data, and migrations run offline in maintenance through a durable, resumable state machine with a verified backup. Content and pins are transactional until the release is verified. The supervisor watches every start (hangs, stale heartbeats, restart loops) and adopts a running server after its own restart. Landlock stays on. Details and limitations: [deployment](docs/DEPLOYMENT.md), [recovery](docs/RECOVERY.md), the [1.0.1 report](docs/reports/1.0.1-deployment-reliability.md) and the [1.0.2](docs/reports/1.0.2-deployment-findings.md) [1.0.3](docs/reports/1.0.3-deployment-fixes.md) [1.0.4](docs/reports/1.0.4-rollback-and-confirmation.md) and [1.0.5](docs/reports/1.0.5-supervisor-completion.md) reports. CI: `.github/workflows/ci.yml`.

## What's in it

| | | Docs |
|---|---|---|
| **Engine** | event loop, transactional JSON persistence with durable acknowledgement, backups and crash recovery, hot reboot without disconnecting anyone (TLS included), fault isolation | [Architecture](docs/ARCHITECTURE.md) |
| **Protocols** | Telnet with GMCP, MSDP, MSSP, MCCP2, MXP, MTTS, NAWS, CHARSET; TLS; WebSocket; Mudlet and MUD-directory integration | [Protocols](docs/PROTOCOLS.md) |
| **Interface** | one formatting framework for every screen; colour themes; player preferences (width, detail, ASCII, paging, screen readers, brief rooms); prompt presets and templates; combat messages by viewpoint in compact, standard or detailed form; a searchable, categorized help system generated from the commands; all editable by packs and in the Studio | [Presentation](docs/PRESENTATION.md), [Help](docs/HELP.md) |
| **Security** | scrypt in worker processes, rate limits, roles, a Landlock sandbox, content pinning, no in-game code execution | [Security](docs/SECURITY.md), [Hardening](docs/HARDENING.md) |
| **World building** | geography and inheritance, terrain, rich exits, time and weather, maps, NPC routines, drafts, revisions, generation, shops, factions, quests | [World building](docs/WORLD_BUILDING.md) |
| **Autonomous world** | NPCs with needs, personalities, memory and occupations; dialogue; economy; mechanisms; resources and spreading conditions | [Autonomy](docs/AUTONOMY.md) |
| **Studio** | browser-based editor and administration tool for builders | [Studio](docs/STUDIO.md) |
| **Statistics** (pack `rpg`) | eight independent, configurable statistics; modifiers; ranks | [RPG](docs/RPG.md) |
| **Resources** (pack `resources`) | Health, Stamina, Energy and any others; recovery, thresholds, transactions | [Resources](docs/RESOURCES.md) |
| **Equipment** (pack `equipment`) | slots, durability, sets, crafting, loot, merchants | [Equipment](docs/EQUIPMENT.md) |
| **Combat** (pack `combat`) | timed actions, ranged fire across rooms, projectiles, injuries, AI, simulator | [Combat](docs/COMBAT.md) |
| **Vehicles** (pack `vehicles`) | mounts, vehicles, mechs, ships with interiors, drones | [Vehicles](docs/VEHICLES.md) |
| **Economy** (pack `economy`) | currencies and a double-entry ledger, banks, merchants, taxes, trading, marketplaces and auctions, businesses and player banks, contracts, production, warehouses and freight, trade routes and tolls | [Economy](docs/ECONOMY.md) |
| **Skills** (pack `skills`, 1.0.0) | a classless skill framework on the statistics library: configurable categories, branches and specializations with cycle checks, independent per-skill progression with rank ladders, statistic scaling and caps, techniques, abilities and spells opened by thresholds (learned at once, from trainers, books, quests, or only with the right equipment), combinations of skills, passive modifiers, practice from combat, crafting, gathering, treatment and travel with anti-exploit limits, temporary access from equipment, sets, ascension, transformations and packs, NPC trainers with fees and materials, `Char.Skills` | [Skills](docs/SKILLS.md) |
| **Equipment ascension** (pack `ascension`, 1.0.0) | configurable ascension tiers on advancement tracks with their own costs and classless requirements, attribute capacities, data-driven specializations, ascended set thresholds, resonance and rank contributions, text appearance effects, previewed reversion with recorded refunds; atomic and idempotent | [Ascension](docs/ASCENSION.md) |
| **Equipment advancement** (pack `advancement`) | data-driven advancement tracks (refinement, ascension, augmentation, anything a game names) with tiers, formulas, progression resources stored by characters, items and containers, equipment attribute scaling, services by NPCs, stations and qualified players, transfer between items, vehicle component upgrades, and cumulative equipment resonance with slot weighting; all atomic in the economy's transactions | [Advancement](docs/ADVANCEMENT.md) |
| **Appearance effects** (pack `effects`) | one data-driven framework for the visible effects of equipment, characters, NPCs, companions, mounts, vehicles and mechs (flames, glows, runes, auras, shadows, trails, sounds) that follow advancement, sets, resonance, species, transformations, an entity's own state and the environment; attachment points, intensity stages, movement states, trails and action lines; seen only as perception, clothing, disguises and enclosure allow; display modes for every client; customization and unlockable cosmetics through the economy; never a gameplay change | [Effects](docs/EFFECTS.md) |
| **Companions** (pack `companions`) | pets, wild beasts, familiars, summons, spirits, undead, constructs, golems, robots, drones, mercenaries, recruits and rideable companions in one data-driven framework: templates with inheritance, taming, capture, eggs, buying, building, contracts, care, personality, bond milestones, levels and growth, abilities, branching evolution, rebirth and ascension, fusion and breeding, modes and orders, combat on their owner's side under the same rules, recovery policies, summons with upkeep, synchronization, stables; all atomic in the economy's units | [Companions](docs/COMPANIONS.md) |
| **Parties** (pack `parties`) | players adventuring together: invitations, recruitment listings, leaders, assistants and automatic succession, organizational roles (never classes), party chat that respects distance, planes and instances, ready checks and marks, following and group movement through every rule, allies and friendly fire, reward sharing by contribution with anti-exploit safeguards, seven loot methods, companions, instance interfaces, persistence through restarts and hot reboots, GMCP and Studio tools | [Parties](docs/PARTIES.md) |
| **Appearance and identity** (pack `appearance`) | configurable looks and templates, generated descriptions, clothing layers and concealment, observer-dependent visibility, introductions and recognition, disguises and their detection, transformations, appearance services, mounts and vehicles, GMCP that shows only what a player can see | [Appearance](docs/APPEARANCE.md) |

Every system is tested at unit level and over real connections; measured performance (on 2 vCPUs) is in each document and in [Capacity](docs/CAPACITY.md).

## Documentation

| For | Start with | Then |
|---|---|---|
| Players | [Player Guide](docs/guides/PLAYER_GUIDE.md) | [Commands](docs/COMMANDS.md); in the game: `help`, `help newplayer` |
| Builders | [Builder Guide](docs/guides/BUILDER_GUIDE.md) | [World building](docs/WORLD_BUILDING.md), [Studio](docs/STUDIO.md), the system documents above |
| Game developers | [Content Pack Development](docs/guides/CONTENT_PACK_DEVELOPMENT.md) | [Content packs](docs/CONTENT_PACKS.md), [API Reference](docs/reference/API_REFERENCE.md), [examples/](examples/) |
| Engine developers | [Engine Development](docs/guides/ENGINE_DEVELOPMENT.md) | [Architecture](docs/ARCHITECTURE.md), [Testing](docs/TESTING.md), [Extending](#extending-the-engine), [Stability](docs/STABILITY.md) |
| Operators | [Server Administration](docs/guides/SERVER_ADMINISTRATION.md) | [Running a server](docs/OPERATIONS.md), [Deployment](docs/DEPLOYMENT.md), [Recovery](docs/RECOVERY.md), [Configuration Reference](docs/reference/CONFIGURATION.md), [Security](docs/SECURITY.md), [Capacity](docs/CAPACITY.md) |

All documents: [docs/README.md](docs/README.md); every section A to Z: [docs/INDEX.md](docs/INDEX.md).

## Content packs

A pack is `content/<name>/pack.rb` (trusted Ruby, loaded by the operator) plus optional seed areas. Packs are listed in `game.content_packs` in load order:

```yaml
game:
  content_packs: [example, worldkit, rpg, resources, equipment, combat, vehicles]
```

Builders never run code: everything they change is validated data. See [Content packs and the DSL](docs/CONTENT_PACKS.md) for the bundled packs and how to write your own. `bin/yamimud --check-content` checks packs without a server ([how](docs/CONTENT_PACKS.md#checking-packs-before-using-them)).

## Project layout

```
bin/            yamimud (launcher), gen-command-docs
lib/yamimud/    the engine and its systems (rpg/ gear/ combat/ vehicles/ ...)
content/        bundled content packs
config/         yamimud.yml, every setting documented
public/         browser client and the Studio
docs/           documentation
examples/       DSL examples
bench/          benchmarks and recorded results
test/           unit and integration tests; fixtures/saves: data written by earlier releases
contrib/        hardened systemd unit
```

`data/` (runtime state) and `backups/` are created on first boot.

## Testing

```sh
rake test                                 # everything (~10 min on 2 CPUs), no warnings
rake test:parallel                        # the same over one process per CPU (~5 min on 2 CPUs)
YAMIMUD_TEST_SELECTOR=select rake test    # the same on the IO.select fallback reactor
rake test:unit
rake test:integration                     # real clients against a live engine
```

What is covered: [docs/TESTING.md](docs/TESTING.md).

## Extending the engine

- Gameplay goes in content packs ([CONTENT_PACKS.md](docs/CONTENT_PACKS.md)); engine events are the main seam: publish an event rather than hard-coding a rule.
- Built-in command sets: a module with `register(registry)`, added in `Engine#register_core`. Run `bin/gen-command-docs` (or `rake docs:commands`) to refresh [docs/COMMANDS.md](docs/COMMANDS.md).
- Protocol data: `msdp_variable` and `api.gmcp` in packs; engine-level messages in `engine/protocol_support.rb`.
- Persistent entity types: subclass `Entity`, implement `self.kind`, `to_h` and `self.from_h`.
- The public surface (pack DSL, script API, events, GMCP, settings, commands) is recorded in `test/fixtures/api.json`; nothing in it is removed in 1.x. Run `bin/gen-api-manifest` when you add to it ([Stability](docs/STABILITY.md)).
- A new saved field needs a data schema bump: older engines would drop it on save. `test/unit/test_save_format.rb` fails until you add one ([upgrading](docs/OPERATIONS.md#upgrading)).

Not yet included: MSP over Telnet option 90 (sound works through GMCP `Client.Media`) and MCCP3 (client-to-server compression).
