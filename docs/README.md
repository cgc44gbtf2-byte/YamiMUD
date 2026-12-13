# Documentation

Start with the guide for what you are doing; each links to the detailed documents below. Search everything: [the index](INDEX.md).

## Guides

| Guide | For |
|---|---|
| [Player Guide](guides/PLAYER_GUIDE.md) | playing: help, preferences, prompts, combat messages, accessibility |
| [Builder Guide](guides/BUILDER_GUIDE.md) | building in a running game and the Studio: the world, systems, help files, themes, messages |
| [Content Pack Development](guides/CONTENT_PACK_DEVELOPMENT.md) | writing packs: the DSL, systems' definitions, help and presentation, checking |
| [Engine Development](guides/ENGINE_DEVELOPMENT.md) | working on the engine: architecture, systems, output, tests, compatibility |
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
| [HELP.md](HELP.md) | the help system: categories, entries, search, permissions, writing help files (1.0.0) |

## Using and running

| Document | |
|---|---|
| [COMMANDS.md](COMMANDS.md) | every command, by role and purpose (generated from the code) |
| [OPERATIONS.md](OPERATIONS.md) | starting, launcher options, configuration, hot reboot, benchmarks, backups and restores, upgrading |
| [PROTOCOLS.md](PROTOCOLS.md) | client protocols, Mudlet, MUD directories |
| [SECURITY.md](SECURITY.md) | the security model in brief |
| [HARDENING.md](HARDENING.md) | the hardening report: threats, defences, failure handling |
| [CAPACITY.md](CAPACITY.md) | measured capacity: players, loop latency, memory |

## Building worlds

| Document | |
|---|---|
| [WORLD_BUILDING.md](WORLD_BUILDING.md) | geography, terrain, exits, time and weather, routines, drafts and revisions, generation, shops, factions, quests |
| [AUTONOMY.md](AUTONOMY.md) | autonomous NPCs, dialogue, economy, mechanisms, resources and conditions |
| [STUDIO.md](STUDIO.md) | the World Building Studio |

## Optional game systems

Each is a content pack; each document covers design, configuration, the DSL, commands, the Studio tab, protocols, persistence, measured performance, tests and limitations.

| Document | Pack | |
|---|---|---|
| [RPG.md](RPG.md) | `rpg` | statistics, modifiers, ranks, stat profiles |
| [RESOURCES.md](RESOURCES.md) | `resources` | Health, Stamina, Energy and others |
| [EQUIPMENT.md](EQUIPMENT.md) | `equipment` | equipment, crafting, item sets, loot |
| [ADVANCEMENT.md](ADVANCEMENT.md) | `advancement` | advancement tracks, tiers and formulas, equipment attribute scaling, progression resources, services, transfer, resonance, vehicle components, lifecycle, transactions and events, commands, Studio (0.23.0) |
| [COMBAT.md](COMBAT.md) | `combat` | combat and projectiles |
| [VEHICLES.md](VEHICLES.md) | `vehicles` | mounts, vehicles, mechs, ships, drones |
| [EFFECTS.md](EFFECTS.md) | `effects` | appearance effects of equipment, characters, NPCs, companions, mounts, vehicles and mechs: categories, effects and scores, conditions, roles, attachment points, intensity, states, movement and action lines, stacking, combined set and resonance effects, who sees what, display modes and accessibility, customization and unlocks, temporary effects, events, GMCP, Studio (0.24.0; entities 0.25.0) |
| [COMPANIONS.md](COMPANIONS.md) | `companions` | companions, pets and summons: definitions and inheritance, acquisition (taming, capture, eggs, buying, building, contracts, rescue, quests), ownership and capacity groups, care, personality, bond, progression, abilities, evolution, rebirth and ascension, fusion, augmentation and breeding, modes and orders, combat and recovery, summoning, synchronization, mounts, appearance, storage, persistence, events, GMCP, commands, Studio (0.26.0) |
| [PARTIES.md](PARTIES.md) | `parties` | parties: forming, invitations and recruitment, leaders, assistants and succession, organizational roles, party chat with range, plane, instance and blocking rules, history, ready checks and marks, following and moving together, allies and friendly fire, assisting and protecting, reward sharing with contribution tracking and safeguards, loot methods with rolls and reservations, companions, instance interfaces, persistence, events, GMCP, commands, Studio (1.0.0) |
| [APPEARANCE.md](APPEARANCE.md) | `appearance` | attributes and templates, anatomy and body features, generated descriptions, clothing layers and concealment, identity and recognition, introductions, disguises, transformations, modifications, visibility and senses, visible conditions, mounts and vehicles, commands, events, GMCP, Studio (0.22.0) |
| [ECONOMY.md](ECONOMY.md) | `economy` | currencies, coins, the ledger, banks, merchants, regions, taxes, dynamic prices, trading, marketplaces and auctions, businesses, contracts, production, warehouses and freight, trade routes, player banks and loans, tolls (0.21.0) |

## Developing

| Document | |
|---|---|
| [CONTENT_PACKS.md](CONTENT_PACKS.md) | the bundled packs; writing your own; checking packs offline; the DSL |
| [STABILITY.md](STABILITY.md) | what 1.x keeps stable: the pack DSL, script API, events, GMCP, settings, commands, data format |
| [ARCHITECTURE.md](ARCHITECTURE.md) | source layout, main loop, fault isolation, persistence, world model |
| [TESTING.md](TESTING.md) | running and what the suite covers |
| [../CHANGELOG.md](../CHANGELOG.md) | what each version added |
| [../examples/](../examples/) | `dsl_reference.rb` (the whole DSL and every engine event), `vehicles_dsl.rb` |
