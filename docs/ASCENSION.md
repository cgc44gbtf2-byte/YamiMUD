# Equipment ascension

Ascension (1.0.0) carries one piece of equipment through tiers: *Unascended*, then *Ascension I*, *II*, *III*, or whatever tiers and names a game gives it. A tier costs materials, money and progression resources, and can require statistics, quests, achievements, faction standing, the item's own quality, rarity, rank or refinement, a service or a station. In return it raises the item's capacities (how many attributes, specializations, attachments, enchantments, effects and abilities it can hold) and gives bonuses: statistic modifiers, base damage, protection and durability, properties, passive effects, ability unlocks, sockets, enhancement capacity and appearance. Ascended items take specializations. Ascension can be undone, a tier or all of it, where the game allows.

Nothing in the engine names a tier, a material, a currency or a specialization: every one comes from a content pack or a Studio record. The bundled `ascension` pack is an example; a science-fiction game can call its tracks *Overclock* and its tiers *Mk I* to *Mk III* (the test suite does).

Ascension is independent of rarity, quality, refinement and equipment rank. It can *require* them, and sets, resonance and ranks can *count* it, each only where a definition says so.

- [How it is built](#how-it-is-built)
- [Ascension tracks and tiers](#ascension-tracks-and-tiers)
- [Requirements and costs](#requirements-and-costs)
- [Bonuses: how equipment evolves](#bonuses-how-equipment-evolves)
- [Capacities](#capacities)
- [Specializations](#specializations)
- [Sets](#sets)
- [Resonance and equipment ranks](#resonance-and-equipment-ranks)
- [Appearance](#appearance)
- [Reversion](#reversion)
- [Commands](#commands)
- [NPCs, dialogue and services](#npcs-dialogue-and-services)
- [Presentation and GMCP](#presentation-and-gmcp)
- [Events](#events)
- [Persistence and integrity](#persistence-and-integrity)
- [Studio](#studio)
- [Pack DSL and script API](#pack-dsl-and-script-api)
- [Settings](#settings)
- [Tests](#tests)

## How it is built

Ascension is equipment advancement ([docs/ADVANCEMENT.md](ADVANCEMENT.md)) with more to say about tiers. Nothing runs beside it:

- An **ascension track** is an advancement track: an `enhancement` definition with an `ascension` field, or of kind `ascension` (so an advancement track of kind `ascension` from before ascension existed is one already). Its level is kept where every track's level is, in the item's `enh`.
- **Ascending** is `Gear::System#advance` on that track: the same quote, requirements, services, chance, failure rules, economy unit and events (`equipment_advanced`, `item_enhanced`, `advancement_tier_reached`), plus the ascension tier's own costs and requirements and the events below.
- **Bonuses** reach characters the way every item's do: the item view (`Gear::View`) holds them, and `Equipment#refresh` turns them into transient modifiers, sets and resonance on the wearer. Equipment attribute scaling uses the advancement code (`Advancement.apply_attributes`).
- **Money** goes through the ledger, **goods** are set aside by the economy unit and spent when it commits, **resources** through `spend_resources` and `deposit_resource`.
- **Specializations** are a new definition kind (`specialization`) in the same registry, with the same validation, Studio records and drafts.

The code is `lib/yamimud/gear/ascension.rb` (mixed into `Gear::System`), with small additions to the view builder, advancement, equipment (sets), resonance, ranks, appearance effects and the Studio's equipment endpoints.

## Ascension tracks and tiers

```ruby
ascension_track :ascension, name: "Ascension" do
  applies %w[weapon armor jewelry]; service_required true; services %w[master_smithing]
  resource_cost :essence, { type: :table, values: [100, 250, 600] }   # every advancement field works
  capacity attributes: 6, specialized: 0                              # before the first tier
  ascension_tier "Ascension I", capacity: { attributes: 1, specialized: 1 }, item: { tracks: { refinement: 5 } }
  ascension_tier "Ascension II", capacity: { attributes: 1 }, looks: %w[ascended_runes]
  ascension_tier "Ascension III", irreversible: true, capacity: { attributes: 1, specialized: 1 },
                                  variants: [{ if: { categories: %w[weapon] }, sockets: { gem: 1 } }]
  reversion allowed: true, materials: 0.5, money: 0.5, resources: 0.5, keep: { sockets: false }
end
```

`ascension_track` declares an `enhancement` of kind `ascension` whose `ascension` field holds the tiers, `capacity`, `reversion` and `unascended` (the name of tier 0). An existing track gains tiers with `configure_enhancement :ascension, ascension: { ... }` (the `ascension` pack does this to the advancement pack's track).

- Each **level** of a track without advancement tiers is one ascension tier; its most level is the number of tiers unless `max_level` says otherwise.
- A track **with** advancement tiers (`tiers` or `schema`) ascends a tier at a time through them: tier *n* is reached at its first level, and its costs apply then.
- Names: a tier's `name`, else its advancement tier's, else the gear policy's `ascension_tier_name` (`"Ascension %{roman}"`; `%{n}` is the number). Tier 0 is the track's `unascended`, else the policy's `unascended_name` ("Unascended").

Tier fields: `name`, `description`, `materials`, `money`, `resources`, `requires`, `item`, `irreversible`, `variants`, `hook`, and the bonuses (`mods`, `attributes`, `effects`, `unlocks`, `looks`, `sockets`, `capacity`, `enhancement_capacity`).

## Requirements and costs

A tier's costs are added to the advancement quote for the level that enters it: its `materials` (inputs, as recipes have), `money` (`{currency: formula}`) and `resources` (`{resource: formula}`), with the track's own per-level costs, a service's fee and materials. Formulas see `level`, `tier`, `quality`, `rarity` and the rest ([formulas](ADVANCEMENT.md#formulas)).

Requirements, all optional and classless:

| What | Where |
| --- | --- |
| Statistics, skill and equipment proficiency | `requires: { stat: :swords, min: 40 }`, `{ rank: :strength, min: "B" }` (a proficiency is a statistic) |
| Quests, faction reputation, permissions, flags, places, times | `requires: { quest: :forge_trial }`, `{ faction: :smiths, min: 20 }`, ... ([conditions](EQUIPMENT.md)) |
| Achievements | `requires: { achievement: :master_smith }` (new in 1.0.0, for every gear condition) |
| A pack's own | `requires: { condition: :moonlit }`, or a `requirement_type` |
| The item's quality, rarity, category, tags | `item: { min_quality: :fine, min_rarity: :rare, rarities: [...], categories: [...], tags: [...] }` |
| The item's equipment rank | `item: { min_rank: { weapon: :steel } }` (its own score on that rank track) |
| Its refinement (any other track's level) | `item: { tracks: { refinement: 5 } }`, or the track's `prereq` |
| The previous tier | always: a track ascends one tier at a time |
| NPC services and stations | the track's or the tier's `services`, `service_required`, `station` ([services](ADVANCEMENT.md#services)) |

A prototype limits which tracks it takes with its `ascension` field (`tracks`, `exclude`), as with `advancement`.

## Bonuses: how equipment evolves

A tier's bonuses apply while the item has reached it, added up over every tier reached. Nothing grows unless a definition says so.

| Bonus | What it does |
| --- | --- |
| `mods` | statistic and resource modifiers for the wearer, scaled by quality and condition like the item's own |
| `attributes` | equipment attribute scaling ([paths and ops](ADVANCEMENT.md#equipment-attribute-scaling)): `weapon.damage`, `armor.protection.*`, `durability`, `props.*`, `vehicle.*`; the value is the tier's total |
| `effects` | item effects (passive or triggered), as an item's `effects` |
| `unlocks` | abilities or techniques, given to the wearer while the item is worn and working |
| `looks` | appearance effects ([Appearance](#appearance)) |
| `sockets` | more sockets: `{gem: 1}` |
| `capacity` | more room: `{attributes: 1, specialized: 1}` |
| `enhancement_capacity` | more of the item's existing enhancement capacity (shared with 0.13 enhancements and sockets) |

**Per category:** a tier's `variants` (`[{if: {categories: [...], tags: [...], props: {...}}, ...bonuses}]`) apply only to matching items; an attribute's own `if` works too. **Per prototype:** an item's `ascension.tiers` (`{"2": {bonuses}}`) adds bonuses of its own at a tier, and `ascension.capacity` replaces the track's base capacities.

## Capacities

Six capacities, each optional: a capacity is enforced only when a track (or the prototype) gives it a value. The base comes from the track the item has climbed highest (else the first that suits it); tiers reached add to it.

| Capacity | Counts | Enforced |
| --- | --- | --- |
| `attributes` | distinct statistics among the item's regular modifiers (its own, components, enhancements, attachments, affixes) | attaching refuses a gem that would add a new one; the view leaves attachments, then affixes, over the limit dormant |
| `specialized` | specializations (each `uses` 1, or its own `uses`) | specializing; the view leaves extra ones dormant |
| `enchantments` | other advancement tracks with a level | starting another track; the view leaves extra tracks dormant |
| `sockets` | attachments in use | attaching; extra ones dormant |
| `effects` | the item's effects | the view: the tier's effects over the limit are dormant |
| `abilities` | the item's unlocks | the view: extra unlocks are dormant |

Dormant means present but giving nothing: listed on the item's card, kept in its state, active again when there is room. The view is the last line: whatever put something on an item (an older save, a builder, a reversion), it can never give more than the item holds. Attribute capacity is separate from the 0.13 enhancement capacity (`capacity`) unless a tier adds `enhancement_capacity`.

## Specializations

```ruby
specialization :brutality, name: "Brutality", description: "Heavier blows.", applies: %w[weapon], group: :offense,
                           min_tier: 1, max_rank: 3, mods: [{ stat: :strength, op: :add, value: 2 }],
                           attributes: [{ path: "weapon.damage", op: :percent, value: 6 }],
                           resources: { essence: { type: :linear, base: 40, per: 40 } },
                           remove: { refund: 0.5 }, replace: { refund: 0 }
```

| Field | Meaning |
| --- | --- |
| `applies`, `eligible`, `item` | which items: categories; a filter (`categories`, `tags`, `slots`, `materials`, `rarities`, `min_quality`, `props: {"edged": true}`); item requirements as for tiers |
| `tracks`, `min_tier` | the ascension tracks it builds on (default: any) and the tier needed (default 1) |
| `requires` | conditions on the character |
| `group`, `conflicts` | one of a group at a time: a new one of the same group (or a conflicting one) replaces the old |
| `uses` | how much of the `specialized` capacity it takes (default 1) |
| `max_rank`, `ranks` | improvement: applying it again raises its rank; each rank adds `mods` and `attributes` again (or a rank's own, from `ranks[i]`), and may have its own costs and `requires` |
| `mods`, `attributes`, `effects`, `unlocks`, `looks` | what it gives |
| `materials`, `money`, `resources` | costs (formulas see `rank`) |
| `services`, `service_required` | someone who must do it: an `advancement_service` (whose `specializations` may also list it) |
| `remove`, `replace` | `allowed` (default true), `fee`, `refund` (share of what it cost given back) |
| `hook` | an `ascension_hook` called when it is applied or removed |
| `incompatible` | `dormant` or `remove`: what happens when it no longer suits its item (default: the gear policy's) |

Example specializations in the `ascension` pack: Brutality, Precision, Devastation, Swiftness, Arcane, Fortification, Efficiency, Rupture (a master's), Evasion (the Shadowstalker garb's). A game defines Piercing, Restoration, Suppression, Resistance or anything else the same way: what a specialization *does* is its modifiers, attributes and effects, read by the game's own statistics and combat rules.

**When it no longer suits.** Whether a specialization suits its item is checked again every time the item is looked at: after a transformation, a change of prototype or category, or new definitions. One that no longer suits is dormant (shown so, giving nothing), or, under the policy `remove` (the gear policy's `incompatible_specializations`, or the specialization's own `incompatible`), it comes off the next time the item is equipped, transformed or worked on, refunded by its `remove` policy and announced with `specialization_removed` (reason `incompatible` or `transformed`).

When the item is full, a new specialization of another group must name what it replaces (`replace:` in the API, `replacing <name>` in the command): what goes is never guessed. A specialization whose tier is lost stays dormant, or is removed, as the track's reversion says.

## Sets

An item set's `ascension` field rewards ascended pieces worn together, on top of its ordinary bonuses:

```ruby
configure_item_set :shadowstalker, ascension: {
  track: :awakening, mode: :cumulative,        # a track, or any; replace: only the last reached
  thresholds: [
    { key: :guarded, name: "Guarded", pieces: 2, mods: [...] },                 # 2 ascended pieces
    { key: :thrifty, pieces: 4, min_tier: 2, mods: [...] },                     # 4 at tier 2 or better
    { key: :veiled, pieces: 2, specialization: :evasion, mods: [...] },         # 2 with Evasion
    { key: :hoard, points: 10, unlocks: [...] },                                # tiers adding up to 10
    { key: :sovereign, complete: true, min_tier: 2, unlocks: [...], looks: [...] } # the whole set at tier 2+
  ] }
```

A piece counts when it has reached `min_tier` (the threshold's, else the set's, else 1) on the set's track. Pieces need not share a tier. Thresholds can have `requires`, `mods`, `effects`, `unlocks` and `looks`. The set must be active (its own `min`, `requires`, exclusivity). `sets` shows them; `ascension_set_threshold_reached` is published when one is reached.

## Resonance and equipment ranks

A resonance category's `points` and an equipment rank's `factors` take two more keys:

- `ascension`: points per ascension tier reached (every ascension track);
- `specializations`: points per rank, `{brutality: 3, "*": 1}`.

Either key makes ascension tracks count **only there**: they are left out of `per_level` and `per_tier` (and still count under `tracks` only if named), so no tier is counted twice. Resonance thresholds may have `looks`. Ranks follow every change: ascending, specializing, reverting, equipping and unequipping all go through the item and the wearer's refresh.

## Appearance

`looks` (on tiers, specializations, set thresholds and resonance thresholds) name appearance effects ([docs/EFFECTS.md](EFFECTS.md)). A tier's and a specialization's are the item's own (source `ascension`); a set's and resonance's are the wearer's. They are only text: an appearance effect has no mechanical part, and ascension gives none through it. They follow every appearance rule: visibility and categories, concealment, disguise and recognition, distance and light. Appearance conditions gain `ascension: {min: 2, track: ...}` and `specialization: :brutality`.

## Reversion

```ruby
reversion allowed: true, full: true, materials: 0.5, money: 0.5, resources: 0.5, fee: { crowns: 25 },
          keep: { specializations: true, attributes: true, sockets: false, enchantments: true }
```

`revert` undoes one tier (to the level before it); `revert ... all` goes to the lowest tier it can. Tiers marked `irreversible` stay: an item can never go below the highest irreversible tier it reached.

- **Refunds** are a share of what the item's own record says the lost levels cost: the goods actually used (by prototype), money and resources. Every payment refunded at once (the tiers lost, and any specialization that comes off with them, each at its own share) is added up first and rounded down once per material and currency, so two half-ingots make an ingot. Never more than was paid; an item with no record (ascended before records were kept, or given its level by staff) gets nothing back. Refunded money is issued under one ledger operation per refund and currency, derived from the payments it refunds, so the ledger refuses it twice.
- **The preview is the refund.** It lists the goods, money, resources and attachments that come back, and what is lost: goods whose prototype no longer exists, and resources the owner has no room for. Reverting carries out that same plan, worked out again inside the unit; replacing and removing a specialization likewise.
- **Fees** (formulas seeing `tier`, `level`, `target`) are charged first.
- **What it keeps.** Lower tiers mean lower capacities. With `keep` true (the default) what no longer fits stays, dormant; with false it comes off: specializations are removed (refunded by their `remove` policy), attachments come back to the owner's hands whole, affixes go, other tracks' levels go.
- **Preview first.** `revert preview <item>` and `api.gear.revert_preview` say what is lost, given back, charged, removed and left dormant, worked out by the real view builder on a copy. Reverting does exactly that: the preview is made again inside the unit.

The `enhance <item> remove <track>` of 0.13 refuses ascension tracks, and advancement transfer refuses them too (what an ascension cost is recorded with its item).

## Commands

| Command | Does |
| --- | --- |
| `ascension` | what you carry that can ascend: tier, attributes, specializations |
| `ascension <item>` | its tracks and tiers, capacities, specializations, what is dormant |
| `ascension preview <item> [<track>]` | the next tier's costs, requirements and chance; the item before and after; capacities |
| `ascend <item> [<track>] [at <who or service>] [confirm]` | shows the cost; with `confirm` ascends |
| `specializations [<item>]` | every specialization, or which suit an item and why not |
| `specialize <item> <spec> [replacing <other>] [at <who>] [confirm]` | applies or improves one (preview first) |
| `specialize preview <item> <spec>` | its costs and the item before and after |
| `specialize remove <item> [<spec>] [confirm]` | fee and refund first |
| `revert <item> [all] [confirm]`, `revert preview <item> [all]` | what is kept, removed and given back, then the reversion |

Names and aliases come from `gear.ascension_commands`. Every change shows what it will do and needs `confirm`. A confirmation is good once, for five minutes, and only for exactly what was shown: the operation, the item's state, the definitions' version, the service and who would do it, what would be replaced, the costs and the refunds. If any of them differs when it is confirmed, it is dropped and the player is asked to look again. So a repeated `confirm` never ascends, specializes or reverts twice, and never does something other than what was shown. Output uses the presentation system (themes, width, screen readers).

## NPCs, dialogue and services

NPCs, dialogue, routines, world events and crafting services call the same operations as players: `api.gear.ascend(player, item, service: [service, npc])`, `specialize`, `unspecialize` and `revert`. The `ascension` pack's `world_action :master_ascends` is a dialogue action (`{"action": "master_ascends"}`) that has the forgehall's master ascend what the player wields. An `advancement_service` lists the specializations it performs in `specializations`.

## Presentation and GMCP

- **Item cards** (`inspect`): the tier in the top line ("ASCENSION II · FINE QUALITY"), `Attributes n/limit` and `Specialization` rows, an *Ascension* part (tracks, capacities, what is dormant) and an *Appearance* part (the looks the owner perceives).
- **`equipment`** marks ascended items with their tier; **`compare`** adds tier, specialization and attribute capacity; **`sets`** lists ascended thresholds, on and off.
- **GMCP** `Char.Equipment`: each worn item gains `ascension` (`tier`, `name`, `track`, `specializations`, `capacity`, `used`) when it has ascended; each set gains `ascension` (`pieces`, `points`, `thresholds`). Only added keys: clients that don't know them are unaffected.

## Events

| Event | Payload |
| --- | --- |
| `ascension_completed` | `actor`, `item`, `track`, `tier`, `name`, `level`, `service`, `provider`, `quote` |
| `ascension_failed` | `actor`, `item`, `track`, `tier`, `name`, `level`, `outcome`, `quote` |
| `specialization_applied` | `actor`, `item`, `specialization`, `rank`, `replaced`, `service`, `provider` |
| `specialization_removed` | `actor`, `item`, `specialization`, `reason` (`removed`, `replaced`, `reverted`), `by` |
| `equipment_reverted` | `actor`, `item`, `track`, `from`, `to`, `level`, `refund`, `fee`, `removed` |
| `ascension_set_threshold_reached` | `actor`, `set`, `threshold`, `name`, `pieces`, `points` |
| `ascension_resonance_threshold_reached` | `actor`, `category`, `threshold`, `points` (categories that count ascension) |

All are published once the economy unit has committed, never for one rolled back. Quests, achievements (a record fed by any event), NPC behaviours and packs subscribe as to any other.

## Persistence and integrity

An item's ascension is its own state, saved with it wherever it is: worn, carried, in a container, on the ground, in a vault (banking, escrow, collections), traded, dropped on death. It survives restarts and hot reboots; bonuses are derived again, never saved. Repair, transfers between holders and transformation (a kept track keeps its record and specializations) leave it whole.

| Key (item state) | Holds |
| --- | --- |
| `enh` | track levels (as before: an ascension track's level is its tier, or the levels of its tiers) |
| `spec` | specializations and ranks: `{"brutality": 2}` |
| `asc` | `paid`: what each level cost (`{track: {level: {"m": [[proto, n]], "$": {...}, "r": {...}, "id"}}}`); `sp`: what each specialization rank cost; `ops`: operation ids already carried out |

- **Stacks.** An item with ascension state (a tier, a specialization, a record) never stacks: it is never merged into a stack nor split from one, since what it cost is recorded once, for one item. Ascending or specializing a stack works on one unit split off it (the rest is untouched); a stack saved with ascension state by an older version is refused rather than split. Goods given back join a stack only once the whole operation has succeeded.
- **Atomic.** Ascending, specializing, removing and reverting each run in one economy unit: goods set aside and spent only on success, money through the ledger, resources and the item's state guarded. A failure anywhere (a refused payment, a hook, an error) puts everything back.
- **Repeated requests.** Every operation takes an `op:` id, checked at the shared advancement entry point (`advance`) as well as by `ascend`, `specialize`, `unspecialize` and `revert`. A request with an id already carried out changes nothing and returns the first result (with `"duplicate" => true`), whatever happened to the item since: split off a stack, transformed, destroyed, moved, a restart. A failed attempt (the chance went against it) is an operation carried out; one whose unit failed is not, and may be asked again. Ids are kept by a journal saved with the snapshot (`data/gear/operations.json`, `api.gear.operations`); it never forgets an id (only its oldest results are thinned to a marker), so a trimmed history can't make an operation executable again. The item keeps its last 32 for its own history. Refunds can't be paid twice: each recorded payment is removed as it is refunded, and its money is issued under its own ledger operation.
- **No stacking.** Bonuses are derived from state, never accumulated; capacities are enforced by the view whatever the state says.
- **Older items** load as they were. Malformed `spec` and `asc` parts are dropped on load. Items with no ascension state behave exactly as before.

No data schema change: the new keys are optional parts of the item's state.

## Studio

The Equipment workspace has an **Ascension** view:

- ascension tracks (their tiers, capacities and reversion) and specializations, edited as records (`enhancement`, `equipment_specialization`) in the geography draft, with the Studio's own validation, review, publishing, rollback and audit; builders read, admins edit;
- a preview: an item from a prototype taken from one tier to another (each tier's costs, chance, requirements, capacities and bonuses), the item before and after (with specializations if given), which specializations suit it, and what reverting would give back. `POST /api/gear/preview/ascension` (`proto`, `track`, `from`, `to`, `specializations`, `quality`, `draft`). Nothing is created.

The live inspector shows each item's ascension and specializations.

## Pack DSL and script API

DSL (in any pack): `ascension_track`, `specialization` (with `configure_specialization`, `remove_specialization`), `ascension_hook(:name) { |kind, data, api| }`; `ascension:` on `enhancement`, `item_set`; `ascension`, `specializations` in resonance `points` and rank `factors`; `looks` on resonance thresholds; `specializations` on `advancement_service`; the item field `ascension`; the gear condition `achievement`; appearance conditions `ascension` and `specialization`.

Script API: `api.gear.ascend`, `api.gear.specialize`, `api.gear.unspecialize`, `api.gear.revert`, `api.gear.revert_preview`, `api.gear.specialization_quote`, `api.gear.specialization_removal_quote`, `api.gear.specializations_for`, `api.gear.specialization_compatible?`, `api.gear.item_ascension`, `api.gear.ascension_level`, `api.gear.ascension_tiers`, `api.gear.ascension_summary`, `api.gear.ascension_capacity`, `api.gear.ascendable?`.

## Settings

| Setting | Default | Meaning |
| --- | --- | --- |
| gear policy `ascension` | `true` | ascension on or off (definitions stay) |
| gear policy `ascension_tier_name` | `"Ascension %{roman}"` | default tier names (`%{n}`, `%{roman}`) |
| gear policy `unascended_name` | `"Unascended"` | tier 0 |
| gear policy `incompatible_specializations` | `dormant` | `dormant` or `remove`: a specialization that no longer suits its item (a specialization's own `incompatible` wins) |
| `gear.ascension_commands` | `ascension`, `ascend`, `specializations` (`specs`), `specialize`, `revert` (`unascend`) | command names and aliases |

## Tests

`test/unit/test_ascension.rb`: definitions and validation; requirements, costs and progression; failure; capacities (attach, view, enchantments, effects, abilities, a prototype's own); specializations (compatibility, ranks, groups, replacement, capacity, removal, services, hooks); sets; resonance and ranks counting a tier once and following every change; appearance; reversion (refunds, fees, irreversible tiers, what is kept or removed); atomic rollback; repeated requests and confirmations; restart, hot reboot, containers, transfer, vault, repair; transformation; items from before ascension; NPC actions; commands, cards, comparison, sets and GMCP. `test/unit/test_ascension_hardening.rb`: stacks (splitting, merging, older stacks, refunds in a failed unit), operation ids (the shared entry point, split stacks, failed attempts, transformations, trimmed histories, restarts, failed units), refund previews against refunds (rounding, specialization refunds, attachments, resource room, missing goods), specializations that no longer suit (definitions, transformation, category) and confirmations bound to item state, definitions, provider, replacement, costs and refunds. `test/integration/test_ascension_studio.rb`: the Studio view in the real front end, the preview API, drafts, publishing, rollback, permissions and validation. Each guard was checked by removing it and seeing a test fail.
