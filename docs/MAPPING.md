# Maps and navigation (1.1.4)

Maps that draw themselves as characters explore, a full atlas in the browser, routes, automatic travel, transport services, and map tools for builders. All of it is one system, `engine.mapping` (`lib/yamimud/mapping`), in pure Ruby. It uses what the engine had before (rooms and exits, zones, `World#plan_move`, vehicles, tolls, territories, property, parties) and keeps its data in the same flat files.

Two rules hold everywhere:

- **Rooms and exits decide where one can go.** Coordinates, layers and map spaces are for drawing. No position on a map moves anyone, and automatic travel makes ordinary moves only.
- **A map tells a character only what that character knows.** One place in the code decides that (`Mapping::Knowledge`); the text map, the web client, GMCP, routes, travel and searches all ask it.

## Contents

- [For players](#for-players): [the map](#the-map) · [what is on it](#what-is-on-it) · [markers, bookmarks, notes](#markers-bookmarks-notes) · [routes](#routes) · [automatic travel](#automatic-travel) · [vehicles and mounts](#vehicles-and-mounts) · [party and companions](#party-and-companions) · [the atlas in the browser](#the-atlas-in-the-browser)
- [For builders](#for-builders): [the hierarchy](#the-hierarchy) · [map spaces](#map-spaces) · [layers and terrain](#layers-and-terrain) · [coordinates](#coordinates-and-layout) · [markers](#markers) · [overlays](#overlays) · [transport services](#transport-services) · [Studio tools](#studio-tools) · [validation](#validation)
- [Pack DSL](#pack-dsl) · [scripts and events](#scripts-and-events)
- [Clients: GMCP](#gmcp) · [Mudlet](#mudlet)
- [Configuration](#configuration) · [what is saved](#what-is-saved) · [upgrading from 1.1.3](#upgrading-from-113) · [the demonstration](#the-demonstration)
- [Performance](#performance) · [security](#security) · [tests](#tests) · [limits](#limits) · [oceans and space, later](#oceans-and-space)

# For players

`help maps`, `help navigation`, `help map places`, `help map levels`, `help transport` and `help web map` say this in the game.

## The map

| Command | What it shows |
|---|---|
| `map [radius]` | the rooms around you, up to 12 rooms in each direction |
| `map compact`, `map expanded`, `map text` | the same, small, with names, or in words; the choice is remembered |
| `map area [area]` | a whole area you know |
| `map world` | the areas you know, under their regions, and the ways between them |
| `map floor +1`, `map floor 2` | the floor above you; floor 2 of this area |
| `map layer <name>` | the rooms of one layer: underground, building interior, ... |
| `map find <words>` | known rooms, markers and areas by name or kind |
| `map legend` | every sign on the map |
| `map transport` | the ferries, trains and lifts you know: stops, fares, next departure |

```
     [,^       [$]--[I%
      |         |
[?]--[@]--[,v--[*]--[,]--[?]
      |         |
     [?]       [?]
@ you; , paved street; I tavern or inn; $ shop; * landmark; ? unexplored
```

That is `map expanded`. One character stands for a room, in its terrain's color, or its marker; `@` is you. Ways are lines; `>` `<` `^` `v` on a line is a one-way exit, `=` or `:` a way into another area, `+` a closed door. Beside a room, `^` is a way up, `v` down, `%` both. The route you are on is drawn in color. `map compact` has one character for a room. Clients with Unicode get `─ │ ▲ ▼ ◆` instead. Everything works in ASCII, without color, and at any width from 20 columns; `map text` needs no drawing at all.

## What is on it

| A room is | when | shown as |
|---|---|---|
| visited | the character has been there | everything |
| known | they were told of it: a pack's `reveal`, or a marker everyone knows | name and place, drawn faintly |
| closed | known, but they may not enter it now: a territory's rules, terrain they cannot cross, a room nobody may walk into | faint in text, crossed out in the browser |
| a dark place | they went through without light and could not see it | "A dark place", without terrain or markers, until seen |
| unknown | a way they can see leads there | `?`, or an open line in the browser; no name, no number |

Never on a map: hidden exits; secret exits not found yet; rooms with the flag `no_map`; rooms of a property the character may not enter. If someone's right to enter a house ends, its rooms leave their map at once, in the browser too, and come back with the right. Ways that need a condition are shown, and routes use them only if the condition is met.

## Markers, bookmarks, notes

The map marks shops, banks, storage, trainers, quests, crafting stations, medical care, taverns, garages, fuel, docks, transport, known deposits, your own property, headquarters, settlements, lairs, dungeons, ruins, landmarks and war objectives. A marker appears with its room. A lair's marker says where the lair is, never whether its owner is alive or at home.

`map mark <name> [kind]`, `map unmark <name>`, `map bookmark <place>`, `map unbookmark <place>`, `map note <place> <text>` (`clear` removes it), `map bookmarks` (all of them), `map markers [all]`. Only their owner sees them. They are saved with the character on the server; display choices of the browser (names, zoom, legend) are saved in the browser.

## Routes

```
route <place> [short|safe|fast|economical] [pay] [avoid <terrain, hazard, flag or hostile> ...]
route save <name> <place>    route list    route forget <name>
```

A place is `#2` (the second of the last list `map find` or "Which one" showed *(1.2.0)*; clients may use the room numbers of `Room.Info` there), a marker, bookmark (`bookmark 2`) or saved route, a room or area by name, or a kind of marker (`bank`: the nearest known).

| Mode | Looks for |
|---|---|
| `short` | the fewest rooms (the default) |
| `fast` | the least time: exits' durations, terrain, load, doors, waiting for services |
| `safe` | a way around known dangers: hazards, conditions such as fire, player-fighting areas, hostile territory, marked lairs. A danger is worth twelve rooms of detour, so a dangerous room is used only if there is hardly another way |
| `economical` | the least movement cost, tolls and fares |

Only known rooms and visible ways are used, and only those that could be taken now: locked doors need the key in hand, conditions must be met, closed rooms are left out. Without `pay`, ways that cost a toll or fare are left out too. When there is no route the answer says why, naming the door, toll, condition or vehicle in the way.

A service (ferry, train, lift) is part of a route only if it would take the traveler *(1.1.5)*: every condition in its `requires` and its `movement` are asked at each stop, by the same rule that boarding uses. A full or absent ferry is waited for; one that refuses is left out, and the answer names it: "The Pilgrims' Barge does not take you: you need a pilgrim's pass." With `pay`, the tolls and fares of a route together are never more than the traveler carries. If the usual way costs too much, the cheapest one is tried.

## Automatic travel

`travel <place>` with the same words, then `travel pause`, `resume`, `stop`, `status`.

- Each step is the command `go <exit>`, run as if typed. Doors, terrain, stamina, load, capacity, tolls, territory and property rules, and every pack's veto apply. Closed doors are opened, and unlocked with a key in hand. Nothing is skipped and nobody is put anywhere.
- The next step waits for the last one to be complete, and at least `mapping.travel_pace` seconds.
- Before each step the way is looked at again: the exit still leads to the room it led to, that room is still on the map of the traveler, nothing they avoid has come up there, and a service still takes them. When something has changed it looks for another way, at most five times.
- It pauses, and says why, for a fight, a stun, a refused step, a lost connection, and any movement, vehicle or combat command typed meanwhile.
- Tolls and fares are paid only with `pay`, and never more than the route said when it began.
- Only the destination is saved, never a step. After a reconnection, restart, crash or copyover the journey is paused and nothing moves until `travel resume`, which works out the way anew. So no step can be made twice.

## Vehicles and mounts

At the controls of a vehicle or on a mount, `route` and `travel` ask what it can do: its movement mode, size and mass, exits that take no vehicles, territory rules for vehicles. `travel` hands the route to the autopilot of the [vehicle system](VEHICLES.md#movement), which drives it at the vehicle's speed and on its fuel or stamina, and stops for the reasons it always had. `route` says what the way will use. What the vehicle tows must fit through as well.

The autopilot knows which room each step of the way is to reach *(1.1.5)*. Before every step, and again when the step is complete, it checks:

| Checked | If not |
|---|---|
| the exit is there and leads to the room it led to when the way was worked out | it does not drive through; `travel` looks for another way, `navigate` does so once |
| that room is still on the map of the player who sent the vehicle (a house closed to them, `no_map`) | the same |
| for `travel`: what they avoid, exits' conditions, whether a service takes them, what the vehicle can do | another way, or it stops and says why |
| tolls and fares, against what was allowed | it stops before it pays |
| the vehicle is where the last step left it | it stops; the old directions are not followed from another place |

Another way is looked for only over rooms on that player's map. "Has arrived" is said only in the room it was sent to. A service's conditions are asked of the traveler, not of the vehicle, and the traveler pays its fare and the tolls, also in a vehicle that somebody lent them. `navigate` still takes any room by its id, on the map or not, and there the owner pays, as before.

## Party and companions

Members of a party see each other on their maps, on rooms that are on their own map. `map share off` (the party's own privacy setting) ends it. Where a member who travels is going is shown too, if the others know the place. `map share <marker>` shows one of your markers to your party, `map unshare <marker>` ends that; they see it only on a room of their own map. Companions, mounts and own vehicles are shown the same way. A member who hides in the same room is not shown.

## The atlas in the browser

The Map panel is the small map; Alt+M or its button opens the atlas over the whole window. Drag, wheel, pinch, arrow keys, `+` and `-`; *Center on me* follows you again. Views: local (the rooms around you), area, region, world, transport, territories. Lists for floors, layers and spaces appear when there is more than one, and the path above the map leads through region and continent. Select a room for its name, markers, way there, marking, bookmark and note. Overlays, the legend and names can be turned on and off. See [the web client](WEB_CLIENT.md).

# For builders

## The hierarchy

Zones sit above areas (`zcreate`, `zedit`, the Studio's explorer). Their levels are `world.hierarchy`, outermost first; the default is `universe, galaxy, star_system, world, planet, continent, region, zone`. Use those the game needs and leave out the rest. A pack adds one with `world_level`. A pack can also ship its zones as data in `content/<pack>/geography.json`: they are taken into the world the first time it starts, and are the world's own from then on.

Players see a zone's name once they know a room in it.

## Map spaces

A map space is a map of its own: the same coordinates in two spaces are two places. Without any definition a room is in the space of its nearest zone of level planet, world or above, as before 1.1.4. Set `map_space` on a zone, an area or a room to put it elsewhere: tunnels under a town, a tower's inside, a ship's decks, another plane.

| Field of `map_space` | |
|---|---|
| `name`, `description` | shown on maps |
| `layer` | the layer of its rooms unless they say otherwise |
| `scale` | text: what one step stands for, such as `20 m` or `1 light year` |
| `bounds` | `[x0, y0, x1, y1]` or `[x0, y0, z0, x1, y1, z1]`: rooms outside are an error |
| `env` | what is so everywhere in it, unless a zone, area or room says otherwise: `{"gravity": 0, "oxygen": 0}`; any inheritable attribute |
| `floors` | names: `{"0": "Street level", "-1": "Cellars"}` |
| `layers` | the layers its rooms may be on, besides `layer`: another one is an error |
| `inside` | the space it lies in, for clients |

Four things that are easy to mix up:

| | is |
|---|---|
| `z` | the floor a room is drawn on: 0, 1, -1 |
| `elevation` | how high a place is, in meters, for the environment |
| `water_depth` | how deep the water is, in meters |
| map space | which map a room is on at all |

## Layers and terrain

A layer says what kind of place a room is. Ten are built in, from the highest: `interdimensional`, `space`, `orbit`, `atmosphere`, `building`, `vehicle`, `surface`, `water_surface`, `underwater`, `subterranean`. Add more with `map_layer`. A room's layer is the first of: its `map_layer` (its own, its area's or zone's), its map space's, its terrain's (`layer:` of a terrain), `vehicle` for a vehicle's interior, `building` where it is indoors; otherwise `surface`.

New environment attributes, inherited like the others: `water_depth`, `current`, `pressure`, `gravity`, `radiation`, `oxygen`. The engine shows them on overlays and gives them to packs (`api.world.env(room)`). It does not simulate them: nobody drowns or floats because of them.

## Coordinates and layout

`x` grows to the east, `y` to the north, `z` upwards. A room with coordinates is drawn exactly there. Rooms without them are placed by their exits, starting from those that have them. When a place is taken, a room is put beside it, near the room it came from and not in line with other ways; the way between them is drawn as it is. No room is left out and no exit is changed. Parts of an area with no way between them are set side by side. The same layout serves the text map, the browser and the Studio.

**Sketches** *(1.2.0)*. A room's coordinates are part of the world: what can be built beside it, lines of fire and distances go by them too. Where a pack only wants its maps to be tidy, `map_sketch` says where the rooms of an area are drawn and changes nothing else. It is not saved, existing worlds have it from the next start on, and a room with coordinates of its own is drawn there. Spread rooms that would stand on one place: a way is drawn up to eight places long, straight through empty ones. Ashen Dominion's are in `content/ashen_dominion/data/atlas.yml`.

## Markers

Room flags put a marker there by themselves: `shop`, `bank`, `inn`, `trainer`, `workshop`, `infirmary`, `garage`, `fuel_station`, `dock`, `landmark`, `ruins`, `dungeon`, `boss_lair`, `elite_lair`, `settlement`, `headquarters` and others (`Mapping::Schema::MARKERS`). NPCs placed in a room do too, by what they are: shopkeepers, bankers, trainers, quest givers, bosses.

A `map_marker` record marks any room: `name`, `kind`, `room`, `shown` (`visited`: those who have been there; `everyone`: the room counts as known to all), `requires` (the condition syntax of exits), `description`, `enabled`. A `map_marker_type` is a kind of its own: `name`, `symbol` (ASCII), `icon` (one character), `color`, `flags`.

## Overlays

Twenty are built in: terrain, layers, safe and dangerous, hazards, resources, weather, light, temperature, conditions, elevation, water depth, currents, pressure, gravity, radiation, oxygen, territories, borders, your property, public transport. With the pack `environments` there are seven more *(1.1.5)*: survival (what a place would do to you as you are), environment, air, wind, waves, landing places and docks, vessels. Each value has a label, a color and a pattern, so that it can be told without seeing colors. What changes (weather, light, temperature, conditions) is shown only for the area the character is in.

Territories show who holds the land as `territory` would tell the player. No overlay shows who owns someone else's property, where troops are, or a deposit not found yet.

A `map_overlay` shows an attribute in steps (`attribute`, `ranges`: `[{"from": 0, "label": "dry", "color": "yellow"}, ...]`), or, from a pack, what a block returns.

## Transport services

A service runs between rooms over ordinary exits that have the same name at every stop. Make the exits first (`xedit ferry create isle:landing`), then the record:

| Field of `transport_service` | |
|---|---|
| `name`, `kind` | `ferry carriage train tram ship boat aircraft airship portal elevator launch docking caravan shuttle other` |
| `exit` | the exits' name; the kind if left out |
| `stops`, `loop` | at least two rooms; `loop`: from the last to the first again |
| `every`, `boarding`, `offset` | a departure every so many seconds, open for the first `boarding` of them. Without `every`: whenever one likes |
| `duration` | seconds the crossing takes, instead of the exit's own |
| `capacity` | places on one departure |
| `fare`, `currency`, `treasury`, `exempt` | charged like a toll ([Economy](ECONOMY.md)): once, after every other rule has allowed the move |
| `requires` | who may use it: the condition syntax of exits. Routes leave the service out for everyone else |
| `movement` | how one may come: `foot` (the default), movement modes of mounts and vehicles (`walking`, `road`), `any`. A vehicle at the stop waits, pays and takes a place like a passenger; without its mode in the list it cannot board, nor by autopilot |

Characters know a service once they have been to one of its stops, and see its other stops once those are on their map. A crossing that is broken off, by a restart or a fight, leaves the passenger at the stop. They need not pay again as long as they stay there. (A vehicle pays again.)

This moves people between rooms. A ship that sails with its passengers inside is a [vehicle](VEHICLES.md).

## Studio tools

The Studio's map edits the area's draft; players see it after publishing. Every action is one step of undo.

| Tool | |
|---|---|
| Select / move (V) | drag a room, or all selected ones (Shift-click, Shift-drag). If one would land on another room, you are asked first |
| Add room (R) | on an empty place, linked both ways to the selected room beside it |
| Link exit (L) | drag from room to room: a way there and back. Drag to an empty place: a new room, linked |
| Paint (P) | terrain or layer, by dragging over rooms |
| Marker (M) | a marker on a room, or its removal |
| Move by… | the selected rooms by so many places, to another floor too |
| Map… | move the whole area; give coordinates to all rooms; copy a floor, with stairs between; map spaces; ways into other areas; check the map |
| Colors | by terrain or by layer. Red edge: two rooms on one place. Dashed: drawn beside its place |
| Overlays | territories, properties, deposits |

Routes for tools: [STUDIO.md](STUDIO.md#explorer-and-map).

## Validation

`draft validate`, the Studio and `bin/yamimud --check-content` check maps with the rest. With `--strict`, only errors and warnings count; notes never do.

| | |
|---|---|
| **error** | cannot work: a marker's or stop's room that does not exist; a service whose exits do not lead to its stops; coordinates outside the space's bounds; an unknown layer on a room, or one its map space does not have |
| **warning** | nobody would do it on purpose: two rooms on the same coordinates; a two-way `north` that leads south, or `up` that leads down, by the rooms' coordinates; an unknown map space or kind of marker; a room nothing leads to |
| **note** | unusual, and fine: crooked ways, one-way ways that lead anywhere, ways into other spaces, separate parts of an area, a floor without a name, rooms sharing coordinates with another area, a marker in a `no_map` room |

The room flag `isolated` says that nothing is meant to lead to a room (a store room, an instance). The area property `"map": "irregular"` says that an area's directions are not meant to add up (a maze): what would be a warning about them is a note.

# Pack DSL

```ruby
world_level :sector, after: :galaxy, name: "Sector"
map_layer :dreamscape, name: "The Dreaming", order: 90, color: "bmagenta"
map_space :undercity, name: "The Undercity", layer: :subterranean, scale: "10 m",
          bounds: [-20, -20, -2, 20, 20, 0], floors: { "0" => "Upper tunnels", "-1" => "Drains" }, env: { oxygen: 80, lighting: 10 }
terrain :reef, name: "Reef", symbol: "^", color: "cyan", layer: "underwater"
map_marker_type :shrine, name: "Shrine", symbol: "s", icon: "☗", color: "bwhite", flags: %w[shrine]
map_marker :old_oak, name: "The Old Oak", kind: :landmark, room: "vale:oak", shown: :everyone
map_overlay :tide, name: "Tide", attribute: :water_depth,
            ranges: [{ from: 0, label: "dry", color: "yellow" }, { from: 1, label: "wet", color: "blue" }]
map_overlay :corruption, name: "Corruption", colors: { "high" => "bmagenta" } do |room, character|
  room[:corruption].to_i > 50 ? "high" : nil
end
transport_service :river_ferry, name: "The River Ferry", kind: :ferry, stops: %w[vale:pier isle:pier],
                  every: 60, boarding: 20, duration: 8, capacity: 12, fare: 3, currency: :crowns
map_sketch :vale, oak: [0, 0], pier: [3, 0], cellar: [0, 0, -1] # where an area's rooms are drawn, and no more
```

What a pack declares goes when it is unloaded. The same fields are records in the Studio (*Records*), of an area, a zone or the world.

## Scripts and events

| `api.map` | |
|---|---|
| `api.map.reveal(actor, rooms)` | puts rooms on a character's map without a visit (a found chart); how many were new |
| `api.map.known?(actor, room)` | is it on their map? |
| `api.map.mark!(actor, "Camp", room)` | a marker of their own |
| `api.map.find_route(actor, room, api.map.route_options(mode: "safe"))` | a `Route` (`size`, `seconds`, `steps`), or raises `NoRoute` with the reason in words |
| `api.map.travel!(actor, room, api.map.route_options)` | sets a player walking; they can stop at any time |
| `api.map.travelling?(actor)`, `api.map.stop_travel!(actor)` | |

| Event | With |
|---|---|
| `map_revealed` | `character`, `room` |
| `travel_started` | `character`, `to`, `rooms`, `mode` |
| `travel_paused` | `character`, `to`, `reason` |
| `travel_finished`, `travel_stopped` | `character`, `to` |

`find_route` works at once: use it for short ways and rarely. `request_route` does the same in slices, for anything a player can ask for again and again.

# GMCP

`Room.Info` keeps every field it had (`map` is the map space), and gains `layer` and `floor` (its name). Rooms in the dark have no name or terrain in it, and `no_map` rooms no coordinates.

`Yami.Map` (version 1, listed in `Core.Supports.Set`) is the same map data the web client gets, for any client. Messages nobody asked for go only to clients that declare it: `Core.Supports.Add ["Yami.Map 1"]`.

| Client asks | |
|---|---|
| `Yami.Map.Get {"what": "here"}` | also `areas`, `area` (`"area": key`, `"page": n`), `overlay` (`"area"`, `"overlay": id`), `transport`, `places`, `travel`, `others` |
| `Yami.Map.Find {"q": "bank"}` | known places by name or kind |
| `Yami.Map.Route {"to": number, "mode": "safe", "avoid": ["swamp"], "pay": false, "id": 7}` | the way; `id` comes back with the answer |

| Server sends | |
|---|---|
| `Yami.Map.Here` | after each move: where the character is, that room and its known neighbors |
| `Yami.Map.Area` | one area in parts of at most 200 rooms: `part`, `parts`; above 3000 rooms in pages: `page`, `pages`, `total`. Part 1 replaces what the client had |
| `Yami.Map.Areas` | known areas and zones, the ways between areas, layers, spaces, kinds of marker, overlays |
| `Yami.Map.Rooms` | rooms that changed or became known |
| `Yami.Map.Forget` | `{"rooms": [numbers]}`: take them off the map |
| `Yami.Map.Found`, `Route`, `Overlay`, `Transport` | answers |
| `Yami.Map.Places` | the character's own markers, bookmarks, notes and routes, when they change |
| `Yami.Map.Travel` | `{"state": "walking", "to": number, "name": …, "left": 5, "total": 9, "seconds": 4, "steps": [["north", number], …]}`; `steps` only when a route begins or changes. States: `none planning walking driving paused` |
| `Yami.Map.Others` | party members, companions, mounts and own vehicles that may be seen, and markers the party shares: `m` name, `n` room, `a` area, `k` kind, `to` where they are traveling |

A room is a row with short names, and fields only when there is something to say:

| | | | |
|---|---|---|---|
| `n` | room number (as in `Room.Info`) | `m` | name |
| `c` | `[x, y, z]`, if a builder gave them or a pack sketched them | `o` | `[x, y, z]` where the engine draws it (`Area` only) |
| `t`, `s` | terrain and its symbol | `f` | flags: `safe shop bank inn water` |
| `e` | exits: `{"north": number}`; 0 for a place not known | `d` | directions with a closed door |
| `w` | directions with no way back | `a` | `{direction: area key}` of ways into other areas |
| `k` | markers: `[[kind, name], …]` | `x` | 1: may not be entered now |
| `u` | 1: known, never visited | `l`, `p` | layer and space, when not the area's |

```json
{"area": "tidegate", "name": "Tidegate Harbor", "space": "tidelands", "layer": "surface", "num": 911, "room": "Bell Square",
 "floor": "Street level", "zones": [["tidelands", "world", "The Tidelands"]], "tones": {"Paved street": "white"},
 "rooms": [{"n": 911, "m": "Bell Square", "c": [-2, 0, 0], "t": "Paved street", "s": ",", "e": {"north": 912, "west": 0}, "k": [["landmark", "Bell Square"]]}]}
```

The web client's names for the same are `Yami.UI.*` ([Web client](WEB_CLIENT.md#what-the-server-sends)).

**Limits.** `mapping.requests_per_second` (5) with a reserve of 20; an area or overlay counts as two. What is above that is dropped without an answer. Asking about an area, room or overlay the character does not know gets no answer, or the same "You know no way there." as for a room that does not exist.

## Mudlet

Mudlet's own mapper goes on working with `Room.Info`: `num`, `exits`, `area`, `environment`, `coords`. For more, in a script:

```lua
-- once, after connecting
sendGMCP([[Core.Supports.Add ["Yami.Map 1"] ]])

function yamiHere()
  local h = gmcp.Yami.Map.Here
  for _, r in ipairs(h.rooms) do
    if not roomExists(r.n) then addRoom(r.n) end
    setRoomName(r.n, r.m)
    if r.c then setRoomCoordinates(r.n, r.c[1], r.c[2], r.c[3]) end
    for dir, to in pairs(r.e or {}) do
      if to > 0 then if not roomExists(to) then addRoom(to) end; setExit(r.n, to, dir) else setExitStub(r.n, dir, true) end
    end
  end
  centerview(h.num)
end
registerAnonymousEventHandler("gmcp.Yami.Map.Here", "yamiHere")

-- the rooms already explored in this area:  gmcp.Yami.Map.Area.rooms, part by part
sendGMCP('Yami.Map.Get {"what": "area", "area": "' .. gmcp.Yami.Map.Here.area .. '"}')
```

Room numbers are those of `Room.Info`, stable for a room's id. `Yami.Map.Forget` lists rooms to `deleteRoom`. Named exits (`ferry`) need `addSpecialExit`. This script is an illustration of the messages: it was written from their definitions and has not been run in Mudlet itself.

# Configuration

```yaml
mapping:
  travel: true               # may players travel automatically?
  travel_pace: 0.5           # seconds between steps, at least
  route_rooms: 20000         # rooms one search may look at
  max_searches: 32           # searches at one time
  gmcp: true                 # Yami.Map
  requests_per_second: 5
  max_marks: 100             # per character
  max_notes: 100
  max_bookmarks: 100
  max_routes: 30
```

`world.hierarchy` holds the levels. Every setting has the default shown, so a configuration without the section works.

# What is saved

| | Where |
|---|---|
| rooms explored, secret exits found | with the character, as before |
| own markers, notes, bookmarks, routes, places told of, dark places, destination of a journey | with the character: `props.map_data` |
| a room's space, layer, depth and the other attributes of 1.1.4 | in its area's file, under `map`; an area's or zone's under `env_map`; a terrain's layer under `terrain_layers`. A second time *(1.1.5)* where earlier versions keep it when they save: `props.map_attrs`, and the record `map_attrs` of the geography. That copy is read only where the first is missing, and is not shown to builders |
| map spaces, layers, markers, services | records of an area, zone or the world; those of packs with the pack |
| zoom, names, legend, overlay | in the browser |

## Upgrading from 1.1.3

Nothing has to be converted. A 1.1.3 world loads as it is: rooms are on the space they were on, on the layer their terrain or flags say, and characters keep what they have explored. Put the archive in `deployment/engine/inbox`, then `update import YamiMUD-1.1.5-ready.zip`, `update validate 1.1.5`, `update hotboot 1.1.5`. From 1.1.4 it is the same three commands.

- Markers and notes that the 1.1.3 client kept in a browser are offered for import once: *Places* in the Map panel shows them with a button.
- An existing `config/yamimud.yml` keeps its `world.hierarchy`. Add levels if you want them.
- The new fields are saved beside the old ones, under names 1.1.3 does not read. So `update rollback` to 1.1.3 loads the world and its characters. Layers, spaces and own markers are not shown there. Characters' markers, bookmarks, notes and routes, and records such as services and markers, are kept and come back with 1.1.5.
- Areas, zones and terrains can be edited, published and saved while 1.1.3 runs *(1.1.5)*. Their layers, spaces, depths and the other new attributes come back with 1.1.5, together with what was edited. Under 1.1.3 they show up as a property `map_attrs` of a room, area or zone and as a record of that name; leave it as it is. Whoever deletes it there deletes the attributes. A room made under 1.1.3 has none.
- This needs a world saved by 1.1.5. The first save after the update from 1.1.4 writes the copies for everything. Going from 1.1.4 straight back to 1.1.3 still loses the attributes of an area that is edited there: update to 1.1.5 first.
- Room numbers, commands, GMCP messages and the DSL of 1.1.3 are unchanged. The web client's *Go there* now uses `travel` on the server instead of sending steps itself.
- `map` without further words draws ways between rooms, and rooms that 1.1.3 left out because their place was taken.

# The demonstration

The [showcase](SHOWCASE.md) has three areas for it, reached from the Hall of Lands: **Tidegate Harbor** (three floors, a private cottage, an inn, a lighthouse, a bridge one can walk under), **the Undertide** below it (a space of its own behind a secret way: three turns that do not add up, a flooded stair down to a lair, a passage no map shows, a chute out that goes one way) and **Lantern Isle** (a ferry with a timetable and fare, a contested territory, standing stones that lead out of the world). `help tidegate` is its guide. It needs no other pack: with `game.content_packs: [showcase]` it runs alone.

# Performance

`ruby bench/mapping.rb`, on two shared processors with Ruby 3.3.6: 10,800 rooms in twelve areas (10,858 with the bundled ones), gaps and one-way ways, a fifth of the ground rough, eleven packs on, and 16 characters who know every room. That is the worst case: what a map costs grows with what its owner knows, not with the world.

| | median | 95% | longest |
|---|---|---|---|
| one step with a client's map open | 0.3 ms | 0.6 ms | 16 ms |
| `map` | 4 ms | 6 ms | 23 ms |
| `map find`, a place by name | 17 ms | 39 ms | 39 ms |
| list of all known areas for a client | 20 ms | 56 ms | 56 ms |
| one area of 900 rooms for a client (139 KB in 5 parts) | 54 ms, in slices | 130 ms | 130 ms |
| an overlay of 900 rooms | 6 ms, in slices | 13 ms | 13 ms |
| a route across the world (61 to 69 rooms on average): `short` | 38 ms, in slices | 196 ms | 525 ms |
| `fast` | 44 ms | 207 ms | 379 ms |
| `safe` | 71 ms | 256 ms | 417 ms |
| `economical` | 222 ms | 441 ms | 582 ms |

"In slices" is work given to the game loop's background jobs, at most `world.slice_ms` (4 ms) in each turn of the loop. With half of the 16 players traveling without a pause and the others opening whole areas or looking for routes every two seconds, a timer that should fire every 10 ms was late by 0.7 ms (median), 5 ms (95%) and 20 ms (at most). Memory: 128 MB for the world, 6 MB for the 16 explored maps, 190 MB at the end of all of it.

How it stays that way:

- A move adds one room to a layout; nothing is laid out again. Layouts are kept for each character and area and dropped when unused.
- Permissions, tolls and terrain are asked once per room and search. A search ends when nobody waits for its answer, looks at no more than `mapping.route_rooms` rooms, and no more than `mapping.max_searches` run at once.
- Where all rooms of a map space have coordinates and no way leads out of it, searches head for the goal (A*); elsewhere they spread evenly and look at more rooms.
- Clients get what changed, one area at a time, only when they ask.

# Security

- Every answer is made for the asking character by the rules in [what is on it](#what-is-on-it). A room number the character does not know gets the answer of a number that does not exist.
- `Room.Info` names the numbers its exits lead to, visited or not, as it always has: Mudlet's mapper is built on it. Nothing else is told of those rooms.
- Requests are limited in rate, size and work. Their fields are checked for type and length; anything else is dropped.
- Marker names are 1 to 32 letters, digits, spaces, `'` and `-`. Notes are plain text of at most 200 characters, without control characters and color codes. Clients show both as text, never as markup.
- What is in a draft is not on any player's map.
- Automatic travel runs commands as its player, with their rights. It has no way to act without a session.

# Tests

| | |
|---|---|
| `unit/test_mapping_layout.rb` (10) | positions: coordinates win, no room lost, nothing on one place, spaces apart, growing without moving anyone |
| `integration/test_mapping_definitions.rb` (18) | packs' and builders' definitions, inheritance, environment of a space, checks, saving beside 1.1.3's fields, areas, zones and terrains edited under 1.1.3 and read again, shipped zones, the text map in its styles |
| `integration/test_mapping_knowledge.rb` (10) | what must not be told, looked for in every command and message: unexplored, hidden, secret, dark, `no_map`, private, closed; bosses and people; personal data |
| `integration/test_mapping_routes.rb` (15) | the four kinds, avoiding, tolls, what they can pay, keys, conditions, services that refuse, terrain, one-way, spaces, temporary ways, limits, against an exhaustive search; a jeep, by its autopilot |
| `integration/test_mapping_travel.rb` (21) | order and pace of steps, doors, taking over, fights, refusals, changed ways, tolls, restart, lost connection, ferries for passengers and vehicles, full ones, conditions lost on the way |
| `integration/test_mapping_autopilot.rb` (15) | a vehicle that drives by itself: exits turned before and during a step, rooms that leave the map, no other way, taken somewhere else, directions saved by 1.1.4, conditions and fares of services, trailers, who pays |
| `integration/test_mapping_gmcp.rb` (9) | `Yami.Map`: rows, parts, limits, malformed requests, party members and shared markers, twelve travelers at once |
| `integration/test_mapping_showcase.rb` (4) | the demonstration, with all packs and alone |
| `integration/test_mapping_studio.rb` (8) | the Studio's map tools over HTTP, their permissions, undo, drafts |
| `integration/test_mapping_studio_browser.rb` (1) | the same with a mouse in Chromium |
| `integration/test_webclient_browser.rb` | the small map and the atlas in Chromium, on desktop and phone sizes |

# Limits

- Without the pack `environments`, water depth, currents, pressure, gravity, radiation and oxygen are shown and do nothing.
- A route is worked out with what is known when it is asked for: exits that open at certain hours, moving vehicles and other people's doors may be different on arrival. Travel then looks for another way or stops. A service that runs only at night is no part of a route asked for by day.
- When money is short, the cheapest route is tried after the usual one, not every route in between.
- Exits with several possible goals (dynamic exits) are not used by routes.
- Moving vehicles that one boards are not services: a route does not count on a ship that is at the pier now.
- On foot there is one pace, unless the pack `environments` gives others (`gait`). Mounts and vehicles have their modes.
- One route per character is worked out at a time, and one journey made.
- Overlays, whole-area text maps and layouts go up to 3000 rooms of one area, `map` up to 2000.
- Named exits (`portal`, `ferry`) have no direction; the room behind them is drawn close by, not where it "really" is, unless it has coordinates.
- The atlas is drawn on a canvas. Everything in it can be had as text with `map text`, `map find`, `map markers` and `route`, which is what screen readers should use.
- The Mudlet script above has not been run in Mudlet.

# Oceans and space

Since 1.1.5 both exist: [ENVIRONMENTS.md](ENVIRONMENTS.md). For maps that means:

- **An ocean** is a map space with the layers `water_surface` and `underwater`, floors below 0, and `water_depth`, `pressure` and `current` on its rooms. **Space** is a map space for each star system or orbit, with a `scale` in its own units, under the levels `galaxy`, `star_system`, `planet`.
- Without the pack `environments` the attributes of a room are shown and do nothing, as in 1.1.4.
- With it, routes also ask what the traveler can do there: swim, dive to that depth, breathe, stand the pressure; and for a vessel its hull, draft and height. A place that is on the map is not therefore a place one can reach. Somebody on foot who has no way of moving there is told what is missing.
- Safe routes stay out of places that do harm.
- Seven more overlays appear: survival, environment, air, wind, waves, landing places and vessels.
- A vehicle changes its way of moving on the route (a submarine dives, a shuttle leaves the air), and the time of each step is worked out for that way.
