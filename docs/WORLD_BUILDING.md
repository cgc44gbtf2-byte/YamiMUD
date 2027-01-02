# YamiMUD World Building (0.8.0)

> 0.9.0 builds on this: autonomous NPCs, dialogue, a dynamic economy, interactive objects, resources and environmental simulation are described in [AUTONOMY.md](AUTONOMY.md). Paths between areas now follow an area graph (AUTONOMY.md, section 11).

YamiMUD 0.7.0 turned the engine into a reusable world-building framework that can host several independent fictional universes on one server. 0.8.0 removes the limitations 0.7.0 listed: the legacy building commands respect drafts, the geography has drafts and revision history, the engine runs shops, factions and quests, large publishes no longer pause the game, and NPCs walk at their own pace along guaranteed-shortest paths (see [What changed in 0.8.0](#what-changed-in-080)). Movement is still traditional rooms and exits; coordinates are optional and only drive maps and pathfinding. Builders work with data only: no builder command evaluates code. Executable Ruby still enters only through content packs on disk, and those packs are pinned by the operator.

Contents:
1. Architecture
2. Geography: hierarchy and inheritance
3. Rooms, attributes and terrain
4. Exits and movement
5. Dynamic environment: time, seasons, weather, light, conditions, world events
6. NPC routines
7. Online creation: editors, drafts, publishing, revisions
8. Shops, factions and quests
9. Procedural generation
10. Mapping and GMCP
11. Content pack DSL reference
12. Persistence, durability and migration
13. Performance
14. Tests
15. Limitations

---

*(1.3.0)* What happens by itself when somebody comes, touches, fights or waits is made with [triggers](TRIGGERS.md) and [timers](TIMERS.md); every `requires` list takes any [condition](CONDITIONS.md). Areas travel as [files](PORTABLE.md).

## 1. Architecture

| Piece | File | Responsibility |
| --- | --- | --- |
| Attribute schema | `world/attributes.rb` | Validated room/zone attributes (terrain, lighting, capacity, ...) |
| Geography | `world/geography.rb` | Zone tree (universe > world > continent > region, configurable) |
| Inheritance | `world/inheritance.rb` | Merged environment, rules and restrictions; build rights; caches |
| Records, terrain | `world/records.rb` | Shops, quests, factions, events, templates; terrain definitions |
| Spatial | `world/spatial.rb` | Coordinate index; shortest paths (A* with an exact estimate, or breadth-first) with a path cache |
| Movement | `world/movement.rb` | Exit visibility, conditions, capacity, terrain requirements, costs, travel time, temporary and destructible exits |
| Publishing | `world/publishing.rb` | Installing a draft or revision into the live world |
| Environment | `environment.rb` | Calendars, clock, seasons, phases, weather, light, temperature, conditions, the hour tick |
| World events | `world_events.rb` | Scheduled, builder-authored events |
| Routines | `routines.rb` | NPC schedules, routes, reactions |
| Building | `building/workspace.rb`, `geography_drafts.rb`, `validator.rb`, `forms.rb` | Edit scopes, area and geography drafts, revisions, validation, editor field definitions |
| Background jobs | `jobs.rb` | Long work (draft copies, publishes, path estimates) cut into slices of a few ms between loop iterations |
| Gameplay | `gameplay/rules.rb`, `records_index.rb`, `commerce.rb`, `factions.rb`, `quests.rb`, `system.rb` | Shops, reputation and quests run from records |
| Generation | `generation.rb` | Seed-based generators |
| Mapping | `mapping.rb` | ASCII maps |
| Commands | `commands/builtin/world_building.rb`, `mapping.rb`, `gameplay.rb` | Builder and player commands |
| Menu editor | `session/handlers/form_editor.rb` | Numbered-field editor UI |
| Wiring | `engine/world_systems.rb` | Starts the systems at boot and after content reloads |

**Design rules carried over from earlier milestones:**
- **One thread owns the world.** Every system here runs on the game loop. Nothing new adds threads or locks; long jobs run as slices on the loop (Fibers), not on other threads.
- **Event-driven, never scanning.** There is one timer per calendar (the game-hour tick). That tick touches only weather regions, the NPCs indexed for that hour, the events indexed for that trigger, and online players. Nothing iterates over all rooms or all NPCs during play. Environment lookups are cached per room behind one version counter.
- **Everything persists through the snapshot transaction.** Zones, area files, drafts, revisions and environment state are all written in the world's snapshot transaction. They inherit atomicity, the write-ahead journal, the fallback journal and durable acknowledgement: a builder's "done" means it is on disk.
- **Opt-in behaviour.** A world that sets no calendar or climate behaves exactly as before: no darkness at night, no weather messages.

## 2. Geography: hierarchy and inheritance

### Zones

Zones sit above areas. The default levels are `universe > galaxy > star_system > world > planet > continent > region > zone` (1.1.4; four of them before); use those the game needs, set `world.hierarchy` to anything, or let a pack add one ([Maps](MAPPING.md#the-hierarchy)). A zone may be the child of any zone at a higher level (levels can be skipped). Areas may sit in any zone (`aedit set parent <zone>`) or outside every zone.

A zone has a name, description, level and parent, plus:
- `owners`: accounts that may build anywhere inside the zone;
- `env`: inheritable attributes;
- `rules`: world rules such as `pvp=no` or `magic=low`, which the engine stores and content packs interpret;
- `restrictions`: flags such as `no_teleport` or `no_recall`;
- `records`: factions, world events and so on.

Several universes can live side by side. Each has its own calendar, climates, rules and coordinate space.

### Inheritance

```
world.defaults < map space < universe < world < continent < region < area < terrain defaults < room attributes
```

- Plain values (temperature, climate, calendar, lighting, ...) are overridden by the more specific level.
- A map space may have an `env` of its own ([Maps](MAPPING.md#map-spaces)), such as no gravity in orbit; anything below overrides it. *(1.1.4)*
- `hazards` accumulate down the chain.
- `rules` merge, more specific winning; `restrictions` accumulate.
- Terrain fields `visibility`, `cover` and `indoors` are defaults the room can override. Terrain `lighting` and `temperature` *adjust* the inherited values: a forest dims daylight; it does not fix the light level.
- Non-inheritable attributes (`size`, `capacity`, `resources`) can only be set on rooms.

`world.env(room)`, `world.rules(room)` and `world.restrictions(room)` give the merged result. Builders see it with `envinfo`.

### Ownership and permissions

| Who | May |
| --- | --- |
| Player | Play, `map`, `time`, `weather`, `search` |
| Builder listed on an area | Edit that area (live or draft), publish it (unless `world.require_review`) |
| Owner of a zone | Everything a builder may, in every area inside the zone; create child zones and areas there; manage owners of child zones |
| Admin | Everything; top-level zones; global records and terrains; `envset time`; `wevent fire` |

With `world.require_review: true`, area builders can draft but only admins or owners of an enclosing zone can publish or roll back. The legacy commands (`dig`, `rset`, ...) use the same rights, so zone owners can use them too.

**Geography changes** (zones, builder terrains, global records) follow the same rights whether made live or in a geography draft. Publishing or rolling back the geography needs, for every zone that changes, the right to build in that zone in the *live* tree (a new zone is judged by its nearest live ancestor); changing a zone's owners needs an owner of an enclosing zone; builder terrains and global records need an admin.

## 3. Rooms, attributes and terrain

### Room attributes

| Attribute | Type | Inherited | Meaning |
| --- | --- | --- | --- |
| terrain | id | yes | Terrain definition: map symbol, movement cost, travel time, light |
| climate | id | yes | Climate driving weather (opt-in) |
| calendar | id | yes | Calendar driving time of day and seasons (opt-in) |
| lighting | 0–100 | yes | Fixed light level; unset means from time, weather and terrain |
| indoors | yes/no | yes | Sheltered from sky and weather |
| temperature | number | yes | Base temperature |
| elevation | number | yes | Height |
| size | tiny…vast | no | Physical size |
| capacity | integer | no | Maximum occupants (0 = unlimited) |
| visibility | 0–100 | yes | How far one can see |
| cover | 0–100 | yes | Concealment |
| hazards | list | accumulates | Hazard ids (data for content packs) |
| resources | id=amount | no | Resource amounts (data for content packs) |
| owner | text | yes | In-world owner (a guild, a player, ...) |
| map_space | id | yes | The map it is drawn on ([Maps](MAPPING.md#map-spaces)) *(1.1.4)* |
| map_layer | id | yes | What kind of place it is: surface, subterranean, orbit, ... *(1.1.4)* |
| water_depth, current, pressure, gravity, radiation, oxygen | number (current: text) | yes | Shown on overlays *(1.1.4)*. With the pack `environments` they do something to people and vessels ([Environments](ENVIRONMENTS.md#places)) *(1.1.5)* |
| atmosphere, wind, waves, humidity, toxicity, corrosion, salinity, turbidity | id, text or number | yes | The same *(1.1.5)* |

Rooms also have **coordinates** (`x y [z]`, optional). They place rooms on maps and guide pathfinding, and are indexed per *map space*: `map_space` where it is set, else the nearest world-level zone, so separate universes never collide.

**Room flags.** Built in:
- `dark`, `safe`, `private`, `solitary` (capacity 1);
- `no_npc`, `no_teleport`, `no_recall`, `no_map`, `no_weather`, `no_build`;
- `indoors`, `no_entry` (nobody walks in: holding rooms; staff `goto` and the engine's own moves still can; such rooms are left out of "nothing leads to" warnings).

Read by the systems, when loaded *(0.29.0)*:
- `pvp` and `arena` (combat);
- combat's safe flag (`safe` by default);
- `premises` (where player businesses may be founded);
- the stations of crafted and manufactured companions, such as `workshop`.

Before 0.29.0 the room editor refused these.

Content packs add more with `room_flag :name`. Builders can set only known flags.

### Terrain

Terrains come from content packs (the DSL, with optional hooks) or from builders (`tedit`, data only; admins). Fields:

| Field | Description |
| --- | --- |
| name | Display name |
| symbol | One character shown on maps |
| color | Map colour |
| movement_cost | Added to an exit's cost (reported to content packs) |
| travel_time | Seconds added to the trip |
| lighting | Light modifier |
| visibility | Default visibility |
| cover | Default cover |
| temperature | Temperature modifier |
| indoors | Sheltered from sky and weather |
| hazards | Hazard ids |
| layer | The map layer of its rooms, such as `underwater` *(1.1.4)* |
| requires | Movement requirements (e.g. `swim`) |
| flags | Free flags |
| description | Description |

The bundled `worldkit` pack defines generic terrains: plains, forest, clearing, stream, hills, mountain, peak, water, beach, road, street, plaza, building, corridor, stairs, dungeon, cave, swamp and desert.

## 4. Exits and movement

| Kind | How | Behaviour |
| --- | --- | --- |
| Standard | – | As before |
| Door / locked | flags `door closed locked`, `key <proto>` | `open`, `close`, `lock`, `unlock`; both sides mirror |
| Hidden | flag `hidden` | Not listed; usable by anyone who knows the direction |
| Secret | flag `secret` | Not listed and not usable until discovered with `search` (remembered per character); NPCs may use them |
| One-way | flag `one_way` | Tells validation no return exit is intended |
| Conditional | `requires` list | e.g. `time:night`, `time:20-6`, `season:!winter`, `weather:clear`, `light:>=30`, `item:keep:badge`, `flag:flying`, `role:builder`, `terrain:road`, `rule:open_gates`, `state:flooded`, `condition:<content id>`. A `!` before the value negates it |
| Temporary | `expires` seconds | Removed by the scheduler when it expires; expired exits are dropped at boot |
| Destructible | `durability`, `damage` | Damage beyond durability destroys a door (both sides), which then no longer blocks; `damage 0` repairs. Content packs deal damage via `world.damage_exit` (the engine has no combat) |
| Dynamic | `targets`, `mode` | Destination chosen per traversal: `random`, `hourly`, `daily` (from the game clock) or `resolver:<content id>` |

**Movement rules** (`World#plan_move`) are checked in order:
1. exit exists and has not expired;
2. secret exit discovered;
3. door open;
4. conditions met;
5. destination exists;
6. capacity;
7. `no_npc` (for NPCs);
8. terrain requirements: satisfied by a content `movement_rule` of that name, or an actor flag of that name.

The plan carries `cost` (exit `cost` + terrain `movement_cost`) and `duration` (exit `duration` + terrain `travel_time`, capped at 60 s). Content packs receive both in `:before_move`, which can cancel the move (e.g. not enough stamina), and in `:after_move`.

Trips of 0.5 s or more take real time: "You set off east through the mountain..." The actor cannot start another move meanwhile, and the trip is re-checked on arrival, since a door may have closed. `leave_msg` and `arrive_msg` replace the default messages (`$n` is the actor's name).

## 5. Dynamic environment

**Calendars.** Calendars come from content packs; without one, a generic `default` calendar runs at `world.time_scale` (12: a game day every two real hours). Game time is the same for everyone using a calendar. Admins set it with `envset time [calendar] <hour> [day] [month] [year]`, and the offset persists. A calendar provides:
- hours, minutes, days per month, month names and weekday names;
- seasons (by month);
- day phases (`dawn`, `day`, `dusk` and `night` by default).

**The hour tick.** One timer per calendar fires at each game-hour boundary and publishes:
- `:game_hour` (calendar, clock);
- `:time_phase`, when dawn, day, dusk or night begins;
- `:season_changed`.

Players outdoors in simulated rooms get dawn and dusk messages.

**Weather.** Weather is simulated per *region*: the most specific room, area or zone that sets a `climate`. Climates from content packs give weather weights (optionally per season), per-season temperature offsets, how often weather may change, and custom messages and descriptions; unknown climates use generic weights. Weather changes are announced to players outdoors in that region and published as `:weather_changed`. `envset weather <region> <state>` overrides.

**Light.** Computed only for simulated rooms (those with a calendar or climate somewhere above them): ambient light by phase, plus a weather modifier, plus the terrain modifier. Indoor rooms get a steady 60; a fixed `lighting` wins; the `dark` flag zeroes it; a carried or present item flagged `light` adds 50. Below 20 a room is dark: `look` shows only exits, unless the viewer has the `see_in_dark` flag or is a builder. Unsimulated rooms are always lit unless flagged `dark`, so existing worlds keep their behaviour. `temperature(room)` combines base, season, weather and terrain.

**Persistent conditions.** `envset condition <scope> <name> [seconds]` marks a room (`room:<id>`), area (`area:<key>`) or zone (`zone:<key>`) with a named condition (flooded, burning, ...). Conditions persist, expire on schedule, are inherited by everything inside, and are usable in exits as `state:<name>` and by content packs.

**World events.** World events are builder-authored `event` records (`eedit`), held globally, on a zone or on an area:

| Field | Values |
| --- | --- |
| schedule | `every 30m` / `every 2h` / `every 45s` (real time), `hourly`, `daily 06:00`, `phase dusk`, `season winter`, `at 2026-12-31T23:59:00Z` |
| action | `message`, `condition`, `clear`, `weather`, `spawn`, `open_exit`, `close_exit`, `hook` (a content `world_action`) |
| message, params | Action details, e.g. `{"name": "flooded", "seconds": 600}` or `{"proto": "town:guard", "room": "town:gate", "limit": 2}` |
| scope | A zone or area key; defaults to where the record lives |
| enabled | Turns the event off without deleting it |

Events are indexed by trigger. `wevent` lists them with how often each has fired; `wevent fire <id>` runs one now.

All environment state (time offsets, weather, conditions) is in `world/environment.json`, written through the snapshot transaction.

## 6. NPC routines

NPC routines are data on the NPC prototype (`medit <proto> set ...`), validated when set:

```json
routine:   [{"at": "06:00", "goto": "town:market", "say": "Fresh bread!"},
            {"at": 20, "goto": "town:home", "emote": "yawns.", "set_flag": "sleeping"},
            {"at": 7, "clear_flag": "sleeping", "action": "<world_action id>"}]
route:     {"rooms": ["town:gate", "town:square", "town:market"], "interval": 20,
            "mode": "loop" | "pingpong", "hours": "8-18"}
reactions: {"weather": {"rain": {"goto": "town:inn", "say": "Rain again."}},
            "phase":   {"night": {"emote": "lights a lantern."}}}
```

**Walking.** NPCs walk exit by exit. Each step takes the prototype's `speed` (seconds per step, 0.5–60; `medit <proto> set speed 5`) or, without one, `world.npc_step_seconds` (3). On top of that, a step across slow ground or a long exit first takes its travel time (terrain `travel_time` plus exit `duration`), as it does for players: the NPC stays where it is until it arrives. NPCs obey doors, conditions and capacity like players; a blocked NPC waits and tries again.

**Paths are shortest in steps.** The route is computed once per walk and recomputed only if the NPC is blocked or strays. Inside a map space whose rooms all have coordinates and whose exits stay inside it, A* is used with the estimate max(L1 distance / longest L1 jump of any exit, largest axis distance / longest axis jump). One step can lower that estimate by at most 1, so it never overestimates and the path found is a shortest one; on compass grids the estimate is the exact distance, so A* is also fast (a 138-step path across a 70 × 70 area: ~2.5 ms against ~12–24 ms for breadth-first search). The jump sizes are measured per map space after each structure change by a background job; until it finishes, and in spaces with rooms without coordinates or exits leading out, breadth-first search (also shortest) is used.

**Indexing.** NPCs are indexed by the hours they act at, so a game hour touches only those NPCs. Reactive NPCs are indexed separately.

**Persistence.** Progress (destination, route position) is kept in the NPC's `routine_state` property, saved with its area state as a *soft* change (no commit is forced), and resumed after a restart.

**Content packs.** Content packs extend routines with `world_action` hooks. There is no combat AI.

## 7. Online creation

### Editors

Every editor works in two ways:
- **Menu.** Type the editor name alone (`redit`). You get numbered fields:
  - `<n>` edits field n (you are prompted for the value);
  - `<n> <value>` or `<field> <value>` sets it directly;
  - `L <n>` edits long text in the line editor;
  - `?` shows help; `q` leaves.
- **Command.** `<editor> [target] show`, or `<editor> [target] set <field> <value>`.

List fields take `+a -b` (add/remove), `= a b` (replace) or `none`.

| Command | Edits | Notes |
| --- | --- | --- |
| `zcreate <level> <key> <parent\|-> <name>` | New zone | Top-level zones: admins. Inside a zone: its owners |
| `zedit <zone>` | World, continent, region, ... | name, description, parent, owners, rules, restrictions, inheritable attributes |
| `zlist` | – | The tree with areas |
| `zdelete <zone>` | – | Admins; zone must have no children |
| `aedit [area]` | Area | name, description, parent, reset_interval, builders, flags, rules, restrictions, attributes |
| `redit [room]` | Room | `redit create <name>` (automatic key), `redit delete`; all attributes, coordinates, flags, props |
| `xedit <dir>` or `<room>/<dir>` | Exit | `create <room>`, `delete`; every exit field |
| `medit <proto>` / `oedit <proto>` | NPC / object prototype | `create` (automatic key if omitted), `delete`; routine, route, reactions for NPCs |
| `tedit <terrain>` | Builder terrain | Admins; DSL terrains are read-only |
| `sedit` / `qedit` / `fedit` / `eedit <id> [in <area\|zone:key\|global>]` | Shop / quest / faction / event | `create`, `delete`, `set` |
| `recedit <type> <id> ...` | Any record type | Including types declared by content packs |
| `reclist [type]` | – | All records |
| `envinfo [room]` | – | Effective environment, terrain, rules, light, weather, time |
| `envset ...` | Weather, conditions, time | `regions`, `weather`, `condition`, `clear`, `time` |
| `wevent [fire <id>]` | – | Scheduled events |

**Legacy commands respect drafts.** `aset`, `rcreate`, `dig`, `link`, `unlink`, `rset`, `eset`, `pcreate`, `pset`, `reset add|del`, `rlist`, `plist` and `stat here` edit (or show) the draft while the builder works on a draft of that area, and the live world otherwise, exactly as before. Because a builder cannot stand in a room that exists only in a draft, drafts have an **editing cursor**: "here" for building commands is the draft cursor if set, otherwise the draft's copy of the room the builder stands in. `draft goto <room>` moves the cursor (it shows the room); `dig` moves it to the room it digs, so `dig north`, `rset name ...`, `dig east`, ... builds a path. The cursor is cleared by `draft use`, `draft stop` and publishing. The new editors (`redit`, `xedit` without a room) use the same cursor. `reset run` and the other commands that act on live things (`spawn`, `purge`, `goto`) stay live. A draft never changes the live world: from a draft, `dig` creates rooms only in the draft's own area, and `link`/`dig` add the return exit in another area only when not drafting (link from the other side after publishing). `dig <dir>` without a key allocates one.

**Automatic identifiers:** keys left out are allocated per area (`r0001`, `m0001`, `o0001`) and never reused.

### Templates, cloning, bulk edits

- `template save <name> <room|exit|npc|object|area> [source]`; `template apply <name> [target]`; `template list | show | delete`.
- `clone room <src> [new key] [exits]`; `clone proto <src> [new key]`; `clone area <src> <new key>`. Cloning an area rewrites every id and produces a draft.
- `bulk [area] where <filter> set <field> <value>`. Filters: `all`, `terrain=x`, `flag=x`, `name~text`, `attr:key=value`. Any room field can be set.

### Drafts, validation, publishing, revisions, rollback

A draft is a private working copy of an area (one shared draft per area). While a builder is "in" a draft, every editor edits the draft instead of the live world. Players see nothing until it is published.

```
draft start <area>                 start from the live area (or "draft start <key> <name> in <zone>" for a new area)
draft use <area> | draft stop      switch between a draft and the live world
draft goto <room>                  move the draft editing cursor (where dig, rset, redit, ... act)
draft list | show | diff | map     inspect (diff against live; ASCII map of the draft)
draft validate                     errors block publishing; warnings are advice
draft publish [force] [message]    install it; recorded as a revision
draft discard                      throw it away
revision list | show <n> | diff <a> [b] | save [message]
revision rollback <area> <n> [force]
```

**Validation** checks, among other things:
- exits to missing rooms;
- dynamic targets;
- unknown terrain, climate, calendar, flags, behaviours and prototypes;
- locked exits that aren't closed doors;
- one-way passages not marked `one_way`;
- routine, route and reset targets;
- record schemas and event schedules;
- duplicate coordinates;
- rooms nothing leads to;
- the size limit.

**Publishing** refuses if the live area changed since the draft began unless forced. Every area carries a definition `version` that each change bumps (saved in the area file); a draft remembers the version it was copied from, so the check costs nothing. It then installs the draft in place: existing rooms keep their contents, and players, items and NPCs inside stay put. Rooms whose definition did not change are not touched at all. New rooms appear. Removed rooms are evacuated to the start room (or another remaining room) first. Resets, temporary exits, world events and the routines of NPCs whose routines changed are rescheduled.

**Large areas never pause the game.** For areas of `world.background_rooms` rooms or more (default 1,000), `draft start` and `draft publish` run as background jobs: the builder gets "Publishing ... in the background" at once and "Published ... as revision n" when done, typically 0.15–0.2 s later for 4,900 rooms. The job runs `world.slice_ms` (4 ms) per loop iteration: validation and serialisation first; then new rooms are registered (unreachable until an exit leads to them), changed rooms overwritten and removed rooms evacuated, in that order, so every exit always leads to an existing room. While a publish is applied, live edits of that area and edits of the draft are refused ("wait a moment"), and snapshots leave that area's file alone until it is complete, so the file on disk always holds either the old or the new version. Shutdown and copyover finish pending jobs first. The worst loop gap players see is 9–21 ms (measured below), about the same as a garbage collection.

Saving is cheap too: each area keeps the JSON of each room, invalidated per room when that room changes, so a draft save after a one-room edit, the revision document and the next snapshot re-serialise only that room.

**Geography drafts and revisions.** Zones, builder terrains and global records (the contents of `world/geography.json`) have the same tools:

```
draft start geography              copy the live geography; zcreate, zedit, zdelete, tedit and zone/global
                                   records (sedit/qedit/fedit/eedit/recedit ... in zone:<key> | global) now edit the draft
draft use geography | draft stop geography
draft show | diff | validate | publish [force] [message] | discard   (each followed by "geography")
revision list | show <n> | diff <a> [b] | save [message] | rollback <n> [force]   (with "geography" as the area)
```

A builder can be in an area draft and the geography draft at once. `zlist` and `reclist` show the draft while it is in use. Validation checks levels, parents and loops in the zone tree, that every live area's zone still exists (a draft that removes a zone still holding areas is refused; move the areas first), terrain data, record schemas and event schedules. Live geography edits are recorded as a revision each (message: the command), and the first one also records a baseline, so any of them can be rolled back. Publishing is refused if the live geography changed since the draft began, unless forced.

**Revisions.**
- The first publish of an area also records its prior state as a *baseline* revision, so the first change can be undone.
- `revision save` checkpoints live edits made with the legacy commands.
- A rollback publishes an old revision as a *new* revision, so history is never rewritten.
- The last `world.revisions_kept` revisions are kept.

**No exit leads nowhere, no area sits in a missing zone** (0.15.3). Deleting a room (live, by publishing a draft without it, or by deleting its area) also drops every exit anywhere in the live world that led into it, in one pass over the world for any number of rooms, and saves those areas. A *forced* publish or rollback that brings back exits to rooms that are gone by now drops them (with a warning in the log), and an area whose zone no longer exists after a forced area or geography rollback becomes top level, as deleting the zone would have made it. A draft started before the room was deleted still holds its exits: its validation reports them, and publishing it with `force` drops them.

### Workflows

**Shape a new region safely:**
1. `zcreate region marsh terra The Marsh`, then `zedit marsh set owners +alice` (admin or terra owner).
2. Alice: `draft start fens The Fens in marsh`, then `redit create Reed beds`, `xedit east create fens:r0002`, ...
3. `draft validate`, `draft diff`, `draft publish First pass`.

**Generate, then hand-finish:**
1. `generate dungeon crypt The Crypt rooms=40 floors=2 seed=7 zone=marsh` gives a draft.
2. `draft map crypt`, then `redit crypt:x0_y0 set name The Entrance`.
3. `draft validate`, then `draft publish`.
4. Link it to the world: `link down crypt:x0_y0`.

**Seasonal content:**
1. `eedit thaw create in zone:north`.
2. `eedit thaw set schedule season spring`, `set action condition`, `set params {"name":"flooded","seconds":7200}`.
3. On the river crossing: `xedit east set requires state:!flooded`.

**Undo a bad publish:** `revision list`, then `revision diff <n>`, then `revision rollback <area> <n>`.

## 8. Shops, factions and quests

The engine runs shops, reputation and quests from the builders' records. Everything stays generic: money is a counter per currency, reputation a number per faction, and quests are made of a few objective primitives. There are no statistics, levels or experience, and nothing here is specific to any setting. `world.gameplay: false` turns it off (records are then plain data for content packs, as in 0.7); `world.currency` names the default money unit (`coins`).

**Shops** (`sedit <id>`):

| Field | Meaning |
| --- | --- |
| room, keeper | Where it trades: in `room`, wherever an NPC from the `keeper` prototype stands, or (both) only when the keeper is in that room |
| sells | Item prototypes it sells; each sale makes a new item (unlimited stock) |
| buys | `all`, item prototype ids, or item flags; items it buys are destroyed |
| markup, markdown | Price factors: buying price = value × markup (default 1), selling price = value × markdown (default 0.5) |
| currency | Money unit (default `world.currency`) |
| hours | `8-18` or a day phase (`day`); closed otherwise |
| faction, min_standing | Prices improve by up to 20% with good standing (and worsen with bad); below `min_standing` the shop refuses to trade |

Item prototypes get a `value` (`oedit <proto> set value 10`). Players use `list`, `buy <item|number> [n]`, `sell <item>`, `value <item>` and `balance`.

**Factions** (`fedit <id>`): `name`, `description`, `allies`, `rivals` and `ranks` (`Outcast:-500|Stranger:0|Friend:200|Hero:600`). Each character has a standing from -1000 to 1000 per faction. A change also moves allies by half as much and rivals by half as much the other way (one level deep). A character holds the highest rank whose threshold they reach. NPC prototypes join a faction with `medit <proto> set faction <id>`. Players see theirs with `reputation`.

**Quests** (`qedit <id>`):

| Field | Meaning |
| --- | --- |
| giver | NPC prototype that offers it and takes it back; without one, `quest accept <id>` works anywhere |
| summary, steps | Text shown to players |
| objectives | `visit:<room>`, `talk:<npc proto>`, `collect:<proto>[:n]` (hold n), `deliver:<proto>[:n]` (hold n, handed over on completion), `flag:<name>` |
| requires | `quest:<id>` (completed before), `flag:<name>`, `faction:<id>>=<n>` (also `<=`, `>`, `<`, `=`) |
| rewards | JSON: `{"coins": 50, "items": ["town:lamp"], "reputation": {"guild": 100}, "flags": ["guild_member"]}`; any other key is a currency |
| repeatable | Can be done again after completion |
| reset | (1.0.10) With `repeatable`: seconds before it can be taken again ("can be taken again in 12 min") |

(1.0.10) `requires` also takes negations, `!quest:<id>` and `!flag:<name>`. (1.0.11) `!quest:x` means x was neither taken (active) nor completed.

**Branches (1.0.11).** Quests with the same `branch` (a group id) are opposing paths: a character takes only one. `branch_lock: accept` (the default) records the choice when the quest is taken, and abandoning it doesn't free the other paths; `branch_lock: complete` records it on completion, abandoning frees them, and meanwhile no second path can be taken. Completion checks everything again, so nothing pays for two paths. Characters saved with opposing quests (possible before 1.0.11) are reconciled at login: the path completed first, or else taken first, stands; the others are set aside in `quest_log["suspended"]` (kept, not deleted); no reward is taken back. Events: `quest_branch_chosen`, `quest_suspended`. `collect` and `deliver` count stacks by their quantity, and a delivery splits a stack, taking exactly what the objective asks (before 1.0.10 a stack of five counted as one).

**Resets** (1.0.10): `respawn: <seconds>` on a reset refills a slot only that long after its occupant left (killed, taken, despawned); a slot never filled fills at once. The vacancies are saved (`world/respawns.json`), so a restart doesn't skip them. A cancellable `before_reset_spawn` event (area, reset, room, prototype) lets a pack hold a spawn back (a game's world bosses, say, wait for their conditions).

Players `talk <npc>` (greeting from the prototype's `greeting` field, quests ready to hand in, quests on offer), then `quest accept`, `quest list`, `quest info`, `quest complete` and `quest abandon`. `visit` and `talk` objectives are recorded as they happen while the quest is active; the others are checked when completing. Completion happens at the giver, checks everything first and then takes deliveries and pays rewards in one step, all within one command, so its acknowledgement waits for durability like any other change. Every form is validated when typed (`qedit welcome set objectives fly:moon` → "kinds are visit, talk, ..."), and `draft validate` also checks that referenced rooms and prototypes exist.

Wallets, standings and quest progress are saved with the character (`wallet`, `reputation`, `quests` in `players/<name>.json`). Admins have `grant <player> <amount> [currency]` and `repset <player> <faction> <value>`, both audited.

**Content packs** keep full control:
- events `:before_buy` and `:before_sell` (cancellable; a handler may change `:price`), `:bought`, `:sold`, `:reputation_changed`, `:quest_accepted`, `:quest_progress`, `:before_quest_complete` (cancellable: add your own conditions), `:quest_completed`, `:quest_abandoned`, `:talked`;
- API: `api.records(type)`, `api.record(type, key)`, `api.balance`, `api.pay(char, amount, currency)`, `api.standing`, `api.adjust_standing`, `api.quest_active?`, `api.quest_completions`;
- any of the commands can be replaced (`command "buy", override: true do ... end`).

Record keys: area records are `area:id`, zone and global records keep their plain id (a plain id also finds an area record if only one area has it). The record index is rebuilt once after definitions change; commands do hash lookups only.

## 9. Procedural generation

`generate <type> preview [key=value ...]` shows a map and statistics without creating anything. `generate <type> <new area> [name words] [key=value ...] [zone=<zone>]` creates a **draft**: nothing generated goes live until published.

| Type | Parameters (defaults) | Produces |
| --- | --- | --- |
| forest | width 8, height 8, openness 0.35 | Forest with clearings and streams; maze-like paths |
| wilderness | width 10, height 10, diagonal no | Plains, forest, hills, mountains and water from noise; elevation set |
| mountain | width 8, height 8, height_m 3000 | Foothills to a central peak; elevation set |
| ocean | width 10, height 10, islands 0.12 | Open sea with islands |
| road | length 12, winding 0.25 | A self-avoiding road |
| city | blocks 3, density 0.7 | Street grid, central plaza, buildings with doors |
| dungeon | rooms 20, floors 1, secret 0.1 | Grown chambers per floor, secret doors, stairs between floors, dark |
| cave | width 14, height 10, fill 0.55 | Cellular cave system (largest connected part), dark |
| building | floors 2, rooms 4 | Corridors, rooms behind doors, stairwell |

All generators take `seed` (the same seed and parameters always give the same area) and `origin=x,y[,z]` to place the area's coordinates. Generated rooms have coordinates and generic terrain ids, so `worldkit` gives them map symbols. Content packs add generators with the same builder API (DSL reference below).

## 10. Mapping and GMCP

Since 1.1.4 maps have a document of their own: [Maps and navigation](MAPPING.md) (what players see, map spaces, layers, markers, routes, automatic travel, transport services, Studio tools, validation, GMCP). For builders, `map area [area] [z]` maps a whole area, and `draft map` maps a draft.

**Layout.** Rooms with coordinates in the same map space are placed exactly. Otherwise positions come from exit directions, and a room whose place is taken is drawn beside it. (Before 1.1.4 it was left out.)

**Exploration history** (rooms visited) and discovered secret exits are saved with each character.

**GMCP `Room.Info`** gains `terrain`, `symbol`, `environment` (the terrain name, which Mudlet's mapper uses), `details` (room flags), `coords` [x, y, z], `map` (map space) and `zone` (ancestor chain). Secret exits stay hidden from clients until discovered.

## 11. Content pack DSL reference

```ruby
terrain :forest do
  name "Forest"; symbol "f"; color "green"
  movement_cost 2; travel_time 0.5; lighting(-25); cover 40; visibility 50
  temperature(-2); hazards :thorns; requires :none; indoors false
end

calendar :standard do
  time_scale 12; hours_per_day 24; minutes_per_hour 60; days_per_month 30
  months %w[First Second ...]; weekdays %w[Oneday ...]
  seasons winter: [12, 1, 2], spring: [3, 4, 5], summer: [6, 7, 8], autumn: [9, 10, 11]
  phases dawn: 5, day: 7, dusk: 18, night: 20
  epoch_year 1
end

climate :temperate do
  weather clear: 45, cloudy: 25, rain: 18, fog: 7, storm: 5
  seasons winter: { clear: 35, snow: 25, cloudy: 25, fog: 10, storm: 5 }
  temperature winter: -8, summer: 8
  change_every 3                                 # game hours
  messages rain: "It starts to drizzle."         # announcements
  descriptions rain: "A fine rain falls."        # sky line
  # (1.0.12) or one per time of day: dawn and dusk fall back to day
  descriptions sandstorm: { day: "Sand blots out the sun.", night: "Sand blots out the stars." }
end

room_flag :sacred                                # builders may now use it

movement_rule :swim do                           # terrain "requires :swim"
  message "You would need to swim."
  check { |actor, room, terrain, api| actor.flag?("swim") }
end

exit_condition :moon_full do                     # exit requires condition:moon_full
  message "The door only opens under a full moon."
  check { |actor, exit, room, api| ... }
end

exit_resolver :maze do                           # exit mode resolver:maze
  resolve { |actor, exit, room, api| "maze:r#{rand(10)}" }
end

world_action :ring_bells do                      # events (action hook) and routines ("action")
  run { |api, record_or_npc, scope_or_step| ... }
end

record_type :bounty do                           # new record type for recedit
  fields target: :ref, reward: :int, notes: :text
end

generator :grove do                              # generate grove <area> ...
  params size: 4
  generate do |g|
    g.params[:size].to_i.times { |x| g.room(x, 0, name: "A grove", terrain: "forest") }
    g.connect_grid
  end
end
```

**Generator builder API.**
- `g.room(x, y, z = 0, name:, terrain:, description:, attrs:, flags:)`
- `g.at(x, y, z)`
- `g.link(a, b, dir, flags:, door_name:)`, `g.link_one_way`
- `g.connect_grid(diagonal:)`, `g.connect_maze(extra:)`
- `g.noise(x, y, scale:)`, `g.rng`, `g.pick(list)`, `g.params`

**Events for content packs:**
- `:before_move` (cancellable; has cost and duration) and `:after_move`;
- `:search` (cancellable; may remove found exits);
- `:game_hour`, `:time_phase`, `:season_changed`;
- `:weather_changed`, `:condition_changed`, `:world_event`;
- `:exit_expired`, `:exit_destroyed`.

**API (`api.world` / `engine`):**
- `world.env(room)`, `world.rules(room)`, `world.restrictions(room)`, `world.terrain_of(room)`;
- `world.path(a, b)`, `world.room_at(space, [x, y, z])`;
- `world.damage_exit`, `world.repair_exit`, `world.link_temporary`;
- `engine.environment` with `.clock_for(room)`, `.weather(room)`, `.light(room)`, `.temperature(room)`, `.set_condition`, `.conditions(room)`.

## World expansions

A content pack's seed areas are copied into a world once. Later releases reach existing worlds through expansion manifests, `<pack>/world/expansions/<name>.json` (format in `lib/yamimud/world/seed_expansion.rb`), applied with `bin/yamimud --expand-seeds` or a deployment ([DEPLOYMENT.md](DEPLOYMENT.md#world-expansions)).

- **Additions only**, each with its dependencies (rooms and prototypes it names, an exit's two rooms, a reset's room and prototype, a record's references). Planned in version order; collisions (ids, directions, coordinates) are checked against the world and against the expansion's own earlier additions.
- **Identical** definitions are left as they are; **different** ones are conflicts. A conflict takes everything depending on it with it, and a room nothing would lead to is left out, so `--skip-conflicts` never leaves dangling or unreachable content.
- **Repairs** (1.0.10) replace a definition a pack seeded earlier only where the world still has it exactly as seeded (by digest); builders' changes stand.
- **Validated before writing**, written in one transaction, recorded per item (completed, skipped, failed, pending). An expansion is "applied" only when complete; a partial one is resumed after the conflicts are resolved. Idempotent.
- **Preview is read-only**, and works on an isolated copy when recovery or a migration would be needed first.

## 12. Persistence, durability and migration

| File | Holds |
| --- | --- |
| `data/world/geography.json` | Zones, builder terrains, global records |
| `data/world/areas/<key>.json` | Area definitions (format 2: parent, env, rules, restrictions, records, next_id; room attrs and coordinates; extended exits). Format-1 files load unchanged |
| `data/world/environment.json` | Time offsets, weather, conditions |
| `data/drafts/<area>.json` | Drafts (format 2 adds `base_version`) |
| `data/drafts/geography.json` | The geography draft |
| `data/world/revisions/<area>/`, `data/world/revisions/geography/` | Revision index and documents |
| `players/<name>.json` | Gains `explored` and `discovered`; 0.8 adds `wallet`, `reputation` and `quests` |

0.8.0 adds a `version` field to area and geography files; files without it load as version 0. Drafts written by 0.7.0 (with a `base_digest`) still load and are checked by digest. No schema migration is needed.

All of these are written in the world snapshot transaction, through the journal and fallback journal. Builders' confirmations wait for durability like players' do. A `kill -9` test checks that an acknowledged publish, a later draft edit, a new zone and a condition all survive.

**Schema 4.** Migration 3 → 4 adds an empty geography file and bumps the version, so older engines refuse the data instead of silently dropping the new fields.

## 13. Performance

Measured with `bench/world.rb`: 2 vCPUs, Ruby 3.3, fsync on, in-process engine. Results are in `bench/results/world-*.json`.

**World:** 21,403 rooms (four 70 × 70 wildernesses, a city and a four-floor dungeon), 5,501 NPCs (5,000 with two daily routine entries, 500 walking patrol routes).

| Measurement | Result |
| --- | --- |
| Generate a 4,900-room area | 0.14–0.22 s |
| Validate it | 0.07–0.11 s |
| Publish it synchronously (benchmark setup path) | 0.14–0.21 s (0.7.0: 0.38–0.48 s) |
| **Publish it while the game runs** (background job) | done in 0.14–0.19 s; **worst loop gap 9–16 ms** (0.7.0: one ~0.5 s pause) |
| Start a draft of it while the game runs | done in 0.15 s; worst loop gap 13–21 ms |
| Running, time ×3600 (one game hour per second; ~5,500 NPCs re-routed) | loop p50 0.13 ms, p99 1.4 ms, max 9 ms; 8.5% of one core |
| Running at the default pace (time_scale 12) | 7.7% of one core; loop p99 1.2 ms |
| Environment lookup | 3–4 µs uncached, 0.2 µs cached |
| Shortest path across a 70 × 70 area (138 steps) | 2.5 ms with A* (exact estimate); 12–24 ms breadth-first |
| Local map | 0.4 ms |
| Map of a 1,300-room city | 6–9 ms |
| Autosave serialisation on the loop | 6 ms (per-room cache) |
| Full save | 0.7 s total, mostly on the writer thread; 9.9 MB of data |
| Boot (load 21,403 rooms and 5,501 NPCs) | 1.0–1.2 s |
| Memory | ~119 MB for the world (~4 KB per room including NPCs) |

The worst loop gaps are measured by a probe task every 2 ms during the publish; with this heap, a major garbage collection alone takes 6–13 ms, which accounts for most of them.

**Defects found by benchmarking and fixed:**
- NPC walking ran a path search on every step. Routes are now computed once per walk.
- Routine progress was saved as a hard change, forcing a commit per walk. It is now a soft change.
- The routine runner cancelled timers by scanning the whole timer heap (quadratic at boot and per step). It now cancels its own task handles directly. Boot went from 4.0 to 2.0 s.
- Hour ticks started hundreds of route searches at once. First steps are now spread over 0.5–3.5 s, and A* with a Manhattan heuristic replaces breadth-first search where coordinates exist (corner-to-corner 30 ms → 4 ms).
- Full autosaves re-serialised every room. They now use the per-room cache, with a full refresh every sixth autosave (loop stall 381 ms → 9 ms).
- `look` checked for light sources in every room, even unsimulated ones. There is now a fast path, restoring 0.6.0 capacity (2,000 busy players: 44.6% CPU, p95 11.4 ms, against 0.6.0's 48.3% / 12.0 ms).

Overall, loop p99 under that NPC load went from 13.8 ms to 1.5 ms and CPU from 41% to 14%.

**0.8.0 changes found by benchmarking:**
- Publishing serialised the whole area three times (digest, revision, snapshot). Versions replace the digest, and per-room JSON is cached and shared between the live area, its draft and the revision.
- Every publish re-attached the routines of every NPC in the world (5,500 here), cancelling walks in progress. Only NPCs whose routine data changed are re-attached now.
- Exact A* first used L1 / longest jump, which is weak on grids with diagonals; the axis term makes it exact there too. The per-space jump measurement (36 ms on 20,000 rooms) moved to a background job.

## 14. Tests

**New:**
- `test/unit/test_world_building.rb` (13 tests): hierarchy and level order, inheritance order, list accumulation, rules and restrictions, cache invalidation, attribute validation, persistence round trip (zones, terrains, records, room attributes, coordinates, every exit field, coordinate index), exit serialisation, secret discovery (persisted), every condition kind, capacity, terrain requirements, cost and duration, dynamic/temporary/destructible exits, map layout from exits and coordinates with exploration and floors, calendar arithmetic, determinism and validity of every generator, records/routines/schedule validation, diff, and publishing that keeps contents and evacuates removed rooms.
- `test/integration/test_world_building.rb` (11 tests, real connections): permissions and zone ownership; command and menu editors; draft → diff → validate → publish → revision list → rollback (with evacuation) and files on disk; conflict detection and force; generate preview and publish into a zone; templates, cloning (room, prototype, area) and bulk edits; secret exits with `search` and timed travel; weather, conditions as exit requirements, time, calendars and world events; NPC routes, reactions and persisted route state; persistence across a restart (zones, attributes, coordinates, drafts, revisions, conditions, exploration); GMCP `Room.Info`.
- `test/integration/test_world_crash.rb`: SIGKILL after acknowledged building work (publish, draft edit, zone, condition, record); everything is present after restart, and world integrity holds.

**Changed:** the schema-migration test now expects steps [1, 2, 3].

**0.8.0:**
- `test/unit/test_world_v08.rb` (9 tests): A* path lengths equal breadth-first ones on random grids with diagonals and long "portal" exits; the fallback for open spaces; NPC speed, default pace and terrain travel time; cached definition JSON equal to full serialisation after every kind of edit, and versions; publishing skips unchanged rooms and keeps room identity; sliced jobs (results, errors, slices, no-op outside a job); geography validation (loops, terrain data) and copies; objective/requirement/reward/rank parsing and record validation; wallet, reputation and quest log round trip.
- `test/integration/test_world_v08.rb` (6 tests, real connections): legacy commands in a draft (dig with the cursor, rset, rcreate, link, eset, pcreate, pset, reset add, rlist) leave the live world untouched until publish, then apply, and never cross the draft/live boundary; live edits detected by version; geography drafts (zcreate, zedit, tedit, global records, diff, validation refusing an orphaned area), publish, revisions of live edits, rollback and persistence across a restart; geography publish permissions; a full shop/faction/quest run (prices, markup, faction pricing, min_standing, selling, talk, accept, visit/talk/deliver objectives, rewards, ranks, rivals, persistence across a restart); large publish and draft start as background jobs.
- One test expectation changed: the permission message from the new editors now matches the legacy one ("You are not a builder of area 'sanctum'.").

**Result:** 257 runs, 3,874 assertions, 0 failures.

## 15. Limitations

- **A publish is applied over a few loop iterations.** For the ~0.1 s it takes on a large area, players inside may see some rooms already updated and others not (every exit still leads somewhere). Areas under `world.background_rooms` are applied in one step.
- **Live geography edits record one revision each**, and only the last `world.revisions_kept` (50) are kept; use a geography draft for a series of changes.
- **Shops have unlimited stock and no restocking or haggling; quests have no timers or branching.** These are deliberate generic primitives. Content packs add more through the events (`before_buy`, `before_quest_complete`, ...) or by replacing the commands.
- **A quest objective counts items carried, not items in containers.**
- **Shortest means fewest steps**, not least travel time or cost: terrain affects how long a step takes, not which route is chosen.
- **Exploration history grows by one entry per room a character visits**, saved with the character.
- **Maps are 2D per floor.** Without coordinates, rooms whose exits are not geometrically consistent are left off rather than drawn wrongly. Vertical links are shown by highlighting, not drawn.
- **Weather is per region** (the place that sets the climate), not per room. Rooms with their own climate join the simulation when first observed.
- **`random` dynamic exits are not seeded.** Use `hourly`, `daily` or a resolver for repeatable behaviour.
- **Content-pack generators, conditions, resolvers and actions are trusted Ruby** (pinned and sandboxed as in 0.5.0). Builders can only reference them by name.

## What changed in 0.8.0

| 0.7.0 limitation | 0.8.0 |
| --- | --- |
| Legacy building commands edit the live world even in draft mode | They edit the draft, with an editing cursor (`draft goto`) for rooms that exist only in the draft ([§7](#7-online-creation)) |
| Zones, builder terrains and global records have no drafts or history | `draft ... geography`, per-edit revisions, diff, validation and rollback ([§7](#drafts-validation-publishing-revisions-rollback)) |
| Shops, quests and factions are data only | The engine runs them: buying, selling, reputation with ranks and allies, quests with objectives, requirements and rewards ([§8](#8-shops-factions-and-quests)) |
| Publishing 4,900 rooms pauses the game for ~0.5 s | Background job; worst loop gap 9–21 ms; unchanged rooms skipped ([§13](#13-performance)) |
| NPCs walk at a fixed pace on near-shortest paths | Per-prototype `speed`, terrain travel time and exit duration; guaranteed-shortest paths ([§6](#6-npc-routines)) |
