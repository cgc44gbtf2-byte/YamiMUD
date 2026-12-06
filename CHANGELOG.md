# Changelog

Each system has its own document in [docs/](docs/README.md), with its design, configuration, measured performance and tests.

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
