# Equipment, Crafting and Item Sets (0.13.0)

The Universal Equipment, Crafting and Item Set System gives the engine's
items categories, materials, quality and rarity, durability, equipment
slots, weapons, armor and shields, set bonuses, encumbrance, ownership
rules, crafting, enhancement, sockets, salvage and loot generation.

It builds on what already exists:

- **items**: the same entities, now with a `gear` part;
- **inventories and containers**: the same moves, through `World#transfer`;
- **merchants**: shop records gain repairs, appraisal and crafting services;
- **resource nodes, occupations and the economy**: NPCs craft from real
  materials and their products join their shop's stock;
- **statistics and resources**: equipment gives modifiers through the RPG
  library.

This milestone contains no combat. Damage, attack profiles, protection,
resistance, penetration, blocking and parrying are data for a later combat
system. Nothing here resolves an attack, mitigates damage, kills anyone or
distributes combat rewards.

**0.14.0:** the optional combat system ([COMBAT.md](COMBAT.md)) uses this
data: attack profiles, damage types, armour per covered slot with layers,
shields, parrying weapons, ammunition (and the `ld` loaded-ammunition
field), natural weapons, wear on contact (gathered to whole points), loot
tables for corpses. Items cannot be swapped in the middle of an attack.

Every category, slot, material, level, set, recipe and table described
here is a definition from a content pack (or a Studio record). The engine
defines none of them. Without a pack declaring any (game.content_packs
without `equipment`), the system is dormant and items behave as in 0.12.0.

## Contents

- [Using it](#using-it)
- [Architecture](#architecture)
- [Items](#items)
- [Slots, bodies and wearing](#slots-bodies-and-wearing)
- [Weapons, armor, shields, damage types](#weapons-armor-shields-damage-types)
- [Materials, quality, rarity, condition](#materials-quality-rarity-condition)
- [Requirements](#requirements)
- [Modifiers and effects](#modifiers-and-effects)
- [Item sets](#item-sets)
- [Inventory, containers, stacks and encumbrance](#inventory-containers-stacks-and-encumbrance)
- [Ownership and restrictions](#ownership-and-restrictions)
- [Crafting](#crafting)
- [Components](#components)
- [Enhancements, sockets and attachments](#enhancements-sockets-and-attachments)
- [Durability, repair, salvage](#durability-repair-salvage)
- [Loot and item generation](#loot-and-item-generation)
- [Economy](#economy)
- [Content-pack DSL](#content-pack-dsl)
- [Ruby API and events](#ruby-api-and-events)
- [Players' commands](#players-commands)
- [Staff](#staff)
- [World Building Studio](#world-building-studio)
- [GMCP, MSDP, web client](#gmcp-msdp-web-client)
- [Persistence and integrity](#persistence-and-integrity)
- [Performance (measured)](#performance-measured)
- [Tests](#tests)
- [Limitations](#limitations)

## Using it

Add `equipment` to `game.content_packs` (the shipped `config/yamimud.yml`
does not list it by default). It provides:

- 16 slots and 4 body layouts;
- 16 item categories;
- 12 damage types;
- 11 materials;
- 8 quality and 7 rarity levels;
- 6 condition and 4 encumbrance states;
- 16 weapon classes with attack profiles;
- the Shadowstalker set;
- 13 crafting disciplines and 9 station types;
- example recipes, enhancements, attachment types, components, affixes and
  loot tables.

Its seed area, **armory**, has 38 example prototypes, a forge and an anvil.
A game refines all of it from its own pack, listed after `equipment`:

```ruby
configure_material :steel, durability: 2
remove_rarity_level :mythic
configure_gear_policy carry_capacity: 150   # or gear_policy carry_capacity: 150
```

It can also refine it in the Studio's Equipment tab.

## Architecture

| Part | File | What it does |
|---|---|---|
| Schemas | `gear/schema.rb` | the field types of every definition kind, the policy defaults, the Studio record types |
| Registry | `gear/registry.rb` | pack ops (define / configure / remove) in pack order, Studio records on top, cross-checked; immutable and versioned |
| Item schema | `gear/item_schema.rb` | the `gear` field of an item prototype (and of an item's own overrides) |
| Conditions | `gear/conditions.rb` | requirements and conditions as data; extension point for races, classes, traits, skills, levels |
| Item data | `gear/item_data.rb` | an item's own state, saved with it |
| Views | `gear/view.rb` | an item's effective properties, computed and cached |
| Equipment | `gear/equipment.rb` | layouts, wearing, requirements, modifiers, sets |
| Inventory | `gear/inventory.rb` | weight, encumbrance, containers, stacks, binding, the transfer guard |
| Crafting | `gear/crafting.rb` | recipes, knowledge, stations, tools, jobs, outcomes, NPC production |
| Workshop | `gear/workshop.rb` | durability, repair, enhancements, sockets, components, salvage |
| Loot | `gear/loot.rb` | loot tables and generation |
| Market | `gear/market.rb` | appraisal, shops; GMCP, MSDP |
| System | `gear/system.rb` | `engine.gear`: lifecycle, events, caches |

### Decisions

**Prototype and instance.** An item made from a prototype holds only what
is its own: overrides, quantity, durability, binding, enhancements,
sockets, components and history. Changing one item never changes its
prototype or another item, and a prototype change reaches every item that
does not override it.

**Views are cached and invalidated precisely.** An item's view depends on
three things:

- the definitions' version;
- the prototype's data object, which is replaced when a prototype is
  published;
- the item's own change counter.

A view is rebuilt only when one of these changes. Most reads, including
re-checks, use a cached view: about 1 µs, against about 80 µs for a
rebuild.

**Items without state of their own share one view.** An item whose state
has none of overrides, quantity, durability loss, enhancements, sockets,
components, affixes or a custom name (most items: fresh from a
prototype, and merely worn, owned or reserved) uses one view per
prototype instead of its own. This halved the live objects per worn item
(36.5 to 17.3 objects per item, measured over 9,000 worn items; see Performance) and
with them the garbage collector's pauses. Packs with an
`item_property_rule` turn sharing off, because the rule receives the item.

**Bonuses are derived, never accumulated.** What an actor wears is saved
on the items (their slots). The modifiers that equipment, sets and
encumbrance give are derived from that and compared with what the actor
has. Only the difference changes, in one statistics transaction.

| Sources | Category | Persistence |
|---|---|---|
| `item:<id>`, `set:<id>`, `encumbrance` | `equipment` | transient (not saved) |

So bonuses cannot be duplicated (wearing, removing and wearing again gives
the same set), and none can persist from an item that was removed,
destroyed, broken or invalidated.

**One door for moves.** Every item move goes through `World#transfer`,
which asks the gear system's transfer guard first. Players' commands,
shops, crafting and scripts therefore enforce the same rules:

- reserved materials;
- container limits;
- binding;
- no-drop, no-trade and unique items;
- worn items.

**Event-driven.** Nothing scans items, characters or jobs per tick.
Recalculation happens when something relevant changes:

| Trigger | When it causes a recalculation |
|---|---|
| wearing or removing | always |
| a worn item changing | always |
| a requirement-bearing actor's statistics changing | only for that actor |
| a move | only for conditional modifiers |
| definitions published | all |
| an encumbrance state changing | only that actor (a move of goods that keeps the state does not) |

Crafting jobs are scheduler tasks. Client updates are coalesced and
change-only.

## Items

The prototype field `gear`, an object:

| Field | Meaning |
|---|---|
| `category`, `subcategory` | a category (with its parents, defaults and slots), a free subcategory |
| `material` | a material id, or `{"blade": "steel", "grip": "leather"}` with `composition` weights |
| `quality`, `rarity` | levels (independent of each other) |
| `weight`, `volume`, `value` | per unit (value: else the prototype's `value`) |
| `durability` | maximum durability (absent: indestructible) |
| `stackable`, `stack_limit` | stacks (items with durability or sockets never stack) |
| `slots` | alternatives: `[["primary_hand"], ["secondary_hand"]]`; a two-handed weapon `[["primary_hand", "secondary_hand"]]` |
| `layer`, `covers`, `conceal`, `excludes`, `tags` | layering, coverage, concealment, exclusions |
| `requires`, `on_unmet` | requirements, and what happens when no longer met (`disable`, `unequip`, `block`) |
| `mods`, `effects` | statistic and resource modifiers; effects |
| `weapon`, `armor`, `shield` | see below |
| `container` | `{"volume": 30, "weight": 50, "items": 20, "reduction": 0.25, "accepts": ["material"]}` |
| `station`, `tool`, `component`, `attachment`, `sockets` | crafting roles |
| `teaches` | a recipe item |
| `bind`, `no_trade`, `no_drop`, `no_destroy`, `unique` | ownership and restrictions |
| `salvage`, `broken`, `sets`, `enhance`, `capacity`, `loot`, `props`, `name_template` | the rest |

An item instance's own state (`Item#gear`, saved with it):

| Key | Contents |
|---|---|
| `o` | overrides of the fields above |
| `n` | quantity |
| `dur`, `dloss` | durability, permanent loss |
| `worn` | slot keys |
| `own` | binding |
| `enh` | enhancement levels |
| `sock` | socketed attachments (embedded items) |
| `comp` | components (embedded items) |
| `aff` | affixes |
| `rsv` | the crafting job holding it |
| `name`, `desc` | a custom or generated name and description |
| `crafted` | who made it, the recipe, the outcome and the inputs |
| `hist` | its history (the last 32 events: created, generated, crafted, equipped, removed, enhanced, repaired, rebound, worn down) |

NPC prototypes gain:

- `layout` (body layout);
- `loot` (a loot table);
- `equip` (item prototypes it is spawned wearing).

## Slots, bodies and wearing

Slots (`equip_slot`) have:

- a body part;
- a number of layers (how many items can be worn there at different
  layers; the default pack gives chest, legs, feet, hands, head and arms
  three);
- `hand: true` for wielding.

A body layout (`body_layout`) lists slots and counts. It may inherit
another and disable slots.

An actor's layout comes from, in order:

1. its prop `layout`;
2. its prototype's `layout`;
3. the policy's `default_layout` (default `humanoid`).

The props `extra_slots` (`{"finger": 2}`) and `disabled_slots`
(`["primary_hand"]`) adjust it: extra limbs, lost limbs, transformations
later.

Slot keys are the slot id for the first instance and `id.N` for the next
ones: `finger`, `finger.2`, `primary_hand.2`.

Wearing (`equip`) chooses the first slot alternative that fits:

- a free instance of each slot;
- no item at the same layer in that instance, and no more items than its
  layers;
- no item at the same layer covering the same body parts;
- no exclusion between their tags (`excludes`);
- two-handed weapons take both hands;
- dual wielding follows the policy `dual_wield` (default yes).

Players may name the slot: `wear ring on finger.2`. Concealed items
(`conceal`) are worn without an announcement.

An item stays worn but **inactive** (gives nothing, counts for no set)
when any of these is true:

- it is broken;
- its slot no longer exists (a disabled limb, another layout);
- its requirements are no longer met and its policy is `disable`.

With `unequip` it is taken off; with `block` it stays active but
`usable?` says no.

## Weapons, armor, shields, damage types

Weapon classes (`weapon_class`) give their weapons:

- a category;
- a number of hands;
- default damage types;
- attack profiles.

A profile has:

- damage `[min, max]` and damage types;
- `interval`, `execution`, `recovery`;
- `reach`, `range [min, max]`;
- `hands`;
- `ammo {type, per_shot}`, `capacity`, `reload`;
- `penetration`, `block`, `parry`;
- `throwable`, `mods`, `effects`;
- `stats` (1.0.39): the statistics its damage grows with, and their weight: `{ perception: 1.5 }`. Without it, those of the damage's category (`damage_stats`, [COMBAT.md](COMBAT.md)). It holds for basic attacks and for techniques that strike with the weapon, whatever types its damage has; the first one named is also what steadies the weapon's long preparations in a rounds mode. A technique with damage of its own keeps its own.
- `noun` (1.0.0): what its blow is called in combat messages ("Dov's arrow", "a war mech's cannon burst"). It must be 1 to 40 letters, spaces, apostrophes or hyphens, with no colour codes or markup. It is checked in packs, in records edited in the Studio and in an item prototype's own profiles. Without it, a weapon that shoots is named for its ammunition (`arrow`, `bolt`), else "shot"; any other weapon is named for its profile ("slash"). The Studio's item preview shows each profile's name in its "in combat" row.

A weapon may have several profiles (the default spear: thrust, sweep and
throw) and its own. **Natural weapons** (claws, teeth, fists) are classes
with `natural: true` and no hands. A prototype or an NPC can carry them
without an inventory item.

Armor has:

- `protection` per body part;
- `resist` per damage type (material resistances are added);
- `mobility`, `environment`, `conditional`, `effects`.

Shields have `block`, `coverage`, `absorb`, `resist`, `hands` and
`passive`/`active` effects.

Layering keeps one item per slot instance and layer. Protection is
therefore per layer, never two items' worth from one layer: that is the
rule against unintended stacking. How layers combine is the combat
system's to decide.

Damage types (`damage_type`) have a name, a category, a color and an
order. Materials may define `resist`, `vulnerable`, `immune` and
`penetration` per type.

Quality and condition scale profile damage and armor protection. Nothing
resolves them.

## Materials, quality, rarity, condition

| Kind | Fields |
|---|---|
| **Material** | `density`, `weight` (multiplier), `hardness`, `flexibility`, `durability` (multiplier), `value` (multiplier), `quality`, `rarity`, `environment`, `damage`, `crafting`, `item` (the prototype representing the raw material, for salvage), `tags`, `props` |
| **Quality** (workmanship) | `rank`, `durability`, `value`, `power` (property multiplier), `capacity` (enhancement and socket capacity), `difficulty`, `adjective`, `weight` (generation), `color` |
| **Rarity** (availability) | `rank`, `value`, `weight` (generation probability), `color`, `capacity`, `power` (default 1), `unique` |
| **Condition** | the state with the smallest `below` (percent of maximum durability) that is at or above the item's percentage; `factor` scales its modifiers and properties, `functional: false` disables it, `value` scales its worth |

Several materials combine by their composition weights (else equally).

How materials affect an item is a calculation policy, the
`material_effects` map: `{"weight": "weight", "durability": "durability",
"value": "value"}`. A game may add `"protection": "hardness"` or remove
entries. Universes without materials simply define none.

Rarity has a `power` of 1 by default: a legendary item is worth more, not
stronger, unless a game configures otherwise.

## Requirements

Requirements are data, not code. They apply to equipping, using, recipes,
enhancements and set bonuses:

```json
{"stat": "strength", "min": 20, "of": "natural"}    {"rank": "speed", "min": "Adept"}
{"resource": "energy", "max_at_least": 50}            {"flag": "veteran"}   {"prop": {"title": "knight"}}
{"faction": "guild", "min": 100}                      {"quest": "dragon", "state": "completed"}
{"permission": "build"}  {"terrain": "forest"}  {"indoors": true}  {"room_flag": "forge"}  {"time": "8-18"}
{"condition": "blessed"}  {"all": [...]}  {"any": [...]}  {"not": {...}}
```

Since 1.0.0 also `{"skill": "swordsmanship", "min": 300}` or `{"skill": {"archery": "Adept"}}` (a skill's value or rank), `{"knows": "quick_slash"}` (a technique learned) and `{"wielding": "sword"}` (worn, working equipment of that weapon class, category or tag; for techniques and trainers, not for an item's own requirements). See [SKILLS.md](SKILLS.md).

Any other key is an extension point. A pack's
`requirement_type(:race) { |entity, value, spec, api| ... }` decides it,
returning true, false or a reason. That is where races, classes, traits,
skills, levels and transformations will plug in. With no handler the
requirement is not met, and says so.

Requirements are checked on the server: when equipping, on every refresh,
and when the actor's statistics change (only for actors whose equipment
has requirements).

## Modifiers and effects

Item, set and encumbrance modifiers use the RPG library: statistics, and
resource capacity, regeneration and decay.

```json
{"stat": "strength", "op": "add", "value": 5}
{"stat": "speed", "op": "percent", "value": -10}
{"stat": "reflexes", "op": "mult", "value": 1.1}
{"stat": "perception", "op": "override", "value": 50}
{"resource": "health", "target": "max", "op": "add", "value": 50}
{"resource": "stamina", "target": "regen", "op": "mult", "value": 2}
{"stat": "perception", "op": "add", "value": 5, "when": {"room_flag": "holy"}}
```

- **Quality power and condition scale modifiers.** Additive and percentage
  values are multiplied; a multiplier's difference from 1 is scaled;
  overrides are not scaled.
- **Conditional modifiers** (`when`) are re-checked when the actor moves
  and on every refresh.
- **Stacking** follows the RPG library's policies (`"stacking":
  "highest"`).
- **Every modifier keeps its source**, `item:<item id>` or `set:<set id>`.

Effects:

```json
{"id": "glow", "kind": "passive|temporary|environmental|custom|triggered", "on": "attack|defense|damage|healing|resource|use|equip|unequip", ...}
```

They are kept and exposed (`effects_for(actor, trigger)`); the future
systems resolve them. Packs react to `:item_equipped`, `:item_unequipped`
and `:set_bonus_changed`.

## Item sets

```ruby
item_set :shadowstalker do
  mode :cumulative                       # or :replace (only the highest threshold)
  duplicates :unique                     # or :count (each worn copy counts)
  min_quality :fine; min_condition 25    # pieces below do not count
  exclusive %w[sunwarden]                # mixed-set restriction: the set with more pieces wins
  stacking :highest                      # set bonuses as "highest" modifiers
  requires { "faction" => "night", "min" => 1 }
  piece "gear:shadow_hood", slot: :head  # a specific slot
  piece %w[gear:shadow_gloves gear:shadow_wraps], name: "Hands"   # alternatives for one piece
  piece tags: %w[shadowsteel], name: "Blade"                       # any item with a tag
  bonus 2, mods: [{ stat: :perception, op: :add, value: 10 }]
  bonus 6, unlocks: %w[shadow_step], effects: [{ id: "shadow_step", kind: "custom" }]
end
```

How pieces count:

- Each piece counts once. One worn item satisfies one piece, so the same
  piece worn twice counts once, unless `duplicates :count`.
- Broken and inactive items, items below `min_quality` or `min_condition`,
  and items in the wrong slot do not count.
- Items may belong to several sets (their prototypes are listed, or the
  item's `sets` field names them), and several sets can be active.

Bonuses:

- Bonuses are recalculated with the rest of the equipment, so repeated
  equipping and removing changes nothing.
- They are modifiers sourced `set:<id>`, with unlocks (future abilities)
  and effects.

Players see sets, pieces, active bonuses and the next threshold with
`sets`.

(1.0.12) A bonus may carry a `description` (shown by `sets` and, up to its
first colon, on the item card). `sets` also shows the set's description
and describes an ascension threshold's effects. `inspect` lists every
bonus of the item's set at its piece count, active ones in colour.

## Inventory, containers, stacks and encumbrance

**Weight.** Carried weight is item weight times quantity, with the
contents of containers reduced by their `reduction`. Worn weight counts
and is shown separately. Volume counts loose items against `carry_volume`
(0: no limit).

**Capacity.** Capacity is the policy's `carry_capacity`, or the actor's
prop. Nothing links it to Strength unless a pack says so:

```ruby
carry_capacity_rule { |entity, capacity, api| capacity + api.rpg.value(entity, :strength).to_f * 5 }
```

**Encumbrance states** (`encumbrance_state`, `above:` a percentage of
capacity) have:

- modifiers (source `encumbrance`);
- a movement cost multiplier (`move_cost`, applied to stamina costs of
  moving);
- travel time (`move_time` multiplies the time an exit and its terrain
  take; `move_delay` adds seconds to every move);
- restrictions (`move`: no moving);
- a message.

The default pack has light (50%), moderate (75%), heavy (100%, travel
takes 1.5 times as long) and overburdened (150%, no moving).

**Containers** limit volume, weight, number of items and accepted
categories. Placing a container inside itself, directly or not, is
refused. Items cannot be in two places.

**Custom names** *(1.0.0)*. An item's own name (`"name"` in its gear
data: a crafted item's generated name, or one a game gives it, such as
"the Ring of Hollow Stars") is its name everywhere: messages ("You wear
the Ring of Hollow Stars"), lists, `inspect` and the client's panels.
Players still find it by its keywords (`wear ring`). It is saved under its
base name, so removing the custom name gives the original back.

**Stacks** join automatically when identical stackable items come together
(same prototype and same state apart from quantity), up to the stack limit.
`split <item> <n>` splits them, and `get`, `drop`, `put` and `give` take a
number first: `drop 5 ingot`, `give 2 arrows to Pim` (the units are
split off and moved; if the move is refused they join their stack again).
Crafting and salvage take and give units. *(1.0.0)* A system that marks
whose an item is adds those properties' names to `gear.stack_apart`, and
items whose marks differ never join. Property ownership adds the marks for
who left an item in a property and whom it is held for
([PROPERTY.md](PROPERTY.md#real-estate)). With nothing registered, stacks
join as before.

## Ownership and restrictions

| Rule | Effect |
|---|---|
| `bind {"mode": "character" \| "account" \| "faction" \| "quest", "on": "acquire" \| "equip" \| "craft"}` | bound at that moment; a bound item cannot go to another actor |
| `no_trade` | cannot be given away |
| `no_drop` | cannot be put down |
| `no_destroy` | cannot be salvaged, sold or destroyed by enhancement failure |
| `unique: "owner"` | one per owner |
| `unique: "world"` | one in the world at any time, wherever it is |

The rules hold for giving, dropping, putting, getting, merchants, crafting
and equipment alike, through the transfer guard.

Selling bound items to merchants follows the policy `sell_bound` (default
yes).

**World-unique items** are tracked in a registry of every instance that
exists anywhere: in the world, in the save files of players who are not
in the game, and embedded in other items as components or socketed
attachments.

- Every item is made through `World#spawn`, whose spawn guard asks the
  registry. Resets, world events, quests, dialogue, shops (checked before
  any money changes hands), crafting, loot, scripts, the Studio and staff
  therefore all obey it. Loot skips an entry that cannot be made; a quest
  reward says it is already claimed.
- An instance is claimed when it is made and released when it is
  destroyed (also inside a destroyed container or host item). Socketing,
  assembling and detaching keep the claim with the item.
- The registry is its own file, `gear/unique.json`, written in the same
  tick as the change. It is therefore durable before the item: a crash
  can leave a claim for an item that was lost, never two items.
  `gear unique <proto> release` frees a lost one.
- The first time a prototype is world-unique (a new pack, a prototype
  just changed), one pass over the world and every player's save file
  finds its existing instances.

Staff can recover items. A move with reason `:admin`, `gear <who> bind`,
`unbind`, and the Studio inspector are all audited.

## Crafting

**Disciplines** (`craft_discipline`) are names and groupings, with
stations and tool tags. They are independent of the future skill system:
`craft_score_rule` is where proficiency will add to a score.

**Recipes** have:

- `discipline`;
- `inputs` (by `item`, `tag`, `material` or `category`, with `qty`,
  `min_quality`, `consume: false` for catalysts, `part:` for components)
  and `substitutions`;
- `tools` (tags), `station` (a station type);
- `environment` and `requires` (conditions);
- `costs` (resources: reserved at the start, spent at the end) and `money`;
- `duration`;
- `outputs` and `byproducts` (`chance`, `qty`, `quality`);
- `outcomes`, `complexity`, `quality`, `deterministic`;
- `discovery` (`known` or `learn`) and `unlock` (a condition that teaches
  it);
- `assemble` and `name_template` (components);
- `repair` (categories it repairs).

**Knowledge.** Recipes are known, learned (`gear.learn`, the Studio, staff),
discovered (`unlock` conditions), or studied from recipe items (`teaches`;
`recipes learn <item>`, which uses the item up). Merchants sell recipe
items like anything else.

**Stations** are:

- items with `gear.station {"type", "quality", "capacity", "access",
  "owner", "fuel"}`;
- or rooms with the prop `station`.

Access is `public`, `owner`, `faction:<id>` or `private`. Portable stations
(type `portable: true`) work from the inventory. A station's capacity
limits concurrent jobs. A station type may restrict recipes and
environments.

**Tools** are items with `gear.tool {"tags", "quality", "bonus", "wear"}`.
The best one carried is used and worn down.

### Execution

Starting a recipe:

1. checks everything (knowledge, conditions, station and access, tools,
   inputs with substitutions, resources, money, the concurrent job limit);
2. publishes `:before_craft` (a pack may refuse);
3. reserves everything at once: materials (split from stacks and marked
   with the job), resources (RPG reservations), money (taken; refunded on
   cancel).

A job with a duration is a scheduler task. One without completes at once.

Completion, in one step and at most once (the job ends first, then):

- materials are consumed as the outcome says;
- tools wear;
- resources are committed (or released for an outcome that consumes
  nothing);
- outputs, byproducts and components are made: crafted items record who
  made them, the recipe, the outcome and the inputs, and may bind on craft;
- `:item_crafted` is published.

**Cancelling** returns materials (stacks join again), resources and money.

**Interruption** follows the policy `interrupt`:

| When | Default | Options |
|---|---|---|
| the crafter moves away from a station that is not carried | `cancel` | `cancel`, `pause` (resumed on returning), `continue` |
| logging out | `pause` | `cancel`, `pause` (resumed at login in the same room), `continue` (time keeps counting; the job completes at login if due) |
| the station is lost | `cancel` | `cancel`, `pause`, `continue` |

### Outcomes

The score is:

    base + material_quality × average input quality rank + tool_quality × best tool rank
         + station_quality × station rank + complexity × recipe complexity + random × [0,1)

with `craft_score_rule` hooks after (future skills, statistics). The tier
is the highest of the policy's `outcomes` thresholds reached: failure,
partial, standard, high, exceptional.

Each tier has defaults that a recipe's `outcomes` may change:

| Tier | Materials consumed | Quantity | Quality |
|---|---|---|---|
| failure | 50% | nothing made | — |
| partial | all | half | −1 |
| standard | all | full | 0 |
| high | all | full | +1 |
| exceptional | all | full | +2 |

A recipe may also set its own `byproducts`, `outputs` and `message` per
tier.

The output quality starts from the recipe's (or output's) quality, else
the inputs' average.

Each job has a seed, so the same seed gives the same result. A recipe with
`deterministic` (or a policy random weight of 0) always scores the same.
There is no Luck statistic.

**NPC crafting.** `gear.npc_craft(npc, recipe)` (from an occupation's
`work` hook) uses the NPC's real inventory, and its shop's stock of
materials if it keeps a shop. Its products join that shop's limited stock
(up to `max_stock`); the rest stays with it. Abstract production (outputs
without inputs) is possible only when the policy `abstract_production` and
the recipe's `abstract` tag both allow it.

## Components

A recipe with `assemble` and inputs with `part:` builds an item from
components:

- The components are kept whole inside it (`comp`).
- Each component contributes its weight, value and modifiers (labelled
  with the part).
- The item gets their materials, and `name_template` (`"{blade.material}
  sword"`, `{name}`, `{quality}`) names it.
- The construction is in its history.

`replace_component` swaps a part for another of the same component type
(the old one comes back). Salvage recovers the components.

Component modifiers count against the item's capacity like the rest, so
components cannot stack without limit.

## Enhancements, sockets and attachments

Since 0.23.0 an enhancement is also an **advancement track**: optional tiers and schemas, formulas, progression resources, equipment attribute scaling, services, transfer and lifecycle rules, and equipment resonance. Everything below still holds. See [ADVANCEMENT.md](ADVANCEMENT.md).

**Enhancements** (`enhancement`) — sharpening, reinforcement, refinement,
tempering, enchanting, infusion, engraving, material upgrades, reforging —
have:

- `applies` (categories), `requires`;
- `materials`, `costs`, `money`;
- `duration` (a timed job), `station`, `tools`;
- `max_level`, and `levels` (modifiers per level, cumulative);
- `chance`, `chance_step` (per level, seeded);
- `on_failure` (`none`, `materials`, `durability`, `level_down`, `destroy`;
  never destroys `no_destroy` items), `durability_loss`;
- `reversible`;
- `rarity` (only if set does it change the item's rarity);
- `uses_capacity` (default yes: enhancement levels and sockets share the
  item's capacity, from its quality, rarity and prototype).

The policy `enhancement: false` disables enhancing altogether.

**Sockets** are an item's `sockets {"gem": 2, "rune": 1}`. Attachments are
items with `attachment {"type", "mods"}`; their types (`attachment_type`)
set what they fit and their removal policy (`keep`, `destroy`, or
`chance` with `keep_chance`).

An attachment that is socketed leaves the world and lives inside the item;
detaching makes a new item from it, or destroys it. It is never in two
places, so it cannot be duplicated by inserting and removing.

## Durability, repair, salvage

`gear.degrade(item, amount, permanent:)` wears an item down; the future
combat system uses it. At zero, the item's (or category's, or the
policy's) `broken` setting applies:

- `disable` (the default): it gives nothing and counts for no set;
- `partial`: it works at `broken_factor`;
- `destroy`: it is gone.

Conditions in between scale what it gives.

**Repair:**

- with a repair recipe (`repair: [categories]`: its materials and tools,
  at its station);
- or at a merchant whose shop record has `repairs` (price: missing share ×
  value × `repair_price` × 10 × `repair_markup`).

Each repair may lower the maximum permanently (`repair_max_loss`).
Restoring maximum durability is an override of the `dloss` state (staff
and enchantments).

**Salvage** returns, in order of preference:

1. the item's `salvage` list;
2. otherwise what it was crafted from;
3. otherwise its materials' raw-material items by weight.

The amounts are times quantity, condition and `salvage_ratio` (capped below
1 unless `allow_salvage_profit`: crafting and salvaging cannot loop into a
profit). Components and attachments come back whole.

Salvage is one step: the item is destroyed and the results made together.

## Loot and item generation

Loot tables (`loot_table`) have:

- `rolls`, `entries` (weighted: `item`, nested `table`, `set` (a random
  piece) or `nothing`; with `qty`, `chance`, `when` conditions, `unique`,
  `materials`, `quality`, `rarity`) and `guaranteed`;
- `rarity` distributions (weights times the levels' own weights);
- a `quality` range;
- `affixes` (random modifiers from `item_affix` definitions, by category
  and minimum rarity).

Generation plans first (`roll_loot`), which is seeded and touches nothing,
then makes the items (`spawn_loot`, `generate_loot`). Previews and
simulations only plan. World-unique items are generated only once.

Integration:

- NPC prototypes have `loot` (`gear.loot_for(npc)` plans it for the future
  combat rewards; nothing kills or rewards here);
- scripts, quests and world events call `api.gear.generate_loot(table,
  into:)`;
- staff and the Studio generate into inventories.

## Economy

- **Selling:** merchants pay for equipment by its appraised worth
  (materials, quality, rarity, condition, enhancements, attachments),
  through the existing markdown, supply and standing factors. Worn or
  reserved items are not sold; bound ones follow `sell_bound`.
- **Merchant stock:** shops sell equipment prototypes like any other.
  Limited stock, restocking and dynamic prices are unchanged.
- **Appraisal:** `appraise` gives an estimate (±20%), or the exact worth
  where the shop record has `appraises`.
- **Repair services:** `repairs` and `repair_markup`.
- **Crafting services:** `crafts` (recipe ids) and `craft_fee`. Crafting
  there costs the fee, refunded if the craft cannot start.
- **Production:** NPCs craft from real goods (their inventory or their
  shop's stock), and the results join stock.

Currency is never created: prices and fees move money between existing
balances, and refunds return what was taken.

## Content-pack DSL

Every kind has a declaring method plus `configure_<kind>` and
`remove_<kind>`:

`item_category`, `equip_slot`, `body_layout`, `damage_type`, `material`,
`quality_level`, `rarity_level`, `condition_state`, `encumbrance_state`,
`weapon_class`, `item_set`, `craft_discipline`, `recipe`, `station_type`,
`enhancement`, `attachment_type`, `component_type`, `item_affix`,
`loot_table`, and `gear_policy(**fields)`.

Block helpers:

- `slot :finger, 2`;
- `profile :thrust, ...`;
- `piece ...`, `bonus n, ...`;
- `input ...`, `output ...`, `byproduct ...`, `outcome :high, ...`,
  `substitute key, {...}`;
- `entry ...`, `guaranteed ...`;
- `level mods: [...]`, `material_input ...`;
- `resist :fire, resist: 0.2`;
- `mod ...`.

```ruby
equip_slot :tentacle, name: "Tentacle", part: :tentacles, hand: true
body_layout :kraken do
  slot :head
  slot :tentacle, 8
end
material :voidglass, weight: 0.3, hardness: 9, durability: 0.5, value: 80, damage: { psychic: { resist: 0.4 } }
weapon_class :plasma_rifle, category: :weapon, hands: 2, damage: %w[energy] do
  profile :burst, noun: "plasma bolt", damage: [8, 14], types: %w[energy], range: [2, 80], interval: 0.5, capacity: 30, reload: 2,
                  ammo: { type: "cell", per_shot: 1 }
end
recipe :voidglass_dagger do
  discipline :artificing; station :enchanting_table; duration 120; complexity 40
  input material: :voidglass, qty: 2
  input tag: :grip, part: :grip
  output item: "relics:voidglass_dagger"
  outcome :exceptional, quality: 3, byproducts: [{ item: "relics:void_shard" }]
end
gear_policy carry_capacity: 200, dual_wield: false, interrupt: { move: "pause" }
requirement_type(:race) { |entity, race, _spec, api| entity["race"] == race || "being #{race}" }
carry_capacity_rule { |e, cap, api| cap + api.rpg.value(e, :strength).to_f * 4 }
item_property_rule { |view, item, api| view }     # adjust any computed item view
craft_score_rule { |actor, recipe, score, api| score }
gear_condition(:moonlit) { |entity, api| api.time(entity.room)&.phase == "night" }
on_equip { |e| ... }; on_unequip { |e| ... }; on_set_change { |e| ... }; on_crafted { |e| ... }
```

Packs are validated when they load. An invalid definition refuses the
whole pack, with every problem listed. Builders' records go through the
same checks when the geography draft is validated, and a broken one blocks
publishing.

## Ruby API and events

`api.gear` (content packs) and `engine.gear`:

```ruby
g.view(item)                               # Gear::View: everything an item is (cached)
g.equip(actor, item, at: "finger.2"); g.unequip(actor, item); g.worn_items(actor); g.usable?(actor, item)
g.active_sets(actor); g.unlocks(actor); g.effects_for(actor, :attack)   # data for later systems
g.encumbrance(actor); g.carry_capacity(actor); g.split_stack(item, 3)
g.craft(actor, :steel_sword, seed: 42); g.plan(actor, recipe); g.cancel_job(actor, id); g.jobs_of(actor)
g.learn(actor, :steel_sword); g.study(actor, recipe_item); g.outcome_odds(actor, recipe)
g.npc_craft(npc, :steel_ingot)
g.degrade(item, 5); g.repair(actor, item, shop: shop); g.repair_quote(item)
g.enhance(actor, item, :sharpen); g.revert_enhancement(actor, item, :sharpen)
g.attach(actor, sword, ruby); g.detach(actor, sword, "ruby"); g.replace_component(actor, item, "blade", new_blade)
g.salvage(actor, item); g.salvage_yield(item)
g.roll_loot(:bandit, seed: 1); g.generate_loot(:bandit, into: chest); g.loot_for(npc); g.loot_odds(:bandit)
g.appraise(item); g.rebind(item, mode: "character", to: "Aria", by: "admin")
```

Events:

| Event | Notes |
|---|---|
| `:before_equip`, `:before_unequip` | cancellable |
| `:item_equipped`, `:item_unequipped` | `reason`: removed, moved, destroyed, requirements |
| `:set_bonus_changed` | gained and lost thresholds |
| `:before_craft` | cancellable |
| `:item_crafted`, `:craft_cancelled` | |
| `:recipe_learned` | |
| `:item_enhanced`, `:item_attached`, `:item_detached` | |
| `:item_broken`, `:item_repaired`, `:item_salvaged` | |

Lifecycle hooks for the future systems are already in place:

- **combat:** `degrade`, `effects_for`, weapon profiles, armor, resistances
  and `loot_for`;
- **races, classes, traits, skills and levels:** `requirement_type` and
  `craft_score_rule`;
- **transformations:** layouts, `extra_slots`, `disabled_slots` and
  `refresh`;
- **abilities:** set unlocks.

## Players' commands

| Command | Does |
|---|---|
| `inventory` (`i`) | what is carried (worn items listed by `equipment`), with stacks, weight, capacity and encumbrance |
| `equipment` (`eq`) `[all]` | worn items slot by slot (inactive ones say why), load, active sets |
| `wear`/`wield`/`hold <item> [on <slot>]`, `remove <item\|all>` | |
| `inspect <item>` | category, quality, rarity, materials, weight, condition, slots, weapon profiles, armor, modifiers, effects, sockets, components, enhancements, sets, requirements (met or not), binding, maker |
| `compare <item> [with <item>]` | against what is worn in its place: weight, value, durability, quality, rarity, damage per profile, protection, modifiers, sets, with differences |
| `sets [set]` | pieces worn, active and next bonuses |
| `craft <recipe> [xN]`, `craft cancel [job]`, `crafting` | progress bars, paused jobs |
| `recipes [recipe\|learn <item>]` | what can be made here and now; details and what is missing |
| `repair <item>` | with materials, or at a merchant who repairs |
| `salvage`, `enhance <item> <enh>` / `enhance <item> remove <enh>`, `socket <gem> in <item>`, `detach <gem> from <item>` | |
| `appraise`, `split <item> <n>` | |

`get`, `drop`, `put` and `give` accept a number for part of a stack
(`drop 5 ingot`). `drop`, `put` and `give` work on what is carried, not
worn ("You must remove X first"). Every refusal from the rules comes back as a readable
message.

## Staff

`gear <who|item> [...]`. Builders: NPCs in their areas. Admins: players.
Every change is audited (`GEAR ... by <who>`):

| Command | Does |
|---|---|
| `gear <who>` | overview |
| `give <proto> [n]` | make an item for them |
| `unequip <item>` | take something off them |
| `durability <item> <n>`, `repair <item>` | |
| `bind <item> <mode> <id>`, `unbind <item>` | |
| `learn <recipe>`, `forget <recipe>` | |
| `cancel <job>` | cancel a crafting job (materials returned) |
| `loot <table> [seed]` | generate loot into their inventory |
| `gear <item>` | the item with its id, value and history |
| `gear unique [proto [release]]` | world-unique items and their claims; release a lost one (admins) |

**Players who are not in the game** (admins): `gear <name>` shows their
saved items (worn slots, condition, binding, reservations), jobs and
recipes. `give`, `take`, `unequip`, `durability`, `repair`, `bind`,
`unbind`, `learn` and `forget` change their save file through the same
safe path as offline statistics (docs/RESOURCES.md): the character is
locked against logging in while the change is made, and the file is
written only if it did not change meanwhile, in one transaction, audited
as `OFFLINE <name> changed by <who>` plus the `GEAR` line. Equipment
bonuses are derived again at login. Crafting jobs are not cancelled
offline: they carry on (or pause) by their interruption policy and can be
cancelled once the player is back.

## World Building Studio

The **Equipment** tab:

- **Definitions:** every kind, with origin, summary and editor; the policy.
  These are global records in the geography draft, validated, published,
  revised and rolled back with it (admins edit). Item prototypes' `gear`,
  and NPC prototypes' `layout`, `loot` and `equip`, are prototype fields
  (area drafts, the form editor).
- **Item preview:** an item as the game computes it from a prototype with
  a chosen material, quality, rarity and durability, against the
  prototype as it is. Draft definitions can be used.
- **Sets:** pieces and the bonuses at every piece count.
- **Crafting:** requirements (for a chosen entity: what is missing, which
  station, which tools) and outcome odds from seeded rolls.
- **Enhancements:** chance and total modifiers per level.
- **Loot:** probabilities of each item, average quantities, rarity
  counts, from seeded rolls.
- **Live inspector:** an NPC's or online player's slots, items (state,
  condition, value), sets, equipment modifiers and crafting jobs.

  Changes are:

  - give, destroy, equip, unequip;
  - durability, repair;
  - bind, unbind;
  - learn, forget;
  - cancel a job, generate loot.

  They are all checked before any is applied, and audited. Builders may
  inspect NPCs in their areas; players need admins.

Endpoints: `GET /api/gear/defs`, `POST /api/gear/preview/{item,set,recipe,loot,enhancement}`,
`GET|POST /api/gear/entity` (85 routes in all).

## GMCP, MSDP, web client

- **GMCP**, to the player's own client: `Char.Equipment` (slots, items,
  active, sets, unlocks), `Char.Inventory` (loose items with quantity,
  weight, category, condition, reservation; encumbrance) and
  `Char.Crafting` (jobs, progress, paused).
  - (1.0.0) Items are named in `Char.Equipment` and `Char.Inventory` as
    everywhere else (custom names: see
    [Inventory, containers, stacks and encumbrance](#inventory-containers-stacks-and-encumbrance)).
  - (1.0.0) `Char.Equipment` also carries `ranks` when the game has
    equipment ranks: `{track: {name, measures, score, rank, rank_name,
    next, next_name, next_at, weapons: [{item, name, score, rank,
    rank_name}]}}` ([ADVANCEMENT.md](ADVANCEMENT.md#equipment-ranks)).
  - (1.0.0) each worn item of `Char.Equipment` carries `ascension`
    (`tier`, `name`, `track`, `specializations`, `capacity`, `used`)
    once it has ascended, and each set its ascended `pieces`, `points`
    and `thresholds` ([ASCENSION.md](ASCENSION.md#presentation-and-gmcp)).
  - They are sent at login and after a copyover, then only when changed,
    coalesced every `gear.protocol_interval`.
  - Progress is refreshed only for players with running jobs.
- **MSDP:** `CARRY_WEIGHT`, `CARRY_CAPACITY`, `ENCUMBRANCE`, `EQUIPMENT`,
  `CRAFTING`.
- **Web client:** a line under the resource bars with what is worn, active
  sets, load and crafting progress.

## Persistence and integrity

Items keep their `gear` state, and actors their `crafting` data (jobs,
known recipes, the last completed job ids). Everything is written by the
existing transactional store: journal, atomic files, fallback storage,
snapshots, backups. **Schema 6** (the migration from 5 rewrites nothing:
items without gear behave as before; the bump stops older engines from
loading and dropping the new fields).

How duplication and loss are prevented:

| Risk | Prevented by |
|---|---|
| **Items in two places** | an item is one object with one location; socketed attachments and components are embedded and leave the world; splitting creates a new id and shrinks the old stack in the same step |
| **Crafting** | a job, the items it reserves and, when it completes, its results are all on the crafter (their file, or the NPC's area fragment), so they are written in one save; completion ends the job first, records its id in `done`, and refuses to run twice; a crash loses at most the last moments, never doubles materials or results |
| **Reservations** | reserved items cannot move, be worn, sold, salvaged, enhanced or used twice; resources are RPG reservations; money is taken and refunded exactly once. If the system moves one anyway (a crafter's belongings going into their corpse, staff), its job is cancelled and its other materials released, so nothing stays reserved for a job nobody has (0.15.2) |
| **Pending combat wear** | wear below the batching threshold is held in memory, and put into the items before every full save (shutdown, copyover, `saveall`) (0.15.2) |
| **Bonuses** | derived, never accumulated (see Architecture); not saved: after a restart or copyover they are re-derived (players at login; NPCs in budgeted background slices after boot, or at once when anything reads their statistics, resources or equipment first) |
| **Item creation** | only prototypes (recipes, loot tables, shops, staff with audit) create items; World#spawn refuses a second world-unique item (the registry above) |
| **Currency** | never created (see Economy) |

Restarts and copyover:

- Jobs resume: their timers are rescheduled, and jobs that came due while
  the server was down complete once.
- After a copyover, characters are refreshed and their jobs carry on (the
  `:character_restored` event).

## Performance (measured)

Measured with `bench/gear.rb` (and `bench/stats.rb` for the comparison
with 0.12.0) on the benchmark machine: 2 vCPUs (Intel Xeon 2.3 GHz), 7 GB
RAM, Ruby 3.3.6, YJIT off. That is the same CPU count as the target
server (dedicated AMD, 2 vCPUs, 12 GB RAM, 30 GB disk); memory there is
ample for every configuration below, and the 52 MB of data plus backups
are far from the disk's size. Results are in `bench/results/` (`gear-0.13*.json`,
`stats-0.13.json`, `stats-ab-*.json`). Everything below was measured;
nothing is estimated.

The benchmark machine's speed varied between sessions by up to a factor
of two (the same build booted in 3.7 s one day and 1.8 s the next), so
every comparison below is between runs made one after the other in the
same session.

**The world:** 25,700 rooms, 10,000 NPCs, 1,000 connected players, 1,000
item prototypes (a seed area), 500 recipes, 100 sets, 99,000 items made
(101,613 in the world), 50,000 of them worn, 123,357 equipment modifiers,
59,356 active set bonuses, 1,000 concurrent crafting jobs.

Operations (1,000 samples each, 200 for crafting completion, cancel and
loot; µs):

| Operation | p50 | p99 |
|---|---|---|
| item view, cached or shared | 1.0 (mean) | |
| item view of a fresh item (shared, after a definitions change) | 2 | 64 |
| item view rebuilt for an item with its own state | 43 | 79 |
| equip (requirements, slots, refresh, sets, events) | 324 | 1,307 |
| unequip | 330 | 1,294 |
| full refresh, 10 worn items | 212 | 993 |
| set recalculation | 80 | 202 |
| item transfer (guard, weight, stacks) | 56 | 242 |
| encumbrance, uncached | 53 | 91 |
| wearing down a worn item | 54 | 361 |
| loot generation | 9 | 32 |
| crafting start (checks, reservations) | 324 | 1,327 |
| crafting completion | 754 | 1,670 |
| crafting cancel | 505 | 1,760 |

(The rebuilt-view row is from the first build, where every view was the
item's own.)

**Building the world:** 99,000 items made and half of them worn in 21.2 s
(214 µs per item including wearing), +226 MB RSS. The first build took
30.1 s and +515 MB in the same session.

**Steady state:** 60 s; per second, 99 swaps, 149 transfers, 99 wears and
50 loot generations; 200 crafts completed; 800 jobs running.

| Same session | First build | Now | Now, service GC settings | Now, roomy GC settings | No equipment pack |
|---|---|---|---|---|---|
| process CPU | 36.0% | 33.5% | 33.7% | 32.1% | 17.9% |
| loop p50 | 0.19 ms | 0.17 ms | 0.20 ms | 0.17 ms | 0.18 ms |
| loop p99 | 50.1 ms | 50.6 ms | 27.5 ms | **24.9 ms** | 2.7 ms |
| loop max | 504 ms | 255 ms | 283 ms | **102 ms** | 27 ms |
| GC time (runs, major) | 3,913 ms (14, 4) | 3,571 ms (30, 5) | 2,705 ms (13, 3) | 1,908 ms (6, 2) | 1,310 ms (26, 4) |
| live heap objects | 6.86 M | 4.53 M | 4.98 M | 5.81 M | 1.84 M |
| RSS | 837 MB | 547 MB | 611 MB | 813 MB | 258 MB |

The GC settings in the last columns:

- **Service settings** are the two lines `contrib/yamimud.service` already
  had: `RUBY_GC_HEAP_FREE_SLOTS_MIN_RATIO=0.40` and
  `RUBY_GC_HEAP_FREE_SLOTS_GOAL_RATIO=0.65`.
- **Roomy settings** add `RUBY_GC_HEAP_0_INIT_SLOTS=2000000`,
  `RUBY_GC_MALLOC_LIMIT=67108864`, `RUBY_GC_MALLOC_LIMIT_MAX=268435456`
  and `RUBY_GC_OLDMALLOC_LIMIT=268435456`. They are now in the service
  file, with a note to remove them on servers with little memory.

What the numbers say:

- **Shared views** removed a third of the live objects. They cut memory by
  290 MB and halved the worst pause. They did not move the p99, because
  the p99 comes from the number of collections.
- **The roomy GC settings** remove most collections. With them, the loop's
  p99 is 25 ms and its worst pause 102 ms, at 813 MB.
- **The remaining gap** to the world without equipment (p99 2.7 ms) is
  this workload's allocation rate: several hundred equipment operations
  a second on 100,000 items, far more than 1,000 players generate.

**Persistence:**

| | First build | Now | No equipment pack |
|---|---|---|---|
| full serialisation | 2,068 ms | 1,862 ms, 31.5 MB | 449 ms, 8.3 MB |
| full save until durable | 3,098 ms | 2,761 ms | 1,510 ms |
| data on disk | 51.6 MB | 51.6 MB | 29.3 MB |
| restart (boot) | 5,082 ms | 4,283 ms | 1,738 ms |

After the restart, the sample player's equipment is restored with all 9
modifiers and its effective Strength back at 12 (`restored_equipment_ok`
true).

The sample is first read before its background turn. That read derives
its bonuses on demand in 1.75 ms and returns the right value
(`first_read_value_ok` true). Refreshing all 10,000 actors took 5.4 s of
background time in budgeted slices, during which the game ran (9.7 s in
the first build).

The crash, copyover and job-recovery checks are tests, not benchmarks.
`TestGearProcesses` kills the server with SIGKILL during crafting jobs
and checks that nothing is duplicated or lost after the restart. It also
runs a copyover with a job in progress, which then completes once.

**Against 0.12.0.** With the equipment pack not loaded, 0.13.0 costs
nothing measurable. `bench/stats.rb` was run alternately on the 0.12.0
release and on 0.13.0, on the same machine and world:

| Run | CPU | loop p50 / p99 | GC | RSS | modifier apply p50 | resource consume p50 |
|---|---|---|---|---|---|---|
| 0.12.0 (a) | 48.3% | 0.56 / 50.5 ms | 4,045 ms | 396 MB | 66 µs | 31 µs |
| 0.13.0 (a) | 49.6% | 0.59 / 53.9 ms | 4,258 ms | 395 MB | 67 µs | 31 µs |
| 0.12.0 (b) | 53.1% | 0.59 / 61.6 ms | 6,606 ms | 371 MB | 63 µs | 47 µs |
| 0.13.0 (b) | 49.9% | 0.57 / 50.3 ms | 4,211 ms | 395 MB | 69 µs | 32 µs |

The differences between the two versions are within the variation
between runs of the same version. That comparison was made on the first
build. The later changes add one instance-variable check when statistics
are read, and nothing when the equipment pack is not loaded.

**Optimisations made because of these measurements:**

- equipping refreshes once, not twice;
- a recursion guard for statistic changes caused by equipment itself;
- statistic changes re-check requirements only;
- moves of goods re-check encumbrance only;
- wear refreshes only when the condition state changes;
- set membership by tag is precomputed;
- body layouts are cached;
- set piece eligibility is computed once per refresh;
- the boot refresh is budgeted, and on demand when read;
- items without state of their own share their prototype's view.

## Tests

Full suite (`rake test`, `RUBYOPT=-W2`): **405 runs, 5,227 assertions, 0
failures, 0 errors, 0 skips, no warnings**, on the default reactor and on
the `IO.select` fallback (`YAMIMUD_TEST_SELECTOR=select`). 0.12.0 had
362 runs and 4,894 assertions; all of them still pass.

New in 0.13.0:

| File | Tests | Covers |
|---|---|---|
| `test/unit/test_gear.rb` | 33 | definitions as content, dormancy, pack and record validation, prototype independence, materials, quality, rarity and condition, modifiers without duplicates or leftovers, multiple slots, two-handed weapons, dual wielding, layouts, layering, coverage and exclusions, requirements and their policies, resource and conditional modifiers, sets (thresholds, broken pieces, replace mode, minimum quality, exclusive sets, exact bonuses), encumbrance (with travel time), Strength and capacity, containers, stacks and nesting, binding, immediate and timed crafting, seeded and deterministic outcomes, cancelling, interruption, knowledge and stations, components and salvage, salvage without profit, enhancements, sockets and durability, repair, loot tables, NPCs spawned wearing equipment and shop value, persistence of items and jobs, NPC bonuses on first read after a restart, world-unique items (resets, the registry file, a scan of offline players' saves, release), items without gear, schema migration |
| `test/integration/test_gear.rb` | 8 | over real connections: wearing, inspecting, comparing and sets; crafting commands and cancel; salvage, enhance, socket, detach and appraise; selling, repairs and staff commands; partial stacks with `get`/`drop`/`give`, staff changes to a player who is not in the game (applied at their next login), `gear unique`; NPC production into shop stock; change-only GMCP; the Studio's Equipment endpoints |
| `test/integration/test_rpg_processes.rb` (`TestGearProcesses`) | 2 | the real launcher: SIGKILL during a crafting job (equipment, bonuses and the job restored; materials used once); copyover during a crafting job (it completes once afterwards) |

Two existing tests were changed:

- migration expectations, for schema 6;
- `test_environment_weather_conditions_and_world_events`, which failed
  once on the select reactor because the randomly chosen starting weather
  was already a storm. It now sets clear weather first.

## Limitations

Fixed after the first 0.13.0 build:

| Was | Now |
|---|---|
| Garbage-collection pauses with 100,000 equipment items (same session: loop p99 50 ms, worst 504 ms, 837 MB). The 162 ms p99 first reported was measured on a day the benchmark machine ran about half as fast. | items without state of their own share their prototype's view (worst 255 ms, 547 MB), and the service file's GC settings bring the p99 to 25 ms and the worst pause to 102 ms (813 MB); see Performance |
| NPCs' equipment bonuses missing until their background turn after boot | an NPC still waiting is refreshed the moment its statistics, resources or equipment are read (`rpg.before_read`); the background slices only finish the rest |
| World-unique items counted in the loaded world only | a persistent registry covering offline players' saves and embedded items, enforced by World#spawn |
| No equipment editing for offline players | `gear <name> ...` on save files, locked and compare-and-swap, like offline statistics |
| Commands moved whole stacks | `get`/`drop`/`put`/`give <n> <item>` |
| Encumbrance only made moving cost more stamina | also `move_time` and `move_delay` for travel time |

What remains, by design or by the milestone's scope:

- **Combat data.** Weapon profiles, armor protection, resistances, effects
  with triggers and loot tables are stored and exposed, not used. The
  milestone excludes combat.
- **Abstract NPC production.** It is off by default and allowed only per
  recipe tag, so NPC goods come from real materials unless a game opts in.
- **Offline crafting jobs.** Staff cancel them after the player logs in
  (see Staff).
- **Lost unique items.** A crash between claiming a world-unique item and
  saving it leaves a claim for an item that no longer exists, by design
  (never two). Staff release it with `gear unique <proto> release`.
- **Garbage collection under heavy equipment traffic.** With 100,000
  items and several hundred equipment operations a second, the loop's p99
  is 25 ms with the shipped GC settings, against 2.7 ms without the
  equipment pack. Ruby's collector sets that floor; reducing it further
  would mean allocating less per operation.
