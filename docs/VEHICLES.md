# Mounts, Vehicles and Mechanical Entities (0.15.0)

One optional framework for everything that can be ridden, driven, piloted, crewed, operated remotely or left to run by itself: horses, griffins and summoned steeds, motorcycles, jeeps and tanks, mechs, starfighters and capital ships with real interiors, and autonomous drones. The engine defines no kind of vehicle. Categories, scales, movement, crew roles, interiors, sensors, control, damage and power policies, states, blueprints, mount behaviour and autonomy are definitions in content packs, which builders refine as global records in the World Building Studio. Without a pack that declares them the system is dormant: no events, no timers, no combat extension, no room-view hook, and the commands answer "There are no vehicles in this world."

Add `"vehicles"` to `game.content_packs` after `worldkit`, `rpg`, `resources`, `equipment` and `combat`. The example pack's seed area `motorpool` has a stable (a horse; a griffin in the paddock), a garage (motorcycle, jeep, tank), a mech bay (a bare scout-mech frame, a fully armed war mech, parts), a spaceport runway up to the sky and orbit (a corvette with a six-room interior and a hangar bay, a starfighter), a fuel stop, a narrow alley no tank fits, a river nothing drives into, and a patrol drone.

## Contents

- [Model](#model)
- [Relationships: owner, controller, combatant, crew](#relationships-owner-controller-combatant-crew)
- [Statistics and resources](#statistics-and-resources)
- [Components and hardpoints](#components-and-hardpoints)
- [Construction](#construction)
- [Boarding, positions and roles](#boarding-positions-and-roles)
- [Interiors, docking and nesting](#interiors-docking-and-nesting)
- [Movement](#movement)
- [Scale](#scale)
- [Combat](#combat)
- [Damage and destruction](#damage-and-destruction)
- [Power, states and heat](#power-states-and-heat)
- [Sensors](#sensors)
- [Requirements](#requirements)
- [Mounts](#mounts)
- [Autonomy and drones](#autonomy-and-drones)
- [Economy, storage and towing](#economy-storage-and-towing)
- [Players' commands](#players-commands)
- [Staff](#staff)
- [Content-pack DSL](#content-pack-dsl)
- [Policy reference](#policy-reference)
- [Ruby API and events](#ruby-api-and-events)
- [World Building Studio](#world-building-studio)
- [GMCP, MSDP, web client](#gmcp-msdp-web-client)
- [Persistence and migration](#persistence-and-migration)
- [Security](#security)
- [Performance (measured)](#performance-measured)
- [Tests](#tests)
- [Limitations](#limitations)

## Model

A **vehicle** is an independent persistent entity (`YamiMUD::Vehicle`, kind `"vehicle"`), saved in its room's area state under `"vehicles"`. It is never an item and can't be worn, carried or put in a bag. It has an id, a prototype, a name, a category and scale (from its prototype), ownership, a location, its own statistics and resources (RPG library), installed components and cargo (Equipment system: it is a gear holder with a body layout of hardpoints and slots), damage, occupants by position, control, operational states, and a bounded modification history.

A **living mount** is an NPC (`Mobile`) whose prototype has a `"vehicle"` field: it keeps its own life, AI and routines, which pause while it is ridden or held, and it fights, gets hungry and is wounded as itself.

A prototype becomes a mount or vehicle with a `"vehicle"` object (kind `vehicle` for machines; kind `npc` for living mounts):

```json
"vehicle": {
  "category": "mech", "movement": "biped_mech", "power": "reactor", "control": "machine", "damage": "mech",
  "sensors": "combat_suite", "interior": null, "autonomy": null, "behavior": null, "mass": 30000, "cargo": 50,
  "positions": { "pilot": { "role": "pilot", "protection": 0.8, "restraint": true, "eject": true } },
  "price": 60000, "rent": 0
}
```

With `"stat_profile"`, `"layout"` (hardpoints), `"equip"` (components installed when it is made) and `"combat": {"anatomy": ...}` alongside. Every field is validated when the prototype is saved (`Vehicles.check_proto!`); unknown fields, bad requirement strings, seat counts and protection values are refused.

Natures are `biological`, `mechanical`, `supernatural` and `hybrid`. They decide only defaults that make sense of a nature (a biological mount has no power switch and its vital resource is its health; machines are not wounded and their vital is the hull); every rule is otherwise data.

## Relationships: owner, controller, combatant, crew

These are separate and never inferred from each other:

| Relationship | Where it lives | Notes |
|---|---|---|
| owner, co-owners, access list, renter | vehicle `own` | `c:<name>`, `n:<npc id>` or `f:<faction>`; access is per action: `board drive modify cargo park transfer` |
| occupants by position | vehicle `occ` | pilot, driver, rider, gunner, engineer, commander, passenger... (positions name a role and a seat count) |
| controller | vehicle `ctl` and Combat control | the occupant at a position whose role `controls`; one at a time |
| remote operator | vehicle `rem` | controls without being aboard |
| combatant | the vehicle itself | what attacks, defends and is hit (Combat `combatant_of(pilot)` is the vehicle) |
| autonomous AI | autonomy profile and orders | thinks only in `autonomous` mode |

An occupant's own record carries `"aboard": {"v": id, "p": position}` so a restart restores both sides. A controller never lends a vehicle their statistics: only explicit control-policy weights let a pilot's value through (see below).


**Liens (0.21.2).** A vehicle pledged as collateral for a loan from a player bank carries a lien (`own.lien`: the loan and its lender). Its owner keeps every use of it, but nothing can make it change hands: `transfer`, selling it to a dealer, sharing or co-owning, and offering it in a trade are refused, and so is `set_owner` (except the lender taking it on foreclosure, with `force:`). `vehicles.lien(v)`, `set_lien`, `lift_lien` and `trade_in_value(v)` (what a dealer would give: its collateral value) are the API. See [ECONOMY.md](ECONOMY.md#banks-run-by-players).

## Statistics and resources

Machines have **statistic profiles** (RPG library, `stat_profile`): only the statistics and resources a profile lists, with their own starting values and caps. Statistics declared with `scope: :profile` exist only for entities whose profile lists them: no character ever has Reactor Output, and with `exclusive: true` no machine has Strength or Stamina. Profiles say how statistics grow: `training` (characters, mounts), `upgrades` (machines: `progress(..., via: :upgrade)`; training is refused), or `none`.

The example pack's mechanical statistics: Actuator Strength, Mobility, Structural Durability, Responsiveness, Sensor Performance, Energy Efficiency, Reactor Output, Processing Power, Maneuverability, Maximum Speed, Acceleration, Payload, Signature. Its machine resources: Hull, Fuel, Battery, Reactor Energy, Heat, Shield, Oxygen. They are declared `players false` *(0.28.0)*. Before, every player character also had all seven: `resources` listed a Hull and a Fuel gauge, and each vitals update computed them.

**A pilot's attributes never become the vehicle's.** Combat formulas ask for statistics like `strength` or `reflexes`; for a vehicle they read the control policy's weights of the vehicle's own statistics:

```ruby
control_policy :machine do
  stats strength: { actuator_strength: 1.0 },                              # never the pilot's Strength
        speed: { mobility: 1.0 },                                          # never the pilot's Speed
        durability: { structural_durability: 1.0 },                       # never the pilot's Durability
        reflexes: { responsiveness: 0.75, "controller.reflexes" => 0.25 }  # explicitly, a quarter of the pilot's
  movement "controller.reflexes" => 0.002                                  # a skilled driver saves a little fuel
end
```

Resources belong to the entity that spends them. Driving costs the vehicle's fuel or energy, a mount's stamina, never the driver's; a combat action's stamina cost does not apply to a machine at all (and is never moved to its pilot). Mounts' and drones' resources recover by the RPG library's rules; machines refuel and recharge.

## Components and hardpoints

Components are ordinary items (Equipment system) with a `"vehicle"` block in their gear data:

```json
"gear": { "category": "weapon", "slots": [["mech_right_arm"], ["mech_left_arm"]], "durability": 300,
          "weapon": { "class": "autocannon", "profiles": { "shoot": { "rooms": 3, "damage": [30, 50] } } },
          "mods": [], "vehicle": { "kind": "weapon", "size": "large", "mass": 900, "draw": 5, "heat": 4 } }
```

Vehicle data fields: `kind mass power draw heat cooling cargo thrust sensor channel fits size capabilities movement protection life_support shield countermeasure ecm fuel tank interface`. Slots (equipment slots) add `hardpoint`, `size`, `accepts` (component kinds or item categories) and `channel` (the power channel what is installed there draws from); body layouts group them (`mech_frame`, `corvette_hull`...).

A vehicle wears its components: their modifiers are its modifiers (source = the item), so each installed sensor pod raises that one vehicle's Sensor Performance and nothing else. Installing checks the slot, the size, `fits`, mass limits and the power budget (`install` refuses a sensor pod on a frame with no reactor), needs `modify` access, and is recorded in the history. **Engineering totals** (mass, power output and draw per channel, heat and cooling, cargo capacity, thrust, protection) are computed from what is installed.

## Construction

A `vehicle_blueprint` names a chassis prototype, the components to install, and stages. A stage is either a crafting recipe (a real Gear crafting job: station, tools, reservations, timing, outcome) or materials and seconds.

- **Components are checked first.** Before anything is reserved, every component must fit the chassis (a component, of the right kind, in a slot that takes it, using the Studio designer's own checks); a blueprint that can't be built as designed is refused. Power and heat are not a reason to refuse: like any vehicle, the owner balances them later.
- **Materials are reserved, not spent.** A stage's materials are reserved when it starts, exactly the units it needs (stacks are split), with the Equipment System's reservations: they can't be dropped, given, sold, worn or used for anything else. They are consumed only when the stage completes. `construct cancel` (or the system taking a reserved material away: a death, staff) stops the project and gives everything back.
- **Recipe stages follow their own job.** The project stores the crafting job's id and moves on only on that job's `item_crafted`; another craft of the same recipe (yours or anyone's) can't advance it. A failed craft, or a cancelled job, puts the stage back to be tried again.
- **Nothing is lost at the end.** A component that can't be installed when the vehicle is assembled goes to the builder, who is told, and the project records it (`uninstalled`).
- **Crash-safe.** The project and its reservations are saved on the builder; after a restart (or at login) timed stages carry on and a recipe stage whose job finished meanwhile moves on. The vehicle appears and the project is marked done in the same save, so a crash can neither lose a finished vehicle nor build it twice.

`construct <blueprint> | continue | status | cancel | list`.

## Boarding, positions and roles

Positions are data on the prototype (`role`, `seats`, `room` for interior stations, `exposed`, `protection`, `restraint`, `eject`, `requires`, `weapons`, `commands`, `name`). Roles (`crew_role`) give capabilities: `control steer drive pilot ride gunner sensors engineer navigate command medical passenger operate remote cargo comms dock eject`. Commands check capabilities, never vehicle kinds.

Boarding checks, in order: the vehicle is here (or its hatch is), not wrecked, a free seat, the position's and role's requirements, access (`drive` for a controlling seat, `board` otherwise), a living mount's cooperation, and a cancellable `vehicle_boarding` event. Positions with an interior station put you in that room. Several crew act at once: each gunner works the weapons of their own position on their own channel (combat weapon channels: actions on different channels run concurrently, up to the vehicle's channel limit); two gunners at a two-seat turret position take different turrets.

Leaving: `dismount` / `exit` (outside a vehicle, `exit` still lists exits), `eject` (at once, with the eject policy's damage), being thrown by a panicking mount, a revoked controller losing the controls, logging out (seats are kept or released by policy), going link-dead (hold, release or hand over to autonomy).

## Interiors, docking and nesting

A `vehicle_interior` is a template of up to 64 rooms with exits, attributes, a hatch, stations and bays. Each vehicle with an interior gets its own area (`vint_<id>`), built once and saved like any area; its rooms stay where they are and travel **by reference**: whoever is inside a moving ship stays in their room, and the hatch opens onto wherever the ship is. Wrecking a ship moves everyone inside out first, then deletes its interior.

Bays (`capacity`, `max_scale`) take docked vehicles: a docked fighter is in the hangar room and moves with the carrier. Docking refuses a vehicle into itself, into anything it carries (directly or not), into a full bay, or into a bay too small for its scale: **no containment cycles**. `land` / `takeoff` switch to ground or air movement where the movement profile has them.

## Movement

A `movement_mode` says where it goes: terrains (or any), denied terrains, terrain flags, indoors, medium, conditions (`time:night`, `weather:!storm`...), weather speed factors. A `movement_profile` gives a vehicle its modes with time per room, resource cost per room and acceleration, a default mode and the statistic weights that set its speed (its own statistics: a pilot's Speed is never a vehicle's).

A step: the exit exists and is open, its conditions pass, the destination's terrain suits the mode, the vehicle fits (the scale's `room_size` against the room's size, `no_vehicles` rooms, exits with a `vehicle` restriction: `max_scale max_mass modes deny_modes categories`), what it tows fits too, and it can pay. The cost is paid at departure (one RPG operation id), and it arrives after the step's time: base time ÷ (speed toward the throttle × the vehicle's mobility × propulsion power × condition × load × weather), plus terrain and exit delays, bounded by policy. Occupants, cargo, towed vehicles and docked vehicles go with it.

`navigate` plans a route the vehicle can actually take (A* over room coordinates when both ends have them in one area, breadth-first otherwise; bounded by `route.max_nodes` and `route.max_length`) and drives it step by step; a blocked step replans once, then gives up and says why. Before each step, and again when it is complete, it checks that the exit still leads to the room it led to when the route was made, and that this room is still on the map of the player who gave the order (rooms that were not on it when they gave it stay allowed) *(1.1.5)*. A player's vehicle replans only over rooms on their map. It says that it has arrived only at its goal, and a vehicle that was taken somewhere else meanwhile does not follow its old directions from there. A direction typed at the controls moves the vehicle; inside an interior, the interior's own exits are walked.

`route <place>` and `travel <place>` *(1.1.4)* look for the way with the same rules, over places the driver knows, with their modes (`short`, `fast`, `safe`, `economical`), and give it to the autopilot ([Maps](MAPPING.md#vehicles-and-mounts)). With `travel`, tolls, fares and the conditions of a transport service are the traveler's, not the owner's *(1.1.5)*.

## Scale

Size matters only through the scale policy (`vehicle_policy scale: {...}`): a weapon `down` times its damage per rank it is smaller than its target (never below `min_factor`; no immunity unless `immune_ranks` says so), `up` per rank bigger; bigger targets are easier to hit and to detect (`hit_per_rank`, `detect_per_rank`). A component's `size` names the scale it was made for, so small arms on a mech stay small arms. The example: a soldier's sword does ×0.043 damage to a mech; it is never zero.

## Combat

There is no separate vehicle combat engine: vehicles are combatants of the Combat system, which asks a registered extension for vehicle answers (who may act and on which channel, how many channels, the vital resource, the statistic map, scale, damage and hit factors, weapon items, occupants, listeners, defeat, action restrictions, injuries, costs). Mounted, vehicle, mech, aerial, naval and space fights are the same engagements, ranges, projectiles and areas.

- The controller acts through the vehicle; projectiles and hits keep the vehicle as their attacker and the pilot as controller (`act.actor`, `act.controller`).
- `gun <target> [hardpoint] [at <part>]`: a hardpoint weapon on its own channel; turrets work independently. `gun corvette at engines` aims at one part of the target *(1.1.5)*.
- `ram`: a collision (the `ram` combat action if one is defined, else the collision policy: mass and speed, both sides take damage).
- Boarding actions: into an enemy's hatch from alongside.
- `lockon`: sensors lock a contact; aimed attacks at it get the locked bonus, and need no light *(1.1.5)*: a locked target can be fired at in the dark, in fog or in murky water while that sensor reaches it.
- **Shields** *(1.1.5)*: a machine with the resource `shield` loses that before its vital resource, and neither its parts nor its people feel what the shield took. Its strength is the share of power that reaches the channel `shields`; without power it holds nothing. It fills with the power tick when nothing has hit it for `wait` seconds, for `energy` per point. The crew is told, and `vehicle_shield_hit` is sent. Falls, collisions and pressure go past it. Versions before had the resource and its help page, but damage went straight to the hull.
- Component targeting: hits land on anatomy parts (`hit_anatomy :mech` — cockpit, head, torso, reactor, arms, legs), and the components covering that part lose durability.
- **Enclosed and exposed** (0.15.1): someone at a position that isn't `exposed` is out of reach: they can't strike out (only work the vehicle: drive, gun), can't be targeted (attacking them means attacking the vehicle, and an engagement started against them is with the vehicle), and area attacks hit the vehicle, not them (occupant damage policy only). Riders, gunners on open mounts and anyone walking about an interior are exposed. Climbing inside mid-fight hands the fight to the vehicle.
- **Mounted combat** (1.0.0): who fights when someone holds a living mount's reins. Machines (vehicles, mechs) are not affected: their pilots always fight through them. A rider picks a mode with `mounted [auto|rider|mount]`. The choice is kept on the character (prop `mounted_combat`) from mount to mount, and limited to what the mount's control policy allows:
  - **rider**: the rider fights in person. They use their own weapons, martial arts and unarmed blows, spells, skills, statistics and resources, armed or not. The mount carries them and defends itself, but never attacks on its own. Asking for the mount's own attack (a `bite`) is refused with the way out.
  - **mount**: the mount fights with its bite, its hooves and its statistics, whatever the rider holds. Asking for the rider's own spell or kick is refused.
  - **auto** (the default): decided when the fight starts. The rider fights if they hold a working weapon, the mount if not. The choice then holds for the whole engagement: drawing, losing, breaking or mending a weapon never changes who fights. Asking for something only the other one can do hands the fight over. The rider's spells, skills and martial arts (actions that use `unarmed` or `none`) go to the rider, and natural attacks (`natural`) go to the mount. An action may name its side outright (`combat_action ..., mounted: :rider | :mount | :active`). Switching a mode mid-fight hands over too; switching to `auto` keeps whoever is fighting.

  Every change of who fights is a hand-over (`Combat#hand_over`, see [COMBAT.md](COMBAT.md)). It happens whole or not at all:
  - what the old combatant had queued or was still preparing is cancelled, with its refund policy; a blow already being delivered finishes;
  - the new one takes up its opponents and target at the same distance;
  - the new one waits out the old one's recovery, plus the switch itself (`mounted_switch_delay` in the control policy, default 0.5 seconds);
  - cooldowns running on the old one hold for the new one for the rest of that fight;
  - in turn-based fights the switch uses the old one's turn, and may only happen on it;
  - statistics, resources, cooldown records, injuries and abilities stay each one's own.

  A hand-over is refused, with everything left as it was (who fights, targets, engagements, queued actions, the chosen mode), in these cases: while either is grappling, when the one taking over is in no state to fight, when it isn't the fighting one's turn, or when the rules forbid the new one taking up one of the opponents (PvP, for instance). In auto, the requested spell, kick or bite is checked first for cooldowns, costs, weapons, reach and target. A request that would fail changes nothing and cancels nothing. When the rider takes the reins mid-fight, whoever was fighting hands over to the one the mode names (an auto rider already fighting on foot keeps fighting in person). If that hand-over is refused, the one already fighting goes on, in every mode. In rider or mount mode the switch the mode asks for is tried again with the rider's next order, and dropped when the engagement ends. When the rider lets go (dismounting, or a forced dismount: thrown, knocked out, killed), a mount that was fighting for them hands the fight back if they can take it. A rider who is knocked out takes nothing up. The mount's orders are cancelled either way.

  Rider and mount keep one place in the fight. They flee together on the mount's legs (its statistics decide the getaway), disengage together, and close or open distance together.

  A game sets the modes per control policy: `configure_control_policy :mount, mounted_modes: %w[rider mount], mounted_combat: :rider`. `mounted_modes` lists those allowed (default all three) and `mounted_combat` is the default one. Both are checked in packs and in Studio records. The older `rider_weapons: false` still means mount only.

  The Studio's control-policy list shows the settings. Its live vehicle table shows, for a ridden mount, the rider's mode and who is fighting.
- **Breaking off** (0.15.1): a vehicle fighting someone in the same room can't simply drive away; `flee` (combat's flee rules and roll) takes it out through an exit it can actually use, with everyone aboard. Pursuit by an autonomous vehicle moves it the same way.
- **A pilot knocked out or killed** lets go of the controls (the seat is kept); `pilot` takes them back once able. A dead pilot is moved on by the death policy and leaves the vehicle.

### On water, in the air, in space (1.1.5)

A vehicle whose prototype names a hull, life support or a drive in `props.environment` is also a vessel: [ENVIRONMENTS.md](ENVIRONMENTS.md#vessels) has depth and weather limits, flooding and sinking, air and pressure in each compartment, airlocks, aircraft, orbits and jump drives. The vehicle itself stays what this document describes. Two things of it changed for all vehicles:

- A vehicle changes its movement mode by itself when the next room needs another one it has (`mode_into`): a submarine dives, a shuttle leaves the air. Routes work out each step's time with that mode.
- `vehicle_throttled` is sent when somebody changes the throttle.

## Damage and destruction

A `damage_policy` turns component condition into function: per part, below a condition percentage, disable capabilities, disable hardpoints, keep a share of mobility or sensors, leak resources, add heat, set a state, and tell those aboard. It is evaluated when something changes, never per tick. Repairs (at a `repair` or `shipyard` room, a `stable` for mounts) restore the hull for a fee and mend components through the Equipment system.

**Occupants are hurt only through explicit rules** (`occupants`): penetration share, cockpit share when a cockpit part is hit, impact share for a single hit of at least `impact_at` of the hull's maximum (halved with restraints), decompression for those inside, each less the position's protection. With all of them at zero nothing ever reaches the crew. Machines are not wounded (no bleeding); living mounts are.

At zero hull a machine is **wrecked**: autopilot stops, power goes, occupants eject (positions with `eject`) or climb out, those inside are moved out, its interior is removed, cargo is dropped or destroyed by policy, tows are released, and the wreck stays (salvageable) unless the policy removes it. A living mount dies like any NPC after throwing its riders. Destroying a vehicle entity in any other way frees everyone aboard first.

## Power, states and heat

A `power_system` names its resource (fuel, battery, reactor energy, mana...), heat resource, channels (`propulsion weapons shields sensors life_support systems`), default allocation, overheat and shutdown thresholds and a base drain. Powered vehicles have one scheduled power tick each (policy `power.tick`, 2 s): the drain, leaks, heat against cooling, overheating and emergency shutdown. `power <channel> <percent>` reallocates; a channel's share scales what it feeds (propulsion speed, weapon damage).

`vehicle_state`s (`powered_off`, `operational`, `moving`, `overheated`, `emergency_shutdown`, `hull_breach`, `immobilized`, `destroyed`...) have priorities, restrictions (`move attack sensors power all` or any capability), statistic modifiers (source `vstate:<id>`), drains, durations and follow-up states, and exclude each other.

## Sensors

`sensor_type`s detect natures through a medium up to a range in rooms, with acquisition, lock time, through-walls and what counters them (`ecm`); a `sensor_profile` gives a vehicle its sensors. A sweep (`sensors`) is bounded (`sensors.max_rooms`) and scales detection by signature and scale; stealth and ECM components reduce it. A pilot's Perception never extends range: sensor performance is the vehicle's statistic. Sensors detect, they don't recognise (0.22.2):

- **Display:** vehicles show by type. People and creatures show as the reader sees them at that distance, or as "a life sign" or "a contact" when unseen.
- **Targeting:** `lockon` and `gun` match what the screen shows (`lockon 2.life`), never a name the crew member hasn't learned.
- **Crew lists:** the vehicle's crew list and `Char.Vehicle` name people as each reader knows them; an offline crew member is "someone (away)".

See [APPEARANCE.md](APPEARANCE.md).

## Requirements

Requirements are data, classless: `stat:reflexes>=20`, `flag:licensed`, `item:area:key`, `faction:guild>=10`, `quest:flight_school`, `proficiency:piloting>=3`, `skill:x>=n`, `interface:neural`, `resource:stamina>=10`, `license:x`, `role:builder`, `nature:biological`, `condition:x`. Kinds a pack wants to answer itself use `vehicle_requirement(:kind) { ... }`. They apply per prototype capability (`requires: {control: [...]}`), per position, per role and per blueprint.

## Mounts

A `mount_behavior` gives a living mount its temperament, taming difficulty, foods, hunger and fatigue resources, trust, loyalty and fear (with gains, decay and starting values), how often it refuses, independence, whether it fights and when it flees. An untamed animal shies away (`tame` first: a tamed mount becomes the tamer's); a mount may refuse a rider or balk at a step (cooperation: refusal less trust, training and loyalty to its tamer, more with fear, hunger and fatigue; `vehicle_formula(:cooperation)` adjusts it); hurt enough it panics, throws an unrestrained rider and bolts. `feed` raises trust and restores hunger. Its own AI and routines pause while it is held.

## Autonomy and drones

Control modes: `manual`, `assisted`, `autonomous`, `remote`, limited by the vehicle's `autonomy_profile`. Only vehicles in autonomous mode have a think task (bounded by `autonomy.max_active`). Orders: `hold follow escort pursue patrol guard return wander` (those a profile allows), given by anyone with `drive` access or the `command` capability; a vehicle low on its profile's resource (`return_at` %) goes home. In combat the combat AI decides. `remote <vehicle>` operates it from elsewhere (as if at the controls); `remote release` hands it back to its autonomy.

## Economy, storage and towing

Dealers are shops whose `sells` lists vehicle prototypes (`vehicle buy`, `vehicle rent <x> <days>`; delivered to the shop's `delivery` room), and shops that `buys: ["vehicles"]` buy them back (`vehicle sell`: price × `economy.sell_factor` × condition). Purchases are all-or-nothing and audited; vehicles are registered (`V-xxxxxx`), and ownership can be shared (`vehicle share <who> <access>`), revoked, transferred or held by a faction. Garages, stables, hangars and shipyards store vehicles (`park`, `park out`); fuel stops and charging stations refuel (`refuel`, `recharge`, free or at `fuel_price`), and cans refuel anywhere. Vehicles with `tow` can tow `towable` ones (`tow <vehicle>`, `tow release`). Wrecks can be salvaged.

## Players' commands

None of these can be abbreviated, so no existing command's short form changes.

| Command | |
|---|---|
| `mount`/`ride <x> [position]` | get on and take the reins / controls |
| `board`/`embark <x> [position]` | get aboard (passenger, or a named position) |
| `pilot`/`drive [x]` | take the controls (aboard: move to a free control position) |
| `dismount`/`disembark`/`exit` | get off or out (`exit` outside anything lists exits) |
| `look outside` | from inside a vehicle's interior, the room it is in |
| `eject`/`bail` | out at once |
| `start`/`ignition`, `powerdown`/`shutoff` | power up / down (`shutdown` is the server command; also `vehicle shutdown`) |
| `accelerate [percent]`, `brake` | throttle |
| `steer <dir>` or a plain direction | one step |
| `navigate`/`autopilot <room ...> \| stop \| resume` | routes and waypoints |
| `dock <carrier>`, `undock`, `land`, `takeoff` | carriers and flight |
| `sensors`, `lockon <contact>` | sensors |
| `gun <target> [hardpoint] [at <part>]`, `ram <target>` | vehicle weapons and collisions (and every combat command, through the vehicle) |
| `vehicle [status \| history \| mode <m> \| move <mode> \| list \| buy \| rent \| sell \| share \| revoke \| transfer \| register \| repair \| salvage \| shutdown]` | the vehicle |
| `crew [position]` | who is where; change position |
| `cargo [put \| get <item>]` | the hold |
| `refuel [resource] [can]`, `recharge` | fuel and charge |
| `install <component> [slot]`, `uninstall <component>`, `components`, `diagnostics`, `power [channel percent]` | engineering |
| `tow <vehicle> \| release`, `park [out]` | towing, storage |
| `tame`, `feed <mount> <food>` | mounts |
| `order <vehicle> <order> [whom \| rooms...]`, `remote <vehicle> \| release` | drones and remote operation |
| `construct <blueprint> \| continue \| status \| cancel \| list` | building |

## Staff

`vehicleadmin`/`vadmin [list | show <id> | spawn <prototype> | owner <id> <player|none> | repair <id> | wreck <id> | destroy <id> | power <id> on|off | stats]` (builders), audited. `spawn` needs builder rights over both the prototype's own area and the room it appears in (admins: anywhere), as `spawn` does.

## Content-pack DSL

Every kind has `<kind>`, `configure_<kind>` and `remove_<kind>`: `vehicle_scale`, `vehicle_category`, `movement_mode`, `movement_profile`, `crew_role`, `vehicle_interior`, `sensor_type`, `sensor_profile`, `control_policy`, `damage_policy`, `power_system`, `vehicle_state`, `vehicle_blueprint`, `mount_behavior`, `autonomy_profile`; plus `vehicle_policy`, and hooks `vehicle_formula(:move_time | :occupant_damage | :cooperation | :sensor | :fuel)`, `vehicle_requirement(:kind)` and `on_vehicle_event(:name)`. Statistics and resources come from the RPG DSL (`statistic ..., scope: :profile`, `stat_profile`, `rpg_resource`), slots and layouts from the Equipment DSL (`equip_slot ..., hardpoint: true, size:, accepts:, channel:`, `body_layout`), anatomies and weapons from Combat (`hit_anatomy`, `weapon_class`). See `content/vehicles/pack.rb` and [examples/vehicles_dsl.rb](../examples/vehicles_dsl.rb) (a fantasy war elephant and a rune golem, a carrier interior with a 12-fighter deck, sentry drones, a staged blueprint with a crafting stage, policies, configure/remove, and every hook).

## Policy reference

`vehicle_policy` (merged over these defaults):

| Key | Default | |
|---|---|---|
| `scale` | `down 0.35, up 1.0, min_factor 0.01, immune_ranks 0, hit_per_rank 0.04, hit_max 0.25, detect_per_rank 0.08, conceal_per_rank 0.08, default "human"` | size rules |
| `occupants` | `penetration 0, cockpit 0.25, impact 0.1, impact_at 0.2, exposed 1, protection 0.8, fire 0, decompression 0, resource "health"` | the only ways vehicle damage reaches people |
| `movement` | `time 3, min_seconds 0.3, max_seconds 60, accel 0.34, min_speed 0.25, load 0.5, condition 0.5` | step timing |
| `route` | `max_nodes 5000, max_length 200` | route search bounds |
| `control` | `restore "restore", linkdead "hold", release_on_logout true` | seats over logouts, restarts, link death |
| `power` | `tick 2.0` | seconds between power ticks |
| `vital` | `"hull"` | machines' vital resource |
| `sensors` | `max_rooms 12, lock 2.0, acquire_ref 0.5` | |
| `shield` | `resource "shield", share 1.0, regen 0.02, wait 10, energy 0.2` | what a shield takes of a blow, what it regains a second (share of its maximum), after how long, and for how much energy a point; `resource: false`: none *(1.1.5)* |
| `autonomy` | `interval 3, max_active 5000` | think interval and cap |
| `collision` | `damage 1, mass_ref 1000, self 0.5` | ramming without a `ram` action |
| `channels` | `max 4` | concurrent weapon channels |
| `history`, `protocol_interval`, `interior_prefix`, `registration`, `rent`, `storage`, `economy`, `boarding`, `eject`, `behavior`, `commands` | | see `lib/yamimud/vehicles/schema.rb` |

## Ruby API and events

`api.vehicles` (Vehicles::System): `vehicle(id)`, `vehicles`, `controllable?`, `spec`, `board`, `leave`, `eject`, `controller`, `vehicle_of`, `position_of`, `occupants_of`, `drive`, `navigate`, `find_route`, `relocate`, `power_on`, `power_off`, `set_state`, `restriction`, `install`, `uninstall`, `engineering`, `components`, `dock`, `undock`, `scan`, `lockon`, `gun`, `ram`, `wreck!`, `set_owner`, `share`, `order`, `set_mode`, `tame`, `feed`, `start_project`, `preview`, `payload`, `summary`.

Events (`vehicle_<name>`): `boarding` (cancellable), `departing` (cancellable), `boarded`, `left`, `moved`, `route_set`, `route_done`, `route_failed`, `powered`, `state_changed`, `refuelled`, `docked`, `undocked`, `destroyed`, `owner_changed`, `bought`, `rented`, `sold`, `tamed`, `fed`, `ordered`, `mode_set`, `remote`, `locked`, `rammed`, `constructed`, `construction_started`, `construction_stage`, `construction_cancelled`. `departing` carries `plan`, `by` (whoever steers by hand) and `ordered_by` (whoever sent the autopilot with `travel`). `route_failed` carries `reason`, `navigator` and `journey`; a handler that finds another way calls `e.cancel!`, and the occupants are not told that the autopilot gives up *(1.1.5)*.

## World Building Studio

The **Vehicles & Mounts** tab:

- **Designer**: every vehicle definition as global records in the geography draft, so drafts, review, publishing, revisions and rollback are the Drafts tab's; the vehicle prototypes with a link to preview each.
- **Vehicle preview**: pick a vehicle prototype, list components by slot and a would-be pilot's statistics, and see effective statistics (base and component changes), resources, power output and draw per channel, mass, heat and cooling, cargo, thrust, shield and armour, movement per mode (seconds per room at full throttle, cost, terrains, indoors), damage effects per part and what a person-scale weapon does under the scale policy, positions and capabilities, free slots, **weapon compatibility** (every weapon component: which slots it fits, which are free now), what combat reads from the vehicle and from the pilot, and the interior; against the live or the draft definitions. Previews are computed from data only: nothing is spawned or saved.
- **Live** (admins): every vehicle, where it is, its owner, state and crew; restoring one is audited.

Routes: `GET /api/vehicles/defs`, `POST /api/vehicles/preview`, `GET /api/vehicles/live`, `POST /api/vehicles/restore`.

## GMCP, MSDP, web client

`Char.Vehicle` goes only to those aboard (and a remote operator), coalesced every `protocol_interval` and only when it changed: id, name, category, scale, nature, state, states, mode, movement, throttle, speed, moving, position, controlling, resources, power allocation, crew, components (slot, name, kind, condition), cargo count, disabled systems, lock, weapons, combat, route length; `{"id": null}` when you leave. MSDP: `VEHICLE`, `VEHICLE_STATE`, `VEHICLE_SPEED`, `VEHICLE_HULL`, `VEHICLE_POSITION`. The web client shows a vehicle line while you are aboard. Room views list vehicles and riders ("Aria is here, riding a chestnut horse.").

## Persistence and migration

A vehicle is saved once, in its room's area state, with its components and cargo inside it, its statistics, resources, ownership, occupants, history and states. Interiors are areas. Occupants carry `aboard`. Loading registers vehicles with `on_conflict: :dedupe`, so a vehicle written in two places by a crash between two area saves comes back once (tested); the index is rebuilt from what is loaded, and the seats and NPC crews are reconciled. Copyover and restarts resume power ticks, routes, autonomy and state expiries.

Restarts (0.15.1): a step under way when the server stopped is not resumed (the vehicle is where it was, at rest); an autopilot route resumes from where the vehicle is (a step leaves the route only on arrival), after checking that its directions still lead there *(1.1.5)*; movement operation ids are unique across restarts; remote control by a character ends with their session (the vehicle returns to its autonomy; through a copyover, where the session carries on, it is kept), an NPC operator resumes. A wrecked carrier puts its docked vehicles outside with their crews still aboard, and moves whatever lay in its rooms out with them.

Crash recovery (0.15.4) is tested against the real launcher killed with SIGKILL (`test/integration/test_vehicle_crash.rb`), with a carrier and a fighter docked in its bay, a jeep driving a route, a drone under remote control and a vehicle being built with its materials reserved. Afterwards, read from the data files and through commands: nothing is saved twice (vehicles, components, materials); the fighter is still in the carrier's bay; the route carries on; remote control has lapsed and can be taken again; the reserved materials are still reserved and the build finishes exactly once, consuming them. A driver in an outside seat (a jeep, a motorcycle) whose session went down with the server is treated as having logged out at that moment: they step off where they were saved, and the vehicle's crew list and their own link agree; occupants inside an interior stay aboard. A second test kills the server the moment a build finishes: one vehicle, no materials returned or still reserved.

Copyover (0.15.5) is tested the same way with the same world in play (`test_vehicles_in_play_survive_copyover`). A copyover saves everything first and the players' connections carry on, so more survives than a crash: the driver stays aboard and at the controls and travels on with the route; cargo, docking and reservations are intact; remote control by a character comes back with their session (the link waits through the boot; if the session doesn't return with the copyover, e.g. a TLS connection that must reconnect, it lapses when boot completes); construction resumes and finishes once (timed stages resume for restored players as at login).

Schema **7 → 8** (`Migrator::MIGRATIONS[7]`): nothing older is rewritten; the bump stops older engines from loading these files and silently dropping vehicles and everything inside them.

## Security

No Ruby from builders or players: everything builders set is validated data (records, prototype fields, requirement strings with a fixed grammar). Ownership and access are checked on every action; installing, repairing, selling, transfers and staff actions are audited. Commands work by capability, never by trusting a vehicle kind. GMCP data goes only to those aboard. Route search, sensor sweeps, interiors (64 rooms), bays, positions (64), seats, history, stages and requirement lists are bounded.

## Performance (measured)

`bench/vehicles.rb` on the build machine (Intel Xeon @ 2.10 GHz, 2 vCPUs, Ruby 3.3.6), a generated 100 × 100 road grid (10,000 rooms) with the default packs; the game pulse (scheduler and combat timeline every 20 ms) run in-process. Re-measured for 0.15.4 (the files carry `"version": "0.15.4"`; see bench/results/README.md for the commands). Results: `bench/results/vehicles-0.15-*.json`.

| | 1,000 active | 100 active | no vehicles pack |
|---|---|---|---|
| vehicles in the world | 11,271 (10,000 persistent) | 10,136 (10,000 persistent) | 0 |
| driving on autopilot / drones / ships with crews | 800 / 200 / 20 | 80 / 20 / 5 | |
| mechs fighting (duels + soldier vs mech) | 250 | 30 | |
| movement steps per second | 1,202 | 127 | |
| vehicle hits per second | 134 | 15 | |
| CPU (of one core) | 67% | 10% | 0.5% |
| pulse p50 / p90 / p99 / max | 9.4 / 47 / 156 / 414 ms | 0.19 / 5.8 / 24 / 55 ms | 0.05 / – / 0.17 / 2.3 ms |
| GC during 30 s | 66 runs, 2.4 s | 16 runs, 0.23 s | |
| RSS booted → loaded → steady | 151 → 201 → 236 MB | 151 → 183 → 192 MB | 156 → 157 MB |
| snapshot (everything) / data on disk | 775 ms / 11.7 MB | 397 ms / 8.2 MB | |
| cold reload | 2.1 s, 11,272 vehicles and 6,280 components back, 0 duplicates | 1.3 s, 0 duplicates | |

Micro-latencies (both runs agree): board + leave 0.09–0.16 ms, plan a step 0.06–0.10 ms, relocate 0.05 ms, a `Char.Vehicle` payload 0.03 ms, engineering totals 0.05–0.06 ms, a Studio preview 0.17–0.28 ms, a gunnery declaration 0.04–0.06 ms, a route of 20 rooms 0.27–0.38 ms (A*), a sensor sweep 1.0–1.3 ms, moving a vehicle with 2,000 cargo items 0.5 ms (contents move by reference).

Run to run on this machine (a shared VM), the 1,000-active figures moved by a few percent between the 0.15.0 and 0.15.4 runs (CPU 68% → 67%, p99 135 → 156 ms, max 343 → 414 ms); the tail is the noisiest number.

What these say:

- **Persistent vehicles cost memory, not time**: 10,000 parked vehicles add about 17 MB and nothing per tick (no world scans; powered vehicles have one timer each, moving ones one step, thinking ones one think task).
- **100 active** vehicles plus 10,000 persistent ones fit easily: 10% of a core, p99 24 ms.
- **1,000 active** vehicles all driving continuously at about a room a second (1,200 steps/s) plus 250 mechs in combat use two-thirds of one core, with p99 pulses of about 150 ms. That workload is far above what players produce (vehicles move when someone drives them), but on the target server (2 vCPUs, the game loop on one) it is the practical ceiling: pulse spikes come from bursts of arrivals and GC (2.4 s of 30 s).
- Before route search was rewritten as A*, route planning in this grid took 12 ms per route and dominated the run (6.3 of 15 s); now 0.3 ms.

Estimates, not measured: a live server with these numbers also spends time on networking and on players' sessions; the 0.14 capacity measurements (docs/CAPACITY.md) cover those separately. Interiors at much larger scale than 20 ships × 6 rooms were not measured.

## Tests

`test/unit/test_vehicles.rb` (52 tests), `test/integration/test_vehicles.rb` (Telnet/GMCP and Studio over HTTP) and `test/integration/test_vehicle_crash.rb` (SIGKILL of the real launcher with vehicles in play), on both reactors. The required properties, each a test:

- independent statistics, upgraded not trained; pilot attributes never modify structural attributes (and combat reads the vehicle's own statistics, with only explicit controller weights); changing pilots doesn't reset vehicle attributes or resources;
- crew operate separate systems (two gunners, two turrets, two channels, at once); components affect their host independently (and only it); damaged components produce restrictions (disabled hardpoints, lost mobility, immobilized);
- resources consumed by the correct entity (fuel, a mount's stamina; combat costs never fall on the pilot);
- occupants damaged only through explicit policies (none from a torso hit, the cockpit share from a cockpit hit, none at all when the policy says so);
- cargo and occupants move with vehicles (and people inside an interior stay in their rooms while it flies);
- projectiles and hits keep the originating combatant (the mech) and its controller;
- terrain and exit restrictions (exit scale limits, room size, road vs off-road, rivers, flight into buildings);
- destruction resolves occupants and cargo safely (ejection, interiors emptied and removed, cargo dropped);
- nested vehicles can't form cycles (itself, its own carried vehicle, full and too-small bays);
- ownership and control enforced (boarding, driving, installing, transfers, revocation, one controller);
- save and reload without duplicates, and a vehicle saved in two places restored once; migration 7 → 8; SIGKILL with vehicles in play and right after a build finishes; a copyover with vehicles in play;
- mounts (taming, feeding, held AI), drones (follow, low battery return, remote control), dealers, renting, parking, selling, construction from a blueprint (reservations, cancelling, a material taken away, recipe stages by job id, components refused or handed back, a restart mid-build), autopilot routes, towing, records validation, prototype validation, the DSL examples loading as a pack, commands, room views, GMCP audience; the system dormant without a pack.

## Limitations

- Route planning is by steps (rooms), not by travel time; A* with coordinates assumes exits move one coordinate step, and otherwise falls back toward breadth-first (still a valid route, not always the fastest).
- Space and air are modes of movement over rooms (sky, orbit), not a separate coordinate space, by design (the room/exit architecture is kept).
- Fuel and charge prices are per room; there is no fuel-market simulation.
- Mount cooperation, ramming and occupant damage are policy formulas, not physics.
- The Studio previews vehicles from prototypes and definitions; editing prototypes is still done in the Objects and NPCs editors.
