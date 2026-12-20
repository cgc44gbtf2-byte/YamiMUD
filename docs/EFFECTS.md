# Appearance effects

*Pack `effects` (example content); framework in `lib/yamimud/appearance/effects/` (0.24.0, entities 0.25.0).*

One framework gives effects to equipment and to everything that can be described:

- characters and NPCs;
- companions: pets, familiars, summons and constructs;
- mounts;
- vehicles and mechs;
- objects.

Each entity has its own effects, independent of its owner, rider or pilot. See [Entity effects](#entity-effects) for what 0.25.0 added.

Equipment can show what it has become: flames along an ascended blade, runes that glow, a gleam on a refined edge, an aura when a wearer's equipment resonates, or a hum from a mech's reactor. Effects are **cosmetic**. They describe equipment and never deal damage, light a room or change a statistic. Their conditions read what other systems have already decided: the item view, advancement levels, the equipment system's sets and resonance, and the environment. Nothing here recomputes those.

Effects belong to the appearance system. They are appearance records, they render through the same renderer, and the same perception filter decides who sees them. They reach players through the same listings and GMCP packages. There is no second description pipeline.

## Contents

- [Architecture](#architecture)
- [Definitions](#definitions)
- [Entity effects](#entity-effects) (0.25.0): roles, sources, attachment points, intensity, states, movement and actions, observers and disguises, ownership
- [Where an item's effects come from](#where-an-items-effects-come-from)
- [Conditions](#conditions)
- [Stacking and priority](#stacking-and-priority)
- [Combined effects (sets, resonance)](#combined-effects)
- [Appearance scores](#appearance-scores)
- [Who sees what](#who-sees-what)
- [Text, display modes and accessibility](#text-display-modes-and-accessibility)
- [Mounts, vehicles and mechs](#mounts-vehicles-and-mechs)
- [Customization and unlocks](#customization-and-unlocks)
- [Temporary effects](#temporary-effects)
- [Events and transactions](#events-and-transactions)
- [Persistence](#persistence)
- [Commands](#commands)
- [GMCP](#gmcp)
- [Studio](#studio)
- [Policy](#policy)
- [Performance](#performance)
- [Tests](#tests)
- [Limitations](#limitations)

## Architecture

The framework is one module, `Appearance::Effects`, mixed into the appearance system, with one file per responsibility in `lib/yamimud/appearance/effects/`:

| File | Responsibility |
|---|---|
| `definitions` | Constants, the in-force record, validation |
| `conditions` | Condition evaluation (item, entity, environment, logic) |
| `sources` | What an item and an entity have in force, and the caches |
| `entities` | Roles, attachment points, states, intensity, dependency signatures |
| `stacking` | Priority and conflicts |
| `scoring` | Item and entity scores |
| `visibility` | The one observer resolver |
| `text` | Rendering and display modes |
| `protocol` | GMCP |
| `activation` | Snapshots, events, announcements, unlock conditions |
| `motion` | Movement and action lines |
| `changes` | An item's and an entity's own state, temporary entries, timers |
| `customization` | Customization, unlocks, preferences, ownership |

Equipment, characters, companions, mounts and vehicles share all of it: there is no separate effect system per kind of thing. Without definitions the framework is dormant (`effects_on?`).

## Definitions

There are three record types. Each can be declared in a content pack, edited in the Studio, or changed with `configure_`/`remove_`.

| Record (DSL) | What it is |
|---|---|
| `effect_category` | A family of effects such as flames, glows, runes, auras or sounds. Fields: `name`, `description`, default `visibility`, default `colors`, a default `short` word, `order`. Games define their own. |
| `appearance_effect` | One effect. |
| `appearance_score` | Optional points per item, whose thresholds turn effects on. |

`appearance_effect` fields:

| Field | Meaning |
|---|---|
| `name`, `description`, `category`, `tags`, `order` | Identity and grouping. |
| `scope` | `item` (default): on an item. `wearer`: around whoever wears the equipment (an aura). |
| `auto`, `applies` | `auto: true` applies the effect to every item (or wearer) that meets its conditions. `applies` limits it to equipment categories. |
| `colors`, `ansi`, `style` | Colour *names* used in the text (`crimson`, `gold`). Codes come from the policy `palette`, else from `ansi` (`red`, `bblue`, `#ff7a1a`, `c202`). `style`: `bold`, `dim`, `italic`, `underline`. |
| `short`, `text`, `detail`, `worn`, `room`, `vague`, `sound`, `covered`, `activate`, `deactivate`, `combat` | Texts, described [below](#text-display-modes-and-accessibility). |
| `when`, `off_when` | Activation and deactivation [conditions](#conditions). |
| `priority`, `stacking`, `group`, `replaces`, `suppressed_by`, `override` | [Stacking](#stacking-and-priority). |
| `duration` | The default length of a temporary application, in seconds. |
| `visibility`, `senses` | [Who sees it](#who-sees-what). |
| `suppressible` | Whether its owner may hide it. Defaults to yes. |
| `customize` | What players may change: `colors` (a list, or `true` for the palette), `styles` (`true`), `text` (`true`), and a `fee` such as `{ crowns: 25 }`. |
| `styles` | Named alternative texts and colours that players can pick between. |
| `unlock` | How players unlock it: `npcs` with a `fee`, or a `track` and `level`. |

```ruby
appearance_effect :ascendant_flame, name: "Ascendant flame", category: :flame, auto: true, applies: %w[weapon],
                                    colors: %w[crimson gold], ansi: %w[red byellow], style: %w[bold],
                                    short: "wreathed in {color} flame",
                                    text: "{color} flames run along {his} {item}, edged in {color2}.",
                                    room: "{his} {item} wreathed in {color} flame",
                                    activate: "Flames kindle along {owner} {item}.",
                                    combat: "{Color} fire trails {owner} {item} through the air.",
                                    replaces: %w[keen_gleam], group: :blade_light, priority: 30,
                                    when: { track: { id: :ascension, min: 1 } },
                                    customize: { colors: %w[crimson gold azure violet], styles: true, text: true, fee: { crowns: 25 } } do
  style :cold, name: "Cold fire", colors: %w[azure silver], text: "Cold {color} fire creeps along {his} {item}."
end
```

**Validation** happens when a pack loads and when a Studio record is saved. It refuses:

- text over 400 characters;
- control characters and escape sequences;
- `{send:}` links and person references;
- unknown colour codes, conditions or `customize`/`unlock`/`styles` fields;
- item-only visibility on a wearer effect;
- an `audible` effect without a `sound` text;
- a `senses` effect without senses;
- a score threshold that names an unknown effect.

Conditions may nest at most eight deep.

## Where an item's effects come from

Each source applies to one item instance. Changing one sword never changes another, and a prototype's effects can be switched off on a single item.

1. The prototype's appearance `effects`, given as ids or as `{id, when}`.
2. The instance's own effect state, kept in its `appearance` property under `fx`:
   - `add`: effects given to this item;
   - `off`: prototype or automatic effects switched off on this item;
   - `temp`: temporary effects, with their end times;
   - `custom`: colours, style or text per effect;
   - `hidden`: effects its owner has hidden.
3. Automatic effects (`auto: true`) whose `applies` and conditions match.
4. Appearance score thresholds.

Wearer effects come from automatic `scope: wearer` definitions and from the wearer's own temporary effects (`appearance_data["fx"]["temp"]`).

## Conditions

`when` and `off_when` take one object. All of its keys must hold. `all`, `any` and `not` combine conditions.

| Group | Keys |
|---|---|
| Item | `proto`, `rarity`, `min_rarity`, `quality`, `min_quality`, `category`, `tag`, `material`, `track {id, min, max}`, `tier {track, min, max}`, `enhanced`, `level {min, max}` (all tracks), `attribute {path, min, max}` (e.g. `weapon.slash.damage`, `durability`), `socketed {type, proto}`, `item_condition`, `durability {min, max}` (%), `broken`, `item_prop {key, min, max, eq}`, `item_flag`, `score {id, min}`, `worn`, `slot` |
| Wearer | `set {id, pieces, threshold}`, `resonance {id, min, threshold}`, `equipment_rank {track, min, max, score}` (1.0.0, rank ids from the track; see [ADVANCEMENT.md](ADVANCEMENT.md#equipment-ranks)), `ability` (an equipment unlock), `transformation` (transformation ids; any of them in force, several at once), `unlocked`, `equipped {proto, tag, category, min}` (other worn items) |
| Environment | `light {min, max}`, `weather`, `outdoors` |
| Anything else | Delegated to the equipment conditions with the wearer: `stat`, `rank`, `resource`, `flag`, `prop`, `faction`, `reputation`, `quest`, `permission`, `terrain`, `indoors`, `room_flag`, `time`, `condition` |
| Code | `predicate: name`, a trusted pack hook: `effect_condition(:name) { \|item, wearer, api\| ... }` |

Builders never run code. Only content packs can define predicates.

Effects turn on and off by themselves. The check runs whenever something it depends on may have changed:

- an equipment refresh (equipping, sets, resonance, statistics);
- an item change (advancement, repair, damage, sockets, a dye, closing a coat);
- an appearance change (a transformation);
- a move;
- the hour, the weather or a world condition changing;
- a transformation applied, replaced, removed or expiring;
- a temporary effect's timer;
- applying, removing, customizing or unlocking an effect.

Nothing runs per tick.

## Stacking and priority

Resolution is deterministic. Effects are ordered by priority (highest first), then `order`, then id. Then:

1. An effect is dropped if one it is `suppressed_by` is present.
2. Effects named by another's `replaces` are dropped.
3. A temporary effect with `override` takes its whole `group` while it lasts. A quenching oil, for example, hides the blade's flames.
4. Within a `group`, only the highest-ranked effect stays. Groups are exclusive.
5. Each effect appears once, however many sources it has.
6. At most `max_item_effects` (default 3) per item, and `max_wearer_effects` (default 6) around a wearer.

Hidden effects stay in force. They are only not shown to others.

Across a wearer's items, a `stacking: unique` effect (the default) is shown once, with every item that has it recorded as a source. `stacking: stack` effects show once per item.

## Combined effects

A wearer effect's conditions read the equipment system's results:

- `set {id: :shadowstalker, pieces: 2}`;
- `resonance {id: :attunement, threshold: 25}`;
- `equipment_rank {track: :armor, min: :gold}` (1.0.0); an equipment rank's own `effects` are also the holder's entity effects, source `rank:<track>`;
- unlocks, and other worn items (`equipped`).

These are the sets and resonance the equipment refresh already computed. Effects never recompute them, and they are never saved. The example `resonant_aura` settles about a character whose attunement reaches 25.

## Appearance scores

An `appearance_score` gives each item in its `applies` categories some points:

- `base`;
- per `quality` and `rarity`;
- `per_level` (all tracks) and per `tracks` entry;
- `per_tier`;
- `sockets` (filled) and `socket_types`;
- `materials`, `tags` and `categories`;
- numeric `props` times a factor;
- the wearer's `resonance` points times a factor.

`thresholds` map points to effects, either `cumulative` or `replace` (the highest only).

```ruby
appearance_score :splendour, applies: %w[weapon] do
  points({ per_level: 1, per_tier: 2, tracks: { ascension: 3 }, sockets: 2, socket_types: { gem: 1 } })
  threshold 20, :old_runes
end
```

Scores are computed with the item's effects and cached with them. `visible: false` keeps a score out of players' views.

## Who sees what

The same filter serves descriptions, room lines, listings, activation and combat messages, the Studio's previews and GMCP.

Perception comes first: light, distance, blindness, invisibility, hiding, disguises, vehicle enclosure and senses, all decided by the appearance system.

- At **none**, nothing is seen. An `audible` effect is still heard.
- At **vague** (a shape in the gloom, a figure a room away), only the effect's `vague` text appears, if it has one, and only if the effect would be seen in full light. *(1.0.0)* Poor light makes an effect vaguer; it never reveals one that coverage, concealment or the `equipment` rule hides. An effect on a covered item, or a rank mark whose gear is out of sight, gives no glimpse in the dark either. Opaque light through clothing and projected auras still do.
- At **full**, the effect's `visibility` decides. It falls back to the category's, then to `transparent` for items and `projected` for wearers.

| Visibility | Seen when |
|---|---|
| `exposed` | The item shows and nothing at all covers it, not even something sheer. Runes cut into a breastplate vanish under a shirt. |
| `transparent` | The item shows through what covers it, as coverage decides: sheer layers let it through, opaque ones do not. |
| `opaque` | Its light shows through anything. If the item is hidden, its `covered` text ("A faint azure light shows through her clothing.") appears instead, without naming the item. |
| `senses` | The observer has one of `senses` (e.g. `magic`, from a flag `sense_magic` or a transformation). |
| `audible` | Heard by anyone in the same room who isn't deaf, in the dark too. Only its `sound` text. |
| `projected` | Whenever the wearer is perceived (an aura). Clothes, cloaks and concealment don't hide it. |
| `owner` | Only the owner. |
| `equipment` | *(1.0.0)* An entity effect **borne by equipment**, seen only while that equipment is. For an equipment rank's effect, while the counted items the observer can see reach the rank that brings it; covered or concealed pieces count for nothing ([ADVANCEMENT.md](ADVANCEMENT.md#equipment-ranks)). For any other source, while anything worn can be seen. Items' own effects with it behave as `transparent`. Use `projected` for an aura that should show regardless. |

**One resolver (0.24.1).** `effect_seen` decides for every output path: descriptions, room lines, room, inventory and equipment listings, item looks, mount and vehicle descriptions, combat lines, activation and deactivation messages, `Char.Look`, `Char.Equipment` and the Studio. The visibility used is the effect's own, then its category's default, then the scope's default.

An item on its own (on the floor, in a container, in a pack) is perceived where it lies, by the same rules as a person: light, blindness and the item's own hidden or invisible flags. An item another person carries but doesn't wear shows nothing. An item someone wears is seen as part of them.

**Owners.** The owner is whoever carries the item, or the wearer for their own effects.

- The owner knows their hidden and owner-only effects, and what lies under their own clothes.
- Senses still apply: an owner without the sense an effect needs doesn't perceive it, even in `effects`, `effects inspect` or their own `Char.Equipment`.
- An item nobody carries has no owner. Its owner-only and hidden effects show to no one, including after it is dropped.

Effects never add words to anything a player can target by.

## Text, display modes and accessibility

| Text | Used for |
|---|---|
| `short` | Brief tags in listings ("a steel sword (wreathed in crimson flame)") and the simple mode. The category's `short` is the fallback. |
| `text` / `worn` | A description sentence. `worn` is preferred on a wearer. |
| `detail` | Looking at the item itself, and `effects inspect`. |
| `room` | A phrase on the room line ("Aria is here, wreathed in a faint gold aura."). Wearer effects go first. |
| `vague`, `covered`, `sound` | See [Who sees what](#who-sees-what). |
| `activate`, `deactivate` | Messages when the effect turns on or off, to the owner ("your") and to those who can see it ("Aria's"). |
| `combat` | One line on a hit with the weapon, at most once per `combat_flourish` seconds (default 10) per weapon. Its wielder reads it in every combat display but compact; others only in the cinematic one (1.0.12). |

Placeholders:

- `{color}` and `{color2}` (painted by mode), `{Color}`;
- `{item}`, `{item_a}`, `{owner}`;
- pronouns (`{he}`, `{his}`, `{him}`, `{is}`, ...).

Unknown lowercase tokens are dropped.

### Layout (1.0.12)

With `effect_layout: "lines"` (the default), effects are laid out the way the rest of the screen is:

- **Descriptions.** After the description come a divider and one line per effect the observer perceives, strongest first. Each whole line is in its effect's own colour, and its colour words keep theirs. At most `max_effect_lines` (default 6) are shown; the rest are counted ("...and 2 more (examine to see them all).").
- **Rooms.** Each person's line takes the colour of their *signature* effect: one they chose or earned themselves (a halo, glowing eyes) comes before one that comes on its own (an aura from their gear, their gear's rank). While no more than `room_effect_people` people here have effects (default 3), each one's other effects follow on indented lines, at most `room_effect_lines` (default 3). A companion is listed right after its owner: "A splice hound is here beside Yami."
- **Items.** Looking at an item shows badges under its name (`[Epic] [Ascension III] [Refinement 15] [Lineage 12] [Ruby]`), then a divider and its effects a line each.
- **Companions.** Looking at a companion shows whose it is, what it has become, its level and bond.

Colour is never the only sign: every effect is also in words, and the `text`/`simple` display modes leave colour out. `effect_layout: "prose"` keeps the earlier layout: at most `max_effect_sentences` (default 2) in the description, two joined with "while", the rest summed up as "Other effects play about her equipment." Either way, `examine` lists them all under "Effects:".

**Display modes** are per observer (`effects mode ...`, kept with the character). The policy's `effect_display` is the default.

| Mode | Shows |
|---|---|
| `full` | Sentences with colour codes. |
| `simple` | Short phrases ("Her steel sword is wreathed in crimson flame."), with no codes. |
| `color` | Colour swatches with their names. Falls back to `simple` for a client without colour. |
| `text` | The full sentences without codes. Colours are named in words. |
| `off` | No effects. Gameplay is unchanged. |

No information is carried by colour alone: every colour is also a word.

## Entity effects

*(0.25.0)*

An effect with `scope: entity` belongs to whatever has it. The older `scope: wearer` means the same thing. Examples:

- a character's glowing eyes;
- a mount's flaming hooves;
- a companion's drifting shadows;
- a mech's conduits;
- a set's aura.

Being someone's own effect, it is independent of what they wear, and of their owner, rider or pilot. Nothing here is a pet, evolution or bonding system. Those are an entity's own state (props, flags, transformations, resources), which conditions read; packs and future systems set that state.

### Roles

An effect's `entities` lists the roles it suits. An entity's roles come from:

- **its kind:** `character`, `npc`, `mount`, `vehicle`, `item`;
- **its vehicle category:** `mech`, `riding_animal`, `tank`, ...;
- **its role flags** (policy `role_flags`, by default `companion`, `pet`, `familiar`, `summon`, `construct`, `mount`);
- **`object`,** for an item that isn't equipment;
- **pack hooks:** `effect_role(:familiar) { |entity, api| ... }`.

### Sources

An entity's own effects come from:

- automatic definitions whose roles and conditions match;
- its prototype's appearance `effects` (ids, or `{id, when}`);
- its template's (species') `fx`;
- its transformations' `fx` while in force;
- its own state (`fx` in its appearance data): effects added (`add`), switched off (`off`), temporary (`temp`), customized, hidden;
- entity score thresholds.

Events name the source: `auto`, `prototype`, `template:<id>`, `transformation:<id>`, `entity`, `temporary` or `score:<id>`.

### Entity conditions

| Key | True when |
|---|---|
| `role` | The entity has one of these roles. |
| `template` | Its species is one of these. |
| `trait {attribute, eq\|in\|min\|max}` | An appearance attribute matches. |
| `feature` | It has a body feature (by part and id, or by id). |
| `status` | It has one of these flags, combat states or vehicle states. |
| `powered` | The vehicle is powered. |
| `occupied` | It has riders or occupants. |
| `entity_prop {key, eq\|in\|min\|max}` | One of its own props matches, such as a companion's `stage` or `bond`, or a mount's `evolution`. |
| `vital {min, max}` | Its health percentage is in range. |
| `motion` | It is in one of these states. |

The item and wearer conditions read the entity's own equipment, sets and resonance.

### Entity scores

An `appearance_score` with `entities` (instead of `applies`) scores entities. Points can come from:

- `base`;
- `entity_props` (prop × factor);
- `resources` (resource × factor);
- `transformations` and `templates` (points);
- `roles`;
- `item_scores` (its worn items' scores × factor);
- `resonance`.

Thresholds turn on the entity's effects, for example a mount reaching an evolution threshold gaining flaming hooves.

### Attachment points

`attach` lists where an effect sits, in order. The first point the entity has is used, so `%w[eyes face head]` moves to the face when there are no eyes. Points come from:

- the combat anatomy's parts and what they cover;
- appearance body features (by part and by feature);
- the template's attribute parts (eyes, hair);
- equipment or component slots.

Lost parts take their points with them; disabled parts are *damaged*. Nothing assumes a humanoid body: an entity whose anatomy is unknown shows the effect unplaced.

| Situation | Setting | Choices |
|---|---|---|
| The point is missing | `when_missing` | `hide`, or `text` (the `missing` text) |
| The point is damaged | `when_damaged` | `show`, `hide`, or `text` (the `damaged` text, e.g. "Sparks spit from its damaged reactor.") |
| The point is covered | `when_covered` | `follow` the visibility rule, `hide`, `text` (the `concealed` text), or `show` |

`{part}` in a text names the point.

### Intensity and stages

`intensity` (1–10) sets an effect's level. `intensity_from {from: score|track|level|prop|resource, id|key, steps: [...]}` raises it by one for each step passed. A player may choose it where `customize: {intensity: [lo, hi]}` allows.

`stages {"2": {texts}, "3": {...}}` replace texts, and colours, from that intensity up. For example, a weaker flame aura gives way to a roaring one while still coexisting with runes.

GMCP carries `intensity`.

### States

`states` and `not_states` limit when an effect shows, and `state_text {state: text}` gives it different words in a state. An entity's states are:

- `idle` or `moving` (within `motion_window` seconds of a move);
- `walking` or `running` (its movement mode, `run_modes`), and the mode's id itself;
- `flying` or `swimming` (a flying or swimming mode, or the room's terrain);
- `mounted` or `unmounted`;
- `powered`;
- `combat`;
- `injured` (health below `injured_below`);
- `exhausted` (stamina below `exhausted_below`);
- `summoned` or `dismissed` (just after either).

Only the states some definition asks about are worked out. States decide what shows, not what is in force, so moving never fires activation events.

### Movement and actions

**Movement.** An effect's `move` phrase joins arrival and departure lines, for each observer who sees the effect: "A shadow wolf arrives from the west, trailing wisps of violet shadow." It works for people (`move_actor`) and for mounts and vehicles moving under their own power. It appears at most once per `movement_flourish` seconds (default 20) per entity, and nothing is left in the world.

**Actions.** `actions {name: text}` gives a line when an entity acts. Names come from:

- a combat action's id (`combat_action_completed`);
- a vehicle's `mode_<id>`, `power_on` or `power_off`, and `state_<id>`;
- `summon` and `dismiss` (texts of their own), from the events a pet or summoning system publishes: `entity_summoned` and `entity_dismissed`, each with `entity`;
- a pack's `effect_action(entity, name)`.

Action lines are rate-limited by `action_flourish` (default 10 seconds) and shown only to those who see the effect.

### Observers and disguises

`visibility: observer` with `observers: {conditions}` shows an effect only to observers who meet the conditions, such as a flag for spirit sight. The owner always sees it.

An observer taken in by a disguise doesn't see the disguised person's own effects (`identifying`, default true; policy `disguise_hides_effects`). Their equipment's effects still show: the outfit is part of the disguise.

### Ownership and customization

The owner of an entity's appearance is:

- the entity itself;
- a vehicle's or mount's owner;
- whoever an `owner`, `companion_of`, `master` or `bonded_to` prop names;
- or whoever a pack's `effect_owner { |entity, actor, api| ... }` hook accepts.

An owner can do the following, with fees charged in economy units:

- customize colours, style, text, intensity and place (`customize: {attach: [...]}`);
- hide effects;
- put unlocked cosmetics on the entity.

An owner knows their entity's hidden and owner-only effects. Others don't.

Unlocks with `unlock: {when: conditions}` are earned by the entity that meets them, whether a character's blessing or a companion's evolution, and are checked whenever its effects are. An owner may use cosmetics unlocked by themselves or by the entity.

## Mounts, vehicles and mechs

A vehicle's installed components are its worn items. Their effects belong to the vehicle and do not depend on the pilot. For example, the example `reactor_glow` on a mech's fusion core gives "Its fusion core glows azure through the vents." and "A war mech is here, its vents glowing azure."

A pilot's own effects are theirs. They show when the pilot is seen: aboard an open cockpit or saddle, yes; sealed in, no (`enclosure`), unless the observer has a sense that sees inside.

Since 0.25.0, mounts and vehicles have entity effects of their own, such as a mech's reactor conduits. The room listing shows each entity's own effects separately:

- "A war mech is here, its vents glowing azure."
- "Aria is here, riding a chestnut horse, a soft gold halo above her head."

Here the halo is the rider's. The horse's flaming hooves belong to its own line, and show only while it moves.

## Stacks

Stacking follows an item's own appearance state (0.24.1): dyes, effects added or switched off, customization and hidden effects.

| Items | Stack? |
|---|---|
| Different appearance state | Never. |
| The same appearance state | Yes. |
| A live temporary effect | Never. Each keeps its own end. |
| No appearance state | As before. |

Splitting a stack gives each part its own copy of the state.

Customizing, or putting an unlocked cosmetic on, one item of a stack first splits that one item off, so one unlock or one fee decorates one item. Inside an economy unit, that split is undone with the unit.

Staff `apply` and `remove` change the whole stack they are given.

## Customization and unlocks

Players can:

- customize effects on items they carry, within the effect's `customize` rules: colours from the allowed list, a named style, or a description of their own if `text` is allowed;
- hide suppressible effects (`effects hide <effect> [on <item>]`).

A player's description is one line of at most `custom_text_max` characters (default 120). Colour codes, links, terminal sequences, control characters and person references are stripped; `{his}`, `{item}` and `{color}` stay. A fee is charged inside one economy unit, so a failure changes nothing.

Unlocked cosmetics are kept per character (at most `max_unlocked`, default 500). They are unlocked:

- from an NPC who offers them (`unlock.npcs`, with a fee), using `effects buy`;
- from an item whose appearance `unlocks` lists effects (`effects learn`; the item is used up);
- by advancement (`unlock.track` and `level`), when an item reaches that level;
- by staff or content (`api`: `unlock_effect`).

Unlocked effects are put on carried items with `effects use <effect> on <item>`. Quests, achievements and events unlock through the same call from their own scripts.

## Temporary effects

`apply_effect(item, id, duration:)` and `apply_wearer_effect(actor, id, duration:)` add timed effects.

Each item or wearer with temporary effects has exactly one timer, set for its next end (0.24.1).

- **When an entry ends,** the timer removes the ended entries, which announces each deactivation once, and sets the timer for the next one.
- **When the entries change** (applied, extended, removed, copied by a split), the timer is set again.
- **The timer is cancelled** when no entries are left or the thing is destroyed.
- **Inside an economy unit,** the timer is set only when the unit commits, so a failed unit leaves no timer.

At startup, and when a character logs in:

- every holder's effects are taken as they stand, silently, so later ends are announced;
- each thing with temporary effects gets its timer;
- entries that ended while the server was down are removed without announcement.

Lookups also treat an ended entry as gone before its timer runs.

## Events and transactions

These events are published only once final:

Since 0.25.0 every `equipment_effect_*` event is also published as `appearance_effect_*`, with `entity` (the item's holder, or the entity itself) and `source`. `combined_appearance_effect_changed` accompanies `combined_equipment_effect_changed`. Score events for an entity's own scores have no `item_id`.

- `equipment_effect_activated` and `equipment_effect_deactivated` (holder, item, `item_id` (nil for a wearer effect), effect, category). An item that leaves a holder (given away, merged into a stack, destroyed) is deactivated for that holder, silently; `item` is nil if it no longer exists;
- `equipment_effect_applied`, `equipment_effect_removed`, `equipment_effect_unlocked`, `equipment_effect_customized`;
- `appearance_score_changed` (holder, item, score, points, was) and `appearance_threshold_reached`;
- `combined_equipment_effect_changed` (holder, effects).

Inside an economy unit they wait for the outermost commit. While a failed unit is rolled back, nothing is announced, and every effect change made inside it is undone (savepoints included). The first time a holder's effects are computed, nothing is announced: what was already there is not news.

## Persistence

| What | Where |
|---|---|
| An item's own effect state (added, switched off, temporary with end times, customization, hidden) | The item's `appearance` property, under `fx`. |
| A character's unlocked cosmetics, display mode, hidden wearer effects and temporary wearer effects | The appearance data, under `fx`. |

Derived effects (from prototypes, conditions, scores, sets and resonance) are never saved. They are recomputed after a restart. No migration is needed, because the new keys are optional.

## Commands

`effects` (alias `cosmetics`). Since 0.25.0, a *target* is any of:

- an item you carry;
- `self`;
- someone or something here: yours (your mount, companion or vehicle) or anyone's, as you perceive them.

| Command | Does |
|---|---|
| `effects` | Your equipment's effects and how you see effects. |
| `effects self` | Your own effects: where they sit, how strong, from what; your scores. |
| `effects <target>`, `effects inspect <target>` | An item: its effects with their detailed texts and what is customizable; effects that could show but don't, and why; its scores and the next threshold. An entity: all its own effects for its owner, else what you perceive. |
| `effects hide\|show\|toggle <effect> [on <target>]` | Hide or show an effect. |
| `effects mode full\|simple\|color\|text\|off` | How effects are shown to you. |
| `effects preview <effect> [on <item>]` | Every text of an effect, filled in. |
| `effects customize <target> <effect> color <c> [<c2>]` \| `style <s>` \| `text <words>` \| `intensity <n>` \| `place <point>` \| `reset` | Change an effect's colours, style, description, intensity or place. |
| `effects unlocked`, `effects use <effect> on <target>`, `effects remove <effect> from <item>` | Your cosmetics. |
| `effects learn <item>`, `effects buy <effect>` | Unlock a cosmetic. |
| Staff (`build`): `effects staff apply\|remove <effect> on <target> [seconds]`, `aura <effect> on <someone> <seconds>`, `unlock <effect> for <someone>` (admin), `test <effect> on <target>` | Targets are items or entities. The shared staff rules apply (`YamiMUD::Ownership`, as for every builder command): anything a player has takes `admin`, wherever it is. That covers the player, their companions, vehicles they own, co-own or rent, items bound to them (on them or on the ground), their corpse, and anything those hold. Other NPCs, mounts, vehicles and objects need the area's builder rights. A builder may still change themselves and what they carry. Audited. |

`look`, `examine`, `inventory`, `equipment` and the room listing show effects as described above.

## GMCP

- `Char.Look` (looking at someone) gains `effects`: what this observer perceives, each with `category`, `perceived` (`full`, `vague`, `covered`, `sound`) and `text`. Name, colours and item are included only when fully seen. No ids are sent, and nothing hidden, covered or out of sight is included.
- `Char.Equipment` gains `effects` per item, the player's own: `active` (id, name, category, colours, hidden, seconds left, short text) and the visible `scores`.

Since 0.25.0, `Char.Look` entries for fully seen effects also carry:

- `intensity`, when above 1;
- `part`, where the effect sits;
- `on`: `self` or `equipment`.

`Char.Look` gains `effect_scores` when the observer owns the entity: themselves, their mount, companion or vehicle.

A client that ignores the new keys sees no change. Telnet text carries the same information.

## Studio

The Appearance tab has an **Equipment effects** view:

- **Definitions.** Categories, effects and scores as records in the geography draft, with summaries. Create, edit, validate, publish and roll back as for every record. Admins edit; builders read and preview.
- **One effect.** Every text of an effect in every display mode, with chosen colours or style, on a chosen item, with why it does or doesn't show there.
- **Fully equipped.** An NPC, mount, vehicle or mech with what it spawns with plus items at chosen advancement levels with chosen effects. It shows:
  - the description;
  - the room line;
  - each item's effects, sources, scores and listing tag;
  - the combined wearer effects (sets and resonance computed as the equipment system does);
  - every display mode;
  - the GMCP an observer would get;
  - lit, dim or dark;
  - live or draft definitions.

Routes:

- `POST /api/appearance/effect_preview`;
- `POST /api/appearance/preview`, extended with `equipped: true` and `wearing: [{proto, enh, effects, custom, hidden}]`.

Previews use throwaway objects. Nothing is spawned, saved or announced.

**Scene** (0.25.0). A view of several entities together, as an observer would read them. Each entity has:

- a prototype (or a player character);
- props, flags, transformations and its own effects;
- states and power;
- a kit at chosen advancement levels;
- optionally, the entity it rides.

The scene can be lit, dim or dark; the observer has flags and a display mode; definitions are live or draft. The preview shows:

- the room listing (riders with their mounts);
- each description;
- each entity's own effects with sources, places and intensities;
- its scores;
- a movement line;
- its action lines;
- the GMCP the observer gets.

Route: `POST /api/appearance/scene_preview`. The effects definition table also lists entity fields (roles, attach points, states, intensity sources, trails).

## Policy

```ruby
appearance_policy effects: true, max_item_effects: 3, max_wearer_effects: 6, max_effect_sentences: 2,
                  effect_layout: "lines", max_effect_lines: 6, room_effect_people: 3, room_effect_lines: 3,
                  effect_display: "full", palette: { crimson: "red", gold: "byellow" }, customization: true,
                  custom_text_max: 120, combat_flourish: 10.0, max_unlocked: 500
```

Since 0.25.0 the policy also has:

- `role_flags`;
- `motion_window` (10 seconds);
- `run_modes`;
- `flying_terrains` and `swimming_terrains`;
- `injured_below` (50) and `exhausted_below` (20);
- `movement_flourish` (20 seconds) and `action_flourish` (10 seconds);
- `disguise_hides_effects` (true).

`effects: false` turns every effect off. Equipment works exactly as before.

## Performance

All figures were measured with `ruby -Ilib -Itest bench/effects_bench.rb` in this release's development container (one core, Ruby 3.3). They are µs per operation, the median of 5 batches. The wearer has a sword at refinement 15 and ascension 1, a mail hauberk at refinement 15, and a silver ring.

| Operation | Without the effects pack | With it |
|---|---|---|
| A description, cached | 19.4 | 35.4 |
| A description, rebuilt | 202.4 | 412.3 |
| Equipment refresh (includes the activation check) | 71.6 | 105.4 |
| An item's effects, cached / rebuilt | | 1.2 / 60.4 |
| A wearer's effects (memoized) | | 8.4 |
| What one observer sees | | 16.7 |
| GMCP payload for one observer | | 92.4 |
| Activation check | | 22.1 |

How the caches work:

- **An item's effects** are cached on the item. The cache key covers the definitions, the item's state and generation, its own and its prototype's appearance, and whether it is worn. It also covers the wearer's sets, resonance, unlocks and transformations, but only for effects whose conditions read them. The same goes for the environment: the light, weather and phase of the room the item is actually in (carried, worn, on the ground, in a container, aboard a vehicle; 0.24.1). The cache expires at the next temporary effect's end.
- **A wearer's effects** are memoized on the wearer.
- **Descriptions** are cached per observer, as before, with the effects and the observer's display mode in the key. One observer's view, mode or senses never leaks to another.
- **Environment readings** are memoized per room per second and cleared when the hour or weather changes.

Estimates (not measured): a full room of 20 people looking at each other costs about 20 × 35 µs = 0.7 ms per round of looks with warm caches. Environment changes check only online players, and only when some effect reads the environment.

### Entities and scenes (0.25.0)

These were measured the same way, in the same container.

| Operation | 0.24.1 | 0.25.0 |
|---|---|---|
| A description, cached | 37.2 | 48.8 |
| A description, rebuilt | 410.7 | 485.9 |
| Equipment refresh | 103.3 | 130.3 |
| Activation check | 22.5 | 48.2 |
| A wearer's effects (memoized) | 9.5 | 11.0 |
| Visible to an observer | 20.2 | 32.7 |

A busy room holds 15 entities:

- 6 characters, 3 of them vampires and 3 with halos;
- 4 shadow-wolf companions;
- 3 evolved horses on the move;
- 2 powered mechs.

| Busy room, 15 entities | Without the effects pack | With it |
|---|---|---|
| One observer's room listing | 242 | 1,420 |
| Every description, cached | 452 | 899 |
| Every description, rebuilt | 2,699 | 6,270 |
| Every GMCP look | 462 | 1,432 |
| Every entity's effects, memoized | | 122 |
| Every entity's effects, rebuilt | | 1,006 |
| Every entity's activation check | | 386 |

Entity effects cost more than equipment effects alone did. The extra goes to:

- ownership and disguise checks per observer;
- the entity's own sources (auto definitions, prototype, species, transformations, scores);
- unlock conditions at each activation check;
- dependency signatures, which now cover the entity's own state.

The signatures include only what some definition reads: props, flags, combat and vehicle state, health, resources, look, parts and motion. States are worked out only when an entity has a state-bound effect, and only the states definitions name.

A refresh that changes nothing no longer rebuilds an entity's effects. The worn-items signature is now what is worn, not the table the refresh rebuilds.

Estimate (not measured): with warm caches, one look at a 15-entity room is about 1.4 ms of server time.

## Tests

| Test | Covers |
|---|---|
| `test/unit/test_effects_entities.rb` (0.25.0, 18 tests) | Covers:<br>• validation of the new fields<br>• roles<br>• sources (species, transformation, props, scores, own)<br>• independence of owner and companion, rider and mount, pilot and mech<br>• attachment (relocation, missing, damaged, covered)<br>• intensity and stages (props, scores, customization)<br>• mount states (moving, galloping, mounted)<br>• movement trails (per observer, blind observers, rate limit)<br>• summon and power-on lines<br>• observer-specific effects, disguises, dim light and darkness<br>• GMCP scores for owners only<br>• ownership and permissions in commands<br>• unlock conditions and selection<br>• events with entity and source<br>• nested savepoints and rollback<br>• display modes and mechanics<br>• persistence across a restart<br>• room listings<br><br>A randomized test (`FX_SEED`, `FX_STEPS`) runs transformations, props, flags, power, motion, lost parts, applied, temporary and hidden effects, failed units and time. After every step it checks that cached equals rebuilt (effects and an observer's descriptions), that events add up, that nothing seen is hidden or out of force, and that each thing with temporary effects has one timer. |
| `test/integration/test_effects_scene_studio.rb` (0.25.0) | The real front end's Scene view (a vampire riding a galloping evolved horse, a shadow wolf at full bond, a powered mech). The scene API: observer flags, darkness, unpowered mechs, text mode, validation, permissions, nothing left in the world, and drafts against live. |
| `test/unit/test_leaks.rb` (`test_entity_effects`) | Rounds of companions, mounts and mechs with effects, moving and summoned, leave no growth. |
| `test/unit/test_effects_review.rb` (0.24.1, 14 tests) | Each issue found in the review of 0.24.0, reproduced before its fix: transformation ids, several transformations, replacement, expiry and restart; ground items and containers following the light; senses, category defaults, owner-only and hidden effects on dropped items, partial perception, darkness, blindness, deafness, text and GMCP, targeting; cosmetic stacks, splits, per-unit customization with rollback, giving and restart; three expiries across a restart with one deactivation each; no duplicate, orphaned or failed-unit timers. Also a randomized test (`FX_SEED`, `FX_STEPS`) of transformations, transfers, light, stacks, temporary effects, time and failed units, checking caches, events, looks and timers after every step. |
| `test/unit/test_effects.rb` (25 tests) | Validation; activation with advancement, groups and replacement; per-instance state and prototypes; events after commit and not after rollback; darkness, dim light, blindness and invisibility; exposed, transparent and opaque coverage; senses, sounds and owner-only; hiding; display modes and the colour fallback; bounded repetition; paid, bounded, sanitized customization; temporary effects with override and expiry; unlocks from services, items and advancement; resonance auras; scores and thresholds; environment re-checks; effects never change mechanics; persistence; commands; the combat flourish rate limit; per-observer caches; vehicles and enclosure; listings and the player's own GMCP; a randomized sequence test (300 steps, `FX_SEED`, 61 seeds checked) where effects never duplicate, cached equals rebuilt, and activations minus deactivations always equal what is in force. |
| `test/integration/test_effects_studio.rb` | The real front end's Equipment effects view under Node; the preview API; drafts, publishing and rollback; permissions; validation. |
| `test/unit/test_leaks.rb` (`test_equipment_effects`) | Rounds of effects play leave no growth. |
| `bench/effects_bench.rb` | The figures above. |

## Limitations

- When the environment changes, only online players' effects are re-checked and announced. An NPC's environment-dependent effect is always right when looked at, but its activation event waits for the NPC's next change. Items on the ground have no holder, so their changes are never announced; they are always right when looked at.
- Entity effects need no pet, evolution or bonding system, and none is included. Such a system sets an entity's props, flags, transformations or resources, publishes `entity_summoned` and `entity_dismissed`, and may register roles and owners through hooks.
- Movement phrases join the plain arrival and departure lines. A custom movement message gets the phrase before its final full stop. A rider moving with a mount moves silently, as before, and the mount's line carries the mount's phrase.
- States are worked out when asked, so an effect bound to a state may show for up to `motion_window` seconds after the entity stops moving.
- Unlock conditions are checked when the entity's effects are, not on a timer. A condition about something that changes without touching the entity, such as a quest flag set elsewhere, counts at the entity's next change, move or login.
- Mechanical integrations (light, heat, damage, detection) are not effects. A pack that wants an effect to light a room does it through the environment, for example by subscribing to `appearance_effect_activated`.
- An owner's own items are described to them at full perception, as their own description is: in the dark or when blind, they still read their own items' effects (senses still apply).
- The combat flourish is per weapon (one line per `combat_flourish` seconds), not per observer.
- Players' descriptions of effects are one line. Their wording is not moderated beyond the sanitizing described above.
- The Studio previews show one observer: an ordinary stranger with no senses. Senses, deafness and coverage by the observer's position are covered by tests, not by the previewer.
