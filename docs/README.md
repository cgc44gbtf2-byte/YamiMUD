# Documentation

Start with the guide for what you are doing; each links to the detailed documents below. Search everything: [the index](INDEX.md).

## Guides

| Guide | For |
|---|---|
| [Player Guide](guides/PLAYER_GUIDE.md) | playing: help, preferences, prompts, combat messages, accessibility |
| [Builder Guide](guides/BUILDER_GUIDE.md) | building in a running game and the Studio: the world, systems, help files, themes, messages |
| [Content Pack Development](guides/CONTENT_PACK_DEVELOPMENT.md) | writing packs: the DSL, systems' definitions, help and presentation, checking |
| [Engine Development](guides/ENGINE_DEVELOPMENT.md) | working on the engine: architecture, systems, output, tests, compatibility |
| [Ashen Dominion](games/ASHEN_DOMINION.md) | a complete game built as a content pack: the 24 engine packs plus one |
| [Server Administration](guides/SERVER_ADMINISTRATION.md) | running a server: operation, configuration, clients, security, capacity |

## References

| Reference | |
|---|---|
| [API Reference](reference/API_REFERENCE.md) | the pack DSL and script API with parameters, events, GMCP, launcher options, commands (generated) |
| [Configuration Reference](reference/CONFIGURATION.md) | every setting with its default (generated) |
| [COMMANDS.md](COMMANDS.md) | every command, by role and purpose (generated) |
| [INDEX.md](INDEX.md) | every section of every document, A to Z (generated) |

## Interface

| Document | |
|---|---|
| [PRESENTATION.md](PRESENTATION.md) | the formatting framework, themes, player preferences, prompts, combat message modes, message templates, Studio, clients and accessibility (1.0.0) |
| [WEB_CLIENT.md](WEB_CLIENT.md) | the browser client: playing with it, a game's look and words, its messages, reconnecting, security (1.1.3) |
| [MAPPING.md](MAPPING.md) | maps and navigation: the map in text and in the browser, markers, routes, automatic travel, map spaces and layers, transport services, Studio tools, validation, `Yami.Map` for clients (1.1.4) |
| [HELP.md](HELP.md) | the help system: categories, entries, search, permissions, writing help files (1.0.0) |

## Using and running

| Document | |
|---|---|
| [COMMANDS.md](COMMANDS.md) | every command, by role and purpose (generated from the code) |
| [POLICIES.md](POLICIES.md) | YamiMUD's official policies and terms of service, as `policies` shows them in the game (1.1.5) |
| [INSTALL.md](INSTALL.md) | from an empty server to a running game: installing, starting by itself, ports, becoming owner, updating |
| [OPERATIONS.md](OPERATIONS.md) | starting, launcher options, configuration, hot reboot, benchmarks, backups and restores, upgrading |
| [DEPLOYMENT.md](DEPLOYMENT.md) | GitHub-integrated live updates, isolated release directories, staged validation, copyover deployment, Studio panel, and rollback |
| [DIAGNOSTICS.md](DIAGNOSTICS.md) | what the server holds, what grows, what should be gone, and how connections are doing (1.3.0) |
| [PROTOCOLS.md](PROTOCOLS.md) | client protocols, Mudlet, MUD directories |
| [SECURITY.md](SECURITY.md) | the security model in brief |
| [HARDENING.md](HARDENING.md) | the hardening report: threats, defences, failure handling |
| [CAPACITY.md](CAPACITY.md) | measured capacity: players, loop latency, memory |

## Building worlds

| Document | |
|---|---|
| [PACKS.md](PACKS.md) | the 28 engine packs and what each needs |
| [SHOWCASE.md](SHOWCASE.md) | the optional pack that joins the demonstration areas, and its settings |
| [WORLD_BUILDING.md](WORLD_BUILDING.md) | geography, terrain, exits, time and weather, routines, drafts and revisions, generation, shops, factions, quests |
| [AUTONOMY.md](AUTONOMY.md) | autonomous NPCs, dialogue, economy, mechanisms, resources and conditions |
| [CONDITIONS.md](CONDITIONS.md) | conditions: one way to ask, everywhere, with *and*, *or* and *not* (1.3.0) |
| [TRIGGERS.md](TRIGGERS.md) | triggers: when this happens here, do these things; events, actions, testing and tracing (1.3.0) |
| [TIMERS.md](TIMERS.md) | timers that outlive the server (1.3.0) |
| [PORTABLE.md](PORTABLE.md) | areas, zones and records as a file, and reading them in (1.3.0) |
| [STUDIO.md](STUDIO.md) | the World Building Studio |

## Optional game systems

Each is a content pack; each document covers design, configuration, the DSL, commands, the Studio tab, protocols, persistence, measured performance, tests and limitations.

| Document | Pack | |
|---|---|---|
| [RPG.md](RPG.md) | `rpg` | statistics, modifiers, ranks, stat profiles |
| [RESOURCES.md](RESOURCES.md) | `resources` | Health, Stamina, Energy and others |
| [EQUIPMENT.md](EQUIPMENT.md) | `equipment` | equipment, crafting, item sets, loot |
| [SKILLS.md](SKILLS.md) | `skills` | classless skills (1.0.0): categories, hierarchy and specializations, progression and ranks, statistics, acquisition, techniques, combinations, passives, practice and its limits, temporary access, trainers, books and instructors, integration, commands, presentation, events, GMCP, persistence, Studio |
| [ASCENSION.md](ASCENSION.md) | `ascension` | equipment ascension (1.0.0): ascension tiers on advancement tracks, requirements and costs, attribute capacities, specializations, set, resonance and rank contributions, appearance, reversion, commands, events, GMCP, Studio |
| [ADVANCEMENT.md](ADVANCEMENT.md) | `advancement` | advancement tracks, tiers and formulas, equipment attribute scaling, progression resources, services, transfer, resonance, vehicle components, lifecycle, transactions and events, commands, Studio (0.23.0) |
| [COMBAT.md](COMBAT.md) | `combat` | combat and projectiles |
| [VEHICLES.md](VEHICLES.md) | `vehicles` | mounts, vehicles, mechs, ships, drones |
| [ENVIRONMENTS.md](ENVIRONMENTS.md) | `environments`, `aquatic`, `aviation`, `space` | water, air and space (1.1.5): what places are like and do, swimming, diving, flying, weightlessness, protection, hulls, flooding and sinking, life support, airlocks, aircraft, spacecraft, jump drives, crews, weapons under water and in space, conditions for extraction and construction, configuration, older areas, commands, events, GMCP, Studio |
| [EFFECTS.md](EFFECTS.md) | `effects` | appearance effects of equipment, characters, NPCs, companions, mounts, vehicles and mechs: categories, effects and scores, conditions, roles, attachment points, intensity, states, movement and action lines, stacking, combined set and resonance effects, who sees what, display modes and accessibility, customization and unlocks, temporary effects, events, GMCP, Studio (0.24.0; entities 0.25.0) |
| [COMPANIONS.md](COMPANIONS.md) | `companions` | companions, pets and summons: definitions and inheritance, acquisition (taming, capture, eggs, buying, building, contracts, rescue, quests), ownership and capacity groups, care, personality, bond, progression, abilities, evolution, rebirth and ascension, fusion, augmentation and breeding, modes and orders, combat and recovery, summoning, synchronization, mounts, appearance, storage, persistence, events, GMCP, commands, Studio (0.26.0) |
| [EXTRACTION.md](EXTRACTION.md) | `extraction` | resource extraction and regeneration: resources, categories and qualities as definitions; deposits in rooms, areas and objects with shared quantities, composition, quality distributions, visibility, extractor limits, ownership, licences and fees; eight regeneration models worked out from elapsed time (no timers per deposit); timed, repeatable, interruptible activities with tools (hand, mounted, vehicle), requirements, costs, criticals, hazards, byproducts, rare finds, contamination and wear; surveying, prospecting, detection, maps and party sharing; environmental effects and restoration; automated machines; overflow policies; snapshot-atomic persistence; commands, events, GMCP and the Studio (1.0.0) |
| [TERRITORY.md](TERRITORY.md) | `territory` | territorial claims and sovereignty: territory types with jurisdictional levels; territories of rooms, areas and zones, nested and never overlapping at one level; controllers (characters, factions, organisations, alliances, a pack's own kinds); nine states with validated transitions; claiming, buying, founding, expansion, contraction, transfers, grants; policies on sixteen topics with fixed precedence (world, outer territories, inner ones) and permits; resource rights (re-checked extraction, royalties, quotas, reserved deposits); entry fees, royalties and trade taxes through the economy; statistics, upkeep with grace and consequences, downtime-safe; diplomacy; snapshot-atomic persistence and an audit; commands, events, GMCP and the Studio (1.0.0) |
| [PROPERTY.md](PROPERTY.md) | `property` | property ownership and real estate: property types (houses to hangars, any a game names) of one or more connected rooms; owners in shares (characters, NPCs, factions, organisations, businesses, governments); listings, private offers, auctions with escrow, fees, transfers, all atomic through the economy; leases with deposits, recurring rent, grace, late fees, renewal, eviction and subletting; sixteen permissions by role, group and condition, under world and territory rules; keys, codes, guests, rekeying, with every way in checked; furnishings that move, never copy; remodelling and extensions as jobs; tiers; taxes to territories, maintenance, insurance, once per period across restarts; belongings held, never destroyed; commands, events, GMCP and the Studio (1.0.0) |
| [WARFARE.md](WARFARE.md) | `warfare` | faction warfare: player, NPC and hybrid factions with ranks that never escalate, recruitment, treasuries, headquarters and succession; nine diplomatic states (and a pack's own) feeding territory relations, agreements, NPC reactions and combat pacts, with proposals, treaties and lapses; formal wars under content-defined rules (declaration costs and cooldowns, preparation, schedules, allies, victory, surrender, peace); objectives captured by occupation, interaction, combat or delivery with a configurable rate; territory conquest through the territory system; siege with structures, repair and fortification; contribution with anti-farming; supplies and shortages; bounded NPC garrisons, patrols and assaults; once-only rewards and consequences; protection; commands, events, GMCP and the Studio (1.0.0) |
| [CONSTRUCTION.md](CONSTRUCTION.md) | `construction` | player construction and base building: blueprints (stages, materials, tools, terrain, upgrade paths, functions) of any category a game names; projects built with materials in escrow, money, work, hired workers and time, by one player or many; rooms, exits, doors and fixtures made in the world; zoning, property and territory rules; functional buildings (crafting stations, storage, production, healing, personnel) and optional utilities; durability, repair, upgrades, upkeep and abandonment; military structures as warfare objectives; a Studio workspace |
| [ACHIEVEMENTS.md](ACHIEVEMENTS.md) | `achievements` | achievements, titles, records and leaderboards: records kept from the engine's events (for characters, accounts and factions; lifetime, weekly, monthly, seasonal, by region); achievements of every kind (incremental, hidden, secret, repeatable, unique, world-first, account-wide, seasonal, staff-given and staff-reviewed) with rewards given exactly once; titles (prefix, suffix, standalone; offices, honours, professions; temporary, exclusive, transferable; no effect unless defined); cached, paginated leaderboards with privacy and exclusions; seasons; the hall of fame and legacies |
| [NOTES.md](NOTES.md) | `notes` | notes and boards: global, area, room, physical, private, staff and organization boards, per-permission access, notes with replies, quotes, forwarding, drafts, pinning, locking, archiving and anonymous posts, stable numbers, unread tracking, subscriptions, bookmarks and search, letters, personal journals, written items (books, letters, scrolls, signs, documents) with pages, signatures, seals, copying and materials, the shared multiline editor with draft recovery, notifications that never leak, moderation and reports, limits and sanitising, extension hooks, events, GMCP, commands, Studio (1.0.0) |
| [PARTIES.md](PARTIES.md) | `parties` | parties: forming, invitations and recruitment, leaders, assistants and succession, organizational roles, party chat with range, plane, instance and blocking rules, history, ready checks and marks, following and moving together, allies and friendly fire, assisting and protecting, reward sharing with contribution tracking and safeguards, loot methods with rolls and reservations, companions, instance interfaces, persistence, events, GMCP, commands, Studio (1.0.0) |
| [APPEARANCE.md](APPEARANCE.md) | `appearance` | attributes and templates, anatomy and body features, generated descriptions, clothing layers and concealment, identity and recognition, introductions, disguises, transformations, modifications, visibility and senses, visible conditions, mounts and vehicles, commands, events, GMCP, Studio (0.22.0) |
| [ECONOMY.md](ECONOMY.md) | `economy` | currencies, coins, the ledger, banks, merchants, regions, taxes, dynamic prices, trading, marketplaces and auctions, businesses, contracts, production, warehouses and freight, trade routes, player banks and loans, tolls (0.21.0) |

## Developing

| Document | |
|---|---|
| [CONTENT_PACKS.md](CONTENT_PACKS.md) | the bundled packs; writing your own; checking packs offline; the DSL |
| [STABILITY.md](STABILITY.md) | what 1.x keeps stable: the pack DSL, script API, events, GMCP, settings, commands, data format |
| [ARCHITECTURE.md](ARCHITECTURE.md) | source layout, main loop, fault isolation, persistence, world model |
| [ENGINE_API.md](ENGINE_API.md) | where things are in the engine's code, what is public, rules for threads, errors and saving |
| [DEVELOPMENT.md](DEVELOPMENT.md) | gems and tasks: documentation as HTML, coverage, benchmarks, memory, auditing (1.0.30) |
| [LOCALIZATION.md](LOCALIZATION.md) | the game in another language (1.0.30) |
| [TESTING.md](TESTING.md) | running and what the suite covers |
| [../CHANGELOG.md](../CHANGELOG.md) | what each version added |
| [../examples/](../examples/) | `dsl_reference.rb` (the whole DSL and every engine event), `vehicles_dsl.rb` |
