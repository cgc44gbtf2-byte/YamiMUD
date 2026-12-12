# Appearance and Identity

What people and things look like, who they are taken for, and what each observer can tell. Added in 0.22.0.

The system is text only (no sprites or avatars) and genre-neutral: the engine defines no attribute, species or style. Content packs and builders define them, so the same machinery serves a fantasy city, a cyberpunk sprawl or a mech war.

Five rules hold throughout:

- **Appearance is description, not mechanics.** A muscular build is words, not Strength. Nothing in this system reads or changes statistics, skills, abilities or progression. Transformations announce themselves through events, and any mechanical effect belongs to the system that owns it.
- **Identity is separate from appearance.** An entity's permanent id, its name, the identity it presents and what each observer knows are four different things.
- **Nothing is stored twice.** Anatomy comes from combat's `hit_anatomy` and lost parts. Equipment comes from the gear system's slots, layers and coverage. Conditions come from combat, resources, the environment and flags. Appearance stores only what nothing else owns.
- **One place decides what is seen.** Names, descriptions, room listings, targeting and client messages all ask the same functions, so no command can show more than the player could see.
- **Dormant until used.** Without an appearance pack, every entity is shown by its name and every description is what it was before 0.22.0.

Equipment appearance effects (0.24.0) are part of this system, documented in [EFFECTS.md](EFFECTS.md). They add three record types (`effect_category`, `appearance_effect`, `appearance_score`) and two prototype appearance keys:

- `effects`: effect ids, or `{id, when}`;
- `unlocks`: cosmetics a consumable teaches.

They also add a `fx` key in an item's `appearance` property (its own effect state) and in a character's appearance data (unlocked cosmetics, display mode, hidden and temporary wearer effects). Descriptions, room lines, item looks, listings and `Char.Look` include effects through the same perception filter as everything else.

## Turning it on

Add the pack after the ones it describes:

```yaml
game:
  content_packs: [example, worldkit, rpg, resources, equipment, combat, appearance]
appearance:
  enabled: true      # false keeps the definitions but shows everyone by name
```

The `appearance` pack supplies:

- the default attributes, templates (humanoid, human, elf, dwarf, beast, horse, wolf, vehicle, open vehicle, mech), body features, disguises, transformations, services and visible conditions;
- a seed area, `wardrobe`, with layered clothing and armour, masks, a helmet, a disguise kit, a barber offering services, and Varek, the mercenary from the design brief.

The pack starts in `names` mode (everyone is shown by their name, as before). For introduction-based roleplay:

```ruby
# in your own pack, loaded after appearance:
appearance_policy recognition: :introductions, who_names: false
```

## Architecture

`engine.appearance` is an `Appearance::System`. Each responsibility is a separate module, mixed into the system:

| Module | Responsibility |
|---|---|
| `Schema`, `Registry`, `PackDSL` | Definitions: field types (reusing Gear's), template inheritance, pack declarations, Studio records |
| `Profile` | An entity's data, defaults from prototype and template, validation, who may edit |
| `Coverage` | What shows of worn equipment: layers, coverage, transparency, closed garments |
| `Visibility` | What an observer perceives: light, weather, distance, blindness, invisibility, hiding, vehicle enclosure, senses |
| `Physical` | Visible conditions, read from combat, resources, environment and flags |
| `Identity` | Personas, names, recognition records, introductions, targeting, person references |
| `Renderer` | Short descriptions, room lines, look and examine text, vehicles and mounts |
| `Disguise` | Worn and applied disguises, detection |
| `Transforms` | Layered transformations, conflicts, expiry |
| `Modifications` | Haircuts to cybernetics: requirements, costs, durations, permissions |
| `Protocol` | GMCP payloads for the receiving player |
| `Grammar` | Articles, lists, pronouns and verb agreement, tidying, length limits |

### Person references

Text that names people is built once and read by many, so names can't be fixed when the text is written.

`Entity#pn` (and `#pn_s` for possessives) returns a person reference: two private-use characters around the entity's id. Every place text leaves the server resolves references for its reader:

- `Session#write`;
- `Character#send_text`;
- `Session#gmcp`, recursively through the payload.

So one broadcast, "‹Cy› arrives from the north.", reaches Bram as "Cy arrives from the north." and a stranger as "A very tall, red-haired woman arrives from the north."

Rules for references:

- A reference at the start of a sentence is capitalised.
- An entity that no longer exists reads "someone"; one the reader can't perceive also reads "someone".
- Player input has the two characters removed (`ANSI.clean_input`), and attribute text and descriptions are cleaned the same way, so a reference can't be forged to probe who someone is.
- With appearance dormant, `pn` is simply the name and nothing is resolved.

Movement, say and emote, socials and gameplay messages, combat narration, NPC routines and AI, mounting and boarding, trade and the script API's `say`/`emote` all use person references. Out-of-character features keep real names: `tell`, channels, `who` (unless the policy hides it), staff and audit logs.

### Targeting

The dispatcher runs every command with its actor as the current viewer (`Targeting.as`). `Targeting.find` matches a person by what that viewer sees:

- the words of their short description ("look red-haired", "give coin to tall");
- the whole description ("trade a tall man");
- or the name the viewer knows them by.

Targeting follows perception exactly as text does:

- **Full:** the short description's words, the whole description, or a known name.
- **Vague** (a shape in dim light, a room away, through a cabin window): only the words of the vague description ("figure", "very", "a very tall figure"). There is no name and no detail: in dim light, Cy is not "Cy" or "red-haired".
- **None:** nothing.

A real name the viewer never learned matches nothing. `all` and `all.<word>` include only people the viewer perceives, and numbered targets (`2.woman`) count only them. Senses that let an observer see in the dark or into vehicles make perception full, so they target normally.

**Vehicles (0.22.2)** follow the same levels. A vehicle in a dark room or flagged hidden is neither listed nor targeted, and `all` leaves it out. In dim light it is a shape: "A vehicle is here.", targeted as `vehicle`. A template's `unknown_noun` names that shape instead. Seen clearly, a vehicle keeps its name and keywords. You always see a vehicle you are aboard.

**Sensors** are a sense; they find contacts without recognising them:

- Vehicles show by type ("an olive jeep") in the dark too.
- People and creatures show as the reader sees them at that distance ("Cy" only to someone who knows her, a description to a stranger), or as "a life sign" (or "a contact" for a machine) when they can't be seen at all.
- `lockon` and `gun` match what the screen shows, with numbers (`lockon 2.life`), never a name the reader hasn't learned.
- The crew's "Target locked" message names a target in the vehicle's own room as each crew member sees them, and gives one further off as its signature.

**Combat (0.22.2)**: a fighter sees their foe at the level appearance allows at that distance: a room away a shape at best, further off nothing.

- **Clear sight, same room:** condition and position.
- **A shape:** position (range band, rooms, direction) but no condition. `consider` says it is "too indistinct to size up".
- **Out of sight:** "someone", in `Char.Combat` and in `combat` status ("someone (out of sight)").
- **Sensors:** a vehicle whose sensors hold the contact sees it as a shape: where it is, not how it looks.
- **History:** `combat history` names people as the reader knows them.

Replies to the acting player name the target as that player sees them ("You give a kit to a very tall, red-haired woman"). This covers giving, paying, trading, talking, hiring, selling and lending, attacking and considering in combat, and vehicle weapons and sensor locks.

## Data and persistence

An entity's appearance is `entity.appearance_data`, saved with characters, NPCs and vehicles as `"appearance"` in their file (the normal snapshot and write-ahead path). Format 1:

| Key | Holds |
|---|---|
| `t` | template id (else the prototype's, else the policy default for its kind) |
| `a` | attributes `{id => value}`; marks attributes hold `[{"text", "part"}]` |
| `f` | body features `{part => feature id or "none"}` |
| `sd`, `d`, `m` | custom short description, custom long description, description mode |
| `mods` | temporary modifications `[{"id", "mod", "a", "f", "until"}]` |
| `tf` | transformations `[{"id", "tf", "at", "until", "src"}]` |
| `dg` | applied disguises `[{"id", "dg", "at", "until", "src", "as"}]` |
| `known` | recognition records `{persona => {"n" name, "how", "at"}}` (characters) |
| `dt` | disguises this character has seen through `{persona => at}` |
| `locked` | character creation finished |
| `v` | format |

Other data lives elsewhere:

- **Prototypes** carry defaults in `"appearance"`. NPCs and vehicles can set `template`, `attributes`, `features`, `short`, `description`, `mode`, `known`, `enclosure` and `services`; worn items can set their look (see Equipment). An instance saves only what differs.
- **Items' cosmetic state** (dye, a closed coat) is in the item's `"appearance"` property, saved with the item.
- **What isn't stored:** worn equipment (the gear system's), injuries and states (combat's), resources (statistics'), weather and light (the environment's), and item-based disguises (in force while the item is worn).

**Compatibility.** Entities from before 0.22.0 have no data and get their template's defaults. Their old `description` is kept (hybrid mode shows it after the generated text), and characters may set their appearance until they finish (`appearance done`). Reading never creates data, and NPCs that match their prototype save nothing new.

**Transactions.** Changes made inside an economy unit (a paid service, a script's unit) are guarded: if the unit fails, the data is put back in place. Every appearance event waits for the unit to succeed and is dropped if it fails, so packs never hear of a change that didn't happen.

## Definitions (builder reference)

Each kind is a pack DSL method (with `configure_` and `remove_` forms) and a Studio record type. Fields are checked as they are for equipment definitions.

### `appearance_attribute` (record `appearance_attribute`)

| Field | Meaning |
|---|---|
| `type` | `choice`, `text`, `number`, `marks` (scars, tattoos, piercings: a list) or `bool` |
| `options` | choices: values, or `{value, label, short}` |
| `min`, `max`, `unit` | number range and unit |
| `bands` | `[[limit, word], ...]`: words for numbers (`[[155, "short"], [185, nil], [205, "tall"]]`) |
| `group`, `noun` | attributes in a group sharing a noun merge ("long" + "silver" + "hair") |
| `phrase` | description text; `{value}`, `{part}` and pronoun tokens |
| `short`, `short_rank` | the word in short descriptions (`"{value}-haired"`) and its rank (lower comes first) |
| `section` | `lead` ("with …"), `body` ("He has …"), `detail` (own sentences), `voice` (inspect only), `marks`, `hidden` (short description only) |
| `part` | the body part it is on: covered parts hide it |
| `editable` | `player` (any time), `creation` (until `appearance done`, or while the policy's unlock flag is set), `staff`, `none` |
| `required`, `default`, `max_length`, `max_marks`, `order` | as named |

### `appearance_template` (record `appearance_template`)

What a kind of body is. Templates inherit (`inherits`): fields override, attribute settings merge, rules accumulate.

| Field | Meaning |
|---|---|
| `attributes` | per-attribute overrides: `required`, `default`, `options`, `min`, `max`, `editable`, `enabled: false` |
| `only` | the attributes it has (otherwise all, minus disabled) |
| `features` | default body features `{part => feature}` |
| `noun`, `noun_attribute`, `nouns` | the noun ("man", "horse", "mech"), possibly chosen by an attribute |
| `pronoun`, `pronouns` | `he`, `she`, `they`, `it`, possibly by the noun attribute |
| `short`, `lead` | optional formats (`"{paint_finish} {color_scheme} {noun}"`) |
| `max_adjectives`, `max_length` | limits |
| `identity_parts` | covered, they hide who someone is (default `face`) |
| `noun_parts` | covered, they hide the noun and pronouns ("a masked figure") |
| `unknown_noun` | the word then used (default "figure") |
| `enclosure` | vehicles: `open`, `windowed`, `tinted`, `sealed` |
| `anatomy` | the combat anatomy it matches (for builders' reference) |
| `rules` | custom validation, below |

Templates are not classes: they restrict nothing beyond appearance.

Custom validation is data:

```ruby
rule when: { facial_hair: ["a full beard"] }, forbid: { apparent_age: %w[young] }, message: "..."
rule when: { presentation: "person" }, require: %w[voice]
```

Packs (trusted code) may add `appearance_validator { |entity, attrs, api| nil or "reason" }`. Builders never run code.

### `body_feature` (record `body_feature`)

Wings, tails, horns, claws, fangs, extra limbs, prosthetics, implants, organs. Fields:

- `part`, `kind` (`natural`, `limb`, `prosthetic`, `implant`, `organ`) and `replaces`;
- `phrase` (pronoun tokens);
- `visible` (`always`, `covered`: hidden when the part is covered, or `internal`);
- `adds_part`, which is for combat's `extra_parts` and is not applied automatically.

Missing parts come from combat (`combat_data["lost"]`) or a feature of `"none"`. Damaged parts come from combat (visible conditions). Replaced and transformed parts come from features and transformations.

### `disguise_template` (record `disguise_template`)

| Field | Meaning |
|---|---|
| `kind` | `mask`, `helmet`, `hood`, `wig`, `makeup`, `prosthetic`, `voice`, `illusion`, `ability`, `device`, `transformation`, `other` |
| `identity` | true: presents a separate persona |
| `conceals` | attributes, or `identity`, `voice`, `noun` |
| `overrides`, `adjectives`, `noun`, `voice` | how it looks and sounds |
| `difficulty` | against detection |
| `defeated_by` | senses that always see through it |
| `detect` | the detection weights (else the policy's) |
| `requires`, `item`, `consumes`, `duration` | a condition, a kit item (kept or used up), and how long it lasts |

### `appearance_transformation` (record `appearance_transformation`)

The DSL name avoids the older generic `transformation` content kind.

| Field | Meaning |
|---|---|
| `template` | the body while transformed (a wolf) |
| `overrides`, `conceals`, `features`, `adjectives`, `noun`, `voice` | what changes |
| `effects` | visible sentences |
| `senses` | senses it grants (darkvision, scent) |
| `recognition` | `normal`, `harder` (with `difficulty`) or `unrecognizable` |
| `priority` | layering order |
| `group`, `conflict` | `replace`, `refuse` or `stack` |
| `duration`, `permanent`, `message_on`, `message_off` | as named |

### `appearance_mod` (record `appearance_mod`)

| Field | Meaning |
|---|---|
| `set`, `choose`, `choices`, `add_mark`, `remove_mark`, `features`, `transformation` | what changes |
| `permanent`, `duration` | permanent, or temporary for `duration` |
| `requires` | a condition, as for equipment |
| `cost` | `{currency, amount}`, charged in the same economy unit as the change |
| `permission` | `play`, `build` or `admin` |
| `sources` | who may apply it: `service`, `item`, `quest`, `craft`, `ability`, `environment`, `admin`, `self` |
| `message`, `room_message` | what the target and the room are told |

### `visible_condition` (record `visible_condition`)

`source` is one of:

- `injury` (ids: injury types; parts), `bleeding`, `disabled` (parts) or `state` (combat states);
- `health` or `resource` (with `below`, a percentage);
- `environment` (`weather`, `outdoors`);
- `flag` or `prop`.

`text` uses pronoun tokens and `{part}`. Only the highest `priority` in each `group` shows. Packs add their own with `appearance_condition(:id) { |entity, api| text or nil }`.

### `appearance_policy` (record `appearance_policy`, id `default`)

| Field | Default | Meaning |
|---|---|---|
| `recognition` | `names` | `names`, or `introductions` (strangers shown by their looks) |
| `npc_names` | `visible` | NPC names shown (a prototype's `known` overrides) |
| `who_names` | true | false: `who` shows only a count (staff still see the list) |
| `default_template`, `npc_template`, `mount_template`, `vehicle_template` | – | defaults by kind |
| `description_mode` | `hybrid` | `generated`, `custom`, `hybrid` |
| `custom_descriptions`, `max_custom` | true, 2000 | players' written descriptions |
| `detect` | perception 1.0 | `{observer: {stat: weight}, target: {...}, base, scale, min, max}` |
| `dim_light` | 40 | below this light level, people are shapes |
| `opaque_below` | 0.5 | transparency below which an item hides what is under it |
| `layer_names` | – | words for layers 0 to 4 |
| `identity_parts` | `face` | covered, they hide who someone is |
| `cover_difficulty` | 40 | the difficulty of recognising a covered face |
| `max_known`, `max_equipment`, `unlock_flag`, `recognize_cooldown` | – | limits |
| `cache`, `cache_size` | true, 20000 | description cache |
| `senses` | – | what each sense allows: `dark`, `invisible`, `illusion`, `identity`, `enclosed` |

## Descriptions

Descriptions are rendered for one observer at a time:

- **short:** "tall, silver-haired man" (with an article where used as a name);
- **room line:** "A tall, silver-haired man is here.";
- **look:** the paragraph;
- **examine / inspect:** look, plus voice and a layer-by-layer list of visible equipment.

The look paragraph, in order:

1. a lead ("Varek is a tall, broad-shouldered man with silver hair and pale blue eyes.", or "You see …" for a stranger);
2. body ("He has …");
3. features;
4. marks;
5. detail sentences;
6. effects;
7. equipment ("He wears a weathered black coat over a reinforced leather vest.");
8. held items;
9. visible conditions.

**Grammar.** Missing, concealed or modified attributes simply drop out; sentences stay whole ("Cy is a person with grey eyes."). Tokens agree with the pronoun: `{He} wear{s}` gives "she wears" and "they wear". Repeated sentences are dropped, the short form's words aren't repeated in the lead, and text is cut at a sentence end to the template's `max_length`.

**Modes.**

- `generated`: only generated text.
- `custom`: the written text, then what is worn and visible conditions (generated, so they stay true).
- `hybrid`: generated text, then the written text.

Written text is never shown while a disguise or covered face hides who someone is.

## Equipment and clothing layers

An item's look comes from its prototype's `"appearance"` and the item's own `"appearance"` property:

| Field | Meaning |
|---|---|
| `name`, `worn` | what it is called worn ("a weathered black coat") |
| `layer` | number or layer name (default: the gear layer); 0 undergarment, 1 clothing, 2 armor, 3 outerwear, 4 accessory |
| `covers` | body parts (default: the gear coverage, else the slot's parts) |
| `transparency` | 0 opaque to 1 clear |
| `visibility` | `visible`, `hidden` (never shown), `concealable` (hidden by anything opaque over it) |
| `conceals` | attributes it hides (a mask: facial features) |
| `closable`, `closed_covers` | a coat open or closed (the item's state `closed`; `appearance open\|close <item>`) |
| `material`, `colors`, `conditions`, `adjective`, `disguise` | material, primary and secondary colours, text by gear condition state, "masked" or "armored", and a disguise it applies while worn |

How layers combine:

- An item is hidden when an opaque item on a higher layer covers all of its parts. A concealable item is hidden by any opaque item over any of its parts.
- Held items always show.
- Covered parts hide the attributes, marks and features on them: a helmet hides hair and face, gloves hide a prosthetic hand.
- An item is described as worn "over" lower layers it overlaps or shares a slot with.
- When five or more parts are covered by items sharing an adjective, it becomes "heavily …" ("a heavily armored figure").

Concealed items are never shown by `look`, `examine`, `inspect`, room listings or GMCP. The wearer sees them in `visible`, as "Hidden from view: …".

## Identity and recognition

**Personas.** Someone presents their own identity unless something hides it, and the strongest concealment wins:

- an identity-hiding disguise (a mask, makeup, an illusion);
- a transformation that is `harder` to recognise or `unrecognizable`;
- or covered identity parts (a closed helm).

A hiding persona is `<id>~<instance>`: a separate identity. Introducing yourself masked as "the Crow" teaches the mask's name, not yours.

**Recognition records** are the observer's, keyed by persona id (never by name, so renames don't break them). They come from introductions (`introduce`, with the true name or an alias), `remember <someone> as <name>`, or seeing through a disguise. `forget` removes one; `identities` lists them (names and how, never ids).

**Modes.**

- `names`: everyone is shown by name, except behind a hiding persona.
- `introductions`: strangers are shown by their short description until known, and NPCs follow `npc_names` and their prototype's `known`.

Different observers may know the same person by different names (aliases), and one observer may know two personas of the same person without connecting them.

## Disguises and detection

Worn disguises are items whose look names a disguise template, in force while worn. Applied disguises (makeup, voice, illusions, devices, abilities) are listed in the entity's data, with optional expiry and attribute choices ("disguise wig hair_color blond").

An observer sees through a disguise:

- **by sense:** one listed in its `defeated_by`, or a sense the policy lets see illusions or know identities;
- **by one passive check** per observer and persona: a chance from the policy's `detect` weights against its difficulty;
- **by `recognize`:** a deliberate attempt, with a small bonus, after a cooldown;
- **by watching** it go on.

Successes are remembered. A failed check reveals nothing: the observer sees the disguise, and only that.

Detection uses the game's own statistics: missing ones count as 0. Packs can adjust every chance with `detection_rule`. There is no disguise class or profession.

## Transformations

`transform(entity, id, duration:, source:)` and `untransform(entity, id = nil)` apply and remove overlays. They are layered by priority; templates, attributes, features, senses and recognition all follow the overlay. Conflicts are resolved by group, and expiry is checked lazily and on timers that survive restarts. The base appearance is never changed, so removing an overlay restores it.

A player can become a vampire through a quest, a ritual, an infection or any event that calls `api.appearance.transform(char, "vampire")`. No class is involved. The vampire's statistics and weaknesses are other systems' business, through `transformation_applied`.

## Modifications

`modify(target, id, choice:, payer:, provider:, source:, role:)` is the one path for every source:

- NPC services (`appearance services`, `appearance order <service> [choice] [on <part>]`), where NPCs offer the modifications in their prototype's `services`;
- items, quests, crafting, abilities, the environment;
- staff (`appearance for <someone> modify <id>`).

Requirements, sources, permission, cost (charged in the change's economy unit), duration and validation all apply.

## Visibility and senses

`perception(observer, target)` is `:full`, `:vague` (a shape: dim light, a room away, a windowed cabin) or `:none`. What it uses:

- the environment's darkness and light (cached per room for a second; dark flags and people coming and going count at once) and weather;
- distance in rooms;
- blindness (flag `blind`, or a combat state with the `blind` flag);
- invisibility (flag `invisible`; seen with `see_invisible` or a sense);
- hiding (flag `hidden` or combat's `hidden` state; a spot check per observer and hiding);
- vehicle enclosure;
- the observer's senses (flags `sense_<id>`, transformations).

## Mounts, vehicles and mechs

Vehicles and mounts have appearance profiles of their own:

- the vehicle templates (chassis, colour scheme, paint finish, decals, insignia, identification markings, cosmetic modifications);
- beast templates (species, size, coat, markings).

Equipment and installed components show through Coverage (a saddle, armour plating). Weapons are listed from the vehicle system, and damage from visible conditions (`applies: vehicle`).

A pilot and their vehicle are separate entities with separate profiles: nothing about the pilot changes the vehicle, or the reverse. Occupants are seen as the enclosure allows:

- `open` mounts and vehicles: fully;
- `windowed`: as a shape;
- `tinted` or `sealed`: not at all, unless the observer has a sense that sees into enclosed vehicles (thermal, sensors).

## Commands

| Command | Use |
|---|---|
| `appearance` | your appearance, attributes and what you may change |
| `appearance set <attribute> <value>` | change one (marks: `add <text> [on <part>]`, `remove <n>`, `clear`) |
| `appearance options <attribute>` | the choices |
| `appearance done` | finish character creation |
| `appearance open\|close <item>` | fasten or open a garment |
| `appearance services`, `appearance order <service> [choice]` | NPC services here |
| `describe`, `describe <text>`, `describe short <text>`, `describe mode <m>`, `describe clear`, `describe self` | your written descriptions, and what others see |
| `visible` | what others see of you now, and what is hidden |
| `look <someone>`, `examine <someone>`, `inspect <someone>` | others, as you see them (inspect also inspects items) |
| `introduce self [as <alias>] [to <someone>]` | introductions |
| `remember <someone> as <name>`, `forget <name>`, `recognize <someone>`, `identities` | names you know |
| `disguise [<disguise> [<attribute> <value> ...]]`, `undisguise [<disguise>]` | disguises |
| `appearance preview <someone> [as <observer>]` (builders) | a description from an observer's perspective |
| `appearance for <someone> set\|show\|template\|transform\|untransform\|disguise\|undisguise\|modify\|describe\|unlock\|lock ...` (staff) | builders for NPCs, admins for players; audited |

Room listings, examination, equipment, socials, combat messages, movement, mounting and boarding all name people as the reader sees them.

## Events

All are published through the event bus. Inside an economy unit they wait for it to succeed and are dropped if it fails.

| Event | Payload |
|---|---|
| `appearance_changed` | `entity`, `by`, `attributes` or `modification`, or `reason` |
| `description_changed` | `entity`, `by`, `short`, `mode` |
| `identity_introduced` | `actor`, `observer`, `name`, `alias` |
| `identity_recognized` | `observer`, `target`, `name`, `how` |
| `identity_forgotten` | `observer`, `name` |
| `disguise_applied`, `disguise_removed` | `entity`, `disguise`, `source`, `reason` |
| `disguise_detected` | `observer`, `entity`, `disguise`, `kind`, `how` |
| `transformation_applied`, `transformation_removed` | `entity`, `transformation`, `source`, `reason`, `until` |
| `body_feature_changed` | `entity`, `part`, `feature` |
| `equipment_visibility_changed` | `entity`, `item`, `worn` |

## GMCP

| Package | Contents |
|---|---|
| `Char.Appearance` | your own short description, description, disguises and transformations |
| `Room.Occupants` | who you perceive here: `[{ref, name, short, known}]` |
| `Char.Look` | what you looked at: `{ref, name, short, description, equipment}` |

**How often `Room.Occupants` comes** *(0.28.0)*:

- A player who hasn't had a list for `appearance.occupants_interval` seconds (default 0.5) gets one at once, so a single arrival or departure shows immediately.
- Changes within that time are merged into one list, sent when it ends. So a player gets at most two lists per interval.
- Past 20 occupants, the interval grows with the room: with 400 people, a list every 10 s.
- Each list is built for its viewer. Before 0.28.0 every arrival sent every watcher a fresh full list, so a crowded room cost O(n²) work and bytes per arrival. That was enough to overflow Mudlet users' output buffers (512 KB) at a gathering of a few hundred.
- Clients that don't take a package never cause it to be built.

`ref` is opaque and per observer and persona, so a disguise has its own:

- **Stable:** only for someone the observer perceives fully and recognises (by a name they were told, or one that shows).
- **Per sighting:** anyone else gets a reference tied to the current sighting (either of them entering a room starts a new one) and the current level of perception.

So a stranger seen again, a shape in the dark, and the same person before and after their name is learned all have unrelated references: a client can't relate what its player can't.

Every field is built at the observer's level of perception, by the same functions as the text: a shape's `short` is the vague description, and only a full look lists `equipment`. Nobody unperceived is listed, and no `Char.Look` is sent for them. Payloads never contain:

- internal ids or undiscovered names;
- hidden equipment or concealed features;
- undetected disguises;
- invisible people;
- staff information.

Every other GMCP message that names someone (`Comm.Channel.Text` for `say`, `Char.Combat`'s target, `Char.Vehicle`'s crew and sensor lock, `Economy.Trade`'s partner) carries person references or labels resolved per reader. A combat target that can no longer be perceived is sent as "someone" alone. A shape (dim light, a room away, held only by sensors) is sent with its position but no condition (0.22.2). Telnet clients get the same information as text.

## Studio

The Appearance tab (0.22.1) has three views.

**Designer.** It lists, with summaries and origins:

- attributes, templates (as written and as resolved through inheritance), anatomical features, disguises, transformations, modifications and visible conditions;
- the recognition policy.

Admins edit them as global records through the geography draft. Publishing and revisions work as everywhere, so a rollback restores the previous definitions; builders read them.

**NPCs, mounts, vehicles, items.** Every prototype that can have an appearance, by role: NPCs, mounts, vehicles and mechs, and equipment (coverage and cosmetic properties). There is a JSON editor for its `appearance` field, saved to the area draft with the area's permissions and checked when saved (422 for unknown keys or bad values), with an example to start from.

**Preview.** Text only, never drawn. You choose:

- who to preview, and unsaved appearance changes merged over the prototype's;
- items to wear (several layers), disguises and transformations;
- the light (lit, dim, dark), live or draft definitions, and the name acquaintances know.

It shows:

- the short and vague descriptions;
- room lines for a stranger, an acquaintance taken in by a disguise, and one who sees through it;
- look and examine text;
- the layers (what each item covers, and whether it shows);
- validation problems (attributes out of range, missing required ones).

Routes:

- `GET /api/appearance/defs` (builders);
- `POST /api/appearance/preview` (builders). It takes `prototype` or `data`, `appearance`, `wearing`, `disguises`, `transformations`, `light` (`lit`, `dim`, `dark`), `draft`, `name` and `known_as`, and answers 422 for invalid input. It is built from throwaway objects that are never put in the world.

## Script API

`api.appearance` is the system. The methods content packs use:

| Method | Use |
|---|---|
| `describe(e, observer, detail:)`, `short(e)`, `display_name(e, observer)` | text |
| `set_attributes(actor, target, changes, role:)` | attributes |
| `set_description`, `set_template` | descriptions and templates |
| `modify` | modifications |
| `transform`, `untransform` | transformations |
| `apply_disguise`, `remove_disguise` | disguises |
| `introduce`, `remember`, `forget`, `recognized?` | recognition |
| `perception` | visibility |

Packs add data hooks with `appearance_validator`, `appearance_condition` and `detection_rule`.

## Performance

**Measured** (`bench/appearance_bench.rb`, this machine, Ruby 3.3.6):

- 20 people, 10 of them wearing a coat and a vest;
- introductions mode;
- median of three runs on a quiet machine.

| Operation | First build | After optimisation |
|---|---|---|
| a person's name for one observer | 70 µs | 7.2–8.0 µs |
| short description (memoised) | 28–41 µs | 3.5–4.4 µs |
| look paragraph, cached / uncached | 57–67 / 349–405 µs | 36–43 / 255–298 µs |
| room listing with 20 people | 2,180–2,540 µs | 331–375 µs |
| one message resolved for one / 50 readers | 72 / 3,370–3,690 µs | 12.6 / 590–630 µs |
| text with no person reference (every line sent) | – | 0.1 µs |

The optimisations:

- short descriptions, personas and names are memoised on the entity, keyed on everything they depend on;
- worn equipment is keyed by the gear system's own table and item generations, instead of hashing it;
- room light is cached for a second.

**0.22.1, measured** (same machine; median of three runs, 0.22.0 against 0.22.1 on the same world): the visibility fixes made `gmcp_ref` cost 12.3–12.8 µs instead of 4.8–5.4 µs, because it now checks perception (one per person in a GMCP payload). `look_payload` costs 34–36 µs instead of 27–32 µs, `matches_for?` 18–20 µs (unchanged), and a numbered target among 20 people 366–420 µs instead of 389–423 µs. The figures in the table above were re-measured on 0.22.1 within their ranges, but a background test run was going at the time.

**Estimates (not measured).** At 50 people in one room, each broadcast costs about 0.6 ms of name resolution. A game with such rooms, many messages per second and introductions mode should expect that cost per message. In names mode, and for people without disguises, resolution takes the same memoised path.

## Tests

| File | Covers |
|---|---|
| `test/unit/test_appearance.rb` | creation and validation, template inheritance and rules, custom attributes and records, statistics untouched, description generation and grammar, modes, non-humanoid anatomy, layering and concealment, transparency, helmets and armour, item conditions, observer-specific text, darkness, dim light, blindness, invisibility, hiding and distance, visible conditions, cache invalidation, persistence and restart, old characters, permissions, transaction rollback |
| `test/unit/test_appearance_identity.rb` | introductions, aliases, renames, person references, forged references, movement and speech, targeting, NPC names, disguises (masks, failed detection, detection, witnesses, senses, kits, illusions and expiry, helmets, masked introductions), transformations (layering, conflicts, expiry, restoration, senses), modifications from many sources, commands, staff permissions, GMCP security, events, rollback; pilots and mechs, mounts and riders |
| `test/unit/test_appearance_visibility.rb` | GMCP in dim light, references that don't correlate, nobody unseen listed, GMCP matching text; targeting shapes only by what shows, concealed and unknown names, numbered and `all`, senses, replies naming the target as seen, NPCs |
| `test/integration/test_appearance_studio.rb` | the Studio's real Appearance tab under Node: views, prototype editing, previews (layers, disguises, light, unsaved changes, draft definitions), publishing and rollback, permissions, validation |
| `test/unit/test_appearance_integration.rb` | pack hooks, Studio preview and permissions, record checks, combat narration, room listings, real characters' text, `who`, the full event list |

## Limitations

- Distance is rooms: a room away is a shape, two rooms is nothing. Line of sight beyond adjacent rooms (`scan`) isn't part of this release.
- Text is English. Templates and phrases are data, so other languages need their own grammar helpers (articles, agreement).
- `adds_part` on a body feature is descriptive: it doesn't change combat's anatomy automatically. Use combat's `extra_parts`.
- An item lit in place (a torch's flag set while nobody comes or goes) may take up to a second to light a room for appearance purposes.
- OOC channels, `tell` and staff tools use real names, by design. So do remote, record-like economy notices (a market sale, a bank transfer, a contract): commercial records name their parties.
