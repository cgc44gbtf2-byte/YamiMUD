# Environments: water, air and space

What a place is like to be in, how one gets about there, what it does to people without protection, and what a ship's hull keeps out. One framework (`engine.environs`, `lib/yamimud/environs/`) for land, water, the deep, the air, orbit and space. New in 1.1.5.

There are four packs. `environments` has the kinds of places, the ways of moving and what places do. `aquatic`, `aviation` and `space` add content on top of it: ground, skills, equipment, vessels, creatures and a demonstration area each. They do not need one another; a game may have only the sea.

| You want to | Read |
|---|---|
| see it work | [The demonstration areas](#the-demonstration-areas) |
| play | [Commands](#commands), and in the game `help environments`, `help swimming`, `help sailing`, `help flying`, `help spacecraft` |
| build a lake, a mountain, a moon | [Places](#places), [Building a coast, step by step](#building-a-coast-step-by-step) |
| add the packs to a world that exists | [Older areas](#older-areas) |
| change the rules | [Configuration](#configuration), [Definitions](#definitions) |
| build vessels | [Hulls](#hulls), [Life support](#life-support), [Airlocks and bulkheads](#airlocks-and-bulkheads), [Aircraft](#aircraft), [Spacecraft](#spacecraft), [Long ways](#long-ways) |
| write a client | [GMCP](#gmcp) |
| know what it cannot do | [Limits](#limits) |

## How it fits together

Nothing here is a second engine. The parts the game already has do the work:

| Part | Who does it |
|---|---|
| what a place is like | room attributes and their inheritance ([WORLD_BUILDING.md](WORLD_BUILDING.md)); the kind of place is the room's map layer ([MAPPING.md](MAPPING.md#layers-and-terrain)) |
| going from room to room | `World::Movement`, exits and their authorization; it asks here whether one can, and what it costs |
| what a place does | resources, modifiers and combat states |
| what protects | equipment, skills, transformations, spells |
| ships, aircraft, spacecraft | vehicles ([VEHICLES.md](VEHICLES.md)): their hull resource, parts, power, crew, rooms and autopilot |
| airlocks and bulkheads | ordinary doors |
| fighting | combat ([COMBAT.md](COMBAT.md)); it asks what the surroundings make of a weapon |
| ferries, shuttle flights | transport services ([MAPPING.md](MAPPING.md#transport-services)) |

Without definitions the system is dormant: attributes such as `gravity` are shown on maps and do nothing. With them, an ordinary place costs one lookup per step, and nobody in it is ever looked at again.

## Places

A room's **kind of place** is its map layer. Each kind has a **medium**, which is what surrounds one:

| Medium | Kinds (map layers) | |
|---|---|---|
| `ground` | `surface`, `building`, `subterranean`, `vehicle` | one stands on something |
| `water` | `water_surface` | one swims, or is aboard something that floats |
| `underwater` | `underwater` | one dives |
| `air` | `atmosphere` | one flies, or falls |
| `space` | `orbit`, `space` | no weight, no air |

What holds in a room comes from these, the later one winning:

1. what is normal: 15 °C, 1 atm, 100 % oxygen, 1 g, no radiation, no poison;
2. its kind of place (`environment_type`), e.g. space has no pressure and no oxygen;
3. its atmosphere (`atmosphere`), if it has one;
4. what the room, its area and its zones set as attributes;
5. weather and season, under the open sky, where the builder set a climate;
6. inside a vehicle with a hull or life support, the vehicle.

The attributes, all optional, all inherited from area and zones unless noted:

| Attribute | |
|---|---|
| `map_layer` | the kind of place. Many terrains bring one (`open_sea`, `reef`, `low_orbit`) |
| `atmosphere` | the id of an `atmosphere` definition |
| `temperature` | °C. A `climate` adds season and weather |
| `pressure` | atmospheres. Under water the depth adds 0.1 per meter, unless the room sets it |
| `oxygen` | percent of normal. Below 75 the air is thin, below 40 it does not keep one alive. Under water it is what creatures with gills breathe |
| `gravity` | 1 is normal, 0 none |
| `radiation` | 0 none; 10 is dangerous within minutes, 50 within seconds |
| `toxicity`, `corrosion` | 0 to 100: poison in the air or water, and how strongly it eats at skin |
| `water_depth` | meters: at the surface how deep the water is, under water how deep one is |
| `current` | direction and strength, `north 3` |
| `waves` | meters |
| `salinity`, `turbidity` | salt (35 is the sea), and how cloudy the water is (0 to 100; it shortens sight and sensors) |
| `wind` | where it pushes to, and km/h: `west 40`. Weather adds to it |
| `humidity` | percent (told, nothing else) |
| `elevation` | meters; in the air the height, for height limits |

**Room flags:** `air_station` (tanks are filled here), `handholds` (one can move without weight), `airlock`, `decontamination` (radiation and poison wear off), `runway`, `landing_pad`, `hangar`, `slipway`, `shipyard`, `dock`, `jump_point`, `bed`. The flag `no_vehicles` and the vehicle limits of exits work as ever.

Transitions are exits. A beach has an exit to the water, the water an exit `down` to the reef. Every rule about exits holds: doors, tolls, access, requirements, private property.

### Older areas

Adding the pack must not begin to drown people in a flooded cellar they have walked through for a year. When environments meet a world for the first time, every area that was there before **stays as it was**: each of its rooms counts as ordinary ground. Areas that come with the packs, and areas made later, are not concerned.

- `environment areas` (admin) lists the older areas, with what would be unusual in them.
- `environment areas on <area>` switches one on, `environment areas on all` all, `off` back again.
- The Studio has the same under *Water, Air & Space → Live*.

The list is kept in `world/environments.json` and never changes by itself.

Even where environments apply, an ordinary room does nothing to anybody: exposures begin only beyond limits that a normal room does not reach (for example −5 °C without shelter, 5 atm, 0.4 of normal oxygen).

## Moving

A **movement capability** is a way of getting about: walking, running, crawling, climbing, swimming, diving, walking on water, flying, hovering, gliding, burrowing, weightless maneuvering, walking with magnetic boots, teleporting. A pack can add more and change these.

- Everyone has the plain ones. The others come from a flag of the same name, equipment (`grants`), a trait (gills, wings, training), a transformation, a combat state (a flying spell), a room (handholds), or a script (`api.environs.grant`).
- In water, air and space one needs a way that fits. If there is none, the step is refused, with the reason: too deep, too high, too heavily loaded, no swimming ability.
- The fastest way that fits is taken. `gait` lists the ways one has; `gait run` prefers one, `gait normal` goes back.
- A way has a speed, costs per step, a skill that makes it faster, a greatest depth or height that grows with a skill, limits of pressure, gravity and load.
- The capability `satisfies` tags, so an exit that `requires` climbing or flight is open to somebody who can.

**What moves one who does nothing:** without ground, something that flies or a hold, one falls, a room a second, and lands hard. In water one floats or sinks, by what one weighs, wears and carries. Currents of strength 3 and more carry off whoever floats still. None of this goes through a closed door or into a place one may not enter, and none of it costs stamina or tolls.

**Weight** follows gravity: on a moon a load weighs a sixth. The mass of things stays as it is, and so do a character's statistics; effort, speed, falls, blows and recoil are worked out from the gravity of the place (`gravity_profile`).

## What places do

An **exposure** is one thing a place does. Each begins when its conditions hold, after an optional delay, and goes through stages: words, spent resources, weaker statistics, damage. It ends when the person is out of it or protected.

| Exposure | When | Against it |
|---|---|---|
| Drowning, suffocation | nothing to breathe: first the resource *Breath* runs out, then health | air: a tank, a rebreather, gills; `diving` gives more breath |
| Thin air | oxygen between 40 and 75 % | an oxygen mask |
| Vacuum | under 0.15 atm | a closed suit |
| Pressure | over 5 atm | a diving suit, training |
| Decompression sickness | coming up too fast from a depth | stops on the way; `surface` goes one room at a time, `surface fast` does not |
| Cold, cold water, heat | under −5 °C, under 8 °C, over 42 °C | clothing: `protects: { cold: 30 }` moves the limit by 30 degrees |
| Radiation | builds up, and wears off slowly | shielding: `blocks: { radiation: 0.8 }` keeps out 80 % |
| Poison, corrosion | `toxicity`, `corrosion` | a mask, a suit |
| Heavy gravity | over 1.6 g | training, a species from a heavy world |
| Treading water | swimming in deep water; when stamina is gone, one goes under | `float`, a life vest |

**How far it may go** is one setting for the game, `environments.severity`, and `severity` of a single exposure; the milder one counts:

| | words | spent resources, weaker statistics | damage | death |
|---|---|---|---|---|
| `warn` | yes | | | |
| `penalty` | yes | yes | | |
| `damage` | yes | yes | yes, never the last point | |
| `death` | yes | yes | yes | yes, by the game's own rules for defeat |

**Who is affected:** players, staff included, and companions (`npcs: companions`), or all NPCs, or none. Other NPCs are at home where they are put; one with `"exposed": true` in its props is affected like a player. While a connection is lost, exposure stands still unless `offline` is true.

**Saved with the character:** what has built up (radiation, poison), breath, what is left in tanks, the way of moving, what a script granted and until when. After a restart, exposure goes on from there; the delay before cold, heat or pressure begin to hurt starts anew.

## Protection

An item says what it does in its gear's props, an NPC or vehicle prototype in its props. The name is `environment` in both:

```json
{ "id": "coast:wetsuit", "kind": "item",
  "data": { "name": "a thick wetsuit",
            "gear": { "category": "armor", "slots": [["chest"]],
                      "props": { "environment": { "protects": { "cold": 25, "pressure": 3 }, "swim": 1.1 } } } } }
```

| Key | |
|---|---|
| `protects` | `{exposure's protect: amount}`: moves the limit (degrees, atmospheres, g) |
| `blocks` | `{...: 0 to 1}`: keeps out this share |
| `breathes` | `air`, `water`, `none` (needs no breath) |
| `air` | items: `{"seconds": 1200}`, a supply that is used up only where there is nothing to breathe. `refill <tank>` fills it |
| `grants` | movement capabilities |
| `immune` | exposures that do nothing |
| `buoyancy`, `swim` | floats (+) or sinks (−); how much faster one swims |
| `gravity` | items: the gravity the wearer feels |
| `parachute`, `tether` | items: one lands softly; one cannot drift off |
| `weapon` | items: `{"works": ["underwater"]}`, a weapon made for it |
| `arc`, `point_defense` | mounted weapons and systems ([Vessels in a fight](#vessels-in-a-fight)) |
| `drive` | an item that gives its vessel a [drive](#long-ways) |
| `hull`, `life_support` | vehicles: ids of their definitions |
| `exposed` | NPCs: true, places do to it what they do to players |

It is ordinary equipment in every other way. Materials, quality, rarity, durability, requirements, crafting, sockets, enhancement, sets, advancement, resonance and ascension apply to it; protection grows with an item's advancement where the track says so, and a broken suit protects nobody.

**Traits** (`environment_trait`) are the same keys with a condition: a flag, a species, a skill, a transformation, a combat state, something that a set unlocks. So a mermaid breathes water without any equipment, and 200 points of *Environmental Survival* add 8 degrees.

**Companions** have limits of their own. Nothing of their owner's protection passes to them. One that would be harmed in a place, or could not get there, stays where it is and says so; `companion follow` calls it when the way is safe again. An otter swims along, a survey drone needs no air.

## Commands

| Command | |
|---|---|
| `environment` | what this place is like and what it does to you, and the ways you can move |
| `swim <direction>`, `dive`, `surface [fast]`, `float`, `sink` | in the water. At the controls of a submarine, `dive` and `surface` move it |
| `depth`, `water` | how deep or high; current, waves, cold, whether you float |
| `gait [name \| normal]` | how you move |
| `refill <tank>` | fill a tank at an air station, or aboard |
| `environment areas [on \| off <area \| all>]` | admin: [older areas](#older-areas) |

Aboard: `anchor`, `ballast`, `pumps`, `bulkheads`, `vent`, `patch`, `lifesupport`, `heading`, `jump`, `override`, `abandon ship`, `refloat`. What they do is below. All other orders (`pilot`, `start`, `throttle`, `dock`, `power`, `autopilot`, `gun`, `lockon`, `scan`) are the vehicle system's.

They have no short forms, so no abbreviation of an older command changes its meaning. A content pack that has a command of one of these names keeps it. Without definitions of environments the commands do not exist.

## Vessels

A vehicle becomes a vessel by its prototype's props: `"environment": {"hull": "submarine", "life_support": "submarine_air", "drive": "jump_drive"}`. A vehicle without them is not touched by anything here: the motor pool's cars and mechs drive as before.

### Hulls

`hull_profile` says what a vessel stands and what happens when it does not:

| Field | |
|---|---|
| `media` | where it can be: `water`, `underwater`, `air`, `space`. On land it can lie in a room flagged slipway, shipyard, dock, hangar or landing_pad |
| `max_depth`, `crush` | meters; beyond it takes `crush` damage a second. It refuses to go there |
| `max_altitude`, `max_waves`, `max_wind` | it refuses to go beyond |
| `draft` | the water it needs, in meters; more when loaded, ballasted or flooded |
| `sealed` | closed: what is outside stays outside |
| `buoyancy`, `ballast` | what carries it, and how much of that full tanks take away |
| `leak`, `breach_at`, `pumps` | how fast water comes in, below which percent of its hull points it breaks open, what the pumps get out |
| `list_at`, `sink_at` | leaning over is told from here; it sinks at this percent of water |
| `sinks` | what then happens: `event`, `strand`, `wreck` or `destroy` (else `environments.sinking`) |
| `anchor`, `engine`, `sail`, `turning` | has an anchor; false: no engine to start; how much a sail makes of the wind; seconds a turn takes |
| `min_speed`, `glides`, `hovers`, `vertical` | [aircraft](#aircraft) |
| `shielding` | `{radiation: 0.8}` for the people inside |

`override on` switches the limits off: half as deep again, any weather, open hatches. The hull may not stand it.

Speed and use of fuel depend on current, waves, wind, a sail's angle to it, water in the hull and how far it leans. Rafts, rowboats, sailing boats, motorboats, freighters, warships, submarines and deep-sea vessels are profiles of the pack `aquatic`; a game adds its own.

### Water in the hull

Damage breaks a hull open (`breach_at`), and so does a script. Water comes in, faster in the deep, and runs from compartment to compartment through open doors. The crew can:

- `bulkheads close`: every door between compartments shuts, and only the broken one fills;
- `patch`: close the hole by hand, from inside that compartment;
- `pumps on`: pumps take out as much as the power channel `life_support` gives them: twice its share, twice the water, which is the most; nothing at 0 or without power *(1.1.6)*;
- `ballast 0`: empty the tanks to stay up.

A vessel with water on one side leans over and is slower. At `sink_at` it sinks: everyone aboard goes into the water, the vessel goes to the bottom through the rooms below, and its cargo stays in it. It is a wreck there, once, with everything that was in it. One can dive to it and go in. A vessel that can tow brings it up from the water above (`refloat <wreck>`), and a shipyard mends it. With `sinks: event` only the event is sent, and the game decides.

For rescue, insurance or salvage, packs have `vessel_sinking` (can be cancelled), `vessel_abandoned`, `vessel_sunk`, `vessel_raising` (can be cancelled) and `vessel_raised`.

### Life support

`life_support_system` keeps the air breathable, warm and at pressure, gives gravity aboard, and shields:

- `env`: what it keeps up, e.g. `{ pressure: 1, oxygen: 100, temperature: 20, gravity: 1 }`;
- `resource`, `per_person`: what people breathe; `power`: what it draws all the time;
- `restores`, `loses`: how fast it puts things right, how fast air goes bad without it;
- `reserve`: seconds it runs on when power or oxygen is gone; `backup: false`, no reserve.

It is as good as the share of power it gets and the condition of its parts (components with `life_support`). `lifesupport` tells its state, `lifesupport off` saves power. When it fails, the air goes bad with the number of people breathing it, and the cold or heat comes in. A vessel in which nobody breathes and nothing is broken is not simulated.

### Airlocks and bulkheads

They are doors of the vehicle's interior, and an airlock is a room with the flag `airlock`.

- One leaves a sealed vessel in water or space through its hatch, and only when the inner door is shut. `override on` allows it anyway.
- When the hatch has been open, its compartment is as it is outside: full of water, or empty of air. The pumps or life support bring it back.
- An open door lets air and water through. If a compartment is open to space, everything open to it loses its air.
- `vent <compartment>` lets the air out on purpose: against fire, poison, or boarders.
- A station or a habitat has airlocks too: rooms with that flag and a door on either side. A building's air does not move: each of its rooms is as the builder made it, whatever door is open.

### Aircraft

- `vertical: false` needs a runway to take off and land; helicopters, airships and shuttles do not.
- `min_speed`: the percent of throttle below which it stalls. One that `hovers` can stand still in the air.
- Without lift it falls, a room every three seconds; one that `glides` comes down three times as slowly and lands without much harm, on a runway without any.
- Passengers can jump. A parachute (`parachute: true`) brings them down safely.

The pack `aviation` has a light plane, a glider, a helicopter, an airship, a hawk as a companion, wings, a hang glider, and winds that help or hinder.

### Spacecraft

Space is rooms: a launch pad, the upper atmosphere, low and high orbit, sectors. Exits have a duration, so a long way takes long; the autopilot, routes and transport services know it. Orbits, planets and systems are levels of the world's hierarchy ([MAPPING.md](MAPPING.md#the-hierarchy)), each optional.

A spacecraft is a vehicle with a hull for `air` and `space`, a reactor with channels (propulsion, weapons, shields, sensors, life support) and an interior. Its statistics are its own. The pilot's skills and reflexes decide how fast it answers, how well it aims and how soon it finds a target; they never make a hull thicker or an engine stronger.

**Shields** are a resource of the machine (`shield`). They take the damage of an attack before the hull, the parts and the crew do, as far as power reaches the channel `shields`. They fill again some seconds after the last hit, for energy. The policy `shield` of the vehicle system sets how much, how fast and for what (`vehicle_policy shield: { share: 1.0, regen: 0.02, wait: 10, energy: 0.2 }`; `resource: false` switches them off).

### Long ways

`vehicle_drive` takes a vessel far at once: a jump drive, a warp drive, a gate. It is content; the pack `space` has one of each.

| Field | |
|---|---|
| `from`, `to` | kinds of places it works in, and that it reaches |
| `flags` | flags of the places it reaches (`jump_point` if none are given; `[]`: any) |
| `range` | how many rooms far. A place whose distance is not known is refused *(1.1.6)* |
| `distance` | how that is measured *(1.1.6)*: `map` (when nothing is given), the largest difference of the two rooms' coordinates, both on one map; `exits`, the number of moves through exits, whatever the map says; `map_or_any`, as `map`, and a place whose distance cannot be measured is near enough |
| `level` | only within one level of the world, e.g. `galaxy`. Both places must belong to one |
| `charge`, `cooldown`, `cost`, `requires` | seconds, seconds, `{reactor_energy: 120}`, what the pilot needs |

`jump` lists where one could go: places the pilot knows. `jump <place>` charges the drive. When it is ready, everything is checked again, and the cost is paid in the same moment as the jump. Damage, a fight, loss of power, a restart or the pilot leaving breaks it off, costs nothing and leaves the vessel where it is. So does a place that has meanwhile come to lie too far away. No drive goes into another vehicle.

### Who may do what aboard

Seats and roles are the vehicle system's `crew_role`: captain, helmsman, pilot, navigator, engineer, gunner, sensor officer, communications officer, doctor, deckhand or cargo master. They are places on a ship, not classes; whoever sits there has its capabilities.

| Order | Needs one of the capabilities |
|---|---|
| steer, `anchor`, `heading`, `dive`, `surface` | steer, control |
| `ballast` | steer, engineer |
| `pumps`, `vent` | engineer, control |
| `bulkheads` | engineer, control, command |
| `lifesupport` | engineer, control, medical |
| `jump` | steer, navigate |
| `override`, `abandon ship` | command, control |
| `power` | engineer, control |
| `lockon` | sensors, gunner, control |
| `gun` | the station that works this weapon |
| cargo, docking | cargo, dock |
| `patch`, `refill` | everybody aboard |

Owner and access lists count as everywhere. A small vessel's pilot has all of it. NPC crews and the autopilot work as in [VEHICLES.md](VEHICLES.md).

## Fighting

The six combat modes, actions, cooldowns, stages and reactions are unchanged. `combat_environment` says what a place makes of a weapon:

- under water bows and guns do not shoot, swords and hammers are slow and weak, spears are nearly as good as ever, fire hardly burns, lightning is worse;
- a weapon made for it (`"weapon": {"works": ["underwater"]}`) is not hindered: harpoon guns, torpedoes, lasers;
- in space shots go twice as far;
- without weight, whoever has no hold hits less with a gun (`recoil` of the `gravity_profile`), and blows are weaker (`melee`). Thrusters, magnetic boots and handholds help.

A shot that goes from one medium into another is hindered by the worse of the two.

### Vessels in a fight

- **Range** is counted in rooms along a straight line, by the weapon's profile and the place.
- **Firing arcs:** a weapon's `arc` (`fore`, `aft`, `port`, `starboard`, `up`, `down`) is seen from the bow. The bow points where the vessel last went; `heading <direction>` turns it.
- **Sight and locks:** a gunner needs to see the target, or to be locked on to it. `lockon <target>` uses the sensors; then darkness, fog and murky water do not matter while the sensor reaches it. Sonar works in water only, radar not under water.
- **Aiming at a part:** `gun <target> at engine`. What sits there loses condition: a ship without engines does not move, one without weapons does not fire, damaged life support works less well.
- **Defense:** `point_defense` of a decoy launcher or a defense laser is the chance that it stops a missile or torpedo, once every two seconds, while there is power.
- **Boarding:** a disabled vessel can be boarded, through the hatch if it is in water or space.

Protected areas, sight, private property and the rules for players against players hold for ships as for people. A vessel with players aboard is not a target where players may not be.

## Extraction, crafting, building

`requires` and every other condition of the game understands these keys:

```ruby
requires: { medium: "underwater", depth: { max: 60 }, skill: "underwater_salvaging", min: 100 }
```

`environment` (a kind of place), `medium`, `gravity`, `pressure`, `depth` and `altitude` (`{min:, max:}`), `capability`, `combat_state`, `transformation`, `unlock`, `aboard`.

- **Extraction:** pearls, kelp, sea minerals and wrecks in `aquatic`, gases of the upper air in `aviation`, asteroid ore, ice and derelict ships in `space`; by hand, with tools, or with a vehicle's equipment. New categories: gas, liquid, volatile.
- **Construction:** a blueprint's `site: { requires: ... }` asks what the ground is like when somebody plans it, `requires` what the builder can do. The rooms it makes have an environment of their own, so an underwater dome has air in it. The packs have jetties, floating houses, underwater domes, hangars, landing pads, moon habitats and docking modules.
- **Property and territories** apply to these places as to any other.

## Maps and routes

- Overlays for the atlas and the text map, shown only when environments are active: survival, environment, air, wind, waves, landing places, vessels; next to the older ones for depth, height, pressure, gravity and radiation.
- `route` and `travel` go only where the traveler can go: by their own ways of moving and protection, or for a vehicle by its hull, depth, height and draft. That a place is on the map does not mean that one can get there; the answer says what is missing.
- *Safe* routes stay out of places that would do harm.
- The packs' ferry, mail airship and station shuttle are ordinary transport services and take people without any equipment.

## Definitions

A pack declares them, and builders keep the same fields as records in the Studio. `configure_<kind>` changes, `remove_<kind>` takes away what an earlier pack declared.

```ruby
environment_type :lava_tube, name: "Lava tube", medium: :ground, env: { temperature: 70, toxicity: 10 }, warning: "The air shimmers."
environment_type :fungus_cave, name: "Fungus cave", medium: :ground, env: { humidity: 95 }
atmosphere :marsh_gas, name: "Marsh gas", composition: { nitrogen: 60, methane: 25, oxygen: 15 }, env: { oxygen: 70, toxicity: 20 }
gravity_profile :dreamlike, name: "Dreamlike", min: 0.02, max: 0.04, cost: 0.3, falls: 0, range: 3
configure_gravity_profile :low, falls: 0.3, melee: 0.9
movement_capability :sand_swim, name: "Sand swimming", media: %w[ground], terrains: %w[desert], speed: 1.4, cost: { stamina: 1 }
exposure :spores, name: "Spores", system: :atmosphere, when: { types: %w[fungus_cave] }, delay: 10, severity: :penalty,
                  accumulate: { rate: 1, fade: 0.5, max: 100 },
                  stages: [{ at: 20, message: "You sneeze.", every: 8, consume: { stamina: 2 } },
                           { at: 60, message: "Your eyes swell.", mods: [{ stat: :perception, op: :percent, value: -20 }] }]
environment_trait :fungus_friend, name: "Friend of the fungus", when: { flag: "fungus_friend" }, immune: %w[spores]
hull_profile :canoe, name: "Canoe", media: %w[water], engine: false, draft: 0.2, max_waves: 0.8, leak: 3, sink_at: 90, sinks: :strand
life_support_system :air_bottle, name: "Air bottle", resource: :oxygen, per_person: 0.05, env: { oxygen: 100 }, reserve: 60
vehicle_drive :river_gate, name: "River gate", from: %w[water_surface], flags: %w[river_gate], charge: 5, cooldown: 600
combat_environment :shimmer, name: "In shimmering air", types: %w[lava_tube], accuracy: -0.1
environment_policy oxygen_min: 30, weather: { storm: { wind: 90, waves: 7 } }
```

`environment_policy` has the numbers for the whole game: pressure per meter, limits of oxygen, what weather adds, seconds and damage of falls, buoyancy of a person, which room flags give which way of moving. The generated [API reference](reference/API_REFERENCE.md) lists all fields.

**An exposure's strength** is how far a value lies beyond its limit, divided by `per` and at most `max`; protection moves the limit. What it `uses` and what a stage consumes grows with it. With `accumulate`, a level builds up at `rate` times the strength, fades at `fade` a second, and `at` of a stage is that level; without, `at` is seconds.

**In scripts** (`api.environs`):

| | |
|---|---|
| `at(room)`, `place_of(actor)` | the conditions: `place["gravity"]`, `place.medium`, `place.type` |
| `outfit(actor)` | what protects them, in sum |
| `capabilities_of(actor)`, `usable(actor, place)` | ways of moving; those that work in a place |
| `grant(actor, capability, seconds: 60, source: "spell")`, `revoke(actor, capability)` | a way of moving for a while |
| `exposures_on(actor)`, `level(actor, id)`, `clear_exposures(actor, id)` | what they are exposed to, what has built up, take it away |
| `breach!(vehicle, compartment)`, `seal_breach`, `flooding`, `sink!`, `raise!`, `abandon` | hulls |
| `support_state(vehicle)`, `life_support(vehicle, on)`, `pumps`, `ballast`, `anchor` | systems |

**Events:** `environment_way` (moved in some way; also the practice event that teaches swimming), `exposure_started`, `exposure_stage`, `exposure_ended`, `environment_hurting` (can be cancelled or changed), `environment_damage`, `environment_defeat`, `environment_moving` (falls, drifts; can be cancelled), `environment_landed`, `air_refilled`, `hull_breached` (can be cancelled), `breach_patching`, `breach_patched`, `breach_sealed`, `vessel_damage`, `vessel_sinking`, `vessel_sunk`, `vessel_abandoned`, `vessel_raising`, `vessel_raised`, `vessel_drifted`, `vessel_turned`, `vehicle_fell`, `vehicle_crashed`, `anchored`, `ballast_changed`, `life_support_changed`, `pumps_changed`, `bulkheads`, `venting`, `hatch_opened`, `override`, `drive_charging` (can be cancelled), `drive_stopped`, `drive_jumped`, `environments_switched`; from the vehicle system `vehicle_shield_hit`, `vehicle_throttled`.

## Building a coast, step by step

In the Studio or with `redit`, in an area of your own:

1. Make the beach: a room with terrain `sand`.
2. Make the shallows: terrain `shallows`. That is ground one wades through; nobody has to swim.
3. Make the bay: terrain `open_sea`, `water_depth` 20, `current` `east 2`. The terrain puts it on the layer *Water surface*.
4. Below it, with an exit `down`: terrain `reef`, `water_depth` 12. Its pressure follows from the depth.
5. Give the area a `climate`, and storms will raise waves.
6. Look at it as a player: `environment` in each room. In the Studio, *Water, Air & Space → Places* shows every value of every room and where it comes from, and *Preview* tells what a room does to somebody with a given outfit and given skills, and how soon.
7. Lay a jetty: a room flagged `slipway` beside the bay, so that boats can lie there.
8. `validate` finds what is missing: an airlock without a door, an unknown atmosphere, a hull that does not exist.

For a moon: its own map space, `gravity` 0.16, `atmosphere` `none`, `temperature` −120 on the area; a habitat's rooms set `pressure` 1, `oxygen` 100, `temperature` 20.

## Studio

The tab *Water, Air & Space* has five views. The full list of what each does is in [STUDIO.md](STUDIO.md).

- **Definitions:** every kind above as a form; saved in the geography draft, with validation, history, undo, permissions and publishing like all records.
- **Places:** all rooms of an area as a table, each value with its origin; changes go into the area's draft. The map editor of the *Map* tab paints layers and has the same attributes as overlays, for flight corridors, depth and orbits.
- **Equipment and vessels:** what items, NPCs and vehicles say of themselves.
- **Preview**, and for admins **Live:** who is exposed to what, vessels with their compartments, older areas.

## GMCP

`Char.Environment` 1, for clients that ask for it. It is sent when something about it changes, at most a few times a second, and only for the character's own place.

```json
{ "type": "underwater", "name": "Under water", "medium": "underwater", "temperature": 9.0, "pressure": 2.8, "depth": 18.0,
  "current": ["east", 1.0], "breathing": "supply", "supply": { "name": "an air tank", "seconds": 1140, "of": 1200 },
  "exposures": [{ "id": "cold_water", "name": "Cold water", "strength": 1.0, "level": 0, "stage": 1 }],
  "ways": [{ "id": "dive", "name": "Diving", "here": true }], "warnings": ["Temperature: 9 °C"] }
```

- Always there: `type`, `name`, `medium`, `temperature`. In a place with nothing unusual: those four and `"plain": true`; a client can hide its panel then.
- When they differ from normal: `pressure`, `gravity`, `oxygen`, `radiation`, `toxicity`, `corrosion`, `depth`, `altitude`, `atmosphere`, `composition`, `current`, `wind`, `waves`.
- `breathing`: `supply`, `thin` or `none`; absent when it is ordinary. `supply` counts down in steps of five seconds.
- `exposures`: `fading` marks one that wears off. `stage` counts from 0.
- `ways`, `gait`, `stance` (`float`, `sink` or `rise`), `warnings`.

`Char.Vehicle` has a new field `environment` for vessels: `hull`, `outside`, `life_support` (`state`, `level` in percent, `reserve` in seconds), `compartments` (only those that are not as they should be: `breach`, `water`, `pressure`, `oxygen`, `temperature`), `flooding`, `list`, `ballast`, `anchored`, `heading`, `gravity`, `drive`, `charging`, `sunk`. All older fields are as they were.

The web client shows a panel *Surroundings* and puts the vessel's facts into the vehicle panel; both stay away while there is nothing to say.

## Configuration

In `config/yamimud.yml` (`environments:`), each with its default:

| Setting | |
|---|---|
| `enabled: true` | false: attributes are shown on maps and do nothing |
| `aquatic`, `aviation`, `space`: true | whole mechanics |
| `oxygen`, `atmosphere`, `gravity`, `radiation`, `pressure`, `temperature`: true | what places do, one by one |
| `buoyancy`, `flooding`, `vehicle_damage`, `life_support`, `combat`: true | vessels and fighting |
| `severity: death` | how far places may harm anyone: `warn`, `penalty`, `damage`, `death` |
| `sinking: wreck` | what sinking means where a hull does not say: `event`, `strand`, `wreck`, `destroy` |
| `npcs: companions` | who besides players: `companions`, `all`, `none` |
| `offline: false` | does exposure go on without a connection? |
| `interval: 2.0`, `vehicle_interval: 4.0` | seconds between looks at somebody exposed, and at a vessel that needs it |
| `gmcp: true` | `Char.Environment` |

A game without boats and spaceships leaves the packs out of `game.content_packs`; then there is no trace of them, no command, no panel. The new default configuration has all four on, because its example areas use them.

## What is kept

| | Where |
|---|---|
| breath, radiation, poison, tanks, way of moving, granted ways | with the character |
| breaches, water, pressure, oxygen and temperature of each compartment, ballast, anchor, pumps, life support, reserve, drive | with the vehicle (`vehicle_data["env"]`), saved in the same step as its hull and parts |
| older areas | `world/environments.json` |

After a **restart** or **hot reboot** vessels lie where they were, as flooded as they were. A drive that was charging has stopped, at no cost. People aboard are aboard. A **lost connection** stops the character's exposure; the ship they steered stops at the next room, or goes on with its autopilot.

## Upgrading

From 1.1.4 or 1.1.3, by `update` or by hand: configuration and data stay as they are. Your own `config/yamimud.yml` lists the packs of your game, and the four new ones are not in it. Nothing changes until you add them:

```yaml
game:
  content_packs: [..., vehicles, ..., environments, aquatic, aviation, space, showcase]
```

`environments` comes before the other three, and they before `showcase`. Then restart. Your areas stay as they are ([older areas](#older-areas)).

**Going back** to 1.1.4 or 1.1.3 works with `update rollback`. Take the four packs out of the configuration first, and restart: the older versions do not have them and would not start with them. `update rollback` refuses until then and names the packs. What builders set in the new attributes is kept through it (among the room's props) and is there again after the update forward. Vessels stay in the world as ordinary vehicles; what is only in the new packs (their skills, items and areas) sleeps in the data until they are back. Details and what was tried: [reports/1.1.5-release.md](reports/1.1.5-release.md).

**What packs may notice**

- The attributes `pressure`, `gravity`, `radiation`, `oxygen` and `current` were only shown in 1.1.4. With the pack `environments` they do something, in areas made after it was added.
- `Vehicles` shields now work, as their help page always said ([Spacecraft](#spacecraft)). A vehicle of yours with the resource `shield` stands more than before.
- A ranged weapon's own projectile counts (a torpedo is a torpedo). It used to be the action's, so that every ship gun shot arrows in the text.

## Validation

`bin/yamimud --check-content --strict`, the `validate` command and the Studio check definitions, items, NPCs, vehicles and rooms: unknown fields, ids that do not exist (hull, life support, drive, capabilities, exposures, atmosphere, kind of place), values out of range, resources and skills that the game does not have, an airlock without a door, environment data in a game without the packs.

## Performance

Measured on two shared processor cores with Ruby 3.3.6 (`ruby -Ilib bench/environments.rb`; numbers in [reports/1.1.5-release.md](reports/1.1.5-release.md)).

- Nobody is looked at while nothing happens to them. A person has a task only while exposed or while something wears off, a vessel only while it leaks, breathes or is not as it should be. There is no tick over rooms.
- What a room is like is worked out once and kept until the world or a definition changes. What somebody wears is kept for a second, or until it changes.
- Tasks are spread over the interval, so that many people do not come due in one moment.
- Empty compartments are not simulated. A ship whose state no longer changes is left alone.
- Route searches by players run in slices beside the game, as in 1.1.4.

## The demonstration areas

All three are linked to the showcase's Crossroads, and separate from any game's own content. Each has a teacher, a shop and a sign that says what to try.

- **Saltmere** (`saltmere:gate`): a school with a pool to learn swimming, a harbor, a boatyard, a river, a bay with currents, the open sea, Heron Beach, a lagoon and reef, a wreck, a trench, a research station on the sea floor. Boats to row, sail and steer, a freighter with seven rooms, a submarine with an airlock.
- **Skyfield** (`skyfield:gate`): an airfield with a runway, hangar and tower, air rooms at several heights with wind, a floating island, a landing platform. A plane, a glider, a helicopter and an airship, wings and a hang glider.
- **Starport** (`starport:concourse`): a training chamber without weight, launch pads, the upper atmosphere, low and high orbit, a station, an asteroid field, a derelict ship, a moon with an outpost, a far beacon for the jump drive. A shuttle and a freighter.

To have a pack without its area, remove its file in `content/<pack>/world/` before the first start, or delete the area in the game.

## Limits

- Everything goes by rooms. There are no coordinates within a sector, no orbits that move, no drifting apart of two ships in one room beyond combat's distance bands.
- Physics is a game's: pressure, buoyancy and air are simple numbers that react sensibly, not simulations. A flooded hull has a percentage of water per compartment.
- Weather comes from the climate of an area and is the same in all of it. There are no storms that wander across the sea.
- Currents, wind and gravity do not move loose items on the ground; they move people and vessels.
- Mass and weight count for what people carry and for falling. A crate is not too heavy to lift on one planet and light on another for the `get` command.
- NPCs do not plan ways through water or space by themselves; they swim, fly or crew a ship where they are placed or sent.
- Tides, ice, rescue at sea and insurance are not there; the events are.
- `composition` of an atmosphere is told, not computed: `oxygen` and `toxicity` say what it does.
- A drive goes to rooms the pilot knows. There is no jump into the unknown.
- Text is English. The packs' words can be translated like all others ([LOCALIZATION.md](LOCALIZATION.md)).
