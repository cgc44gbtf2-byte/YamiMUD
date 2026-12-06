# Release notes

## 0.15.0 — Universal Mount, Vehicle and Mechanical Entity System

New, optional (pack `vehicles`; nothing changes for worlds without it). See [VEHICLES.md](VEHICLES.md).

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
- 36 player commands (with aliases for the names in the spec) and `vehicleadmin` (see VEHICLES.md#players-commands); none abbreviable; `exit` outside a vehicle still lists exits.
- `Char.Vehicle` GMCP (change-only, only to those aboard), MSDP `VEHICLE*`, a web-client vehicle line, room views with vehicles and riders.
- Studio **Vehicles & Mounts** tab: designer through the geography draft, vehicle preview (statistics, power, mass, movement, armour, weapon compatibility, cargo, pilot contribution) computed from data, live view for admins.
- DSL: every kind with `configure_` and `remove_`, `vehicle_policy`, `vehicle_formula` (move_time, occupant_damage, cooperation, sensor, fuel), `vehicle_requirement`, `on_vehicle_event`; `api.vehicles`, `api.weather`.

**Persistence**
- Schema 7 → 8. Vehicles registered with dedupe on load (a vehicle saved in two places comes back once), seats and NPC crews reconciled, power ticks, routes, autonomy and states resumed after restarts and copyover.

**Measured** (bench/vehicles.rb, 2 vCPUs): 10,000 persistent + 100 active vehicles 9.5% of one core, pulse p99 16 ms; 10,000 + 1,000 active (1,200 steps/s, 250 mechs fighting) 68%, p99 135 ms; reload of 11,272 vehicles with no duplicates. See VEHICLES.md#performance-measured.

**Tests**: 43 unit tests and 2 integration tests for the milestone, covering every required property. Full suite: 523 runs, 8,406 assertions, 0 failures on both the epoll and the select reactor; the existing tests pass unchanged except one migration expectation made relative to `Migrator::CURRENT`.

## Earlier versions

0.14.0 combat, 0.13.0 equipment, 0.12.0 resources, 0.11.0 statistics, 0.10.0 the Studio, 0.9.0 autonomy, 0.8.0 gameplay, 0.7.0 world building: see the README status line and the docs of each system.
