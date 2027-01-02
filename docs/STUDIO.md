# YamiMUD Studio (0.10.0; Statistics Designer 0.11.0)

The studio is a browser-based world-building and administration tool built into the server. It edits the same world, through the same code, as the in-game building commands:

- the same field editors and validators (`Building::Forms`);
- the same permission checks (`WorldBuilding.check_build!`, `can_build?`, `can_build_zone?`);
- the same drafts, revisions, validation, publishing and rollback (`Building::Workspace`, `GeographyDrafts`);
- the same flat-file transactional persistence.

Nothing in it replaces the command line; a builder can switch between the two at any time, even on the same draft.

It has no build step and no third-party code: about 750 lines of vanilla JavaScript and a stylesheet, served by the engine from `public/studio/`.

```yaml
# config/yamimud.yml
studio:
  enabled: true          # off by default
  host: 127.0.0.1        # loopback only unless allow_remote
  port: 4100
```

Then open `http://127.0.0.1:4100/` and log in with a builder (or admin/owner) account.

0.11.0 adds a **Statistics** tab (definitions, calculation preview, live inspector) and four routes under `/api/stats/` (73 in all); see [RPG.md](RPG.md#statistics-designer). 0.12.0 adds a **Resources** tab (definitions, simulation, live inspector) and four routes under `/api/resources/` (77 in all). It also lets admins inspect and change players who are not in the game, from both inspectors; see [RESOURCES.md](RESOURCES.md#resource-designer-studio). 0.13.0 adds an **Equipment** tab (definitions, item, set, recipe, enhancement and loot previews, live inspector) and eight routes under `/api/gear/` (85 in all); see [EQUIPMENT.md](EQUIPMENT.md#world-building-studio).

## Contents

1. [The workspace (1.0.0)](#the-workspace-100)
1. [What it does](#what-it-does)
2. [Builder workflows](#builder-workflows)
3. [Architecture](#architecture)
4. [Security](#security)
5. [API reference](#api-reference)
6. [Testing](#testing)
7. [Measurements](#measurements)
8. [Other 0.10.0 changes](#other-0100-changes)
9. [Limitations](#limitations)

## The workspace (1.0.0)

The Studio is one workspace for every system, built on the same API, with no framework (plain JavaScript, `public/studio/studio-ui.js` for the shared components and `studio.js` for the editors).

**Layout.**
- **Top bar:** breadcrumbs (category › system › area › what is selected), whether you are looking at the live area or editing its draft, undo and redo, Review & publish, and the panel toggles.
- **Navigation:** every system in eight groups: World building, Content creation, Character systems, Combat and gameplay, Economy and resources, Organizations and warfare, Presentation, Administration.
  - Searchable (by name, description or group).
  - Favourites (★) and recently opened editors.
  - Each group folds; it collapses to icons.
- **World explorer:** the zone and area tree, with world search.
- **Work area:** the open system.
- **Inspector:** whatever is selected (below).
- **Activity and validation panel:** what this session did (saves, publishes, errors) and the open area's draft validation on demand.

**Panels.**
- **Resizing:** drag a splitter, or focus it and use the arrow keys.
- **Hiding:** Ctrl+E (explorer), Ctrl+I (inspector), Ctrl+J (activity), Ctrl+B (navigation as icons).
- **What is remembered in this browser:** sizes, open groups and sections, favourites, recents, table columns and page sizes, map options, theme and text size.
- **Screen sizes:**
  - Below 1,100 px wide, the explorer and inspector become drawers; the inspector opens by itself when something is selected.
  - Below 900 px the navigation shows icons.
  - Below 760 px the navigation is a drawer too (☰), and Sign out moves into Settings.

**Themes and accessibility.**
- **Themes:** YamiMUD (the logo's black, ruby and white; default since 1.1.3), slate (the default before), light, high contrast, or follow the system; text size from small to larger (Settings, ⚙).
- **Keyboard and focus:** every control has a label; focus is always visible; the navigation, tables, tree and map work from the keyboard.
- **Motion and contrast:** reduced-motion preferences turn off animation, and a system preference for more contrast raises the default theme's contrast.

**Keyboard** (? lists them):
- **Ctrl+K:** go to a system, area or room.
- **/:** search the world.
- **Ctrl+Z / Ctrl+Y:** undo and redo.
- **Ctrl+S:** save the field being edited.
- **Ctrl+Shift+P:** review and publish.
- **Escape:** closes dialogs and drawers.
- **On the map:** F (fit), Z (zoom to the selection), Delete, Ctrl+A, arrows (pan), + and − (zoom), V, R, L, P and M (tools: select, room, link, paint, marker).

**Inspector.** One inspector shows whatever is selected: rooms, areas, zones, NPCs, objects and prototypes, equipment, quests, dialogue, shops, mechanisms, and records shown under their own kind (territories, properties, factions, vehicles, companions, resource deposits, warfare objectives).
- **Header:** the kind, its name, live or draft, where it is, and its actions (duplicate, locate on the map).
- **Sections:** the fields in collapsible sections (Basics, Placement, Behaviour, Environment, Details, Advanced). Their open state is remembered.
- **Unset fields:** folded away behind "Show N more", so only what matters shows.
- **Room inspector:** exits (marked one-way or elsewhere, each editable, "Go there"), NPCs and objects placed, live contents, and the room's deposits, territories and property, each as a section.

**Structured editors.** The server describes each field with the kind of control it needs, taken from the engine's own schemas (record field types, `Attributes::SCHEMA`, room and exit flags, terrains). The server still validates every value exactly as before.
- **Simple values:** text, long text, whole numbers and numbers (with their range), toggles, choices.
- **Flags:** toggles for the known flags.
- **Lists:** chips.
- **References:** searchable entity pickers.
- **Coordinates:** x, y and z.
- **Records and lists of records:** JSON objects become named rows; lists of records become small tables (modifiers, requirements, conditions, effects); colour codes get a colour picker.
- **Raw JSON:** one click away for experienced builders.
- **Unsaved changes:** a field being edited is marked until saved, and the window title counts them. Enter, a choice or leaving the field saves. Escape reverts.
- **Refused values:** the server's own message appears under the field, which stays unsaved.

**Tables.** Prototypes, records, drafts, changes and revisions use one table component:
- search, sorting and filters;
- choosing columns, and pagination (25 to 250 rows);
- selecting rows for bulk actions (delete, with a confirmation), row actions and a right-click menu;
- status chips, and empty states with the obvious next step.

Sorting and filtering run in the browser over at most the 500 rows a request returns; only one page is built, so long lists stay quick.

**Creating.** "New" starts blank or from any existing prototype or record as a template (every field copied; the server checks it like any new one). Rooms, prototypes and records can be duplicated. Deleting anything asks first and says what happens (removed from the draft, nothing changes for players until it is published).

## What it does

| Area | What the studio offers |
| --- | --- |
| **World explorer** | The geography tree (universe → … → area) as far as the builder may see it: lazily expanded and paginated. Search over rooms, prototypes and areas (bounded scan). Create zones and areas, generate areas procedurally, clone rooms, prototypes and whole areas. |
| **Map editor** | SVG map of one floor of an area, loaded window by window (at most 3,000 rooms per request), with pan and zoom. Rooms are coloured with their terrain's symbol and colour. **Room positions:** rooms with coordinates sit at them. Rooms without coordinates are placed by following exits, shown dashed, and get coordinates when dragged. **Exit styles:** hidden, secret, conditional, door and cross-area exits are drawn differently; up and down exits are marked. **Tools:** select (click, shift-click for several), drag to move, add room, link exit (draw from one room to another; any exit name, any area), delete, bulk edit of any room field over the selection, and floor up/down. **Placements:** NPCs and objects placed in a room (resets) are shown and edited. Coordinates are optional and only drawn: movement is still room to room through exits. |
| **Map improvements (1.0.0)** | **Navigation:** smooth pan and zoom (around the cursor; it draws from what it has and fetches the window around the view when it stops), fit the area, zoom to the selection, a floor selector. **Detail follows the zoom:** plain coloured cells far out, terrain symbols, up/down markers and placement dots closer, room names close up. **Exits:** two-way exits are one line, one-way exits an arrow. **Overlays** (on request): territory outlines (a colour per territory), property outlines, resource deposits. **Find:** search highlights matching rooms and dims the rest; Enter selects them and zooms. **Selection:** Shift-click or Shift-drag selects several; a selection bar bulk-edits, zooms to, duplicates or deletes them; right-click menus on rooms and on empty map. **Also:** a legend, a grid rooms snap to when dragged, and a gold frame while editing a draft. Coordinates stay drawing metadata: movement is still room to room. |
| **Inspector** | Every room, exit, area, zone, prototype and record field, with the same help text and validation as `redit`/`aedit`/`zedit`/`oedit`/`medit`/`recedit`, as structured controls in sections (see [The workspace](#the-workspace-100)). Saves on Enter, a choice or blur. Optimistic concurrency with etags. |
| **NPC designer** | NPC prototypes with a structured mind editor: personality, occupation, home/work/market, work hours, wage, the six trait sliders, enabled activities, food/gather/sell lists, schedule and need overrides, detail mode. Removing the mind turns it back into a simple routine NPC. |
| **NPC inspection** | Live NPCs of an area, paginated. For one NPC: current activity and phase, needs as bars, every option's score right now, traits, memories, relationships, knowledge, inventory and wallet. Refreshes every 4 s. "Decide now" makes it think immediately. |
| **Dialogue designer** | Node graph (drag to arrange; positions are saved in the record as `layout`) with choices, redirects and `next` links drawn as edges. Per-node editor for text, choices (conditions `if`, effects `do`, `once`), redirects and end. **Checks:** unreachable nodes, missing targets, unknown quests, rooms and prototypes referenced in conditions and effects, plus the engine's own dialogue check. **Preview:** runs the conversation against a pretend player state (flags, quests, money, affinity, items, factions…) without touching the world; hidden choices say which condition hid them. |
| **Quest designer** | Structured editor (objectives, prerequisites, steps, rewards, repeatable, giver) and a chain graph of prerequisites. **Checks:** unknown quests, requirement cycles (Tarjan), impossible faction standings, missing rooms, prototypes, givers and reward items, and quests with no objectives. |
| **Economy: Shops** (a view of the Economy tab since 0.22.1; before, a second Economy tab whose code was shadowed) | Every managed shop: stock, maximum, supply multiplier, current price, wallet, budget spent, restock schedule; restock now. Resource nodes grouped by area and yield (quantity/maximum, empty nodes). A live activity feed: purchases, sales, harvests, restocks and mechanism changes, kept as the last 500 events. Shop economics are edited as record fields. |
| **Mechanism designer** | Mechanisms (prototypes with a `mechanism` spec) as a graph: signal links between them by channel, exit effects, condition effects. JSON spec editor and a behaviour preview. The preview follows an action from a state through its effects and the chain of linked mechanisms, using the definitions only. |
| **Environment manager** | Calendars (time, date, season, phase, scale) with "set time" (admin); weather regions with "set weather" (admin); active conditions with intensity (set and clear, scoped to what the builder may build); condition-type and world-event records; events with fire counts and "fire now" (admin). |
| **Water, Air & Space (1.1.5)** | A tab with five views. **Definitions:** kinds of environment, atmospheres, gravity profiles, movement capabilities, exposures, traits, hulls, life support, vessel drives and weapon rules, as global records in the geography draft (forms, validation, history, publishing, rollback; admins edit). **Places:** the rooms of an area as a table of their conditions; each value shows whether it comes from the room, its area or zone, its atmosphere or its kind, and is changed in the area's draft. **Equipment and vessels:** what items, NPCs and vehicles protect from, allow, breathe or are made of, edited on the prototype. **Preview:** a room and somebody with chosen equipment, skills and flags: whether they get in, what it does to them and when. From data only; nobody is sent there. **Live** (admins): who is exposed to what, vessels with their compartments, and the areas that are older than the environments ([Older areas](ENVIRONMENTS.md#older-areas)). Layers are painted, and depth, height, pressure or gravity shown, in the map editor |
| **Combat (0.14.0)** | Designer for every combat definition (modes, range bands, projectile types, area patterns, anatomies, injuries, states, behaviours, death and reward policies, scenarios, actions, policy) as global records in the geography draft. Attack preview (two builds, an action, a defense, a distance; N trials through the real pipeline with timing, costs, defense and contact rates, damage before and after mitigation, a histogram and one traced strike), trajectory and area previews from a room, a simulator (batches, jobs up to 100,000 battles, exact replays, report export) in a separate worker process, and for admins live engagements with log export and ending a fight. See [COMBAT.md](COMBAT.md#world-building-studio). |
| **Vehicles & Mounts (0.15.0)** | Designer for every vehicle definition (categories, scales, movement modes and profiles, crew roles, interiors, sensors, control, damage and power policies, states, blueprints, mount behaviours, autonomy profiles, policy) as global records in the geography draft, and the vehicle prototypes. Vehicle preview: effective statistics, resources, power budget, mass, heat, cargo, movement per mode, armour and scale, positions, free slots, weapon compatibility and what a pilot contributes, for a prototype with chosen components, against live or draft definitions, computed from data (nothing spawned). Admins: live vehicles and restoring one. Routes `GET /api/vehicles/defs`, `POST /api/vehicles/preview`, `GET /api/vehicles/live`, `POST /api/vehicles/restore`. See [VEHICLES.md](VEHICLES.md#world-building-studio). |
| **Equipment: Advancement and Resonance (0.23.0)** | Two views of the Equipment tab. **Advancement:** an item from a prototype taken from one level of a track to another: each level's tier, chance, failure, materials, money, resources and service, the totals, and every attribute before and after. **Resonance:** items worn together with their levels and slots: each category's points, every item's share and weight, thresholds reached and their bonuses. Throwaway items only; live or draft definitions. Tracks, tier schemas, progression resources, services and resonance categories are global records in the geography draft (Definitions). Routes `POST /api/gear/preview/advancement`, `POST /api/gear/preview/resonance`. See [ADVANCEMENT.md](ADVANCEMENT.md#studio). |
| **Equipment: Ranks (1.0.0)** | Every equipment rank track's factors, thresholds and appearance effects (edited as `equipment_rank` global records in the geography draft; effects in Appearance), and a calculator: items worn together with levels and slots, or a live NPC or player (admins), with live or draft definitions: each item's score and weight, the total, the rank, the next and its look. Route `POST /api/gear/preview/ranks`. See [ADVANCEMENT.md](ADVANCEMENT.md#equipment-ranks). |
| **Skills (1.0.0)** | Skill categories and the skill tree (roots, branches, specializations, prerequisites), techniques (skills, alternatives, mode, action) and trainers, as `statistic` (scope `skill`), `stat_category`, `skill_technique`, `skill_trainer` and `skill_policy` records in the geography draft with its validation (circular dependencies and rank names included), publishing and audit (admins edit); a skill's progression preview: each rank's threshold and experience at given statistics and what opens there (`GET /api/skills/defs`, `POST /api/skills/preview`). See [docs/SKILLS.md](SKILLS.md#studio). |
| **Equipment: Ascension (1.0.0)** | Ascension tracks (an `enhancement`'s `ascension` field: tiers, capacities, reversion) and specializations (`equipment_specialization` records), edited in the geography draft with its validation, review, publishing, rollback and audit; a preview of an item taken from one tier to another: every tier's costs, chance, requirements, capacities and bonuses, the item before and after (with specializations), which specializations suit it, and what reverting gives back (`POST /api/gear/preview/ascension`). Nothing is created. See [docs/ASCENSION.md](ASCENSION.md#studio). |
| **Companions (0.26.0)** | A tab with three views. **Designer:** every companion definition (categories, templates, acquisition, personalities, growth, care, bond, abilities, evolution, rebirth and ascension, fusion and augmentation, breeding, summons, synchronization, recovery, storage, the policy) as global records with summaries (drafts, publishing, rollback, validation; admins edit). **Template preview:** a template at a chosen level, rebirth count, ascension tier and bond: statistics at level 1 and at that level (fixed growth exactly, random growth as its range), the experience curve, the evolution tree with requirements and costs, abilities and how they are learned, bond milestones, care, acquisition and other costs, recovery, equipment slots and appearance, against live or draft definitions; nothing is spawned. **Live** (admins): companions in the world with owner, status, level, bond and pending timers. Routes `GET /api/companions/defs`, `POST /api/companions/preview`, `GET /api/companions/live`. See [COMPANIONS.md](COMPANIONS.md#studio). |
| **Extraction (1.0.0)** | A tab with four views. **Definitions:** categories, qualities, resources, activities, deposit types, deposits, machines and the policy as global records (drafts, publishing, rollback, validation; admins edit). **Monitor:** every deposit's live state (worked out to now), totals taken and regrown by resource, running machines. **Yield simulator:** an activity on a deposit or type at a skill and tool, over many cycles, touching nothing. **Administration** (admins): set, reset, refill, exhaust, clear effects, audited, and the log. The **room inspector** lists a room's deposits and lets its builders place new ones as their area's own records. Routes `GET /api/extraction/defs`, `GET /api/extraction/deposits`, `GET /api/extraction/room`, `POST /api/extraction/simulate`, `GET /api/extraction/log`, `POST /api/extraction/admin`. See [EXTRACTION.md](EXTRACTION.md#studio). |
| **Territory (1.0.0)** | A tab with four views. **Territories:** every territory with its type, level, state, holder, parent and extent (filtered by type and state); one opened shows its statistics, the policies in force, upkeep, officers, pending claim and offer, its boundary with border rooms marked, and its history; admins assign a holder, set a state, a statistic or a policy, add or remove rooms, repair it, or sweep (all audited). **Definitions:** territory types, territories, alliances and the policy as global records (drafts, publishing, rollback, validation; admins edit), with the valid state changes. **Validation:** overlaps, missing rooms, rooms outside their parents, broken contiguity, impossible states. **Audit** (admins). The room inspector lists the territories holding the room, outermost first, and whether it is on their border; admins add or remove it. Routes: `GET /api/territory/defs`, `/list`, `/show`, `/room`, `/validate` (builders), `GET /api/territory/audit`, `POST /api/territory/admin` (admins) ([TERRITORY.md](TERRITORY.md#studio)) |
| **Faction Warfare (1.0.0)** | A workspace under Organizations and warfare with ten views. **Wars:** each war in progress with its sides, score, territories and end; details (objectives, contribution ranking, log); admins end a war (confirmed). **Objectives:** state, holder, capture progress and structure bars, why a capture is blocked; admins set one. **Factions:** members, ranks and permissions, applications, diplomacy, history, treasury, supplies; admins dissolve one (confirmed). **Diplomacy**, **Logistics**, **History** (finished wars, rankings), **Simulation** (capture time under this world's formulas, read-only), **Definitions** (every warfare record, live or in the geography draft, with templates; edited through drafts, publishing and rollback), **Validation**, **Audit** (admins). Routes: `GET /api/warfare/defs`, `/overview`, `/faction`, `/war`, `/history`, `/validate`, `/simulate` (builders), `GET /api/warfare/audit`, `POST /api/warfare/admin` (admins) ([WARFARE.md](WARFARE.md#the-studio)) |
| **Construction (1.0.0)** | A workspace under Organizations and warfare with six views. **Structures:** every structure with its blueprint, owner, place, state and condition (filtered); one opened shows its rooms and exits, permissions, utilities and history; admins protect it, set its durability, give it another owner or remove it (confirmed). **Projects:** every project in progress with its stage, progress and what holds it up; details (stages, contributions, workers); admins finish or cancel one. **Blueprints:** a preview of what a blueprint costs in all and the rooms and exits it would make, with a plan, its functions, utilities, terrain, ownership and upgrade path; nothing changes in the game. **Definitions:** categories, blueprints, zones, utilities, workers and the policy as global records (drafts, publishing, rollback, validation; admins edit). **Validation** and **Audit**. Builders see structures and projects only in areas they may build in. With Overlays on, the map marks rooms players built, what stands at a site and what is being built there. See [CONSTRUCTION.md](CONSTRUCTION.md#the-studio). |
| **Achievements & Rankings (1.0.0)** | A workspace under Character systems with nine views. **Overview:** the season (start, end, history), achievements awaiting review (approve or deny, with a note), the policy, a tick, a rebuild of the boards. **Achievements, Titles, Records, Leaderboards:** the definitions, live or in the geography draft, with the problems a draft would add; criteria, rewards and how many hold each achievement; how each title reads and whether it has effects; each record's source and the built-in sources; live standings a page at a time. **Players** (admins): one character's achievements, titles, records and audit; give, revoke, set a record, write into the hall of fame, record a legacy. **Hall of fame**, **Validation**, **Audit**. Definitions are records (drafts, review, publishing, rollback). See [ACHIEVEMENTS.md](ACHIEVEMENTS.md#the-studio). |
| **Property (1.0.0)** | A tab with four views. **Properties:** every property with its type, state, owners, rooms, listing and value (filtered by type and state); one opened shows its capacity, lease, listing or auction, rooms and entrances, permissions, charges, furniture, statement and history; admins assign or release owners, list or unlist it, end a lease, set a role's permissions, add or remove rooms, repair it, remove it safely, or sweep (all audited). **Definitions:** property types, properties, tiers, furnishing categories, lease templates, services, remodelling templates and the policy as global records (admins edit), with the default permissions by role. **Validation** and **Audit** (admins). The room inspector shows the room's property and whether it is an entrance; admins add the room to one. Routes: `GET /api/property/defs`, `/list`, `/show`, `/room`, `/validate` (builders), `GET /api/property/audit`, `POST /api/property/admin` (admins) ([PROPERTY.md](PROPERTY.md#studio)) |
| **Notes & Boards (1.0.0)** | A tab with four views. **Definitions:** categories, boards (scope, places, access, members, anonymity), note types, journal folders, writing materials and the policy as global records (drafts, publishing, rollback, validation; admins edit), with where each physical board stands. **Preview:** a board's list or a note as players see it, at a width, for a live board or a draft record, from a sample (nothing written, no one's notes shown). **Boards** (admins): counts and reports per board, its notes page by page with pin, lock, archive, delete, restore and purge, audited; private boards only on an explicit, logged ask. **Moderation** (admins): reports and the moderation log. Routes `GET /api/notes/defs`, `POST /api/notes/preview`, `GET /api/notes/boards`, `GET /api/notes/board`, `POST /api/notes/action`, `GET /api/notes/moderation`, `POST /api/notes/resolve`. See [NOTES.md](NOTES.md#studio). |
| **Parties (1.0.0)** | A tab with three views. **Designer:** roles, reward types and the policy (in words, with the pack hooks loaded) as global records (drafts, publishing, rollback, validation; admins edit). **Simulate rewards:** members with damage, damage prevented, healing, damage taken, support, level, idle time, presence and connection: how a pool would be shared by each method under the live or draft policy, caps and exclusions applied; nothing changes. **Live** (admins): every party with members, positions, roles, following, ready answers, invitations, rolls, instances, marks and history; staff actions (disband, remove, set leader, clear marks, cancel a ready check), audited. Routes `GET /api/parties/defs`, `POST /api/parties/simulate`, `GET /api/parties/live`, `GET /api/parties/show`, `POST /api/parties/action`. See [PARTIES.md](PARTIES.md#studio). |
| **Appearance: Scene (0.25.0)** | A view of the Appearance tab. Several characters, NPCs, companions, mounts (ridden or not), vehicles and mechs together, each with:<br>• a prototype<br>• props, flags and transformations<br>• its own effects<br>• states and power<br>• a kit at chosen advancement levels<br><br>The room can be lit, dim or dark, and the observer has flags and a display mode. The view shows:<br>• the room listing<br>• each description<br>• each entity's own effects with sources, places and intensities<br>• scores<br>• movement and action lines<br>• the GMCP each observer gets<br><br>Live or draft definitions; throwaway objects only. Route `POST /api/appearance/scene_preview`. See [EFFECTS.md](EFFECTS.md#studio). |
| **Appearance: Equipment effects (0.24.0)** | A view of the Appearance tab. Effect categories, effects and appearance scores as global records with summaries (drafts, publishing, rollback, validation; admins edit). **One effect:** every text in every display mode with chosen colours or style, on an item, with why it does or doesn't show. **Fully equipped:** an NPC, mount, vehicle or mech with what it spawns with plus items at chosen advancement levels and effects: description, room line, each item's effects, sources, scores and tags, combined wearer effects, each display mode and the GMCP an observer gets, lit, dim or dark, live or draft. Routes `POST /api/appearance/effect_preview`, and `POST /api/appearance/preview` with `equipped` and item specs. See [EFFECTS.md](EFFECTS.md#studio). |
| **Appearance (0.22.1)** | Three views. **Designer:** attributes, templates (as written and as resolved), anatomical features, disguises, transformations, modifications, visible conditions and the recognition policy, as global records in the geography draft (admins edit; builders read). **NPCs, mounts, vehicles, items:** each prototype's `appearance` field (look, coverage, cosmetics) in a JSON editor, saved to its area's draft. **Preview:** text from a stranger's, an acquaintance's and a discerning acquaintance's point of view, with unsaved changes, items worn in layers, disguises, transformations and lit, dim or dark rooms, against live or draft definitions, built from throwaway objects never put in the world. Routes `GET /api/appearance/defs`, `POST /api/appearance/preview`. See [APPEARANCE.md](APPEARANCE.md#studio). |
| **Economy (0.20.0)** | Designer for every economy definition (currencies, banks, economic regions, tax policies, marketplaces, production facilities, warehouses, trade routes, economy policy) as global records in the geography draft, with the economy's own checks. Definitions are kept apart from balances: publishing or rolling back never changes an account, listing, shipment or escrow. Preview: a shop's buy and sell quote with its taxes and price factors, and how a currency formats and parses amounts, against live or draft definitions. Admins: live supply, treasuries, listings, businesses, facilities, shipments and audit problems. Routes `GET /api/economy/defs`, `POST /api/economy/preview`, `GET /api/economy/live`. See [ECONOMY.md](ECONOMY.md#studio). |
| **Triggers & Timers (1.3.0)** | Every trigger with its target, event, state and counts; one opened says in words what it waits for, asks and does, with its records (edited as any record: drafts, publishing, rollback, validation). *What would happen* tries it on somebody who is online, or on nobody, and does nothing. Switching on and off, forgetting cooldowns and limits. A trace: what triggers do as they do it, bounded in time and lines. Timers with each clock, start, stop, hold and go on. A condition tried part by part, and the lists of events, actions and conditions. See [TRIGGERS.md](TRIGGERS.md), [TIMERS.md](TIMERS.md), [CONDITIONS.md](CONDITIONS.md). |
| **Import & Export (1.3.0)** | Areas, zones and records as a file, without accounts, owners or what players built; reading one: what it would change first, then all or nothing. Admins. See [PORTABLE.md](PORTABLE.md). |
| **Diagnostics (1.3.0)** | Memory, entities, fights, tasks, listeners, packs, saving and connections; the numbers kept and compared; a search for what should be gone, by a button only. Admins. See [DIAGNOSTICS.md](DIAGNOSTICS.md). |
| **Presentation (1.0.0)** | Help files (every entry your role may read, with its category, kind, source and permission; write or override one with a live page preview), help categories, colour themes (edit roles and watch a sample screen change), message templates (try wording with sample values), *(1.0.12)* combat presentation (the feed previewed in every mode, narration templates and the settings record), a prompt designer and an output preview of any read-only screen, each in a chosen theme, width, character set, detail and screen-reader mode, rendered by the server as a truecolor client shows it. Help files, categories, themes and messages are global records in the geography draft (admins edit). Routes `GET /api/presentation/defs`, `POST /api/presentation/preview`. Help files, here and through the general record routes, are shown only to roles that may read them ([HELP.md](HELP.md#permissions)). See [PRESENTATION.md](PRESENTATION.md#the-studio). |
| **Drafts and publishing** | Every edit goes to a draft: the area's draft, or the geography draft for zones and global/zone records. The top bar says LIVE or DRAFT, with the editors and whether the live area changed since. **Undo/redo** per builder (Ctrl+Z / Ctrl+Y). **Review & publish (1.0.0):** counts of what is added, changed and removed, errors and warnings; the changes as a table (filter by change and kind) where each opens the live and draft versions side by side, field by field, or the entity in its editor; validation errors and warnings; live-change detection and occupants who would be moved; publishing only after a confirmation that shows the summary, validation and message (with "overwrite live changes" when the live area changed since); discarding after a confirmation. **History:** revisions with diffs and rollback (confirmed; recorded as a new revision). Editing a field never publishes. |

The studio does **not** run Ruby. Content-pack definitions (personalities, needs, activities, terrains…) are listed read-only. Their code hooks appear only as names ("(code)"). Everything a builder can change through the studio is data, checked by the same validators as the command line.

## Builder workflows

**Laying out a new area.**
1. In the explorer, **+ Area** creates `key` as a draft (in a zone if given).
2. Open it. With **Add room**, click empty cells to create rooms at those coordinates.
3. With **Link exit**, drag from one room to another, or to an empty place for a new room there *(1.1.4)*. Neighbouring cells get the compass direction. Otherwise you are asked for a name: `door`, `portal`, `up`… The reverse exit is added when the direction has one.
4. With **Paint**, drag over rooms to give them a terrain or a layer *(1.1.4)*; or select rooms (shift-click), then **Bulk edit…** → `terrain` `forest`. Dragging one of several selected rooms moves them all. **Map…** has the rest: moving the whole area, copying a floor, map spaces, ways into other areas, checking the map ([Maps](MAPPING.md#studio-tools)).
5. **Review & publish** shows the diff and validation; **Publish**.

**Generating and refining.**
1. **Generate** → type `dungeon`, params `rooms=40`, seed. **Preview** draws floor 0 without creating anything.
2. **Create as draft**.
3. Rename rooms, add exits to an existing area: in the room inspector, **+ Exit (any name, any area)** accepts `otherarea:room` (live rooms only).
4. Publish.

**Placing NPCs and objects.**
1. **Objects**/**NPCs** → **+ New**.
2. Edit fields (for NPCs, the Autonomy section).
3. On the map, select a room → **+ Place NPC/object**, giving the prototype and a limit. Placements appear as a dot on the room.

**Designing a conversation.**
1. **Dialogue** → **+ New dialogue** (`where` = an area key, `zone:<key>` or `global`).
2. **+ Node**, drag nodes to arrange them, select one, edit its text and choices, **Apply & save**.
3. **Check** lists unreachable nodes and bad references.
4. **Start preview** walks through it as a pretend player.
5. Attach it to an NPC through the prototype's `dialogue` field.

**Working together.** Two builders can edit the same draft:
- The top bar lists who has edited it.
- An edit to a room, prototype or record someone else changed since you loaded it is refused (409). The inspector then reloads the current version.
- Undo only undoes your own edits. If someone edited the same thing after you, undo asks before overwriting (409, then "undo anyway").
- Publishing warns when the live area changed since the draft began, and needs **force** to overwrite.

**Recovering.** **Drafts** → **Review** (or "Geography draft / revisions") lists revisions; **diff** compares one with live; **rollback** makes it live again as a new revision. Large areas roll back in the background.

## Architecture

```
browser ── HTTP/1.1 (loopback) ──> Studio::HTTP    non-blocking listener, polled by the game loop
                                     │  static files (fixed whitelist) / JSON API
                                     ▼
                                   Studio::API      sessions, CSRF, origin, roles, routing, audit
                                     │
             ┌───────────────┬───────┴────────┬───────────────┐
     Endpoints::World  Endpoints::Content  Endpoints::Live  Endpoints::Drafts
             │               │                │               │
             └──── WorldBuilding helpers, Forms, Workspace, Validator, Gameplay, Brain ────┘
                         (the same code the in-game building commands use)
```

- **One thread, no locks.** The listener is polled from the game loop like the other listeners, so every request runs on the loop with the world consistent.
- **Bounded requests.**
  - Lists are paginated (`limit` ≤ 500, `offset`).
  - Searches stop after 60,000 candidates.
  - Map windows hold at most 3,000 rooms.
  - Generation previews hold at most 4,000 rooms.
  - The world is never sent whole.
- **Background jobs.** Work that grows with the size of an area runs as a sliced background job (`Jobs`), and the endpoint answers **202** until it is done. This applies to areas of `world.background_rooms` rooms or more (default 1,000):
  - starting a draft, validation and publishing;
  - draft and revision diffs, and rollback.
  The browser (or any client) polls.
- **Edits go to drafts.** Room, exit, area, prototype, placement and area-record edits go to the area's draft, started on the first edit. Zone and global/zone-record edits go to the geography draft. The live world changes only when a draft is published, and the in-game rules (`world.draft_only`, etc.) apply unchanged.
- **Undo/redo** (`Studio::History`). Each edit records JSON snapshots of what it touched before and after: a room, a prototype, the area's metadata, or the geography. Undo restores the "before"; it is refused (409) if what it would overwrite changed since, unless forced. Histories are per builder within a draft, live as long as the draft object, hold 100 entries, and are kept in memory.
- **Concurrency.** Room, prototype and record reads return an `etag` (a hash of the stored JSON). A write that carries an etag fails with 409 and the current etag when the object changed since.
- **Sessions.** In memory, at most 10 per account. They expire after 30 minutes idle or 12 hours in all; logging out ends them. The account's role is read on every request, so a builder demoted while logged in loses access at once.
- **Live data.**
  - **Economy feed:** the studio subscribes to the engine's event bus (`bought`, `sold`, `harvested`, `shop_restocked`, `mechanism_changed`) and keeps the last 500 events.
  - **NPC inspection:** reads the brain's `explain`, which is also used by the `mind` command.

Files: `lib/yamimud/studio/{http,sessions,api,history,preview}.rb`, `lib/yamimud/studio/endpoints/{world,content,live,drafts}.rb`, `public/studio/{index.html,studio-ui.js,studio.js,studio.css}`.

The front end (1.0.0) has no framework and no third-party code. `studio-ui.js` holds the shared components (preferences, sections, the data table, structured field editors, entity picker, dialogs, menus, notifications, shortcuts, splitters); `studio.js` holds the workspace and the editors; `studio.css` holds one design system of tokens and themes. Everything from the server is built as nodes and text, never HTML. Styles are classes or CSSOM properties, never inline style attributes, so the strict Content-Security-Policy (`style-src 'self'`) holds; the colours of presentation previews and charts were blocked by it before 1.0.0 and now show.

## Security

| Threat | Protection |
| --- | --- |
| **Unauthenticated access** | Every `/api/` request except `login` needs a session cookie (`yamimud_studio`, HttpOnly, SameSite=Strict, `Secure` with `studio.secure_cookie`). Login goes through `Engine.authenticate`: the same password hashing worker pool, per-host and per-account failure limits and lockouts as Telnet logins (429 when limited). Only accounts with the `build` capability get a session (403 otherwise). |
| **Authorization** | Enforced on the server for every operation, read or write:<ul><li>Areas: `can_build?` (owner, area builders, zone owners up the tree, or admin). A draft's own editors may see a new area's draft.</li><li>Zones and zone records: `can_build_zone?`.</li><li>Admin only: global records, new universes, areas outside a zone, zone deletion, time, weather and events.</li><li>Conditions: only on scopes the builder can build.</li><li>Live NPCs, prototypes, maps, search results and records are filtered by the same checks.</li></ul>Publishing and rollback use `check_publish!`/`check_geo_publish!` as the commands do. |
| **Cross-universe access** | A builder sees only the zones they own and the areas they may build. Searches, trees, record lists and mechanism graphs are filtered. A direct request for another universe's room, area, zone, record or NPC returns 403. Exits into other areas must lead to live rooms in areas the builder may build; a refusal does not reveal whether the room exists. The in-game `link`, `dig` and `xedit … create` commands now enforce the same rule through a shared check (`WorldBuilding.check_link_target!`). |
| **CSRF** | Changes must be POST with `Content-Type: application/json`, which a plain HTML form cannot send. They must also carry the session's CSRF token in `X-CSRF-Token` (compared in constant time) and, when the browser sends an `Origin`, come from the studio's own origin or one in `studio.allowed_origins`. The cookie is SameSite=Strict. |
| **Malicious input** | Request line and headers: at most 16 KB, GET and POST only. Body: at most `studio.max_body_kb` (512 KB). A request must arrive within 10 s and its response be taken within 30 s. Ids and keys are checked against the identifier grammar (400 otherwise). Field values go through the editors' validators; JSON values are parsed and checked (`Records.check`, `AI::Spec`, `Interact::Specs`…). At most 64 connections at once. |
| **Cross-site scripting** | The browser code inserts every server value as text (never as HTML), so names and descriptions cannot inject markup. Content Security Policy `default-src 'self'` with no inline script or style; `frame-ancestors 'none'`, `X-Frame-Options: DENY`, `nosniff`, `no-referrer`, `no-store`. |
| **Path traversal** | Static files come from a fixed whitelist (`/`, `/studio.js`, `/studio-ui.js`, `/studio.css` and five typefaces under `/fonts/`, the web client's); no part of a request path ever reaches the filesystem. Data files are named by the workspace from validated keys only. |
| **Arbitrary Ruby execution** | None through the studio. It edits data; content-pack code (hooks, resolvers, lambdas) is only listed. Dialogue and mechanism previews evaluate the built-in condition and effect grammar on a pretend state; content-defined code is reported as "not previewed". |
| **Network exposure** | Listens on loopback by default. A non-loopback `studio.host` is refused unless `studio.allow_remote` is set, and should then sit behind TLS (`secure_cookie: true`). |
| **Accountability** | Every write is logged to the audit log (`STUDIO <account> <path> <summary>`), as are publishes and rollbacks. |

## API reference

All endpoints are under `/api/`. GET parameters go in the query string; POST bodies are JSON objects. Responses are JSON.

| Status | Meaning |
| --- | --- |
| 200 | Done. |
| 202 | Accepted and working in the background; ask again. |
| 400 | Malformed request (bad JSON, id or parameter). |
| 401 | Not logged in. |
| 403 | Not permitted (also wrong CSRF token or origin). |
| 404 | No such thing. |
| 409 | Conflict (stale etag, conflicting undo); the body has `current`. |
| 413 | Body too large. |
| 422 | Validation failed (the message is the validator's). |
| 429 | Too many failed logins. |

`where` (records) is `global`, `zone:<key>` or an area key. Pages: `limit` and `offset`, answered with `total`.

### Session

| Method | Path | Parameters | Result |
| --- | --- | --- | --- |
| POST | `/api/login` | `account`, `password` | account, role, admin, `csrf`; sets the cookie |
| GET | `/api/session` | – | the same, for the current session |
| POST | `/api/logout` | – | ends the session |

### Explorer and map

| Method | Path | Parameters | Result |
| --- | --- | --- | --- |
| GET | `/api/tree` | `parent` (zone key; empty = top) | child zones (with level, owners) and a page of areas |
| GET | `/api/search` | `q`, `kind` (room, proto, area), `limit` | matches the builder may see; `truncated` if the scan stopped |
| GET | `/api/terrains` | – | terrain ids with symbol, colour, movement cost, travel time |
| GET | `/api/area` | `area` | the area's fields and counts; `stale` if live changed since its draft |
| POST | `/api/area/create` | `key`, `name`, `zone` | a new area, as a draft |
| POST | `/api/area/set` | `area`, `field`, `value` | edits a field in the draft |
| GET | `/api/rooms` | `area`, `limit`, `offset` | a page of rooms |
| GET | `/api/map` | `area`, `space`, `z`, `x0` `y0` `x1` `y1`, `overlays` | the rooms of one floor in a window, with position, terrain, symbol, colour, flags, placements and exits; `floors`, `bounds`, `truncated`. With `overlays=1` (1.0.0) each live room also has `overlay`: its territories (outermost first), its property (and whether it is an entrance), its number of resource deposits; rooms with none are left plain |
| GET | `/api/room` | `id` | fields, exits (with their fields), placements, live contents, `etag`. Every field list (rooms, exits, areas, zones, prototypes, records) also gives each field's `kind`, `group` and, where known, `options` and `range` (1.0.0). Structured fields (`hash`, `json`, `list_text`, and any nested list or object) also carry `json`, the value itself, beside the text `value`. A list holding objects or lists now shows as JSON in `value` too, where it used to show as Ruby text |
| POST | `/api/room/set` | `id`, `field`, `value`, `etag` | edits a field |
| POST | `/api/room/create` | `area`, `name`, `key`, `x` `y` `z`, `from`, `dir`, `back` | a new room, optionally linked from `from` |
| POST | `/api/room/delete` | `id` | removes it from the draft |
| POST | `/api/room/move` | `id`, `x` `y` `z` | sets its coordinates |
| POST | `/api/exit/create` | `room`, `dir`, `to`, `back` | an exit (to any visible live room, or a room of the draft) |
| POST | `/api/exit/set` | `room`, `dir`, `field`, `value` | edits an exit (flags, requires, cost, duration, door, key, description…) |
| POST | `/api/exit/delete` | `room`, `dir` | removes it |
| POST | `/api/bulk` | `area`, `ids` (or `all`), `field`, `value` | one room field over many rooms (one undo step) |
| GET | `/api/map/info` | `area` | map spaces with their floors, layers, kinds of marker, the area's markers, rooms on one place, how many rooms have no coordinates *(1.1.4)* |
| GET | `/api/map/links` | `area` | ways out of the area and into it |
| GET | `/api/map/check` | `area` | the map's part of validation: `severity`, `message`, `rooms` |
| POST | `/api/map/move` | `area`, `ids` (or `all`), `dx` `dy` `dz`, `check` | moves rooms; rooms without coordinates that stay get the place where the map shows them, in the same step (`settled`, *1.1.7*); `check`: only which would land on another (`clashes`) |
| POST | `/api/map/settle` | `area`, `ids`? | gives rooms without coordinates those the map shows them at |
| POST | `/api/map/floor` | `area`, `space`, `z`, `to`, `link`, `ids`?, `force` | copies a floor, with the ways inside it; `link`: up and down between each room and its copy |
| POST | `/api/reset/add` | `area`, `room`, `proto`, `limit` | places an NPC or object |
| POST | `/api/reset/delete` | `area`, `id` | removes a placement |

### Zones

| Method | Path | Parameters | Result |
| --- | --- | --- | --- |
| GET | `/api/zone` | `key` | fields, record counts |
| POST | `/api/zone/create` | `level`, `key`, `name`, `parent` | a zone, in the geography draft |
| POST | `/api/zone/set` | `key`, `field`, `value` | edits it |
| POST | `/api/zone/delete` | `key` | removes it (admin) |

### Prototypes, generation and cloning

| Method | Path | Parameters | Result |
| --- | --- | --- | --- |
| GET | `/api/protos` | `area`, `kind` (item, npc), page | prototypes |
| GET | `/api/proto` | `id` | fields, data, `placed` and `live` counts, `etag` |
| POST | `/api/proto/create` | `area`, `kind`, `key`, `name` | a new prototype |
| POST | `/api/proto/set` | `id`, `field`, `value`, `etag` | edits it (`mind`, `mechanism`, `resource`… are checked) |
| POST | `/api/proto/delete` | `id` | removes it |
| POST | `/api/generate/preview` | `type`, `params`, `seed` | the rooms the generator would make (≤ 4,000), nothing created |
| POST | `/api/generate/create` | `type`, `params`, `seed`, `area`, `zone` | a generated area, as a draft |
| POST | `/api/clone` | `kind` (room, proto, area), `source`, `key`, `area` | a copy in the draft (an area: a new draft) |

### Environments *(1.1.5)*

| Method | Path | Parameters | Result |
| --- | --- | --- | --- |
| GET | `/api/environs/defs` | – | every definition, live and (if there is one) in the geography draft, the fields of each kind, media, switches, policy |
| GET | `/api/environs/areas` | – | areas one may build in, with what is unusual in them and whether they stay ordinary |
| GET | `/api/environs/places` | `area` | its rooms (up to 2,000) with their conditions: value and origin |
| GET | `/api/environs/protos` | `kind`, `all` | items, NPCs or vehicles with what they say of environments; `all=1`: the others too |
| POST | `/api/environs/proto` | `id`, `environment`, `etag` | writes it into the area's draft |
| POST | `/api/environs/preview` | `room`, `items`, `skills`, `flags`, `values`, `draft` | what the room does to such a person |
| GET | `/api/environs/live` | – | exposed people, vessels, older areas (admin) |
| POST | `/api/environs/switch` | `area` or `all`, `on` | applies environments to an older area, or not (admin) |

### Records, quests, dialogue and mechanisms

| Method | Path | Parameters | Result |
| --- | --- | --- | --- |
| GET | `/api/records` | `type`, `where`, `q`, page | records the builder may see |
| GET | `/api/record` | `type`, `id`, `where` | data, fields, `etag` |
| POST | `/api/record/create` | `type`, `id`, `where`, `data` | a record |
| POST | `/api/record/set` | `type`, `id`, `where`, `field`+`value` or `data`, `etag` | edits it |
| POST | `/api/record/delete` | `type`, `id`, `where` | removes it |
| GET | `/api/quests/check` | – | quests, prerequisite edges, problems (errors and warnings) |
| GET | `/api/dialogue/check` | `id`, `where` | nodes, edges, problems, saved layout |
| POST | `/api/dialogue/preview` | `id`, `where`, `state`, `path` (choice numbers) | transcript, choices (with why hidden), resulting pretend state |
| GET | `/api/mechanisms` | `area` | mechanisms and their links (signals, exits, conditions) |
| POST | `/api/mechanism/preview` | `id` or `spec`, `state`, `verb` | the resulting state and the chain of effects |
| GET | `/api/content` | `kind` | content-pack definitions of that kind, read-only |

### Live world

| Method | Path | Parameters | Result |
| --- | --- | --- | --- |
| GET | `/api/npcs` | `area`, page | live NPCs with room and activity |
| GET | `/api/npc` | `id` | explanation (activity, needs, scores, due), memory, relations, knowledge, traits, inventory, wallet |
| POST | `/api/npc/think` | `id` | makes it decide now |
| GET | `/api/economy` | page | shops with stock, prices, wallets, budgets; currencies; resources by area |
| GET | `/api/economy/activity` | `limit` | the latest trade, harvest, restock and mechanism events |
| POST | `/api/economy/restock` | `shop` | restocks it now |
| POST | `/api/resource/set` | `room`, `item`, `quantity` | sets a resource node's quantity |
| GET | `/api/environment` | page | calendars, weather, conditions, condition types, events, regrowth |
| POST | `/api/environment/condition` | `scope`, `name`, `intensity`, `seconds`, `clear` | sets or clears a condition |
| POST | `/api/environment/weather` | `region`, `state` | sets the weather (admin) |
| POST | `/api/environment/time` | `calendar`, `hour`, `day`, `month` | sets the time (admin) |
| POST | `/api/environment/event` | `id` | fires a world event now (admin) |

### Triggers, timers, conditions *(1.3.0)*

Their definitions are records (`/api/record`, types `trigger`, `timer`, `condition`). These are about them as they run.

| Method | Path | Parameters | Result |
| --- | --- | --- | --- |
| GET | `/api/triggers` | `q` (part of an id or target, or an event), page | triggers with target, event, state, counts and times |
| GET | `/api/trigger/words` | – | every event with its facts, action, condition, target and rule for downtime |
| POST | `/api/trigger/preview` | `id`, `player` (someone online) | what it would do now, part by part; nothing is done |
| POST | `/api/trigger/switch` | `id`, `on` | switches it on or off |
| POST | `/api/trigger/reset` | `id`, `player` | forgets its cooldowns and limits (for one player) |
| GET | `/api/trigger/trace` | – | the lines of your trace so far |
| POST | `/api/trigger/trace` | `trigger`, `event`, `room`, `player` or `all`, and `minutes`; or `stop` | starts or ends it |
| GET | `/api/timers` | `q`, page | timers with every clock: on what, due when, held, how often |
| POST | `/api/timer/run` | `id`, `owner`, `verb` (`start`, `stop`, `pause`, `resume`) | does that |
| POST | `/api/condition/preview` | `when`, `player`, `room` | each part of it, whether it holds, and what a player would be told |

### Content as a file, diagnostics (admin) *(1.3.0)*

| Method | Path | Parameters | Result |
| --- | --- | --- | --- |
| GET | `/api/export` | `what`, `parts`, `format` (`json`, `yaml`) | `name`, `text`, `needs` |
| POST | `/api/import/plan` | `text`, `mode` (`new`, `skip`, `replace`), `rename` | errors, warnings, what is missing and what would change |
| POST | `/api/import/apply` | the same | does it, all or nothing |
| GET | `/api/diagnostics` | – | everything `sysdiag` shows, with history and the longest lists |
| POST | `/api/diagnostics/snapshot` | `name` | keeps the numbers |
| GET | `/api/diagnostics/compare` | `from`, `to` | what changed |
| GET | `/api/diagnostics/connections` | page | every connection as `netdiag` shows it |
| POST | `/api/diagnostics/leaks` | – | looks for what should be gone (at most once a minute) |

### Drafts and revisions

`area` is an area key, or `geography` for the geography draft.

| Method | Path | Parameters | Result |
| --- | --- | --- | --- |
| GET | `/api/drafts` | – | drafts the builder may see, with editors, staleness, own undo/redo |
| GET | `/api/draft` | `area` | draft status (`exists`, `preparing`, `publishing`, `stale`, editors, history) |
| POST | `/api/draft/start` | `area` | starts a draft (202 for large areas) |
| POST | `/api/draft/discard` | `area` | discards it |
| GET | `/api/draft/diff` | `area` | changed, added and removed rooms, prototypes, records (202 for large areas) |
| GET | `/api/draft/validate` | `area` | errors and warnings (202 for large areas; cached per version) |
| GET | `/api/draft/preview` | `area` | diff, validation, staleness, evacuated occupants, `can_publish` |
| POST | `/api/draft/publish` | `area`, `message`, `force` | publishes (202 in the background for large areas) |
| POST | `/api/draft/undo` | `area`, `force` | undoes your last edit |
| POST | `/api/draft/redo` | `area`, `force` | redoes it |
| GET | `/api/revisions` | `area` | revisions, newest first; `rolling_back`, `rollback_error` |
| GET | `/api/revision/diff` | `area`, `a`, `b` | revision `a` against `b` or live (202 for large areas) |
| POST | `/api/revision/rollback` | `area`, `n`, `force` | makes revision `n` live as a new revision (202 for large areas) |
| GET | `/api/draft/entity` | `area`, `kind`, `id`, `where` | (1.0.0) one entity's `live` and `draft` versions and the fields that differ (`changed`); `live` is null for something new, `draft` for something removed. For an area draft, `kind` is `room`, `prototype`, `area` (the area's own settings) or a record type; a record's `id` is its identifier or `<area>:<identifier>` for this area, resolved to the stored id before it is authorised, and anything else answers 400. For the geography draft (`area=geography`), `kind` is `zone`, `terrain` or a record type, with `where` set to `global` (the default) or `zone:<key>`. Each part is read under the rule of its own screen: the area draft must be one this role may see, and global records and terrains need build. A zone (or a zone's record) is shown side by side only where this role may see it in that geography, as in the explorer. A side it may not see is withheld (`null`) and named in `hidden` (`live` or `draft`), and a zone seen on neither side answers 404, as a missing one. Geography draft diffs and revision diffs leave out zones this role may not see, keys and names included. A record must be readable (staff help topics, private boards) both live and in the draft, or the answer is 404, as if it weren't there. Records this role may not read are left out of area and zone settings on both sides, ids included |

### Updates and deployment (admin)

The **Administration → Updates & Deployment** view and these routes use the same service as the in-game `update` commands ([DEPLOYMENT.md](DEPLOYMENT.md)). Every route needs `admin`, the CSRF token and the origin check. Long work answers at once with an `operation` to follow; the view polls it every second, shows its progress and offers to cancel it.

The view's **Transactions & Recovery** table shows:

- the deployment transaction and migration state;
- the open content transaction (and whether it is held for an administrator);
- the active content digests;
- backup verification and validation-snapshot integrity;
- the effective candidate isolation and its limitations;
- heartbeat and watchdog status;
- pending recovery operations and any running/current mismatch.

An administrator intervention is shown as an alert above it. Apply, Hotboot and Schedule send the validated digest; pin approval goes with it. Failure messages name what failed and never include credentials (the status is built from redacted records).

| Method | Path | Parameters | Result |
| --- | --- | --- | --- |
| GET | `/api/deployment/status` | – | mode, current/running/previous release, staged release, validation (checks, `digest`, isolation, snapshot), pointer, health, attempts, recent operations, last known good; and (1.0.1) `migration`, `content_transaction`, `content_digests`, `backup_verification`, `snapshot`, `isolation`, `heartbeat`, `watchdog`, `supervisor`, `intervention`, `pending_recovery`, `consistency` |
| GET | `/api/deployment/history` / `logs` / `config` | `limit`, `id` | history (in-flight first), redacted logs and configuration |
| POST | `/api/deployment/check` / `fetch` / `validate` | `ref`, `expected_sha256`, `local_source`; `release_id`, `run_tests`, `test_exception` | `{ operation }` (background) |
| GET | `/api/deployment/versions` / `changes` | `limit`, `ref` | `{ operation }` (background) |
| GET | `/api/deployment/operations` | `limit` | recent operations |
| GET | `/api/deployment/operation` | `id` | state, progress, result or error (never a credential) |
| POST | `/api/deployment/operation/cancel` | `id` | cancels it; its processes are killed |
| GET | `/api/deployment/diff` | `release_id` | files and systems a staged release changes |
| POST | `/api/deployment/apply` / `hotboot` | `release_id`, `approval` (the validated digest), `approve_migration`, `approve_content_pins` (needs `approval`) | `{ mode: "preparing", deployment, operation }` at once (or `maintenance` for a migration); refused if the digest differs or production changed since validation |
| POST | `/api/deployment/schedule` / `cancel` | `delay`, `release_id`, `approve_migration` | countdown, bound to the validated digest |
| POST | `/api/deployment/rollback` | `release_id`, `hotboot` | refused unless the release runs on the current data schema |
| POST | `/api/deployment/reset_attempts` | – | clears the failed-attempt counter |

## Testing

`test/integration/test_studio_workspace.rb` (1.0.0) has 13 tests:
- **Server additions:** field editor hints from the engine schemas (and that values are still validated), map overlays only when asked and under the map's own permission, one draft entity beside live (new, missing and refused cases), preview colour depths.
- **Static files:** no inline scripts or styles, no HTML insertion, no inline style attributes; the stylesheet's themes, focus styles, reduced motion and breakpoints.
- **The real `studio-ui.js` and `studio.js` under Node** (`test/studio_harness.js`), against a real server:
  - every system in exactly one navigation group, search, favourites, recents and breadcrumbs;
  - the inspector's kinds and sections;
  - structured controls for every field kind, with the server's validation message shown under a field it refuses;
  - the map's overlays, search, zoom to selection and selection bar;
  - the review page, the side-by-side comparison, undo and redo, and publishing that waits for the confirmation;
  - an edit that never publishes;
  - a builder refused an area.
- **A real browser** (Chrome through Playwright, skipped when either is missing): the layout at 1440×900, 1024×768, 768×1024 and 390×844. It checks that nothing overflows the top bar or the page, that the map and inspector show, which panels are drawers at each size, and that there are no script errors or CSP violations.

Each of these protections was checked by removing it and seeing its test fail.

`test/integration/test_studio.rb` drives a real server over HTTP, with 9 tests and 119 assertions:

- **Static files and headers.** CSP and frame headers are present. Traversal attempts all return 404: `/../config`, encoded `%2e%2e`, `studio.js/../..`, and direct paths under `public/`.
- **Authentication, sessions and CSRF.**
  - Anonymous requests return 401, a wrong password 401, and a player account 403.
  - The cookie is HttpOnly and SameSite=Strict.
  - Writes are refused without the CSRF token, as form-encoded requests, or from a foreign Origin; a same-origin write succeeds.
  - Malformed JSON, a non-object body, a traversal-shaped id and an oversized body are rejected (400 or 413).
  - Logout ends the session; a demoted account gets 403 on its next request.
- **Rate limiting.** Repeated failed logins return 429.
- **Authorization across universes.** Builder Bob owns universe `alpha`; `beta` is someone else's:
  - Bob sees only `alpha` in the tree and searches, and gets 403 when reading or editing a `beta` room or area, its map, or zone `beta`, and when linking an exit into `beta`, whether or not the target room exists.
  - Admin-only operations return 403 for him.
  - Builder Carol sees nothing of either.
- **Editing, draft isolation, undo/redo, publishing, rollback and persistence.**
  - Room, exit (flags, conditions), coordinate, bulk, prototype, mind and placement edits appear in the draft and the map while the live world is unchanged.
  - Invalid values return 422. Undo and redo work.
  - The publication preview shows the diff and validation, and publishing applies everything.
  - Rollback restores the earlier version as a new revision.
  - A draft edit survives a server restart.
- **Concurrent builders.**
  - A stale etag returns 409 with the current etag.
  - An undo that would overwrite another builder's later edit returns 409.
  - The draft's editors list both builders.
  - A live change after the draft began is detected: publishing returns 422 until forced.
- **Designers.**
  - **Dialogue:** a bad reference is rejected; unreachable nodes and unknown quests are found; the preview evaluates conditions and effects on the pretend state ("cannot afford", money spent).
  - **Quests:** cycles, unknown quests, impossible standings and missing rooms are found.
  - **Mechanisms:** links and the preview chain work through a channel to an exit effect.
  - **Economy and environment:** shop stock and restocking, condition intensity, and admin time setting.
  - **Content definitions:** listed read-only, with an unknown kind refused.
- **NPCs and generation.** Live NPC inspection (needs, scores) and "decide now"; the generation preview; a generated area is created as a draft.
- **Background paths.** `world.background_rooms: 1` forces every area onto the background path. Draft start, diff, validation, publish, revision diff and rollback all return 202, then complete correctly.

The front end was also exercised in headless Chrome:
- login, opening an area, selecting and renaming a room, adding a room on the map, undo;
- every tab, NPC inspection, creating a dialogue with a node, and the review screen;
- no page errors and no CSP violations.

The full suite passes on both I/O reactors: 300 runs, 4,341 assertions, 0 failures, 0 warnings (`rake test` and `YAMIMUD_TEST_SELECTOR=select rake test`).

## Measurements

`bench/studio.rb` (results in `bench/results/studio.json`) runs on 2 vCPUs with Ruby 3.3.6. It uses the 0.9.0 benchmark world, still simulating while the studio is used: 25,689 rooms, 10,000 NPCs (4,000 with minds), 100 shops, 2,000 resource nodes and 600 mechanisms.

Requests are timed from an HTTP client on another thread, 5 repetitions each. A probe measures how long the game loop takes to answer, every 50 ms throughout the session.

| Request | p50 | max | Response |
| --- | --- | --- | --- |
| tree | 0.5 ms | 5.3 ms | 1.0 KB |
| search rooms, full scan of 25,689 (no match) | 11.0 ms | 17.5 ms | 0.1 KB |
| search rooms, matching | 6.5 ms | 9.4 ms | 2.7 KB |
| area info (4,900 rooms) | 0.8 ms | 5.3 ms | 1.7 KB |
| rooms page (100) | 2.9 ms | 6.5 ms | 7.5 KB |
| map window 40×30 (1,271 rooms) | 10.7 ms | 17.5 ms | 327 KB |
| map window, 3,000 rooms (limit) | 17.4 ms | 24.8 ms | 761 KB |
| room info | 6.3 ms | 32.6 ms | 6.4 KB |
| NPCs page (50) | 5.8 ms | 12.4 ms | 5.8 KB |
| NPC inspection | 1.3 ms | 2.1 ms | 1.7 KB |
| economy (shops page) | 3.9 ms | 13.5 ms | 0.5 KB |
| environment | 0.8 ms | 6.5 ms | 5.0 KB |
| mechanisms (city, 600) | 6.0 ms | 13.5 ms | 258 KB |
| room edit in a 4,900-room draft | 6.2 ms | 27.5 ms | 6.5 KB |
| bulk edit (50 rooms) | 6.5 ms | – | – |
| undo / redo | 14.1 / 4.6 ms | – | – |

Operations on the 4,900-room area that run in the background (time until the result was ready, polling every 100 ms):

| Operation | Time |
| --- | --- |
| first edit → draft ready | 223 ms |
| draft diff | 264 ms |
| validation | 110 ms |
| publish (sliced) | 225 ms |
| revision diff | 252 ms |
| rollback (sliced) | 385 ms |

**Effect on the game loop.**
- **During the session:** the probe saw p50 4.5 ms, p99 and max 32 ms. No studio request took over 100 ms.
- **Before the background diff and rollback paths** (an earlier run of the same benchmark): the loop stalled for up to 344 ms, behind a synchronous 4,900-room rollback (494 ms), a revision diff (243 ms) and a draft diff (166 ms).
- **Map payloads** were roughly halved (590 KB → 327 KB per 40×30 window) by leaving default values out.

## Other 0.10.0 changes

**Low-detail NPC travel made consistent.** In 0.9.0, an NPC whose area nobody watched "jumped" to its destination after an estimated time. The estimate had three faults:

- With coordinates, it was a straight-line distance, so the NPC could pass through walls, across water it cannot swim, or reach places with no way in.
- It ignored terrain travel time and exit durations.
- It was not checked again on arrival, so a door shut meanwhile did not stop the NPC.

A player arriving mid-trip found the NPC still at its start, later "teleporting". Now (`AI::Brain#trip`):

- **Same route.** The trip follows the walker's route (`World#path`). It is checked at departure the way each step would be: closed doors, exit conditions, capacity, `no_npc` rooms. Plain steps are timed from exit and terrain data; gated steps get the walker's own full check.
- **Same timing.** It is timed as the walk would be: pace per step, plus exit and terrain travel time of half a second or more.
- **Gates re-checked on arrival.** The doors and conditions met on the way are recorded, and checked again when the trip ends; if one has shut, the trip fails and the NPC decides again.
- **Watched routes are walked** (in `auto` detail mode). If any area along the route has a player in it, the NPC walks at full detail from the start.
- **Materialization.** When a player arrives in an area a trip passes through (checked whenever the set of watched areas changes, at most once a second), the NPC is placed where the walk would have taken it by now and walks the rest at full detail.
- **Fixed detail.** With `ai.detail: low` (or a mind's `detail: low`) trips are always jumps, never materialized.

Tests: in `test/unit/test_world_v09.rb`, `test_low_detail_trip_takes_as_long_as_the_walk`, `test_low_detail_trip_respects_walls_and_doors`, `test_watched_trip_is_walked_and_a_trip_materializes_when_watched` and `test_routes_keep_out_of_terrain_the_npc_cannot_enter`; in `test/unit/test_world_v08.rb`, `test_areas_with_exits_out_use_astar_inside`.

**What making travel real uncovered, and fixed:**

- **Routes through water.** `World#path` ignored terrain an NPC cannot enter, so routes led NPCs into water they cannot swim:
  - **At full detail** the walker got stuck at the water's edge and gave up after three tries.
  - **At low detail (0.9.0)** NPCs teleported across.
  - **The fix.** Routing now takes the terrains the traveller cannot enter (`World#impassable_terrains`, judged by the terrains' movement rules) and keeps out of them, for walkers and trips alike. A route into such a terrain is refused without searching. Cross-area routes try more crossings when the two nearest are unusable.
  - **In the benchmark,** about half of all low-detail trips had been crossing water. The benchmark world's only link between the wildernesses and the city was itself a water room, so most wilderness NPCs could not really walk home. The benchmark now joins areas through land rooms, as its comment always intended.
- **Slow paths inside large areas.** Inside an area whose exits lead out of its map space, the space-wide coordinate bound does not hold, so paths fell back to breadth-first search: about 3.8 ms for a 40-step path in a 70×70 wilderness. They now use A* bounded by the area's own span: 0.3–0.4 ms, still shortest within the area.
- **Area restrictions recomputed on every move.** They are now cached per structure version.
- **Decision bursts.** After a restart, or when thousands of NPCs decide at once, the AI may now use up to `ai.catchup_budget_ms` (20 ms) per batch while decisions are more than 2 s late, instead of the normal 8 ms.

Measured on 2 vCPUs with `bench/autonomy.rb` (25,689 rooms, 10,000 NPCs, 200 simulated players). Both columns use the corrected benchmark world; the "0.9.0 travel" column patches the old estimate back in:

| | 0.9.0 travel | 0.10.0 travel |
| --- | --- | --- |
| auto: process CPU | 25.3% | 26.0% |
| auto: loop p99 / max | 7.3 / 21.6 ms | 8.2 / 27.0 ms |
| auto: GC max | 84 ms | 30 ms |
| auto: AI lag p50 / max | 228 / 409 ms | 166 / 302 ms |
| forced low: process CPU | 14.1% | 12.8% |
| forced low: loop p99 / max | 6.1 / 16.4 ms | 6.7 / 17.1 ms |
| forced low: AI lag p50 / p99 | 250 ms / 14.8 s | 250 ms / 22.9 s |

Results are in `bench/results/autonomy-0.10*.json`.

- **Auto mode.** CPU is higher than the published 0.9.0 figure (19%) because NPCs in the corrected world really travel between the wildernesses and the city: 878 steps a second against 618. The travel change itself costs about the same.
- **Forced low detail.** All 4,000 minds decide for the first time within about 100 s of boot. Both versions need longer than the 90 s warm-up to absorb that, hence the p99 lag.
- **Cost per decision.** In forced low detail a decision now costs about 2.5 ms against 1.2 ms with the estimate. The difference is real path searches.

**Autosave latency spikes.** `bench/autosave.rb` times the periodic autosave phase by phase on the benchmark world, with 2,000 NPC moves between saves.

- **The cause.** Nearly all the loop time was `area_state_json`. Every autosave re-sorted and re-joined all 25,689 rooms (30–49 ms). Every sixth autosave re-serialised all 10,000 NPCs and items from scratch as a safety net (265–372 ms), the remaining spike.
- **Cached area bodies.** Area state bodies are reused when nothing in the area changed, and room ids are sorted once per change to an area's rooms.
- **The audit replaces the full re-serialisation.** The safety net is now `World#audit_fragments`. Each second it re-serialises 250 cached entities (`storage.fragment_audit_per_second`), round-robin. If one differs from its cached JSON, the audit repairs it and marks its room dirty, so the next autosave writes it.
- **Results.** On the same world, autosave serialisation now takes 22–55 ms with no periodic spike. The second autosave call of each round (which only reuses cached work) blocks the loop for at most 8 ms, against 268–373 ms before on refresh rounds. An audit slice costs ≤ 7.6 ms a second. The first save after boot (325 ms, every cache cold) is unchanged. Results are in `bench/results/autosave-{before,0.10,0.10-all-at-once}.json`.
- **Unmarked changes found.** The audit surfaced 29 of 11,369 cached NPCs with stale mind state over 40 s: need decay in a decision that started nothing, a chat changing the other NPC's mind, and "avoid" lists. These are now marked dirty (`Mind#decay!`, `#satisfy!`, `Brain#avoid!`), and a re-run found 0 stale.

**Cross-universe exits.** Fixed: the in-game `link`, `dig` (to an existing room) and `xedit <room>/<dir> create` commands accepted any live room as a target, so a builder could link their area into another universe. Exits into another area now need build rights there (admins keep them everywhere). Test: in `test_builder_permissions_and_zone_ownership`.

**Accounts.** Fixed: `AccountManager#find` cached misses, so after any lookup of a name that did not exist, such as a mistyped login, `exists?` reported that name as taken until restart. Test: `test_looking_up_a_missing_name_does_not_reserve_it`.

## Limitations

- **The 1.0.0 workspace.**
  - **Preferences are per browser:** layout, favourites and recents are kept in this browser, not on the account.
  - **Tables page through what a request returns:** at most 500 rows (the server's limit), filtered in the browser.
  - **Sign-in:** the sign-in screen uses the theme saved in this browser. It shows one sign-in at a time and clears the password after a failure. Authentication itself is unchanged.
  - **Saving:** each field saves one value at a time. An edit made while a save is on its way stays marked unsaved and is sent when that save ends (also after a failure, if the text has changed since). Structured editors start from the field's `json` value and send only valid JSON. A part that holds bad text (unparsable JSON, an unfinished number) is highlighted and the field refuses to save. Nulls, fractions, repeats and phrases with spaces are kept. Lists of phrases (`list_text`, such as quest steps) are edited one per line.
  - **Generated controls:** structured editors are generated from each value's shape and the field's declared type. They do not know a nested record's own schema, so a value they cannot show as controls opens as raw JSON.
  - **Map overlays come from the live world:** rooms new in a draft show none.
  - **Map selection:** box selection works with a mouse or pen (Shift-drag); from the keyboard, rooms are selected one at a time or all at once.
  - **Untouched editors:** the dialogue, quest, mechanism and appearance designers keep their own editors, inside the new inspector and layout.

- **Live updates.** The studio has no push: other builders' changes appear when a view is reloaded, and conflicts are caught by etags and undo checks. NPC inspection and the economy feed poll every 4 s and 3 s.
- **Undo/redo history is in memory.** It is cleared by a restart or copyover (the drafts themselves persist) and holds 100 entries per draft. Edits made with in-game commands are not in it.
- **Sessions are in memory.** A restart or copyover logs studio users out.
- **Map editing.** The map shows one floor at a time. Rooms without coordinates are placed by following exits, so where two paths disagree, or a spot is taken, a room starts its own cluster to the right. Diagonal and named exits between non-neighbouring cells are drawn as straight lines. A window holds at most 3,000 rooms, about 0.25 KB each.
- **Structured editors still use JSON in places.**
  - The dialogue node editor edits choices, redirects and effects as JSON lists, with a syntax hint.
  - The quest editor edits rewards as JSON.
  - Mechanism specs are edited as JSON, with the preview to check them.
  - Shop economics are record fields.
- **Previews are static.** The dialogue preview cannot run content-defined conditions or effects (they are reported as not previewed). The mechanism preview follows states and signals but does not evaluate action requirements, durability or content hooks.
- **No HTTPS of its own.** The studio speaks plain HTTP on loopback. For remote use, put it behind a TLS reverse proxy with `allow_remote: true`, `secure_cookie: true` and the proxy's origin in `allowed_origins`.
- **Requests run on the game loop.** Everything that grows with area size runs in the background, and the rest is bounded (pagination, scan caps, window limits). A full room search still scans up to 60,000 candidates on the loop (11–18 ms at 25,689 rooms).
- **Low-detail trips after a restart.** NPCs that were travelling at low detail are not re-registered for materialization; they arrive when their trip's time is up.
- **Area-sized watching.** "Watched" means a player is somewhere in the area. In a large area, one player makes every trip through it a full walk, and a player far from a trip's route still causes it to materialize.
- **Terrain rules in routing are judged per traveller, not per room.** Content movement rules are asked with no particular room when routes are planned (the room is known when each step is taken).
