# Changelog

Each system has its own document in [docs/](docs/README.md), with its design, configuration, measured performance and tests.

## 1.3.0 — Things that happen by themselves

Builders can say what happens when somebody comes, touches, fights or waits, without a line of Ruby, and see what it does before and while it does it. The ideas were sharpened by a look at TeensyMUD (a small Ruby MUD with triggers that builders make in the game); no code, world or text of it is used. Worlds, characters, settings and the data format stay as they are; from 1.2.0 it hot-boots.

**For builders**

- **Triggers** (`trigger`): *when this happens here, if that holds, do these things*, on rooms, exits, NPCs, things, companions, mounts, vehicles, structures, territories, deposits, quests, areas and zones. 39 events, 31 actions. `trigger test` says what would happen and does nothing; `trigger trace` shows it as it happens. [Triggers](docs/TRIGGERS.md)
- **Conditions** (`condition`): `(item:town:red_card and skill:hacking>=200) or faction:wardens>=150`, in triggers, exits, mechanisms, quests, dialogue, equipment and territories. 48 things can be asked. One used often gets a name. Everything written before works as it did. [Conditions](docs/CONDITIONS.md)
- **Timers** (`timer`) that outlive restarts, hot reboots and crashes, each with its own rule for the time the server was down. [Timers](docs/TIMERS.md)
- **World content as a file** (`export`, `import`; administrators): areas, zones and records, without accounts, owners or what players built. An import is looked at first, and is all or nothing. [Files](docs/PORTABLE.md)
- The Studio has pages for all of it.

**For administrators**

- **`sysdiag`**: memory, entities, fights, tasks, listeners, packs, saving, connections; `sysdiag snapshot` and `sysdiag compare` show what grows; `sysdiag leaks` looks for what should be gone (it holds the game up for a moment, so only when asked, and at most once a minute). **`netdiag`**: how each connection is doing, without a word of what anyone writes. [Diagnostics](docs/DIAGNOSTICS.md)
- **`reload <pack> check`** says what a reload would change. `reload <pack> triggers` (or `timers`, `conditions`) takes up only those, `reload <pack> undo` puts the old ones back.

**For players**

- The web client has tabs for quests, companions, vehicles, loot, money, the world and what characters of the game say. They show a copy; *Settings → Communication* can take them out of the main text. Telnet and Mudlet read the same lines in the same order as ever. GMCP clients that ask for `Yami.Line` are told what each line is about.

**Ashen Dominion**

- **The Sealed Works**, five rooms under the Survey Station in the Aetherite Fields: a hatch for those with a works card and some skill at hacking (or the Meridian Collective's trust), a checkpoint that knows its own, a terminal that can be talked round, a lockdown, condensers that never stopped, and a moisture trap to take home. Every world gets them at its next start.
- A watch tower under attack sounds its horn; a fight at the Redline Outpost sounds the siren.

**For packs**

- `condition`, `condition_kind`, `trigger` and `timer` *(DSL)*; `api.meets?`, `api.start_timer`, `api.stop_timer`, `api.timer_running?`, `api.about`; the event `:examined`.

**Hardening**

Long runs with many real connections that come, play, drop and come back, and tens of thousands of random commands, then the question who still knows somebody that has left. These faults were there before 1.3.0:

- **A bed or chair stayed taken by whoever logged out in it**, until the server's next start, and after a few such nights nobody could lie down there. Who rested on the ground was kept in memory the same way, with all they carried.
- Who had walked about in their own homestead or property, had an open combat tally, or logged out on a long walk stayed in memory.
- Creatures and things that no longer exist stayed in memory until the rolling check of saved objects (250 a second) had gone round once more: up to a minute in a large world.
- NPCs kept the players they had last fought; ended fights, cancelled combat events, a party's shares of past victories and effects of hours or days kept everyone they were about, once for each login.
- New tests hold all of it: after a session with a little of everything no part of the engine may know who has left (`test_leaving.rb`), and no command may fail with an error of the engine's, whatever six players type.

**Corrected**

- `reload <pack>` forgot the weather, the time set by staff and place conditions (flooded, alarmed, ...) that had changed since the world was last saved.
- The web client told the server how many characters fit on a line before its typeface had arrived, and never again: over a slow connection, pages were laid out a few columns too narrow or too wide.
- A quest's requirement of more than 120 characters was cut off there without a word, and could then ask for something else. It is kept whole, up to 1,000.
- The Studio's check of a conversation called a quest that exists only in the draft unknown when it was named with its area.

**Settings**

- The bundled configurations name the repository by its new name, `cgc44gbtf2-byte/YamiMUD-Ashen-Dominion`. A server keeps its own file; the old name there works as long as GitHub sends it on.

**Going back to 1.2.0** works: triggers and timers rest, and what asks for a combined condition stays shut ([what to know](docs/CONDITIONS.md#going-back-to-an-earlier-release)).

## 1.2.0 — Ashen Dominion on the new engine

The engine line 1.1.0 to 1.1.7 and Ashen Dominion 1.0.42 are one again. The game has the web client, the maps, the fuller help and every correction of 1.1.x, and everything it had itself. What 1.1.x brought is in the sections below. Worlds, characters, settings and the data format stay as they are; from 1.0.42 it hot-boots, without anyone being disconnected.

**In the browser**

- The new web client at `http://<server>:4080/` has the game's name, its words and a look of its own, *Ashen*: rust, sand and aether. The earlier client is still at `/classic`. Telnet and Mudlet work as before.
- **On a phone, pages fit the screen.** The client tells the server how many characters fit on a line; score, help, techniques and directions were laid out for 80 and broken at 40.
- The first buttons of a fight are the techniques you have learned. They were Attack, Shoot, Throw, Reload and the like, whatever you carry.
- Food, canteens, shelter kits and the heirloom offer *Eat*, *Drink*, *Fill*, *Pitch* and *Lineage* in the inventory.

**Maps**

- **All 200 rooms have a true place.** The ways of each area are drawn straight, and none crosses another. Without that, half of a city was "not in its true place, for want of room".
- Maps also show water, healers, storage and practice grounds: `map find water`, `travel water`.
- **A newcomer has their own capital on the map**, faintly until they have been there. Nothing else is told: the rest has to be found.
- `guide route <place>` also gives the command that walks there.
- Lists of places are numbered from 1 (`travel #2`). They showed ten-digit room numbers.

**Proficiencies**

- **Pyrokinesis, Cryokinesis, Electrokinesis and Geokinesis can be learned from trainers.** They asked for 100 in Elemental Magic, which nobody in this world teaches. Only who chose one of them when making a character had it; everyone else was turned away.
- **A sandstorm no longer costs a new character an ability.** The first abilities follow statistics, and a storm over the starting place lowered Perception by 30% at that very moment: a marksman began without *Marked Target*. They are chosen from what the character is, not from the weather.

**Help**

- Every command, proficiency, resource and condition of the game is described in three lines or more, with when to use it and an example.
- Help pages no longer name trainers of the engine's example world, where nobody here can go.

**Engine**

- `map_sketch` *(DSL)* says where an area's rooms are drawn, for maps only. Coordinates also decide what can be built where, so a pack could not tidy its maps without changing the world.
- `help_details`: the last pack's text for a page is shown, so a game can describe an engine pack's skill in its own words. `prereq :skill, nil` in `configure_rpg_skill` takes an earlier pack's requirements away.
- Resources that start empty, such as heat or aether exposure, carry `load` in `Char.Resources`. The web client called them "low" in red when all was well.
- Text maps: a long way is drawn through the empty places it crosses, and where rooms have places of their own the next area is drawn as far as it fits beside them. `map find garage` also finds garages whose room is not called so.
- Combat simulator (Studio and tests): a technique's weakening that was still running at the end of a battle stayed on that fighter for good, so results depended on what had been simulated before. Every battle begins with whole fighters now. Real fights were never affected.
- Web client: a pack's theme with an accent color but no button color left *Send* and *Sign in* without a background. Names in the equipment panel are not broken inside a word.
- `config/showcase.yml` runs the engine's own example world of 1.1.x, with data and ports of its own.

**Left out on purpose:** the packs for water, air and space stay off in this game. It has its own survival, and two systems for air, heat and thirst would contradict each other.

## 1.1.7 — Real browsers

The web client and the Studio were tried in real Firefox, real Safari and on telephones, against a real server. What that found is corrected here, and one more point from the review of 1.1.6. How it was checked: [docs/reports/1.1.7-release.md](docs/reports/1.1.7-release.md).

**Fixed**

- *Web client: questions were hidden.* Whatever asks something other than the game's own prompt was not shown in the browser: the questions when one makes an account, a new password, the lines of an editor, a conversation's choices. One could only guess that an answer was waited for. They are ordinary lines now.
- *iPad and other tablets.* The page was enlarged when one touched the command line, because its text was 15 px. Safari does that with anything under 16.
- *Studio map.* In an area whose rooms have no coordinates, a room that was dragged seemed to come back: the others were laid out around it again. They now keep the places where the map shows them, in the same step, which *Undo* takes back as one. A place where such a room is shown counts as taken.
- On telephones and tablets the buttons at the top were 33 px high. They are 36 now.
- Apple's browsers drew some symbols of maps and of the Studio's menu as colored pictures.
- `jump` listed places that no vehicle may enter (`no_vehicles`, `no_entry`, `no_teleport` on a room, its area or a zone above), and then refused them. The list and the jump now ask the same.

**For developers**

- `test/webclient/real.rb` walks through the game and the Studio in the browsers people have: Firefox, Safari, Chrome, an iPhone, an iPad, Android ([how](docs/WEB_CLIENT.md#browsers)). It needs only the browser and its driver.
- `.github/workflows/browsers.yml` runs that on GitHub's machines, when somebody starts it. Nothing in the engine, its tests, its releases or its updates needs it.

**Upgrading from 1.1.3 to 1.1.6:** put this archive in `deployment/engine/inbox`, then `update import YamiMUD-1.1.7-ready.zip`, `update validate 1.1.7`, `update hotboot 1.1.7`. Configuration and data stay as they are. Browsers that are open take the new client when their page is loaded again.

## 1.1.6 — Range and pumps

Corrections to drives and pumps that a review of 1.1.5 asked for. How they were checked: [docs/reports/1.1.6-release.md](docs/reports/1.1.6-release.md).

**Fixed**

- *Range.* A drive with a range, such as the warp drive, took a vessel to any place it knew when one of the two rooms had no coordinates or was on another map. It now refuses, and says why: too far, and by how much; no position on the map; on another map. It is asked again when the drive has charged. A jump that is refused or fails costs no energy and no time to cool down.
- A pack can have distances measured otherwise: `distance: :exits` counts moves through exits, `distance: :map_or_any` lets places through whose distance is not known ([how](docs/ENVIRONMENTS.md#long-ways)).
- `level`, which keeps a drive within one galaxy or the like, let it through when neither place belonged to any.
- A drive without `to` could take a ship into another vehicle, even into its own bridge.
- *Pumps.* Without any power in `life_support` the pumps of a running vessel worked at full strength, faster than with a little. Now nothing in is nothing out. `vehicle` and `pumps on` say so when that is the reason.
- A power system whose own default gives `life_support` nothing ran it as if it had its full share.
- A quest that can be taken again in an hour said "in 60 minute(s)" for its first minute.

**Upgrading from 1.1.3, 1.1.4 or 1.1.5:** put this archive in `deployment/engine/inbox`, then `update import YamiMUD-1.1.6-ready.zip`, `update validate 1.1.6`, `update hotboot 1.1.6`. Configuration and data stay as they are. Coming from 1.1.4 or earlier, read about 1.1.5 below as well.

## 1.1.5 — Water, air and space

Four new packs and one framework under them: people swim, dive, fly and float without weight; boats, submarines, aircraft and spacecraft go where cars do not; and places do something to whoever is not prepared. [docs/ENVIRONMENTS.md](docs/ENVIRONMENTS.md). Pure Ruby, no new service, and nothing changes in a game that does not use it. With it come the corrections to maps and navigation that a review of 1.1.4 asked for. How it was checked, and what was not: [docs/reports/1.1.5-release.md](docs/reports/1.1.5-release.md).

**For players**

- *Water.* `swim`, `dive`, `surface`, `float`, `sink`, `depth`, `water`. Breath that runs out, tanks and rebreathers, cold and pressure, currents that carry one off, equipment that floats or pulls down, a slow way up and a fast one.
- *Air.* Wings, hang gliders, flying mounts and spells; falls and parachutes; heights where the air gets thin; wind.
- *Space.* Orbits, a station, asteroids, a derelict ship, a moon. Weightlessness, thrusters, magnetic boots, tethers and suits.
- *Vessels.* Rafts, boats under oars and sail, launches, freighters, submarines, planes, gliders, helicopters, airships, shuttles, freighters and tugs. Hulls that leak, compartments with doors to shut, pumps, ballast, anchors, sinking, wrecks to dive to and to raise; life support, airlocks, shields, jump drives.
- *Fights* under water, on the sea, in the air and in space, in all six modes: harpoons, torpedoes, missiles, lasers; guns that point one way; target locks that need no light; `gun <target> at engine`; decoys and defense lasers.
- `environment` tells what a place is like and what it does, `gait` how one moves. 22 proficiencies with trainers. Otters, hawks and drones as companions, each with limits of its own.
- Three areas to try it: Saltmere, Skyfield, the Starport, from the Hall of Lands.
- The web client has a panel *Surroundings* and shows a vessel's state; both appear only where there is something to say. Seven more overlays on maps. Routes go only where the traveler can go.
- 15 new help pages.
- `policies` (or `rules`) shows YamiMUD's [policies and terms of service](docs/POLICIES.md), section by section; at the sign-in prompt too, for somebody who has no account yet. A game with its own name has its own file ([how](docs/OPERATIONS.md#configuration)).
- `wizlist` lists the staff: name and position. It is made from the roles accounts have now: whoever is promoted, demoted or banned is there or gone at once.
- The greeting shows the YamiMUD logo in text, with the version and how many are online. `who` is headed by the game's name and says how many of those online are staff. A game with a name of its own has that instead of the logo.

**License**

- [LICENSE](LICENSE) is now the YamiMUD Proprietary Software License, Version 1.0. YamiMUD stays private and all rights stay with LaWaylon Battles (Yami).

**For builders**

- Places: `atmosphere`, `wind`, `waves`, `humidity`, `toxicity`, `corrosion`, `salinity`, `turbidity` beside the attributes of 1.1.4, all inherited.
- Definitions: `environment_type`, `atmosphere`, `gravity_profile`, `movement_capability`, `exposure`, `environment_trait`, `hull_profile`, `life_support_system`, `vehicle_drive`, `combat_environment`, `environment_policy`.
- Any requirement of the game can ask for `medium`, `environment`, `gravity`, `pressure`, `depth`, `altitude`, `capability`, `transformation`, `combat_state`, `aboard`. Blueprints ask it of their site. Extraction has gases, liquids and frozen volatiles.
- The Studio tab *Water, Air & Space*: definitions, places, equipment and vessels, a preview, and what goes on now.
- Validation of all of it, in the game, the Studio and `--check-content`.

**For existing worlds**

- The new packs are off until you add them to `game.content_packs`. When you do, the areas you have stay as they are: `environment areas` lists them and switches single ones on ([older areas](docs/ENVIRONMENTS.md#older-areas)).
- Every mechanic has a switch, and `environments.severity` says how far a place may go: warnings, weaknesses, damage, death.

**For packs and clients**

- `api.environs`; 36 events, among them `exposure_started`, `hull_breached`, `vessel_sinking`, `vessel_sunk`, `drive_jumped`. GMCP `Char.Environment`, and `environment` in `Char.Vehicle`.
- `vehicle_throttled`, `vehicle_shield_hit`; `vehicle_departing` carries `ordered_by`; `vehicle_route_failed` carries `navigator` and `journey` and can be cancelled by a handler that finds another way.

**Fixed: maps and navigation**

- *Going back to 1.1.3.* Editing an area, zone or terrain while 1.1.3 ran lost its layers, map spaces, depths and the other attributes that came with 1.1.4. They are now also saved where 1.1.3 keeps them, and come back with the update forward. The first save after this update writes that copy for the whole world ([details](docs/MAPPING.md#upgrading-from-113)).
- *Services in routes.* A route asked only whether a service takes travelers on foot, on a mount or in a vehicle. It now asks everything that boarding asks: passes, flags, time, season, weather. A service that would refuse is left out, and when there is no other way the answer says what it wants, in words.
- *Vehicles on their way.* The autopilot had directions only, and drove through an exit wherever it had come to lead. It now knows which room each step is to reach. Before every step, and again when the step is complete, it checks that the exit still leads there and that the room is still on the map of the player who sent it. If not, it looks for another way, only over places they know, or stops and says why.
- With `pay`, `route` could offer a way that cost more than the traveler carried. Such ways are left out, and a cheaper one is tried.
- `travel` waits for the next ferry when this one is full. It used to stop there.
- On a journey by `travel` in a borrowed vehicle, tolls were taken from the vehicle's owner, and a service asked the vehicle for its conditions. Both are now the traveler's.
- A vehicle that was taken somewhere else while it drove by itself stood there with its autopilot on, for good. It now looks for a way from there, or stops.
- The autopilot could say "has arrived" in a room that was not its goal.
- `route` for a vehicle that tows another looks at both.
- Rooms that players build are on the map they were built on.

**Fixed: vehicles and combat**

- *Shields did nothing.* Machines had the resource, and its help page said that it takes the damage before the hull, but every hit went to the hull. Now it does what the page says ([VEHICLES.md](docs/VEHICLES.md#combat)). A vehicle of yours with the resource `shield` stands more than before; `vehicle_policy shield: { resource: false }` keeps the old behavior.
- A mounted weapon fired the projectile of the action, not its own, so that cannons shot arrows in the text and by the numbers of arrows.
- A crew could not aim at night or in fog, whatever its sensors showed. A locked target needs no light.
- `pilot <name>` and the like did not find the vehicle one was inside when it was dark outside.
- A lamp gave no light in places darker than night, such as a dark forest at midnight.

**Fixed: Firefox, DuckDuckGo and iPhones**

- In Firefox nothing could be dragged that is a button: techniques and items to the hotbar, slots, panels by their titles. Dragging no longer uses the browser's own way and is the same everywhere; `Esc` lets go.
- On iPhones the page was enlarged whenever a field with small text was touched, and text was selected while dragging in the Studio's map.
- In Firefox a sign-in button could stay gray after a reload.
- The Studio's inspector could not be hidden in Firefox before 121.
- [How each browser was checked](docs/WEB_CLIENT.md#browsers), and how to run the tests in Firefox and WebKit.

**Fixed: installing and updates**

- [Installing on a fresh server](docs/INSTALL.md): the whole way from an empty Ubuntu or Debian machine, with a service that starts the game by itself.
- A reserved account name, such as Yami, was refused with the rule for names, which it keeps. It is now called reserved.
- `bin/yamimud-supervisor --help` registered a release and started a server. It shows its options now.
- `update rollback` to a version that lacks a content pack named in the configuration cut everybody off, because that version does not start with it. It is refused now, with the names of the packs.

**Upgrading from 1.1.3 or 1.1.4:** put this archive in `deployment/engine/inbox`, then `update import YamiMUD-1.1.5-ready.zip`, `update validate 1.1.5`, `update hotboot 1.1.5`. Configuration and data stay as they are, and `update rollback` goes back ([details](docs/ENVIRONMENTS.md#upgrading)).

## 1.1.4 — Maps and navigation

Maps that draw themselves, an atlas in the browser, routes and automatic travel: [docs/MAPPING.md](docs/MAPPING.md). One mapping system, in pure Ruby, for the text map, the browser, GMCP, the Studio and vehicles. How it was checked, and what was not: [docs/reports/1.1.4-release.md](docs/reports/1.1.4-release.md).

**For players**

- `map` draws rooms with the ways between them, one-way exits, floors above and below, ways into other areas, markers and your route; compact, expanded, or in words (`map text`). Also `map area`, `map world`, `map floor`, `map layer`, `map find`, `map legend`.
- Markers for shops, banks, trainers, stations, lairs and more; your own markers, bookmarks and notes, kept with your character on the server.
- `route <place>` shows the way: short, safe, fast or economical, with what to avoid, its length, time and tolls. `travel <place>` walks it by ordinary moves, stops for a fight or a closed way, gives way to you as soon as you move, and pays tolls only with your word. In a vehicle the autopilot drives it.
- An atlas over the whole browser window (Alt+M): local, area, region, world, transport and territories; floors, layers and spaces; twenty overlays; search; drag, wheel and pinch; the way to a chosen room. The small map is drawn anew, and *Go there* uses `travel`.
- Ferries, trains, lifts and other services with timetables, places and fares, for passengers and, where they allow it, mounts and vehicles.
- Party members, companions, mounts and own vehicles on the map. `map share <marker>` shows a marker of yours to your party, `map share off` hides you from it.
- Help pages: maps, navigation, map places, map levels, transport, web map.

**For builders**

- Map spaces (maps of their own), ten layers, named floors, bounds and scale; `map_space`, `map_layer`, `water_depth`, `current`, `pressure`, `gravity`, `radiation`, `oxygen` on zones, areas and rooms (shown, not simulated). More levels of the world's hierarchy.
- The Studio's map moves many rooms at once, links to a new room in one drag, paints terrain and layers, places markers, copies floors, moves areas, lists ways into other areas, and shows rooms on one place.
- Checks of maps: errors, warnings, and notes for what is unusual but fine. `--check-content --strict` never fails for a note.
- Rooms whose place is taken are drawn beside it. They used to be left out.
- The showcase has a demonstration: Tidegate Harbor, the Undertide, Lantern Isle.

**For packs and clients**

- `map_space`, `map_layer`, `map_marker_type`, `map_marker`, `map_overlay`, `transport_service`, `world_level`; `layer:` of a terrain; zones as data in `content/<pack>/geography.json`; `api.map`; events `map_revealed`, `travel_started`, `travel_paused`, `travel_finished`, `travel_stopped`.
- GMCP `Yami.Map`, for any client that asks. `Room.Info` gains `layer` and `floor`.

**Fixed**

- What a character knows is decided in one place, for every map. Before, a room only passed through in the dark showed its name and ground on the browser's map, and the browser kept the rooms of a house after the right to enter it had ended, until the page was loaded again.
- In the Studio, linking two rooms by dragging did nothing in real browsers: the map did not see on which room the mouse was let go.
- A new room in a draft no longer brings three error messages in the Studio.
- Many background jobs at once held the game loop longer than one slice, and the oldest got nearly all of the time. They now share one slice and take turns.
- When two rooms had the same coordinates and one moved away, the other was missing from the index of coordinates until a restart.
- Looking for tolls remembered every exit it was asked about, without end.

**Upgrading from 1.1.3:** put this archive in `deployment/engine/inbox`, then `update import YamiMUD-1.1.4-ready.zip`, `update validate 1.1.4`, `update hotboot 1.1.4`. Configuration and data stay as they are, and `update rollback` goes back ([details](docs/MAPPING.md#upgrading-from-113)).

## 1.1.3 — A new web client

The browser client is now a full game interface: [docs/WEB_CLIENT.md](docs/WEB_CLIENT.md). Still pure Ruby, with nothing to build or install. How it was checked, and what was not: [docs/reports/1.1.3-release.md](docs/reports/1.1.3-release.md).

**The client**

- Panels for resources, statistics, effects, equipment, inventory, map, people and things, target, party, companions, mounts and vehicles, quests and proficiencies, techniques and money. Each can be moved, resized, folded or hidden.
- A display for fights: the round and the time to the next, what you are doing and its stage, what is next, reactions, target, a boss's health and phase. Every line of a fight has a sign and a colour for what it is.
- Hotbars with pages, drag and drop, keys, cooldowns, costs and reasons; a map that is explored, searched, marked and walked; communication tabs with unread counts and search; history, completion, aliases and writing several lines; logs that stay in the browser.
- A layout for phones: large labelled bars, a direction pad and swipeable buttons that turn to techniques in a fight; the keyboard hides neither the command line nor the newest text.
- The YamiMUD logo, with a theme of its black, ruby and white, while a game goes by the engine's name; five neutral themes; typefaces served with it (JetBrains Mono, Instrument Sans, Tektur; SIL Open Font License); every colour and font adjustable, settings for each character; screen reader, keyboard, colour vision, contrast and motion options.
- It comes back by itself after a lost connection and sends nothing twice.
- The earlier client is still served, at `/classic`.

**The YamiMUD look everywhere**

- A presentation theme `yamimud`: rooms, help pages, score, fights and every other screen in the logo's black, ruby and white, in Telnet clients as in the browser. It is what `default` means while the game is called YamiMUD. A game with its own name, or a pack's `default: true` theme, stays as it was; `theme classic` brings back the old colours for a player, `presentation.theme: classic` for all.
- A theme can have a `palette`: what the sixteen plain colours look like, so that text written with `{cyan}` follows the theme too. In the web client the game's text takes the colours of whichever theme the player chooses.
- The Studio has the same look and logo, the client's typefaces, and gives an editor the whole width while there is nothing to inspect. Its former theme is called Slate.
- On the score sheet health, stamina and energy have their own colours, as in the HUD. Exits have the theme's.

**Help, in plain words**

- All 140 skills, 21 techniques, the statistics, resources and combat states, and 90 command pages are rewritten in short, plain sentences: what a thing does, what you need and what to type. So are the lines the pages make up themselves.
- A skill's page has "How it increases", worked out from the game's rules: "This skill increases when you hit an opponent with an axe." It used to say "It grows with use" of skills that nothing raised. Those now say so.

**Skills that rise with use** (example pack `skills`)

- New: axes, staffs, whips, thrown weapons and guns; weaponsmithing, armorsmithing, leatherworking, tailoring, jewelcrafting, alchemy, cooking, carpentry and engineering; logging and fishing. Polearms count for Spearmanship, maces for Hammer Mastery.
- Parrying, Blocking, Blacksmithing, Archery and four others had rules but nobody to teach them, so they never began. They begin with the first use.
- Blacksmithing rose with cooking, and Mining with fishing. Each now rises with its own work only.
- Monster Knowledge was tied to an achievement that doesn't exist. It comes with "First Victory".

**For packs:** `web_theme` and `web_client` give a game its look, name and words as checked data; the event `web_actions` adds commands for items.

**In the engine**

- `Yami.UI.*` GMCP messages, only for clients that ask. Other clients see no difference.
- `@4f0c2b91d3aa` in place of a name means exactly one thing (`WebUI::Reference`).
- Settings: the `webclient` section.
- A companion's, achievements' and other panels' data are sent again when a web client reconnects to a character still in the world; they came only with the next change.
- Fetching the page no longer uses up `security.connections_per_minute`.

**Fixed**

- `Char.Login.Credentials` let a client log in over an unencrypted connection with `security.allow_plaintext_login: false`. It is refused, as at the prompt.

**Upgrading from 1.1.2:** put this archive in `deployment/engine/inbox`, then `update import YamiMUD-1.1.3-ready.zip`, `update validate 1.1.3`, `update hotboot 1.1.3`. Configuration and data stay as they are. A server with its own `websocket.client_file` goes on serving that.

## 1.1.2 — The showcase as a pack of its own, and fair eating

The ready-to-play release: all 24 packs, round-based combat, the Studio (this machine only), updates from local archives and strict content checking are on. How it was checked, and what was not: [docs/reports/1.1.2-release.md](docs/reports/1.1.2-release.md).

**Fixed in the engine**

- Outside rounds mode, several of one action queued in advance skipped its cooldown: only the first had to be ready. Each now has to be when its turn comes.

- Queues of an NPC's next decision and of a resource's next threshold kept every entry that had been replaced until its time came: in long fights they grew, and held on to characters who had left. They are cleared as they grow.
- `feed` with a number far too large for a list failed inside.
- "You need a anvil", "1 members", "There is no contract ." and the like: articles, plurals and missing names are right.
- Two lines said to a whole room gave away the names of people who are known only by their looks.

**Help**

- Every page describes its subject in three lines or more: 390 commands and topics, 140 skills, 21 techniques, the statistics, resources and combat states. Packs add theirs with `help_details` ([docs/HELP.md](docs/HELP.md#descriptions-112)).
- All 140 skills say what they are; none did.

**The demonstration world**

- The rooms and ways that joined the example areas are an optional pack, `showcase` ([docs/SHOWCASE.md](docs/SHOWCASE.md)). The ready-made 1.1.1 had put them into the engine's own packs, which then couldn't be used without each other. Every room and what it does is still there.
- In a fight, `eat` and `drink` are a combat action: prepared, interruptible, with recovery and a cooldown, by the rules of the fight's mode. They were done at once, as often as typed. Out of a fight nothing changed. The item goes only once what it gives has been given.
- The Cafeteria counts a guest's servings wherever they are, and by the hour; they are bound to their guest, can't be sold, and spoil. All of it can be set. Dropping or storing food got around the old limit.
- The Viewing Gallery's `watch` follows the engine's rules of perception and recognition. It named everyone, the hidden and invisible too.
- The newcomer's purse is given once to each new character. Characters from older saves had been given it as well.

**New**

- [docs/PACKS.md](docs/PACKS.md): what each pack needs, held true by a test that checks and boots each.
- For packs: `pack?(:combat)` tells whether another pack is on.
- `config/yamimud.yml`: the `showcase` section; `strict_content` is on.

**Tidied:** the change notes for 1.0.35 and earlier, old release reports and old benchmark output are left out, and version tags are gone from code comments.

**Upgrading from 1.1.0 or 1.1.1:** put this archive in `deployment/engine/inbox`, then `update import YamiMUD-1.1.2-ready.zip`, `update validate 1.1.2`, `update hotboot 1.1.2`. Your configuration and data stay as they are; the showcase and strict checking come on when you add them to your own configuration.

## 1.1.1 — The engine's part of 1.0.36

What 1.0.36 changed in the engine, without the game it came with.

**Fixed**

- Whoever stood in the world when the server started had none of what they should wear and wield, until killed once and back. They have it from the start, in a world saved before too.
- A technique that only does harm gave its skill no practice; it does when it lands.
- Shops refused an item's full name: `buy bone arrow` and `buy 100 pistol rounds` work. Up to 200 of what stacks in one purchase.
- What a shop has begun to sell since the world was made starts with its stock instead of none. A starting stock above `max_stock` is kept, and a quarter of it comes back each restock.
- `list` at a vehicle dealer said "Nothing for sale". It shows the vehicles, and `buy <vehicle>` works.
- `board training mech` boards it: its last word was taken for a seat. A machine that is switched off says that `start` powers it up.
- In rounds, a technique typed between beats is chosen for the next round and says so; "is already next" names a command that works in every mode (`cancel queue`).

**New**

- A help page for every statistic, resource, skill, technique and combat state: `help <name>`, made from the definitions, with the reader's own numbers. `techniques <name>` shows the same page. [docs/HELP.md](docs/HELP.md#pages-for-everything-in-the-game-1036)
- Basic attacks every round beside techniques, for a rounds mode that asks for them: `basic_attacks`, in a pack's mode or as `combat.basic_attacks`. Off by default. [docs/COMBAT.md](docs/COMBAT.md#basic-attacks-beside-techniques-1036)
- For packs: `presentation_theme ..., default: true`, the look of a game for everyone who chose none; `help_topic ..., reference:`; an action's `does:`; a shop's `delivery`, the room its vehicles wait in.

Better here than in 1.0.36: a statistic's page also knows the rounds mode a server's configuration chose, and every technique of the bundled packs has a line of its own.

**Upgrading from 1.1.0:** `update import YamiMUD-Engine-v1.1.1.zip`, `update validate 1.1.1`, `update hotboot 1.1.1`. The data format and your configuration stay as they are.

## 1.1.0 — The standalone engine

The engine and its 24 bundled packs, without any one game: everything 1.0.1 to 1.0.35 changed in them is here, and Ashen Dominion, developed beside it, is a project of its own.

**Updates from your own machine**

- `update import` stages a release from a folder, `.zip`, `.tar.gz` or `.tar` in the inbox or another approved folder (`deployment.local_sources`). A repository on GitHub is optional and off by default. [How](docs/DEPLOYMENT.md#local-releases)
- ZIP archives are read by the engine itself, with the limits and refusals tarballs have.
- `update rollback` says that the game runs the newer release until the next restart or `copyover`, and that `--hotboot` does both at once.
- `update validate 1.1.0` finds the release called `v1.1.0`.
- Fixed: `update fetch --local` ignored `--sha256`. A checksum now counts, also one lying beside the archive.
- Fixed: a link inside the inbox could lead an import to a folder outside it.
- Fixed: a folder was copied before its size and links were looked at.

**Checks on your own machine**

- `rake validate` replaces the GitHub workflows: syntax, configuration, all packs, references, the suite on both reactors, and the release archives. `rake release` makes the archives. [How](docs/DEVELOPMENT.md#validating-a-release)

**Also fixed**

- **A rollback under the supervisor's sandbox never finished.** The link moved, but the server then tried to write a record only the supervisor may write: `--hotboot` didn't reboot (and once it did, waited forever for a confirmation), nothing was told, and every later update was refused as "still in progress". The supervisor writes it now, and a rollback ends when the older release is healthy.
- A staged release that lacks a pack this server runs says so at once, not only when it is applied.
- `saveall`, `backup` and the scheduled backup could miss what was written on boards and in journals in the last five seconds, and wear from a fight still going on: those systems keep their own files and were not asked. They are now, and one that can't save is reported instead of "Saved."

**Neutral again**

- The defaults of 1.0.0: the example world, the name YamiMUD, coins, no public address, no repository.
- Combat is as in 1.0.0 unless you choose rounds: `combat: { mode: rounds }`.

**Upgrading from 1.0.0:** [the steps](docs/OPERATIONS.md#upgrading-from-100). The data format is the same.

## 1.0.42 — The whole roster, weighed

All 396 attacking techniques and every kind of weapon were measured in fights, and every technique that could be was used once to see what it charges. Costs and cooldowns were always charged as listed. What they bought was not always fair, and some things did not do what they said.

**Techniques**

- **Dagger, thrown, pistol, bow and shotgun techniques keep up.** They did as little as a third of what others of their kind and rank do, because each was a multiple of a light weapon's small damage. Grandmaster ultimates did anything from 24 to 137 damage; now 58 to 128.
- A few far above the rest came down: Foresight Shot, Shredder Belt, Walking Fire, Heart Shot, Three-Room Shot, Psychic Lash, Frag Toss and some others.
- **The first arts cost what other schools' do:** Aether Bolt 4 energy (9 before), Mind Spike 3 (8), Force Shove 3 (7), Kinetic Lance 5 (10), Flame Bolt 3 (10), and so on. Aether Bolt is ready every 6 seconds; it said 4, and nobody could pay for it more than every 13.
- Nova Burst, Titan's Frame, Overdrive, Alpha Strike and most healing touches cost about a third less. Stim Shot, Triage and Calming Hand cost a few stamina more.
- Dread Whisper, System Crash and Blood Curdle hurt as well as weaken.
- Shield Bash, Thunder Volley, Charged Arrow, Phantom Cut, Sovereign Blade and the other older techniques are worth their rank. Regenerative Aura asks for 14 Energy Control, not 40; Restorative Pulse 12, not 20.

**They do what they say**

- **Selling techniques help you sell.** Scrap Haggling, Claim Marker, the weapon, armour and relic appraisals and Bulk Contract raise what a sale brings (they made buying cheaper). Market Exploit, Monopoly and Baron of the Exchange do both.
- Tourniquet, Cauterise, Combat Surgery and Stabilise stop bleeding. Purify, Purge Toxins and Stabilise end poison.
- Dew Collection gives water, a little, every 15 minutes (it gave stamina).
- A weakening blow does its weapon's or element's kind of damage, not "psychic".

**Passives**

- **Merchant Prince:** 10% off everything and 10% more for every sale, on top of the bargainer's discount. It did only what the common Bargainer does.
- **Master Builder:** 25% more done each time you work on a building. It did nothing but teach Construction faster.
- **Iron Constitution:** stamina comes back 15% faster. **Sandwalker:** also 10% Speed and Perception in a storm.
- Characters who already have them get this at their next login. A passive's help page says what it gives.

**Weapons**

- **Mastering any weapon makes your ordinary attacks with it more frequent,** up to 20% at Master. It did only for swords, spears and fists.
- Daggers, polearms, hammers and energy weapons did up to half as much again as the rest in ordinary attacks and do less; axes and swords a little more.
- **Polearms can use every Spear Mastery technique.** Shock batons can use Blunt Weapons techniques, and now and then stun.
- The statistics suggested to a new character include what their weapon or art hits with. Energy weapon users were advised Perception and no Ability Output, and a page told whoever held none that they go by Strength.

**For other games**

- `combat.staunch(entity, injury_id)` stops a wound bleeding and leaves the wound.

Upgrading from 1.0.36 or later: `update fetch v1.0.42`, `update validate v1.0.42`, `update hotboot v1.0.42` (from 1.0.37 to 1.0.40: `update apply v1.0.42 --approve-migration`, see 1.0.41). No configuration change is needed.

## 1.0.41 — Hot-boots again

- **Updating from 1.0.36 no longer asks for a data migration.** 1.0.37 lengthened a log message in the file that saves the world, and the updater treats every change to that file as a migration: `update hotboot` was refused with "Migration update (persistence/schema files modified (1)) requires explicit approval". Saved data never changed. The file is as it was in 1.0.36.
- When the updater does ask for that approval, it names the files that made it ask.
- A test fails if a release touches one of those files without saying so.

Everything in 1.0.37, 1.0.38, 1.0.39 and 1.0.40 is included.

Upgrading from 1.0.36: `update fetch v1.0.41`, `update validate v1.0.41`, `update hotboot v1.0.41`. No configuration change is needed. A server already on 1.0.37 to 1.0.40 gets the old file back, which counts as a change to it: use `update apply v1.0.41 --approve-migration` there.

## 1.0.40 — The fallen get their share

- **If you fall in a fight and your party goes on to win, you get the share you earned**: Legacy, coin, quest kills, and the boss on your record. Until now a party paid only the members still nearby, so the one a boss knocked out woke at home with nothing. Someone in no party was already paid.
- You must have earned it (damage, healing, protecting or helping others), fallen in that same fight within the last 15 minutes, and still be in the game when it ends. Walking away still earns nothing.
- When you wake while your party is still fighting, you are told so.
- Loot is as before: it waits where the enemy fell, for a limited time.

**For other games**

- `party_policy rewards: { fallen: true }` ([docs/PARTIES.md](docs/PARTIES.md)). It is off by default.

Upgrading from 1.0.36 or later: `update fetch v1.0.40`, `update validate v1.0.40`, `update hotboot v1.0.40`. No configuration change is needed.

## 1.0.39 — Aim, not muscle

- **Pistols, rifles, sniper rifles and bows hit harder with Perception**, not Strength: ordinary shots and techniques alike. Cannons, scatterguns, thrown knives and everything you swing still go by Strength, energy weapons by Ability Output. With 30 Perception and 15 Strength a shot does about 16% more than it did; whoever raised Strength for a rifle hits softer.
- The spread the game suggests to new marksmen was mostly Perception already, which did nothing for their damage. Now it does.
- At 45 Perception (it was Strength), their techniques that take two rounds or more to prepare take one fewer.
- `inspect <weapon>` says which statistic a weapon grows with. `help perception`, `help strength` and each technique's page say so too.
- The detailed combat breakdown named the wrong statistic for techniques that don't go by their damage type's.
- Creatures hit as hard as before.

**For other games**

- A weapon profile may name its own statistics: `profile :fire, stats: { perception: 1.5 }` ([docs/EQUIPMENT.md](docs/EQUIPMENT.md)).

Upgrading from 1.0.36 or later: `update fetch v1.0.39`, `update validate v1.0.39`, `update hotboot v1.0.39`. No configuration change is needed.

## 1.0.38 — Elemental auras, armed creatures, better fists

**Auras**

- **Clad in ice, fire or lightning, you are dangerous to stand next to.** While Ice Armour lasts, foes who fight you hand to hand may be chilled: slower blows, harder to get away, and techniques that take longer to come back. The same for fire, lightning, poison, acid, aether, void, mind, force and sand, each with its own effect. Guns and arts from a distance are safe.
- It comes from 18 techniques while they last (Ash Cloak, Static Field, Aether Shell, Kinetic Shield, Heart of Winter...), from 14 rare pieces of gear, and from 20 creatures made of an element.
- An effect weakens techniques as well as ordinary blows. A jolt can break off what a foe is preparing.
- `look` shows what someone is clad in and what has caught them. `help auras` lists everything; a technique's help page gives its chance.

**Creatures**

- **Creatures with guns shoot them.** Reavers, bandits, claim jumpers and several elites and bosses had no rounds and used their fists. They never run out, and leave no extra rounds behind. Expect them to be tougher; their guns were tuned so that elites are still a pair's fight and regional bosses three's.

**Fists**

- **Beginners can win with Unarmed Combat.** Trained hands strike faster from the start and get through some armour. New characters win 56% of even duels (29% before); in heavy armour it was 5% and is 55%.

**For other games**

- `combat_policy npc_ammo: "supplied"`, and `combat_formula(:cooldown)` ([docs/COMBAT.md](docs/COMBAT.md)).

Upgrading from 1.0.36 or 1.0.37: `update fetch v1.0.38`, `update validate v1.0.38`, `update hotboot v1.0.38`. No configuration change is needed.

## 1.0.37 — Hardening

**Memory**

- **Characters who left stayed in memory**, with all they carried: anyone who had fought or practised, until the server restarted, and everyone else for up to about three hours. They are let go as they log out.
- **Every creature you killed stayed in memory** while you went on hunting: each fight passed on what had been done to all the earlier ones' dead. Only what still lives is carried from fight to fight now; shares in a boss that got away and was caught again are as they were.

**Speed**

- A list of all techniques is about seventeen times faster the first time, and practising in a fight costs a tenth of what it did: a large fight takes 10 to 20% less processor time.

**Skills and techniques**

- **Twelve techniques no one could learn are taught by trainers**: Shield Bash, Guarded Counter, Guardian Stance, Flame-Infused Blade, Burning Crescent, Crimson Blade Storm, Crescent Strike, Phantom Cut, Flame Bolt, Thunder Volley, Restorative Pulse and Regenerative Aura. Three of them were too weak to bother with and are stronger.
- Ninety-six skills that belong to the engine's examples and do nothing in the Ashen Dominion are no longer listed, sold by trainers or given a help page. Whoever learned one keeps it.
- `skill <name>` printed its card and then a page of the program's own data.
- Mastering a proficiency means reaching Master. The game read the rank's name as 0 and took everyone to have mastered everything they knew.
- Reasons a technique is locked name the rank, not a number.

**Fixes**

- `feed` with an enormous number ended in an error. So did a number like that at the character menu.
- Construction workers, building upgrades, territories and freight routes were shown by internal names; `build hire` takes a worker's name of several words.
- A companion's bond from time together was changed without being marked to be saved, and is now counted by the minute.
- Two companions' evolution descriptions stopped at a comma. Several sentences in technique pages said a word twice or lacked an article.
- `help outfitters` (or `help ammo`) says where beginners buy weapons, ammunition and a first vehicle; `help vehicles` and the handbook mention it.

**For other games**

- `skill_policy out_of_play: [...]` hides bundled skills a game has no use for ([docs/SKILLS.md](docs/SKILLS.md)).

Upgrading from 1.0.36: `update fetch v1.0.37`, `update validate v1.0.37`, `update hotboot v1.0.37`. No configuration change is needed.

## 1.0.36 — Basic attacks every round, help for everything, shops for beginners

**Ashen Dominion: fighting**

- **Basic attacks go on every round**, while you prepare, use or recover from a technique. How many depends on your Speed and your weapon; `combat` shows it. Creatures and companions do the same.
- **Just type the technique**, its name or its shortcut, at any time in a fight: it is used at the next free round. `queue` still works but is never needed. `cancel queue` forgets a choice.
- Defending yourself from ordinary blows costs no stamina. A `dodge`, `block`, `parry` or `counter` you choose does.
- Techniques, weapons and two opponents (Drill Champion Korva, the Reaver Warlord) were measured again and adjusted. Pistols pierce armour better.

- **Opponents have their weapons and armour from the start.** Every creature and boss standing in the world when the server started (or was updated) was bare-handed and unarmoured until it had been killed once and came back; 52 of them. They fight as they were always meant to, which is harder than what you may be used to.
- Opponents balanced anew by a release (this one's, and the bosses of 1.0.35) change in a world that already exists too, as they next appear, unless a builder has changed them.

**Training**

- Ordinary punches and knuckle weapons practise Unarmed Combat; they never did.
- A technique that only does harm (Aether Bolt, Ember Dart, Force Shove and most aether arts, devices and tricks) practises its proficiency when it lands; before, only those that healed, strengthened or weakened someone did. Taking a stance counts too, and so do the techniques of mech piloting, desert survival and tracking.

**Shops**

- **An outfitter where newcomers arrive in every capital** (Quartermaster Hesk, Ness of the Lower Stair, Kitmaster Oru, Old Sabbat), selling everything a proficiency starts with: all starting weapons, armour and tools, and all six kinds of ammunition by the thousand. Shotgun shells, arrows and throwing knives, and the weapons for them, were sold nowhere; other shops hold 20 rounds.
- They sell two first machines that anyone can drive: a patched trike (300 drams) and a training mech (1,500 drams), delivered to the capital's garage (for Hollowmere, to the top of its stairs).
- They appear in an existing world by themselves; your shops are not touched.
- `list` at any vehicle dealer shows the vehicles (it said "Nothing for sale"), and `buy <vehicle>` works there.
- `buy bone arrow` and `buy 100 pistol rounds` work: full names were refused. Up to 200 of what stacks in one purchase.
- `board training mech` boards it (its last word was taken for a seat), and a machine that is switched off says that `start` powers it up.

**Help and colours**

- **A help page for everything**, about 1,300: every statistic, resource, proficiency, technique, passive and combat state. `help <name>`, or a technique's shortcut. A technique's page has how to use it, what it costs and needs, what it does with your own numbers, and what each rank gives.
- **The Ashen theme is the default** for everyone who hasn't chosen one, with no change to your configuration. `theme classic` brings the old colours back.

**For other games**

- `basic_attacks` for a rounds mode ([docs/COMBAT.md](docs/COMBAT.md#basic-attacks-beside-techniques-1036)), help pages from definitions and `reference:` topics ([docs/HELP.md](docs/HELP.md#pages-for-everything-in-the-game-1036)), `presentation_theme ..., default: true`. A shop whose starting stock is above its `max_stock` keeps that much and gets a quarter of it back each restock.

Upgrading from 1.0.35: `update fetch v1.0.36`, `update validate v1.0.36`, `update hotboot v1.0.36`. No configuration change is needed.

## 1.0.35 — Combat in rounds

**Ashen Dominion fights in rounds of two seconds**

- Everyone acts at once, one thing at a time. An ordinary attack takes a round; heavy guns and sniper rifles take one to prepare first. Typing faster, or having many techniques ready, gains nothing.
- Techniques go by their stages, each told under its name: PREPARATION, EXECUTION, RECOVERY. A quick technique is prepared and used in one round, a stronger one takes a round to prepare, an ultimate two; every technique takes a round to recover from.
- A fight opens with where it is and who fights whom, and each round has a heading.
- Preparations are told to everyone there and can be broken off: by a stun, silence, a hold, a staggering blow, being moved or losing the weapon. An ordinary hit doesn't.
- `dodge`, `block`, `parry` and `counter` are reactions: once a round, for a little stamina, also while you prepare. They work twice as well against something you saw coming.
- `queue <technique>` chooses what you do next, `cancel action` breaks off what you are preparing, `combat` shows the round, your action, what is next and your reactions. `combat rounds off` hides the headings. `help rounds` explains it.
- Creatures, bosses, companions and vehicles keep the same rules.
- Damage was converted by measurement: techniques, creatures and bosses are worth about what they were. Between players the builds are closer to each other than before; swords, fists and pistols gained, sniper rifles and fire lost some ([measurements](docs/games/ASHEN_DOMINION.md#rounds)). Lengths and tuning are in `data/rounds.yml`.

**For other games**

- Rounds are an engine capability: the mode `rounds`, or a mode of your own with `rounds: true`; `combat.mode` in a server's configuration. New action fields, messages for each stage and `Char.Combat` fields: [docs/COMBAT.md](docs/COMBAT.md#rounds-1035). The other modes work as before.

**Also fixed**

- `attack` with a gun in hand opened with a punch.
- A combat simulation's `mode` was ignored.
- After reconnecting to a fight, your ordinary attacks didn't go on until you typed something.
- "No help found" suggested topics by their internal names.
- Every change of a skill checked every technique in the game in full, which was half the work of a fight. Combat takes less than half the processor time it did, in every mode.
- Help pages broke their lines twice on a narrow screen. Paragraphs now fit the reader's width.
- Four bosses were made stronger, to stay fights for the same number of players in rounds: Ashmaw, the Buried Leviathan, the Gatewarden Prime and the Bridgekeeper. The Shardfall Golem was made a little weaker.

Upgrading from 1.0.34: `update fetch v1.0.35`, `update validate v1.0.35`, `update hotboot v1.0.35`. No world, player or configuration change is needed. To keep the old combat: `combat: { mode: hybrid }` in your configuration.

## 1.0.34 — No wait when connecting, and `quit` disconnects

- `Account name:` arrives with the welcome screen. It came 0.8 seconds later: since 1.0.14 a prompt waits for a quiet moment, so that a fight doesn't repeat it after every blow, and the login screen waited too. In the game that is as it was.
- **`quit` left you connected after a hot update.** The game said goodbye and saved, but the connection stayed open until the client closed it. The password workers start with the new process, and after a copyover the players' connections are open by then, so each worker kept a copy. Closing now ends the connection whoever holds a copy, and workers let go of theirs. The same went for anyone else the server disconnects (kicked, timed out, banned).

Upgrading from 1.0.33: `update fetch v1.0.34`, `update validate v1.0.34`, `update hotboot v1.0.34`. No world, player or configuration change is needed.

## 1.0.33 — Sit, rest and sleep anywhere, and a furnished dug-out

**Homesteads (Ashen Dominion)**

- A homestead's dug-out shelter now holds what its description lists: a cot to `sit`, `rest` or `sleep` on, a lamp (`operate lamp douse` and `light`), and the strongbox it had.
- A hatch covers it. `cover` and `uncover` close and open it from the yard or from inside. Closed, only the owner and those they let in can open it; `lock hatch` bars it.
- Homesteads that stand already get all of this at the next start, with the hatch open. Doors and names their owners added stay.

**Sit, rest and sleep**

- `sit`, `rest` and `sleep` work without furniture (or on what is there), by themselves or with `on ground`, `on the floor`, `down` or `here`. Until now they needed a bench or bed, the Ashen Dominion has none, and `sleep` was no command at all, though the game tells you to rest after a defeat.
- Health, stamina and energy come back faster. The ground gives half of what furniture adds; a room with a bed (such as a homestead's sleeping loft) gives all of it.
- `stand` or `wake` gets you up. So does walking on, or being attacked. You can't lie down in a fight.
- Others see it: "Marla is asleep here."
- For packs: the event `posture_changed`; `engine.interactions.use_ground(actor, "rest")`.

Upgrading from 1.0.32: `update fetch v1.0.33`, `update validate v1.0.33`, `update hotboot v1.0.33`. No world, player or configuration change is needed.

## 1.0.32 — Statistics grow with use, and safer documentation tools

**Statistics grow (Ashen Dominion)**

- Using a proficiency builds the statistics it leans on, and blows taken from creatures build Durability and Reflexes: slowly, up to +10 for each above where it began. `growth` shows how far you are. The pace is in `data/growth.yml`; characters you already have begin at +0 and lose nothing.
- Training grounds count too: half as fast, and only the first +2.

**Training grounds give progress (Ashen Dominion)**

- Practice targets now practise your proficiencies, at half the pace of a real opponent and up to Adept, with the techniques and abilities each rank unlocks. A companion's abilities improve on them too. Bond, loot, Legacy and achievements still take real opponents. `training` in `data/assistance.yml` has the numbers.

**Fixed: practice that was never given**

- An ordinary attack didn't tell the skills what weapon it was made with. A weapon's proficiency was practised by techniques at most, and Axe Mastery, the guns, Archery and others by nothing. Plain blows now count, for every pack whose skills ask for a weapon.
- Swordsmanship, polearms, Unarmed Combat, Evasion, Battlefield Medicine and Mining are practised by doing them again, not only by their techniques.

**Documentation tools**

- `bin/gen-docs-html` and the `rake docs` tasks empty their output directory first. They now accept only one that is new, empty, or made by them before, and never the source tree, your home directory or a symbolic link. Refusing deletes nothing.
- Private pages have their own place (`rake docs:private_html`, in `docs/generated/private-site`), are marked private on every page, and are refused where public pages are, and the reverse.

**Also fixed**

- `config/ashen_dominion.yml` listens for WebSocket on 5080 but advertised 4080. It now advertises 5080. `config/yamimud.yml` was right (4080 on both) and is unchanged.
- A password worker that ignores the request to stop (one only just started, on a busy machine) is ended after a second, so a copyover never leaves it behind.

Upgrading from 1.0.31: `update fetch v1.0.32`, `update validate v1.0.32`, `update hotboot v1.0.32`. No world, player or configuration change is needed.

## 1.0.31 — Tidier character creation, exhaustion in fights, faster `score`

**New characters (Ashen Dominion)**

- Character creation keeps its shape on narrow screens: the rule under each step is as wide as the screen, the proficiencies are one to a line where two don't fit, and a statistic stays with its number. 1.0.30's wrapping broke these below 67 columns.
- Sentences go on at the margin, not under an odd indent, at any width.
- A blank line between the welcome and the room, and "You have learned Navigation." no longer follows it (Navigation has begun by then, as before).

**Exhaustion means something in a fight (Ashen Dominion)**

- When your stamina falls to 5% you are exhausted until it is back to 20%: techniques deal a fifth less damage and miss more, energy techniques too. Basic attacks, defences and heals are unchanged. Before, it stopped you walking and nothing else. It shows as a combat state, `autotech reserve stamina 20%` avoids it, and the numbers are in `data/balance.yml`: [docs/games/ASHEN_DOMINION.md](docs/games/ASHEN_DOMINION.md#1031-exhaustion).
- Someone below 20% stamina now "looks out of breath"; only the exhausted look exhausted.

**Faster**

- `score` takes about 3 ms instead of 21, and a line that is no command about 5 ms instead of 24 (measured on the build machine; the whole game waits that long each time). Both worked out why each of about a thousand techniques is locked and then threw it away. The answers are the same; a test compares them with the full check.
- The lists of usable techniques behind `perform`, technique names and automatic techniques gain by it too.

Upgrading from 1.0.30: `update fetch v1.0.31`, `update validate v1.0.31`, `update hotboot v1.0.31`. No world, player or configuration change is needed.

## 1.0.30 — A shorter welcome, and tools for developers

**New characters (Ashen Dominion)**

- The welcome after character creation is one short screen: your gifts, your skills and techniques, what you own, and what to do first (`guide next`). What the setup itself set off (achievements, the homestead's completion, an armor rank), the second list of abilities and the message of the day are no longer shown at that moment. They are all still in `achievements`, `abilities`, `ranks` and `handbook`.
- **Whole words on narrow screens.** Room descriptions and the character creation screens wrap at the width your client reports, for clients that cut long lines in the middle of a word. If yours doesn't report a width: `prefs width 60`.

**Fixed**

- **Ruby 3.1 could crash** (a segmentation fault of Ruby's own) when a runaway script was stopped. Ruby 3.2 and 3.3 were not affected.
- `--check-content` failed at the end for anyone but root when deployment was on.
- Tests that assumed Ruby 3.3, or a fast network buffer.

**For developers** ([docs/DEVELOPMENT.md](docs/DEVELOPMENT.md))

- The server still needs no gems. A `Gemfile` for working on the engine; servers never receive it.
- `rake docs:api` (the engine as HTML), `docs:html` (the guides as a web site), `docs:private`, `docs:all`; `test:coverage`; `bench:ips` and `bench:memory` over sixteen scenarios; `audit`.
- [ENGINE_API.md](docs/ENGINE_API.md), a map of the engine; every method of the script API and the core of the pack DSL now says what it takes, returns and raises.
- [Translations](docs/LOCALIZATION.md): `localization.locale`, a pack's `locales/*.yml` and `api.t`, English wherever one is missing. Character creation uses it so far.
- No test can reach the internet, and GitHub's and webhooks' bad days are tested.

Upgrading from 1.0.29: `update fetch v1.0.30`, `update validate v1.0.30`, `update hotboot v1.0.30`. No world, player or configuration change is needed.

## 1.0.29 — The update lock, the right copy, and watching GMCP

- **Fixed: "another deployment is already in progress" after a hot-booted update.** The lock was carried through the copyover but never unlocked (the error was swallowed), and the password workers kept it. It is released when verification ends; a failure to release it is now logged.
- Fixed: a successful update said "Deployment prepare (...) failed:" on its way.
- **An old copy refuses to start.** `bin/yamimud` started by hand beside an installed release that is as new or newer, or from inside a release without `--config` and `--root`, says so and how to start the game: [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md#starting-the-right-copy).
- **`gmcp`** for staff: who uses GMCP, what a client supports, and the messages as they pass (`gmcp watch <player>`, `gmcp watch new`), without passwords or written text: [docs/PROTOCOLS.md](docs/PROTOCOLS.md#watching-gmcp).

Upgrading from 1.0.28: if `update status` says `locked true`, type `copyover` first (this once). Then `update fetch v1.0.29`, `update validate v1.0.29`, `update hotboot v1.0.29`. No world, player or configuration change is needed. In a folder first unpacked before 1.0.29, replace the old programs once: see the link above.

## 1.0.28 — The server lists its GMCP packages (experimental)

- As soon as a client agrees to GMCP, the server sends its own `Core.Supports.Set` with the packages it supports, before any other GMCP message: [docs/PROTOCOLS.md](docs/PROTOCOLS.md#what-the-server-supports). Once for each agreement, over Telnet, TLS and WebSocket; not again after a copyover. A YamiMUD extension, not a GMCP standard. `protocols.gmcp_advertise_supports: false` switches it off.
- A registry of GMCP packages (`engine.gmcp_packages`): each system registers its own, and is left out while switched off, without content or not configured. For packs: `gmcp_package "Desert.Weather", version: 1, requires: "...", enabled: true`.
- What a client declares is kept apart, as before, and strict filtering doesn't hold the server's list back.

Upgrading from 1.0.27: `update fetch v1.0.28`, `update validate v1.0.28`, `update hotboot v1.0.28`. Players connected during the hot reboot get the list when they next connect. No world, player or configuration change is needed.

## 1.0.27 — Updating from GitHub without workarounds

Fixes for what an ordinary installation (one folder, started by hand) ran into on its first in-place update: [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md#first-update).

- **`bin/yamimud-supervisor` without options opened an empty world.** The server it starts took the release's folder for its own. It is now always told the configuration and root, so it uses the same data as `bin/yamimud`.
- **Updates failed with "Permission denied … .deploy-next".** The bundled `game.content_dir` pointed at a folder the sandbox keeps read-only. It is now `auto`: the current release's content under the supervisor, `content/` otherwise. Where the folder still can't be written, the update is refused before maintenance starts, with what to change (as root, the check used to pass).
- **Validation always ended in "tests timed out after 120s".** It ran the whole unit suite. A release now brings a short list, `test/deployment_tests.txt`, used when `deployment.test_files` is empty. Missing, failing and skipped tests still fail validation.
- **Ordinary updates asked for `--approve-migration`.** Any change to a `lib/yamimud/*/schema.rb` counted as a data migration; those files describe pack definitions, not saved data. Changes to the files that read and write saved data, and any change of the data format, still need approval and maintenance.

Upgrading from 1.0.26: `update fetch v1.0.27`, `update validate v1.0.27 --skip-tests --exception <reason>` (this once: validation is done by the version you are leaving), `update hotboot v1.0.27`, then restart the supervisor when convenient. An existing configuration with `content_dir: "current/content"` can stay as it is. No world or player data change.

## 1.0.26 — Ashen Dominion: help for new players

All optional, nothing a gate: [docs/games/ASHEN_DOMINION.md](docs/games/ASHEN_DOMINION.md#new-player-assistance-1026).

- **`assistance`**: beginner, standard, veteran or off. New characters start at beginner; existing characters keep normal play until they ask.
- **`guide`**: six chapters of objectives done by playing, in any order, each with one small gift; pages on combat, survival, equipment and more; `guide next` for one thing to do.
- **Hints** about survival, combat, progress, places and building, with cooldowns and limits, each naming a command that helps.
- **Directions**: `guide route <place>`, `guide trainer`, `guide merchant`, `guide shelter`, `guide capital`, `guide homestead`, over places you know, with dangers and closed ways.
- **A guide in each capital** (`talk guide`), and a **training ground** with a post, a range target and a sparring frame: `training` measures, `training demo` shows a technique's numbers. No skill, loot, records or wear.
- **`recommend`** and **`quests recommended`**: what is open now and what needs more.
- **`protection`** shows newcomer protection and ends it; it now also ends with progress, and a protected character doesn't count at a war's objectives.
- **`newbie`** channel (staff: `newbiemod`), **`mentor`**, **`aftermath`** after a defeat, **`recap`** after an absence.

In any game:

- Mistyped commands and names are answered with near ones ("Did you mean 'equipment'?"), and a command given nothing asks ("Inspect what?"). Nothing is run, and nothing hidden or for staff is named. `game.suggestions: false` switches it off.
- `compare <item> <item>` works without "with"; what you use now is on the left and the other item on the right (without a second item the columns used to be the other way round); it adds rank, requirements, sets, resistances, shield and survival protection.
- For packs: practice targets (`combat: { practice: true }`), `war_participant`, and the events `command_completed` and `command_failed`.

Fixed:

- **Rations could not be eaten.** Eating dry food gave its stamina and then failed ("Hydration amount cannot be negative"), leaving the food in your pack to be used again. It is now eaten, and costs a little water.
- `defend` with no stance said "You defend by not defending"; dodging was spelt "dodgeing".
- `consider` in Ashen Dominion says how hard a fight would be, as help and the handbook promised.

Upgrading: `update hotboot v1.0.26` from 1.0.13 or later. The guides and training targets appear in an existing world by themselves: no expansion and no player data change.

## 1.0.25 — Self-signed certificates for an IP address

- **No domain needed.** `tls.hostname` may be an IP address (IPv4 or IPv6): the self-signed certificate now records it as an address, so a client connecting by IP can match it (before, it was written as a domain name and never matched). Several names may be given: `hostname: "203.0.113.25, mud.example"`.
- **Made again when the names change.** A self-signed certificate made for other names (`tls.hostname` changed, or one made before 1.0.25 for an IP address) is replaced at the next start; one for the same names is kept. Players who accepted the old certificate are asked once more. Certificates you configure yourself (`cert_file`, `key_file`) are never touched.

- **This game's address in the bundled configurations.** `config/yamimud.yml` and `config/ashen_dominion.yml` now carry `tls.hostname: "yamimud.duckdns.org, 146.190.156.182"`, `websocket.public_url: "ws://yamimud.duckdns.org:4080/"` and MSSP `HOSTNAME: "yamimud.duckdns.org"`, so installing a release keeps them; a test keeps it so.

Upgrading: `update hotboot v1.0.25` and a full restart (the certificate is made when the server starts); no world or player data change.

## 1.0.24 — Reloads: the right weapon, cancelled when they fail

- A reload loads the weapon it began on: if that weapon is put away meanwhile, it stops ("You stop reloading: … is no longer in your hand.") rather than loading whatever is now in hand, and spends nothing.
- A reload that can't finish (the ammunition went while loading) is cancelled with its reason, so it raises no performed or completed events and gives no practice.

Upgrading: `update hotboot v1.0.24` from 1.0.13 or later; no world or player data change.

## 1.0.23 — 'load' answers

- **`load` (and `reloadweapon`) no longer does nothing.** A reload that can't happen used to be accepted, then fail two seconds later inside a timer with its message lost. Now it is refused at once and says why: a gun that fires straight from the rounds you carry ("…has no magazine: it fires straight from the pistol rounds you carry (40 left). There is nothing to load."), a weapon already loaded (with its count), no ammunition for it, or nothing in hand that loads. If the rounds are gone by the time a reload would finish, you are told then.
- In Ashen Dominion every firearm draws from your packs, so `load` always explains that; help and the handbook say so.
- Every new Ashen Dominion character starts ready to fire: each starting gun, bow or throwing harness (from a proficiency or a heirloom) comes with its own ammunition, now checked by a test for every civilization, heirloom and ranged proficiency.

- **Deployment on in every release.** `config/yamimud.yml` and `config/ashen_dominion.yml` now ship with `deployment.enabled: true` and `repository: "cgc44gbtf2-byte/YamiMUD"`, so installing a release by hand no longer switches `update` off. `auto_check` and `automatic_deploy` stay off; the token still comes only from `YAMIMUD_GITHUB_TOKEN` or a 0600 token file. A test keeps it so for future releases. The shortcut generator (`contrib/ashen_dominion/gen_aliases.rb`), which boots a throwaway engine from the bundled configuration, keeps deployment off so it writes no deployment state into the tree, and `.gitignore` leaves out a server's per-universe deployment folders.

Upgrading: `update hotboot v1.0.23` from 1.0.13 or later; no world or player data change.

## 1.0.22 — Score sheet: two leftovers

- Ashen Dominion's detailed Identity no longer lists your standing with the other civilizations; `reputation` has it.
- Ashen Dominion's detailed Equipment summary no longer lists each worn item and its condition; `equipment` has them. Packs: the engine's `equipment` section takes `config: { items: false }`.

Upgrading: `update hotboot v1.0.22` from 1.0.13 or later; no world or player data change.

## 1.0.21 — Ashen Dominion's score sheet: the character alone

- **Seven sections.** Ashen Dominion's `score` is now about your character alone: Identity (name and title; civilization, your standing with it, other factions, your form or active transformation), Vitals (health, stamina, energy, with maximum and recovery), Statistics (the eight statistics: effective value and rank, with the natural value and the modifiers' sum when they differ), Survival, Character condition (combat status, injuries, buffs and debuffs, resource thresholds, encumbrance), Progression (mastery, techniques, passive gifts, Legacy) and Equipment summary (sets, armor and weapon rank, the bound heirloom with its lineage and tier). `score full` has the same seven.
- **Off the sheet, still in their commands.** Companions, mounts and vehicles, money, property, territory, reputation with others and the homestead are no longer on the sheet, not even in `score full`; `companions`, `vehicle`, `party`, `wallet`, `bank`, `property`, `territory`, `reputation`, `heirloom` and `handbook 15` are unchanged. `score companion` (or `economy`, `reputation`, `property`) says which command has it now.
- **Saved choices.** A player's score choices that name a section now gone (hidden, shown or ordered) are passed over without an error, and dropped the next time they change their choices; looking never rewrites them. A section added since an order was saved (Character condition) goes where the game puts it. Modes, customization, links and screen-reader output are as before.
- **For packs.** A section's options may leave rows out by label (`config: { omit: %w[Load] }`). Built only with `score_section` and `remove_score_section`; no new mechanics, no GMCP package. A pack loaded after Ashen Dominion defines each score section id once: it uses its own ids, not one Ashen Dominion defines or removes.
- Help (`help ashen`, `help score`), the handbook's first chapter and [docs/SCORE.md](docs/SCORE.md) describe the new sheet.

Upgrading: `update hotboot v1.0.21` from 1.0.13 or later (or install by hand and `copyover`); no world or player data change.

## 1.0.20 — Score sheet, deployment fetch and web client fixes

- A section named by the start of two (`score com`: combat and companion) is named back and nothing is chosen, for `score <section>` and every `score customize` command; a whole id or title, or a start that fits one section, still works.
- `score customize move <section> <place>` refuses a place outside 1 to the number of sections (`0`, `-1`, `99`) and moves nothing; the reply gives the place the section actually has.

- **Deployment fetch under Landlock.** On Ubuntu (and anywhere `/etc/resolv.conf` is a link, as with systemd-resolved), `update fetch` failed at once: the worker inherits the server's sandbox, Landlock checks a link's target, and `/etc/resolv.conf` points into `/run`, which wasn't allowed (`Permission denied @ rb_sysopen - /etc/resolv.conf`). The resolver's and TLS's files are now allowed by name (each through its link: only that file), with the real directory behind the certificate store's links, read-only. Nothing else is opened up, and Landlock stays on.
- **A dead worker says why.** The message kept only the last three lines of the worker's error output, its backtrace's end; it now gives the error line itself ("worker stopped unexpectedly (...: Permission denied @ rb_sysopen - /etc/resolv.conf (Errno::EACCES))").
- **Web client.** Technique buttons kept counting only while a timer tick came within a second of the cooldown's end; a late tick (a background tab, a busy machine) left a button showing its last countdown. They are now redrawn until every countdown has reached zero.

Upgrading: this release can't be fetched by the release it fixes, if your server is affected: install it by hand (unpack it over the installation, or `git pull`) and restart or `copyover`; `update fetch` works from then on. Otherwise `update hotboot v1.0.20` from 1.0.13 or later; no world or data change.

## 1.0.19 — The score sheet; cleaner help, skills and techniques

**The score sheet** ([docs/SCORE.md](docs/SCORE.md))

- `score` (also `sheet`): your character on one sheet. Identity (location and whose territory, factions, a transformation, condition), vitals (bars, percentage, recovery, reserved, thresholds), the eight statistics (effective value, rank, how far modifiers move them), combat (opponent, weapons, states, injuries, automatic techniques and rotation), progression (best skills with rank and progress, techniques known), equipment (sets and completion, ranks, condition, load), companions, mounts and vehicles; and, in `score full`, reputation, money and property.
- `score full`, `score compact`, `score detailed`, and `score <section>` for one in full (natural values and every modifier's source under `score stats`, every skill under `score progression`, every worn item under `score equipment`).
- `score customize hide|show <section>`, `move <section> <place>`, `compact|standard|detailed`, and `score reset`: kept with the character through restarts and copyovers.
- Every value is read from the system that keeps it (the same calls as `stats`, `resources`, `equipment`, `wallet`...); nothing is calculated or changed by looking, nothing runs in the background, and a system that is off or missing leaves its section out. Headings link to the section in full (MXP); a screen reader hears plain `label: value` lines. No GMCP package, no new mechanics.
- Packs: `score_section` adds or replaces a section (title, priority, shown by default or not, visibility, compact, standard and detailed views), `extends:` adds rows to another (or under the name), options alone configure one, `remove_score_section` takes one away. A failing section is left out, never the sheet.
- Ashen Dominion registers its civilization and standing (under your name, and `score civilization`), survival (weather, temperature, time of day, indoors or out, hydration and aether with their rates, visibility, hazards, protection, conditions), heirloom and Legacy, and homestead; adds starting proficiencies, combined and synchronized techniques, passive gifts and Legacy to progression and the heirloom to equipment; and leaves water and aether out of vitals, since survival tells them. The handbook's first chapter and `help ashen` start with `score`.

**Release checks**

- Two test races fixed: the 1.0.15 upgrade test waited for any output ('.') before the alias reply came; the Studio test expected a help title in capitals.


**Help pages**

- Each page reads top to bottom: the title as written (not in capitals, no category repeated beside it), the summary in a dim line, Usage one form a line, short paragraphs, a **Commands** table (what to type, what it does) and **Examples** that say what each does. Topics no longer show a line of search aliases; long command names put their text on the next line instead of pushing every row over; indented lists in a topic's text become aligned tables.
- Every topic rewritten in that shape: the engine's 26, the packs' 27 and Ashen Dominion's 19, keeping their facts, names and titles. New field `commands` and examples with notes (docs/HELP.md); plain examples still work.
- Fixed in the help: Ashen Dominion's construction and warfare topics named commands that don't exist (`blueprints`, `construction`, `objectives`, `territories`, `faction enlist`); they now name `build blueprints`, `construct <blueprint>`, `construct status`, `war objectives`, `territory list` and `faction join <civilization>`. A test now checks that every command a topic names exists.
- A topic that already shows a command's usage doesn't repeat it under its own table.

**Skills and techniques**

- `skills`: one table, the header once, each category a heading in it, rank and a progress bar.
- `techniques`, `abilities`, `spells`: what you know as a table by skill, with each one's shortcut, cost, cooldown and whether it is ready now; "Can learn now" lists only what can be learned (and how); the rest is counted, and `all` lists it. *(gear)* and *(lent)* mark access that isn't learned, explained under the table.
- `techniques <name>` (and `abilities <name>`, `spells <name>`): one in full: status, skill, shortcuts, cost, cooldown, and how to use it (its shortcut, `autotech add`) or learn it (`train`). A name that fits several lists them.

Upgrading: `update hotboot v1.0.19` from 1.0.13 or later; no world or data change.

## 1.0.18 — Automatic technique fixes

Six issues found in review of 1.0.16's automatic techniques, each fixed and covered by a test:

- **Area attacks.** An automatic area technique could land on anyone its pattern reached, including a bystander not in the fight (starting a new one) and, with PvP automation off, another player's combatants: the PvP check looked only at a single target, and an area has none. Now where it lands only those already fighting the user's side, and none the PvP setting bars, are hit; it is used only when someone it may hit is there. Typed area techniques are unchanged.
- **PvP and companions.** With `combat.autotech.pvp` off, another player's companion was not seen as theirs, and a companion's foes were judged as its own rather than its owner's. The player behind a combatant (its character, its controller, a companion's owner) now counts, on both sides.
- **Companion reserves.** Companions' lists ignored reserves, though the documentation and the `companion autotech <c> reserve` reply say the owner's apply. The owner's percentages are now kept back from the companion's own pools.
- **Unreachable opponents.** A foe with no route (no distance) counted as within a room and in melee (nil became 0) for `enemies >= N`, `target.distance` and `target in melee`. Unreachable is now none of these.
- **Web client.** `Char.Techniques` was sent only at login and when shortcuts changed, so buttons showed stale readiness. It is now also sent when a technique is learned or unlocked, when one of the player's cooldowns begins and after a staff `restore`; it carries `usable` (only a cooldown in the way) besides `ready`, and the web client counts cooldowns down itself. Updates from actions finishing together are sent once, at the combat system's protocol flush, and nothing is built for a client that doesn't take the package (`Char.Autotech` too).
- **Rotation names.** The start of a name picked the first rotation that began so (`rotation load bo` with Boss and Bossfight). Two that fit are now named back and nothing is chosen; a whole name still wins; `rotation delete` takes the whole name. Messages say "rotation", not "profile".

Upgrading: `update hotboot v1.0.18` from 1.0.13 or later; no world or data change.

## 1.0.17 — Help, laid out like the handbook

- `help` is a short contents page: the categories in columns, each a link. A category's page lists its topics with their summaries and its commands as names in columns (Combat: 20 lines, from 53); every page ends with the way back.
- `help topics` lists the categories that have topics; `help topics <category>` one of them; `help topics all` every topic by name (60 lines, from 118 with every summary). `help category <name>` reaches a category whose name a topic shares.
- Every category, topic and command on a help page is a link (MXP), and its label is what to type: topics by their title ("Automatic techniques", not `ashen_autotech`), or by their own name where a title is shared or would find something else. Related entries and search results are links too.
- A topic's own name or alias now comes before a command of the same word: `help autotech` and `help rotation` show Ashen Dominion's guides, with the command's syntax and a link to `help command <name>` under them. A title still comes after commands: `help combat` is the Combat category.
- Engine: word wrap keeps a link whole (`{send:help combat}Combat basics{/send}` was cut at its space, leaving tag text on screen), so links can sit in wrapped text at any width.
- Upgrading: `update hotboot v1.0.17` from 1.0.13 or later; no world or data change.

## 1.0.16 — Combat shortcuts and automatic techniques

Techniques by a short word or their name, and techniques used for a player in a fight, in their order, when they say, always through the combat system's own validation. Guide: [docs/AUTOMATION.md](docs/AUTOMATION.md); Ashen Dominion's defaults and six build examples: [docs/games/ASHEN_DOMINION.md](docs/games/ASHEN_DOMINION.md#shortcuts-and-automatic-techniques-1016).

**Upgrading**

- No world expansion: `update hotboot v1.0.16` from 1.0.13, 1.0.14 or 1.0.15. Characters keep everything; an older one starts with the game's default shortcuts, none of its own, and automation off. A test hot-boots a 1.0.15 universe (its pack exactly as shipped).

**Release checks**

- Ten players fighting at once, each with a rotation: every one served, cooldowns kept, never two actions of one fighter at once, the same sequence twice (deterministic), 60 seconds of fighting simulated in about two seconds.
- Automation stops when the fight ends, when the fighter falls, and for a link-dead player; what they chose is kept.
- Every line of the six build examples in the documentation is typed by a test.

**Fixes found while building it**

- A companion's list could take another companion's techniques (any action for creatures was offered). Only its own kind's actions and those its abilities give it now are offered or used.
- A condition naming a state the game doesn't have (`self lacks guardd`) was accepted and could never be true; it is refused in words.
- Ashen Dominion: every companion's ultimate needs `autotech ultimates on`; a companion's defence is for itself and its support for an ally.

**Phase 3: rotations, companions, clients**

- `rotation create|save|load|inspect|rename|delete <name>`: named copies of the automatic technique list (up to 8). Switching never touches a cooldown, an action or a state.
- `companion autotech <companion> ...`: a companion's own list, used by the companion with its own resources and cooldowns. Synchronized techniques are checked by their own action, so one with the partner missing shows "Can't now" and is passed over.
- GMCP `Char.Techniques` and `Char.Autotech` (names only, no internal ids); the web client shows a techniques row with an automation toggle, entry statuses and shortcut buttons.
- Statuses name the reason when the action's own check refuses: "Out of range", "Missing equipment", else "Can't now". `rotation rename` reports the stored name.

**Phase 2: automatic techniques**

- `autotech`: techniques used for a player in a fight, in their order, when conditions hold and their reserves allow. The combat system's automatic attack asks first and uses the first ready one through `Combat#act`, exactly as if typed; with none ready, the basic attack goes on. A typed action always comes first. Never outside a fight, never against anyone not already fighting, never for a link-dead player.
- Conditions are a restricted declarative language (health, stamina, energy or any resource as a percentage or an amount, for yourself, the target, a companion or the party; enemies nearby; states; a recent block, dodge or parry; the weapon; a transformation; distance and melee; outnumbered), joined by `and`/`or`, parsed into a tree and never evaluated as code.
- Targets: current opponent, self, companion, lowest-health ally, highest-threat, weakest or nearest enemy, the party leader's target. Reserves per resource with a per-entry override; buffs not refreshed while active unless asked; a refused use pauses that entry, never the rest.
- Content: a combat action's `automation` (`permission` for ultimates, transformations and summonings: only with `autotech ultimates on`; `never`) and `auto_target` (`enemy`, `ally`, `self`, `area`). Ashen Dominion marks its Grandmaster techniques, summonings and transformations as needing permission, and says whom each technique is for by its type.
- Settings: `combat.autotech.enabled`, `pvp`, `max_entries` (10), `max_conditions` (6), `retry` (4 s), `restricted`, `default_reserves`, `announce`.

**Phase 1: technique shortcuts**

- A technique can be used by a short word or by its name: `tf bandit` or `twin fang bandit` does what `perform twin fang bandit` does, with every check, cost, cooldown and timing, at your current target when no one is named.
- Default shortcuts are content's (a combat action's new `aliases` field). They are checked when content loads: a badly formed alias, a command's, a direction, a reserved word or two actions' is reported (an error to `--check-content`) and not used. Ashen Dominion gives one to each of its 779 player techniques (`data/technique_aliases.yml`, written by `contrib/ashen_dominion/gen_aliases.rb`, which keeps a shortcut once given; `--check` in the tests).
- Players' own: `alias <word> <technique>`, `alias remove`, `alias reset <word|all>`, `alias`, `abilities aliases` (or `alias all`). Kept on the character by the action's id, so a renamed technique keeps them, through saves, restarts and copyovers.
- A line is read as: a command's name or alias, your shortcut, a default, a command's abbreviation, an exit, a technique's name. A command's own name always wins.
- **Nothing ambiguous runs.** A word or the start of a name that fits two techniques you know (usable now or not) lists them and does nothing. `perform` now does the same; before, it took the first action whose name started with the words.

## 1.0.15 — Staff tools for fair testing

Three things about 1.0.14's staff tools that got in the way of controlled tests.

**Upgrading**

- No world expansion: `update hotboot v1.0.15` from 1.0.13 or 1.0.14. Nothing in the world, the characters or the economy changes.

**Fixes**

- **`goto #0`** went to the last entry of the list (index -1); `goto #0` and any number beyond the list are now refused ("Choose #1 to #5 from your last list."), as is a number with no list.
- **`max` raised what nobody asked for.** To wear a set or drive the vehicle it gave, it raised any proficiency or statistic the piece asked for (Pistol Mastery for a needler, Driving for a skiff), which spoiled a balance test's build. Now it raises only the parts named, and reports what a piece or vehicle asks that the character lacks ("worn, but it asks for what they lack: Pistol Mastery Apprentice; 'meet' raises it"). `max <player> ... meet` raises those and lists them, as 1.0.14 did. A test checks that a default `max` changes no statistic and no skill other than their own proficiencies.
- **`restore` left cooldowns running**, so a repeated PvP test could start with one side's techniques still cooling. It now clears every action and technique cooldown (saved with the character, or carried over in a fight), for the player and their companions. A game's own timers are cleared through the new `staff_restored` event: Ashen Dominion's equipment-set powers (Rebirth, Foresight and the rest), a companion's habit gap between its own techniques, and its self-repair and reveal timers.

## 1.0.14 — Staff tools and polish

Staff can reach anything by name and raise a character for testing; players get a who list that says who people are, a title screen, a tidier character creation, a handbook that opens on its contents, and a safer walk home.

**Upgrading**

- No world expansion: a 1.0.13 server takes 1.0.14 by hot reboot (`update hotboot v1.0.14`) or a normal apply. Nothing in the world, the characters or the economy changes.
- **Ruby 3.1 and 3.2.** Ashen Dominion used `ObjectSpace::WeakKeyMap`, which only Ruby 3.3 has, so on 3.1 and 3.2 the pack failed to load (`uninitialized constant ObjectSpace::WeakKeyMap`, then `content pack ashen_dominion skipped`) and new characters started in The Void. The pack now uses `ObjectSpace::WeakKeyMap` where it exists and an equivalent of its own elsewhere; `--check-content --strict` is clean on 3.1.6, 3.2.6 and 3.3.6, and the Ashen Dominion unit tests for staff tools, newcomers, the game, synchronized and companion techniques and the equipment sets pass on 3.1.6.
- **Title screen and MOTD.** Both bundled configs now set `server.banner_file: content/ashen_dominion/banner.txt` and `server.motd_file: content/ashen_dominion/motd.txt`. A config of your own keeps what it says: add those two lines to use them.

**Staff (engine)**

- `goto` finds a room by id or by name, a player (or the start of a name), an NPC or an object, anywhere (`goto npc sentry`, `goto 2.sentry`, `goto room concourse`). Rooms have no numbers; when several things match, the list is numbered and `goto #2` goes to the second.
- `where` shows where everyone online is, or every player, NPC and object of a name, numbered for `goto #n`; `rooms <words | area>` searches rooms by name or id.
- `restore <me | player | here | all>` (admins, audited) refills every resource, heals injuries and clears combat states.

**Staff (Ashen Dominion, admins, audited)**

- `max <player> [own|all] [proficiencies techniques standing companion mount heirloom gear] [set=, form=, mount=]`. Own (the default) raises the proficiencies they have to Grandmaster, with every technique those open (combined and synchronized ones whose stages are reached). It also sets Exalted standing with their civilization; raises companions to their top level and bond 100, evolved if beside them, with companion proficiencies mastered; gives a vehicle (never a second of the same); takes the heirloom to every track's top level; and gives the set that suits them, ascended and worn. Any proficiency, statistic or standing a piece asks for is raised, and listed. `all` does the same for all 58 proficiencies; naming parts does only those.
- `profset <player> <proficiency> <stage | 0-1000>`.
- `help ashen_staff` (admins only).

**Players**

- **Who** shows each player's civilization, in its colour, and the proficiency they are furthest in with its stage ("Hacking (Grandmaster)"), in aligned columns. Packs add columns with the new `who_detail` definition; with none, the list is as before.
- **Title screen:** the game's name in large letters, the three civilizations in their colours, how many are online and the version (`%{name}`, `%{version}` and `%{online}` in any banner file). After entering, a short MOTD names the four commands to start from.
- **Character creation:** each step opens with a rule, its name and "step n of 6". The 58 proficiencies appear in two columns once; after a pick, `info` or `remove`, a short line says what is chosen and how many are left, and `list` shows the menu again. No line ends in spaces, and statistics are named in words.
- **The handbook** opens on four sections (First steps, Staying alive, Making a living, The wider world) instead of fifteen lines, and `read handbook` no longer prints the whole book. `handbook <section>` lists its chapters, and each chapter ends with links back, to the contents and onward. Sections and chapters are clickable where the client shows links. A read-only book may now carry its own contents page (notes documents).

- **Telnet fights read cleanly.** Before, every line of a fight reprinted the prompt with a blank line around it. Output nobody typed for now shares one prompt: it comes once the run has been quiet for 0.8 s, and at least every 3 s while it goes on, with no blank lines inside the run (`server.prompt_quiet`, `server.prompt_hold`; 0 restores the old way). The reply to a command is prompted at once, as before. The "... swings at you!" warning before every plain blow, which doubled a fight's lines, is now a combat filter, off by default (`combat filter warnings show`). A foe's own warnings (wind-ups, telegraphs) always show.

**Fixes**

- **The walk home was deadly.** Every homestead trailhead held two aggressive creatures, and a newcomer was set on by both at once: a Hollowmere healer died to two jackals at the Mirage Oasis, and a Meridian character to one. On the way from each capital to its trailheads, at the trailheads and on the homestead rows, wild creatures no longer start a fight with a player. They can still be hunted and fight back. Further out, nothing changes.
- **An empty heirloom gun.** The Meridian Duelist, the Longsight rifle and the Sunder Cannon came without ammunition, so a newcomer who drew one couldn't hurt anything ("You have no pistol rounds."). Creation now gives the rounds a proficiency's kit gives with a weapon of that class. Characters made before get them once, at their next login.
- **An empty gun stopped a fighter.** With only a firearm in hand and no rounds left, automatic attacks stopped ("You have no pistol rounds." and then nothing). They now fall back to fists, and the fighter is told once per fight ("You have no pistol rounds. You fight with your fists.").
- A setup step added in a later release no longer repeats "The frontier office has registered a homestead to you" at login.

## 1.0.13 — Classless progression framework

Design and reference: [docs/games/ASHEN_DOMINION.md](docs/games/ASHEN_DOMINION.md#the-progression-framework-1013).

Ashen Dominion becomes a full classless progression framework: 58 proficiencies with six mastery stages and twelve techniques each, 52 combined techniques, and companions with passives, techniques, proficiencies, evolution paths, synchronized techniques with their owners, and behaviour modes. Nothing is a class; the eight statistics, the starting proficiencies, the two rolled passives (50/35/15) and the starting heirloom and companion are as before.

**Upgrading**

- **The default config runs Ashen Dominion.** `config/yamimud.yml` (what `bin/yamimud` and the supervisor use without `--config`) now loads all 24 bundled packs and then `ashen_dominion`, starts in its capitals and pays in drams, on the standard ports (4000, 4443, 4080) and folders (`data`, `backups`, `log`). `config/ashen_dominion.yml` is unchanged: the same game in a universe of its own (port 5000, `data_ashen_dominion`). A server already running with its own config is not affected. For the engine's demo world alone, set `content_packs` to `[example, worldkit, rpg, resources]` and `start_room` to `sanctum:hall` in your own config.
- Apply in maintenance with `update apply v1.0.13 --approve-expansion`. The `1.0.13` world expansion adds 88 prototypes to `ad_catalog`: kit for the new proficiencies, codices, skill manuals, data cores, research notes, the allies techniques summon, and every companion's two evolved forms. It also repairs definitions an earlier release seeded, only where a world still holds them exactly as seeded. Builders' edits are never touched. No rooms change.
- As every expansion, it can't be hot-booted, and rolling back past it is refused; only a deliberate offline restore of the verified backup taken before it goes back.
- Characters keep every statistic, skill and its progress, technique, passive, heirloom and companion. Renamed proficiencies keep their ids. At their next login, a companion gets what its level, bond and evolution have earned (passives, techniques, proficiency access, an evolved companion's look and ultimate), once.

**Ashen Dominion**

- **58 proficiencies in seven categories:** Melee, Ranged, Tactical, Supernatural, Technology, Survival and Production. 25 are new. Five keep their ids under the spec's names (Spearmanship, Battlefield Medicine, Biomancy, Psionics, Scavenging), so characters keep their progress, and creation still accepts the old names. Mental Manipulation is new.
- **Six mastery stages** (Grandmaster at 1000 added), with **twelve techniques per proficiency** split 3/2/2/2/2/1: 696 in all, 597 new. Each has its own name, description and build-up line. They vary by kind, not just damage: damage over time, area and multi-room reach, counters, stances, movement, healing over time, control, concealment, detection, summoning, transformations, crafting, extraction, environment, vehicles, companions and trade.
- **Every way to learn them**, shown by `mastery <proficiency>`:
  - starters and milestones;
  - trainers, plus reputation techniques open through standing with *any* civilization that teaches the proficiency;
  - codices from elites, regional and world bosses (`decipher`, deterministic);
  - ancient data cores from ruins and relic sites;
  - research at a workshop (`research`).
- **Limits:** damage over time refreshes and never stacks; healing over time is capped; one summoned ally, which leaves; one transformation at a time; timed protection and discounts; a technique's effects never trigger techniques.
- New weapon classes and kit: shotguns, bows, thrown weapons, their ammunition, tools, codices, data cores and research notes. These, with eleven summoned allies, reach existing worlds as world expansion `1.0.13`: 25 catalogue prototypes, no rooms, builders' edits kept.
- **52 combined techniques,** each needing two proficiencies at their own stages: the spec's eight and 44 more, nearly all across categories.
  - Hybrid numbers: a little more per use for a longer cooldown, plus a second effect from the other proficiency.
  - Routes: trainers, reputation through any civilization that teaches either proficiency, milestones, research, five skill manuals, codices, data cores, four story quests (always with research as another way), and three equipment-granted techniques (a heavy gun, an energy weapon, your heirloom).
  - `mastery combined` lists them all, and each proficiency's page shows the ones it takes part in. Combat headers say COMBINED ART.
- **Companion passives:**
  - every companion has its own innate passive and its own evolution passive (56 unique), a bond-50 role passive beside its level-4 one, and a trait from its category's curated pool, seeded so it is always the same;
  - all ten kinds in the spec;
  - what a companion lends applies only while it is with its owner, is never saved, and several companions never add up (the best of each, capped);
  - companions owned before 1.0.13 get theirs at their owner's next login;
  - `passives` shows yours and your companions'.
- **Companion techniques:**
  - each of the 28 companions has six of its own beside its basic (168 in all): strike (from the start), defence (level 3), support (5), trick (6), signature (level 8, bond 40) and ultimate (gained by evolving, never learned otherwise);
  - they use the companion's own statistics, stamina (companions have no energy) and cooldowns; the owner's statistics never feed them;
  - signatures and ultimates add a burn, a stun, stagger or hold (bosses' control windows apply), a boost, a party heal or a guard;
  - in a fight, each companion picks one technique at a time by its mode, its owner's and its own health, its target's rank, cooldowns and stamina. Passive companions only tend their owner; manual ones only act on orders;
  - `tactics` lists them in words with costs and readiness, and `tactics <companion> <technique> [at <target>]` orders one;
  - healers now use their basic aid when their owner is hurt (it has healed since 1.0.12, but the combat AI never chose it);
  - existing companions catch up at their owner's next login;
  - a companion's own regeneration is now its passives' together, capped (a Hardy trait adds to its innate), and a test that ignored the trait no longer fails by chance.
- **Evolution paths:**
  - every companion can evolve its own way or down one of four paths (Vanguard, Skirmisher, Mystic, Warden). A path moves its statistics without adding any, and brings the path's passive, proficiency and modes and an ultimate of its own (28 more) in place of its own form's;
  - every evolved form has its own look (56 new catalogue prototypes in the `1.0.13` expansion), so an evolved companion is now called by its new name;
  - `companion evolve <name>` lists both forms with what each means, and asks which. It no longer shows internal ids (an engine fix).
- **Companion proficiencies:** nineteen, a companion's own and never its owner's, the spec's fourteen among them. Beasts practise Natural Weapons, Evasion, Regeneration and Hunting, Tracking or Venom Control; machines Ballistics, Shield Generation, Repair Systems and Target Acquisition, Reconnaissance or Electronic Warfare; familiars Aether Manipulation, Evasion, Regeneration and Dreamcraft; and each path has its own. Using a technique practises the proficiencies that cover it, once per use; five ranks (Novice to Master) improve damage, healing, cooldowns, stamina, control or shielding a little; `tactics` shows them; practice is saved.
- **Synchronized techniques:** 26 moves a character and their companion make as one, the spec's eight among them (Coordinated Ambush, Crossfire Protocol, Aegis Formation, Neural Synchronization, Biological Overdrive, Remote Suppression, Precision Strike, Emergency Restoration).
  - Each needs the character's proficiency at its stage and a companion that fits: its category, role or kind, a companion proficiency at a rank, and a bond. Some need a path's own proficiency (Onslaught, Systems Overclocking, Resonance), so evolution choices open different ones.
  - Learned only together: the first time a ready character stands beside a companion that fits, at that bond. Never at creation, never from a trainer.
  - Used only with such a companion beside you, able to act: not away, stowed, down, stunned or held, not in a mode that stays out, not too tired, not already moving with you. The refusal says which, in words, and costs nothing.
  - Both pay: the character's own cost and cooldown, and the companion's own stamina. The character's half is a little lighter (×0.9) and slower (×1.25 cooldown) than the same row as a combined technique; the companion's half (a strike, a pinning hold, a guard, a mend or scouting) brings the rest, from its own statistics, and practises its proficiency.
  - `mastery synchronized` lists them: ready, known (and why no partner can join now), ready to learn, or locked (and what's missing).
- **Behaviour modes:** every companion has passive, defensive, support, protective and utility; aggressive still comes with bond. The engine's other modes fight as one of these (guard as protective, scout as utility, autonomous as aggressive, patrol as defensive).
  - Each mode has its own profile (`settings.companion_modes`): when it attacks (always, when needed, never), when it plays its trick, when it tends or shields its owner, how much stamina it keeps back for guarding and tending, and whom it targets (its owner's foe; whoever is attacking its owner, for protective; the most hurt foe, for aggressive).
  - It weighs its own and its owner's health, its stamina, cooldowns, how many are on its owner, its target's rank, and the weather. In a sandstorm outdoors it shields its owner sooner, and a machine's tricks are blind. In a heatwave or outdoor heat it keeps more stamina back and tends its owner sooner.
  - No spam: at most one technique of its own every 2 seconds, one at a time, never mid-move or while it is due to move with its owner.
- **Bonuses and penalties in words:** a statistic's breakdown (`stats <statistic>`) named some sources by internal id: a companion's passive bonus ("ad companion passive"), survival's conditions ("ad env", "ad cond parched"), and the new companion and synchronized boosts. Each now reads in words: "Plated Hide (your bulwark hound)", "sandblindness", "being parched", "Brace the Line (your bulwark hound)", "moving as one with your bulwark hound". Found in a `stats` snapshot.
- Companions that evolved before 1.0.13 take on their evolved form's look (name, description, keywords; a name their owner gave stays) at their owner's next login.
- **Found by the live replay, and fixed:**
  - reputation techniques no longer stop working if standing falls (they need standing to learn only);
  - elites and bosses shrug off control too soon after the last;
  - attackers are told when their burns take hold;
  - per-entity combat memory survives garbage collection (it was in a `WeakMap`, which also affected the 1.0.12 sets' Riposte readiness);
  - summoned machines fire and are hit on their frames;
  - Grandmaster flurries gain 10% per hit after the first, since each hit loses armour;
  - ULTIMATE is for Grandmaster techniques only; Grandmaster attacks have +0.25 accuracy, and Grandmaster summons have allies of their own (a walking citadel, a fortress gunship);
  - three technique names that read like others' were renamed.
- Build-up lines: `y%{ies}` (it read "studyies") fixed in two lines.
- Creation picks a proficiency by its whole name before splitting the words (several names now share words, like "Blunt Weapons").

**Engine (generic, small)**

- `companion evolve <name> <form>` refuses a form the companion can't take and lists the ones it can. It used to fall back silently to the first, and evolving can't be undone. Forms are also matched by their new name.

- A technique's optional `learn_requires`: a condition for learning only; once learned, using it never asks it again ([SKILLS.md](docs/SKILLS.md#techniques-abilities-and-spells)).
- A technique's optional `hint` says how it is learned, in the game's words, in announcements and refusals ([SKILLS.md](docs/SKILLS.md#techniques-abilities-and-spells)).
- A bleed may carry its own tick wording: `text`, `short` and `proxy` ([COMBAT.md](docs/COMBAT.md#body-injuries-and-states)).
- Condition failures name a faction ("standing 400 with Iron Dominion"), never its id.
- Out of ammunition reads in words: "You have no rifle rounds", not "rifle_rounds".
- A resource reservation refused reads like a consume refusal: "You do not have enough energy (29 of 34)", not "to set aside 34".
- docs/SKILLS.md: the `script` row was outside the modes table; restored.
- **Copyover preflight runs as a sliced job** ([OPERATIONS.md](docs/OPERATIONS.md#hot-reboot-copyover)). With 1.0.13's content, checking all 25 packs took 5–6 s, and more than the 10 s input limit on a loaded host, which aborted the copyover. Every check is still made and any failure still aborts. The reboot happens once they all pass, and players are served between packs. The watchdog limit is unchanged.

**Tests**

- `test_ad_companion_paths.rb` (13) covers the paths and companion proficiencies: data and trade-offs, choosing in words, a mistyped form refused, older evolved companions taking on their look, path forms, access, practice and ranks, cooldowns and stamina, healing and control, saving and catching up.
- `test_ad_synchronized.rb` (16) covers every bonus and penalty named in words, `mastery synchronized`, synchronized techniques with valid and invalid participants, unavailable companions, every behaviour mode, the stamina reserve and weather, spam limits, companion cooldowns across a restart and a copyover, and companions in solo and party fights.
- `test_ad_companion_techniques.rb` (14) covers the companion techniques: data, players kept out, learning and evolution, healing, defence, marks and boss windows, choosing, cooldowns and stamina, modes, a real boss fight, migration and `tactics`.
- `test_ad_companion_passives.rb` (13) covers the companion passives: data, starting companions, owner gains and their limits, regeneration, repair, senses, bond, evolution, migration, `passives` and persistence.
- `test_ad_combined.rb` (14) covers the combined techniques: requirements, every route, balance, presentation and combat.
- `test_ad_progression.rb` (25) covers the roster, stages, the balance envelope, learning routes, cross-civilization reputation, codices, data cores, research, migration, the runtime limits, the sliced copyover preflight, standing lost after learning, burns told, boss control immunity and per-entity state surviving garbage collection.
- A hint test in `test_skills.rb`.
- `test_ad_interactions.rb` (2) covers the framework beside what was there: an equipment set, a transformation, a character's passives and a companion's passives and technique boosts each add their own part under their own source and come off on their own; companion passives never take a character passive's place and stay under their cap.
- Upgrade tests for 1.0.12 worlds and universes, with the shipped 1.0.12 seed and pack as fixtures. The real maintenance upgrade from a 1.0.12 server now also checks that the character keeps every statistic, skill, proficiency, passive, heirloom and companion, and that their companion's techniques have caught up, in words; the world upgrade checks the new kit, summons, manuals and all 56 evolved forms.
- `test_ashen_dominion_multiplayer.rb` (solo): a defeat no longer passes for a flight. Waking at home also takes a player off the road, which the test had counted as fleeing. A defeat before a single flee could be tried (a stalled host, seen only in full suite runs) gets one fresh attempt; a defeat while fleeing fails. The kit is counted just before the final fight, because fleeing may pass a relic site whose survey gives a cipher (1.0.12 behaviour).

**Known limitations**

- Bundled combination techniques of the reused elemental skills (Flame-Infused Blade and others) are now reachable by AD characters, as in the bundled game.
- A summoned ally's damage doesn't add to its owner's reward share.
- Timed protection and discounts are kept in memory: a restart ends them early.
- Companions: the engine's combat AI still makes a companion's basic attacks; this game's tactician picks its techniques, at most one at a time and once a second, so a companion reacts within about a second rather than instantly. A companion's pick gap and the "already moving with you" reservation are in memory; a restart clears them (cooldowns, which matter, are saved).
- What combat actions can't express (heals for an owner, shields, target states and burns, scouting) is applied by this game's hooks when an action is done or lands, once per use.
- A synchronized technique's partner joins when the character's half is done, hit or miss. If the partner can no longer act by then (it fled, was stunned or ran out of stamina), its owner is told and it pays nothing; the character's half still counts.
- Behaviour modes weigh the weather and outdoor heat; terrain and light don't change how a companion fights.
- A companion's ultimate comes only with evolving. A companion that evolved before 1.0.13 gets its ultimate, evolution passive and look at its owner's next login.

**Unresolved**

- Three timing tests sometimes fail when the whole suite runs on a 2-core host: the game loop's 99th-percentile CPU (`test_crash`), its pause during a deployment's validation (`test_deployment_async`), and a Studio simulation job's 40-second wait (`test_combat`). Each passes alone. Measured against the build before the companion work, the loop's figures are the same, so they come from the host, not this release. Their limits are unchanged.

## 1.0.12 — Combat presentation

Report: [docs/reports/1.0.12-combat-presentation.md](docs/reports/1.0.12-combat-presentation.md). Design and reference: [docs/PRESENTATION.md](docs/PRESENTATION.md#combat-presentation).

**Engine**

- **The combat feed** (`Combat::Feed`, `Combat::Summary`, `Presentation::CombatText`, `Presentation::Narration`). It tells what the combat system already resolved and never takes part: no fight's numbers, timers, targets, costs, AI choices or rewards change. A test runs the same seeded fight with nobody reading and in every mode with every option, and compares every number.
- **Four display modes:** `compact`, `standard`, `cinematic`, `detailed` (plus `technical`). In the standard mode a narrated sentence comes with, for those involved, its result on a line of its own: `↳ 27 slashing damage [CRITICAL]`.
- **Narration.** Each blow is told from the facts of its outcome: the damage type's verbs by severity, the body part, the defence, a critical hit; in the cinematic mode also transformations, size and the surroundings. Templates for actions, weapons, creatures and damage types come from packs (`combat_narration`), Studio records or an action's own `messages`. Variety without chance.
- **Abilities.** A header as an ability is used (`◆ TECHNIQUE — RIVING CUT`), its activation line, its result, its cost and cooldown (detailed). Its healing is told with the amount actually restored, and its effects with their duration. Interruptions are told to both sides. Other players' techniques are headed in every mode, so a party sees what its members unleash. An ability's own lines can carry a severity range (`min_severity`/`max_severity`), so a line boasting of a devastating blow is only told for one (Ashen Dominion's Riving Cut now has a line per severity). How hard a blow sounds is counted against at most 200 health (`severity_health`), so big hits on a boss no longer read as scratches. A weapon's flame or glow flourish is shown to its wielder, and to others only in the cinematic display. Abilities can be named for narration (`presentation: { noun: }`); Ashen Dominion's non-energy ranged arts are told by name ("Ren's Drone Strike peppers..."), not as beams. A buff taking effect is a line of its own ("You gain Rampart Stance (15s)."), so one with a wind-up never reads as the result of someone else's blow.
- **The detailed breakdown.** For the attacker: base, weapon, statistic bonus, critical and other multipliers, and what was prevented. For the defender: what came in and what took it, by source. Opponents' statistics are never shown.
- **Filters** (`combat filter`) for allies' and companions' basic attacks, misses, the environment, damage over time, regeneration, healing and cooldowns; important events are never filtered. Allies' basic attacks are **condensed** into `Party damage: 186` lines (auto with four or more allies), and their totals add up to the log.
- **Party readability.** Your blows, your party's, your companions', enemies' and machines' each have a colour and words of their own. A party sees its own side's numbers; strangers never do.
- **Bosses.**
  - **Announcement:** a banner with health %, phase and target, and the pack's own announcement line.
  - **Telegraphs:** made from the action, with the real wind-up time, area or aimed at you, and whether it can be interrupted.
  - **Phases:** `present_phase`, with any reinforcements.
  - **Victory:** a victory line.
  - **Pack hooks:** `combat_rank` and `combat_boss_status`.
- **Effects** (`affects`, `effects active`, `combat effects`) with time left and stacks: states, timed effects, injuries, transformations. Effects that end together are told as one line. `cooldowns` lists cooldowns, and an ability says when it is ready again.
- **Encounter summaries** (`combat summary on|boss|off`): duration, damage dealt, received and absorbed, healing, critical strikes, skill progress, rewards, and the party's contributions as the reward system counted them.
- **HUD.**
  - **GMCP:** `Char.Combat` adds `boss`, `target.health` (ranked foes only), `effects` and `cooldown_names`.
  - **Web client:** draws a boss bar, effect and cooldown chips, party vitals and companions' health, and adds text size and line spacing settings.
  - **Telnet:** `combat hud on` puts a combat line above the prompt, and `combat hud` shows the whole HUD.
- **Vehicles and mechs.** Their crews get system damage as one block, with shield failure, the systems taken offline (weapons too) and systems back online. A wreck is a defeat line, and a machine's attacks are marked for onlookers.
- **Accessibility.**
  - Every coloured line also says what it means in words.
  - Combat uses readable base colours.
  - New themes: `colorblind` (Okabe-Ito).
  - ASCII readers get ASCII marks and punctuation; screen readers get no marks or bars.
- **Builders.** `combat_presentation` (labels, terms, display defaults, boss lines, effect descriptions); `presentation:` on actions and states; `transform:` on states; `combat_phrase` and `combat_announce` on appearance transformations. Studio records `combat_narration` and `combat_presentation`, and the Studio's combat sample screen.
- **Commands.** `combat settings|compact|standard|cinematic|detailed|filter|summary|hud|effects|cooldowns`, `cooldowns`, `affects`. `target` alone shows your target.
- **Changed wording.** Combat lines now read differently, and the amount is on its own line. Test expectations in four files that matched the old sentences now match the new form, each asserting the same property as before (who is named, who learns numbers, which colour); see the report.
- **Names at the start of a line are capitalised** (appearance's person references), after colour tags and one mark (`✦ The bandit's...`), not only at the start of a message.

**Ashen Dominion**

- **Headers.** Abilities are headed by their proficiency's category: TECHNIQUE, AETHER ART, TECH and ABILITY, plus DEFENSE and ULTIMATE.
- **Signature lines.** Riving Cut, Rampart Stance and Font of Life have their own lines.
- **Bosses and phases.** Elites, regional bosses and world bosses are announced. Phases are told from the encounter as it runs: Enraged, Reinforced, Resurgent, the final phase, and what makes the boss stronger right now.
- **Telegraphs and narration.** Ashmaw's and the Dreadnought's wind-ups are telegraphed in the game's words; Ashmaw has its own announcement, victory line and narration.
- **Theme.** The `ashen` theme colours the combat roles.
- **Data.** No world data changed, and there is no expansion.

**Appearance effects, laid out (1.0.12):** effects in a description are on lines of their own, each in its effect's colour, under a divider (`effect_layout: "lines"`, the default; `"prose"` keeps the old paragraph). In a room, each person's line takes the colour of the effect most their own, a few people's effects follow indented under them, and companions are listed beside their owners. Items show badges (rarity, ascension, enhancement levels, gems), and companions show their owner, form, level and bond. A companion with nothing of its look set is no longer "a person" first. See [EFFECTS.md](docs/EFFECTS.md#layout-1012).

**Ashen Dominion: how progress looks.** New appearance effects in each civilization's colour, all coming from play: heirloom Lineage (marks wake at 4, a legend at 12), three craftable gems (ember garnet, veil opal, lattice sapphire; +2 to one statistic each) glowing in an ascended weapon's socket, evolved companions, the Mirage Step passive, and the Glassfang mantle that Ashmaw's Bane unlocks. Achievements in the pack can now reward flags. Effects are re-checked as an achievement is earned, so what it unlocks is ready at once. `effects self` names where an effect comes from in words ("from your equipment", not "from auto"). See [ASHEN_DOMINION.md](docs/games/ASHEN_DOMINION.md#1012-how-progress-looks).

**Combat layout (1.0.12).** Abilities are blocks: their heading, then the narration, damage, effects and every hit of a multi-hit attack indented under it. Area attacks are one block, with everyone else gathered into one line and the detailed modes showing every hit. Spacing is a preference of its own (`combat spacing auto|tight|normal|roomy`): blank lines around abilities, telegraphs, phases and victory, never between ordinary blows. Companions, criticals and phases have marks of their own (`◦`, `✦`, a framed phase line); a companion's technique is headed for its owner only, and others' companions count with the party, with numbers. Condensed lines name six and add up the rest. Indented lines wrap at the player's width keeping their indent. Achievements, titles and skill progress earned mid-fight come after the summary, under "While you fought". The web client lays out a line at a time with hanging indents, line height 1.5, padding and readable colours. See [PRESENTATION.md](docs/PRESENTATION.md#layout-and-spacing-1012).

**From the eight-player preview (1.0.12):**
- **Area attacks:** what an onlooker sees of an area attack that reaches three or more is one line: "✷ Ashmaw's Quake catches Vex, Darius and 12 more; Oda and a lens drone avoid it." Their own blow, their own companion's, and any blow that kills are still told by themselves. The maker is named as that onlooker would have named them, and an unseen maker's attack is never gathered.
- **Narration:** a verb never echoes its noun ("Your slash rakes Ashmaw's legs", not "slashes").
- **Weather:** a climate's descriptions can differ by time of day; Ashen Dominion's sandstorm blots out the stars at night, not the sun.

**Long fights:** the same refusal ("not enough stamina") is told at most once in ten seconds; a buff given to many is one line; techniques are named in wind-ups ("Oda readies Puppet Strings."). On narrow screens, labels in tables are never cut short, and the combat summary uses short labels.

**Tests:** see [TESTING.md](docs/TESTING.md) (1.0.12 table).

### Technique build-ups

- Every technique now shows a build-up line under its heading ("◆ Oda — HUNDRED-HAND RUSH" / "Oda's hands tense and begin to blur, gathering for something big."). It shows in standard, cinematic and detailed, and to party members, allies and onlookers, not only in cinematic. Compact stays one line.
- Ashen Dominion: a build-up of its own for all 104 techniques and general abilities and all 28 companion techniques (`data/combat_presentation.yml`). Companion actions now read these lines.
- Engine: an action with no `activate` line gets one that fits what it is (flurry, area, unarmed, heavy, ranged, defence, utility), so no technique is announced by its name alone.
- New narration token `%{own}`: the attacker's possessive from their look ("his", "her", "their"; "its" for creatures), so a line names its user once.
- Fixed: per-reader combat layout state is now let go when a reader leaves or stops reading for two minutes (found by the leak test).
- Tests: `test/unit/test_ad_buildups.rb`.

### Review fixes

- Condensed combat lines: ally counts are kept per combatant, not per engagement. Before, every reader in a fight was given the first reader's count, so sides of different sizes could be condensed or filtered wrongly.
- A resized Telnet window (NAWS) is laid out for its new width at once. Before, a reader's combat settings were cached with the old width.
- Combat lines are wrapped after names are resolved for their reader. Before, the wrap measured the internal reference, so a long description ("a tall, broad-shouldered woman…") could overrun the window or wrap early. The wrap now also measures terminal columns (a CJK character or most emoji takes two), and a word wider than the line is broken to fit.

### Combat balance (Ashen Dominion)

Measured in the engine's own simulation and tuned by role and rank; numbers only (docs/reports/1.0.12-combat-balance.txt, docs/games/ASHEN_DOMINION.md#1012-balance).

- Auto-attacks cost no stamina. Before, stamina never recovered in a fight, and 24 of 45 damage techniques lowered their user's damage.
- Weapons: firearms have their own cadences and damage to match; fists are quick; every weapon's auto-attacks are within 20% of a sword's (bare hands 81%).
- Close-combat specialists attack more often with their own weapons: up to +80% (unarmed combat), +25% (swordsmanship), +20% (spearmanship).
- All 45 damage techniques tuned to their role's target (median 1.02 of target, 43 within 25%); buffs, stances, debuffs and heals on one scale, Adept above Novice.
- Companions deal damage by role; evolved forms a fifth more. Fixed: healer and medic companions' techniques had no effect; they now heal their owner.
- Elites, regional bosses and world bosses deal and take more, keeping the promised group sizes.
- Area techniques with several hits (Ashstorm Flurry, Suppressing Fire, Siege Barrage) now carry them in their multiplier: the engine strikes each target of an area attack once.
- Tests: `test/unit/test_ad_balance.rb`, `test/integration/test_ad_technique_balance.rb`.

### Fixes found by the integration tests

- The web client page (now larger than one TLS record) could arrive cut short over TLS: the connection and the TLS front closed straight after the first write. Both now send everything, then close (a client that stops reading is still dropped).
- The effects scene test expects the room line with its visible effects (1.0.12 room effects).

### Ashen Dominion character creation

- Four starting proficiencies (was two), chosen freely from all 33, all different, whatever the civilization. The screen counts 0/4 to 4/4, and `info <one>` shows a proficiency's description, the statistics it leans on, its introductory abilities and what they need. The confirmation shows each introductory ability as ready or not yet.
- Two starting passives (was one), each with its own rarity roll: common 50%, rare 35%, legendary 15% (was 70/25/5). They are always different, two legendaries can happen, and a rarity with nothing left falls to the next one down. Both are revealed at the first wake.
- Starting abilities: every introductory ability of the four proficiencies the statistics allow (up to eight), general ones up to four if fewer. Advanced abilities are never given at creation.
- `auto` statistics meet the introductory abilities' requirements first. Prerequisite skills are learned once, at the highest level needed.
- Kits are merged by item (no duplicates; shared ammunition comes as the larger box) and recorded item by item.
- Passives are rolled from the character's own seeded generator and recorded before their effects apply, so a crash, restart or copyover rolls the same.
- Passives combine safely: modifiers each once, by their own ids; survival and experience bonuses add up to `passives.limits`.
- Optional one-time update for older characters (`creation.migration`, off by default): up to two more starting proficiencies via `origin upgrade`, and one more passive, keeping the original. It cannot be repeated.
- Settings in `data/settings.yml` `creation`, checked when the pack loads. `origin` lists both passives; `origin proficiencies` lists all 33.
- No Studio change was needed: the Studio has no Ashen Dominion-specific page, and its character views show passive modifiers under each passive's name.
- Review fixes: the older-character update gives passives only up to `starting_passives` in all (no third passive for a character who already has two), and records each kit item as given (an interrupted update never duplicates one); with `allow_duplicate_passives: true` a repeated roll is kept and shown, its effect once (before, it was silently dropped); the proficiency data's comments follow the current settings.
- More review fixes: a kit item (new character or update) is recorded only once it is actually given, and the step is not done while one is missing, so the next login gives it; giving an item is all or nothing (a failure part-way removes what it made); an update step that fails is finished at the next login; `origin` shows a repeated roll; `origin upgrade heavy weapons` takes a name of several words.
- Tests: `test/unit/test_ad_creation.rb` (23); Telnet creation tests updated for four proficiencies.

### Ashen Dominion equipment collection

Eighteen equipment sets (was three). Data: `data/equipment_sets.yml`. Code: `lib/sets.rb`. Docs: [ASHEN_DOMINION.md](docs/games/ASHEN_DOMINION.md#the-equipment-collection-1012), `help equipment sets`. Report: docs/reports/1.0.12-equipment-sets.txt.

- **Nine civilization sets:**
  - Iron Dominion: Iron Juggernaut, Ashsteel Duelist, Siegebreaker
  - Veiled Covenant: Aetherweaver, Soulbinder, Ascendant Oracle
  - Meridian Collective: Ghost Circuit, Longshot, Nexus Engineer
- **Six universal sets:** Dune Reaper, Leviathan Carapace, Voidforged Regalia, Wasteland Sovereign, Phoenix Protocol, Relic Hunter.
- **Unchanged:** Bastion Warplate, Veilwalker and Meridian Field Kit.
- **Pieces and bonuses.** Four to six pieces each (79 new pieces), with cumulative 2-, 3-, 4- and 5-piece bonuses. Each new set's complete form has an ability of its own (conditional damage, mitigation, defence, a riposte, life drain, a party banner, a cheat-death), resolved in combat. Each set gives something up for what it does well, and pieces of different sets mix.
- **Advancement.** Ascension bonuses for two ascended pieces and for the whole set (the ability a quarter stronger, and a look). Gem sockets on weapons and epic body pieces. Panoply, a resonance for set pieces worn together. An appearance effect for every complete set. Refinement, specialization and equipment ranks work as for all gear.
- **Civilization sets** come from a quartermaster in each capital (pieces by standing: Trusted, Citizen, Honoured, Exalted), nine set quests and three repeatable requisitions, and recipes made only in that capital's workshops with commendations. Anyone may earn the standing; no requirement names a civilization.
- **Universal sets:**
  - elite drops and chitin crafting (Dune Reaper);
  - world bosses (Leviathan Carapace);
  - every regional boss and void embers (Voidforged Regalia);
  - a six-quest campaign from Concord Crossing (Wasteland Sovereign);
  - phoenix cells from machine bosses and crafting (Phoenix Protocol);
  - relic sites surveyed by exploring, and the relic broker (Relic Hunter).
- **Materials:** nine new ones. Loot additions are guaranteed entries with their own chance, so no existing drop got rarer.
- **Pacing** is set for 6–10 players.
- **Review fixes:**
  - Sovereign's Banner now reaches party allies even when neither attacker nor target wears a set.
  - Rebirth and Foresight cooldowns are saved with the character, so a reload or restart no longer resets them.
  - Panoply counts only pieces of the eighteen sets, by set membership, so the earlier sets' unchanged items count and other refined gear does not.
  - Soul Tether heals by health actually lost, not by overkill.
  - Riposte triggers only on a full parry or dodge.
  - Rebirth now works when its wearer has exactly 1 health: the blow is turned aside and the core mends at once.
  - Panoply scores with the gear system's own API from the formula context, and never caches a half-built list of set pieces during start-up.
  - The cooldown test saves the characters, restarts the server on the same files and reloads them.
- **`gearsets`:** the collection, each set's pieces, what each needs, and where each comes from, in words.
- **Display (engine).** The item card lists the set's bonuses at their piece counts, active ones in colour. `sets` shows the set's description and describes ascension effects. Bonuses may carry a description.
- **World expansion `1.0.12`.** It carries the new prototypes, merchants, quest givers and quests, and the three socket gems. Fixed: during 1.0.12 development the gems had been written into the already-shipped `1.0.11` manifest, where a world that had applied 1.0.11 would never have received them. That manifest is back exactly as 1.0.11 shipped it.
- **Tests:**
  - new: `test/unit/test_ad_equipment_sets.rb` (19);
  - a 1.0.11 world upgraded offline and through the supervisor;
  - quest-count and playability tests updated for the 21 new quests.

## 1.0.11 — Stability before balancing

Report: [docs/reports/1.0.11-stability.md](docs/reports/1.0.11-stability.md).

**Engine**

- **Fix: restoring the same backup twice repeated a recovery identity** ([HARDENING.md](docs/HARDENING.md)). The restore epoch came from the backup, so the second restore of a backup matched transactions journalled after the first. Each restoration now has a unique generation, the epoch only increases, the universe keeps its identity and history (also for backups without a universe record), and only the current generation's transactions are replayed; others are kept for the administrator.
- **Fix: opposing quest branches could both be taken and paid** ([WORLD_BUILDING.md](docs/WORLD_BUILDING.md)). Quests' `branch` and `branch_lock` (accept or complete); active quests count; completion checks again; abandoning follows the lock; characters holding both are reconciled at login (set aside, nothing taken back). `!quest:x` now means neither taken nor completed.
- **Fix: a fight broken off and resumed forgot what was done** (found while testing this release): a boss that slipped away and was caught again rewarded only the last exchange. Damage, damage taken and support now come with each combatant into the resumed fight for five minutes, once.
- **Fix: support was lost when engagements merged, and counted against unrelated enemies** ([COMBAT.md](docs/COMBAT.md)). Per-ally support, kept through merges, counted for a defeat only when given to those who fought it, by their allies; healing capped by harm suffered, refreshed buffs counted once, all support capped by the damage the enemy took; protective states count as support.
- **Names several packs define** ([CONTENT_PACKS.md](docs/CONTENT_PACKS.md#names-several-packs-define)): the place's pack first, choices otherwise, namespaced ids (`pack:id`), never a silent pick across packs; `--check-content` and the Studio (`/api/content/names`) list them. Every registry's `find` and the skill and technique lookups use it.
- **Skills commands:** "Abilities" (not "Abilitys"); one heading per category name.
- **Combat commands:** `perform` takes an action's display name ("perform rampart stance [who]"); `combat actions` lists, by name, only the actions you may use (1.0.10 listed every pack's ~200 ids); a combat action's `users: npcs` keeps a creature's or companion's own attacks from players (they could perform them). `stats <statistic>` names a modifier's source ("the Kharn Greatblade", not "item:i-...").
- **No internal ids on players' screens** (`Presentation::Sources`): every statistic, every resource ("+20 from Second Heart", was "ad_passive.second_heart.0: add 20 from ad_passive"), skills' sources, effects' sources ("from your weapon rank", was "rank:weapon"), `combat history` (action names) and `build blueprints` (names; the namespaced id only where packs share a name). Packs name their own sources with `modifier_source_label`. Staff still see ids.
- **`Character#deferring_text`:** holds a character's messages to show them later.
- **`--check-content`** reports notes (listed, not counted).

**Ashen Dominion**

- Every civilization's opposing paths are branch groups; the `1.0.11` expansion brings them to existing worlds.
- All 29 bosses have a defeat record, an achievement (once) and a title of their own; seven regional bosses had none. A boss without them stops the pack loading.
- "Rim Slam" (was a second "Shield Bash"); the wake-up first, then a short summary of the setup; the lantern explained; a dark-room hint; chargen text fixes.

**Tests:** see [TESTING.md](docs/TESTING.md#expansions-recovery-and-the-ashen-dominion-1010) (1.0.11 table).

## 1.0.10 — Expansion-safe deployments and the Ashen Dominion campaign

Report: [docs/reports/1.0.10-expansion-safety-and-campaign.md](docs/reports/1.0.10-expansion-safety-and-campaign.md). Game design: [docs/games/ASHEN_DOMINION.md](docs/games/ASHEN_DOMINION.md#the-campaign-and-encounters-1010).

**Engine**

- **World expansions in deployments** ([DEPLOYMENT.md](docs/DEPLOYMENT.md#world-expansions)). Validation detects pending expansions and previews them on an isolated copy of production data; the candidate applies them to its scratch copy in the sandbox. `update apply --approve-expansion` is required; hot reboots and `copyover` are refused while an expansion is pending. The supervisor backs up (verified), applies (`expanding`), validates (`--fsck`, `--expand-seeds --verify`) and starts. Interrupted steps resume; a failure after the data changed stops for an administrator. Rollback past an applied expansion is refused, including, in copy mode, to packs the rollback would put back.
- **Dependency-aware expansions** (`World::SeedExpansion`). Every addition carries its references; a conflict takes its dependents with it; unreachable rooms are left out; collisions inside one expansion are found; identical definitions are told from different ones; repairs update earlier seeded definitions only where unchanged by builders. The world is validated before writing; one transaction; a per-item ledger (completed, skipped, failed, pending); an incomplete expansion is "partial", never "applied", and is resumed. `--verify` and `--json`.
- **A read-only preview.** `--expand-seeds` without `--apply` opens the data read-only (`Store.new(read_only: true)`) and works on an isolated copy when recovery or migration would be needed. Regression tests compare every file before and after, with primary and fallback recovery pending.
- **Fallback identity** ([HARDENING.md](docs/HARDENING.md)). Complete universe ids (`u-<uuid>`), sealed `universe.json` and `owner.json`, restore epochs, moves told from clones, a remembered fallback location, damaged journals kept. `--adopt-fallback FILE --confirm DIGEST [--partial]` (preview, duplicates refused, a crash-safe ledger, sources kept), `--set-aside-fallback`, `--confirm-relocation`.
- **Contribution rewards** ([COMBAT.md](docs/COMBAT.md)): a reward policy's `contribution` weighs damage dealt, damage taken and support given (healing, buffs, protective states). `combat.note_support`; the reward event carries `contribution`.
- **Quests and resets:** repeatable quests with a `reset`; `!quest:`/`!flag:` requirements; reset `respawn` vacancies (saved); a cancellable `before_reset_spawn` event; the simulation's `proto` side.
- **Fix: stacked quest items** counted as one, and a delivery took the whole stack.
- **Fix: a repeatable quest generator** dropped `repeatable` from the Ashen Dominion's 1.0.9 quests.
- **Fix: version order** of expansions (1.0.10 sorted before 1.0.9).
- **Fix: renamed data directories lost their fallback journal** (1.0.9 named it after the directory).
- **Fix: a corrupted fallback journal was truncated** at boot; it is now kept and blocks for a decision.
- **Status:** `update status` shows expansions (and an unreadable manifest as such).

**Ashen Dominion** (same 200 rooms)

- 139 quests (43 repeatable), 51 elites, 23 regional bosses and 6 world bosses (the Colossus of the Shifting Sands, the Aetherite Devourer, the Starfall Dreadnought, the Hollow Sovereign, the Buried Leviathan, and Ashmaw), with abilities, phases, adds, resistances, environmental strengths and weaknesses, configurable world-boss spawn conditions, loot, rare companions, titles, records and achievements; `study <foe>`.
- Warfare: logistics in water instead of the sample pack's unobtainable rations; the reach ground is a holding (fortifications there are fought over); breaching charges (siege equipment) at the outpost.
- The handbook's combat, achievements, companions and warfare chapters cover the new progression.
- The `1.0.10` expansion brings it to existing 1.0.8 and 1.0.9 worlds.

**Tests:** natural difficulty everywhere (no creature is weakened; players are prepared instead); a whole war through commands; real-supervisor upgrades of 1.0.8 and 1.0.9 universes; reload, SIGKILL and restore with real processes; 1, 2, 6 and 10 concurrent clients ([TESTING.md](docs/TESTING.md)).

## 1.0.9 — Stability and the Ashen Dominion expansion

Report: [docs/reports/1.0.9-stability-and-expansion.md](docs/reports/1.0.9-stability-and-expansion.md). Game design: [docs/games/ASHEN_DOMINION.md](docs/games/ASHEN_DOMINION.md#the-expanded-world).

**Engine**

- **Fallback journal isolation.** Universes that shared a fallback location could replay each other's recovery transactions.
  - Each universe now journals in its own directory, named after its data directory and its universe id (`<data dir>/universe.json`), with an `owner.json`.
  - Every journalled operation is tagged with its universe, and nothing of another universe is ever replayed.
  - Pending transactions whose owner can't be determined block the boot with an actionable message. These are a pre-1.0.9 journal (also under the new `storage.legacy_fallback_dirs`), a journal claimed by another data directory, or one from a moved data directory.
  - Administrators decide with `bin/yamimud --fallback-status` (read-only) and `--adopt-fallback FILE`. Nothing is discarded.
  - Offline tools read the fallback journal as the server does.
  - `config/ashen_dominion.yml` now has its own fallback location, logs, metrics, deployment directories and ports.
- **World expansions.** `bin/yamimud --expand-seeds [PACKS] [--apply] [--skip-conflicts]` (`World::SeedExpansion`) brings a pack's new seed content into an existing world.
  - It previews first, then makes a verified backup and applies everything in one transaction.
  - It only adds, is idempotent and is recorded in `world/expansions.json`.
  - Conflicts are detected before anything is written: ids, exits, coordinates, dangling exits.
  - A server finding a pending expansion doesn't seed the new areas on its own, and says what to do. New worlds count expansions as applied.
- **Fix: object deposits were always invalid.** An item prototype's `deposit` data had to name a room or an area, which an object deposit can't. Every one was dropped with a warning: the bundled `wilds:wreck` could never be salvaged, and `--check-content --strict` failed. All 25 packs now check with 0 errors and 0 warnings, and CI runs the strict check on the Ashen Dominion configuration too.
- **`construction_protection_changed`** is published when staff (or a script) change a structure's protection.
- **`Gear::System#seed_source`:** controlled seeds for crafting, loot and advancement/ascension rolls. Play is unchanged (the clock); tests use it.

**Tests**

- **Deterministic ascension tests.** The two intermittent failures (`TestAscension#test_commands_cards_comparison_sets_and_gmcp` and the hardening confirmation test) rolled the master's 95% chance from the clock. They now use controlled seeds.
  - New tests cover a success and a failure through the command, the unchanged probability (400 seeded attempts within three standard deviations of 95%), and fresh seeds in play.
  - 25 repeated runs of each on epoll and on select: all passed.

**Ashen Dominion**

- **Settlement protection hardening.**
  - A homestead's territory is resolved only from persistent ids, and verified: the `ad_homestead` type, the structure's owner, and the yard actually in it. Another holding of the same owner is never taken for it.
  - Introductory protection is recorded (`ad_intro`) and told apart from staff's. Staff protection is never lifted.
  - Territories left by 1.0.7 and 1.0.8 are reconciled by who protected them (the territory's own history).
- **200 authored rooms in nine areas** (75 before, unchanged):
  - +10 per capital, +20 waste, +12 fields, +14 ruins, +9 reach;
  - the Underground Caverns (20);
  - Concord Crossing (20), the protected neutral hub: market, bank, gathering hall, quest and bounty boards, recruitment, public workshops, menagerie, garage, clinic, warehouse, contract office, water tower, homes, tavern.
- **New content:**
  - 23 service NPCs;
  - 20 enemy kinds, 10 elites, 4 regional bosses and a world boss;
  - 25 quests (7 repeatable);
  - 41 equipment and consumable items (25 craftable) and 5 materials;
  - 16 deposits and 3 extraction machines;
  - 6 frontier companions (bought, tamed, hatched, built, earned);
  - 4 vehicles;
  - 10 achievements and 5 titles;
  - two new war holdings with three objectives;
  - four residential properties, two IC boards, a neutral trainer;
  - the Prism Lock puzzle (`align`).
- **Balance:**
  - encounter sizes by tier;
  - NPC-supported markets and supply runs, so nothing depends on others being online;
  - three steps from every capital to the Concord.
- **Handbook and creation:** the handbook covers the wider world. Every new character also carries a glow lantern: at night outdoors you can't make out what you fight without light.
- **Expanding an existing world:** `bin/yamimud --config config/ashen_dominion.yml --expand-seeds --apply`. Everything players have is kept.
- **New tests:** `test_ashen_dominion_expansion.rb` (6), `test_ashen_dominion_world_upgrade.rb` (4), `test_ashen_dominion_multiplayer.rb` (1, 2, 6 and 10 players over Telnet, and a copyover; 5), `test_fallback_isolation.rb` (6), plus regression tests in `test_extraction.rb`, `test_ascension.rb` and `test_ashen_dominion_settlements.rb`. Each engine fix's test fails with that fix reverted.

## 1.0.8 — Ashen Dominion: settlement protection and handbook fixes

Report: [docs/reports/1.0.8-ashen-settlement-fixes.md](docs/reports/1.0.8-ashen-settlement-fixes.md).

- **Fix (high): protection didn't end for offline owners' territories.** When a homestead's protection expired with its owner offline, the structure was released, but the territory stayed protected for good: the timer looked for the owner among loaded characters.
  - The structure now records its territory's id. The timer resolves the territory from that record, or from the territory register by type and holder, never from who is online.
  - Territories already stuck this way are released by the same timer.
  - The owner is told once, at their next login.
- **Fix (medium): `handbook replace` could duplicate the handbook.** It only looked in the character's immediate inventory, so a copy in a bag or strongbox was ignored and a second one issued.
  - It now searches everything they carry and the loaded world, and returns a mislaid copy to them.
  - Each copy carries a serial recorded on the character, so a copy that was out of reach when a new one was issued is superseded. It is withdrawn when it moves or at its owner's login.
- **Tests:** 4 new tests in `test_ashen_dominion_settlements.rb` (15 in all). Each fix was reverted to check that its tests then fail.

## 1.0.7 — Ashen Dominion: starter settlements and the handbook

Design: [docs/games/ASHEN_DOMINION.md#starter-settlements](docs/games/ASHEN_DOMINION.md#starter-settlements). Report: [docs/reports/1.0.7-ashen-settlements.md](docs/reports/1.0.7-ashen-settlements.md).

- **Starter homesteads.** Every new character keeps their capital start and also gets a homestead outside it, on a homestead row off one of their civilization's two frontier trailheads. A homestead has a yard (claim marker, water condenser, fabricator, room to build) and a shelter (bed, strongbox).
  - Homesteads and rows are construction structures, apart from the authored rooms. They are granted through `plan!`, so every site check applies, then completed, owned and protected through the construction system's own operations.
  - One per character and at most 3 per account; deleting characters frees nothing. Characters made before 1.0.7 get theirs at their next login.
  - On first arrival the homestead becomes the owner's territory. The structure and territory are protected for 14 days.
  - Owners rename, describe, build on, upgrade, annex, lock and defend it with the existing commands. `respawn settlement|capital` sets where they wake.
- **The Frontier Survival Handbook.** A bound, read-only 15-chapter book, given at creation and restored at login or with `handbook replace`. Chapter 15 is written for its reader from the world's real exits each time it is read, and follows a moved settlement or a changed road. New commands: `handbook`, `respawn`. New help: `ashen_homestead`, `ashen_handbook`.
- **Fix: a protected territory couldn't grow.** `Territory#expand!` refused any territory not in a *held* state, including a protected one with a holder. It now accepts a protected territory that has a holder; every other check is unchanged.

**Tests:**

- `test/unit/test_ashen_dominion_settlements.rb`: 11 tests.
- The Telnet test also walks to the homestead and sets the respawn point.
- `test_territory.rb` has a regression test for the territory fix, which fails with the fix reverted.
- Fixed a flaw in the 1.0.6 Telnet test: a rolled passive can raise a statistic's value, so it now checks the base value.

## 1.0.6 — Ashen Dominion

A complete game, built as a content pack on the engine: [docs/games/ASHEN_DOMINION.md](docs/games/ASHEN_DOMINION.md). Report: [docs/reports/1.0.6-ashen-dominion.md](docs/reports/1.0.6-ashen-dominion.md).

- **New pack `ashen_dominion`.** It loads after the 24 bundled packs (`config/ashen_dominion.yml`, with its own data and backup directories). It has:
  - 75 rooms in seven areas, three civilizations, six-step character creation;
  - 33 proficiencies with 104 abilities, 45 passives;
  - 18 bound heirlooms that grow with Legacy, 18 companions;
  - survival (water, heat, sandstorms, aether, fumes, shelter);
  - 73 items, 8 vehicles and mechs, an economy with 10 resources and 15 deposits;
  - territory and an objective-based war, 11 blueprints, 18 creatures with four bosses, 10 quests, achievements and help.

  Every definition is data (`content/ashen_dominion/data/`). The world is generated from it by `contrib/ashen_dominion/build_world.rb`.
- **Fix: starting statistics were ignored.** With any resource given to NPCs by default (the combat pack), a new character's statistics block was opened empty before `ensure_stats`, which then skipped the starting values and every `starting_stats` hook. A character with no base values of its own now gets them.
- **Fix: vehicle dealers failed area validation.** Shops that sell vehicle prototypes, as docs/VEHICLES.md describes, were rejected as "not an item". They are accepted now, and a vehicle's price is what the "free" warning checks.
- **Fix: logins raised in the territory system.** Arriving from nowhere looked up a constant in the wrong module. The error was caught, but the arrival's territory events were lost.
- **Fix: the time of day was asked before the calendars were read.** Companions put away at boot triggered appearance effects that asked the time before the environment had started. Calendars are now read when first asked.
- A character's starting values no longer include profile-only statistics or skills.

**Tests:**

- `test/unit/test_ashen_dominion.rb`: 26 tests.
- `test/integration/test_ashen_dominion.rb`: creation over Telnet, play, a restart.
- One regression test each in `test_rpg.rb` and `test_vehicles.rb`.

Each engine fix's test fails with that fix reverted.

## 1.0.5 — Supervisor completion fix

Maintenance: one defect in 1.0.4's fix. Nothing else changed. Report: [docs/reports/1.0.5-supervisor-completion.md](docs/reports/1.0.5-supervisor-completion.md).

- **A supervisor interrupted while completing a deployment left the server waiting.** The supervisor saved its phase as `healthy` before it committed the content and wrote the completion mark. Its recovery (at start and after a server crash) looked only for the `activated` phase. A crash between the two therefore left the deployment confirmed but never completed, with its content transaction open, and the server stayed `confirming` indefinitely.
  - Recovery now goes by the records: the deployment is confirmed (last known good names it) and not marked complete, whatever phase was saved.
  - The phase is now saved after the content commit and migration record, just before the mark.
  - In-process deployments mark completion too, so the records mean the same thing in both modes.

**Tests:** one unit test (start, after a crash, and a completed deployment left alone) and one real-process test (the supervisor SIGKILLed at `supervisor:completing`, after the phase was saved). With the old condition restored, the real-process test reproduces the stuck `confirming`. 5 mutations, all caught. Results: 2,087 runs on each reactor, 0 failures.

## 1.0.4 — Rollback and confirmation fixes

Maintenance: two deployment defects in 1.0.3's fixes. Nothing else changed. Report: [docs/reports/1.0.4-rollback-and-confirmation.md](docs/reports/1.0.4-rollback-and-confirmation.md).

- **Interrupted manual rollback.** Two gaps let a crash after the link moved, but before the rollback finished, restore the wrong content and pins:
  - the rollback's journal entry (`staging`) was never resolved at start;
  - pre-boot recovery reverted any open content transaction, the rollback's own included.

  The server then started the older release with the newer content and pins put back. Recovery now resolves an interrupted rollback first, by where the link is:
  - at the target: completed (content and pins kept, last known good, `rolled_back`);
  - at the source: undone (`failed`);
  - anywhere else: the start is refused for an administrator.

  In-process, a link move the activator had recorded is completed first. The records a rollback undid stay undone even if it stopped before marking them.
- **Supervisor finalization race.** The server finalized its journal (`healthy`) as soon as last known good named its deployment, while the supervisor could still be committing the content transaction and the migration record. If the supervisor died there, the journal said `healthy` with the content still open.
  - The supervisor now marks the record complete as its last step.
  - The server waits for that mark and for the content transaction to be closed, both while running and at a restart.

**Tests:** 6 new tests in existing files, plus assertions added to two existing ones. One new test uses real processes and kills the server at a new crash point, `rollback:activated`; the extended supervisor test also uses real processes. Each fix was checked by removing it: 12 mutations, all caught by a test (one only by the unit test, not the real-process one; see the report). Results: 2,085 runs on each reactor, 0 failures.

## 1.0.3 — Deployment fixes

Maintenance: four deployment defects fixed, two high and two medium. Worlds, saves (schema 10), packs, commands, Studio routes and settings are unchanged, and no setting was added. Report: [docs/reports/1.0.3-deployment-fixes.md](docs/reports/1.0.3-deployment-fixes.md).

- **Rollback after a completed deployment (high).** A rollback past a completed deployment moved only the code. In copy mode, the newer packs and pins stayed: old code ran with new content. In release mode, the pins stayed: the old packs no longer matched them, and pinning refused to load them at the next start. Last known good also stayed on the release rolled away from, so a later automatic rollback went back to it.
  - Commits now keep the previous files and pins as undo records (the newest `deployment.release_retention`).
  - A rollback puts back the content and pins of every completed deployment it goes past, as its own content transaction. If it can't do so exactly, it refuses with the reason: an edited pack, a pruned record, a pre-1.0.3 record, or a pin mismatch.
  - Last known good follows a rollback to a release that was verified before.
  - Automatic rollbacks go back to the release the failed deployment replaced.
- **Interrupted health verification finalization (high).** A crash after the verification passed but before the deployment was finalized could undo it. In-process, the content was committed before last known good was written, so a crash between the two left the new content with the old release. Under a supervisor killed right after recording last known good, the next supervisor rolled the verified release back. A server crash during that gap reverted its content at the next start, and the journal recorded the deployment as failed.
  - The last-known-good record is now the commit point and is written first.
  - Every recovery path finishes a deployment it names instead of undoing it: the server's pre-boot recovery and journal check, and the supervisor at start, after a crash, on a late failure report and when resuming a migration.
- **Required candidate isolation (medium).** `required` ran candidates with the network open when the configured restriction (`network: deny`) needed Landlock ABI 4 and the kernel had less. An apply also accepted a validation made before `required` was set, or without isolation.
  - `required` now refuses unless all the configured isolation can be established.
  - An apply accepts only a validation made under the isolation required now.
- **Missing CI status enforcement (medium).** `require_for_manual` let releases with no CI record through: local sources, `ci.check: false`, nothing reported. Commit statuses were never read, so a CI that reports statuses could fail or be pending unnoticed. Only the first 100 check runs were read. A scheduled automatic apply didn't re-check CI.
  - Where CI is required, it must now pass for the release's own commit: every check-run page and the commit statuses, failing closed.
  - The automatic gate also applies at the scheduled apply.

**Tests:** 11 new tests (two new files; one test with real processes), each fix checked by removing it (25 mutations, all caught). Results: 2,079 runs on each reactor, 0 failures.

## 1.0.2 — Remaining deployment findings

1.0.2 closes the four findings 1.0.1 left open: fixes that were in the code but had no test of their own. Each now has a dedicated regression test, and each test was checked by removing its fix (8 mutations, all caught). No behaviour changes; v1.0.0 and v1.0.1 worlds, saves and packs work unchanged. Report: [docs/reports/1.0.2-deployment-findings.md](docs/reports/1.0.2-deployment-findings.md).

- **A failed live update under the manual rollback policy** is put back completely (packs, files, pins and the link) in the same process, with no intervention: `test_a_failed_live_update_is_put_back_completely_under_the_manual_policy` (real processes).
- **A slow boot with deployments disabled** under the supervisor is not killed: the server beats from the start of its boot and keeps beating: `test_a_slow_boot_with_deployment_disabled_is_not_killed` (real processes; a new test-only delay point, `YAMIMUD_TEST_DELAY_AT`, makes the boot slow).
- **Offline tools** (`--migrate`, `--fsck`) refuse to migrate managed data (exit 78, data untouched), and do migrate it with `deployment.allow_startup_migration`: `test_offline_tools_never_migrate_managed_data` (real launcher).
- **A kill decided for one server** (its reason and its KILL deadline) never carries over to the next one: `test_a_previous_servers_kill_never_carries_over_to_the_next` (real child process).

**Results:** 2,068 runs on each reactor, 0 failures (final runs; the first run on each failed on a stale version string in one test, since fixed).

From 1.0.3 on, releases are maintenance: bug fixes and performance improvements as needed.

## 1.0.1 — Deployment Reliability

1.0.1 is about deployments only: no gameplay changes. v1.0.0 worlds, saves (schema 10) and content packs work unchanged. Commands, Studio routes, settings and public APIs are kept; `update apply` now answers at once and reports how it ends (the expensive part runs in the background), and pin approval names the validated release (`--approve-content-pins` with `--approve <digest>`). It has two parts: the reliability update below, then the hardening pass it builds on. The release report, with root causes, measurements and test results, is [docs/reports/1.0.1-deployment-reliability.md](docs/reports/1.0.1-deployment-reliability.md); recovery is documented in [docs/RECOVERY.md](docs/RECOVERY.md).

### Deployment reliability

1. **Persistent content transactions.** A content update is one durable transaction (`deployment/engine/content_tx.json`).
   - **Kept until verified:** the previous pack files (`<pack>.deploy-prev`) and the previous content.lock are kept until the deployment passes its whole health window.
   - **Restored on failure:** every changed pack is put back on any failure — a failed reload, a failed verification (in the same process for live updates), a crash, an interrupted copyover, a supervisor rollback.
   - **Recovery paths:** the supervisor and a pre-boot recovery (before any pack loads) both restore the files and pins.
   - **No half-updated registries:** when the previous content can't be reloaded in-process, the server restarts cleanly (exit 75).
   - **Blocked starts:** a transaction that can't be reverted blocks the start (exit 78).
2. **Persistent migration recovery.** Migrations are a durable state machine (`Deployment::Migration`): pending, preparing, quiescing, backing_up, activating, migrating, validating, starting, verifying, completed, failed, intervention_required.
   - **Recorded and resumed:** every state is recorded before its step; an interrupted migration is resumed idempotently by the next supervisor, or stops for an administrator.
   - **Verified backup:** every migration needs a verified backup of the final data, taken after the server stopped, whatever `require_backup` says.
   - **No ordinary starts meanwhile:** no ordinary start (or offline tool) runs while a migration is unfinished.
   - **Data safety:** data is never downgraded and no backup is restored automatically; the migrated data is checked before anyone connects.
   - **Unmanaged migrations off:** under deployment management an ordinary start never migrates data (`deployment.allow_startup_migration` restores 1.0.0's behaviour).
3. **Transactional content pinning.** Pins move with the content in every mode (live reloads, copyovers, cold restarts, migrations; release and external content directories).
   - **Bound to the release:** each new pin is marked `approved_for: "<release>@<digest>"`, and approval is bound to the validated digest.
   - **Restored on failure:** previous pins are kept until verification and restored on any failure.
   - **Health check:** a new `content_consistency` check compares the running packs with content.lock.
   - **Never switched off:** validation no longer switches pinning off for the candidate; it pins the candidate's data copy with the new digests.
4. **Supervisor watchdog.** Every launch is watched:
   - startup and first-heartbeat deadlines;
   - heartbeat freshness (stale files from earlier runs or dead boots are ignored), process, boot, release and deployment identity;
   - loop responsiveness;
   - verification progress;
   - graceful-shutdown deadlines.

   Hung and unresponsive servers are stopped. Failures and restarts are counted on disk; restart loops stop for an administrator. A restarted supervisor adopts the running server instead of starting a second one.
5. **Consistent validation snapshots.** Validation and backups use a snapshot coordinated with the persistence writer: after every queued save, under the store's commit lock, hard-linked (cheap for large worlds).
   - **Verified copy:** a worker makes a verified copy (every file hashed; files changed since the snapshot are detected) for the candidate, which never sees production data.
   - **Cleanup:** snapshots are removed afterwards.
   - **Invalidation:** a validation stops counting when production's schema, configuration, pins or packs change.
6. **Subprocess lifecycles.**
   - **Deadlines:** a deadline holds until the process and its output pipes are done, so descendants keeping stdout/stderr open are found and killed with their group.
   - **Never a false success:** a run (or an operation) that leaves processes behind is never a success.
   - **Bounded output:** the rest is read and dropped.
   - **Orphan workers:** workers record their candidates' process groups and stop when their server dies; a starting server stops and cleans up operations a previous process left running.
   - **Cleanup:** temporary files are removed after a cancel or failure.
7. **Candidate isolation policies** (`deployment.validation.isolation`: required, automatic, disabled).
   - **Required:** refuses to run candidates the host can't contain.
   - **Jail:** Landlock filesystem jail; execution limited to Ruby; TCP denied (ABI 4+); resource limits; scrubbed environment and configuration secrets.
   - **Reporting:** the effective isolation and its limitations are reported, and an unisolated run is never called isolated.
8. **Main-loop performance.** Moved off the game loop:
   - manifest hashing at apply;
   - the pre-deployment backup (snapshot copy and fsck);
   - content preparation;
   - in-process activation;
   - webhook delivery;
   - release cleanup;
   - pack digests.

   Measured with 20,000 documents: worst game-loop tick gap 61–85 ms during a whole deployment, against 2.7–2.9 s blocked for the same work done synchronously.
9. **Archive and HTTP limits.**
   - **Archive:** entry count (directories and metadata included) and download duration are limited.
   - **HTTP:** GitHub JSON is streamed with a size limit enforced while it arrives; redirects and request duration are configurable and enforced; error bodies are read only up to a small bound.
10. **State and concurrency.**
    - **Request lifetime:** activation requests expire, are cancelled under a per-request lock when the server stops waiting (a late supervisor can't carry them out), and are refused unless the server's journal shows that deployment activating.
    - **Answers:** every answer names its request and deployment.
    - **Restarts:** a start cancels requests a previous process left unanswered.
    - **Retention:** retention protects every recovery artifact.
    - **Consistency:** `update status` reports code/content mismatches.

Also:
- **Studio and `update status`:**
  - transaction, migration and content-transaction state;
  - current and previous releases and active content digests;
  - backup verification and snapshot integrity;
  - isolation;
  - heartbeat and watchdog;
  - failed attempts, pending recovery and interventions.
- **GitHub Actions** (`.github/workflows/ci.yml`). The required checks:
  - syntax;
  - unit (Ruby 3.1–3.3, two Ubuntu releases);
  - integration (both reactors);
  - content;
  - persistence;
  - deployment;
  - public API;
  - release archive.

  A release job publishes only when every required check passed. The deployment system records each commit's CI state; automatic deployments only promote commits whose CI passed (`deployment.ci`).
- **Independent review fixes** (found by a review of this release before it shipped):
  - a supervised deployment becomes `healthy` only after the supervisor confirms it (new `confirming` state); the supervisor records last known good and commits the content;
  - a crash during verification is handled as a failure at the next start (content, pins and link put back before packs load), never verified again as if nothing happened;
  - a failed live content update always puts the link back, whatever the rollback policy;
  - content commits are crash-safe (`committing`), and a revert with missing rollback material is a failure, not a partial success;
  - a new deployment never reverts another deployment's held content transaction;
  - the heartbeat starts at boot (also with deployment disabled), so slow boots are not killed as hangs; a restart-pending release is not watched before it boots;
  - an orphaned migration step is stopped before a migration resumes;
  - offline tools never migrate managed data outside the supervisor's step;
  - snapshots take a dedicated commit lock, so reads never wait during a capture;
  - a validation also stops counting when pack files change; failed preparations remove their staged files; `deployment.notify_url` is treated as a secret.
- **Ruby 3.1 and systemd:** Ruby 3.1 can load the engine again (one 3.2-only syntax in `studio/endpoints/resources.rb`, present since 1.0.0, replaced). A systemd unit for the supervisor (`contrib/yamimud-supervisor.service`).

**Results (reliability update):** 2,064 runs on each reactor. select: 0 failures. epoll: one run had a single failure in the GC-sensitive latency test (`test_many_concurrent_players_keep_latency_low`, p99 loop CPU 52 ms against 50 ms; it fails intermittently on this 2-CPU host, also seen standalone, limit unchanged); the next run had 0 failures. 37 of 38 mutation checks caught. Details: [docs/reports/1.0.1-deployment-reliability.md](docs/reports/1.0.1-deployment-reliability.md).

### Deployment hardening

A hardening pass on the GitHub-integrated deployment, copyover, validation and recovery systems, after a source review of 1.0.0 (commit c73c058) found ten issues. No gameplay changes. The `update` commands, `/api/deployment/*` routes, settings and data format are kept; long-running commands now answer at once and report when they finish. The full behaviour, and what it still can't do, is in [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md).

1. **Landlock (critical).** The server no longer moves `current` itself while sandboxed. Under Landlock it can write only `deployment/engine/`.
   - Activation is a request carried out by the external supervisor (`bin/yamimud-supervisor`, rewritten). The supervisor checks the request against the validated digest, the data schema and the server's pid.
   - Without a supervisor, a sandboxed server refuses to deploy; Landlock is never turned off.
   - Two 1.0.0 bugs under Landlock are also fixed: the server couldn't open `data.maintenance.lock`, and `backups check` used `/tmp`.
2. **Supervisor uptime (critical).** Every activation starts its own verification window.
   - The server's heartbeat names its boot, release and deployment, so a copyover into a new release is seen even with the same pid.
   - A crash right after a copyover is caught whatever the process's earlier uptime.
   - The supervisor's state (failures, the deployment being verified, any intervention) is in `deployment/supervisor/state.json` and survives its restarts.
3. **Rollback (critical).**
   - Automatic rollback happens only under `auto_on_crash` and only to a release whose schema matches the production data's. An unknown schema is refused.
   - Otherwise, or after `max_attempts` failures in a row, the supervisor stops (exit 3) and records that an administrator must intervene, naming the pre-deployment backup.
   - Nothing downgrades data or restores a backup automatically. `--confirm-data-loss` no longer overrides this.
4. **Blocking work (high).** GitHub queries, downloads, extraction, hashing and candidate tests run in background worker processes (`bin/yamimud-deploy-worker`), reported through the engine's completion queue.
   - Progress is in `update ops` and the Studio.
   - Operations can be cancelled and time out; the whole process group is killed, the candidate's children included.
   - Workers hold no world. Activation happens on the loop, at a controlled boundary.
5. **Transactional activation (high).**
   - A pointer record names the previous release, the candidate and the state before the link moves.
   - The journal keeps the config references, content pins, backup, progress, copyover status and health.
   - A failure before the new release is confirmed restores the link, pins and pack files.
   - An interruption at any stage (including a kill) is undone or finished at the next start.
   - Moving the link is never success.
6. **Validation (high).** Validation now checks:
   - the Ruby requirement;
   - Gemfile/Gemfile.lock gems;
   - the candidate's own `--check-config`;
   - a strict content check of production packs overlaid with the candidate's;
   - `--fsck` and `--boot-check` on a **copy** of the production data;
   - the schema and migration path;
   - copyover format, permissions, disk space (statvfs) and stable production paths;
   - the candidate's tests.

   Missing tests, zero runs and skips fail, unless an exception is recorded, bound to the digest. Candidates run with a scrubbed environment (no credentials), port 0, a timeout, and a nested Landlock jail that can write only their scratch copy.
7. **Startup health (high).** Eleven checks: identity, start, world, packs, persistence, schema, listeners, loop lag, restored sessions, services and fatal errors. They run every second through the window.
   - Last known good is recorded only after the whole window has passed, from what actually runs.
   - States: activating, activated, copyover, verifying, healthy, failed, rolled_back (and maintenance).
8. **Migrations (high).** A migration never hot-boots. It needs `--approve-migration` and the supervisor.
   - The server announces the downtime, refuses new connections, saves everything, makes and verifies a backup, then stops.
   - The supervisor migrates with the candidate's `bin/yamimud --migrate` (then fsck) before starting it.
   - Unsupported migration paths are refused, and approval never overrides a failed check.
9. **Archives (high).** Downloads stream with limits, and tags resolve to commit SHAs first; only that commit's archive is accepted.
   - Extraction enforces size, per-file size, count, depth, path and time limits while reading. It refuses traversal, links, duplicates and special files, and cleans up on failure.
   - A tree digest binds validation, approval and activation.
   - Promoted releases are read-only and never overwritten with other content.
10. **Content updates (high).** A live content update is one transaction across all its packs (`Content::Transaction`).
    - It refuses removed configured packs, pin changes without `--approve-content-pins`, and Studio drafts in changed areas.
    - Packs reload in order; any failure puts every pack back (files, pins, reloaded packs).
    - Where atomicity can't be guaranteed, it falls back to a copyover or restart.
11. **Also:**
    - A baseline release is registered before the first update.
    - Shared paths must lie outside releases.
    - Approval (`--approve DIGEST`, Studio Apply, and `schedule`) is bound to the exact tree.
    - The deployment lock is handed across the copyover exec.
    - Failed-attempt counters persist (`update reset-attempts`).
    - Automatic deploys respect the maintenance window.
    - Credentials reach only the fetch worker, on stdin.
    - Retention never deletes the current, running, last-known-good or baseline release.
    - Every new route and command needs `admin` (classified in the permission audit).
    - New launcher options: `--check-config`, `--boot-check`, `--migrate`. New supervisor options: `--status`, `--clear-intervention`.
    - Studio's deployment view: operations with progress and cancel, test exceptions, digest-bound Apply, pin approval, health and attempts. In-game help: `help deployment`.

**Tests (hardening):** 44 deployment tests, in eight new files and two rewritten ones. They include real supervisor and server processes:
- a deploy with Landlock on;
- a crash after a copyover on a long-running server;
- migration maintenance;
- the Studio's view in the Node harness.

Each guard was checked by removing it and seeing a test fail (24 mutations).

**Results (hardening, before the reliability update):** the full suite ran 2,025 tests on both reactors (epoll and IO.select), with 0 failures, errors or skips; the Landlock tests ran on a Landlock ABI 7 kernel.

The first run found one failure that was already in 1.0.0: `test_notes_hardening.rb`'s copyover-save test built an engine with no restart command, so the copyover was refused before the save it meant to test. The test now gives the engine one.

**Known limitations (1.0.1):** see the release report and [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md#known-limitations). (The hardening's "GitHub JSON is size-checked after reading" was fixed by the reliability update.)

## 1.0.0 — Stable release

The end of the road from 0.26.2: the systems tested together and as an attacker would (0.27), measured and fixed under load (0.28), made dependable to upgrade, back up and extend (0.29), and now frozen. Report: [docs/reports/1.0.0-stable.md](docs/reports/1.0.0-stable.md).

- **What 1.x keeps stable** ([docs/STABILITY.md](docs/STABILITY.md)), recorded in `test/fixtures/api.json` and read from the code by `YamiMUD::APISurface`:
  - the pack DSL (384 methods);
  - the script API (58) and the documented methods of `api.rpg` and the others (15);
  - the events packs subscribe to (278) and the GMCP packages clients read (47);
  - the settings (197), launcher options (11) and commands with their aliases (273);
  - data schema 10.

  `test/unit/test_public_api.rb` fails if anything recorded disappears or is renamed, or if anything new isn't recorded (`bin/gen-api-manifest`, `rake api:manifest`).
- **Deprecations are visible.** A deprecated setting still works and logs what replaces it (`Config::DEPRECATED`). The one so far is `security.first_account_owner`, now `dev_first_account_owner`.
- **The content guard kept Kernel's methods private.** Since 0.4 its restrictions were redefined with `define_method`, which made `system`, `spawn`, `fork`, `exec`, `abort`, `open` and the others public on every object. They are private again, as Ruby's own are, and still refused inside content. Found because the public-surface test lost `ScriptAPI#spawn` from its list in the full suite, once an earlier test had installed the guard.
- **Ready for Minitest 6.** The suite printed one Minitest 6 deprecation (`assert_equal` with a `nil` expected value); it is fixed. The test helper now fails such an assertion, as Minitest 6 will, and no other test reaches one.
- **Measured once more**, with every pack and 1,000 busy players on the 2-CPU host: 35% CPU, round trip p50 3.1 ms, p99 33 ms, no connections lost (0.28.0: 43%, 4.0 ms, 43 ms; within run-to-run variation).

### Fixed before the public release

Each fix has a regression test in `test/unit/test_release_fixes.rb`. Each test was checked by removing its fix and seeing it fail.

1. **Effect administration.** `effects staff` used its own ownership checks, which let a builder change items bound to a player that were lying on the ground. It now uses the shared staff rules (`StaffAccess`, `YamiMUD::Ownership`), like every other builder command: a player's companions, vehicles, bound items (anywhere), corpse and what those hold take `admin`. A builder may still change themselves and what they carry. Players' own changes ask one central question (`Ownership.owned_by?`), so another player's companion is never yours, whatever its props say.
2. **Vehicle spawning.** `vehicleadmin spawn` checked only the destination room. It now needs builder rights over the prototype's own area too, as `spawn` does, and refuses prototypes that aren't vehicles or mounts.
3. **Safe restores.** `--restore` copies the backup to a staging directory and checks it there; any error leaves everything unchanged. Only then are the directories swapped. A failure during the swap is rolled back. A restore killed part-way is finished or undone, from a journal, by the next `--restore` and by the next server start, before anything opens or creates the data directory. The data check now reports a document that isn't a JSON object as an error rather than crashing on it. `test_storage.rb`'s restore test used a bare `1` as a player file; it now uses a player object.
4. **Prompt perception.** `%{target}` now follows combat's perception rules (sight, distance, darkness, concealment, a vehicle's sensors): a name and condition only at full view, a shape when glimpsed, "someone" out of sight. Before, it named any opponent and gave their condition.
5. **Prompt conditions.** `%{target}` and `%{companion}` use the combat system's vital resource for each creature, mount, vehicle or mech (`combat.vital` or a pack's extension), not the first prompt resource.
6. **Help permissions.** A topic, a pack's or a Studio record can no longer lower an entry's permission: the stricter one stands, so a topic named after an admin command stays admin-only. The Studio's help index, categories and previews now show only what the signed-in role may read.

### Release hardening

Each fix has regression tests in `test/unit/test_release_hardening.rb` (and, for the offline tools, `test/integration/test_backups.rb`). Each test was checked by removing its fix and seeing it fail.

1. **Maintenance lock.** `data.maintenance.lock`, beside the data directory and outside the part a restore replaces. It is held by a restore from its first check to the swap, by the recovery of an interrupted restore, and by a server's start until the server holds its own data lock. Two restores can no longer run at once, and a server can't open or create the data directory while a restore changes it. A restore refuses while a server is running, checked under the same lock. The lock is re-entrant within one process and released when the process ends.
2. **Validation.**
   - The data check reports as an error any `null`, list, string or number where a player, account, area, world-state or `meta.json` document must be an object, and any area room that isn't an object. Before, `null` documents were silently skipped as if missing. A missing `meta.json` is still allowed.
   - Recovery trusts a restore journal only if it is exactly what a restore writes, with its paths this data directory's own siblings. Otherwise recovery and the server's start stop and touch nothing.
3. **Help records in the Studio.** The general record routes (`/api/records`, `/api/record`, create, set, delete) apply the effective help permissions to `help_topic` records, like the Presentation tab: a builder can't list, read or change a record for an admin command or an admin topic, whatever the record itself says.
4. **Offline tools.** `--fsck`, `--fsck --repair`, `--create-owner` and `--set-role` hold the maintenance lock until they exit. They are refused while a restore or a server's start holds it, and they finish or undo an interrupted restore before reading anything. Before, they took only the data directory's own lock, which a restore replaces.
5. **In-game record commands.** `reclist` and `recedit` (show, set, create, delete) apply the same help-record rule as the Studio, from one shared check (`Presentation::Help.record_readable?`). A builder can't list, read, change or delete a restricted help record in an area they build, nor create one for an admin command.

### Skills: hardening

Regression tests are in `test/unit/test_skills.rb` (5 new tests and new checks). Each fix was checked by removing it and seeing a test fail (14 removals).

1. **Lent skill made techniques permanent.** Automatically unlocked techniques were recorded as learned as soon as lent access (equipment, a transformation, a grant) met their thresholds, and stayed learned when the loan ended. Learning a technique, automatically or from a trainer, book or quest, is now judged on learned skills' natural values only. A technique opened only by lent skill is *lent*: usable while the loan lasts, never recorded, gone with it. Trainers, books and `learn` refuse to teach it from lent skill.
2. **Practising a lent skill taught it.** A skill begun by use (`auto`) was learned by practising it while it was only lent, whatever the temporary-progress policy said. Lent use now always follows the policy (`none` by default).
3. **Techniques without gameplay.** Most example techniques had no combat action to run. Every one now has one, and techniques gain `effects` (restore a resource, a timed modifier that refreshes rather than stacks, a combat state; to the user, the target or their allies), applied when the action completes, with practice when they did something (`on: :technique`). Restorative Pulse heals, the stances protect, the fire and lightning combinations deal their element, scaled by the skills. A technique naming no combat action is reported at start-up and in the Studio. The actions are in a new companion pack, `skill_combat` (after `combat`), so the skills pack alone never switches combat on. *Firebolt* in the skills pack is now *Flame Bolt*, its own action, so the combat pack's Firebolt is untouched. Saves from before this fix are not changed.
4. **Equipment for every technique.** A technique's `equipment` condition was checked only for equipment-mode techniques, so a trainer-taught Shield Bash could be used without a shield. It is now checked whenever a technique is used, in any mode, learned or lent (learning still needs no equipment), and shown as missing in `techniques`. 

### Skills

A classless skill framework on the statistics library ([docs/SKILLS.md](docs/SKILLS.md)). A skill is a statistic of scope `skill`, so its value, ranks, progression, modifiers, transactions, operation ids, events and saving are the library's own. There is no second registry, progression system or set of modifiers, and the eight statistics are never raised by a skill.

- **Definitions.** `skill_category`, `rpg_skill` (and `configure_`/`remove_`), `skill_technique`, `skill_trainer` and `skill_policy`, or the same as Studio records. Each skill can set:
  - a parent and prerequisites (several, at levels);
  - statistic minimums and statistics that scale its experience;
  - which acquisition methods it allows, and whether it is begun by use;
  - a cap, a multiplier, milestones and mastery;
  - unlocks, passives, practice rules, quest and achievement grants;
  - specialization, an exclusive group, a share for its parent, a temporary-progress policy, and instructor terms.

  Missing references, circular dependencies (`skills: circular dependency a -> b -> a`) and unknown rank names are refused. Strict content stops; otherwise the broken skills and what depends on them are left out. A parent's progress never gives its branches anything. The generic `skill`/`ability` content kinds are unchanged.
- **Techniques.** Abilities, spells, stances and techniques are opened at thresholds (values or rank names). They are learned at once, from a trainer, a book, a quest, by a script, or used only while their equipment condition holds. Opening a technique is distinct from learning it. Combinations need several skills (AND), alternative paths (OR), statistics, conditions or equipment. Combat actions run as before: an action that a technique names needs that technique, for players only. Other actions are unaffected.
- **Passives.** Modifiers at thresholds (category `skill`, source `skill:<id>`), applied as the difference from what is there, so they are never doubled. Data effects for systems and packs read through `skill_effects`.
- **Practice.** Practice is drawn from existing events: hits by weapon class, defences, crafting, extraction, gathering, treating injuries, travel, and a pack's own events. Anti-exploit limits:
  - no practice against oneself, an ally, one's own characters or a target marked `no_practice`;
  - duplicate events give nothing;
  - a cooldown per skill;
  - less for repetition;
  - a saved daily cap;
  - nothing while an award is being made.
- **Temporary access.** Access can be lent by worn equipment (`skills` item field), set bonuses, ascension tiers, transformations (`skills`), packs' `skill_source` hooks, and timed or permanent grants. Each source is tracked on its own. The highest source counts (or the sum, if the policy says so). When a source ends, only its access goes; learned skills are never touched. Lent access gives no lasting progress unless the policy says `accumulate` or `learn`.
- **Trainers, books, instructors.** Trainers belong to NPC prototypes. Each teaches certain skills and techniques, up to a limit, for fees (formulas) and materials, to those who meet statistic, faction, quest or achievement requirements. Fees and materials are paid in one economy unit, so a refusal changes nothing. Items can be books or scrolls (`teaches_skill`) or training equipment (`training`). Players can teach others what they know well.
- **Integration.** New conditions everywhere conditions are used: `skill`, `knows` and `wielding`. Dialogue conditions `skill:<id>>=<n>` and `knows:<technique>`. Quests and achievements grant skills, and quest-mode techniques are learned when their quest is completed. Pilots' skills never change a vehicle's statistics.
- **Commands.** `skills [<category>]`, `skill <name> | tree | progress | requirements`, `abilities`, `techniques`, `spells`, `train`, `learn`, `practice`, `masteries` and `teach`. Names are set in `rpg.skill_commands`. The skill card is a presentation card: rank, progress, proficiency bar, sources, techniques by state, specializations and passives.
- **Events, GMCP.** Ten events: `skill_learned`, `skill_experience_gained`, `skill_rank_advanced`, `skill_mastery_achieved`, `technique_unlocked`, `technique_learned`, `skill_access_granted`, `skill_access_removed`, `specialization_learned` and `training_completed`. A new package, `Char.Skills`, is sent to the player's own client only when it changes. `Char.Stats` and the `stats` sheet stay as they were: skills and their categories are left out of them.
- **Persistence.** Learned skills and techniques, progression, the day's practice and grants are saved with the statistics (`sk`). Access derived from equipment, sets, ascension, transformations and packs is worked out again at login and on every change, never saved. A skill removed by a content update keeps what was learned of it. There is no schema change.
- **Studio.** A Skills workspace: the tree, techniques, trainers, and a skill's progression preview (thresholds, experience at given statistics, and what opens at each rank). Definitions are records in the geography draft, checked (cycles included) and published by admins. `GET /api/skills/defs` and `POST /api/skills/preview` are classified in the permission audit.
- **Content.** A new optional pack, `skills`, with:
  - Novice to Master ranks;
  - eight categories and about 140 skills;
  - the Weapon Mastery, Elemental Magic and Unarmed Combat hierarchies, with specializations;
  - Swordsmanship's techniques rank by rank, and the listed combinations;
  - practice rules;
  - five trainers and the Training Grounds area (a post, books, a scroll, a quest and a dialogue).
- **Tests.** `test/unit/test_skills.rb` (23 tests, 28 with the hardening) and `test/integration/test_skills_studio.rb` (3). Each guard was checked by removing it and seeing a test fail: 46 removals. Four of them removed two layers together. In one, the fee was also moved after the learning: with the restore kept, the test passes; without it, the test fails.

### Equipment ascension: hardening

Regression and restart tests are in `test/unit/test_ascension_hardening.rb` (9 tests). Each fix was checked by removing it and seeing a test fail (23 removals, four of them removing two layers together).

1. **Stacks.** Splitting a stack copied an ascended or specialized item's state, records included, so one payment could give two items its benefits and refunds. Items with ascension state now never stack, split or merge. Ascending or specializing a stack splits one unit off first. A stack saved with ascension state is refused rather than split. Goods refunded inside a unit used to join an existing stack at once, and a failed unit could not take them back out. They now join only after the unit succeeds.
2. **Operation ids.** Ids were checked only by the ascension wrappers and kept only with the item (the last 32). So a repeat that named the stack an ascended unit was split from, a transformed item, or an id trimmed from the item's history ran again. `advance`, the shared entry point, now checks them too, against a journal saved with the snapshot that never forgets an id. A failed attempt counts as carried out; a failed unit does not.
3. **Refunds.** Previews rounded the sum of payments, but refunds rounded each payment, so two half-ingots previewed as one and gave none. One plan, added up and rounded once, is now both the preview and the refund, for reversion, removal and replacement. It includes a removed specialization's refund, returned attachments, resources the owner has no room for and goods whose prototype is gone (listed as lost). Money goes out under one ledger operation per refund.
4. **Specializations and confirmations.** A specialization was checked against its item only when applied. It is now checked on every view: after a transformation, a prototype or category change, or new definitions, one that no longer suits is dormant. With the gear policy (or the specialization's own) `incompatible: remove`, it comes off when the item is next equipped, transformed or worked on, refunded and announced. Confirmations were keyed only by the item's level or specializations. They are now bound to a fingerprint of the operation, the item's state, the definitions' version, the service and provider, the replacement, the costs and the refunds. Any difference drops the confirmation and asks for a new look. Confirming uses the provider that was shown.

### Equipment ascension

Equipment can ascend through tiers a game names and prices, take specializations, and be reverted, all built on equipment advancement: an ascension track is an advancement track, and ascending is an advancement, in the same economy unit. See [docs/ASCENSION.md](docs/ASCENSION.md).

- **Tiers.** `ascension_track` (or an `ascension` field on any `enhancement`) names tiers and gives each its own materials, money, resources and requirements: statistics and proficiencies, quests, faction standing, achievements (a new gear condition), services and stations, and the item's quality, rarity, equipment rank and other tracks' levels. Tiers give modifiers, base damage, protection and durability (attribute scaling), properties, effects, unlocks, sockets, enhancement capacity and looks, per category (`variants`) and per prototype (the item field `ascension`). The advancement pack's Ascension track is an ascension track with default names.
- **Capacities.** Attributes, specializations, enchantments, attachments, effects and abilities, each optional. They are enforced where things are added (attaching, specializing, starting another track) and by the item view: what is over a capacity is dormant and gives nothing. Kept apart from the 0.13 enhancement capacity.
- **Specializations.** A new definition kind: compatibility by category, tags, properties, track and tier; groups and conflicts; ranks; costs; services; removal and replacement with their own fees and refunds; hooks.
- **Sets, resonance, ranks.** Item sets reward ascended pieces (counts, minimum tiers, tier points, matching specializations, the complete set; cumulative or replace). Resonance points and rank factors count tiers and specializations; when they do, ascension tracks are left out of `per_level` and `per_tier`, so a tier is never counted twice.
- **Appearance.** Tiers, specializations, set thresholds and resonance thresholds name appearance effects. They are text only and follow every visibility rule.
- **Reversion.** One tier at a time, or all the way to the highest irreversible tier. The refund is a share of what the item's own record says was paid, rounded down. A fee is charged first. What no longer fits is kept dormant or removed (attachments come back whole). The preview is worked out on a copy and done exactly as shown.
- **Commands.** `ascension`, `ascend`, `specializations`, `specialize`, `revert` (names in `gear.ascension_commands`). Each shows what it will do and needs `confirm`; a confirmation is used once. NPCs, dialogue (the example `master_ascends` action) and services use the same operations.
- **Integrity.** Every operation takes an operation id, and a repeated one changes nothing. Refunds are removed from the record as they are paid and issued under their own ledger operations, so nothing is paid twice. Everything survives restarts, hot reboots, containers, vaults, transfers, repair and transformation. Items saved before keep working; malformed parts are dropped on load. No schema change.
- **Presentation, GMCP, events.** Item cards, `equipment`, `compare` and `sets` show tiers, capacities, specializations, dormant parts and looks. `Char.Equipment` gains `ascension` on worn items and sets (added keys only). Seven events: `ascension_completed`, `ascension_failed`, `specialization_applied`, `specialization_removed`, `equipment_reverted`, `ascension_set_threshold_reached`, `ascension_resonance_threshold_reached`.
- **Studio.** The Equipment workspace gains an Ascension view: tracks and specializations edited as draft records (validation, review, publishing, rollback, audit), and a preview of an item from tier to tier with costs, requirements, capacities, bonuses, suitable specializations and the reversion refund (`POST /api/gear/preview/ascension`, open to builders, classified in the permission audit).
- **Content.** A new example pack, `ascension`: tiers for the advancement pack's track, an Awakening track for the Shadowstalker garb with ascended set bonuses, nine specializations, an Ascendance resonance and looks.
- **Tests.** `test/unit/test_ascension.rb` (20 tests) and `test/integration/test_ascension_studio.rb` (2). Each guard was checked by removing it and seeing a test fail: 32 removals, two of them pairs of layers removed together.

### Achievements: earner history and away characters

Regression and restart tests are in `test/integration/test_achievements_integrity.rb` (3 more tests). Each fix was checked by removing it and seeing a test fail (5 removals).

- **Earner history from older saves.** A repeatable account achievement saved before earners were kept lost its previous earner the next time it was earned: the history started with the new earner alone. So an eligible character's earning stopped counting when a test character earned it again. The history now begins with the earner on file (`who`), at start and when the entry is next earned.
- **Characters who are away.** An account-wide award or revocation refreshed only the character online, so an alternate who was away kept their old standing on character achievement boards until they logged in. Every character of the account, and the account, now update at once.

### Achievements: final integrity pass

Each fix has regression and restart tests in `test/integration/test_achievements_integrity.rb` (5 more tests). Each fix was checked by removing it and seeing a test fail (14 removals).

1. **Currency operation ids.** A reward naming both `default` and a currency that `default` resolves to (`{ default: 6, crowns: 9 }` where crowns is the default) paid both under one ledger operation, so the second was taken for paid. The `default` part now uses `<base>:default:<currency>` when that currency is also named, and keeps the old id otherwise. Each part's operation is fixed when it is owed (`lop`). Promised amounts, tranches, idempotency and the ledger ids of earlier payments are unchanged.
2. **Seasonal saves.** Entries saved before seasons were kept apart had their cooldown and baseline only on the entry, and the first approval of another season's review wrote per-season records that hid them. Their count, baselines and last time are now moved into the season they were last earned in, at start and before any change.
3. **Achievement boards and eligibility.**
   - A character's achievement board counted their account's achievements whoever earned them, so one earned only by a test or staff character raised its eligible alternates.
   - Entries now remember every character who earned them (`ew`). On character and account boards alike, an account's achievement counts only while one of those earners is eligible; one eligible earning keeps a repeatable one counted when an excluded character earns it again.
   - A change of eligibility updates every character of the account at once.

### Achievements integrity

Each fix has regression and restart tests in `test/integration/test_achievements_integrity.rb` (11 tests). Each fix was checked by removing it and seeing a test fail: 23 single removals, plus three pairs of layers that guard the same thing, removed together.

1. **An account's rewards.** Settlement records lived only with the recipient. So when an account's achievement was revoked and another character of the account earned it again, every non-title part was issued a second time. The holder now keeps every operation it issued and who received it (`settled`); nothing is issued twice, and records stay with their first recipient. At start, the index is made from records on file, and achievements paid before settlement records existed are marked issued for each time they were paid (all parts but titles).
2. **Money.**
   - An issue capped by the economy's limits paid part of the reward and was marked settled. Money is now issued in tranches within the limits, each with its own operation id (the first keeps the old one). The record keeps the amount issued and stays owed until all of it is paid; waiting on the limits doesn't count toward giving up.
   - A tranche the ledger already knows counts for what it recorded.
   - A `default` currency is settled when the reward is owed: where the character was, or the world's default. Before, it was resolved at each delivery (and, through the room, always to the world's default).
3. **Revocation and titles.**
   - Revocation looked only at the character named and their account, so an alternate's or an away character's titles stayed. It now finds every recipient in the holder's index and takes nonpermanent titles from each of them, and from the account.
   - Title rewards still owed are cancelled.
   - Permanent titles and other rewards already given stay as before.
4. **Seasons.**
   - Approving a review from an earlier season overwrote the current season's repeat baseline and the time its cooldown ran from. Baselines (`sb`) and last times (`sl`) are now kept per season, and an earlier season's approval changes only its own count.
   - Denials are kept with the holder: an account's achievement denied once is denied for all its characters (per season for a seasonal one).
5. **Leaderboards.**
   - An account's or faction's total for an `aggregate: :last` record took whichever character came last in the list. Values now carry the time they changed, and `last` is the most recent across characters, regions and periods, also when totals are rebuilt and after a restart.
   - Account achievement boards no longer count the account's own achievements earned by staff or test characters.
   - Wealth boards rank everyone in the world's default currency.

**Compatibility:** saves load as before. New fields (`settled`, `issued`, `tranche`, `cur`, `sb`, `sl`, cell times) are added as things change, or at start; old values without times count as the oldest. New: `Ledger#op_transaction`, and the audit event `reward_waiting`.

### Achievements hardening

Each fix has regression tests in `test/integration/test_achievements_hardening.rb` (19 tests), plus one rule in `test/unit/test_achievements_rules.rb`. Each fix was checked by removing it and seeing a test fail: 66 single removals, plus two pairs of layers that guard the same thing, removed together.

1. **Reward settlement.**
   - A reward part that failed was audited and then marked paid for good. Each part is now a persistent settlement record with its own operation id (`ach:<achievement>:<holder>:<n>:<part>`): pending until given, done once given, and never given twice.
   - A failed part stays owed, with its error and number of tries. It is retried at login and on the tick (the delay doubles from `retry_delay`). After `reward_retries` tries it waits for staff (`achadmin retry`, or Retry in the Studio). Every failure is audited, and validation lists who is owed.
   - Items are counted one at a time, so a stack that fails half way delivers the rest later, never twice.
   - Done records survive restarts, revocations and re-awards: re-earning gives back the titles a revocation took, and nothing else.
   - An account's achievement used to pay whichever of its characters logged in first. Rewards now go to the character who earned it.
   - Older saves become records at the earner's next login, and money keeps its old operation id.
2. **Repeatable and seasonal achievements.**
   - Repeat baselines were one lifetime value per record. They are now kept by record, region and period.
   - A repeat needs a record criterion met again, so a condition or statistic that held all along no longer earns it after each cooldown. A repeatable achievement without a record criterion is a definition problem.
   - Nothing a reward moves counts toward a record: an achievement's money is not money earned, and records made from a reward hook count nothing. An achievement can no longer pay for its own next time.
   - Seasonal limits count per season (`ss`).
   - A review remembers the season it was met in; approved later, it counts for that season. Each season may raise its own review, and a denial lasts its season.
3. **Ranking eligibility.**
   - Staff and test characters' records reached the public boards through their account's and factions' totals, and faction headcounts counted them. Accounts and factions now keep, apart from everything on record, a ranked total of what eligible characters did; factions also keep who contributed what.
   - A change of role, an exclusion flag or a legacy rebuilds the totals and moves the boards at once.
   - Existing saves are converted at start: an account's total is made from its characters, and a faction's earlier total becomes its own.
4. **Leaderboard privacy.**
   - Account boards showed account logins. An account is now shown as "Kael's household" (policy `account_label`), after an eligible, public character, or not at all.
   - Private characters no longer appear in past periods' standings, season standings (hall, history, `ranking_season_ended`), or, while they hide, the hall entries that came from boards.
   - Staff-only boards and boards with fewer than `min_participants` publish nothing.
   - A secret achievement is never announced beyond its earner, and a private character's achievements are announced to the room at most.
5. **Title expiry.**
   - Temporary titles ran out only when their holder was online, so an exclusive reservation could outlive its title. An expiry index (rebuilt at start) now runs them out on the tick, online or not, and releases exclusive titles, closing their hall entries.
   - Revoked and expired titles come off every character wearing them, including an account's offline characters; effects come off at once or at login.
   - Passed-on and re-granted titles keep the right time.

**Compatibility:** no API was removed. New: `achadmin retry`, the Studio's "retry" action, policy `reward_retries`, `retry_delay` and `account_label`, and the `op` field of `achievement_rewarded`. `pay_rewards!`/`pay_once` are replaced by the settlement methods (`schedule_rewards!`, `deliver_owed!`, `settle!`, `retry_owed!`). Saves load as before and are converted where noted.

### Achievements, titles, records and leaderboards

A new optional system, `engine.achievements` ([docs/ACHIEVEMENTS.md](docs/ACHIEVEMENTS.md)): pure Ruby, classless, genre-independent, dormant without definitions. Nothing existing changed its behaviour, save format or API.

- **Records.** Numbers kept from the engine's own events for a character, their account and (where asked) their factions: for all time, this week, this month, this season, and by region.
  - 32 built-in sources (victories, damage, distance, places found, quests, crafting, gathering, money, property, territory, construction, war, companions, conversation, world events).
  - A pack tracks any event with `track:`, or with a `record_source` hook.
  - Each source leaves out what would be farming: one's own characters and companions, the same victim or event again within a window, money passed between players, talk in an empty room. A record may add a cooldown and an hourly cap.
- **Achievements.** Incremental, hidden, secret, repeatable, unique, world-first, account-wide, seasonal, staff-given and staff-reviewed.
  - Criteria: records (by period and region), statistics (natural or effective), other achievements, points, the engine's conditions, titles, faction ranks, pack hooks.
  - Rewards: titles, currency, items, reputation, statistics, recipes, companions, flags, unlocks, cosmetics, pack hooks. All optional, and paid exactly once: a paid count, one-time operation ids, and earning and paying as one unit that is undone as a whole.
- **Titles.** Prefix, suffix and standalone ("Sir Kael", "Kael the Shadow King", "Kael, Conqueror of the North"), with a kind (office, honour, profession, reputation, strength, feat, event), rarity and visibility.
  - Temporary, exclusive, transferable, permanent, automatic, lapsing, account-wide and staff-only titles.
  - No title changes a statistic unless its definition lists effects; those apply only while it is worn.
- **Leaderboards.** Records, natural statistics, effective statistics (separate boards), achievements, wealth, equipment, companions, holdings, factions, pack hooks; for characters, accounts and factions; lifetime, weekly, monthly, seasonal and regional.
  - Ties (shared or earliest), minimums, minimum participation, privacy, and staff and test characters left out.
  - A request reads a sorted cache a page at a time; nothing scans the characters.
- **Seasons** with dates or started by staff; **the hall of fame** (world-firsts, unique feats, records held and once held, season standings, legacies, staff's entries).
- **Commands** (names and aliases are configuration): `achievements`, `achievement`, `titles`, `title`, `records`, `leaderboards`, `leaderboard`, `halloffame`, and `achadmin` for staff.
- **Studio:** an Achievements & Rankings workspace (definitions, standings, seasons, approval and revocation, players, the hall, validation, the audit).
- **Integration:** pack DSL (8 kinds, 4 hooks), `api.achievements`, 15 events, 5 GMCP packages, a help topic, titles in `who`, in rooms and when a character is looked at (never for someone the viewer doesn't know by name), and the example pack `achievements` with the Hall of Laurels.
- **One addition to the economy:** the event `economy_money_moved` (from, to, currency, amount, type, source) after every `pay` and `issue` that succeeds. A transaction's legs don't say who was paid when coins change hands.
- **Measured** (`bin/bench-achievements`, 10,000 characters on record, 200 online): a damage event 0.07 ms, a victory with three boards 0.2 ms, a leaderboard page 0.01 ms, a tick 3.6 ms.
- **Tests:** 50 in seven files (definitions, records, achievements, titles, rankings, security, the Studio, performance). Each rule was checked by removing it and seeing a test fail (134 removals; where two layers guard the same thing, both together).

### Construction final hardening

Each fix has regression tests in `test/integration/test_construction_final_hardening.rb` (10 tests). Each fix was checked by removing it and seeing a test fail (19 removals).

1. **Upgrades and rebuilding.** Planning, starting and completing an upgrade or a rebuilding asked only for the structure's `build`. A builder whose territorial permit had been withdrawn, or whose territory had since closed to building, could still upgrade and rebuild what stood there. All three now ask the world's prohibition and the territory's construction policy again (through the property's `remodel`, for a structure on one). A refused completion keeps everything held and goes through once the permit is back.
2. **World restrictions.**
   - A barrier or a link between two rooms of one property (or a barrier inside one structure) skipped every check at the far end, the world's prohibition included. The prohibition is now asked at both ends always; only the question of whose authority is needed is skipped inside one's own.
   - `buildadmin complete` set aside every check of the project against the world as it is now. It now sets aside the planner's authority only. A forced project waits while building is forbidden at its site or far end, while an upgrade's structure is in ruins or no longer what it was planned from, and while a rebuilding's structure stands again. The checks of its way, rooms and limits applied before and still do.
3. **Takeover.** `revalidate!` wrote the project's new owner, place, property and host before the last checks had run, so a takeover refused late left a project half moved to the new land. It now writes nothing: it returns what would change, and the caller applies it once everything has passed (at a takeover, at `build start`, at completion). A failed takeover leaves the project, who answers for it, its reservation, materials and escrow exactly as they were.
4. **Warfare.** `war fortify` raised the objective's maximum and the structure heard of it at the next tick; a `build reinforce` before then wrote the structure's older maximum over it, and the paid fortification was gone.
   - Warfare now publishes `war_objective_fortified` (war, objective, amount, max, durability, by), and the structure follows at once.
   - Whenever construction writes to the objective, it first adds whatever warfare changed since the two last agreed. Fortifications, reinforcements, repairs and damage on either side are all kept, in any order, even if the event is missed.

5. **A ruin's maximum.** When damage from outside a war (weather, decay, an attack on the structure itself) brought a military structure to ruin, its objective was told before the ruin's loss of quality lowered the maximum. The objective kept the old maximum, and the next warfare tick, a rebuilding or a restart gave it back to the structure. `damage!` in `structures.rb` now applies the ruin's quality and maximum first and tells the objective once.

No save format, command or script API changed. One event is new (`war_objective_fortified`); `revalidate!` now returns the changes instead of making them.

### Construction hardening

Each fix has regression tests in `test/integration/test_construction_hardening.rb` (22 tests). Each fix was checked by removing it and seeing a test fail (52 removals; where two layers guard the same thing, both together).

1. **Permissions.**
   - Putting a role back to its `default` permissions skipped every check that changing them made. A co-owner the owner had cut down could reset their own role and have everything back, or reset another role to permissions they didn't hold (including `demolish`, where a blueprint's defaults carry it). A reset now passes the same checks as a change.
   - Roles have rank. Only someone who stands above a role decides who holds it and what it may do. Before, anyone with `manage` could remove or demote a co-owner, or cut down what a higher role may do. The owner can no longer be given another role.
   - An invitation gives whatever guests may do there, so the inviter must hold all of it and stand above guests. Before, anyone with `manage` could invite a guest into permissions they lacked themselves.
   - A room kept for a role is opened or re-assigned only by someone who may enter it. Invitations are audited.
2. **Projects are checked again.**
   - Starting an upgrade or a rebuilding checked nothing; completing a project checked only the property and the direction. Now everything asked at planning is asked again at the start and at completion: property owners and permissions, the territory's policy and permits, faction and organisation authority, the host structure's permission, the blueprint's requirements, the zone as it is now, whose the land is and what it is, and whether an upgrade or a rebuilding is still possible.
   - A planner who is away is checked as saved, so their project still completes while they keep the right, and is held up when they lose it.
   - A project that fails is held up with its escrow untouched: nothing is used, nothing is made, and cancelling gives everything back. It is asked again once a minute rather than on every tick.
   - `build takeover` lets another manager answer for a project whose planner has left or lost the right, after passing every check themselves (new event `construction_taken_over`).
   - A co-owner couldn't start a project planned inside the owner's structure ("Build it for whom?"); fixed.
3. **Barriers and links.**
   - A barrier bars a way from both sides, but only its own side was checked. A player could wall off a neighbour's property, or a public way that takes no barriers. Both ends now need authority: the property's `remodel`, the structure's `build`, or a zone that takes barriers. Links are checked at both ends the same way, including a far end inside someone's structure.
   - The way back was assumed to be the opposite direction. If that exit led somewhere else, it was given the gate's door and barred. Now the way back counts only if it leads to the site, and a way later changed to lead elsewhere is no longer barred.
   - Where a barrier leads, and its way back, are checked again when it completes.
   - The example pack gains a zone for the Wild Verge, so the Palisade Line can be closed off from it.
4. **The world's prohibitions.** A blueprint with `ownership: { permit: false }` skipped a zone's or an area's `construction: false` rule when territories were active, and staff skipped the world's prohibitions altogether. The world's `no_construction` and `construction: false` now bind everyone, at every site and endpoint, at planning, starting, completion and claiming. The permit exemption and staff are excused the territory's policy only.
5. **Warfare.**
   - `war fortify` raised the objective's maximum without the structure knowing; the next change on the construction side overwrote it. The two now share one maximum: the structure follows `war fortify`, the objective follows `build reinforce`, and each limit is measured from the structure's design.
   - An upgrade, a reinforcement or a renaming unregistered the objective and registered it again, which dropped it from its war and lost its capture progress and cooldowns. It is now updated in place (`Warfare#update_structure!`).
   - A structure that fell outside a war left its objective in play at zero; one rebuilt left it disabled. A breached or captured objective that the warfare system raised to a quarter left the structure in ruins. These now agree, as does the fall in maximum when a ruin loses quality.
   - Reinforcement and fortification carry over an upgrade. After a restart, whichever side changed last is kept. A new owner holds the objective unless someone else took it.

### Player construction and base building

A modular construction system ([docs/CONSTRUCTION.md](docs/CONSTRUCTION.md)), built on the property, territory, economy, inventory, crafting, warfare and event systems. It is dormant without definitions and switched off with `construction.enabled: false`. Pure Ruby, genre-independent, content-pack driven; the save format is unchanged (new files under `construction/`).

1. **Definitions.** Categories, blueprints, zones, utilities, workers and a policy, declared by packs (`Construction::PackDSL`) and refined as records in the Studio. A blueprint sets its kind (building, expansion, fixture, barrier, link), stages with materials, money, work, time, tools and requirements, terrain and site conditions, rooms, capacity, durability, resistances, ownership rules, upgrade paths, upkeep and functions. New structure types need no engine code.
2. **Categories** are a game's own names (the example pack has residential, commercial, industrial, agricultural, defensive and infrastructure); none is built in.
3. **Rooms and exits.** Construction makes persistent rooms in the world, joined both ways: buildings, additional floors, underground levels, corridors, doors, gates and locks, fixtures, and ways between existing rooms (roads, bridges, tunnels). Owners name and describe their rooms (plain text; optionally approved by staff), give them functions and hang doors. Nothing may stand where something stands or is planned; a structure only removes what it made; taking one down is refused while it would cut others off.
4. **Land and property.** On a property, the property's `remodel` permission decides and what is built belongs to the property (jointly owned, leased or sold with it). On open land, zones say what may be built, for whom, and the territory's construction policy and permits apply. Factions, organisations, businesses and governments own structures; public works take anyone's help. Holding a territory gives no right to build in someone's property.
5. **Projects** are persistent and staged (planned, active, completed, cancelled), with an owner, authorized contributors, required and delivered materials, progress, the current stage, an estimated completion time, what was spent, the site and the status. Several players contribute materials, money and work to one project.
6. **Materials and labour.** Materials are the very units, held in the economy's escrow until their stage completes; money is held the same way. Work comes from players (with tools and requirements), hired NPC workers and contractors paid by the hour, and equipment left at the site. Projects complete instantly, by time or by work, as the blueprint says. A cancelled project gives back what its unfinished stage holds.
7. **Functional buildings.** Room flags and properties (a workshop is a crafting station, a market hall is business premises, a garage has `repair`), storage (the property's own on a property), healing, production from inputs, NPC personnel, research and named facility levels, a faction's headquarters, and a pack's own functions (`construction_function`).
8. **Durability.** Maximum by blueprint, quality and reinforcement; resistances by kind of damage; wear, weather and hazards; states (standing, damaged, ruined). Repair, reinforcement, renovation, rebuilding from ruins, and dismantling with materials recovered by condition. Players damage structures only through the warfare system.
9. **Warfare.** A faction's military structure is registered as a warfare objective (`register_structure!`): walls, gates, towers, depots, headquarters. Siege damage and repairs flow both ways; the warfare system's schedules, siege rules, safe rooms and offline protection stand. Conquest changes who holds the objective, never who owns the structure, unless the blueprint or the policy says so; a structure on a property is never touched.
   - The warfare system now counts structures registered at run time among a new war's objectives, and adds one raised in a war's zone to that war. Before, its registration hook existed but no war ever picked such an objective up.
10. **Access and security.** On open land: owners, co-owners, tenants, employees, faction members, party members, guests and the public, with seven permissions a structure can change per role; restricted rooms; locks, keys and new locks; a pack's own access mechanisms. Nobody gives what they don't hold.
11. **Upgrades** along content-defined paths change a structure in place: its rooms, contents and damage stay; capacity, durability, functions, upkeep and appearance follow the new blueprint.
12. **Utilities** (optional): named utilities that structures produce, consume and store, shared by one owner's structures in a network, with priorities. A world that declares none has none.
13. **Maintenance and abandonment.** Maintenance and tax, each period charged once; upkeep in materials from a structure's stock; neglect costs durability. Structures whose owners stay away are abandoned, then claimable, then (optionally) cleared; idle projects are cancelled.
14. **Commands.** `build` (blueprints, inspect, plan, start, contribute, work, hire, status, cancel, upgrade, repair, dismantle, permissions and more), `structures`, and `buildadmin` for staff. Names and aliases are configuration.
15. **The Studio.** A Construction workspace: structures, projects, a blueprint preview with the rooms and exits it would make, definitions through records and the geography draft, validation and the audit. Builders see only the areas they may build in; admin actions are audited. The map marks rooms players built, what stands at a site and what is being built.
16. **Persistence and security.** Projects, structures, rooms, exits, materials, progress, ownership and permissions survive restarts and hot reboots. Every change that moves money, items, rooms or ownership is one unit that fails whole. A project completes exactly once. Limits per character, owner, site, zone, structure, area and world. An audit of every significant change.
17. **Extensibility.** DSL definitions, five hook kinds (functions, requirements, labour, quality, access), the script API (`api.construction`), 29 events and three GMCP packages (`Construction.Here`, `Construction.Projects`, `Construction.Structures`).
18. **The example pack** (`content/construction`, original): Fallow Reach, with residential, commercial, industrial, defensive and infrastructure blueprints, six zones, three workers and a utility.

- **Tests:** 77 tests in six files (`test/unit/test_construction_rules.rb` and `test/integration/test_construction*.rb`): the project lifecycle, material consumption, cooperative construction, room and exit generation, property permissions, upgrades, repair and demolition, warfare integration, restart recovery, transaction failures, concurrent completion attempts, Studio authorization and large-scale construction. 83 safeguards were each checked by removing them and seeing a test fail.
- **Performance** (`bin/bench-construction`): with 3,600 structures, 1,800 built rooms and 500 projects with hired workers, the tick's median is 28 ms (every 10 seconds); 200,000 room lookups take 56 ms; a checked move into a structure takes 0.2 ms.

### Faction warfare final hardening

Each fix has regression tests in `test/integration/test_warfare_final_hardening.rb` (12 tests). Each fix was checked by removing it and seeing a test fail; where two layers guard the same thing, by removing both.

1. **Treaty acceptance has no side effects when it is refused.**
   - Before, accepting a proposal paid its terms and removed the proposal before checking whether a war had begun since; a refusal then left the money moved and the proposal gone.
   - Now everything is checked first: both factions, the time, a war begun since, the protection hooks (now also at acceptance), and the treasury for paid terms.
   - The payment and the new state are one economy unit: if the state cannot be set, the payment is undone. The proposal is removed only once accepted.
   - A paid peace that fails part way through ending the war puts the war back exactly as it was (its phase, the cooldowns, the diplomacy, the objectives) as well as rolling back the payment. Before, only the payment was undone. Ending a war is now two steps: the state change, run as one unit (`war_unit`), and what follows (settlement, history, archive, news), run only once it holds. News from inside the unit (diplomacy changes) is given only if it succeeds.
2. **War consequences: no swallowed errors, one completion id per operation.**
   - Every operation of a consequence has a persistent completion id in the war (`consequence_ops`): per territory, per faction, per member. Retries, restarts and second settlements run only what is not done. Before, a retry lowered stability again, added reparations again and changed reputation again.
   - Occupation and reputation no longer swallow errors, and the treasury penalty no longer takes a ledger error for an empty treasury. A failed operation is raised after the others have been tried, so the settlement stays open.
   - Members who are away get their reputation change when they come in. Before, they were skipped.
   - Recipients are fixed at the first attempt (`consequence_targets` in the war): the factions, the losers' members, the territories they held and each penalty's sum. Before, a retry recomputed them, so a character who had joined a losing faction since could be penalised, and one who had left could be missed.
   - A reparation installment that fails for a reason other than an empty treasury is kept and retried under the same one-time id. Before, it was counted as missed.
3. **Healing is credited to the healer who did it.**
   - Before, any rise in an ally's vital resource within five seconds of a heal (regeneration, a potion, another healer) was credited to whoever completed a heal.
   - Now a restoration counts only if it names its healer (`by:`, as party credit already requires), that healer is carrying out a healing ability aimed at that ally, and the ally is not the healer. It is credited as it happens, for what was restored. A companion's healing is its controller's.
   - Several wars on the same ground: healing and support go to the war whose enemies the ally is fighting, else whose enemies are present, else whose objective the room is. Before, the first matching war was taken. If it is still ambiguous, nothing is credited.

### Faction warfare hardening

Each fix has regression tests in `test/integration/test_warfare_hardening.rb` (15 tests). Each fix was checked by removing it and seeing a test fail; where two layers guard the same thing, by removing both.

1. **Rewards and consequences that fail are never recorded as done.**
   - Before, every grant and consequence was marked paid whether or not it had succeeded, and a war was marked settled regardless.
   - Now a grant is recorded only after it succeeds. A failure is kept with its error (`settle_failures`), the settlement stays open, and `war_settlement_failed` is published.
   - The tick retries open settlements with a backoff (30 s to an hour). This includes those left open by a crash or a restart: the war's file holds what was paid and what failed.
   - Recipients are fixed at the first attempt. Money keeps the ledger's one-time ids, and characters remember the rewards they have had, so retries pay nothing twice.
2. **Offline rewards are kept until they arrive.** Delivery on login removed the whole waiting list before granting it, so a failure lost the rewards. Now each one leaves the list only once granted; failed ones stay (with an attempt count) and are retried while the character is online.
3. **Item rewards are all or nothing.** The prototype is checked first, and copies made before a failure are taken back.
4. **Silently failing rewards.** Reputation and resource-access rewards were wrapped in error-swallowing code, so a failure counted as success.
   - Resource-access rewards could never succeed: the territory system refused the warfare system as a grantor. `Territory#grant_permit!` gains `force:` for system grants; its default behaviour is unchanged.
5. **Strategic objectives.** Before, defeating any NPC of the right prototype, anywhere, captured the objective, skipping every capture rule.
   - Now the objective tracks one instance (adopted in its room, or fielded by its holder). A defeat counts only for that instance, in the objective's room, during a fought war in which the objective is in play.
   - Protection, safe rooms, the capture cooldown, offline protection and the objective's requirements still apply. Occupation now requires someone of the capturing side to be present.
   - Captures are once per change of hands: repeated defeats publish nothing.
6. **Allies.** Joining a war now applies a declaration's checks against every foe: treaties (the rule's `declare.from`), the pair's cooldown, the foe's new-faction protection, not already fighting that foe, `max_wars` and protection hooks. Nobody fights beside a faction it is at war with. Before, only an alliance with a foe kept a faction out.
7. **Diplomacy under war.** While a war is being fought, nothing but its own peace changes the two factions' state: not a proposal made before the war, not a lapse, not staff (`waradmin relation`, the Studio). Before, accepting an older proposal could make two factions allies in the middle of their war.
8. **Concurrent wars.**
   - One war per objective: a war takes only the objectives no war in progress already fights over. Before, an objective in two wars was captured and scored twice.
   - Ending a war no longer makes peace between factions still at war with each other in another war.
   - Ending a war releases its objectives (captures under way, deliveries, working).
   - A consequence no longer hands over a territory being fought over in another war.
9. **Contribution.**
   - Battlefield kinds (damage, defending, healing, support, kills) count only while the war is fought, and on its battlefield: its zone and objectives, or everywhere with `pvp.zone: everywhere`.
   - Healing is credited for what was actually restored (`resource_changed`), not per action; other support only when the ally is fighting or faces an enemy.
   - With several wars, support goes to the war both allies share on that battlefield.
   - `record_contribution` gains `war:`, and credits nothing rather than the wrong war when it's ambiguous.
   - Zero amounts are ignored.

### Faction warfare

A modular warfare system ([docs/WARFARE.md](docs/WARFARE.md)), built on the faction, territory, property, combat, economy, extraction, NPC and event systems. It is dormant without definitions and switched off with `warfare.enabled: false`. Pure Ruby, genre-independent, content-pack driven; the save format is unchanged (new files under `warfare/`).

1. **Organisations.**
   - Player, NPC and hybrid factions: members, ranks with levels and permissions, applications, invitations, recruitment requirements, treasuries, headquarters, announcements, faction talk, membership history, succession and dissolution.
   - Membership limits and creation requirements and costs.
   - Ranks never escalate: nobody gives, changes or defines a rank at or above their own level, or grants a permission they don't hold.
   - The territory system now asks warfare who belongs to a faction and what rank they hold (`Territory::Relations`, unchanged without warfare).
2. **Diplomacy.**
   - Neutral, friendly, allied, rival, hostile, at war, ceasefire, non-aggression pact and vassal, plus a pack's own states.
   - Proposals that are accepted, rejected, cancelled or lapse; treaty payments made once, with the acceptance; timed states.
   - Improving a relation always needs both sides; "at war" only comes from a war.
   - States feed territory relations and agreements (trade, passage, resource sharing), NPC reactions and combat: pacts stop members fighting.
3. **Wars.** Content-defined war rules:
   - who declares (rank permission, from which states, minimum members), the cost (treasury or character), cooldowns and the number of wars at once;
   - preparation; continuous fighting or weekly windows;
   - allies (through alliance or vassalage, with a maximum);
   - victory by score, objectives held, territories or a pack's condition;
   - surrender, negotiated peace, maximum duration, PvP and peace state;
   - rewards and consequences.
4. **Territorial warfare.**
   - Objectives in a territory's rooms are what is fought over; walking in takes nothing.
   - A side holding every objective that holds a territory, for the rule's duration, takes it through the territory system (`set_controller!` with method `conquest`, then `occupied`). Its first holder taking it back liberates it.
   - Private property is never touched.
5. **Objectives and siege.**
   - Fifteen objective kinds, and seven persisted states (neutral, contested, capturing, controlled, disabled, recovering, protected).
   - Requirements: occupation, interaction (`war capture`), combat, delivery, or a pack's condition.
   - The capture rate weighs presence, defenders, structures, supplies, stability and population balance, or uses a pack's formula.
   - Structures are worn down by combat or siege equipment, breached, repaired with materials and fortified. Gates hold their exit against the holder's enemies.
   - Run-time structures (`register_structure!`) and `war_structure` hooks are ready for player construction.
6. **Contribution** covers damage, damage taken while defending, healing and support, captures, defence, deliveries, repairs, logistics, reinforcement, reconnaissance, operations and kills. It has per-target limits, diminishing returns, eligibility thresholds and rankings.
7. **Logistics.**
   - Faction supplies, handed in as items at depots (each item used up before it is counted) and generated by territories.
   - Spent on reinforcements, repairs, fortification, deliveries and objective upkeep; shortages slow captures.
   - A pack can turn logistics off or change any cost.
8. **NPC forces.** Garrisons, patrols, assaults from headquarters, retreat and faction-based targeting, all through the combat system. Caps apply to units, units per objective, patrols and moves per tick.
9. **Rewards and consequences.**
   - Rewards: reputation, currency, items, titles, achievements, merchants' discount flags, treasury money, territory statistics, resource access and supplies.
   - Consequences: territory loss, treasury penalties, occupation, stability, daily reparations, surrender terms and reputation.
   - Each grant has a one-time id, and money moves in economy units; absent characters are paid when they return.
10. **Protection.** New factions, protected territories, safe zones, optional war PvP, offline protection, minimum attackers and defenders, population balance, capture and declaration cooldowns, limits on wars and on size mismatch, a logout grace, and alliance limits. War lifts only the server's default no-PvP rule, inside the war zone; `nopvp` rooms, safe rooms and territory policies still win. Combat has a new extension point, `pvp_permitted?`.
11. **Commands.**
    - `faction` (27 words), `diplomacy` (`diplo`), `war` (`wars`, 19 words, plus `ceasefire`), and `waradmin` for admins (audited).
    - A `help warfare` topic.
    - Names and aliases are configurable (`warfare.commands`, `warfare.aliases`).
12. **DSL and scripting.**
    - Directives: `war_faction_type`, `war_faction`, `war_diplomacy_state`, `war_relation`, `war_rule`, `war_objective`, `war_reward` and `war_supply`, each with `configure_`/`remove_`; plus `war_policy`.
    - Hooks: `war_capture_formula`, `war_contribution_formula`, `war_victory_condition`, `war_protection`, `war_condition`, `war_supply_rule`, `war_structure` and `war_tactic`.
    - `api.warfare`; 37 events.
    - GMCP `War.Status`, `War.Objectives`, `War.Territory`, `War.Contribution` and `War.Faction`, batched per tick.
13. **The Studio.**
    - A Faction Warfare workspace: wars, objectives with capture and structure bars, factions, diplomacy, logistics, history and rankings, capture simulation, definitions, validation and audit.
    - Definitions are records, through the geography draft (review, publishing, rollback), validated by warfare's own rules.
    - Builders read and admins change; every change is audited.
14. **Persistence.** Factions, diplomacy, wars, capture progress, contributions, supplies, units, structures, pending rewards and history are queued into the world's journaled snapshot. A capture, its territory and its money are written together, and they survive restarts and hot reboots.
15. **The `warfare` pack:** The Contested Front.
    - Two rival factions; Stonebridge, a contested territory with five objectives (a capture point, a worked watchpost, a gate, a garrisoned keep, a supply depot).
    - Defensive NPCs, supplies, a border-war rule with rewards and consequences, a negotiated ceasefire and a pack-defined truce.
16. **Tests and performance.**
    - 48 new tests: `test_warfare.rb` (34), `test_warfare_studio.rb` (3) and `test_warfare_rules.rb` (11).
    - `bin/bench-warfare`: a median tick of 18 ms with 1,000 players, 8 wars and 200 NPC units, and 97 ms with 3,000 players, 20 wars and 600 units, all crowded into seven rooms (the tick runs every 10 seconds).

### Sign-in fixes

1. **Telnet password retries stay hidden.** After a wrong password, the login hands echo back to the client (WONT ECHO) and takes it again (WILL ECHO) for the next attempt, before the client has answered the WONT. That second offer was dropped (`Telnet#offer` saw the withdrawal still pending), so the retried password showed on the player's screen. Creating an account after "Passwords did not match" had the same problem. An offer made during a pending withdrawal is now queued and sent once the client's DONT arrives, and a later withdrawal cancels it. Web clients were not affected.
2. **Studio sign-in.** The screen uses the theme saved in this browser (it was always dark before signing in). It has a brand mark, a full-width button, the account field focused, a "Signing in…" state that allows one attempt at a time, and the password cleared after a failure. Authentication is unchanged.
3. **The account menu fits 80 columns.** Its hint was one 82-column line, so an 80-column terminal broke "quit" across two lines. It is now two lines: "Enter a number or name to play." then "Type 'new' for a new character, 'password' to change it, or 'quit'." An account with no characters is told "Type 'new' to create one, 'password' to change it, or 'quit'." instead, with no mention of picking by number. The commands are unchanged.
4. **Draft comparisons follow zone visibility on each side.** `/api/draft/entity` showed both versions of a zone (and of a zone's records) if the role could see the zone on either side. A geography draft that moved a hidden zone above one a builder works in therefore opened the live zone's settings and records to that builder. Each side is now shown only where the explorer's rule allows it in that geography; a withheld side is `null` and named in `hidden`. A zone hidden on both sides answers 404 like a missing one (it was 403, which confirmed that the zone existed). Geography draft, preview and revision diffs no longer name zones the role may not see. Admins see everything, as before.
5. **Records in draft comparisons are authorised by their canonical ids.** For an area record, `/api/draft/entity` accepted `<area>:<id>` and found the record stored as `<id>`, but authorised it under the id as written. The readability rule looks up registered help topics and commands by id, so a help topic sharing an id with a restricted command (`shutdown`) or registered topic (`administration_basics`) inherited no restriction when asked for with any prefix, and a builder could read it.
   - The id is now resolved once and authorised as stored, separately for the live and the draft record; a record unreadable on either side answers 404.
   - Only an identifier or `<this area>:<identifier>` is accepted. Malformed ids, another area's prefix, and a prefixed id that also names a record stored with a colon (data from before the id rule) answer 400. Geography record ids follow the same identifier rule.
   - Private note boards keep their rules, and room and prototype ids are handled as before.
6. **A flaky test pinned.** `test_companions_and_mounts_in_combat_by_side` boarded a warhorse without pinning its cooperation roll, so it failed whenever the mount refused. It now fixes the roll, as the vehicle tests do.

### Studio hardening

1. **Record rules for draft comparisons.** `/api/draft/entity` applies the record-level rules used by the record routes (`Presentation::Help.record_readable?`: staff help topics, private note boards) to both the live and the draft version. A record unreadable on either side answers 404, as if it weren't there, so a draft can't reveal what the live record hides, nor the live record what the draft now restricts. When area or zone settings are compared, records this role may not read are left out of both sides, ids included.
2. **Saving in order.** A Studio field remembers the value it sent. An edit made while that save is on its way stays marked unsaved and is sent when the save ends: after a success, or after a failure if the text has changed since. Before, such an edit was dropped and the field was marked saved with it.
3. **Structured values as JSON.** Field lists now carry `json`, the value itself, for structured fields (`hash`, `json`, `list_text`, nested lists and objects), and the editors start from it.
   - A list of objects or lists now shows as JSON in the text `value` too, where it used to show as Ruby text the editors couldn't read. Other `value`s are unchanged.
   - The editors send only valid JSON. A highlighted bad part (unparsable raw text, an unfinished number) stops the field from saving.
   - Nested effects, requirements, conditions and modifiers keep their nulls, fractions and nesting. Lists keep repeats and phrases with spaces, and quest steps and other `list_text` fields are edited one per line instead of being split into words.
4. **More side-by-side comparisons.** Geography reviews compare zones (also named by level, such as `region`), terrains, global records and a zone's own records. Area reviews compare the area's own settings, with the changed key first. Each uses the permissions of its own screen: zones the role may see, and build for global records and terrains.

### Studio workspace

The Studio's interface was modernized without changing what it may do: every change still goes through the same validated server API, with the same authorization, conflict checks, drafts, transactional publishing and rollback. No framework was added ([docs/STUDIO.md](docs/STUDIO.md#the-workspace-100)).

1. **Navigation and layout.**
   - **Navigation:** the row of 22 tabs became a sidebar grouping every system: World building, Content creation, Character systems, Combat and gameplay, Economy and resources, Organizations and warfare, Presentation, Administration. It is searchable, with favourites and recently opened editors, and folds to icons.
   - **Workspace:** a top bar with breadcrumbs and a LIVE or DRAFT indicator, the world explorer, the work area, a context inspector, and an activity and validation panel.
   - **Panels:** resizable (mouse or keyboard), collapsible, independently scrollable and remembered in the browser.
   - **Small screens:** the explorer and inspector become drawers on tablets, and the navigation does too on phones.
2. **Map.**
   - **Navigation:** smooth pan and zoom around the cursor, fit the area, zoom to the selection, a floor selector.
   - **Detail by zoom:** cells far out, symbols and markers closer, room names close up.
   - **Exits:** one-way exits drawn as arrows, two-way as a single line.
   - **Overlays:** territories, properties and resource deposits, from `/api/map?overlays=1`.
   - **Selecting:** search that highlights; Shift-click or Shift-drag to select several; a selection bar and right-click menus.
   - **Also:** a legend, a grid, and the draft shown by the map's frame.
3. **Context inspector.** One inspector names what is selected (rooms, areas, zones, NPCs, objects, equipment, quests, territories, properties, factions, vehicles, companions, resource deposits, warfare objectives and the rest), says whether it is live or a draft, and shows its fields in collapsible sections, with unset fields folded away. The room inspector gathers exits (one-way marked), placements, live contents, deposits, territories and property.
4. **Structured editors.**
   - **Where the controls come from:** every field list now says what control a field needs (`kind`, `group`, `options`, `range`), taken from the engine's own schemas: record field types, `Attributes::SCHEMA`, room and exit flags, terrains.
   - **Controls:** toggles, numbers with ranges, choices, flag toggles, chip lists, entity pickers, coordinates, and nested records as rows and tables, with a raw JSON mode.
   - **Saving:** values are sent as before and validated by the server as before. A refused value keeps the field unsaved with the server's message beneath it.
5. **Tables.** One component for prototypes, records, drafts, changes and revisions: search, sorting, filters, columns, pagination, selection with bulk actions (confirmed), row and right-click actions, status chips, empty states.
6. **Creating and deleting.** New prototypes and records start blank or from an existing one as a template. Rooms, prototypes and records can be duplicated. Destructive actions ask first and say what will happen.
7. **Review and publish.**
   - **What changed:** counts of added, changed and removed; validation errors and warnings; the changes as a filterable table.
   - **Compare:** each change opens beside its live version, field by field, through a new read-only `GET /api/draft/entity`.
   - **Publishing** waits for a confirmation showing the summary, validation and message. Discards and rollbacks are confirmed too, and history has diffs.
   - **Editing a field never publishes.**
8. **Presentation previews.**
   - **Settings:** a colour depth choice (true colour, 256, 16, none; `color` on `/api/presentation/preview`) and common widths.
   - **Fixed: preview colours never showed in a real browser.** They were written as inline style attributes, which the Studio's own Content-Security-Policy (`style-src 'self'`) refuses. Colours now go through the CSSOM. The same applies everywhere the old code set inline styles: extraction odds bars, simulation charts, input widths. The resource chart was built as an HTML string; it is built as nodes now.
9. **Design system.**
   - **Themes:** dark (default), light and high contrast, plus following the system, set from tokens.
   - **Consistency:** buttons, inputs, tables, tabs, dialogs, menus, notifications, loading and validation messages look and behave alike.
   - **Accessibility:** labelled controls, visible focus, reduced motion, text sizes, and keyboard shortcuts (Ctrl+K go to, ? lists them).
10. **Tests.**
    - **`test/integration/test_studio_workspace.rb`** (13 tests): the server additions; static safety; and the real front end under Node (navigation, inspector, structured fields with server validation, map, drafts, comparison, undo and redo, confirmed publishing, a field edit that never publishes, permissions and errors).
    - **Real browser:** a check at four screen sizes (skipped without Chrome and Playwright).
    - **Harness:** the Node harness loads `studio-ui.js` and has a more faithful fake DOM (classes, ids, `disabled`); it also reports the dialog, navigation, breadcrumbs and activity panel.
    - **Earlier tests:** every earlier Studio test passes unchanged.
    - **Mutation checks:** each protection was checked by removing it.

### Presentation hardening

No gameplay calculation changed ([docs/PRESENTATION.md](docs/PRESENTATION.md)).

1. **Narrow screens.**
   - **Fixed: a table could recurse until the stack overflowed.** At 40 columns, a table whose last column shrank below 10 columns wrapped it at 10 (the old wrap floor). A first piece wider than its column made the row lay itself out again, for ever. Wrapping is now exact (at least one column), and each piece is cut to its column besides.
   - **Stacked tables.** A table that can't fit even at 8 columns each is stacked, one row at a time: its first cell on a line, then the others on one wrapped line (`Value: 12 · Rank: E+`), with category rows kept as titles.
   - **Wrapping and truncation.** `truncate` keeps colour tags whole and fits widths of 1 to 3 columns. Headers drop their right-hand text, then shorten. Name/value pairs wrap long values, bars shrink to fit, and cards never exceed the screen. A new `fit` wraps long text lines under their indent.
   - **Screens.** `stats`, `equipment`, `sets`, `effects`, `inventory`, `display` and rooms in `sections` now fit the width (rank lines, hints and suggestions overflowed at 40 and 60 columns). A room's description in `sections` wraps flush, like prose, rather than with the hanging indent of a list line.
2. **Perception.**
   - **Rooms in sections:** someone seen only vaguely, or in a disguise the viewer hasn't seen through, was still grouped as a player or a companion, in the players' colour, and marked link-dead. They are now one of the Others, in the neutral colour.
   - **Hostility:** the hostile colour came from a creature's `aggressive` flag; it now means fighting the viewer.
   - **Classic rooms:** they coloured NPCs yellow and players white even as "a figure"; such figures are now one colour.
   - **Minimap and `map`:**
     - Hidden and secret exits gave themselves away through the `▲ ▼ ↕` symbols and their colour.
     - A link counted as two-way when its way back was hidden.
     - The legend's "exits up/down here" counted hidden exits.
     - Only exits the viewer can see count now; builders see all.
3. **Technical combat output.**
   - **Damage by type:** the note read components as a hash of type to amount. Resolution produces an array of component records, so damage by type never showed. It is now read from the records (final amounts by type).
   - **What prevented damage:** all prevented damage was called "armour". Mitigation now records what each stage took (armour, resistance, durability, shield; immunity takes a component whole), for this view only; the calculation is unchanged.
   - **Who learns what:** the defender sees the sources, plus vulnerability and any `other` that a pack's formula took. The attacker sees only the total prevented; onlookers see nothing.
4. **A blank line before the prompt.** A command's output and the prompt after it are now divided by a blank line, through Telnet and the web client alike. This is the new `gap` preference (`display gap on|off`, server default `presentation.gap: "on"`). It is added where the session sends the prompt, so the prompt's own text, `prompt` previews and protocols are unchanged. No blank line is added after Enter alone, when nothing was output, so blank lines never pile up. A test through a real connection covers on, off and Enter alone, and each fix was checked by removing it.
5. **Monochrome is colourless everywhere.** The theme only replaced its own colour roles, so prompts (`{red}HP`), messages and content that wrote colours themselves still showed them. A new theme style, `colour: none`, renders everything that player sees in a new `:mono` mode: no colour codes of any kind (16, 256, true colour or background), with bold, dim, italic, underline and reverse kept. Monochrome uses it, and pack and Studio themes can too. Colour `off` still sends no codes at all. Studio previews (themes, sample screens, help, prompts, messages, notes) render the same way: a theme with `colour: none`, saved or being edited, previews without colour instead of in forced true colour.
6. **Wide prompts wrap.** A prompt wider than the screen (a detailed or custom prompt at 40 or 60 columns) now wraps between its parts, never inside a value, with the rest indented and the typing space kept. Prompts that fit are sent byte for byte as before. The typing space counts when the lines are fitted, so a prompt's last line never ends a column past the width. A label stays with the number after it (`HP 100/100`, a companion's `cub 50%`); the full suite caught `cub` and `50%` split across lines.
7. **Tests.** There are 12 new tests in `test/unit/test_presentation_hardening.rb`: narrow tables and their stacking, wrapping and truncation bounds, the `:mono` mode, wrapped prompts with their typing space (at the exact edge and 630 random prompts), dim light, disguises, hidden and secret exits, flush descriptions, and technical notes from real resolved outcomes (with a fire component, resistance and immunity), vulnerability and the floor. The overhaul tests add `test_gameplay_screens_fit_every_width` (14 screens, five themes, three modes, 40/60/80/120 columns); their artificial component hash was removed. The Studio preview test checks monochrome, and a theme edited to `colour: none`, across sample screens and text. The client tests add, through real connections: the blank line before the prompt (on, off, Enter alone), monochrome (with a test client that keeps the colour codes it receives) and a wide prompt at 40 and 120 columns. Each fix was checked by removing it and seeing its test fail; the table recursion reproduces as a stack overflow.

### Presentation and user experience

The game's text made consistent, readable and customizable, by extending the presentation system rather than adding a second one ([docs/PRESENTATION.md](docs/PRESENTATION.md)). No gameplay formula, threshold or balance changed; every screen shows what its system already computed.

- **Widths.** Text is measured in terminal columns: wide characters (CJK, fullwidth, emoji) take two, combining marks none. Before, `漢字ab` measured 4 and an accented `é` built from two codes measured 2, which broke alignment. Tables, padding, truncation and wrapping use the new measure. Over-long words break to fit, and a fallback width is configurable (`presentation.fallback_width`).
- **Components.** The formatter gained `section`, `sections`, `notice`, `signed`, `tier`, `progress`, `compare`, `suggest` and `paginate`. Packs reach the formatter through the script API (`api.format(player)`) without writing colour codes.
- **Semantic roles.** Health, stamina, energy, physical and magical damage, positive and negative effects, errors, friendly, neutral and hostile, exits, currency, commands, text, and seven tiers (`tier_0` to `tier_6`) shared by equipment rarity, statistic ranks and equipment ranks.
- **Themes.** The five named themes: `classic` (the former `default`, which still names it), `modern_dark`, `minimal`, `high_contrast` and `monochrome` (no colour, but bold and underline still mark what matters). Themes now also set their layout (`style`): header, borders, bars, spacing, table rules, notices, default density, default prompt and separator. Packs (`presentation_theme ..., style: {...}`) and Studio records set them too.
- **The `display` command.** Every display choice in one place, with a sample: themes, mode, colour depth, Unicode, width, HUD, map, room layout, bars, slots, notices, combat, prompt, reset. It writes the same preferences as `prefs`, `theme`, `prompt` and `color`.
- **New preferences.** `hud`, `map`, `room`, `bars`, `slots` and `notices`. `combat` gains `minimal` (the compact form) and `technical` (adds the attacker's critical chance, body part, armour taken and damage by type, only to the side entitled to know it). Players who haven't chosen a detail level or prompt get their theme's.
- **HUD.** `hud` shows status at a glance, with only the rows that apply: place, resource bars, combat and target, states, mount, companions, party, equipment ranks, sets and load. `display hud compact|full` puts its line above the prompt. It is built from the prompt's tokens, so it perceives exactly what the prompt does, and it never exceeds the screen width.
- **Prompts.** New tokens: `%{name}`, `%{hud}`, `%{sep}` and `%{n}` (prompts of several lines). All earlier tokens and presets are unchanged.
- **Screens.** `stats`, `equipment`, `inspect`, `sets` and `companion status` were redesigned on the formatter:
  - `stats`: one aligned table, ranks in tier colours, modifiers as one signed total (sources still under `stats <statistic>`).
  - `equipment`: rarity colours, enhancement levels, sockets; compact and detailed views; empty slots configurable.
  - `inspect`: a card. At the top: rarity and quality, the name in its tier's colour, weapon rank, material and kind. Then only what applies: condition and fit, attack profiles side by side, defence, bonuses (added up only for the same statistic, operation and condition, each source named), effects, upgrades (`Sharpen III`, capacity, each gem with what it gives), ranks, the set with pieces worn, notes.
  - `sets`: completion bar, missing pieces, bonuses on or inactive.
  - `companion status`: a card with level, bond and obedience bars, and the companion's own resources and needs.
  - `companions`: a card each (name and level, kind and mode badge, bond bar, where it is). With more than six, in compact mode or for screen readers: one table as before.
- **Cards.** A new formatter component (`card`) frames one thing in the theme's border, with parts divided by rules. It is never wider than the screen; tables too wide for it become lines; screen readers get plain labelled lines.
- **Fixed: wrong widths after word-wrapping.** The colour-rendering cache used the caller's own string in its key. Word-wrapping keeps adding words to a line after measuring it, which changed keys already in the cache, so equal text could later be measured from a stale entry. A line could then be padded as if it were much shorter. The key now holds its own frozen copy.
- **Rooms.** A `sections` layout groups rooms into players, others, companions, mounts and vehicles, objects, features and exits, showing only groups with something in them. Both layouts come from one perceived list, so sections never show, count or give away what classic hides. Builders set `room_style` on rooms or areas; a player's choice wins; the default stays `classic`.
- **Minimap.** `display map on` shows a radius-2 map under the room, with the same exploration and visibility as `map`. It draws Unicode links, `▲ ▼ ↕` for vertical exits and `◆` for landmarks. One-way exits are now drawn faint in both maps.
- **Studio.** Theme layout controls, plus sample screens with made-up values: character sheet, equipment, item, room in both layouts, combat in every verbosity, and the HUD. Any theme can be tried on any of them, at any width and character set.
- **Tests.** There are 24 new tests in `test/unit/test_presentation_overhaul.rb`, and the Studio presentation test now covers sample screens and layout controls. Tests that read the old screens' exact spacing were updated to the new layouts.

### Custom item names everywhere

- An item's custom or generated name ("the Ring of Hollow Stars", a crafted item's name) was shown only by `equipment` and `inspect`. Messages ("You wear a silver ring"), lists and the web client's equipment and inventory panels (GMCP `Char.Equipment` and `Char.Inventory`) used the prototype's name. `Item#name` now returns the custom name when there is one, so it shows everywhere. Players still find the item by its keywords.
- It is saved under its base name (`Item#base_name`), so save files are unchanged, and removing the custom name gives the original back.
- Tests: `test_gear.rb` (`test_gmcp_shows_custom_item_names`, a live client) and `test/unit/test_gear.rb` (`test_an_items_custom_name_is_its_name_everywhere`). Each was checked by removing its fix and seeing it fail.

### Property ownership: final hardening

Each fix has regression tests in `test/integration/test_property_final.rb` (13). Each test was checked by removing its fix and seeing it fail. Two restore paths for exits back each other up, so only removing both fails.

1. **Complete rollback.**
   - Removing a room (taking down an extension, removing a property) inside a unit that then fails now puts back the same room: in its area and the world's index, with the ways into it, what was in it (furniture included, still placed) and who was there. The property's room index is rebuilt too.
   - People shown out come back if the unit fails.
   - Items made for a refund are unmade if their unit fails.
   - Removing a property is now one unit. Refunds, the lease, owners, belongings, added rooms, occupants and the definition record either all change or none do, and definitions are rebuilt only after the commit.
   - Failure-injection tests: a room removal, refunds, and a deletion failing at its last step.
2. **Construction materials are reserved.**
   - Work used to check materials when ordered and use them up after its unit committed, so two orders in one larger unit could both count the same units. The exact units are now split off and put in the economy's escrow (the vault) inside the order's unit.
   - Completion uses them up once its unit commits. A failed completion leaves them reserved.
   - Cancellation gives the same units back, and a second cancellation gives nothing. A failed order or cancellation puts them back where they were.
   - Work saved by earlier versions keeps its old refund: its materials are made again when cancelled.
3. **Partial share transfers.**
   - Every share change is now reconciled. A shareholder who leaves loses their keys (the locks change), the code, their role, groups and invitation. What they, or anyone else who may no longer take things out, left there is held for them.
   - Listings, offers, auctions and lease offers whose maker may no longer sell (or let) are withdrawn, or called off with the bid paid back. Before, a partial transfer cleared every listing and offer, valid or not, and an auction or listing outlived its maker's authority.
   - Auctions and listings are also checked when bid on, settled or bought, so an officer who loses rank can't sell their faction's property. Staff's and definitions' listings stand.

### Property ownership: hardening

Each fix has regression tests in `test/integration/test_property_regressions.rb` (27). Each test was checked by removing its fix and seeing it fail.

1. **Majority ownership and permission escalation.**
   - The majority share was lowered by the number of owners, so 40% of a property with three owners counted as a majority. It is now exactly the configured `majority`.
   - Managers and co-owners can no longer give a group, or a role they appoint, a permission they don't hold themselves, nor `sell`. Nor can they join a group that has more.
   - Only the majority appoints or dismisses managers, and a manager can't change their own role.
   - Permission changes are checked in full before anything changes. A refused group change used to leave an empty group behind.
2. **Auctions and escrow.**
   - A grant, release or removal during an auction used to clear it, keeping the highest bid in escrow for good. It now ends the auction and pays the bid back. Staff may cancel an auction with bids the same way.
   - While an auction runs, private offers, accepting an earlier offer and share transfers are refused, as listing and buying already were.
   - Settlement used to remove the auction before the sale went through. It is now one transaction with operation ids of its own: a failure pays nothing, changes no owners and keeps the auction for a later sweep, and a restart never settles it twice.
   - Removing a property pays back its bids, its deposit and the money held for unfinished work.
3. **Transaction rollback.**
   - Property changes run in one economy unit with the economy's own guard and rollback. If a change fails, even after the owners have changed, everything comes back: the money, the property's state, held belongings, the audit, the items touched and the rooms changed. Rooms the change created are removed.
   - Events are published only after the outermost unit commits.
   - Materials for work are used up only once the order commits.
   - Tests inject failures after ownership has changed, during furnishing and during remodelling.
4. **Belongings and storage.**
   - Only items on the floor were held; now items inside containers are held too, at any depth. Belongings are held for everyone who can no longer take them out, not just the leaving owners or tenants who happened to be online.
   - Taking things out of a container standing in a property now needs `withdraw` as well as `storage`. Putting things in needs `deposit` and `storage`. Storage capacity counts container contents, for both `drop` and `put`.
   - Held items, containers holding them and held containers' contents are protected by the items' own marks, so they stay protected after the property is removed or while properties are switched off. Nothing goes into someone else's held container.
   - Marked stacks never merge with someone else's: gear gains `stack_apart`, a list of item properties that keep stacks apart, empty unless a system adds to it.
   - Who left an item is noted when it actually arrives, and the marks are cleared when it is taken back.
5. **Pending operations and stale authority.**
   - Lease offers are checked again when accepted: the offerer's authority (an offline offerer as saved), the property still owned and unleased. A sublease offer needs its very lease, still sublettable and not sublet.
   - An offer from the old owners is void once owners change. Sale offers are checked the same way.
   - Remodelling and upgrade jobs hold their payment in escrow. At completion they check the orderer's authority (an offline orderer as saved), the territory's current construction policy and the property itself. Failing jobs are cancelled, with the money refunded and the materials returned (held in the property for an offline orderer). Jobs survive restarts.

Also: the demo chest is now a container, and PROPERTY.md now gives the right share syntax (`property transfer rose to bob share 25`).

### Property ownership and real estate

Who owns which rooms, and what that lets them do there. Like every other system, it is optional ([docs/PROPERTY.md](docs/PROPERTY.md)). Without the new `property` pack, a game is unchanged. Ownership is kept apart from sovereignty: permissions ask the world first, then territories (outermost first), then the property. A change of a territory's controller never takes property.

- **Properties.** A property is one or more connected rooms of a property type. The pack defines fourteen types: house, apartment, mansion, shop, market hall, workshop, warehouse, farm, mine, guild hall, coach house/hangar, inn, dock and vacant land. Games add their own with `property_type` or Studio records. A property has owners, price, rent, an appraisal, a tier, storage and furnishing capacity, room limits, taxes, maintenance, services, attributes and a history. A room belongs to one property. Rooms must connect, and entrances are validated.
- **Owners.** Owners hold shares that add up to 100. They can be characters, NPCs, factions, organisations, businesses (paying from their account) and governments. Majority decisions take `majority` percent of the shares.
- **The market.** Owners can list a property for sale, make private offers, or auction it (bids held in escrow, outbid bidders refunded at once). Agents, fees to the territory or a treasury, transfers, grants and release are also supported. Every sale is one atomic economy transaction with unique operation ids, and its events are published after it commits. `before_property_purchase` can cancel a purchase. Two buyers can't both buy one property, and a failure partway changes nothing.
- **Leases.** Each lease template sets the period, number of periods, deposit, grace, late fee, renewal, eviction threshold and subletting. Rent is paid once per period, from a wallet online or a purse offline. Late rent turns into arrears and then eviction. When a lease ends, the deposit is refunded less anything owed.
- **Belongings are never destroyed.** When owners change, a lease ends or staff remove a property, deposits and furniture left there are held for their owners. Only the owner may take a held item back (`property reclaim`).
- **Permissions.** There are sixteen permissions, granted by role (owner, co-owner, manager, tenant, subtenant, employee, member, guest), by custom group, or by `property_condition` hooks. Types, properties and owners can change them. Leased owners keep only `tenants`, `finances` and `sell`.
- **Security.**
  - Keys: limited in number, made only with `doors`; rekeying voids every old key.
  - Codes: salted and hashed, valid for a while once entered.
  - Guest invitations expire.
  - `property_access` hooks add other ways in.
  - Every way in is checked: walking, vehicles (`park`), companions (`mounts`) and doors (the new `:before_door` event, which the door commands now publish). Teleports, scripts and summons into a property are turned back unless its type allows them.
- **Furnishing.** Furnishing categories match items by prototype or tag, and set slots, a maximum and the room flags they give (bed, workshop, premises, stable). Furnishing moves the very item, never a copy. A flag a builder set on a room is never removed. Storage capacity covers deposits, and taking items needs `withdraw`.
- **Remodelling and tiers.**
  - Remodelling can rename, describe or change a room's environment, add capacity, build or remove extensions, connect rooms and hang doors. It costs money, materials and requirements, and needs the territory's construction policy.
  - Work runs as jobs that the sweep finishes, and survives restarts. Work that can no longer be done fails and changes nothing.
  - Removing an extension moves its contents and occupants out, and is refused if it would cut off other rooms.
  - Configurable tiers add rooms, storage, furnishing, value, security and access.
- **Taxes and maintenance.** Charges are paid from the property's own account: tax (a rate of the appraisal, or an amount) goes to the territory's treasury by default, maintenance and services (utilities, insurance, licences) to theirs. Each period is charged once, under its own operation id, so restarts, hot reboots and crashes between payment and save never charge twice. Downtime isn't charged. Unpaid maintenance lowers condition and value unless insurance covers it. Owners can be exempt (governments in the pack).
- **Integration.** Property works with territories (policies first, taxes and fees to treasuries), the economy and businesses (premises), inventory, crafting, extraction and machines, vehicles and companions, room annotations, `Property.Here` (GMCP), and the script API (`properties`).
- **Commands.** `property` covers `list`, `inspect`, `buy`, `sell`, `offer`, `accept`, `auction`, `bid`, `transfer`, `lease`, `rent`, `invite`, `revoke`, `permissions`, `role`, `group`, `lock`, `key`, `rekey`, `code`, `furnish`, `unfurnish`, `remodel`, `expand`, `upgrade`, `taxes`, `maintenance`, `finances`, `history` and `reclaim`. The staff command `propertyadmin` covers `assign`, `list`, `endlease`, `repair`, `delete` (safe), `validate`, `audit` and `sweep`. Commands can be renamed and given aliases in config.
- **Studio.** The Property tab has four views: Properties (with audited administration), Definitions, Validation and Audit. The room inspector shows the room's property.
- **Scale.** With 3,000 properties: boot 0.4 s; 60,000 room lookups take 8 ms, 3,000 permission checks 41 ms, a sweep 12 ms and a reindex 4 ms.
- **Tests.** There are 65 tests:
  - `test_property.rb`: 23
  - `_leasing`: 10
  - `_furnishing`: 14
  - `_upkeep`: 8
  - `_hardening`: 8, with the benchmark
  - `_studio`: 2

  The key protections were mutation-checked: teleport turn-back, held belongings, the not-for-sale check, one charge per period across a lost save, and new owners' due dates.

### Territorial claims: hardening

- **Prices can't be bypassed.** `territory claim by unoccupied` (or `by marker`) on land for sale took it for nothing. Land with a price is now always bought. Players choose only `unoccupied`, `purchase` and `marker`; quests and contracts are the game's awards (`requirements: false` or `authorized: true` in the API); grants and transfers go only through their own commands; `admin` only for staff.
- **Pending claims are checked again when they complete.** A claim made for a faction completed even after its claimant lost the rank that let them speak for it. Now authority, the controller's kind, the type's limit, protection, `no_claim` and world rules, the land's `claims` policy and `before_territory_claim` (with `completing: true`) are checked at completion; an offline claimant is checked as saved, across restarts and hot reboots. A refused claim goes back to unclaimed (`territory_claim_failed`). Pending claims count toward limits.
- **Grants keep the rules.** Grants ignored controller kinds and limits, and any officer of the land above could grant. Now the grantee's kind and limit are checked, protected, restricted and pending land is never granted, and only those who act for the parent's holder, or officers given sovereignty explicitly (`territory delegate <player> in <t> with sovereignty`), may grant, transfer or relinquish.
- **Combat is checked at both ends.** Only the attacker's room was checked, so a shot into a sanctuary or a town that forbids PvP went through. Combat, PvP, hunting and abilities are now checked in the attacker's room (or its vehicle's) and every target's (or the room of the vehicle it is aboard), at declaration, execution, in flight and on impact, for the pilot or owner who decides.
- **Nested trade taxes reach their own treasuries.** Every territory's tax went to the first governing territory's treasury, and a tax levied by two jurisdictions was silently collected once. Each territory's tax now goes to its rule's treasury or its own; the same tax reaching the same treasury is collected once, different treasuries once each. Economy policy sources may return a policy per jurisdiction.
- **Pending claims check all their land.** Completion only looked at a territory's seat, so area and zone territories without one weren't checked at all. Every room (named, from areas and zones, added) is now checked for `no_claim` and world rules, protected land, another territory of its level and its parent's bounds. Claims saved before claimant names were kept look the name up from the saved characters, or fail safely if the character is gone.
- **Vehicles in territorial combat.** The combat check read a character's `aboard`, which is the seat's saved data, not the vehicle, so vehicles were never found. They are now resolved through the vehicle system (seated occupants, interiors, docking), and the room the vehicle stands in is checked for pilots, gunners, passengers, targets inside and the vehicle itself. Tests: `test_territory_vehicles.rb` (5, real vehicles and interiors) and `test_territory_pending.rb` (7).
- **Immediate claims and grants check all their land too.** The room-by-room check pending claims make (`no_claim` rooms, world rules, protected land, another territory of the same level, the parent's bounds; now also restricted land) runs before any immediate claim, game award or grant pays, uses up materials or changes hands. Staff assignment still overrides. Offline holders' names are now found from their saved characters (an undefined lookup was being called). Tests: `test_territory_boundaries.rb` (8).
- **The Studio's tabs wrap.** With every system's tab, the tab row ran under the inspector at common widths, hiding Territory, Presentation and Drafts. The row now wraps and the centre column can't push the inspector aside.
- **Tests**: `test_territory_regressions.rb` (20 tests: price bypasses, award methods, unauthorized faction claims, offline claimants and restarts, limits, protection, restricted grants, sovereignty, cross-border, ranged, vehicle and ability combat, nested taxation). Every fix was mutation-checked.

### Territorial claims and sovereignty

Who governs which part of the world, and what that allows, optional like every other system ([docs/TERRITORY.md](docs/TERRITORY.md)). Without the new `territory` pack, a game is unchanged. Sovereignty is kept apart from property: a territory decides what may be done in its rooms, not who owns what is in them.

- **Definitions, not ranks or genres**: territory types with a jurisdictional level, territories, alliances and a policy, from packs (`territory_type`, `territory`, `territory_alliance`, `territory_policy`, with `configure_` and `remove_`) and builders' global records. Hooks: `territory_condition`, `territory_membership` (a pack's own controller kinds), `territory_rule`, `territory_upkeep_rule`.
- **Territories** are rooms, whole areas or whole geography zones, nested by level (a region, a province, a settlement, a district). No two of one level share a room. Types can be contiguous, limited in size, tagged (underground, underwater, air, space) and protected. A room's territories come from an index, a few hash lookups, cached until boundaries or the geography change.
- **Controllers**: characters, factions (by property or standing; ranks act for them), organisations, alliances, or a pack's own kinds. Holders may delegate a territory to officers, who govern it but can't give it away.
- **Nine states** (unclaimed, pending, claimed, protected, contested, occupied, disputed, abandoned, restricted) with validated transitions, exposed to scripts.
- **Claiming**: unclaimed land, purchase, markers, founding new territories room by room, negotiated transfers with a price, grants by the holder of the land above, quests and contracts through the API, and staff assignment. Requirements are data: conditions, cost, materials, markers, members in the world, adjacency, a limit per controller, time to establish. `before_territory_claim` can refuse. Conquest is left to warfare, later.
- **Policies** on sixteen topics (entry, passage, extraction, machines, hunting, harvesting, construction, trade, vehicles, parking, combat, pvp, abilities, mounts, pets, claims), for individuals, members, ranks, allies, neutrals, enemies, licences, permits, standing, properties, roles and scripted conditions. Precedence is fixed: the world, then each territory from the outermost in, each only able to restrict. Movement, vehicles and mounts, companions, extraction and machines, combat, shops and resource nodes all ask.
- **Resource rights**: extraction and machine policies re-checked every cycle and every machine settlement; royalties to the treasury in the delivery's own transaction; quotas; reserved deposits; temporary permits. Changes of control never touch deposits or machines.
- **Money through the economy**: claim costs, prices, expansion, entry fees (as economy tolls), royalties (as extraction fees), trade taxes (as economy taxes), upkeep, and a treasury per territory. Unique operation ids mean nothing is paid twice.
- **Statistics** (influence, control, stability, security, prosperity, population, importance, and a game's own), changed only by events, rules and scripts.
- **Upkeep** in money, influence, presence, standing markers and stocked resources, worked out by one sweep (no timers per territory). Grace, then failures with consequences: lost statistics, suspension, abandonment; paying restores it. Each period is paid exactly once; downtime moves due times on instead of charging them all.
- **Diplomacy**: relations and agreements between controllers (alliance and agreements need both sides, hostility one), from faction records and alliances when undeclared.
- **Persistence and audit**: state per territory in the world's snapshot transaction, pending claims and offers resumed after restarts, every change audited.
- **Commands**: `territory` (here, list, inspect, map, borders, permissions, claim, found, expand, contract, relinquish, cancel, transfer, accept, decline, grant, policy, invite, revoke, delegate, dismiss, treasury, upkeep, relation, agree, history) and `territoryadmin` (assign, state, addroom, removeroom, stat, repair, validate, audit, sweep). Rooms show their territory, entering one is announced, and prompts have `%{territory}`. `help territory`, `help territory_basics`.
- **The Studio's Territory tab**: territories and their detail (boundary and borders, policies, upkeep, history), definitions, validation (overlaps, missing rooms, rooms outside their parents, broken contiguity, impossible states) and the audit; audited admin actions; the room inspector's territories.
- **Engine hooks other systems can use**: `extraction.register_fee_source`, `economy.tolls.register_toll_source`, policy sources given the room and actor, `world.room_annotators`, and machines refused by `:before_extract` no longer start.
- **GMCP**: `Territory.Here`.
- **Tests**: `test_territory.rb` (45), `test_territory_upkeep.rb` (11), `test_territory_extraction.rb` (8), `test_territory_hardening.rb` (10, with 3,000 territories and rooms: lookups in microseconds), `test_territory_studio.rb` (2). Every protection was mutation-checked.

### Resource extraction: hardening

- **Fractional production is kept.** Part-made units carry over between settlements, status checks, restarts and hot reboots. Fuel, durability and time are no longer rounded at each settlement. A drill making twelve an hour makes twelve with a one-minute tick, where before it made none.
- **Machines are re-checked while they run**, for their owner (online, or as saved when offline): the world's rules, the deposit's access (owners, licences, rules), the environment and `:before_extract`, which now carries `machine:`. A revoked licence, a change of hands or a claim stops the machine. Per-unit and per-cycle deposit fees now apply to machines.
- **Running costs build up as fractions** and are paid a coin at a time, independent of tick frequency and status checks. Nothing runs on credit: a stretch is produced only if it and the next coin's share can be paid. Without currencies, costs and fees are free.
- **One resource and one tool per cycle.** The resource and tool chosen when a cycle begins are the ones whose requirements are checked, costs paid and time taken, and which produce and wear at the end. A cycle whose tool is gone yields nothing. Tools without an extraction `wear` wear by their ordinary tool `wear`.
- **Reinstalling keeps the machine's state**: durability, fuel, unpaid costs, part-made units and totals. No free repairs or refuels, and only the installer (or staff) may reinstall it. Repairs work wear out first.
- **Machines stop paying when they would have stopped.** A settlement after a long downtime caps running time at the moment storage filled or the deposit ran out. It no longer spends fuel, durability and running costs for the hours after.
- **Paid extraction is transactional.** Per-unit fees were collected after delivery, and a failed payment was swallowed, so unpaid resources could be kept. Now delivery and the fee run as one economy unit, and the deposit is touched only after it succeeds. On failure, the items made are destroyed (they join stacks only once paid), the purse and the deposit are unchanged, and the player is told.
- **Several items in one paid delivery.** A paid delivery of more than one item failed. Its item counter was overwritten with an item, and every rollback callback shared one variable, so only the last item would have been removed. Each item now registers its own rollback. Separate (non-stackable) items are no longer merged into one when the payment succeeds. Successful and failed deliveries of several stacks, of several separate items, and of items dropped on the ground are tested.
- **Tests**: `test_extraction_hardening.rb` (18 tests, using normal scheduler intervals, mixed-resource deposits, revoked permissions, reinstallation and restarts). Every fix was mutation-checked.

### Resource extraction and regeneration

A persistent, data-driven system for taking resources from the world, optional like every other system ([docs/EXTRACTION.md](docs/EXTRACTION.md)). Without the new `extraction` pack, a game is unchanged. The 0.9.0 resource nodes and `gather`, and the RPG `resources` command, keep working beside it.

- **Definitions, not professions**: resource categories, quality tiers (mapped to the equipment system's qualities, so crafting uses them), resources, activities with their own commands, deposit types, deposits, machines and the policy. Packs declare them; builders refine them as global records, and place deposits in their own areas' records.
- **Resources** have:
  - item prototypes, per quality if wanted;
  - rarity, purity ranges, weight, volume and value;
  - required tool tags, classless requirements and difficulty;
  - environmental requirements and modifiers (season, weather, time, terrain, conditions);
  - yields, byproducts, rare finds, hazards, contamination and processing notes.
- **Deposits** sit in rooms, across areas and in objects (an item prototype's `deposit`), any number per room. Quantities are shared by everyone. Each deposit has:
  - a mixed composition and a quality distribution;
  - capacity, difficulty and visibility (visible, hidden, concealed);
  - an extractor limit and a low threshold;
  - renewable, nonrenewable or exhaustible behaviour;
  - ownership, access, licences and fees.
- **Eight regeneration models**: none, continuous, interval, percent, seasonal, environmental, assisted and conditional (requirements or a pack's `regen_rule`). Each takes season, weather and condition multipliers, a delay after extraction and a cap. They are worked out from elapsed time when a deposit is looked at: no timer per deposit or machine.
- **Extraction** is timed, repeatable and interruptible (moving, fighting, logging out, `stop`). Each cycle checks again and pays its costs: RPG resources, consumables like bait, and tools' own costs on mounts and vehicles. Success, criticals, units, quality, purity and time come from skill against difficulty, tool power, speed, efficiency and quality, the environment and degradation; a pack's `extraction_formula` may change any of them. Tools wear through the equipment system, statistics can advance, and hazards can hurt, set conditions or stop the work.
- **Tools** are equipment tools with tags and an `extraction` part (power, speed, efficiency, maximum yield, which activities, resources and categories, costs, requirements). Hand tools, mounts' equipment and operational vehicles' equipment all count where an activity allows them.
- **Discovery**: surveying gives estimates that narrow with skill; prospecting finds hidden deposits. Detection tools and abilities (flags), maps and research (`reveals`), NPCs (`api.extraction.reveal`) and party sharing also reveal deposits. Knowledge is private and persisted, and hidden deposits leak nowhere: listings, commands, GMCP and surveys.
- **Ownership and access** never bypass the world (`no_extraction`, `extraction: false` rules), not even for owners and staff. Deposits can be public, private, owned by characters, NPCs or organisations, licensed, or charge fees per unit or per cycle through the economy. `extraction_access_rule` and the cancellable `:before_extract` let claims, territory and war systems decide.
- **Environmental effects**: overwork sets environment conditions (deforestation, pollution, muddy water: content's names) and lowers quality. Regrowth and restoring activities (replanting) recover.
- **Machines** (drills, pumps, harvesters) have:
  - installation requirements and consumables;
  - fuel, running costs, rates and storage;
  - wear, repair, start and stop, and collection.

  They never take more than the deposit, their storage or their fuel allow, and they carry on across restarts. One shared task runs all of them, and only while any machine runs.
- **Inventory and economy**: outputs are ordinary items through every inventory rule (volume, containers, stacks, binding). What can't be carried is dropped, put in a container or left in the deposit (`overflow`). A deposit always loses exactly what was delivered.
- **Exploits**:
  - deposit states are queued into the world's own snapshot, in the same transaction as the items and the characters who carry them;
  - every take is capped at what is left;
  - regrowth is wall-clock time counted once (optionally not while the game is down; a clock going back gives nothing);
  - disconnecting delivers nothing, and hot reboots resume projects.
- **Commands**:
  - `deposits` (and `resources here`), `survey`, `prospect`, `extract`, `extraction`, `stop`, `machine`, and for staff `depositadmin`;
  - the content's activity commands (the pack's `mine`, `chop`, `quarry`, `fish`, `gather`, `salvage`, `replant`), which share names with existing commands without breaking them;
  - `inspect deposit`;
  - renames and aliases in config.
- **Studio**: an **Extraction** tab with definitions, live monitoring, consumption and regrowth statistics, a yield simulator, and audited administration (set, reset, refill, exhaust, clear effects). The room inspector shows a room's deposits and lets builders place new ones.
- **Example pack**: The Wilds shows manual and automated extraction (a quarry, a forest, a river, a scrapyard and a depot with a steam drill), plus `extraction` and `machines` help pages. There are 25 events, two GMCP packages (`Extraction.Status`, `Extraction.Deposits`), and the DSL, record types, the public API manifest and help are updated.
- **Tests**: `test_extraction.rb`, `test_extraction_regen.rb` and `test_extraction_studio.rb` (40 tests, including 5,000 deposits). The accounting, limits, disconnection, downtime, visibility, access, interval carry-over, capacity and snapshot protections were mutation-checked.

### Notes and boards: hardening

- **Saving keeps changes until the store confirms them.** Boards, people and the moderation record carry revisions, and a write marks them saved only on success: synchronous writes that raise, and background writes that report failure to their callback, both leave everything unsaved. Failed writes are retried with a growing delay (5 s up to 5 minutes). A change made while a write is in flight is never lost to it. Forced writes before a restart try three times and report whether they succeeded.
- **Signed documents keep their integrity.** Signatures record a digest of what they signed. Writing on a signed document makes a new revision, with the old signatures and what they signed kept in its history. Content changed any other way shows its signatures as void. Copies start with no signatures or history. Every field (text, title, page, state) is checked before any writing material is used.
- **Private boards stay private in the Studio.** Boards with a private scope or a member list are left out, for anyone but the notes staff role, of the Notes tab's definitions (live and draft, with problems, overrides and placements), the generic record routes and in-game record commands, geography draft and revision diffs, previews, and the boards, moderation and report routes. Previews never read live notes or replies.
- **Edits are atomic.** Subject, body, permissions, locks and pack filters are all checked against the new text before a note changes.
- **Deleted notes leave nothing behind.** Their subjects and bodies are hidden from readers in lists, thread headers, searches and bookmarks, along with replies' derived "Re:" subjects and quotes of them.
- **Unsaved notes stop a clean shutdown or reboot.** A forced notes write that still fails after its retries makes `Engine#save_all!` raise once the world is saved ("saved the world, but not notes (...)"). So a shutdown reports that saving failed and keeps the recovery marker, and a hot reboot is cancelled before exec, with players and the admin told. Saves report success again once notes are written.
- **Redaction outlives tombstones and reaches everything built from a note.** Removing a note with replies keeps digests of its subject and quote (never the text), so replies stay redacted after purging and restarts. Subjects are checked against every deleted ancestor, nested quotes show the quoted reply as it now reads, and quotes, forwards and reply subjects are built from what readers may see. Quotes no longer end lines with spaces, so stored quotes are recognised.
- **Tests**: `test_notes_hardening.rb` (20 tests). Every fix was mutation-checked: removing it makes a test fail.

### Notes and boards

A persistent, genre-independent system of bulletin boards, letters, journals and written items, optional like every other system ([docs/NOTES.md](docs/NOTES.md)). Without the new `notes` pack, a game is unchanged.

- **Boards** can be global, area, room, physical (an object in the world, read where it stands unless `remote`), private (members only), staff-only, or limited to an organization, faction, guild or property through access requirements (props, standing, flags, owners, builders, roles, pack rules). Each has a category, IC or OOC class, listing, anonymity, retention, archiving, capacity, length limits, cooldown, rate and notification settings. Boards that someone may not read don't exist for them: not in listings, searches, subscriptions, notifications or the Studio.
- **Permissions** are separate (read, write, reply, edit, delete, pin, lock, archive, moderate), each an access spec checked by the system itself for every caller.
- **Notes** keep their numbers for good (deletion leaves a tombstone that staff can restore). They can be written, edited, deleted, replied to (with quoting), forwarded, pinned, locked, archived, typed (with fields and expiry) and posted anonymously; the author is kept for moderators.
- **Reading**: newest first with pinned notes on top, threads, archives, pages, unread tracking (a high-water mark plus out-of-order reads), next unread, catch-up, subscriptions, bookmarks, and search by words, author, subject and date over what the reader may see.
- **Letters** between players, readable only by their author and recipients.
- **Journals**: private folders (journal, backstory, diary, research, quests, and your own), with search. Staff reads are logged.
- **Written items**: any item prototype becomes writable (`writable`: pages, page length, title, text, read-only, permanent, signable, sealable, copyable, writing material). There are commands to read, write, sign, seal and unseal (a broken seal shows), and to copy onto a blank item. The writing is stored on the item, so it moves and persists with it.
- **One multiline editor** for everything: append, insert, replace and delete lines, list, preview through the presentation system, subject, save, cancel. Every change is kept in the writer's draft, so a disconnection or restart loses nothing: drafts are mentioned at login and can be continued, published or dropped.
- **Notifications** go only to readers who could read the board, for subscribed or important boards and for @mentions. There is a login summary and GMCP `Notes.Unread` and `Notes.Notify` (never a body).
- **`board` is shared** with the vehicles' `board <vehicle>`: lines about notes go to the boards and anything else to the vehicles, and without the notes pack nothing changes.
- **Moderation**: reports, `notemod` (pin, lock, archive, delete, restore, reveal an anonymous author, read any note, read a journal; all logged) and `boardadmin`.
- **Limits**: per-account cooldowns, hourly rates, duplicate refusal, length and line limits, capacity, control and protocol characters removed, codes escaped when shown, and pack filters.
- **Extension hooks** for other systems: note types with `note_type_hook`, `board_access_rule`, `note_filter`, `api.notes.post_system` and 20 events. The pack declares placeholder types (announcement, recruitment, treaty, war, bounty, contract, quest, property, settlement, guild) without implementing any of them.
- **Studio**: a **Notes & Boards** tab with definitions (and where physical boards stand), live previews, boards with staff actions, reports and the moderation log. Private boards are shown only on an explicit, logged ask.
- **Persistence** goes through the store: batched writes, flushed at every save, shutdown and hot reboot. Storage is bounded (capacity, retention, letter boxes, drafts, journal size, logs).
- **Tests**: `test_notes.rb`, `test_notes_writing.rb` and `test_notes_studio.rb` (42 tests, including a 3,000-note board and boarding a vehicle with the boards on). The private-board, notification, letter, proximity and draft-recovery protections were mutation-checked. Writing them found and fixed one leak before release: a private board with no read rule of its own was readable by everyone.

### Parties

A universal, optional party system ([docs/PARTIES.md](docs/PARTIES.md)), switched on by the new `parties` pack. It assumes no class, race, faction, currency or lore, and a game without it is unchanged.

- **Management:** create and disband; invite, accept, decline, with expiry, rate limits, a cooldown after a decline and a cap on waiting invitations; leave and kick; hand over leadership; assistant leaders; a configurable size (companions can count); public, invitation-only and private parties; recruitment listings and join requests; automatic succession when a leader leaves or stays away past a grace period. A party has its own id, never its leader's.
- **Members** show name, position, role, online or away, location (only as the policy and the member allow, never past an instance's edge), configured resources, fighting, level, equipment ranks, companions, mount, combat states and ready answer.
- **Roles** are content-defined labels (defender, damage dealer, support, healer, scout in the pack). They can be renamed, limited or disabled, and restrict and grant nothing.
- **Communication:** party chat (`pchat`), announcements, notifications, history with retention, ready checks, target and location marks. Chat respects range, planes, instances, blocking flags and pack rules, and codes are escaped so messages can't be spoofed.
- **Movement:** follow a member; the group moves when they do, each member through every rule of their own (locks, hazards, capacity, vetoes). Group retreat, gathering, boarding together.
- **Combat:** members are allies and can't attack each other unless the policy allows friendly fire (agreed duels go ahead). Assist, protect and party targets drive combat's own commands. Fight and fall notifications. No bonuses, no unlearned abilities.
- **Rewards:** a party's share of a defeat is split by individual contribution, equally, weighted, by level, or by a custom formula. Contributions are damage dealt, damage prevented, healing (credited through the new `by` on `resource_changed`), support and participation. Proximity, idle, disconnection, instance, healing and support caps and a level gap guard against AFK farming, artificial contribution and power-levelling. Defeats are shared once, with operation ids on every grant. Party reward types cover currency, statistic progress, resources, reputation, quest kills and custom rewards.
- **Loot:** free for all, round robin, need before greed (timers and automatic passes), master looter, individual (replacing the shared drops), by contribution, or custom. Items are reserved per member and delivered through every inventory rule, whole or not at all.
- **Companions** keep their owners and statistics; their contribution is their owner's, never a second share.
- **Instance interfaces** for a future dungeon system: claiming, entry eligibility, a roster that party membership never adds to, replacements, dungeon ready checks, shared objectives, checkpoints and re-entry, boss participation, completion rewards granted once.
- **Persistence:** temporary (survives hot reboots), persistent (survives restarts) or none. Saved state is repaired as it is read. Grace periods, expiry and one deadline timer (no polling).
- **Commands** `party` and `pchat` have configurable names and aliases; GMCP `Party.Info`, `Party.Members` and `Party.Invites` are change-only. The Studio has a Parties tab: definitions, a reward simulator, live parties and audited staff actions.
- **Combat extension hooks** `ally?`, `attack_restriction`, `reward_weights` and `distribute_loot` are open to any engine system.
- **Hardening pass:**
  - **Loot rolls survive restarts.** Pending rolls and their answers are saved with the parties and restored on a hot reboot (or a cold start of persistent parties) when their party and item are still in place. Otherwise they are dropped and the reservation released. A reservation pointing at a vanished roll, or a master looter's hold for a gone party, no longer blocks an item forever. Rolls whose items were taken while the system was off are dropped when it comes back.
  - **No fallback for rewards.** When a party finds no eligible member, combat now accepts the empty answer and pays nothing, instead of restoring its original recipients. Combat now tells the extension where the defeat happened, so a defeat with no killer whose victim is already gone can't slip past the distance and instance checks. The participation report is published even when no one is eligible.
  - **No scheduler spin.** A leader's grace deadline now counts only while someone online could take over. Before, with everyone away, an expired deadline was rescheduled every 0.05 seconds forever. The first member back takes the lead, a still-due deadline is checked at most once a second (logged), and abandoned-party expiry and `expire_seconds: 0` (indefinite) are tested.
  - **History respects who heard.** Every message and announcement records its recipients, and history shows a member only what reached them: never what was out of range, across an instance, said while deaf or offline, or said before they joined.
  - **One defeat, one quest credit.** Combat's quest kills and a party's `quest` reward share one operation per defeat, through `Quests#note_kill(..., op:)` and a new per-character `RewardLedger` (saved with the character, bounded). Reputation and custom rewards also have operation ids, so nothing is credited twice, even after a restart. Defeat operation keys include combat's per-boot prefix, and instance completion keys include the claim time.
  - **Fixed:** a `quest` reward with no `amount` was skipped; it now credits the kill.
  - **Fixed (found staging a boss fight with every pack):** a party's target mark outlived its target, showing as "someone". A beaten target is now unmarked.
- **Fixed (found staging an endgame boss fight):**
  - **Companions kept up only on foot.** A following companion stayed behind when its owner rode a mount or vehicle through an exit. It now follows the same way (`vehicle_moved`), with the same rules: doors, a staying companion stays, and nothing follows a passenger inside a vehicle's own rooms.
  - **Shots read "Your shoot grazes…".** A blow was named after its weapon profile. Ranged weapons now name what they loose, so you see "Dov's arrow", or "shot" when there's no ammunition. A profile may set its own `noun`. An attack with no weapon profile uses the action's name.
  - **Area attacks were anonymous in the room.** "The attack devastates…" was shown even to people watching the attacker. In the same room, an area attack is now told with its maker and name: "Grakk's earthshatter wounds your arms!". From another room it stays anonymous, as before.

  Regression tests are in `test_companions_world.rb` and `test_combat_ranged.rb`. Each was checked by removing its fix.
- **Mounted combat: regression coverage and fixes.**
  - **Directional and multi-target requests are checked whole.** `ready_combatant` and `preflight!` now take an action's full arguments: every target, a direction, a room, an item and its data. They check them on copies and pass them through untouched. Before, only the first target was checked, and a spell aimed in a direction with no one targeted was refused ("Attack whom?").
  - **Turn order holds after a hand-over.** A queued action now begins only on its actor's turn, including when a hand-over's hold ends mid-round. Before, it could begin off-turn.
  - **Refused hand-overs in rider and mount modes keep whoever was fighting.** Before, the mode's side was reported as fighting while the other one actually fought. The switch the mode asks for is retried with the rider's next order, including a plain `attack`.
  - **A cooldown that starts after a hand-over still holds for the new combatant.** This covers an action still being delivered when the fight changed hands, which starts its cooldown only when it completes.
  - Tests are in `test_mounted_regressions.rb` (7 tests). Each fix was checked by removing it.
- **Mounted combat: final hardening.**
  - **No bypasses.** A switch never buys time, a fresh cooldown, free costs or an extra turn:
    - the new combatant waits out the old one's recovery plus the switch itself (`mounted_switch_delay`, default 0.5 s, checked);
    - a blow already being delivered finishes rather than being cancelled;
    - cooldowns running on the old one hold for the new one for the rest of the engagement, without touching either entity's own record;
    - in turn-based fights a switch may only happen on the fighting one's turn, and uses it. A passive member's turn now passes at once instead of waiting out the turn timer.
  - **Checked first.** An automatic hand-over runs `Combat#preflight!` on the requested ability (state, cooldowns, statistics, requirements, weapons, reach, target and its restrictions, affordability). A failed request changes nothing and cancels nothing.
  - **Atomic.** `Combat#hand_over` checks everything before changing anything: grappling, the newcomer's state, whose turn it is, and the rules for every opponent. Refused switches keep who fights, targets, engagements, queued actions and the chosen mode. A refused hand-over when taking the reins leaves the one already fighting at it.
  - **Tests** are in `test_mounted_hardening.rb` (11 tests). They cover recovery, the switch delay, cooldowns across switches, failed spells (no energy, on cooldown, no target), grappling, an incapacitated rider, PvP with two opponents, turn-based fights, mounting a grappling horse, being thrown, being knocked out in the saddle, and each one's own statistics, resources and injuries. Each guarantee was checked by removing it.
- **Mounted combat modes.** This hardens the mounted combat added earlier in 1.0.0.
  - A rider picks `mounted auto|rider|mount`. The choice is kept on the character, and a mount's control policy can limit it with `mounted_modes` and set the default with `mounted_combat`. Both are checked in packs and in Studio records. The older `rider_weapons: false` still means mount only.
  - In **rider** mode the rider fights in person with their own weapons, martial arts, unarmed blows, spells and skills, no weapon needed.
  - In **mount** mode the mount fights.
  - In **auto** mode (the default) the choice is made when the fight starts and held for the whole engagement. Equipping, unequipping, breaking or repairing a weapon never switches who fights mid-fight. Asking for what only the other can do hands over: a spell or kick goes to the rider, a bite to the mount. An action may also name its side (`mounted:`).
  - **Hand-overs** (`Combat#hand_over`) happen on those requests, on mode changes, and when the reins are taken or let go mid-fight.
    - The old combatant's declared and queued actions are cancelled with their refund policy, and it stops attacking on its own.
    - The new combatant takes up its opponents and target at the same distance.
    - Hand-overs are refused while either is grappling, and when the newcomer can't fight.
  - **Unchanged:** cooldowns, resources, injuries and abilities stay each one's own. Rider and mount flee (on the mount's legs), disengage and close distance together.
  - **Hooks and events:** the new combat extension hooks are `ready_combatant`, `passive?`, `moves_with` and `carrier_of`, plus `Combat#ready_combatant`, `#passive?`, `#partners` and `#carrier`. The new event is `combat_combatant_switched`.
  - **Studio:** the control-policy summary shows the settings, and the live vehicle table shows who fights a ridden mount.
  - Machines and mechs are untouched.
  - Tests are in `test_mounted_combat.rb` (new) and the Studio vehicles integration test. Each part was checked by removing it.
- **Hardened blow naming:**
  - **Weapon profile `noun`** is now a checked field. It must be 1 to 40 letters, spaces, apostrophes or hyphens, with no markup. It is checked in packs' weapon classes, in Studio records and in item prototypes. The Studio's item preview shows what each profile is called in combat (`Gear.profile_noun`), and its weapon-class summary lists the nouns. The bundled weapons that shoot without ammunition name what they fire: beam, shot, cannon burst, shell, burst, laser bolt and stun bolt.
  - **Spells and creature attacks are never "shots".** Only a wielded weapon that shoots is named for its ammunition or "shot". A weaponless attack with a projectile, such as a firebolt or a spit, is named by its projectile type, and the action's range no longer counts.
  - **Same-room area attacks respect each reader's perception.** Each reader is told the maker and the attack only if they perceive the maker, whether they are the one hit or an onlooker. Appearance's rules decide: darkness, hiding, blindness, disguises and names not yet learned. Without appearance, combat's own hidden and invisible rule applies. Everyone else reads "The attack…".
  - **Tests** use the bundled content: the arena bow and arrows, the combat pack's firebolt and shockwave, the war mech's autocannon, the arena wolf, the wardrobe's iron mask, and packs adding a frost lance and a spit. They are in `test_combat_area_perception.rb` (new), `test_combat_ranged.rb`, `test_gear.rb`, `test_vehicles.rb` and the Studio gear integration test. Each part was checked by removing it.
- **Mounted combat.** A rider holding a weapon now fights from the saddle with their own attacks, skills, spells and stats. Before, every blow was the mount's bite. Empty-handed, the mount still fights for them. Fleeing carries both, and dismounting releases the mount. Machines are unchanged.
  - The combat extension hook is `fights_in_person?`, and `Combat#controlled` gives what a player controls.
  - A game can switch this off with `configure_control_policy :mount, rider_weapons: false`.
  - Getting off a vehicle now releases control by what is controlled, not by who fights.
  - Tests are in `test_vehicles.rb`. Each part was checked by removing it.

### Equipment ranks

An **armor rank** for everything worn that is not a weapon and a **weapon rank** for each weapon, built on the advancement and appearance systems ([docs/ADVANCEMENT.md](docs/ADVANCEMENT.md#equipment-ranks)).

- **Configurable in content:** `equipment_rank` (a Studio-editable global record): scoring factors (base, levels, tracks, tiers, quality, rarity, categories, materials, tags, sockets, item attributes, condition, a formula rule), slot weights, holders, 1–32 thresholds with names, colours, looks, appearance effects and optional modifiers, and an optional leaderboard. The new `ranks` pack is a complete example.
- **Armor adds up, weapons stand alone.** Armor is the weighted sum (or average) of counted pieces. Each weapon has its own score and rank, and the holder's weapon rank is their best weapon's.
- **Always current.** Ranks are computed in the equipment refresh, so equipping, removing, enhancing, ascending, socketing, damage and repair change them at once. A change publishes `equipment_rank_changed` and tells the holder, owner or rider.
- **Cosmetic by default.** Ranks add no statistic, restrict nothing and leave sets and resonance alone. `gear_policy rank_bonuses: true` applies a rank's `mods`, and `ranks: false` turns ranks off.
- **Characters, companions and mounts**, each ranked on what it wears.
- **Shown everywhere:** `equipment`, `stats`, `inspect`, `companion status`, a mount's status, the new `ranks` command (yours, a companion's or mount's, `ranks top`), descriptions (each rank's look and effects, only where the counted items can be seen), the detailed sheet, and `Char.Equipment` `ranks`.
- **Appearance:** a rank's effects are the holder's entity effects. The new `equipment_rank` wearer condition lets any effect ask for a rank.
- **Studio:** Equipment → Ranks shows the formulas, thresholds and effects, and has a calculator for items or a live entity against live or draft definitions (`POST /api/gear/preview/ranks`).
- **Fixed on the way:**
  - a mount is now recognised as one, not counted as an NPC, by the rank holder rules;
  - equipment modifiers with the `rank:` source are removed when the rank falls.
- **Review and hardening:**
  - **Turning ranks off works everywhere.** `gear_policy ranks: false` removes ranks from every player-facing path: commands, `inspect`, status screens, descriptions, the sheet, rank effects, the `equipment_rank` condition and GMCP. This holds even for holders not yet recomputed. Turning ranks off or back on tells no one their rank fell or rose. The leaderboard is kept.
  - **What others see.** Observers judge ranks only by what they can see: covered and concealed pieces count for nothing, so armor under a coat can read as a lower rank. A new effect visibility, `equipment`, is for marks borne by the gear, shown only while the visible gear reaches the rank. `projected` stays for intended auras that show past cloaks. The `ranks` pack uses equipment marks, with projected auras for its mythic ranks.
  - **Poor light hides what full light hides.** At vague perception an effect shows its `vague` text only if full sight would show it. Before, an effect on a covered or concealed item, or a rank mark whose gear was out of sight, could appear in the dark. Opaque glows and projected auras are unchanged.
  - **Averaged tracks can't be gamed by concealment.** A hidden piece counts as zero, not as absent, so hiding weak pieces can't make an `aggregate: :average` rank look higher than it is.
  - **One rounding rule.** Item scores, what each piece adds, totals, weapons, inspection, GMCP, the leaderboard and the Studio follow one rule, set by `gear_policy rank_precision` (default 1 decimal). Ranks are decided on the number shown. The Studio preview now uses the game's own summary.

### Interface: readability, organization and consistency

How the game is shown, made consistent and adjustable, with no change to what happens in it. Report: [docs/reports/1.0.0-interface.md](docs/reports/1.0.0-interface.md); design: [docs/PRESENTATION.md](docs/PRESENTATION.md), [docs/HELP.md](docs/HELP.md).

- **One formatter.** `engine.presentation.format_for(viewer)` lays out every screen: headers, tables, lists, key-value pairs, bars, dividers, messages, wrapping and pages. Widths are measured without colour tags, and output follows each viewer's theme, width, character set and screen reader. `Views.table` is now this table, so columns no longer shift around coloured text. Help, `commands`, inventory, equipment, statistics, resources, recipes, shops, quests, companions, vehicle status and combat status use it.
- **Themes.** 22 semantic roles; `default`, `muted`, `high_contrast` and `plain`; more from packs (`presentation_theme`) and the Studio.
- **Preferences** (`prefs`, `theme`): theme, width, detail, prompt, combat messages, ASCII or Unicode, paging (`more`), screen reader, autolook and brief rooms. They are kept in the character's settings (no schema change), with server defaults in `presentation.*`.
- **Prompts** (`prompt`): `classic` (the old prompt, still the default), `minimal`, `standard`, `detailed`, `off`, or a template of 15 tokens with sections that show only when they apply. Resources come from the game's own definitions.
- **Combat messages** are told to the attacker, the defender and onlookers as before, with the same perception. Each reader now gets them in their own colours, in `compact`, `standard` or `detailed` form, with companions' attacks told apart. The wording lives in message templates that packs (`message_template`) and the Studio can change.
- **Companions and mounts in combat.** Owners and riders hear their companion's or living mount's fight by name, injuries and bleeding included, in their own colours and with the amounts. A machine's pilot still hears "you". The prompt follows the fight of the mount you ride. Found by watching live fights.
- **Detailed look.** `prefs detail detailed` lays out a person you look at: description, one coloured line per effect you perceive, equipment by slot in the colour of its strongest effect. The prose view is unchanged.
- **Help.**
  - 16 categories.
  - Command entries are generated from the commands' metadata; topics come from the engine, packs and the Studio.
  - Entries have titles, aliases, syntax, arguments, requirements, examples, related entries and permissions.
  - Search is ranked; also new: `help newplayer`, `help topics`, `help command <name>`, and `help_category` for packs.
- **Studio: Presentation tab.**
  - Help files and categories, with previews.
  - A theme editor with a live sample screen; message templates; a prompt designer; an output preview.
  - Previews are rendered by the server in any width, character set and screen-reader mode.
- **Documentation reorganized:**
  - five guides: player, builder, content packs, engine, server administration;
  - generated API and configuration references, and an A-Z index of every section;
  - tests keep them current.
- **Public surface:** 3 DSL methods, 4 commands and 10 settings added (recorded in `test/fixtures/api.json`); nothing removed.
- **Results:** 1,981 runs (906 more than before these sections: 18 for equipment ranks, 43 for parties, 43 for the boss-fight fixes, mounted combat, its modes, hardening and regressions, and blow naming, 42 for notes and boards, 20 for their hardening, 40 for resource extraction, 18 for its hardening, 76 for territorial claims, 40 for their hardening, 65 for property ownership, 27 for its hardening, 13 for its final hardening, 2 for custom item names, 24 for the presentation overhaul, 16 for its hardening, 13 for the Studio workspace, 14 for its hardening, 5 for the sign-in fixes, 48 for faction warfare, 15 for its hardening, 12 for its final hardening, 77 for player construction, 22 for its hardening and 10 for its final hardening, and 50 for achievements, titles, records and leaderboards, 19 for their hardening and 19 for their integrity, 22 for equipment ascension, 9 for its hardening, 26 for skills and 5 for their hardening), 0 failures and no deprecation warnings on both reactors (1,110,799 assertions on epoll, 1,109,031 on select). One select run failed in `test_vehicle_crash.rb`: a construction finishing after a hot reboot printed between the vehicle list and the prompt the test waited for. The test now allows such news there; it passed alone and in the next full run.

## 0.29.0 — Documentation, deployment and developer experience

The third step to 1.0: upgrades, backups and content checking an operator and a builder can rely on, and documentation that tests keep true. Report: [docs/reports/0.29.0-deployment.md](docs/reports/0.29.0-deployment.md).

- **Data schema 10.** Companion data (0.26.0) was written under schema 9, which 0.23.0–0.25.x also accept. Started on today's data, one of those would have dropped every companion's record at its next save. The bump stops them; nothing is rewritten.
- **Saved fields pinned to the schema.** `test/unit/test_save_format.rb` reads each kind of entity's saved fields from its `to_h` source. A new field fails it until the schema is bumped.
- **Upgrades tested on real older saves.** `test/fixtures/saves/0.27.0` was written by 0.27.0's own code: a player with coins, a wielded sword, a jeep she owns and a wolf pup. `test/integration/test_upgrades.rb` boots this engine on it and checks:
  - the migration runs, with a backup first;
  - she logs in with her old password, and everything she had is there;
  - the world, the ledger and `fsck` check out, and the data still loads after this engine's own save and a restart.
  - With companion data ignored on load, as a 0.25 engine would, it fails.
- **Backups:**
  - `--list-backups` shows each backup's schema, players, accounts, snapshot and size.
  - New `--check-backup NAME` checks a backup on a temporary copy.
  - `--restore` refuses a backup from a newer engine before changing anything (it used to move the data aside first), and says when a restored backup will be migrated.
  - `test/integration/test_backups.rb` drives the real launcher through a restore.
- **Runbook:** OPERATIONS.md now covers:
  - what is backed up, when, and why it is consistent;
  - off-site copies;
  - restoring step by step;
  - upgrading, and why there is no downgrade across a schema bump;
  - a table of every data schema.
- **`bin/yamimud --check-content [PACKS] [--strict]`** (and `rake content:check`) loads packs into a throwaway engine, with no ports and a temporary data directory. It reports:
  - load failures;
  - each system's definition problems;
  - the Studio validator's findings for every area and the geography;
  - world integrity, and missing behaviours.

  It exits 1 on errors, or on warnings with `--strict`. On the bundled packs it found the problems below, all fixed; they now check clean.
- **Room flags the systems read are known flags.** Combat's `pvp`, `arena` and safe flag, economy's `premises` and companions' crafting stations (`workshop`) were unknown to the validator. The room editor refused them, so builders couldn't make an arena, business premises or a workshop. Each system now declares the flags it reads.
- **`no_entry` works.** It was documented since 0.7.0 as a built-in room flag but did nothing. Now nobody walks into such a room (staff `goto` and the engine's own moves still can), and it is left out of "nothing leads to" warnings. The companions pack's holding rooms (`limbo`, `pens`) carry it.
- **Bundled content:**
  - `motorpool:alley` no longer shares the stable's coordinates on the map;
  - an area of prototypes alone, like the effects pack's, no longer warns that it has no rooms.
- **Documentation:**
  - 17 settings missing from `config/yamimud.yml` added, so it documents every setting as OPERATIONS.md says;
  - the launcher's new options are in OPERATIONS.md;
  - the README's version, test commands and links are current;
  - `bin/gen-command-docs` loads every bundled pack;
  - `test/unit/test_docs.rb` keeps all of this true.
- **Tests:** `test_migration_to_schema_9` no longer pins the current schema.
- **Results:** 1,069 runs, 0 failures on both reactors (1,092,131 and 1,088,483 assertions).

## 0.28.0 — Performance and stress testing

Measured with every content pack loaded for the first time since 0.9.0, then fixed what that showed. Report: [docs/reports/0.28.0-performance.md](docs/reports/0.28.0-performance.md); tables in [docs/CAPACITY.md](docs/CAPACITY.md#0280-the-whole-engine). Same 2-CPU host and workload, 0.27.1 → 0.28.0:

| Busy players, every pack | 0.27.1 | 0.28.0 |
|---|---|---|
| 1,000, plain telnet | 87% CPU, p50 190 ms, p99 1.4 s | 43% CPU, p50 4.0 ms, p99 43 ms |
| 500, GMCP clients | 256 of 500 disconnected while logging in | 28% CPU, p50 2.9 ms, p99 16 ms |
| 500 in one room, plain | p50 19 s | p50 6.3 ms |
| 250 in one room, GMCP | p95 2.7 s | p95 50 ms |
| A `look` in a room of 850 NPCs | 620 ms | 23 ms |

- **Movement stamina costs are soft changes.** Before, every step with a stamina cost made a durable commit with an fsync, and held the mover's output until it was done. The writer thread used 2.34 s of CPU in a 20 s window at 500 players; now essentially none. A crash loses at most one snapshot interval of walking stamina.
- **Perception uses the light memo.** It used to search every occupant's belongings for a light, once per occupant: O(n²) per look.
- **`Room.Occupants` is throttled per player.**
  - At most two lists per `appearance.occupants_interval` (0.5 s), so a single change still shows at once.
  - The interval grows past 20 occupants, and deferred lists go out 50 per loop iteration.
  - Before, every arrival rebuilt every watcher's list, and crowds of GMCP players overflowed their output buffers and were disconnected.
- **Machine resources are machines' only.** The vehicle pack's hull, fuel, battery, reactor energy, heat, shield and oxygen now say `players false`. Every player had them, in `resources` and in every vitals update and prompt.
- **Nothing is built for a client that won't take it.**
  - `Session#gmcp?(package)` checks first, and `Session.wants_gmcp?` does the same for any session-like object.
  - `Session#gmcp` now checks before resolving the payload.
  - Applies to occupant lists, appearance, looks, vitals and `Room.Info`.
- **An entity's effects are rebuilt on a move only if the last build read the room**, as items' already were.
- **Smaller fixes:**
  - command lookup uses an index per role (it scanned 265 commands);
  - configuration keys are split once;
  - the resource restriction check evaluates only thresholds that restrict the activity;
  - a unit of work compares an area-change counter instead of walking every area;
  - an occupant entry works out perception and recognition once.
- **Shutdown no longer waits for a builder's combat simulation.** Simulation workers inherited the engine's signal handlers, which only queue a signal for a game loop the worker doesn't run, so a busy worker ignored TERM and shutdown (and copyover) waited with no limit.
  - Workers now restore default signal handling.
  - Stopping one waits 2 s, then kills it.
  - A worker whose pipe closes exits quietly instead of printing a backtrace.
  - Found when the Studio fuzz failed 1 run in 4 on the select reactor. `test_shutdown_does_not_wait_for_a_long_simulation` reproduces it with the launcher's handlers in place: with 0.27.1's worker the run did not finish within 600 s; now it stops in well under 5 s.
- **Benchmarks:**
  - `bench/load.rb` gains `--full` (every pack), `--gmcp` (clients accept GMCP) and `--timing FILE` (CPU per command, event handler, scheduled task and thread, from `bench/handler_timing.rb`);
  - its report shows data and journal size and the worst slow iteration;
  - `YAMIMUD_SAMPLE_TOP` sets the sampler's depth.
- **Tests:**
  - `rake test:parallel` runs the suite over one process per CPU: 316 s instead of about 580 s on 2 CPUs;
  - `rake test:timings` refreshes `test/timings.json`.
- **Results:** 1,053 runs, 0 failures on both reactors (1,085,555 and 1,088,752 assertions).

## 0.27.1 — Ownership review fixes

Four reported issues, all about builders reaching what belongs to players. Each was reproduced by a test that fails on 0.27.0: 5 tests in `test/integration/test_permission_audit.rb` (4 command tests and the Studio route table); all pass now. Report: [docs/reports/0.27.1-ownership-review.md](docs/reports/0.27.1-ownership-review.md).

- **One answer to "is this a player's?"** `YamiMUD::Ownership` (new) is used by both staff commands and the Studio. A thing is a player's if it is, or is held by:
  - a player character;
  - a companion a player owns or controls;
  - a vehicle a player owns, co-owns or rents;
  - an item bound to a character or an account;
  - a player's corpse.

  `claim` looks at a thing and what holds it; `stake` also looks inside it, for destruction.
- **`purge` never destroys a player's things.** Every target is checked before anything is destroyed, contents included, so a crate holding a player's bound item counts.
  - A named target that is a player's is refused, and nothing is purged.
  - `purge all` leaves players' things and says how many it left.
  - Admins may still purge anything. Purges are now audited.
- **Ownership-aware staff commands.** `StaffAccess.entity!` now uses `Ownership.claim`, so a player's companion and what it carries are admins' in `stat`, `mind`, `mech`, `combatadmin` and `vehicleadmin`.
  - The same gap was found and fixed in two commands outside the report: `gear <npc>` (it checked only the NPC's area) and `appearance for <npc>` (it had no area check for NPCs at all).
  - `vehicleadmin destroy` now also checks what is aboard.
- **Studio:** the NPC view, statistics, resources, equipment and resource-node routes use the same check (`live_entity!`). A player's companion is admins', even in an area its builder builds. Equipment changes on an NPC's item that is a player's are admins' too.
- **`combatadmin mode` checks everyone in the fight.** The mode belongs to the whole engagement, so the builder must be allowed to act on every participant. A fight with a player in it is admins'.
- **`spawn` checks where an NPC appears.** It now needs the destination room's area as well as the prototype's. Items still go to the builder's own inventory.
- **Tests:**
  - A 0.24 appearance test had a builder with no areas restyle an NPC: the gap above. It now checks the refusal, then the same change by a builder of the NPC's area.
  - The leak test treats appearance's light memo as a bounded cache. It is capped at 10,000 rooms and emptied when the hour or weather changes. It failed once (0 → 8 rooms) when the memo had just been emptied before the first measurement; the test then passed 3 times out of 3 run alone.
- **Results:** 1,052 runs, 0 failures on both reactors (1,088,157 and 1,091,562 assertions).

## 0.27.0 — Integration and security testing

The first step of the road to 1.0: the engine tested as a whole and as an attacker would test it. Each bug below was found by one of the new tests, reproduced by a test that fails without the fix, and fixed. Full report: [docs/reports/0.27.0-integration-security.md](docs/reports/0.27.0-integration-security.md).

- **New tests:**
  - a permission audit: every command and every Studio route as tables of who may use them;
  - a whole-engine randomized test: three telnet players, every system, invariants after every burst, and restarts compared before and after;
  - hostile input: telnet bytes, hostile TCP connections and fuzzed Studio payloads;
  - hostile content: 27 kinds of misbehaving content code through three entry points;
  - `test/unit/test_found_027.rb`, one small regression test per bug.
- **Staff commands follow the Studio's rules.** Builders' `stat`, `combatadmin`, `vehicleadmin`, `envcond`, `mind`, `mech` and the shop staff commands worked anywhere, players included. They now act only in areas their user builds (`Commands::Builtin::StaffAccess`). Players, what players carry and players' vehicles are admins'.
  - `companionadmin` is now admin-only.
  - `vehicleadmin` with no argument, `list` and `owner` are admin-only too.
- **Ambiguous aliases removed.** These words each named two commands:
  - `cadmin` is now only `combatadmin`; `companionadmin` is `compadmin`.
  - `lock` is the door command, not `lockon`.
  - `mech` is the mechanism command, not `vehicle`.
  - `hold` no longer opens `cargo`.
  - `storage` is the admin storage-status command, not `warehouse`.
- **Studio:**
  - Previewing a missing draft was an internal error; it is now a 404, checked for permission first.
  - Numeric fields sent as arrays or objects crashed routes; all 19 are now validated (400). A non-numeric string is now a 400 instead of being read as 0.
- **Combat:** a flee executing when its fighter left the world ran with no room and failed. Pending actions are now cancelled when a character is removed, and an action whose actor has no room is cancelled.
- **Content safeguards:**
  - Content raising a bare `Exception`, `Interrupt`, `SignalException`, `NoMemoryError` or `SecurityError` got past every boundary and stopped the server. `Guard.section` now contains these as `ContentFailure`.
  - `Signal.trap`, ending threads and raising in other threads are now refused inside content, like the other OS restrictions.
  - The measured cost to `Guard.section` is within noise.
- **Tests:** an economy test helper ignored the role it was given; it passes it through now.
- **Results:** 1,048 runs, 0 failures on both reactors (1,093,551 and 1,093,982 assertions).

## 0.26.2 — Companion review fixes, second round

Three more reported issues. Each was reproduced by a failing test first: 4 of the 6 new tests in `test/unit/test_companions_review.rb` failed on 0.26.1, and the other 2 guard behaviour that was already right.

- **Resurrection can't exceed ownership limits.** A dead companion that can be brought back is now counted as held: permanent death destroys the companion, so every dead one is recoverable. Before, it was left out of the count, so an owner at the limit could lose a companion, acquire another, then resurrect the first. Restoring (`companion restore`) now checks capacity before anything is paid or changed.
- **Legacy synchronizations are upgraded.** A running synchronization saved by 0.26.0 has no partner recorded. When it is restored, its owner is now recorded and the companion marked for saving, so damage sharing works for it as for new ones. Before, it gave its bonuses but shared no damage.
- **Release removes companion modifiers.** Releasing a companion now removes every companion modifier at once: passive abilities, mastery, milestones, evolutions, rebirth, ascension and augmentations. Synchronization modifiers already went in 0.26.1. Before, they stayed until the next restart, so a released NPC's statistics differed before and after one. If the unit fails, the guard's refresh puts them back.
- **Randomized test:** wolves now die and are resurrected during runs. Two new invariants are checked after every step: nobody holds more than the limit (dead companions included), and no NPC that isn't a companion keeps companion modifiers. With either fix undone, the matching invariant fails (seed 1 for release modifiers, seed 24 for resurrection).

## 0.26.1 — Companion review fixes

Six reported issues in the companion framework. Each was reproduced by a failing test first (`test/unit/test_companions_review.rb`, 18 tests; 14 of the 17 written against 0.26.0 failed on it, and the other 3 guard behaviour that was already right) and is now fixed. The randomized test gained the operations and invariants that cover them.

- **Fusion ingredients are distinct.** One companion named twice (`companion fuse golem golem confirm`) is refused before anything happens. Before, the same golem counted as two ingredients and its growth was inherited twice.
- **Synchronization ends with ownership.** The synchronization records the character it joined, and `end_sync!` is the one way it ends, on that character. It is called by release, transfer (before the owner changes), fusion, storage, dismissal, defeat, permanent loss, logout, and direct destruction of the entity (`entity_destroyed`).
  - Before, release, transfer and destruction left the old owner with the modifiers, the sense flags and the reference, and damage sharing followed the companion to its new owner.
  - Inside an economy unit that fails, the synchronization comes back with its effects and timer. Release and transfer also restart the companion's other timers when their unit fails.
- **Damage sharing conserves damage.** Sharing moved from an after-the-fact heal (`combat_damage_applied`) into combat's damage application, as a new combat extension hook, `share_damage`.
  - The companion's share is capped at the health it has left, and the owner takes the rest, in one resource transaction. Nothing is restored, so overkill can't become healing.
  - A companion brought to 0 is defeated by combat's own defeat check, which applies its recovery policy.
  - Only the character the synchronization joined, while they still own the companion, shares harm.
- **Temporary control commands, it does not own.** `require_owner!` guards every permanent change in the system and in the commands: equipment, abilities, evolution, devolution, rebirth, ascension, synchronization, training, renaming, storage, restoring, dismissing, trade, lending, release, fusion, augmentation and breeding. A borrower is told the companion isn't theirs. Modes, following, attacking, guarding, scouting, patrols and feeding stay open to them.
- **One capacity check on the final state.** `capacity_after(owner, gain:, lose:, change:)` replaces the per-operation checks. A limit is broken only when the final state is over it and worse than now. It is used by every acquisition, retrieval (no longer refused at the ownership limit for a companion already owned), evolution (the same companion, counted once in its new group), devolution (now checked), fusion (the sources' places freed, the result's group checked), breeding, offers and acceptance, recovery, login and calling back.
  - Found by the randomized test while making this change: a recovering companion was marked active before the check, so a second mount could join. It now waits until there is room.
- **Offers are revalidated.** `transfer_check!` runs when a companion is offered and again inside the unit when the offer is accepted. It checks that the giver still owns it, both players are in the world and in the same room, it can still change hands (not bound, summoned, fighting or untransferable), and the taker has room. A refused acceptance pays nothing.
- **Tests:** a 0.26.0 mount test depended on the vehicle system's unseeded cooperation roll; the companion test support now seeds it. The shared-damage test now uses combat's damage application instead of the removed event path.

## 0.26.0 — Companions, pets and summons

One data-driven framework (`Companions::System`, docs/COMPANIONS.md) for every kind of companion: pets, wild beasts, familiars, summons, spirits, undead, constructs, golems, robots, drones, mercenaries, recruited and rescued NPCs, and rideable companions. A companion is an ordinary world entity (an NPC, or an NPC with a vehicle spec) with companion data of its own. Its statistics, resources, equipment, combat, riding and looks are the existing systems'. No competing NPC, combat, equipment, resource, transformation, mount or appearance system is added. Without definitions the system is dormant.

- **Definitions:** 17 kinds, each a pack DSL method and a global record type:
  - categories (with capacity groups) and templates (with inheritance; not classes);
  - acquisition methods, personalities, growth profiles, care needs, bond profiles, abilities;
  - evolutions, rebirth and ascension, fusion and augmentation, breeding;
  - summons, synchronization, recovery policies, storage, and the policy.
  Validation covers shapes, references and inheritance loops. Hooks: `companion_growth_rule`, `companion_condition`.
- **Statistics:** the eight default statistics (no luck), the companion's own; fixed or rolled per template.
- **Acquisition** (13 methods), each one economy unit:
  - taming with trust over timed, interruptible attempts and bait;
  - capture with tools;
  - eggs that incubate and hatch exactly once;
  - buying from sellers; crafting and manufacture at stations;
  - recruiting, contracts with wages, rescue;
  - quests and staff grants; summoning; breeding.
- **Ownership:** `max_owned`; `max_active` per capacity group; companions that wait when there is no room; transfers with a price; temporary control (`companion lend`); binding; release; ownership history.
- **Care, personality, bond:**
  - optional needs that fall lazily (slower offline and when stabled) and cost obedience and bond when low; feeding and tending;
  - personalities (obedience, following, assisting, fighting style, favourite foods);
  - bond milestones that unlock abilities, modes, synchronization and declared modifiers. Bond is never turned into statistics by itself.
- **Progression:**
  - levels on a formula curve, and fixed or random growth with affinities and caps;
  - training with diminishing returns and limits;
  - abilities (active, passive, cooperative) in slots, learned by requirements or by themselves, active ones as existing combat actions; mastery by use.
- **Evolution:**
  - branching and reversible (prototype, name, layout, appearance template and statistics change; equipment the new body can't wear comes off);
  - rebirth with retained growth and a growth bonus; ascension tiers;
  - fusion and augmentation (transactional); breeding with cooldowns, generation limits, inheritance and mutation, live young or eggs.
- **Behaviour:**
  - modes: passive, defensive, aggressive, protective, support, autonomous, manual, guard, scout, patrol;
  - obedience with refusal cooldowns;
  - following through exits under the same rules as anyone (no passing closed doors);
  - scouting reports; patrols on one timer each.
- **Combat** through a combat extension:
  - player-against-player rules and safe rooms apply between owners;
  - nobody's companion turns on its own side;
  - rewards for a companion's share go to its owner once;
  - abilities add actions;
  - companions take their owner's side by mode on `combat_hostility`;
  - wild calls for help never recruit companions;
  - experience once per defeat.
  Combat gained the extension hooks `owner_of`, `reward_to`, `extra_actions` and `helps?`, and a companion's own combat behavior comes first.
- **Defeat and recovery:** incapacitate, retreat, injury, recall, dismiss, reconstruct, death (or permanent death) and terminate; restoration by NPCs, stations, items and costs.
- **Summoning:** costs, requirements, environment, duration, upkeep, limits, no recursion. Summons are ephemeral (never saved, so a restart can't duplicate them); familiars are called and dismissed by name.
- **Synchronization:** declared modifiers on owner and companion, senses as owner flags, shared harm, cooldowns. Everything is cleaned up on expiry, defeat, storage, dismissal, release and logout, and running ones are restored at boot.
- **Mounts** through the vehicle system's ownership while a template's `mount` condition holds. **Appearance** through flags, props, template `fx` and the summon and dismiss events.
- **Storage:** stables, kennels and workshops with categories, capacity, daily fees and slower care, used where the companion is (nothing teleports). Owners who log out have their companions stowed in a limbo room and back at login or reconnection.
- **Persistence:** companion data is saved with the entity (`"companion"`). The owner index, derived state and modifiers are rebuilt at boot, and pending timers are restarted once each. Ids are entity ids, and companions are never copied.
- **Transactions and events:** every operation that pays, consumes or creates is an economy unit (guarded data and base statistics, spawned entities destroyed, items and resources back). 22 `companion_*` events are published after commit.
- **GMCP:** `Companion.List`, `Status`, `Stats`, `Resources`, `Abilities`, `Equipment`, `Bond`, `Progression` and `Appearance`, to the owner only, coalesced, and only when changed.
- **Commands:**
  - `companions`;
  - `companion` with 46 subcommand words (a few are aliases), irreversible ones asking for `confirm`;
  - `tame` (shared with the vehicle commands), `capture`, `hatch`;
  - staff `companionadmin`.
- **Studio:** a Companions tab: designer; template preview (statistics by level, curve, evolution tree, abilities, bond, care, costs, recovery, slots, appearance); live list. Routes `GET /api/companions/defs`, `POST /api/companions/preview`, `GET /api/companions/live`.
- **Example content:** the `companions` pack and area (see docs/CONTENT_PACKS.md).
- **RPG:** `companion` is a built-in modifier source category.
- **Performance** (measured): 1,000 companions have 0 timers and add nothing to an idle world. A step with 2 followers costs 142 µs (25 µs alone). System start costs 16 ms with 1,000 companions and 198 ms with 5,000.

## 0.25.0 — Universal appearance effects

The equipment appearance effects framework now covers everything that can be described:

- characters and NPCs;
- companions, pets, familiars, summons and constructs;
- mounts;
- vehicles and mechs;
- objects.

It remains one framework, `Appearance::Effects` (docs/EFFECTS.md), now split into a file per responsibility. Each entity has its own effects, independent of its owner, rider or pilot. No pet, evolution or bonding system is added: those are an entity's own state, which conditions read.

- **Entity effects** (`scope: entity`; `wearer` still works). Roles: kind, vehicle category, role flags, pack `effect_role` hooks. Sources:
  - automatic definitions;
  - entity prototypes' appearance `effects`;
  - templates' (species') and transformations' new `fx`;
  - the entity's own added, switched-off, temporary, customized and hidden effects;
  - entity scores.
- **Conditions:** `role`, `template`, `trait`, `feature`, `status` (flags, combat and vehicle states), `powered`, `occupied`, `entity_prop` (a companion's stage or bond, a mount's evolution), `vital`, `motion`.
- **Entity scores:** `appearance_score` with `entities`, from props, resources, transformations, templates, roles, worn items' scores and resonance; thresholds turn on effects.
- **Attachment points** (`attach`, in order: relocation) from:
  - the combat anatomy (lost parts gone, disabled parts damaged);
  - body features and template attribute parts;
  - equipment and component slots.
  Missing, damaged and covered points each have a rule (`when_missing`, `when_damaged`, `when_covered`) and texts of their own. Nothing assumes a humanoid body.
- **Intensity** 1–10 from a score, track, level, prop or resource (`intensity_from`), or the player's choice. `stages` replace texts and colours as it rises.
- **States:** idle, moving, walking, running, the movement mode, flying, swimming, mounted, unmounted, powered, combat, injured, exhausted, summoned and dismissed. They limit when an effect shows (`states`, `not_states`) and choose its words (`state_text`). Only states that definitions name are worked out.
- **Movement and action lines:**
  - `move` phrases join arrival and departure lines per observer, for people, mounts and vehicles, rate-limited;
  - `actions`, `summon` and `dismiss` lines come from combat actions, vehicle modes, power and states, and the `entity_summoned` and `entity_dismissed` events a pet system can publish.
  Words only: no trail is left in the world.
- **Visibility:**
  - observer-specific effects (`visibility: observer` with `observers` conditions);
  - those fooled by a disguise don't see the disguised person's own effects;
  - effects on covered points follow coverage;
  - owners know their companions', mounts' and vehicles' hidden effects;
  - everything else follows the 0.24.1 resolver.
- **Ownership and customization:** owners (vehicle owners, `owner`, `companion_of`, `master` or `bonded_to` props, or a pack's `effect_owner` hook) can:
  - customize colours, style, text, intensity and place;
  - hide effects;
  - put cosmetics on their entities.
  Unlocks can be earned by conditions (`unlock.when`) by the entity that meets them.
- **Events:** every `equipment_effect_*` event is also published as `appearance_effect_*`, with `entity` and `source`; `combined_appearance_effect_changed` is new; entity score events. All are published after commit, as before.
- **GMCP:** `Char.Look` effects carry `intensity`, `part` and `on` (self or equipment); `effect_scores` goes to owners only.
- **Room listings:** vehicles, and riders with their mounts, show their own effects.
- **Commands:**
  - `effects self`;
  - `effects inspect` takes any target (all of it for owners, what you perceive otherwise);
  - customize, hide, show and use work on yourself and your entities, with `intensity` and `place`;
  - staff `apply`, `remove` and `test` work on entities.
- **Studio:** a Scene view and `POST /api/appearance/scene_preview` show several entities together, as described in the Scene entry in docs/STUDIO.md. The effects table lists the entity fields.
- **Example content:** crimson eyes, flaming hooves, drifting shadows, reactor conduits, a radiant halo, a spirit tether, frost steps and a shadow-wolf companion.
- **Persistence:** an entity's own state lives in its existing appearance data. No migration is needed.
- **Performance** (measured): one look at a busy room of 15 entities costs 1.4 ms (0.24 ms without effects); every description there, cached, 0.9 ms. Dependency signatures cover only what definitions read, and a refresh that changes nothing no longer rebuilds an entity's effects. Single-wearer figures: a cached description costs 49 µs, up from 37; an activation check 48 µs, up from 22.

## 0.24.1 — Equipment effects: stabilization

These are fixes for five issues found in a review of 0.24.0's equipment appearance effects. Each was reproduced by a test in `test/unit/test_effects_review.rb` before it was fixed. The report is `docs/reports/0.24.1-effects-fixes.md`.

- **Transformation conditions never matched.** The `transformation` condition compared the transformation *instance's* id (`id`) instead of the transformation's (`tf`), so no effect tied to a transformation ever turned on. It now reads the transformations in force (several at once, ended ones excluded even before their timer). The wearer cache key includes them, and an expiring transformation re-checks effects, so the deactivation is announced once. Instance ids are unchanged.
- **Ground items kept stale environmental effects.** The environment was part of an item's effect cache only when someone carried the item. An item on the ground or in an unowned container kept the effects of the light it was first seen in. The key now uses the room the item is actually in, wherever that is.
- **Item tags and item looks skipped the visibility rules.**
  - Listings and looks ignored senses, darkness, blindness, partial perception and category defaults. Owner-only and hidden effects showed on items nobody carried.
  - One resolver now decides for every path: room, inventory and equipment listings, item looks, character, mount and vehicle descriptions, combat lines, activation messages, `Char.Look` and `Char.Equipment`.
  - Effects that need a sense the owner lacks are no longer listed to the owner either, in `effects`, `effects inspect` or `Char.Equipment`.
  - Studio previews still hear sounds.
- **Stacks merged different cosmetic states.** An item's own appearance state is now part of its stack key, and items with live temporary effects never merge. Ordinary items stack as before. A split gives each part its own copy of the state. Customizing an item of a stack, or putting an unlocked cosmetic on one, now splits that one item off first (undone with a failed unit), so one fee or unlock decorates one item.
- **Temporary effects after a restart.**
  - Only the earliest end per entity got a timer, holders were not primed, timers were duplicated on every application, outlived their items and survived failed units.
  - Now each item or wearer has exactly one timer for its next end. It is set again after every change, cancelled when nothing is left or the entity is destroyed, and set only on commit inside a unit.
  - At startup and at login, holders are primed silently and ended entries are removed.
  - Each deactivation is announced once.
- **Event payloads.** Found by the new randomized test: when an item left its holder (merged into a stack, destroyed), its effect's deactivation was published with `item: nil`, as if it were a wearer effect. A deactivation could then be announced as the wearer's own. Activation and deactivation events now carry `item_id`. Items that leave are deactivated quietly.
- **Performance** (measured): a floor item's tag costs 16.2 µs, up from 10.7 µs (it now checks perception); a customized item's stack key 1.3 µs, up from 0.3 µs; plain stack keys are unchanged. Descriptions, refreshes and activation checks are unchanged within noise.

## 0.24.0 — Equipment appearance effects

A data-driven framework for the visible effects of equipment (docs/EFFECTS.md): flames along an ascended blade, a glow that shows through clothing, runes, an aura when equipment resonates, a mech's reactor glow and hum. It extends the appearance system: effects are appearance records, rendered by the same renderer and filtered by the same perception rules, and they read advancement, sets and resonance from the equipment system without recomputing them. Effects are cosmetic: none changes a statistic, damage, light or anything else that plays.

- **Definitions.** Three new record types (DSL, Studio, `configure_`/`remove_`):
  - `effect_category`: games define their own families;
  - `appearance_effect`: texts for every context, colour names with ANSI codes through a palette, conditions, priority, stacking, exclusive groups, replacements, suppression, temporary overrides, duration, visibility, senses, suppressibility, customization rules, styles, unlocks;
  - `appearance_score`: points from quality, rarity, levels, tiers, sockets, materials, tags, props and resonance, with thresholds that turn on effects.
  All of them are validated, including injection, control characters, unknown codes and nesting.
- **Sources and conditions.** Effects come from prototypes, from an item instance's own state (one sword's change never touches another), from automatic definitions, from score thresholds, and from temporary applications. Conditions cover:
  - the item: rarity, quality, category, tag, material, track levels and tiers, attributes, sockets, condition, durability, broken, props, flags, scores, worn, slot, prototype;
  - the wearer: sets, resonance, abilities, transformations, unlocks, other worn items;
  - the environment: light, weather, outdoors;
  - everything the equipment conditions read;
  - `all`, `any` and `not`, and trusted pack predicates (`effect_condition`).
- **Activation.** Effects turn on and off automatically, never per tick: on equipment refreshes, item changes, appearance changes, moves, environment events, timers and effect operations.
- **Who sees what.** Effects follow light, darkness, distance, blindness, invisibility, vehicle enclosure, senses and clothing coverage. Visibility is `exposed`, `transparent`, `opaque` (with a covered text), `senses`, `audible`, `projected` or `owner`. Text, room lines, listings, activation and combat messages, Studio previews and GMCP share one filter.
- **Text.** Effects appear in descriptions (two at most, then a summary line), examine (all of them), room lines, item looks, inventory, equipment and floor listings (brief tags), activation messages and rate-limited combat lines.
- **Display modes** per observer: full, simple, colour, text and off. Colour mode falls back to words for clients without colour, and every colour is also a word.
- **Mounts, vehicles and mechs.** A vehicle's components carry its effects, independent of its pilot, whose own effects follow the cockpit's enclosure.
- **Customization and unlocks.** Players can choose colours and styles and write their own text (sanitized and bounded), hide effects, and choose a display mode. Cosmetics are unlocked from NPC services, consumable items or advancement. Fees go through economy units.
- **Events**, published only after commit and never for rolled-back changes: `equipment_effect_activated`, `equipment_effect_deactivated`, `equipment_effect_applied`, `equipment_effect_removed`, `equipment_effect_unlocked`, `equipment_effect_customized`, `appearance_score_changed`, `appearance_threshold_reached`, `combined_equipment_effect_changed`.
- **GMCP.** `Char.Look` gains `effects` (only what the observer perceives, without ids). `Char.Equipment` gains each item's own `effects` and visible scores.
- **Commands.** `effects` (alias `cosmetics`): inspect, hide, show, toggle, mode, preview, customize, unlocked, use, remove, learn, buy; staff apply, remove, aura, unlock, test.
- **Studio.** An Equipment effects view in the Appearance tab:
  - definitions;
  - a one-effect previewer for every text in every mode;
  - a fully equipped previewer for NPCs, mounts, vehicles and mechs at chosen advancement levels, with combined effects, modes and GMCP.
  Routes: `POST /api/appearance/effect_preview`, and the appearance preview with `equipped` and item specs.
- **Persistence.** An item's own effect state and a character's unlocks, mode, hidden and temporary effects are saved in existing appearance data. Derived effects are never saved. No migration is needed.
- **Performance** (measured, `bench/effects_bench.rb`):
  - a cached description costs 35 µs, against 19 µs without effects;
  - an equipment refresh costs 105 µs, against 72 µs;
  - an item's cached effects cost 1.2 µs.
  Caches are per item and per wearer, and descriptions are cached per observer.
- **Example pack** `effects`.

### Fixed (review of 0.23.0)

Each was reproduced by a test before its fix (`test/unit/test_advancement_review.rb`):

- Two resources whose overflow converts into each other recursed until the stack overflowed. A conversion back into a resource already in the chain is now refused.
- A pack's `advancement_formula` that raised, or returned a non-finite number, broke every view of the item. It is now skipped, and logged once.
- Resonance and set changes made inside an economy unit that then failed were still announced. Both are now announced on commit, and never during a rollback (new `economy.rolling_back?`).
- Resource amounts are now checked: finite, positive, and at most 10^12.
- A player doing their own advancement work paid themselves a service fee. A service fee now goes to the NPC's shop, or nowhere.
- The scaling memo could serve one item's scaled view to another item with different state.
- An item's used capacity counted the levels of advancement tracks that don't use capacity, so a sword at refinement 14 could take no gem. Found while testing this release.

The Grammar placeholder pattern now allows digits (`{color2}`).

## 0.23.0 — Equipment advancement

A data-driven equipment advancement framework (docs/ADVANCEMENT.md). It extends the 0.13 enhancements rather than adding a competing system: an `enhancement` is an advancement track, levels stay in the item's own state, `enhance` stays the command, and statistic bonuses still flow through the equipment modifiers. Every name, tier, material, currency, resource, limit and formula is content.

- **Tracks.** Optional new enhancement fields:
  - tiers, inline or from a reusable `advancement_schema` (levels per tier, materials, costs, chance, scale, prerequisites, services, failure);
  - formulas (linear, exponential, stepped, table, or a pack's `advancement_formula`) for costs, quantities and chances;
  - progression resource costs, eligibility filters and prerequisites between tracks;
  - services, transfer rules and lifecycle rules.
  The most a track can go is now 1000 levels (was 100).
- **Equipment attribute scaling.** Protection, damage, durability, value, weight, capacity, shield, props and vehicle component data scale with levels:
  - flat additions, percentages that add up (never compound), multipliers, derived properties and item-conditional modifiers;
  - once per view, from base values, only on what the item already has unless a modifier says `create`;
  - never on character statistics.
- **Progression resources** (`advancement_resource`):
  - held by characters, NPCs and vehicles, stored in items and containers (`advancement.store`), granted by consumables (`advancement.grants`);
  - capacity with overflow (refuse, cap, lose, convert), conversions, optional experience conversion from an RPG resource, source restrictions;
  - salvage returns stored resources.
- **Services** (`advancement_service`): NPCs, stations, or qualified players by condition, with fees (to the NPC's shop, to another player, or out of the economy), materials, chance bonuses and level limits.
- **Transfer** of advancement between compatible items: fees, level and resource losses, a cap, source destruction, binding and ownership rules.
- **Resonance** (`resonance_category`):
  - points from worn items (levels, tiers, quality, rarity, category, material, tags, an item's own points, or a pack rule) times slot weights. A two-handed weapon counts both hands, and an item never counts twice;
  - thresholds (cumulative or highest), progressive steps, per-item bonuses, effects and unlocks, minimum items and requirements;
  - derived in the equipment refresh like set bonuses, never saved. Vehicles resonate with their own components.
- **Vehicles and mechs:** advancing components changes the vehicle's own properties and statistics, never the pilot's.
- **Lifecycle:** defined for damage, breaking (`on_break`), repair, other tracks, transformation and reforging (`g.transform_item`, `on_transform`), salvage (`salvage_refund`), sale, trade, drop, collateral, transfer and destruction. Advancement belongs to the item instance; different states never stack; an item holding resources never stacks or splits.
- **Transactions:** every advancement, transfer and resource operation is one economy unit:
  - materials are set aside (new public `economy.set_aside`) and destroyed only on commit;
  - money goes through the ledger; resources, item state and RPG costs are guarded;
  - nested units are savepoints;
  - events are published only after the outermost unit commits. New events: `equipment_advanced`, `advancement_failed`, `advancement_tier_reached`, `advancement_transferred`, `advancement_resource_stored`, `advancement_resource_consumed`, `resonance_changed`, `resonance_threshold_reached`.
- **Fixed** (found by the new randomized test): goods an open economy unit had set aside could be chosen again as materials inside a nested savepoint. When the savepoint failed, the outer unit spent one item less than its committed events said. Crafting's planner now never offers set-aside goods (regression test `test_goods_set_aside_are_not_chosen_again_inside_the_unit`, which fails without the fix).
- **Warnings:** two Ruby warnings under `RUBYOPT=-W2`, present since 0.22.0, are gone (an unused variable in `appearance/physical.rb`, a duplicate `attr_reader` in `economy/ledger.rb`). The full suite again runs without warnings.
- **Commands:**
  - `enhance inspect`, `requirements`, `preview`, `transfer ... [confirm]` and `at <provider>`;
  - `resonance [bonuses]`;
  - `advancement [resources | absorb | deposit | withdraw | convert | experience]`.
  Names and aliases come from `gear.advancement_commands`.
- **Studio:** the Equipment tab's **Advancement** and **Resonance** views (item before and after, costs per level, resonance of items worn together); the four new record types in Definitions with summaries; drafts, publishing, rollback, permissions and validation as for every global record.
- **Example pack** `advancement` with the `forgehall` area.
- **Persistence:** item state `"advr"`, balances in `craft_data["advr"]`; attribute scaling and resonance are derived. Data schema 9 (the migration rewrites nothing; the bump stops an older engine from dropping stored resources).
- **Tests:** 37 new runs in `test_advancement.rb` (26), `test_resonance.rb` (8), `test_advancement_fuzz.rb` (1, randomized) and `test/integration/test_advancement_studio.rb` (2).
  - The full suite: 860 runs, 0 failures, on both reactors.
  - The randomized test passed 100 of 100 seeds (300 steps) and 30 of 30 long runs (1,000 steps) after the fix above; before it, 1 of 20 long runs failed.
  - One existing test changed: `test_migration_to_schema_8` no longer pins the current schema.
- **Performance (measured):** a full refresh of 5 advanced worn items with resonance takes 112 µs (47 µs without advancement); a view rebuild with two scaling tracks 87 µs (45 µs plain; 230 µs the first time for given levels); an advancement 470–500 µs. Without the advancement pack nothing measurable changes against 0.22.2.

## 0.22.2 — Vehicles, sensors and combat follow perception

Two concerns raised after 0.22.1 were confirmed by failing tests, and the audit found four more of the same kind. Each is fixed and tested in `test/unit/test_appearance_visibility_vehicles.rb` (10 tests; all failed before the fixes). Report: [docs/reports/0.22.2-visibility.md](docs/reports/0.22.2-visibility.md).

- **Vehicles bypassed visibility (reported).**
  - Targeting and `all` matched a vehicle in a dark room or flagged hidden by name.
  - The room listing showed hidden vehicles, and showed a vehicle in dim light by its full name.
  - Now vehicles follow perception: unseen ones are neither listed nor targeted, and a shape is "a vehicle" (or its template's `unknown_noun`). You always see the vehicle you are aboard.
- **Combat target details under vague perception (reported).**
  - `Char.Combat`, `combat` status and `consider` gave a shape's condition; `consider` also gave its weapons and injuries.
  - The check ignored distance, so a target a room away counted as clearly seen.
  - Now condition shows only at full sight in the same room. A shape gets position (range band, rooms, direction), as ranged combat needs. Sensors holding a contact give position, not condition. Out of sight is "someone".
- **Sensors (found by the audit).**
  - The contact list showed strangers by their real name, and `lockon`/`gun` matched contacts by it.
  - Now contacts are labelled as the reader sees them ("a life sign" when unseen) and matched by what shows, with numbers (`2.life`). Vehicles keep their type names.
- **Real names elsewhere (found by the audit).**
  - `combat history` named everyone by real name.
  - The vehicle crew list did too, and an offline crew member appeared by character id.
  - `Char.Vehicle`'s `lock` gave the real name, and lock-on messages described a target a room away as if it stood next to you.

Results (measured):

- the full suite: 823 runs, 0 failures, on both reactors;
- a vehicle room listing: about 12 µs more per vehicle (6 vehicles: 15 µs → 85 µs);
- the sensors list: 134 µs → about 180 µs.

## 0.22.1 — Stabilisation: visibility, savepoints, trade rollback, the Studio's Appearance tab

All five reported issues were reproduced by tests before any change; each fix is shown by those tests. The work found more: player-facing replies that named people, and two savepoint coin bugs found by a new fuzz. Full report: [docs/reports/0.22.1-stabilization.md](docs/reports/0.22.1-stabilization.md).

**GMCP visibility and identity correlation (high, confirmed).**
- In dim light, `Char.Look` sent a shape's full short description ("a very tall, red-haired woman").
- References were the same for a person seen fully, as a shape, as a stranger and as someone known, so a client could connect what its player couldn't.
- Every GMCP field is now built at the observer's level of perception (no look at all for someone unperceived).
- References are stable only for people seen fully and recognised. Otherwise they are per sighting and per level of sight.
- A combat target gone from sight is sent as "someone", without condition or direction.
- The GMCP audit of combat, communication, vehicles, equipment and economy found no other field beyond what text shows.

**Targeting under partial visibility (medium, confirmed).**
- A shape in dim light could be targeted by a known name or by its hidden hair colour, and `all` included invisible people.
- Targeting now distinguishes full, vague and none: shapes match only their vague words, and `all`/`all.x`/`2.x` count only those perceived.
- Senses still target normally.
- **Found by the audit:** player-facing replies named the target by their real name, teaching it to anyone who targeted a stranger by their looks. Fixed in give, pay, trade, talk, hire, business sale, loans, combat attack/assist/consider/challenge, and vehicle fire, release and sensor locks.

**Nested savepoints and guarded records (high, confirmed).**
- Guards were tracked for the whole unit, so a nested unit guarding a record (or vehicle ownership, or appearance data) the outer unit had guarded took no copy. If it failed, its changes survived.
- Each savepoint now guards for itself, at any depth, and undo runs newest first, so an outer failure still restores the oldest copy.
- **Found by the new savepoint fuzz** (coins and change):
  - a failed savepoint's restored coins could merge into a stack the outer unit had set aside to spend (lost when it committed);
  - change split off coins made by the outer unit was destroyed on a nested failure (lost), or, once kept, outlived its source when the outer unit failed (created).
- Now stacks set aside by an open unit are never merge targets, and split change rejoins the coins it came from.

**Partial-stack trade rollback (high, confirmed).**
- A refused trade of part of a stack let the returned part merge into the giver's other items before its reservation was restored, so the open trade referenced a destroyed item.
- Now the part stays protected from merging the whole way back, and is reserved again on arrival (not before: a reserved item moving away cancels its trade).
- **Nested refund suppression (confirmed):** a refund made while an outer unit rolled back reset the event suppression, letting the rollback's item moves reach packs. The previous state is now restored.

**The Studio's Appearance tab (medium, confirmed).** The 0.22.0 changelog claimed it, but the front end had none. It is now in `public/studio/studio.js`:
- **Designer** for every appearance record type and the recognition policy, through drafts, publishing and rollback;
- **appearance editor** for NPC, mount, vehicle and mech prototypes and worn items (coverage and cosmetics), via the new prototype field `appearance`, checked when saved;
- **text preview** from a stranger's, an acquaintance's and a discerning acquaintance's points of view, with unsaved changes, layered clothing, disguises, transformations, lit, dim or dark light, and live or draft definitions, reporting validation problems.

The duplicate Economy tab is removed. Its first `viewEconomy` (the shop manager) had been shadowed by the second; it is now the Economy tab's Shops view.

**Tests.**
- New: `test_appearance_visibility.rb` (GMCP and targeting), `test_economy_savepoints.rb` (savepoints, coins, partial-stack trades, event suppression), `test_economy_savepoint_fuzz.rb` (randomized nested units with a record model and every invariant), and `test/integration/test_appearance_studio.rb`. The last runs the real `studio.js` under Node with a small fake DOM (`test/studio_harness.js`) against a real Studio server.
- **Results (measured):**
  - the full suite: 813 runs, 0 failures, on both reactors;
  - the savepoint fuzz: 0 of 100 seeds failed (before the coin fixes, 37 of 40);
  - the finance fuzz: 0 of 30;
  - the command fuzz: 0 of 15.
- **Performance (measured, against 0.22.0):**
  - a GMCP person reference costs 12.5 µs instead of 5 µs (it now checks perception);
  - a look payload 35 µs instead of 29 µs;
  - targeting, listings, name resolution and the economy bench are unchanged within noise.
- `bench/appearance_bench.rb` no longer crashes after printing.
- **Review fixes:**
  - a failed move back in a trade rollback no longer leaves the item unmergeable (tested);
  - two hand-built possessives now use `pn_s`;
  - Studio views that poll clear any previous poll first.

## 0.22.0 — Appearance and identity

A modular appearance and identity system ([docs/APPEARANCE.md](docs/APPEARANCE.md)), pack `appearance`. It is text only, genre-neutral, data-driven and dormant without the pack: without it, every entity is shown by its name, exactly as before.

**Appearance.**
- Attributes are definitions with types (choice, text, number with bands, marks, bool), sections, phrases, short-description ranks, body parts and edit rights (player, creation, staff, none). The pack defines the 19 requested attributes, plus a presentation attribute that picks the noun and pronouns, and attributes for beasts and vehicles.
- Templates inherit and carry defaults, options, ranges, required attributes, anatomical features, formats and data-only validation rules. They apply to species, NPCs, mounts, vehicles and transformations, and are not classes.
- Appearance never reads or changes statistics.

**Anatomy.** Body features (wings, tails, horns, claws, fangs, extra limbs, prosthetics, implants, organs) sit on the existing anatomy:
- missing parts come from combat's lost parts, and damaged ones from injuries;
- replaced, concealed and transformed parts come from features, coverage and transformations.

No second anatomy is kept.

**Descriptions.**
- Short, room, look and examine text is generated per observer.
- Modes: generated, custom or hybrid (authored text is hidden while a disguise hides who someone is).
- Grammar handles missing attributes, pronoun and verb agreement, merged phrases ("long silver hair worn in a braid"), no repetition, and a length limit cut at a sentence. The brief's example reads as written: "Varek is a tall, broad-shouldered man with silver hair and pale blue eyes. … A scar runs across his left cheek. He wears a weathered black coat over a reinforced leather vest. His right hand is replaced by a mechanical prosthetic."

**Clothing layers.**
- Items have a worn description, layer, coverage, transparency, visibility (visible, hidden, concealable), concealed attributes, open or closed state, material, colours, condition-dependent text, adjectives ("masked", "heavily armored") and a disguise.
- Everything else comes from the equipment system.
- Outer layers hide what they cover: a closed coat hides a vest and a sheathed dagger, a helmet hides hair and face, and armour over face and chest makes "a figure" (with "they").
- Hidden items never show in look, examine, inspect, listings or GMCP.

**Identity.**
- Internal id, actual name, presented persona and per-observer recognition are separate.
- Modes are `names` (traditional) and `introductions` (strangers shown by their looks).
- Commands: `introduce self [as <alias>] [to <someone>]`, `remember`, `forget`, `recognize`, `identities`.
- Records are kept per observer, by persona id, so renames don't break them.
- Text names people through person references, resolved for each reader as their output is written, in text and GMCP alike. Movement, speech, emotes, socials, combat narration, NPC routines, mounting, boarding and trade all use them.
- Targeting matches people by what the actor sees: a real name never learned matches nothing.
- Player input can't forge a reference.

**Disguises.**
- Worn disguises (masks, helmets, hoods, wigs) and applied ones (makeup, prosthetics, voice modulators, illusions, abilities, devices) have kits, requirements, attribute choices and expiry.
- Seeing through a disguise is by sense, by one passive check per observer from the game's own statistics, by `recognize` after a cooldown, or by watching it go on.
- A failed check reveals nothing.
- Introducing yourself masked teaches the mask's name.

**Transformations.** Layered overlays (vampirism, wolf shape, demonic taint, mutation, cybernetic conversion, polymorph) with priorities, conflict groups (replace, refuse, stack), expiry that survives restarts and full restoration. They grant senses and change recognition. Mechanical effects stay with their systems, through the events.

**Modifications.** Haircuts, dye, restyling, tattoos, piercings, scars, ageing, prosthetics, implants, glamours and corruption go through one path:
- they come from NPC services, items, quests, crafting, abilities, the environment or staff;
- each has requirements, sources, permissions, permanent or temporary duration, and validation;
- costs are charged in the same economy unit as the change.

**Visibility.** Darkness, dim light, weather and distance, blindness (a flag or a blinding combat state), invisibility, hiding (a flag or combat's hidden state, with a spot check), vehicle enclosure (open, windowed, tinted, sealed) and senses (darkvision, thermal, truesight, scent, sensors) are decided in one place, which every name, description, listing, target and client message asks.

**Visible conditions** come from combat (injuries, bleeding, disabled limbs, states), resources (health, stamina), the weather and flags, one per group.

**Mounts, vehicles, mechs.**
- They have separate profiles (chassis, colour scheme, paint, decals, insignia, markings; species, size, coat).
- Their components, weapons and damage come from their systems.
- Pilot and vehicle never share appearance.
- Occupants are seen as the enclosure and the observer's senses allow.

**Commands.** `appearance` (set, options, done, open/close, services, order, preview, and `for <someone> …` for staff, audited, builders for NPCs and admins for players), `describe`, `visible`, `introduce`, `remember`, `forget`, `recognize`, `identities`, `disguise`, `undisguise`. `look`, `examine` and `inspect` (which now also inspects people) render through the system, and `who` can hide names.

**Builders.** Eight record types in the Studio, an Appearance tab with a preview (a prototype or unsaved data, wearing chosen items, as a stranger and as an acquaintance see it), prototype `appearance` data for NPCs, vehicles and worn items, and pack hooks for validators, conditions and detection.

**Events.** `appearance_changed`, `description_changed`, `identity_introduced`, `identity_recognized`, `identity_forgotten`, `disguise_applied`, `disguise_removed`, `disguise_detected`, `transformation_applied`, `transformation_removed`, `body_feature_changed`, `equipment_visibility_changed`. Inside an economy unit, appearance data is restored if the unit fails, and the events wait for it (or are dropped).

**GMCP.** `Char.Appearance`, `Room.Occupants`, `Char.Look`, with opaque references per observer and persona. Existing messages naming people (`Comm.Channel.Text`, `Char.Combat`, `Char.Vehicle`, `Economy.Trade`) now carry person references, resolved per reader.

**Persistence.** `appearance` in character, NPC and vehicle files (format 1), and cosmetic item state in item properties. Older entities get template defaults and keep their descriptions; nothing is created by reading.

**Performance, measured** (`bench/appearance_bench.rb`, median of three runs, 20 people):

| Operation | First build | After optimisation |
|---|---|---|
| a name | 70 µs | 7–8 µs |
| a 20-person room listing | 2.2–2.5 ms | 0.33–0.38 ms |
| a message resolved for 50 readers | 3.4–3.7 ms | 0.59–0.63 ms |
| a line with no reference | – | 0.1 µs |

**Engine changes.**
- `Targeting` matches as the command's actor sees.
- `Session#write`, `Session#gmcp` and `Character#send_text` resolve person references, and `ANSI.clean_input` removes their characters.
- `Entity#pn`/`#pn_s`; `World#appearance`; prototype field `appearance`.
- Gear's `inspect` also inspects people.
- Combat, vehicle, economy and command messages use person references.

**Tests.** There are 3 new test files: 67 tests and 611 assertions. The full suite is 786 runs, 0 failures, on both reactors. The work found and fixed two regressions in existing code: `inspect` was briefly shadowed by a duplicate command (now merged), and one combat line wrongly gave a definition a person reference. See [docs/reports/0.22.0-appearance.md](docs/reports/0.22.0-appearance.md).

## 0.21.7 — Nested units are savepoints; partial stacks put back

Both reported findings were checked. Both were real, and the second was worse than reported.

**Partial-stack rollback (medium, confirmed).** Part of a stack split off inside a unit and given to someone already holding the same goods merged into their stack inside the unit. The rollback then found the part gone and skipped it. Measured before the fix: a failed unit that took 2 of 5 stored apples out of a warehouse left the player with 3 (1 + 2) and storage with 3, so the player kept 2 for free and the fee went back. Now a part split off in a unit (`vault.split`) joins no stack until the unit succeeds. After the fix: 1 held, 5 stored. Market sales, storing, trade offers and cancels split partial stacks too; they were probed and already rolled back correctly.

**Nested units (medium reported; high as measured).** A nested `atomic` joined the outer unit, so when an inner failure was rescued, nothing it had done was undone, and the outer unit committed the half-finished work. Its events also reached packs. Measured before the fix: a trade refused inside a larger unit had already paid Bram Cy's 100 crowns (90 after the fee), given Cy Bram's 3 apples, and told packs about the apple move, while reporting `:refused` with the trade still open. Now a nested unit is a savepoint in both the ledger and the economy unit. An inner failure puts back its own money, coins, records and goods, drops the events and messages it queued (putting things back is heard by no pack), and leaves the outer unit's work to stand or fall with it.

**Trades ended inside a unit.** The leftover return from 0.21.6 now covers a trade completed inside a larger unit that then fails, not only a cancelled one. Its money and holds go back, and its goods go back into their stacks rather than staying reserved for a trade that no longer exists.

**Cost (measured, 3 runs each).** A nested unit now copies the ledger's small per-currency counters and marks the unit's lists. An empty outer and nested pair went from 3.6-3.7 µs to 6.9-9.4 µs, so each nested unit costs about 3.5-5 µs more. A unit with no nesting is unchanged. Next to a payment (8k-17k per second, measured in stage 4), this is an estimated few per cent at most for units that nest.

**Tests.** There are 3 new regression tests (each fails on 0.21.6), for 719 runs on both reactors. The finance fuzz passed 30 more seeds (700-729).

## 0.21.6 — Trade rollback, legacy loans, release checks

The three reported findings were checked; all three were real, and the first was worse than reported. A fourth bug turned up in the fuzz.

**A refused trade could give items away (high, worse than reported).** Item moves inside the trade's unit were deferred for packs, but the trade put its items back by hand after the unit had failed, so packs heard items return that they never saw leave. Worse: a stackable item offered to someone holding the same kind merged into their stack inside the unit, and a refused trade then left it there. Measured before the fix: Bram 3 apples and Cy 2 became Bram 0, Cy 5. Now the putting back is the unit's own `on_rollback`, and stacks join only when the unit succeeds. A refused trade leaves Bram 3 and Cy 2, and packs hear nothing.

**Unsecured legacy loans took collateral (medium).** `bank pledge` accepted collateral for a loan migrated from 0.21.0 as unsecured, whose default branch never returned or seized it. Collateral is now refused for these loans, and their default also returns anything already pledged (a safety net for loans saved in between).

**Release didn't check the collateral was still held (medium).** A release now checks that the item exists and sits in that loan's escrow, that the money is in the loan's escrow, and that the vehicle still carries the loan's lien, before delivering anything.

**Trade money stuck after a failed unit (medium, found by the fuzz).** A trade cancelled inside an economy unit (an actor moved during one) refunded its escrow and ended. If the unit then failed, its rollback put the money back into an escrow whose trade no longer existed, until the owner logged in again. Now the refund is made again after a rollback, holds included.

**Tests.** There are 4 new regression tests (each fails without its fix), for 716 runs on both reactors. The finance fuzz now counts apples (conservation), has business owners trade their businesses, and pledges an offered business mid-trade so that trades are refused. 60 seeds were run with no failures. The fourth bug failed 3 of 40 seeds before its fix.

## 0.21.5 — Collateral management, loan migration, item events held for packs

The four outstanding items, checked and done.

**Loans saved by older versions** ([docs/ECONOMY.md](docs/ECONOMY.md#banks-run-by-players)). There was no migration, and two problems were confirmed:
- a 0.21.0 offer had no `secured`, so taking it raised an error;
- goods pledged under 0.21.1-0.21.2 were saved without their value, counted as nothing, so fully secured loans got margin calls and fell due after the grace period.

`businesses.json` now has format 2. Format 1 is brought up to date once at load:
- offers get today's collateral requirement;
- active unsecured loans stay unsecured (`legacy`) and default as they did;
- pledged goods are valued again;
- every loan gets a collateral basis.

`defaulted` loans can be repaid and forgiven again.

**Item events held for packs during transactions.** Escrow moves, coins and trades inside an economy unit published `transferred`, `entity_spawned`, `entity_destroying` and `entity_destroyed` at once, so a pack's hook heard moves that a failed unit then undid.
- Pack hooks are now `transactional` subscriptions. Inside a unit these events reach them only once it succeeds, in order (a coin made and merged away as the unit finishes is heard made, then gone), and not at all if it fails, including the moves that put things back.
- Engine subscribers (stacking, reservations) still hear them at once.
- `EventBus#subscribe(..., transactional:)` and `EventBus#hold`.

**Collateral after partial repayments.** A loan's collateral basis is `loan` (all of it until repaid, as before) or `outstanding` (in proportion to what is still owed). It comes from policy `business.collateral_basis` or the offer (`business lend ... basis outstanding`), and is fixed with the loan. Margin calls, the stripping line and releases use it.

**More collateral, and some back.**
- `bank pledge <loan> ...` adds collateral to an active loan and clears a margin call it answers.
- `bank release <loan> <thing | amount>` returns what isn't needed (refused below the requirement).
- `business release <loan> <thing | amount>` lets the bank give back anything, lifting liens.
- Events `economy_loan_pledged` and `economy_loan_released`.

**Tests**: 4 new:
- a margin call answered, then releases (refused below the line);
- bank releases;
- the outstanding and loan bases, and the policy default;
- a format-1 file rewritten as the old versions left it, then loaded, migrated, kept from false margin calls, the unsecured loan defaulting;
- pack hooks hearing item events only for units that succeed, in order.

The finance fuzz now also pledges more, releases (borrower and bank) and offers outstanding-basis loans: clean over 40 seeds, with 7 to 10 top-ups and 3 to 4 releases a run. The leak scenario pledges and releases every round. Full suite 712 runs, no failures, on both reactors.

## 0.21.4 — Economy audit: escrow, tolls, a finance fuzz

A second audit of the economy, aimed at what 0.21 added (player banks, secured loans, liens, tolls, the trade and rollback changes).

**Fixed**
- **Escrow could be emptied by its owner (serious).** Escrow accounts belong to whoever paid into them, and `bank transfer` only checked ownership. So a player could move out the money behind their own buy orders, bids, shipment fees, contract deposits or a loan's pledged money, leaving the order or pledge with nothing behind it. `bank transfer ... to <account>` could also push money into any account, someone's escrow or `sys:issuer` included. Players now act only on bank accounts: they can see escrow, purses, tills, treasuries and system accounts, but can't withdraw, transfer, share or close them, and transfers reach only bank accounts (or players).
- **Fleeing skipped tolls.** Moving through an exit in a fight (fleeing, pursuing) doesn't stop at the gate, so a toll was never charged. It is now charged on arrival. Whoever can't pay slips through, told so, and `economy_toll_evaded` lets a game react; a fight isn't blocked by a gate.
- A test was too strict: the escrow storeroom, created on first use inside a unit that then failed, was counted as left behind (it is made once and kept). The aborted-unit check in the services fuzz counts items.

**Tests**: 
- **A new randomized finance run** (`test_economy_finance_fuzz.rb`, 400 steps). It covers bank deposits and withdrawals, terms and interest; loans offered, taken with random pledges (goods, money, vehicles, businesses, duplicates), repaid (sometimes in the wrong currency), forgiven, falling due, margin calls and foreclosures; stripping attempts; trades with vehicles and businesses; standing sales; destroyed collateral and staff overrides; tolls walking and fleeing; closures; aborted units; time passing.
  - Every 10 steps it checks ledger, coins, escrow, liens, duplicates and every loan's pledge (active loans hold all of it, finished ones none), and ends with a restart that must reproduce the finances.
  - About 20 to 25 loans and 4 to 9 foreclosures a run. Clean over 65 seeds (and 16 more before it was tuned toward loans).
- Regression tests for the escrow and flee findings.
- The command fuzz now also tries escrow, purse, treasury and system account ids and transfers between them, and checks that buy orders stay fully held.
- The four older randomized runs over 25 more seeds each: clean (apart from the over-strict check above).
- Full suite 708 runs, no failures, on both reactors.

## 0.21.3 — Collateral review: fixes

All six findings of a review of 0.21.2 were confirmed and fixed, each with a test (`test/unit/test_economy_collateral_review.rb`).

**Fixed**
- **Duplicate collateral.** The same business, vehicle or item could be pledged several times in one loan and counted each time (a business worth 800 counted as 2,400). Each thing is now pledged once. Pledged money is checked as a total: two pledges of 6,000 from 10,000 carried used to pass one at a time.
- **Trades changed ownership outside their unit.** Vehicles and businesses changed hands after the money and items had moved and committed. A business pledged after being offered was refused at that point, so the buyer had paid and got nothing. Ownership now moves inside the trade's unit, so a late refusal moves nothing, money included. `trades.accept` also returned `:done` for a refused trade; it now returns `:refused`.
- **Stripping a pledged business.** Its owner could withdraw its money or unstock its goods after pledging it. Now:
  - a pledged business can't pay out (withdraw, dividend, unstock) what would take its loan's collateral below what it must be worth;
  - collateral is valued as it stands (vehicles and businesses now, escrowed goods and money as pledged);
  - a loan that falls short gets a margin call (`economy_loan_margin_call`) and falls due after `business.margin_grace` hours (24; `-1` only warns).
- **Repayment currency.** `bank repay` dropped the currency it parsed: `bank repay ln1 5 credits` on a crowns loan repaid 5 copper bits. A repayment in another currency is now refused.
- **Vehicle rollback.** A failed pledge or foreclosure restored a vehicle's owner and lien but not its history, and published vehicle events before the step succeeded. Units now guard a vehicle's ownership and history together (`economy.guard_vehicle`); vehicle events and ownership audit lines raised inside a unit wait for it, and are dropped if it fails.
- **Staff could clear a lien.** `clear_owner` deleted a pledged vehicle's ownership, lien included. Both `clear_owner` and `set_owner` now refuse a pledged vehicle without `force:`. The staff command needs an explicit `override` (`vehicleadmin owner <id> <player|none> override`), which is audited, written into the vehicle's history, and recorded on the loan as collateral lost.
- Rolled-back records are restored in place: nested records (a loan inside its bank) keep their identity instead of being replaced by copies that callers don't hold.

**Tests**: 6 new, one per finding (including a foreclosure made to fail part-way, after which the jeep's owner, lien and history are exactly as before and no owner change was announced). Full suite 705 runs, no failures, on both reactors.

## 0.21.2 — Vehicles and businesses as collateral

**New** ([docs/ECONOMY.md](docs/ECONOMY.md#banks-run-by-players))
- **A loan from a player bank can be secured by vehicles and businesses**, alongside goods and money: `bank borrow <loan> pledging vehicle jeep, business Bram's Goods, 3 gold`.
  - **A vehicle** is valued at what a dealer would give for it (price, dealer factor, condition); it must be wholly the borrower's and at the bank.
  - **A business** is valued at its money plus its appraised stock; it must be wholly the borrower's, and not the lending bank.
- **Liens.** Pledged vehicles and businesses stay with the borrower and keep working (driven, trading), but can't change hands. Refused while the lien stands:
  - vehicles: `transfer`, dealer sales, sharing, co-ownership, trade offers, any change of owner;
  - businesses: standing sales, `trade offer business`, `business transfer`, share changes, closing (including closing by itself).
  - Repaid or forgiven, the lien is lifted. Foreclosed, the vehicles and businesses pass to the bank's largest owner, with whatever the business holds.
- Pledging, lifting and seizing are part of the loan's settlement steps and are undone with them: a borrow refused inside its unit leaves no lien. The escrow audit reports a lien whose loan is over.
- Vehicle API: `lien`, `set_lien`, `lift_lien`, `trade_in_value`; `set_owner(..., force:)` for the lender ([docs/VEHICLES.md](docs/VEHICLES.md)).

**Tests**: 3 new:
- a vehicle under a lien: refused in a frozen unit with no lien left; still drivable; transfer, owner change, co-owning and trade refused; lifted when repaid, then transferable;
- a foreclosure taking a pledged jeep and business (the business refusing sale, gift, share change, closing and trade while pledged, and trading on meanwhile);
- the audit finding a lien without a loan.

The leak scenario pledges a jeep every round. Full suite 699 runs, no failures, on both reactors.

## 0.21.1 — Player bank loans are secured by collateral

**Changed** ([docs/ECONOMY.md](docs/ECONOMY.md#banks-run-by-players))
- **Every loan from a player bank is secured; unsecured lending is gone.**
  - **The offer** names what the pledge must be worth: at least `collateral` percent of the loan (policy `business.collateral`, 100 by default), or more with `business lend ... secured <value>`.
  - **Borrowing:** the borrower pledges goods and/or money with `bank borrow <loan> pledging <goods or money>[, ...]`. Goods are appraised at what they are worth there (never a shop's asking price), money at face value. Bound and no-trade goods can't be pledged.
  - **Escrow:** the pledge waits in escrow, untouchable.
  - **Repaid or forgiven:** the pledge comes back.
  - **Due unpaid:** what is owed comes from the borrower's accounts at the bank first. If that isn't enough, the loan is **foreclosed**: the bank takes the pledged money (up to what is owed) and the pledged goods (into its stock), and the foreclosure goes on the borrower's record for every lender. Unpaid unsecured "defaults" no longer exist.
- `bank loans` and `business loans` show each loan's collateral; `bank accounts` shows pledged money. Event `economy_loan_foreclosed` (with what was seized) replaces `economy_loan_defaulted`; `economy_loan_taken` carries the collateral's worth.
- The escrow audit knows pledges: collateral held for a live loan is not an orphan, and collateral left behind by a loan that is over is reported.

**Tests**: the loan tests are rewritten for secured lending:
- refused without a pledge or with too little;
- a pledge of goods and money held in escrow, then returned in full on repayment;
- a due loan repaid from the borrower's deposits, its pledge waiting at the bank;
- a foreclosure that keeps the goods and money and records it;
- bound, no-trade, wrong-currency and short pledges refused;
- forgiving returns the pledge;
- closing waits for loans.

The real-server test pledges, borrows, repays after a SIGKILL and gets the pledge back. The leak scenario pledges and redeems every round. Full suite 696 runs, no failures, on both reactors.

## 0.21.0 — Banks run by players; tolls; freight costs in prices

**New** ([docs/ECONOMY.md](docs/ECONOMY.md))
- **Banks run by players.** A business of the kind `bank` is a bank at its premises, open while someone minds it, used with the usual `bank open`, `deposit`, `withdraw` and `bank transfer`.
  - **Terms:** owners set them with `business bank`: interest a year, a maintenance fee, a deposit fee, a daily withdrawal limit, currencies.
  - **Deposits** stay in the depositors' own accounts; the owners can't spend them.
  - **Fees and interest:** fees go to the business, and interest is paid from the business's own money, never created. What it can't pay is owed, and paid first next time.
  - **Loans** of its own money: `business lend`, then `bank borrow` and `bank repay` at the bank, plus `business loans` and `business forgive`. When a loan falls due, what is owed is taken from the borrower's accounts at that bank, and the rest is a **default** on the borrower's record, shown to every lender.
  - **Selling** a bank keeps its depositors and loans. **Closing** one waits for active loans, then pays every depositor back, in the same all-or-nothing unit as the rest of the closure.
- **Tolls**, a new definition kind (`toll`): fixed charges for entering rooms or passing exits, on foot and/or by vehicle (the driver pays), into a treasury, with classless exemptions. A mover who can't pay is turned back. Tolls are checked after every other rule about the move, so a move refused anyway costs nothing. Trade routes list the tolls on their way, and caravans pay them. In the Studio's Economy tab like every other definition.
- **Freight costs in prices.** Each unit a caravan brings carries its landed cost: price, margin, and its share of the trip's cost and tolls. The destination shop keeps an average over its stock and never asks less while it holds the goods. A toll raised on a road shows in the shelf price at the far end. `economy_policy logistics: { tolls:, landed_costs: }` turn them off.
- **Example pack:** the harbour lane toll (2 copper bits on foot or by cart, couriers with `flag:harbor_pass` free), paid by the fish cart too.
- Events `economy_toll_paid`, `economy_loan_taken`, `economy_loan_repaid`, `economy_loan_defaulted`; GMCP `Economy.Business` carries a bank's terms and loans.

**Fixed**
- **A caravan with nothing to carry still paid its trip cost**, which was destroyed before the goods were counted. Departure is now planned, then paid and loaded in one unit.
- `trade_route` docs said `keep` was the destination's level; it is what the source keeps.

**Tests**: 8 new: a player bank's deposits, fees and interest (no new money: the issued supply is unchanged), owed interest, and the bank closing when nobody minds it; loans repaid, taken when due, defaulted and on record, and closing a bank that has depositors; a bank sold with its depositors; the lane toll on foot (paid, turned back, exempt, NPCs free); by vehicle; caravans paying tolls, with the landed cost in the shelf price; a caravan with nothing to carry; and, on a real server, a player bank with a deposit and a loan through SIGKILL, then the toll over telnet. The leak scenario now also runs a bank (a deposit, a loan borrowed and repaid, closing) and a toll every round (clean at 12 and 30 rounds). The four randomized economy runs, over 20 more seeds each: clean. Full suite 694 runs, no failures, on both reactors.

## 0.20.3 — Economy transactions: all or nothing, events after commit, settlement steps

From a review of the economy's transaction guarantees.

**Fixed**
- **A business closure could stop part-way.** If a step was refused (a frozen account, say), closing could already have cancelled auctions and moved goods. Closing now happens in one unit that also undoes goods and records, and production stops only after it has succeeded. A refused closure changes nothing (tested with a frozen account, auctions with bids, stock, warehouse goods and a running facility).
- **Units now undo more than money.** A failed `economy.atomic` restored accounts and coins but not:
  - goods moved in escrow, now undone: put in, handed out, re-filed, and parts split off escrowed stacks;
  - the records it changed, now undone: listings, contracts, shipments, businesses, and their history lines.
  Goods handed to someone inside a unit join their stacks only when it succeeds.
- **Economy events and messages went out before the unit finished.** A quest or faction could react to a payment that was then rolled back. Events (`economy_transaction`, `economy_market_*`, `economy_contract_*`, ...), messages about money and goods, and `Economy.Notice` now wait for the outermost unit to succeed, and are dropped if it fails. New hooks: `economy.after_commit`, `economy.on_rollback`, `economy.guard(record)`.
- **Change coins could be created on rollback.** Within one unit, a payment gave change and a second payment split a coin off that change. If the unit then failed, the split coin was put back into the purse instead of being removed with the change, adding coins from nothing.

**New**
- **Settlement steps.** Each step of a contract (every wage period, completion), shipment (delivery, failure) and auction (settlement) runs at most once through `economy.settle_once(record, step)`. The record keeps its settled steps, saved with the money, so this doesn't depend on the ledger's bounded idempotency window. Every transaction a step makes names it in its meta (`settlement`).
- A start-up warning when `storage.durable_ack` is off: acknowledged payments could then be lost in a crash.

**Checked, not changed**
- **"Acknowledged transactions can be lost before the next snapshot."** Not so with `storage.durable_ack`, which is on by default: a reply about money is held until the snapshot holding it is on disk. A new real-server test pays, deposits and SIGKILLs the server the moment each reply arrives, three times over, and every acknowledged change survives. With `durable_ack` off, the same test loses them, which is why there is now a warning.

**Not in this release**: banks run as player businesses, and tolls with transport costs feeding regional prices (see [What is not done yet](docs/ECONOMY.md#what-is-not-done-yet)).

**Tests**: 5 new: a refused closure changes nothing; a failed unit restores listings, escrow and stacks; events and messages follow the unit; each step of a long contract settles once; acknowledged money survives an immediate SIGKILL (real server). The randomized services run now also aborts units after market business and checks that listings, escrow, money, items and entities are exactly as before. The four randomized economy runs were run over 30 more seeds each (120 runs, clean). Full suite 686 runs, no failures, on both reactors.

## 0.20.2 — Closing and selling player businesses

**New** ([docs/ECONOMY.md](docs/ECONOMY.md#businesses))
- **Closing a business**: `business close` (a preview), then `business close confirm`, by an owner of at least `close_share` percent (51 by default). Production stops, its marketplace's auctions and orders are cancelled (goods and bids go back), storage owed at warehouses is paid, the money is shared out among the owners by their shares, and the stock and warehouse goods go to whoever closes it (into their hands at the premises, else to collect). Staff are let go; the account and stockroom are removed. It can't close while carrying shipments.
- **Closing by itself**: with `economy_policy business: { close_unpaid: N }`, after N payroll periods in a row without paying its upkeep or taxes (the owners are warned each time); its goods go to the largest owner.
- **A standing sale offer**: `business sell <price> [to <player>]` (sole owner), `business sell off`, `business forsale`, and `business buy <name>` at the premises, the seller there or not. Everything goes with it: account, stock, staff, facilities. Any change of ownership withdraws the offer. (Face-to-face sales in a `trade` work as before.)
- GMCP `Economy.Business` carries a sale offer (to whoever may take it, and to the owners). Events `economy_business_offered` and `economy_business_closed`.

**Fixed**
- **Items duplicated out of escrow.** When escrow handed a stack to someone already holding the same stack (buying part of a market listing, collecting, taking from a warehouse, a cancelled listing coming back), the transfer joined it to their stack and escrow then joined it a second time: buying 2 apples into a pile of 2 gave 6. A stack merge now does nothing for an item that has already been merged away.
- **Shipments failed when the carrier held the same goods.** Loading joined the shipper's goods to the carrier's own stack, so the shipment looked lost and failed, and the carrier kept the goods. Lent goods (shipments, rentals, repairs) are bound before they move, so they never join a stack.
- **Coin money paid while a player was away couldn't be spent.** Dividends and wages in a coin-only currency (crowns) went to the purse account, which coin currencies never spend from. Players in the game are now paid in coin, and coin money waiting in a purse becomes coins when its owner arrives.
- An auction house that switched its marketplace off (`business auction off`) left its open auctions with no market to settle in: they are cancelled now, goods and bids returned.
- A rolled-back transaction that had closed an account restored the account but not its owner's index; closed accounts left empty owner entries behind.
- Freight paid to a carrier's business that no longer exists goes to the carrier.

**Tests**: 7 new: closing (shares, stock, warehouse goods, production, auctions with bids, the account and stockroom removed, minority owners refused), closing waiting for shipments, a standing sale (private offers, stale offers), closing by itself after unpaid periods, an auction house stopping, goods out of escrow into a stack counted once (warehouse, market, cancelled listing, collection, trade, shipment), and coin money paid while away. The leak scenario now founds, stocks, sells and closes a business every round. Full suite 681 runs, no failures, on both reactors.

## 0.20.1 — Economy audit: bugs, errors and leaks

An audit of the economy: a leak scenario, a fuzz of every economy command with odd input, 60 more seeds of each randomized economy run (240 runs, all clean), and a code review.

**Fixed**
- **Shipments bypassed item binding.** A bound or no-trade item could be shipped to another player, and loading it replaced its binding (taken off entirely on delivery). Bound items can't be shipped now; no-trade items only to yourself.
- **A number that wasn't a listed number picked the last thing.** `warehouse take 0` (or `take x`) took the last stored item; the same for `buyback`, `business unstock`/`price`, `business facility remove`, `order cancel`, and taking back or looking at a trade offer. Only 1 to the list's length picks anything now.
- **`buy 99999999999999999999` raised an error** (a number too big for an array index), as did `get 99999999999999999999.sword` and other counted targets anywhere in the game; they now match nothing.
- **A shipment whose loading was cut short** (a full hold) couldn't be finished: the rest stayed in escrow and the shipment could only fail. `freight load` takes the rest.
- **Production runs that failed after starting to prepare** still drew the region's resources and paid running costs. Costs, the operator's money and the job now go together or not at all, and resources are drawn only once the job has started.
- **Leaks and growth**: the hourly issue-limit counters kept up to 512 old hours and were copied in every transaction (now only the last two hours are kept); finished shipments and contracts had no count limit (now at most 2,000 each, besides the 7 and 30 days); wallet updates kept closed connections until the next wallet change; per-seller listing counts kept sellers with none.
- **Rolling back a transaction** looked through every remembered operation id to forget its own; now it forgets just its own.
- Produced goods now join identical stacks in a facility's storeroom.

**Tests**: 9 new: a leak scenario of whole economy rounds (payments, shops, the market boards, auctions, buy orders, trades, contracts, warehouses, freight, collections, logouts) with production running, checking that nothing removed stays alive and no collection grows (clean at 12 and 40 rounds); every economy command with odd input (about 42,000 lines, as a player and as staff, over 6 seeds); and one regression test for each bug above. The leak checks are shared in `test/leak_support.rb`. Full suite 674 runs, no failures, on both reactors.

## 0.20.0 — Economy: production, logistics, Studio, protocols (stage 4 of 4, release)

The economy is complete: stages 1–3 (0.20.0.pre1–pre3, below) plus this stage. Built on 0.15.8 and benchmarked against it.

**New** ([docs/ECONOMY.md](docs/ECONOMY.md))
- **Production facilities**: a room, an operator NPC, recipes or a vehicle blueprint, a schedule, working hours, storage, source and supplied shops, running costs. Runs go through the existing crafting and vehicle-construction systems (no second crafting system). Extraction and farming draw on a region's `resources` and run dry when overworked. Player businesses add facilities of their own (`business facility`).
- **Warehouses**: per-owner (player or business) storage spaces in the vault, with daily fees into a treasury.
- **Freight**: shipments with fees, carrier deposits, deadlines and insurance; goods bound to the carrier in transit and loadable into vehicles; delivery into a warehouse space or a collection; late, lost, stolen and destroyed goods handled by policy; transport businesses paid into their account. Commands `shipment`, `freight`, `warehouse`, `facility`.
- **Trade routes**: NPC caravans moving stock between shops, paid till to till, with travel time, capacity and risk.
- **Studio Economy tab**: every economy definition as a record (kept apart from balances), a quote and currency preview against live or draft definitions, and live figures for admins.
- **GMCP**: `Economy.Shop`, `Economy.Trade`, `Economy.Market`, `Economy.Business`, `Economy.Shipment`, `Economy.Notice`, each to the player concerned only (`Char.Wallet` from stage 1).
- **Staff tools**: `ledger escrow`, `anomalies`, `duplicates`, `reconcile`, `market`, `facilities`, `shipments`.
- **Shortcuts**: `shop`, `offer`, `accept`, `cancel`, `bid`, `buyout`, `stock`, `price`, `payroll`.
- **Integration interfaces** for systems not built here (factions, territory, housing, skills, quests, transformation): classless `requires` with `economy_requirement`, `production` and `freight` formulas, premises checks, contract conditions, events.
- **Example pack**: a farm → mill → bakery chain, a warehouse with insured freight, a fish-cart trade route.

**Performance**: `bench/economy.rb` measures small, medium and large economies on 0.15.8 and on 0.20.0 with the economy pack off and on. Ledger snapshots of touched accounts no longer use Marshal; the shard index, pricing settings and stockroom keys are cached; player lookups by id are O(1); sealed history is serialized once. Results and the comparison are in [docs/ECONOMY.md](docs/ECONOMY.md#performance).

**Fixed**
- A TERM signal that arrived while the server was still booting (or restoring a copyover) killed it with an unhandled `SignalException` instead of shutting it down cleanly: signal handlers are now installed at the start of boot. Seen once as an intermittent failure of a copyover test.
- Production listened for a `constructed` event; vehicles publish `vehicle_constructed`.
- The new freight integration test waited on a stale prompt and could send `deliver` before an admin's `transfer` had moved the carrier (1 failure in 4 runs); it now waits for the transfer message (6 of 6 runs pass).

**Tests**: 16 new (15 unit, including a 400-step randomized whole-economy run with restart equivalence, clean over 25 seeds; 1 real-server freight test through SIGKILL with GMCP). Full suite 665 runs, no failures, on both reactors.

## 0.20.0.pre3 — Economy, stage 3 of 4: marketplaces, auctions, businesses, contracts

**New** ([docs/ECONOMY.md](docs/ECONOMY.md))
- **Escrow and collections**: listed, ordered, lent and delivered items wait in a vault that no player or other system can reach; money waits in ledger escrow accounts. Both are saved in the same snapshot as the items and the ledger. Whatever is due to someone (proceeds, refunds, purchases, goods won) waits in their collection at that place, collected with `collect`, or is delivered at once where the place allows. `ledger orphans` finds anything held for nothing.
- **Marketplaces** (local, regional or global): fixed prices and sell orders; private offers; auctions with minimum bids, increments, held bids, refunds when outbid, buyouts and late-bid extension; buy orders; listing fees and commissions (to a treasury, a business, or destroyed); commission taxes; automatic settlement; search; offline buyers and sellers.
- **Shops**: consignment (`consign`; goods sold through the shop's list, the shop keeps a commission) and special orders (`order`: paid now, filled at the next restock, collected at the shop).
- **Player businesses**, founded by anyone on premises:
  - shared ownership and dividends; roles and permissions; invited members and hired NPCs; payroll, upkeep and business taxes (never paying what it can't afford);
  - its own account, stock (the very items) and prices; a storefront using the usual `list` and `buy`; statements and history from the ledger;
  - ownership transfer or sale through a trade; auction houses that run a marketplace;
  - hooks for future property and organisation systems.
- **Contracts**: delivery, procurement, manufacturing, commissions, repair, service, employment, equipment and vehicle rental. Escrowed pay and deposits; deadlines; lent items bound to their holder and taken back if overdue; cancellation penalties. Independent of quests, with events and a condition hook for them.
- **Supply** reports money stored in accounts and reserved in holds and escrow.
- **Example pack**: the market boards (local, crowns), the Orbital Exchange (global, credits, delivers at once), consignment at the pawnbroker, special orders at the grocer, an empty shopfront with a clerk to hire, a founding fee and upkeep.

**Fixed**
- Buying part of a listed stack failed: the escrow reservation blocked the split.
- Lent items could have been sold where a game allows selling bound items.
- A wage paid by a business was folded into the hourly NPC-wage aggregate, so it never appeared in statements.

**Tests**: 24 new (22 unit for stage 3, including a 500-step randomized services run, clean over 30 seeds; 1 real-server test of markets, consignment, a business and a contract through SIGKILL; plus a listing surviving a copyover in the existing copyover test). Full suite 649 runs, no failures, on both reactors.

## 0.20.0.pre2 — Economy, stage 2 of 4: merchants, regions, taxes, dynamic prices, trading

**New** ([docs/ECONOMY.md](docs/ECONOMY.md))
- **Merchants**:
  - kinds: NPCs, vending machines, travelling traders, player-owned (`owner`) and organisation or government shops (`treasury`);
  - finite capital (they can't buy what they can't afford);
  - buying by prototype, category or flag, with `refuse` and `requires` (classless);
  - wholesale tiers, discounts by requirement, haggling through a game formula;
  - **item instances**: a shop with `instances` keeps the very items it buys (quality, durability, enhancements, sockets, history) in a persistent stockroom and sells them on;
  - **buyback** for the seller, for what they were paid.
- **Prices** are one exact calculation (worth, currency, region factors, dynamic factor, shop factors, formulas), rounded once. Selling never pays more than buying back costs, nor more than the customer recently paid, so no buy-sell loop makes money.
- **Regions**: local currency; price factors by item, category or flag down a region hierarchy; restricted goods; shortages (staff command or world events); simulated demand that keeps stock and prices moving with few players.
- **Dynamic prices** (opt-in, per shop or region): bounded, damped steps; a floor and a ceiling; reversion when trade stops. Saved with the snapshot.
- **Taxes**:
  - kinds: sales (inclusive or not), import and export (by where goods came from), transaction (player payments and trades), employment (wages), banking (interest), exchange;
  - exemptions by requirement; revenue to treasuries or destroyed, in the same transaction as what is taxed;
  - `register_policy_source` is the interface for future factions, governments and territory.
- **Secure trading**: items, stacks, coins, account money and vehicles, both ways. Everything offered is reserved (items), held (account money) or in escrow (coins). Any change withdraws both acceptances, and completion is all-or-nothing through the world's transfer rules. Configurable fees and cancellation on moving, disconnecting or dying; trades expire. After a crash or copyover everything goes back to its owner.
- **Commands**: `buyback`, `haggle`, `trade`; `list`, `buy`, `sell` and `value` show money and taxes in the currency's own terms. Staff `ledger`: `treasury`, `prices`, `shortage`. Games without the economy pack see the same shop messages as before.
- **Example pack**: the grocer has dynamic prices, wholesale tiers and haggling; a pawnbroker keeps instances and allows buyback; a harbour has its own region, cheaper fish and an import duty; the townsfolk buy bread.

**Fixed**
- Coins could be counted twice when one payment nested in another in the same unit (a tax on a purchase): coins the first payment had set aside were taken again, leaving coins the ledger didn't know about. Found by the new tests; regression test added.
- Item origins were dropped on load (`org` was not a known gear key).

**Benchmark baseline**: the stage-4 comparison will be against 0.15.8 (no longer 0.15.5). With no 0.15.8 copy on disk, it was reconstructed from this tree by removing the economy: files the economy touched were restored from 0.15.5, with the 0.15.6–0.15.8 fixes in them reapplied. Its own suite passes: 580 runs, as recorded for 0.15.8.

**Tests**: 23 new (1 stage-1 regression; 21 unit for stage 2, including a vehicle sold through a trade and an 800-step randomized commerce run, clean over 40 seeds; 1 real-server test of shops and trading through SIGKILL). Full suite 626 runs, no failures, on both reactors.

## 0.20.0.pre1 — Economy, stage 1 of 4: currencies, the ledger, coins, banks

The first stage of the Universal Economy, Commerce and Logistics System ([docs/ECONOMY.md](docs/ECONOMY.md)). Stages 2–4 (merchants and dynamic prices, taxes, secure trading; marketplaces, auctions, businesses, contracts; production, logistics, the Studio tab, protocols, benchmarks) follow before 0.20.0.

**New**
- **Currencies defined by content**: denominations or decimals, coins or account money (`counter`, `digital`, `physical`, `hybrid`), relative values, per-currency transfer fees, issue caps and maximum supply. Undefined ids (the old `gold`) still work as implicit currencies, so games without the pack are unchanged.
- **One double-entry ledger** for every amount in the game: purses, bank accounts, shop tills, escrow. Integer amounts, exact rational rates, balanced transactions, holds, freezing, atomic groups with full rollback (ledger and coin items), idempotent operation ids, history in sealed segments with archiving, and everything saved in the same snapshot transaction as the characters and items concerned.
- **Physical coins** as stackable items, tracked by the ledger (coins that appear or vanish outside the economy are recorded), paid with exact change in the fewest coins, lootable, droppable, destructible.
- **Banks**: in rooms or remote, personal/joint/business accounts with shared permissions, lazy exact interest, periodic and deposit fees, daily withdrawal limits, transfers to players who are away (with a note at their next login), currency exchange with a spread. Economic regions set the local currency and rates.
- **Commands**: `wallet`, `currencies`, `pay`, `give <amount> to`, `deposit`, `withdraw`, `bank`, `exchange`, `transactions`; staff `ledger` (supply, accounts, transactions, audit, coin audit, orphaned holds, issue/remove, freeze, corrections, stats), all audited. GMCP `Char.Wallet`, MSDP `MONEY`.
- **Migration**: 0.15 purses and shop wallets move into the ledger once, the first time they are seen. Every money call site (shops, crafting fees, repairs, quests, dialogue, scripts, wages, vehicle refuelling, repair, purchase and sale, combat loot) now goes through the ledger.
- Example pack `economy`: crowns (gold, silver, copper coins), credits (digital), the Royal Bank, a remote credit union, a region and a tax policy, and the `market` area.

**Fixed along the way**
- `give` split a stack twice when giving part of it (a second piece was left behind as a separate stack).
- Content packs and area files are read as UTF-8, so a pack can use non-ASCII names and symbols (`₵`); before, such a pack failed to load.
- `World#spawn` takes a block to prepare an entity before it is placed (used to set a coin stack's size before it can merge).

**Tests**: 23 new (21 unit including a 600-step randomized fuzz with audits and restart equivalence; 2 real-server: SIGKILL in the middle of a burst of payments, and copyover). Full suite 603 runs, no failures, on both reactors.

## 0.15.8 — Integration tests fail on swallowed server errors

- **Gap closed**: errors the server catches, logs and carries on from (`Log.exception`, `best_effort`) were only checked in a few hand-written places. A real server started by an integration test could log one and the test would still pass.
- Every integration test now fails on any such error:
  - in-process servers (the `IntegrationHelpers` harness, 17 files): every `Log.exception` during the test;
  - real servers in child processes (`TestCrash` and its subclasses: world, vehicle, RPG, resources, gear and combat processes; `TestCopyover`, `TestSandbox`, `TestCapacity`): their `server.log` is scanned for incidents after the server stops.
- The check runs after teardown, so cleanup always happens. Tests that cause such errors on purpose (content that raises, calls `exit` or recurses forever, a full disk, failed reloads, unapproved pinned content: 8 tests) declare them with `expect_swallowed(/pattern/)`; any other error in them still fails, and a declared pattern that matches nothing fails too, so declarations can't go stale.
- Result: apart from those 8 declared cases, no integration test (133) logs a swallowed error, real servers included. A planted error in the vehicle system fails both a real-server test and an in-process one.

## 0.15.7 — Leak coverage: crafting, Studio, world building, copyover

**New tests**
- `test/unit/test_leaks.rb`: four scenarios (play: combat, gear, vehicles, remote control, challenges and logouts; crafting and vehicle construction; world building: publishing areas that add and remove rooms; the Studio: sessions, drafts, room create/delete, validation, publish, discard), each run for 4 warm-up rounds and two measured batches of 12 (`LEAK_ROUNDS`). Before each measurement two simulated hours pass and everything is saved, so what is bounded by time or by the next save has settled. Checked: what the rounds created and removed (characters, NPCs, items, vehicles, rooms, drafts, Studio sessions) is garbage-collected, and no Hash/Array/Set reachable from the engine grows with the number of rounds (every collection is measured, by path). Collections bounded by design are listed with their bound (metric reservoirs, the combat log archive, the rewarded-defeats guard).
- `test_repeated_copyovers_accumulate_nothing`: six copyovers of the real server with a plain, a Mudlet-like (MCCP) and a TLS player connected; after each, the process's open descriptors, threads, child processes, the TLS front process's descriptors, files in data/ and memory must hold steady.

**Leaks they found, fixed**
- **Copyover left hash workers behind**: the password-hash worker processes weren't stopped before exec. Their pipes closed on exec, so they exited, but nobody waited for them: two zombie processes per copyover, forever. The first boot's workers never exited at all, because the TLS front process, forked after them, held copies of their pipes. Copyover now stops and reaps the workers before exec (and starts new ones if the exec fails); after six copyovers there are exactly the TLS front and two live workers.
- **Decayed corpses were never forgotten**: combat kept every corpse (and what was in it) in its corpse map after it decayed or was destroyed. They are forgotten when they leave the world.
- **Removed rooms stayed in the save caches**: a room removed by publishing kept its dirty mark and its cached save fragment (the JSON of its contents) forever. Both go with the room.

Tests: 6 new. Full suite 580 runs on both reactors.

## 0.15.6 — Code review: errors and performance

**Errors fixed**
- **Unequip calls that always failed**: combat called `gear.unequip(..., force: true)`, a keyword `unequip` doesn't take, so the call raised and was swallowed every time. A crippled hand kept wielding its weapon (the player was told "You can no longer hold X!"), and a thrown weapon landed still marked as worn. (On defeat the later system move removed worn items anyway.) The calls now pass a reason (`:injury`, `:thrown`, `:defeat`), which is what overrides a refusing `before_unequip`.
- **The test suite could miss swallowed errors**: `best_effort` logs each kind of error only a few times per process, and that count was never reset between tests, so the first test to hit an error used up the logging and later tests saw nothing (this is how the bug above passed the suite). The budget now resets for every test, and the error capture covers vehicles, conditions, crafting and gear as well as combat.
- **Fallbacks that hid bugs**: vehicle `eject … rescue leave` and `transfer … rescue move_to` rescued every StandardError, so a real bug would have taken the fallback silently. They now fall back only when the game refuses (ValidationError).

**Leaks fixed**
- **Combat challenges and consents** were never removed: a challenge nobody accepted stayed forever, keyed by the characters themselves (keeping logged-out characters in memory), and each duel/spar consent stayed after its hour ran out. Expired ones are pruned as new ones are made, and an entity's offers go when it leaves the world.
- **Cancelled scheduler tasks** kept their closure and owner until their original time came round (up to an hour for decay and long timers), and stayed in the heap. A cancelled task now lets go of both at once, finished tasks let go of their work, and the heap is compacted when cancelled entries outnumber live ones.

**Performance** (measured; base = 0.15.5 on the same machine, runs interleaved)
- **Removing an entity scanned every pending timer**: `World#unregister` calls `cancel_owner`, which walked the whole heap, once per entity and per item inside it. Tasks are now indexed by owner: with 20,000 pending timers, 1,563 µs → 0.5 µs per removal (destroying a chest of 100 items: ~156 ms → 0.05 ms). `Scheduler#size` is O(1) (was 4.6 ms with 70,000 entries).
- **Undefined statistics raised an exception on every use**: vehicles look up `payload_capacity`, which the shipped packs don't define, on every engineering calculation and movement step. Each lookup scanned every statistic by name, raised `ValidationError` and rescued it. Unknown statistics are now 0 without a search or an exception (vehicles, combat, equipment conditions), and statistic name lookups are remembered per registry version.
- Combat extension hooks: which extensions implement a hook is worked out once (not `respond_to?` on every call), and guarded-section labels are no longer built on every call. Gear views set their attributes without building a symbol per attribute.
- 1,000 active vehicles (bench/vehicles.rb, two interleaved runs each): CPU 74–75% → 65–66%, pulse p99 165–174 → 111–114 ms, GC 66 → 34 runs (2.8 → 1.7 s), with slightly more work done (1,183 → 1,206 steps/s). The large combat benchmark (bench/combat.rb, 1,200 engagements) shows no difference outside run-to-run noise (strikes/s 636–708 for both).

**Checked, nothing found**: every Ruby file parses without warnings (one unused variable in bench/autonomy.rb removed) and the whole suite runs clean under `-w`; a whole-codebase check of keyword arguments against method definitions (Prism) finds no other mismatches; no bare `rescue`, no leftover debug output, every data write is atomic; a leak probe (fights, gear, vehicles, remote control, logouts, repeated 20 rounds) finds nothing that accumulates.

Tests: 7 new (thrown weapon and crippled hand, expired challenges, scheduler ×4). Full suite 574 runs on both reactors; stability runs at `FUZZ_SEEDS=15 FUZZ_OPS=400` pass (6.4 million assertions).

## 0.15.5 — Cross-room shots and copyover

- **Projectile capacity bypass**: whether an attack launches was decided again at release. A shot committed against someone in the same room (no projectile, so no place in the air claimed) whose target stepped out before it was loosed launched anyway, past `max_active`/`per_actor`. The decision is now made at commit together with the place in the air; such a shot misses ("X is no longer there.").
- **Copyover and construction**: timed construction stages resumed only on login; players restored by a copyover don't log in, so their build stopped for good. They resume on restoration too, and a stage is never scheduled twice.
- **Copyover and remote control**: a character's remote control was dropped by a copyover although their session carried on. The link now waits through the boot and comes back with the session; one whose session doesn't return lapses when boot completes, as before.
- Tests: an integration test runs a live copyover with a docked fighter, a jeep with cargo driving a route with its driver, a drone under remote control and a build in progress, and checks all of it carries on (and nothing is saved twice); unit tests for the shot and for a remote link nobody returns for. Full suite 567 runs on both reactors.

## 0.15.4 — Construction, projectiles, crash recovery and benchmark labels

**Vehicle construction**
- **Materials reserved, not spent**: a stage's materials were destroyed the moment it started, so cancelling, a crash or a lost project meant lost materials. They are now reserved for the stage (exactly the units it needs; stacks are split) with the Equipment System's own reservations: they can't be dropped, given, sold, worn or used elsewhere, are consumed only when the stage completes, and come back on `construct cancel`. A reserved material taken away by the system (a death, staff) stops the project and releases the rest. The Equipment System now accepts other reservation owners (`register_reservation_owner`), so its guards, its moved-item handling and the stability run's invariants know construction reservations.
- **Recipe stages matched by job id**: a recipe stage was matched to any `item_crafted` of that recipe (and the handler wasn't subscribed, so a recipe stage never completed). It now follows its own crafting job's id: another craft of the same recipe can't advance it or lose its output. A failed craft or a cancelled job puts the stage back; after a restart or at login a recipe stage whose job finished meanwhile moves on, and timed stages resume (they weren't resumed before).
- **Components that can't be installed**: a component that failed to install was left loose inside the new vehicle with only a log line. Blueprints are now checked before anything is reserved (every component must physically fit the chassis, with the Studio designer's checks; power and heat are the owner's to balance later), and a part that still can't be fitted at assembly goes to the builder, who is told, and is recorded on the project.
- `construct status` and `construct cancel`; event `vehicle_construction_cancelled`.

**Combat**
- **Projectile capacity checked before anything is spent**: `projectiles.max_active` and `per_actor` were checked at launch, after the ammunition, stamina and costs had been committed, so a shot refused for lack of room in the air cost the shooter anyway. The check is now part of validation; a place is claimed at commit (two shots can't both take the last one) and given back at launch, cancellation or recovery.

**Crash recovery**
- `test/integration/test_vehicle_crash.rb` kills the real launcher with SIGKILL with a carrier and a docked fighter, a jeep on a route, a drone under remote control and a build in progress, and checks the data files and the restarted game: nothing saved twice, docking intact, the route carrying on, remote control lapsed, reservations intact and the build finishing exactly once; and kills it again the moment a build finishes. (A driver in an outside seat whose session died with the server is treated as logged out at that moment: they step off where they were saved, consistently on both sides.)

**Benchmarks**
- The vehicle results said `"version": "0.14.0"` (measured during 0.15.0 development before the bump). Re-measured as 0.15.4 (1,000 active: CPU 67%, p99 156 ms; 100 active: 10%, p99 24 ms; 0 duplicates on reload) and docs/VEHICLES.md updated. Older files with a series/version mismatch are kept as measured and listed in the new bench/results/README.md; `test_bench_results.rb` fails on any new mismatch.

Tests: 12 new (construction ×7, projectile capacity, crash recovery ×2, benchmark labels ×2). Full suite 564 runs on both reactors; stability runs at `FUZZ_SEEDS=15 FUZZ_OPS=400` pass (6.5 million assertions).

## 0.15.3 — World building stabilization

A fourth randomized run drives world building through the builders' own commands (areas, rooms, `dig`, `link`/`unlink`, doors, exit fields, room fields, deletions, prototypes, spawning, resets, templates, cloning, generation, bulk edits, zones and reparenting, area and geography drafts, publishing and rollback, forced and not, in the foreground and as background jobs, walkers moving about, saves and restarts). After every step: every room registered once and in its area, every exit leading to a room that exists, nobody and nothing in a room that's gone, drafts never registered live, the zone tree acyclic with every parent existing, every area in an existing zone, no duplicate ids; after every restart every area definition and every draft equal to what it was; after every rollback the area equal to its revision. Background and foreground publishing give identical results. Fixed:

- **Exits to nowhere**: deleting a room (live, or by publishing a draft without it) left every exit into it from other rooms and areas in place. Players got "That way leads nowhere", maps drew them, and the next draft of the other area couldn't publish ("leads to missing"). They are now dropped with the room, in one pass over the world however many rooms go, and saved.
- **Forced publish and rollback** could bring back exits to rooms that had been deleted since, and an area's zone that had been deleted since. Dangling exits are dropped (logged) and such an area becomes top level.
- **Forced geography rollback** could leave areas inside zones that no longer exist. They become top level.

Tests: `test_stability.rb` gains the world-building run (`FUZZ_SEEDS=25 FUZZ_OPS=500`: 12.6 million assertions; all-background and all-foreground publishing runs too) and a regression test for each fix. Full suite 552 runs on both reactors.

## 0.15.2 — Equipment stabilization

A third randomized run, for equipment (spawning, giving, dropping, bags, wearing, wear and breakage, repair, enhancement, sockets, crafting and cancelling, stack splitting, salvage, loot, binding, deaths with corpses, logouts and logins, saves and restarts), checking after every step that every item is where its holder says, worn only on a real slot of its holder, never inside itself, in valid stacks, reserved only for a job its owner has, that every crafting job's materials are reserved for it, that worn items' modifiers are present and no modifier outlives its item, that no id is duplicated, and that a restart loses no item and invents none. Fixed:

- **Materials stuck reserved forever**: a crafter killed mid-job left the job's materials in the corpse reserved for a job that no longer existed, so nobody could take, use or sell them. Moving a reserved item by system (death, staff) now cancels its job and releases the rest; an orphaned reservation is cleared.
- **Combat wear lost at shutdown**: wear below the batching threshold, held in memory, was dropped by a shutdown or copyover. A full save now asks systems to flush batched changes first (event `saving_all`).

Tests: `test_stability.rb` gains the equipment run (`FUZZ_SEEDS=25 FUZZ_OPS=500` passes, 3.8 million assertions) and a regression test for each fix. Full suite 548 runs on both reactors.

## 0.15.1 — Vehicle and combat stabilization

Randomized operation sequences (vehicles, mounts, crews, docking, towing, remote control and fights together; and combat alone), with invariants checked after every step, plus a review of restarts and edge cases. Fixed:

**Combat**
- After a restart, hits and costs could silently not happen: act numbers restart with the process while entities remember recent resource operation ids (saved with them), so a new act could look like an old one. Operation ids now carry a per-boot prefix.
- NPCs defeated with a recovery (incapacitated) before a restart stayed helpless forever; timed states and bleeding of NPCs didn't resume either. NPCs now resume at start as players do at login.
- Bleeding after a restart showed "You bleed." without bleeding (tick numbers restarted at 1). Ticks are numbered from the injury's time.
- Fleeing and pursuit moved a vehicle combatant without its crew. They now go through an extension (`exit_usable?`, `move_combatant`): the whole vehicle moves, only through exits it can take.

**Vehicles**
- Occupants: someone enclosed in a vehicle can't strike out or be targeted (fights started against them are with the vehicle; area attacks hit the vehicle); climbing in mid-fight hands the fight to the vehicle. Riders and open positions stay exposed.
- A vehicle locked in melee can't drive off: it flees (combat's rules).
- A pilot knocked out or killed lets go of the controls (seat kept); `pilot` takes them back.
- A destroyed or dead mount (an NPC) stayed in the vehicle index.
- A wrecked carrier evacuated docked vehicles' crews out of their cockpits; docked vehicles now leave with their crews aboard, and items in its rooms are moved out.
- Docked mounts could wander off (their AI and routines now hold) and stayed "docked" when moved.
- Remote control: ends with the operator's session; after a restart a character's lapses (the vehicle returns to its autonomy) and an NPC's resumes.
- Restarts: a step under way is not resumed and the vehicle isn't left "moving"; autopilot routes resume from where the vehicle is (a step leaves the route on arrival); movement operation ids are unique across restarts (they collided and stopped every resumed route).
- Client updates were attempted for NPC remote operators (an error every protocol tick).

**Tests**: `test/unit/test_stability.rb` (21 tests: both randomized runs, `FUZZ_SEEDS`/`FUZZ_OPS` to widen them, and a regression test for each fix). Full suite 545 runs on both reactors; 25 seeds × 600 operations each of the randomized runs pass.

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
