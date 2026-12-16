# Equipment Advancement (0.23.0)

Equipment advancement lets items grow: refinement, ascension, tempering, reinforcement, enchantment, mechanical augmentation, or anything a game names. It also gives equipment resources to spend on that growth, and a resonance bonus for advanced equipment worn together. Every rule is content (definitions in content packs, refined by builders in the Studio); the engine names no tier, material, currency, resource or limit.

It **extends the 0.13 enhancements** rather than adding a second system:

- An `enhancement` definition *is* an advancement track. The 0.13 fields keep their meaning, and every new field is optional.
- An item's levels live where they always did, in its own state (`"enh"`).
- `enhance` is still the command, and `g.enhance` the API.
- Statistic bonuses still flow through the equipment modifiers (sources `item:` and, new, `resonance:`), derived and never saved.

Contents:

- [Concepts](#concepts)
- [Tracks](#tracks)
- [Tiers and schemas](#tiers-and-schemas)
- [Formulas](#formulas)
- [Equipment attribute scaling](#equipment-attribute-scaling)
- [Progression resources](#progression-resources)
- [Services](#services)
- [Transfer](#transfer)
- [Resonance](#resonance)
- [Equipment ranks](#equipment-ranks) (1.0.0)
- [Vehicles, mechs and mounts](#vehicles-mechs-and-mounts)
- [Lifecycle](#lifecycle)
- [Transactions and events](#transactions-and-events)
- [Commands](#commands)
- [Studio](#studio)
- [Persistence](#persistence)
- [Ruby API](#ruby-api)
- [Performance](#performance)
- [Tests](#tests)
- [Limitations](#limitations)

An **ascension track** (1.0.0) is an advancement track with named ascension tiers, capacities, specializations and reversion: see [docs/ASCENSION.md](ASCENSION.md).

## Concepts

| Kind (record type) | DSL | What it is |
|---|---|---|
| `enhancement` | `enhancement :id do ... end` | an advancement track |
| `advancement_schema` | `advancement_schema :id do tier ... end` | reusable tiers for tracks |
| `advancement_resource` | `advancement_resource :id, ...` | a progression resource (essence, ember, research points) |
| `advancement_service` | `advancement_service :id, ...` | who or what can do the work: NPCs, stations, qualified players |
| `resonance_category` | `resonance_category :id do threshold ... end` | points from worn equipment, and what they unlock |

Item prototypes gain one optional field, `gear.advancement`:

```json
{"store": {"essence": 500}, "grants": {"essence": 25}, "tracks": ["refinement"], "exclude": ["ascension"],
 "resonance": {"attunement": 3}, "transfer": false}
```

- `store`: resources the item can hold (`"*"` for any).
- `grants`: what a consumable gives when absorbed.
- `tracks` / `exclude`: which tracks it takes.
- `resonance`: extra points (a special property).
- `transfer: false`: it never gives or takes advancement.

The example pack `content/advancement` defines:

- a three-tier schema (Novice, Adept, Master);
- two resources (Essence, convertible to Ember);
- Refinement, Ascension (a master's service, after Refinement 5) and Augmentation (vehicle components);
- a master-smithing service;
- the Attunement resonance;
- the Forgehall area (a master smith, a runeforge, essence shards, soul jars, ember cells).

Load it after `equipment` (and `vehicles`, `economy`).

## Tracks

Fields of an `enhancement` (all optional except what a track needs to make sense):

| Field | Since | Meaning |
|---|---|---|
| `name`, `description`, `kind` | 0.13 | `kind` is a free label (refinement, ascension, augmentation, ...) |
| `applies` | 0.13 | item categories it works on |
| `eligible` | 0.23 | finer eligibility: `categories`, `tags`, `slots`, `materials`, `rarities`, `min_quality`, `max_quality`, `vehicle` (true: components only) |
| `max_level` | 0.13 | the most (up to 1000); otherwise the schema's, else the last tier's |
| `levels` | 0.13 | statistic modifiers per level (cumulative), given by the item to its wearer |
| `materials`, `material_qty` | 0.13 / 0.23 | inputs (as recipes); `material_qty` is a formula multiplying their quantities |
| `money` | 0.13 / 0.23 | `{currency: formula}`: fixed numbers as before, or formulas |
| `costs` | 0.13 | RPG resources (stamina, energy) |
| `resources` | 0.23 | `{progression resource: formula}` |
| `chance`, `chance_step` | 0.13 | as before: `chance + chance_step × current level` |
| `chance_formula` | 0.23 | a formula for the chance instead |
| `on_failure` | 0.13 | `none` (nothing used), `materials` (used up), `durability`, `level_down`, `destroy` (never `no_destroy` items) |
| `requires` | 0.13 | conditions on the actor: statistics (skills are statistics), quests, ranks, flags, factions, custom requirement types |
| `prereq` | 0.23 | `{other track: level}` the item must have first |
| `schema` / `tiers`, `levels_per_tier` | 0.23 | [tiers](#tiers-and-schemas) |
| `attributes` | 0.23 | [equipment attribute scaling](#equipment-attribute-scaling) |
| `services`, `service_required` | 0.23 | [services](#services) that can do it, and whether one must |
| `transfer` | 0.23 | [transfer rules](#transfer) |
| `lifecycle` | 0.23 | `on_break` (`keep`, `level_down`, `reset`), `on_transform` (`keep`, `reset`), `salvage_refund` (0-1) |
| `station`, `tools`, `duration`, `reversible`, `rarity`, `durability_loss`, `uses_capacity` | 0.13 | as before |

**Capacity:** `uses_capacity` defaults to yes for 0.13-style tracks (enhancement levels and sockets share the item's capacity) and to no for tracks with tiers, a schema, resources or attributes, whose levels would quickly outgrow it.

**Timed tracks:** a track with a `duration` still runs as a 0.13 crafting job (materials reserved, fee in escrow). It can't use progression resources or services: the registry refuses that combination. Every other track is immediate, in one transaction.

```ruby
enhancement :refinement, name: "Refinement" do
  kind :refinement; schema :three_tiers; applies %w[weapon armor shield]
  material_input item: "armory:iron_ingot", qty: 1
  material_qty({ type: :stepped, base: 1, add: 1, every: 5 })
  attribute "weapon.damage", op: :percent, value: 4
  attribute "armor.protection.*", op: :percent, value: 4
  transfer({ allowed: true, compatible: :same_category, level_loss: 0.2, resources: true, resource_loss: 0.1 })
  lifecycle({ on_break: :keep, salvage_refund: 0.25 })
end
```

## Tiers and schemas

Tiers divide a track's levels; each tier can change what levels cost and give. Write them inline (`tiers`) or reuse a schema (`schema :id`). A tier has:

- `name`, `description`;
- `min`, `max`: levels. They can be left out: with `levels_per_tier`, tiers follow one another; otherwise a tier runs to the next one's `min`;
- `materials` (scaled by the tier's own `material_qty`) and `material_qty` (which also scales the track's own materials while in the tier);
- `resources`, `money`, `chance` (formulas);
- `scale`: multiplies the track's per-level attribute values for levels in this tier;
- `attributes`: scaling that counts only the levels inside this tier;
- `requires`, `prereq`;
- `services`, `service_required`: a service needed for these levels;
- `on_failure`.

Overlapping explicit ranges are refused. Reaching a new tier (beyond the first) publishes `advancement_tier_reached`.

```ruby
advancement_schema :three_tiers, levels_per_tier: 5, max_level: 15 do
  tier :novice
  tier :adept, materials: [{ item: "armory:steel_ingot", qty: 1 }], resources: { essence: { type: :linear, base: 10, per: 4 } }, scale: 1.5
  tier :master, services: %w[master_smithing], on_failure: :level_down, scale: 2,
                chance: { type: :linear, base: 1.3, per: -0.05, min: 0.3, max: 1 }
end
```

## Formulas

A formula is a number or an object (`Gear::Formula`), evaluated for one variable `x`. By default `x` is the level being reached; `"of"` picks `tier`, `tier_level`, `current`, `quality`, `rarity` or `points` instead.

| Type | Value |
|---|---|
| a number | that number |
| `linear` | `base + per × x` |
| `exponential` | `base × factor^(x − 1)` |
| `stepped` | `base + add × floor((x − 1) / every)` |
| `table` | `values[x − 1]` (the last value beyond the table) |
| `custom` | a pack's `advancement_formula(:rule) { |vars, ctx| ... }` |

Any formula may add `min`, `max` and `round`.

Custom formulas are Ruby written by content packs, the same trusted interface as every other hook. Their context has `item:`, `actor:`, `track:` and `api:`. Builders' records can name a rule, but never contain code.

Advancement can be deterministic (no chance, or `chance` 1) or probabilistic. Rolls are seeded per attempt (`seed:`, else the policy's `craft_seed`), so a test or a preview reproduces them exactly.

## Equipment attribute scaling

Track and tier `attributes` change what the item *is*: its protection, damage, durability and other properties, as the item view (`gear.view`) computes it. They never change character statistics; those come only from `levels` mods and resonance. So equipment attributes and character statistics stay apart: armor that grows tougher protects more, it doesn't make its wearer stronger.

An attribute modifier is `{"path", "op", "value", "total", "create", "if", "from", "factor"}`.

**Paths:**

- `durability` (the maximum), `value`, `weight`, `volume`, `capacity`;
- `weapon.damage` (every attack profile's damage) or `weapon.<profile>.damage`, and other numeric profile fields (`weapon.accuracy`, `weapon.crit`);
- `armor.protection.<part|*>`, `armor.resist.<type|*>`;
- `shield.<field>`, `props.<key>`;
- `vehicle.<field>`: a component's vehicle data, such as `vehicle.power`, `vehicle.thrust`, `vehicle.protection`.

**Operations:**

| `op` | Effect |
|---|---|
| `percent` (default) | percentages for the same attribute **add up**: two +10% give +20%, never +21% |
| `add` | flat additions |
| `mult` | multipliers multiply |
| `derive` | sets a path from another (`from`, `factor`), using the scaled values; derived values never feed other derived ones |

Each attribute is computed once per view: `(base + adds) × (1 + percents / 100) × multipliers`, then derived values. Nothing reads its own output, and each modifier applies once, so values cannot recurse or stack.

**Values** are per level, summed over the levels reached (multipliers multiplied), each level times its tier's `scale`. With `"total": true` the formula gives the total at the item's level directly.

**Only what the item has.** Wildcards reach existing entries only, and a path the item lacks is skipped: a sword never gains protection from `armor.protection.*`. `"create": true` adds the path explicitly when a game wants it.

**Conditional modifiers:** `"if"` filters by the item (`categories`, `tags`, `materials`, `rarities`, `min_quality`, `max_quality`, `slots`, `vehicle`). Conditions on the wearer belong in statistic modifiers (`when`), which are re-checked as the wearer changes.

**Durability:** current durability is stored in the view's own units. Raising the maximum leaves the current value where it was (a full item stays full); repair fills it to the new maximum.

Value also still rises by 10% per enhancement level (0.13), and `value` can be scaled on top.

## Progression resources

An `advancement_resource` has:

- `name`, `description`, `order`;
- `capacity`: what a character, NPC or vehicle can hold (none: no limit);
- `overflow`: what happens past capacity:
  - `refuse` (the default): the deposit is refused, and nothing is used up;
  - `cap`: what fits is stored, the rest refused;
  - `lose`: what fits is stored, the rest lost;
  - `convert`: the rest becomes `overflow_to` at the conversion rate;
- `conversions`: `{other: rate}` for `advancement convert`;
- `experience` (optional): `{resource, rate, min}`. Experience here is an RPG resource the game names (the engine is classless and has no experience of its own); without this field there is no conversion;
- `sources`: where `award_resource` accepts it from (none: anywhere);
- `transferable`: whether it can move between holders;
- `requires`: a condition to hold it;
- `salvage`: the share of stored resources returned when the item holding them is salvaged.

**Where resources live:**

| Holder | Kept in | Capacity |
|---|---|---|
| characters, NPCs, vehicles | `craft_data["advr"]`, saved with them | the resource's `capacity` |
| an item (equipment, a container such as a soul jar) | the item's own state `"advr"` | the item's `advancement.store` |
| consumables (shards, cells) | the prototype's `advancement.grants` | each unit absorbed once |

**Where they come from:**

- combat rewards, quests, crafting, NPC services and the environment call `award_resource` (or `deposit_resource`);
- salvage returns stored resources and, by `lifecycle.salvage_refund`, a share of what the item's levels cost;
- consumables are absorbed;
- experience is converted where the game allows it.

**Spending:** an advancement draws on the item's own store first, then the actor's balance.

Deposits, withdrawals, transfers, conversions and absorption each happen in one economy unit. An item holding resources never stacks and can't be split: a split would copy them.

## Services

An `advancement_service` has:

- `tracks`: what it can do;
- `fee`: `{currency: formula}`;
- `materials`: extra inputs;
- `requires`: conditions on the customer;
- `chance_bonus`;
- `max_level`;
- providers:
  - `npcs`: NPC prototypes present in the room;
  - `stations`: station types in the room or carried;
  - `performer`: a condition, such as `{stat: :strength, min: 60}`, that makes a qualified player their own provider, using the skill and statistics systems.

A level needs a service when its track says `service_required`, or its tier names `services` or `service_required`. `enhance <item> <track> at <who or service>` picks one; otherwise the first provider present is used for a level that needs one.

**Fees:**

- to an NPC with a shop: paid to the shop's merchant account;
- to another player: paid to that player;
- otherwise: they leave the economy (sink `advancement`).

## Transfer

A track's `transfer` (off unless present):

| Field | Meaning |
|---|---|
| `allowed` | false turns it off |
| `compatible` | `same_category` (default), `same_proto`, `any`, or a filter both items must match |
| `fee` | `{currency: formula}` of the levels moved |
| `max_levels` | the most that move |
| `level_loss` | a number of levels, or below 1 a share, lost on the way |
| `resources` | true: the source's stored resources move too (into the destination if it can store them, else to the owner) |
| `resource_loss` | the share of them lost |
| `destroy_source` | the source is used up |
| `bound` | `same_owner` (default: bound items must be bound to the actor), `refuse`, `allow` |
| `ownership` | `carried` (default) or `owner` (both must be bound) |

The destination's level is capped by the track's most; anything beyond it is reported as wasted. A transfer is one economy unit: levels move, the fee is paid, resources move and the source is destroyed together, or nothing happens. Both items must be carried, distinct, not reserved and not set aside, so nothing is counted twice.

## Resonance

A `resonance_category` adds up points from the items an actor (or a vehicle) wears and are active (functional, requirements met):

- **Points per item** (`points`): `base`, `per_level` (all its track levels), `tracks` (`{track: per level}`), `per_tier` (the tier index of each track), `quality`, `rarity`, `categories`, `materials`, `tags` (`{id: points}`), the item's own `advancement.resonance`, or `rule` (a pack formula, with the item and the wearer in its context).
- **Which items count** (`applies`): categories (none: all).
- **Slot weighting** (`slot_weights` `{slot: weight}`, `default_weight`, `combine`): an item counts once, times the weights of the slots it occupies, `sum` (default) or `max`.
  - A two-handed weapon in both hands counts both hands' weights: compensation for the off-hand it rules out.
  - Dual-wielded weapons count one each.
  - Non-humanoid slots and vehicle hardpoints are weighted the same way.
  - Weights come from slots, never from classes.
- **Limits:** `min_items` (fewer: counted but inactive), `max_points`, `requires` (on the wearer).
- **Thresholds** (`threshold n, ...`):
  - `mods`: statistic and resource modifiers;
  - `effects`: passive and triggered;
  - `unlocks`: abilities;
  - `per_item`: modifiers once per contributing item that matches its `if`, the equipment-specific bonuses;
  - `requires`.
  - `mode`: `cumulative` (every threshold reached) or `replace` (only the highest).
  - `stacking: highest` marks the modifiers so.
- **Progressive:** `progressive({every: 20, mods: [...], max_steps: 5})` repeats its modifiers for every `every` points.

Resonance is separate from item sets, but uses their machinery:

- it is computed in the same equipment refresh;
- its modifiers (source `resonance:<id>`) go through the same diff, so they are applied once, removed with the items that gave them, and never saved;
- its effects and unlocks join the sets' (`g.effects_for`, `g.unlocks`).

Points come from item views, and bonuses are character modifiers only, so resonance can't feed itself.

`resonance_changed` and `resonance_threshold_reached` are published when the outcome is final. Inside an advancement that means when it commits; never for one that failed. Events are compared with what was last published, so a rollback announces nothing.

## Equipment ranks

*(1.0.0)* Equipment ranks turn what a character wears into a word other players understand at a glance: an **armor rank** for everything worn that is not a weapon, and a **weapon rank** for each weapon on its own. Ranks are **cosmetic by default**: they add no statistic, unlock nothing, restrict no class or kind of character, and take nothing from sets, resonance or items' own bonuses. A game that wants rank bonuses turns them on (`gear_policy rank_bonuses: true`).

A game declares its tracks with `equipment_rank` (a Studio-editable global record, `equipment_rank`). The `ranks` pack (load it after `appearance` and `advancement`) is a complete example: Bronze, Iron, Steel, Gold and Mythic for armor and for weapons, with appearance effects for the higher ranks.

```ruby
equipment_rank :armor, name: "Armor rank", measures: :armor, holders: %w[character npc companion mount], leaderboard: true do
  factor :base, 1                      # every counted item
  factor :per_level, 0.5               # every enhancement level, any track
  factor :tracks, { refinement: 1.5, ascension: 8 }
  factor :per_tier, 3                  # each tier reached (tier schemas)
  factor :quality, { fine: 2, masterwork: 11 }
  factor :rarity, { rare: 5, legendary: 18 }
  factor :categories, { shield: 2 }    # also: materials, tags
  factor :sockets, 4                   # each filled socket
  factor :attributes, { "armor.protection.*" => 1.0 }   # the item's own numbers (arrays averaged)
  factor :condition, true              # × durability left: a battered piece counts for less until repaired
  factor :rule, :my_formula            # advancement_formula(:my_formula) { |vars, ctx| ... }: vars score (so far),
                                       # level, quality, rarity, durability; ctx item, actor, track → the score
  slot_weights chest: 1.5, head: 1.0   # default_weight for the rest (1)
  rank :bronze, min: 10, name: "Bronze", color: "{yellow}"
  rank :gold, min: 80, name: "Gold", color: "{byellow}", look: "{His} armor marks {him} as someone of consequence.",
              effects: %w[gilded_bearing], mods: [{ stat: :presence, op: :add, value: 1 }] # (mods only with rank_bonuses)
end
```

| Field | Meaning |
|---|---|
| `measures` | `armor` (the default): the sum of every counted item's score × its slot weight (`aggregate: :average` for the mean). `weapon`: each weapon scored alone; the holder's rank is their best weapon's, and every weapon shows its own. Natural weapons don't count. |
| `applies`, `exclude` | item categories counted or left out |
| `holders` | `character`, `npc`, `companion`, `mount`, `vehicle` (default: characters, companions and mounts). A companion or mount is ranked on what it wears itself; a rider's ranks never include the mount's. |
| `factors` | above; every factor is optional and numbers may be negative |
| `slot_weights`, `default_weight`, `combine` | as for resonance (an item in two slots: `sum` or `max`) |
| `ranks` | 1 to 32, each `id`, `min` (strictly rising), optional `name`, `color` (colour tags only), `description`, `look` (a sentence in descriptions, `{His}`/`{him}` filled), `effects` (appearance effect ids), `mods` |
| `leaderboard` | keep the best scores players reach (`gear_policy rank_leaderboard_size:`, 10) |
| `order` | display order |

Unknown appearance effect ids show nothing.

**Policy** (`gear_policy`): `ranks` (true; false turns them off), `rank_bonuses` (false), `rank_leaderboard_size` (10), `rank_precision` (decimals, 0–3, default 1).

**Turning ranks off** (`gear_policy ranks: false`, or a `gear_policy` record in the Studio) removes them from every player-facing path at once: `equipment`, `stats`, `inspect`, companion and mount status, `ranks` and `ranks top`, descriptions and the detailed sheet, rank effects and the `equipment_rank` condition, and `Char.Equipment`. Holders that were not recomputed (offline, or not refreshed) still show none. No one is told their rank fell, nor rose when ranks come back. Packs still receive `equipment_rank_changed`. The leaderboard keeps its entries for when ranks return. The Studio's preview still works, marked as off.

**One rounding rule.** An item's score is rounded to `rank_precision` decimals. What it adds to an armor rank is that rounded score × its slot weight, rounded. A track's score is the rounded sum (or mean) of those, or the best weapon's rounded score. The rank is decided on that number, the one players see, so a score shown as 2.5 always reaches a threshold of 2.45. `equipment`, `stats`, `inspect`, `ranks`, `ranks top`, GMCP, the leaderboard (entries kept under an older precision are read by the current one) and the Studio all show these same numbers. Scores print without trailing zeros (40, 40.5); thresholds print as written (9.875).

**Recalculation.** Ranks are computed in the same equipment refresh as sets and resonance, so equipping, removing, enhancing, ascending, socketing, damage, repair and any other item change update them at once; nothing is saved but the leaderboard (`data/gear/ranks.json`, written in the background and on every save). A change publishes `equipment_rank_changed` (actor, track, rank, was, score, was_score) and tells the holder, or a companion's owner or a mount's rider, "Your armor rank rises to Gold!".

**Where ranks show.** `equipment` and `stats` (rank, score, next threshold); `inspect` on an item (a weapon's own rank; an armor piece's score, weight and what it adds); `companion status` and a mount's status; `ranks [<companion or mount> | top [<rank>]]` for the breakdown and the leaderboard (name and aliases in `gear.advancement_commands`); descriptions and the detailed sheet view (`prefs detail detailed`). `Char.Equipment` carries `ranks` ([EQUIPMENT.md](EQUIPMENT.md#gmcp-msdp-web-client)): each track's name, measures, score, rank, rank name, next rank and threshold, and each weapon's own.

**What others can tell.** An observer judges a holder's ranks only by what they can see. A rank's seen score adds up only the counted pieces that show (not covered by a closed coat, not concealed) or takes the best visible weapon. On an averaged track (`aggregate: :average`), a hidden piece still counts as one of the pieces, scoring nothing. Hiding the weak pieces can't raise the average, so the seen score is never above the holder's own. In poor light a rank mark shows its vague text only if its gear is in sight. The seen rank's `look` sentence goes into the description and its name onto the sheet, so armor under a coat may read as a lower rank, or as none. Vague perception tells nothing.

**Rank effects** come in two kinds, chosen by the effect's `visibility`:

- **Equipment marks** (`visibility: :equipment`, the `ranks` pack's `rank_mark` category) are borne by the gear. One shows only while the visible pieces alone reach the rank that brings it.
- **Projected auras** (`visibility: :projected`, as the pack's mythic marks are) are deliberately supernatural and show past clothes and cloaks.

Holders always know their own.

**Appearance.** A rank's `effects` become the holder's own entity effects (source `rank:<track>`), shown, grouped and perceived as any other ([EFFECTS.md](EFFECTS.md)). Any effect can also ask for a rank with the `equipment_rank` wearer condition: `when: { equipment_rank: { track: :armor, min: :gold } }` (also `max`, and `score`).

**Studio.** Equipment → **Ranks** lists every track's factors, thresholds and effects (edit them as `equipment_rank` records in the geography draft; the effects in Appearance), and tries them: items worn together with their levels and slots, or a live NPC or player (admins), against the live or draft definitions — every item's score and weight, the total, the rank, the next and its look. `POST /api/gear/preview/ranks`.

## Vehicles, mechs and mounts

Vehicle and mech components are items the vehicle wears (hardpoints and system slots). Advancing them changes the **vehicle's** properties:

- `vehicle.*` attribute paths change the component data the vehicles system reads: reactor power, engine thrust, plating protection, sensor data;
- weapon paths change hardpoint weapons;
- `levels` mods go to the vehicle's own statistics (`structural_durability`, `reactor_output`, ...);
- resonance computed for a vehicle gives the vehicle its bonuses.

A pilot's statistics, advancement or resonance never improve their vehicle, and the vehicle's never improve its pilot (tested). A mount's barding is the mount's equipment in the same way. `eligible: {vehicle: true}` keeps a track to components.

## Lifecycle

Advancement belongs to the item instance (its state), never to its prototype:

| When an item is... | Advancement |
|---|---|
| **damaged** | kept; the item's attributes scale with its condition as before |
| **broken** | kept (inactive while broken: no statistic modifiers, no resonance), unless a track's `lifecycle.on_break` is `level_down` or `reset` |
| **repaired** | kept; durability fills to the (scaled) maximum |
| **enchanted** (another track) | independent: each track keeps its own levels |
| **reforged / transformed** | `g.transform_item(actor, item, proto)` makes the new item. Tracks it can take are kept (capped at their most) unless `lifecycle.on_transform` is `reset`; stored resources move to it if it can store them, else to the actor; the old item is used up. One unit |
| **salvaged** | stored resources go to the salvager (times the resource's `salvage` share), plus `lifecycle.salvage_refund` of what its levels cost |
| **sold, traded, dropped, given** | the item keeps its state wherever it goes. While offered in a trade it is reserved and can't be advanced |
| **used as collateral** | pledged goods wait in escrow, untouched, and come back as they were. Appraisal counts advanced value, so a pledge is worth more |
| **transferred between characters** | as any move: the state goes with it; binding rules still apply |
| **destroyed** | its advancement and stored resources go with it |

**Stacks:**

- Items with different states never merge: the stack key is the whole state.
- Advancing one unit of a stack splits it off first.
- An item storing resources never stacks.

## Transactions and events

Every advancement, transfer and resource operation runs in one economy unit (`Economy::System#atomic`):

- **Materials** are set aside (`economy.set_aside`) and destroyed only when the outermost unit commits. A failed unit puts them back in their stack.
- **Money** goes through the ledger.
- **Progression resources** are guarded balances.
- **RPG costs** are consumed with a refund if the unit fails.
- **The item's state** is guarded: levels, rarity, durability and stored resources.
- **An item destroyed** by a failure is set aside too.
- **Resonance** is recalculated by the equipment refresh, and again when anything is put back.

A nested unit is a savepoint: its failure puts back exactly what it changed, and the outer unit goes on.

Goods an open unit has set aside are never chosen again as materials (0.23.0; crafting shares this), nor advanced, absorbed or transferred. The randomized test found that double-spend before the release.

Events (payloads are keywords) are published only after the outermost unit commits:

| Event | Payload |
|---|---|
| `equipment_advanced` | `actor`, `item`, `track`, `level`, `tier`, `service`, `provider`, `quote` |
| `advancement_failed` | `actor`, `item`, `track`, `level`, `outcome` (`failed`, `damaged`, `level_down`, `destroyed`), `quote` |
| `advancement_tier_reached` | `actor`, `item`, `track`, `tier`, `name`, `level` |
| `advancement_transferred` | `actor`, `from`, `to`, `track`, `quote` |
| `advancement_resource_stored` | `holder`, `resource`, `amount`, `source`, `by`, `overflow` |
| `advancement_resource_consumed` | `holder`, `resource`, `amount`, `reason`, `by` |
| `resonance_changed` | `actor`, `category`, `points`, `was`, `thresholds`, `gained`, `lost` |
| `resonance_threshold_reached` | `actor`, `category`, `threshold`, `points` |

`item_enhanced` (0.13) is still published too.

## Commands

| Command | Does |
|---|---|
| `enhance <item> <track> [at <who\|service>]` | one level |
| `enhance inspect <item>` | its tracks, levels and tiers, what it can take, what it stores, protection, damage, durability |
| `enhance requirements <item> <track>` | the next level: tier, chance, failure, materials, money, resources, service, and what is missing |
| `enhance preview <item> <track>` | the same, and every attribute before → after |
| `enhance transfer <track> from <item> to <item> [confirm]` | shows the transfer (levels moved and lost, fee, resources, destruction); `confirm` does it |
| `enhance <item> remove <track>` | 0.13: undo a reversible level |
| `resonance [bonuses\|<category>]` | points, each item's share and weight, active and next thresholds; `bonuses` lists them all |
| `advancement` | advanced items carried, and resources |
| `advancement resources` | balances: yours and what your items store |
| `advancement absorb <item> [into <item>]` | use up a consumable |
| `advancement deposit <n> <res> into <item>`, `withdraw <n> <res> from <item>` | move resources between you and your items |
| `advancement convert <n> <res> to <res>` | where the game allows it |
| `advancement experience <n> <res>` | where the game allows it |

`gear.advancement_commands` names `resonance` and `advancement` and gives their aliases (`attunement`, `upgrades` by default). Which tracks exist is content.

## Studio

The Equipment tab:

- **Definitions** lists the new record types (`advancement_schema`, `advancement_resource`, `advancement_service`, `resonance_category`) with every other gear kind, with summaries. They are global records in the geography draft: admins edit, builders read; validated, published, revised and rolled back with the draft. A malformed record is refused (422), and the draft's validation reports cross-references (a missing service, a missing conversion target).
- **Advancement:** an item from a prototype (optionally at another quality) taken from one level of a track to another. It shows each level's tier, chance, failure, materials, money, resources and service, the totals, and every attribute before and after.
- **Resonance:** items worn together, with their track levels and slots. It shows each category's points, each item's share and weight, the thresholds reached and what they give.

Both previews use throwaway items, never in the world, and the draft's definitions when asked.

Routes (builders):

- `POST /api/gear/preview/advancement` `{proto, track, from, to, quality, material, rarity, draft}`;
- `POST /api/gear/preview/resonance` `{items: [{proto, levels, slots, quality}], draft}` (at most 24 items).

## Persistence

| What | Where | Saved |
|---|---|---|
| track levels | the item's state `"enh"` | yes (as 0.13) |
| resources stored in an item | the item's state `"advr"` | yes |
| balances | `craft_data["advr"]` of characters, NPCs, vehicles | yes |
| attribute scaling, resonance points and bonuses | derived from the above | no (recalculated; after a restart at login, or on first read for NPCs) |
| history | the item's `"hist"` (enhanced, enhancement lost, advancement transferred/received, transformed) and audit lines | yes |

Data schema **9**. The migration from 8 rewrites nothing; the bump stops an older engine from loading the data and silently dropping stored resources.

## Ruby API

```ruby
g = engine.gear   # (api.gear in packs)
g.advance(actor, item, :refinement, service: "master_smithing", seed: 1)    # => {"outcome", "level", "track", "item", "tier"}
g.advancement_quote(actor, item, track)        # costs and odds of the next level
g.advancement_check(actor, item, track)        # [problems, quote, plan]
g.advancement_preview(item, track, levels: 1)  # attributes before and after
g.tracks_for(item); g.eligible?(item, track); g.track_tiers(track); g.tier_for(track, level); g.track_max(track)
g.find_service(actor, track, "smith")          # [service, provider]
g.transfer_quote(src, dst, track); g.transfer_advancement(actor, src, dst, :refinement)
g.deposit_resource(holder, :essence, 25, source: "quest"); g.withdraw_resource(holder, :essence, 5)
g.award_resource(actor, :essence, 10, source: "combat")
g.transfer_resource(actor, from, to, :essence, 20); g.convert_resource(holder, :essence, :ember, 10)
g.convert_experience(actor, :ember, 10); g.absorb(actor, shard, into: jar)
g.resource_balance(holder, :essence); g.resource_capacity(holder, :essence)
g.transform_item(actor, item, "armory:iron_dagger")
g.resonance(actor)                              # {category => points, items, thresholds, next, steps}
```

## Performance

Measured with `bench/advancement_bench.rb` on the development machine (medians of 5 batches, three runs). The baseline rows are 0.22.2 on the same machine, so the comparison holds; absolute figures differ from the 0.13 benchmark machine.

| Operation | µs |
|---|---|
| item view rebuild, an item with state of its own, 0.22.2 | 44.8–45.3 |
| item view rebuild, same, 0.23.0 without the advancement pack | 44.6–45.8 |
| item view rebuild, two tracks with scaling (cached scaling) | 84.9–88.9 |
| item view rebuild, two tracks, first time for those levels | 225–241 |
| item view, cached | 0.6–0.7 |
| full refresh, 5 worn items, 0.22.2 | 44.1–46.3 |
| full refresh, 5 worn items, 0.23.0 without the advancement pack | 47.0–48.7 |
| full refresh, 5 advanced worn items, with resonance | 111.6–114.4 |
| resonance for 5 items | 31.4–31.9 |
| quote for the next level | 13.6–14.3 |
| one advancement (checks, materials set aside, commit, events) | 465–503 |
| a deposit | 4.7–5.2 |
| a resource transfer (two holders, one unit) | 68.3–69.9 |

Two caches came from these measurements:

- an item's attribute modifiers are remembered by definitions version, prototype, overrides and levels (230 µs to 87 µs a rebuild);
- each item's resonance points are remembered with its view (57 µs to 31 µs a refresh), except points from a pack rule, which sees the wearer.

Without the advancement pack nothing measurable changes.

**Estimate (not measured):** a world-scale run like `bench/gear.rb` with every worn item advanced. From the figures above, refreshes would cost about 2.4 times as much and view rebuilds about twice as much; both happen only when equipment changes.

## Tests

| File | Runs | Covers |
|---|---|---|
| `test/unit/test_advancement.rb` | 26 | definitions and refusals, formulas, tiers, attribute scaling (only what an item has, additive percentages, multipliers, derive, create, tier scale), atomic advancement with events after commit, money and resources restored together, failure consequences, nested savepoints, set-aside goods never chosen twice, services (NPC, station, qualified player, fees), balances, capacity and overflow, item stores, consumables, optional experience conversion, transfer (losses, compatibility, binding, fee, destruction, all or nothing), stacks, trades and reservations, prototypes untouched, vehicle components, break/repair/transform/salvage, a real restart, schema 9, 0.13 enhancements, every command |
| `test/unit/test_resonance.rb` | 8 | points and thresholds, min items, two-handed weighting counted once, dual wielding, per-item, progressive and unlocks, effects, broken items, events only for what committed, requirements and independent categories, vehicles' own resonance (not the pilot's) |
| `test/unit/test_advancement_fuzz.rb` | 1 | randomized: advancing (plain, in failing units, nested savepoints), deposits, withdrawals, stores, absorbs, transfers, trades, equipping, breaking. After every step: resources equal start + stored − consumed events, iron equals start − committed use, shards, levels in range, nothing left set aside, no stray reservations, ledger and coin audits, resonance stable on refresh. `FUZZ_SEED`, `FUZZ_STEPS`, `FUZZ_VERBOSE` |
| `test/integration/test_advancement_studio.rb` | 2 | the real Studio front end (Advancement and Resonance views, definitions summaries) under Node; previews by API, permissions (players, builders, admins), validation, draft against live, publishing and rollback |

## Limitations

- **Timed tracks** (with a `duration`) can't use progression resources or services: they are crafting jobs, and those hold only materials and money.
- **Players performing services for others:** a qualified player is their own provider. There is no hand-off where one player works on another's item; they can give the item, and give it back.
- **Custom formulas** run Ruby from content packs only (the trusted interface); builders choose among the data formula types or name a pack's rule.
- **Resonance requirements on the wearer** are listed by the Studio's preview, not checked (there is no wearer there).
- **Draft previews** use the draft's definitions but the live prototypes. A prototype changed in an area draft is previewed after that area's draft is published.
