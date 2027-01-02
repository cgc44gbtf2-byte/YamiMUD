![YamiMUD](docs/images/yamimud-logo.svg)

# YamiMUD

A modular, content-agnostic MUD engine in pure Ruby.

YamiMUD keeps the live world in memory, serves many players from a single non-blocking event loop, and persists everything to flat JSON files through a write-ahead journal. The engine itself ships with **no gameplay**: statistics, resources, equipment, combat and vehicles are optional systems switched on by content packs written in a Ruby DSL, so one engine can host very different universes.

- **Version:** 1.3.0: conditions, triggers and timers for builders, diagnostics, world content as files, and messages that clients can sort, on 1.2.0 (the engine of 1.1.7 with Ashen Dominion 1.0.42) ([changelog](CHANGELOG.md))
- **The game:** [Ashen Dominion](docs/games/ASHEN_DOMINION.md), in `content/ashen_dominion`
- **Requires:** Ruby 3.1+ and its standard library only. No database, no gems ([some are used for development](docs/DEVELOPMENT.md)).
- **Clients:** any Telnet MUD client (Mudlet gets GMCP, maps and auto-login), TLS, WebSocket, and a full [web client](docs/WEB_CLIENT.md) for computers and phones, served by the engine itself.

## Quick start

```sh
bin/yamimud                    # Ashen Dominion: telnet :4000, TLS :4443, WebSocket and browser client :4080
telnet localhost 4000          # or Mudlet, TinTin++, ...
open http://localhost:4080/    # browser client
rake test                      # the full test suite
```

By default (`config/yamimud.yml`) the server runs Ashen Dominion: the 24 engine packs, then the game, in its own round-based combat. The engine has four more packs for water, air and space ([environments](docs/ENVIRONMENTS.md)) and a [showcase](docs/SHOWCASE.md) that joins its example areas into one world; they are for other universes and off here ([what each pack needs](docs/PACKS.md)). With updates in use, start `bin/yamimud-supervisor` instead of `bin/yamimud`.

On first start the server prints a one-time owner token (also in `data/bootstrap_token`): log in and type `bootstrap <token>`. The World Building Studio (builders' web editor) is at `http://127.0.0.1:4100/` once `studio.enabled: true` is set. In the game, `help` lists your commands and `help newbie` is a first guide.

More: [installing on a fresh server](docs/INSTALL.md); [running a server](docs/OPERATIONS.md) (launcher options, hot reboot, [backups and restores](docs/OPERATIONS.md#backups-and-restores), [upgrading](docs/OPERATIONS.md#upgrading), benchmarks).

**Updating:** run the server under `bin/yamimud-supervisor` and use the in-game `update` commands: `update fetch` takes a release from this repository, `update import` one that lies on the server (a folder, `.zip` or `.tar.gz`). It is tested on a copy of your data without credentials, in its own sandbox, backed up, installed without disconnecting anyone, watched, and can be rolled back; data are never downgraded. [How](docs/DEPLOYMENT.md); [recovery](docs/RECOVERY.md).

## What's in it

| | | Docs |
|---|---|---|
| **Engine** | event loop, transactional JSON persistence with durable acknowledgement, backups and crash recovery, hot reboot without disconnecting anyone (TLS included), fault isolation | [Architecture](docs/ARCHITECTURE.md) |
| **Protocols** | Telnet with GMCP, MSDP, MSSP, MCCP2, MXP, MTTS, NAWS, CHARSET; TLS; WebSocket; Mudlet and MUD-directory integration | [Protocols](docs/PROTOCOLS.md) |
| **Web client** | panels, map, hotbars, fight display, communication tabs, themes and a phone layout in the browser; packs give it a game's look and words | [Web client](docs/WEB_CLIENT.md) |
| **Maps and navigation** | maps that fill in as characters explore, in text and as an atlas in the browser; floors, layers and map spaces; markers, bookmarks and notes; routes (short, fast, safe, economical) and automatic travel by ordinary moves; ferries and other services; overlays; map tools and checks for builders | [Maps](docs/MAPPING.md) |
| **Interface** | one formatting framework for every screen; colour themes; player preferences (width, detail, ASCII, paging, screen readers, brief rooms); prompt presets and templates; combat messages by viewpoint in compact, standard or detailed form; a searchable, categorized help system generated from the commands; all editable by packs and in the Studio | [Presentation](docs/PRESENTATION.md), [Help](docs/HELP.md) |
| **Security** | scrypt in worker processes, rate limits, roles, a Landlock sandbox, content pinning, no in-game code execution | [Security](docs/SECURITY.md), [Hardening](docs/HARDENING.md) |
| **World building** | geography and inheritance, terrain, rich exits, time and weather, maps, NPC routines, drafts, revisions, generation, shops, factions, quests | [World building](docs/WORLD_BUILDING.md) |
| **Autonomous world** | NPCs with needs, personalities, memory and occupations; dialogue; economy; mechanisms; resources and spreading conditions | [Autonomy](docs/AUTONOMY.md) |
| **Conditions, triggers, timers** (1.3.0) | one way to ask, everywhere, with *and*, *or* and *not*; what happens when somebody comes, touches, fights or waits, as data, with previews and traces; timers that outlive the server | [Conditions](docs/CONDITIONS.md), [Triggers](docs/TRIGGERS.md), [Timers](docs/TIMERS.md) |
| **Content as files** (1.3.0) | areas, zones and records exported without anything about people, and imported all or nothing | [Files](docs/PORTABLE.md) |
| **Diagnostics** (1.3.0) | what the server holds, what grows, what should be gone, how each connection is doing | [Diagnostics](docs/DIAGNOSTICS.md) |
| **Studio** | browser-based editor and administration tool for builders | [Studio](docs/STUDIO.md) |
| **Statistics** (pack `rpg`) | eight independent, configurable statistics; modifiers; ranks | [RPG](docs/RPG.md) |
| **Resources** (pack `resources`) | Health, Stamina, Energy and any others; recovery, thresholds, transactions | [Resources](docs/RESOURCES.md) |
| **Equipment** (pack `equipment`) | slots, durability, sets, crafting, loot, merchants | [Equipment](docs/EQUIPMENT.md) |
| **Combat** (pack `combat`) | timed actions or rounds, ranged fire across rooms, projectiles, injuries, AI, simulator | [Combat](docs/COMBAT.md) |
| **Vehicles** (pack `vehicles`) | mounts, vehicles, mechs, ships with interiors, drones | [Vehicles](docs/VEHICLES.md) |
| **Water, air and space** (packs `environments`, `aquatic`, `aviation`, `space`, 1.1.5) | one framework for what places are like and what they do: swimming, diving, flying, weightlessness, cold, pressure, breath, radiation, and what protects; boats, ships and submarines with flooding and pumps; aircraft; spacecraft with life support, airlocks, shields and jump drives; every part can be switched off | [Environments](docs/ENVIRONMENTS.md) |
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
contrib/        hardened systemd units, local release checks
```

`data/` (runtime state) and `backups/` are created on first boot.

## Testing

```sh
rake validate                             # everything a release must pass, on this machine
rake test                                 # the whole suite, no warnings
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

## Copyright

Copyright © 2026 LaWaylon Battles (Yami). All Rights Reserved. YamiMUD is private, proprietary software: see the [YamiMUD Proprietary Software License, Version 1.0](LICENSE). Possession of a copy does not grant a license to use it. The [policies and terms of service](docs/POLICIES.md) are for players of the game. The typefaces in [public/client/fonts](public/client/fonts/README.md) are by others, under the SIL Open Font License.
