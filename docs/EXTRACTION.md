# Resource extraction and regeneration

*(1.0.0)* Resources that are taken from the world: ore, stone, timber, fish, herbs, scrap, gems, or anything a game names. They come from deposits that sit in rooms, across areas, or in objects. Activities take them, they arrive in qualities, and machines can work deposits automatically.

The system is pure Ruby, optional, classless and genre-independent. No resource, profession or class is built in: everything is a definition. Without definitions it is dormant, and a game without the `extraction` pack is exactly as it was.

It is not the 0.9.0 resource nodes (items with `resource` data and the `gather` command, [AUTONOMY.md](AUTONOMY.md#6-natural-resources)), which keep working. Nor is it the RPG resources (Health, Stamina; [RESOURCES.md](RESOURCES.md)), which it only spends.

- [Enabling](#enabling)
- [Definitions](#definitions)
- [Deposits](#deposits)
- [Regeneration](#regeneration)
- [Extraction](#extraction)
- [Quality](#quality)
- [Tools](#tools)
- [Machines](#machines)
- [Discovery](#discovery)
- [Ownership and access](#ownership-and-access)
- [Environmental effects](#environmental-effects)
- [Inventory and economy](#inventory-and-economy)
- [Persistence and exploits](#persistence-and-exploits)
- [Commands](#commands)
- [Configuration](#configuration)
- [Script API](#script-api)
- [Events](#events)
- [GMCP](#gmcp)
- [Studio](#studio)
- [Tests](#tests)

## Enabling

```yaml
game:
  content_packs: [example, worldkit, rpg, resources, equipment, extraction]
```

The `extraction` pack works with any other packs. Each optional pack adds something:

- With `equipment`, tools wear down, and outputs stack and carry the equipment system's qualities, so fine ore is fine for crafting.
- With `rpg` and `resources`, skill comes from statistics and effort costs Stamina.
- With `economy`, fees are paid in money.
- With `parties`, discoveries can be shared with a party.

The pack's area, The Wilds, demonstrates every feature:

| Room | What it shows |
|---|---|
| Quarry | an iron vein (nonrenewable); a licensed granite face with a fee; a concealed gem pocket (exhaustible) |
| Oakwood | an oak grove that deforests and can be replanted; a seasonal herb patch |
| Riverbank | river shoals: percent regeneration, rain, muddy water when overfished |
| Scrapyard | a wrecked cart, an object that is a deposit |
| Supply depot | tools, bait, saplings, coal, a steam drill, a surveyor's map and licences |
| Everywhere in the area | wild silverleaf, an area-wide deposit |

`extraction.enabled: false` (config) or `extraction_policy enabled: false` keeps the definitions and every deposit's state but switches the system off.

## Definitions

Eight kinds, declared in a pack or as global records in the Studio. Each kind except the policy has `configure_<kind>` and `remove_<kind>`.

| DSL | Record | What |
|---|---|---|
| `extraction_category` | `extraction_category` | ore, wood, fish... (name, order) |
| `extraction_quality` | `extraction_quality` | quality tiers: rank, value, `gear` (the equipment quality it is) |
| `extraction_resource` | `extraction_resource` | a resource |
| `extraction_activity` | `extraction_activity` | a way of working deposits, and its command |
| `deposit_type` | `deposit_type` | a reusable kind of deposit |
| `deposit` | `extraction_deposit` | a deposit placed in a room or an area |
| `extraction_machine` | `extraction_machine` | an automated extractor |
| `extraction_policy` | `extraction_policy` (`default`) | the rules |

A resource:

```ruby
extraction_resource :iron_ore, name: "Iron ore", category: :ore, rarity: :common, item: "wilds:iron_ore",
                    items: { fine: "wilds:fine_ore" },          # a prototype per quality (optional)
                    qualities: { poor: 2, common: 6, fine: 2 }, # default distribution
                    purity: [40, 85], weight: 2, volume: 1, value: 4,
                    tools: %w[pick], requires: { stat: :strength, min: 10 }, difficulty: 10,
                    environment: { seasons: %w[spring summer], modifiers: { weather: { rain: 1.5 } } },
                    yield: [1, 3],
                    byproducts: [{ item: "wilds:slag", chance: 0.3 }],
                    rare: [{ resource: :gemstone, chance: 0.01, message: "A rough gem!" }],
                    hazards: [{ chance: 0.02, on: :any, message: "Rock falls!", damage: { health: 8 },
                                condition: { name: "rockfall", seconds: 60 }, interrupt: true }],
                    contamination: { chance: 0.05, purity_loss: 25, item: "wilds:dirty_ore", conditions: { polluted: 0.5 } },
                    processing: { refines_to: "forge:iron_ingot", recipe: :smelt_iron }
```

An environment spec says where and when a resource can be taken, and how conditions change the yield:

| Field | Meaning |
|---|---|
| `seasons`, `weather`, `terrain`, `conditions` | lists that must hold |
| `without` | conditions that must be absent |
| `time` | hours, like `"6-18"` |
| `indoors` | yes or no |
| `modifiers` | `{seasons:, weather:, conditions:}`: multipliers of the yield |

Requirements (`requires`) are the equipment system's classless conditions ([EQUIPMENT.md](EQUIPMENT.md)): statistics, ranks, flags, props, factions, quests, permissions, places, and any `requirement_type` a pack adds, such as skills or abilities.

An activity:

```ruby
extraction_activity :mining, name: "Mining", command: :mine, aliases: %w[dig], verb: "mine",
                    mode: :extract,               # extract, survey, prospect or restore
                    categories: %w[ore gem], resources: [], tools: %w[pick], held: false,
                    skill: :strength, requires: {...}, seconds: 6, repeat: 10,
                    costs: { stamina: 6 }, consumes: { "wilds:bait" => 1 }, wear: 1,
                    advance: { stat: :strength, amount: 0.05 }, mounted: false, vehicle: true,
                    difficulty: 0, formula: :mining, message: "...", room_message: "$n starts mining.", done: "..."
```

`restores: [min, max]` is the amount a restoring activity adds to a deposit. Activities are not professions: anyone who meets the requirements and has the tools can do them.

## Deposits

A deposit is a deposit type plus its own fields, placed:

```ruby
deposit_type :oak_grove, name: "an oak grove", kind: :renewable, resources: { oak: 1 }, capacity: 80,
             quality: { common: 6, fine: 2 }, difficulty: 5, visibility: :visible, extractors: 4, low: 0.25,
             regen: { model: :continuous, rate: 4, delay: 600, seasons: { winter: 0.25 } },
             effects: [{ below: 0.3, condition: "deforested", quality_decline: 1, message: "..." }],
             restorable: true, machines: false, access: {...}, fee: {...}, owner: "c:c-ada"
deposit :oakwood, type: :oak_grove, room: "wilds:forest"     # one room
deposit :wild_herbs, type: :herb_patch, area: "wilds"        # everywhere in an area
```

`resources` gives the composition, as weights: a mixed deposit yields its resources in proportion. `capacity` is the most it holds, and `initial` (default: the capacity) is what it starts with.

| Kind | Regrows | At zero |
|---|---|---|
| renewable | by its regeneration | depleted, may regrow |
| nonrenewable | never | depleted |
| exhaustible | never | worked out for good: hidden from everyone, until staff reset it |

`low` is the share below which `:deposit_low` is published, once. `extractors` limits how many projects and running machines may work the deposit at once (0: no limit).

An object can itself be a deposit: an item prototype's `deposit` field (`{"type": "wreck", ...}`). Each object is its own deposit, wherever it stands, and its state goes when the object does. There can be any number of deposits in a room.

There are three places to put deposits:

- content packs (`deposit`);
- global records (admins);
- an area's own records (`extraction_deposit`), which its builders edit in the Studio's room inspector or with the record commands. Such a deposit is in that area: one of its rooms, or the whole area. Its id is `<area>.<id>`.

Quantities are shared: every character, machine and system takes from the same deposit.

## Regeneration

Nothing ticks per deposit. A deposit's state keeps the time its regeneration was last worked out. Whatever looks at it next works out the time since: a command, a survey, a machine, the Studio, the API.

| Model | Regrowth |
|---|---|
| `none` | never |
| `continuous` | `rate` units an hour |
| `interval` | `amount` every `every` seconds (time left over carries to the next interval) |
| `percent` | `percent` of capacity every `every` seconds |
| `seasonal` | `rate` an hour times the season's multiplier (`seasons:`; an unlisted season: none) |
| `environmental` | `rate` an hour times the weather's multiplier (`weather:`; unlisted: none) and conditions' (`conditions:`) |
| `assisted` | only restoring activities (replanting) and `api.extraction.restore` add |
| `conditional` | `rate` an hour while `requires` holds and/or a pack's `regen_rule` gives a multiplier |

Every model also takes:

- `seasons:`, `weather:` and `conditions:` multipliers;
- `delay:`, seconds after the last extraction before regrowth starts;
- `max:`, the share of capacity it regrows to.

Degradation slows regrowth (×(1 − degradation/2)), and regrowth heals degradation in proportion. A deposit is never above its capacity or below zero.

Factors are taken as they are when the deposit is worked out. Long gaps are approximated with the season and weather of that moment. A deposit's clock starts the first time anything looks at it.

## Extraction

`mine vein x5` starts a project: one character, one activity, one deposit, a number of cycles (at most the activity's `repeat`). Each cycle runs as follows:

1. **Check** the world's rules, access, the extractor limit, the environment, the requirements, the tools for at least one resource the activity can take, the costs and the fee. A pack's `:before_extract` handler may refuse.
2. **Pay** the costs: RPG resources, consumable items, a per-cycle fee, and the tool's own costs on the vehicle or mount that holds it.
3. **Wait** `seconds` (divided by the tool's speed, longer when the deposit is harder than the character's skill).
4. **Check again**. The character must still be online and in the same room, the deposit there and the tools at hand.
5. **Settle** the outcome:
   - pick a resource by the composition;
   - roll **success**: `base_chance + (skill − difficulty)/100 + (tool power − 1)×0.1 + tool rank×0.02`, between `min_chance` and `max_chance`;
   - roll a **critical**: `crit_chance + max(skill − difficulty, 0)/400`, which multiplies the units by `crit_multiplier` and raises the quality by one;
   - work out the **units**: the yield × tool efficiency × (1 + max(skill − difficulty, 0)/200 × `skill_yield`) × environment × (1 − degradation/2), at most the tool's `max_yield`, at most what is left;
   - then quality, purity and contamination (below), delivery, byproducts and rare finds, hazards, tool wear and advancement.

A cycle works **one resource with one tool**, chosen when it begins: weighted by the deposit's composition, among the resources the character can take then, with the best tool for that resource. That pair's requirements and the tool's costs are checked and paid, its time taken, and at the end the same resource is produced and the same tool worn. If the tool is gone or no longer qualifies when the cycle ends, the cycle yields nothing.

An activity's `formula` names a pack `extraction_formula`, which may change any of these values. Skill is the activity's `skill` statistic: the character's, a vehicle's or mount's for its own equipment, or a machine's own `skill`.

`stop` (or `extraction stop`) ends a project. So do moving away, a fight starting, logging out or going link-dead, and a hazard with `interrupt`. A cycle that doesn't finish delivers nothing. Its costs were paid when it began.

## Quality

Tiers are `extraction_quality` definitions ordered by rank. A cycle picks a tier from the deposit's `quality` distribution (else the resource's `qualities`), then moves it by a shift:

- **up** by `(skill − difficulty) / quality_skill`, half the tool's rank, and the machine's `quality`;
- **down** by active effects' `quality_decline` and twice the degradation.

Fractions of a step are rounded at random.

Items get the props `resource`, `quality`, `purity` (0-100, from the resource's range, the same shift and degradation) and `source` (the deposit), plus `contaminated` when it applies. With the equipment system, the tier's `gear` quality becomes the item's own quality, which recipes already use. A quality can also give a different prototype (`items`). Quality changes crafting only where content says so.

Contamination happens at its `chance`, raised by environment conditions where the deposit is (`conditions: {polluted: 0.5}`). It lowers purity and may give another prototype.

Processing (`refines_to`, `recipe`) is shown to players and left to the existing crafting system. There is no second crafting framework.

## Tools

Tools are equipment-system tools with tags ([EQUIPMENT.md](EQUIPMENT.md)), and an `extraction` part:

```json
"gear": {"category": "tool", "durability": 120, "quality": "fine",
         "tool": {"tags": ["pick"], "wear": 1, "bonus": 0,
                  "extraction": {"power": 1.2, "speed": 1.0, "efficiency": 1.1, "max_yield": 5,
                                 "activities": ["mining"], "resources": [], "categories": ["ore", "stone"],
                                 "costs": {"fuel": 2}, "requires": {...}}}}
```

An activity's `tools` are the tags it needs. A resource's `tools` are tags every tool used on it must have. `held: true` wants the tool equipped.

- **Mounted and vehicle equipment.** A mount's equipment counts for activities with `mounted: true`. A vehicle's counts for activities with `vehicle: true`, and only while the vehicle is operational.
- **Costs and skill.** A tool's `costs` are spent from the RPG resources of whatever holds it, such as a vehicle's fuel. A vehicle's or mount's own statistic is used for its equipment when it has one.
- **Wear.** Each cycle wears the tool it used by the activity's `wear` × the tool's extraction `wear` (else its ordinary tool `wear`), through the equipment system's durability, so broken tools stop counting.

Without the equipment system, a prototype's `gear.tool` still names a tool's tags.

## Machines

```ruby
extraction_machine :steam_drill, name: "Steam drill", items: %w[wilds:drill], activity: :mining, categories: %w[ore],
                   rate: 12, storage: 60, fuel: { item: "wilds:coal", per_hour: 2, capacity: 10 },
                   cost: { amount: 1, currency: :gold }, install: { requires: {...}, consumes: { "wilds:bolts" => 4 } },
                   wear: 5, durability: 300, repair: { "wilds:scrap" => 3 }, quality: 0, skill: 20
```

A machine is an item, one of its definition's prototypes, standing by a deposit. Running one goes like this:

1. **Install.** `machine install drill [on <deposit>]` checks access and the install requirements, and spends its consumables. The deposit must allow machines (`machines: true`, the default).
2. **Fuel and start.** `machine refuel`, then `machine start`.
3. **Run.** While it runs, it takes up to `rate` units an hour into its own store. It stops by itself at the first of these:
   - its storage is full;
   - its fuel (`per_hour`) is used up;
   - its durability (`wear` an hour) is used up;
   - the deposit runs out;
   - its owner's running cost can't be paid;
   - the world forbids extraction there;
   - it is moved away.
4. **Collect.** `machine collect` hands over what it holds, through the same delivery as players. `machine repair`, `machine stop` and `machine uninstall` do what they say.

Running machines count toward the deposit's extractor limit. Production comes out of the deposit as it is stored.

**Exact accounting.** Nothing is rounded between settlements, so the result is the same whether a machine is worked out every tick, at every status check, or once after a restart or hot reboot:

- part-made units carry over (`cycle`);
- running costs build up as a fraction (`owed`) and are paid a whole coin at a time;
- per-cycle deposit fees are charged per hour of running (`fee_h`);
- fuel and durability are kept exactly.

A machine runs only until its storage fills or its deposit runs out. However long ago that was, the time after it costs no fuel, wear or money: a settlement after a long downtime charges up to the moment it would have stopped.

Nothing runs on credit. A stretch of running is produced only if its costs, and any fee per unit taken, can be paid, including the part of the next coin already run up. Otherwise the machine stops with nothing made and no fuel or wear spent. Without currencies in the world, costs and fees are free.

**Checked while it runs.** Every settlement checks again, for the machine's owner (online, or as saved when offline):

- the world's rules;
- the deposit's access: public, owners, licences, rules;
- the environment;
- any system's `:before_extract`, which carries `machine:`.

A licence lost, a deposit changing hands or a claim made stops the machine, keeping what it has made. Starting it again checks the same.

**The machine's own state** is its durability, fuel, unpaid costs, part-made units and total produced. It survives being uninstalled and installed again, on the same deposit or another, so reinstalling never repairs or refuels. Only the installer (or staff) may install it again. Repairs work it out first and still need their parts.

A machine's state lives on the item: deposit, running, fuel, durability, owner and store. It is saved with the item. Nothing ticks per machine. One task every `machine_tick` seconds works out the running machines, and only while any run. Looking at a machine works it out too. After a restart, running machines carry on, and the time they were down counts only with `downtime_regen`.

Construction and utility systems can drive machines through the API and its events:

- `install_machine`, `start_machine`, `stop_machine`, `refuel_machine`, `collect_machine` and `machine_status`;
- `:machine_installed`, `:machine_started`, `:machine_stopped` and the other `:machine_*` events.

Manual extraction needs none of it.

## Discovery

| Visibility | Who sees it |
|---|---|
| `visible` | everyone |
| `hidden` | whoever found it: by surveying or prospecting (default methods), or its `discovery.methods` |
| `concealed` | only its discovery's methods, tools, flags, maps and people |

```ruby
discovery: { difficulty: 40, methods: %w[prospecting tracking], tools: %w[detector], flags: %w[mineral_sense],
             requires: {...}, message: "You find a pocket of gems!" }
```

Discovery comes from several sources:

- **Activities.** A `survey` or `prospect` activity's cycle tries to find what its methods allow. The chance is `0.5 + (skill + tool bonus − difficulty)/100`, halved for a survey, between 5% and 95%.
- **Tools and flags.** Carrying a tool with one of `tools`, or having one of `flags` (a detection ability), shows the deposit at once.
- **Maps and research.** An item prototype's `reveals` (`{"deposits": [...], "types": [...], "areas": [...]}`) shows what it names when studied (`deposits study map`).
- **NPCs and other systems.** `api.extraction.reveal(character, deposit, by: "npc")`, for example from a dialogue's world action.

What a character knows is theirs (private, persisted). `deposits share <deposit>` tells their party (`policy share: party`). A faction system can do the same with `:deposit_discovered` (scope) and `api.extraction.reveal`.

A **survey** gives each deposit's amount in words (plentiful, ample, modest, scarce, nearly worked out) and a range. The range narrows with the policy's `estimate_skill` statistic and is exact from 100. Asking again gives the same judgement. Hidden deposits appear nowhere for those who haven't found them: not in listings, commands, GMCP or surveys.

## Ownership and access

The checks run in this order, and none is skipped for owners:

1. **The world.** The room's `no_extraction` flag or restriction, or an `"extraction": false` rule from its area or zone.
2. **The deposit's `access` spec** (public by default):

   | Key | Who it lets in |
   |---|---|
   | `public: false` | only owners, and whoever the rest of the spec names |
   | `owners` | these character names (and the deposit's `owner`, if it is `c:<id>`) |
   | `characters`, `accounts`, `flags`, `props`, `standing`, `role` | as they say |
   | `license` | carrying that prototype (a licence item), or having that flag |
   | `rules` | each named `extraction_access_rule` says yes (or why not): claims, territory, faction control |
   | `any` | one of several specs |

3. **Any system's `:before_extract` handler** may refuse with a reason: territorial claims, property, war.

Staff (the policy's `staff_role`) pass step 2 but never step 1.

`owner` is `c:<character id>` (character-owned), `npc:<prototype>` (NPC-controlled: use a licence or a rule) or `org:<name>` (with props or standing).

A `fee` (`{amount, currency, per: unit|cycle, to}`) is paid to the owner, or leaves the economy. Owners and staff don't pay.

*(1.0.0)* Other systems charge on what is taken too: `extraction.register_fee_source(:name) { |character, deposit, units, room, machine| [[amount, currency, payee, sink, label], ...] }`. Their charges are checked and paid with the per-unit fee, in the same transaction as the delivery, and with a machine's running costs. Territories' royalties work this way ([TERRITORY.md](TERRITORY.md#resource-rights)). A machine that a `:before_extract` handler would stop (a territory's policy) doesn't start either.

- **Per unit:** checked before delivery, and charged for exactly what was taken. Delivery, the fee and the deposit are one transaction, an economy unit: the items are made and handed over (stacks of several, or several separate items; what stacks joins a stack only once paid, what doesn't stays separate), then the fee is charged. If it can't be paid, every item made for it is destroyed, wherever it went (hands, a container, the ground), the stacks the character already had keep their quantities, the money is as it was, the deposit isn't touched, and the character is told why.
- **Per cycle:** charged when the cycle begins.

## Environmental effects

```ruby
effects: [{ below: 0.3, condition: "deforested", scope: :room, intensity: 60, clear_above: 0.6, quality_decline: 1,
            message: "The grove is thinned to stumps." }]
```

When a deposit falls below `below`, its effect sets an environment condition on the room (or the area). Examples are deforested, polluted, dry or muddy: the names are content's. The effect may lower quality while it lasts, and it clears once the deposit is back above `clear_above` (default: twice `below`).

These conditions are ordinary environment conditions. Other deposits' `regen.conditions` and `environment` can depend on them, so water can be fouled by pollution, or quality can drop in deforested woods.

Recovery and restoration work two ways:

- **Regrowth.** It heals degradation and lifts the deposit back over the threshold.
- **Restoring activities.** These add `restores` units, heal degradation, and need `restorable` or the `assisted` model. Replanting a grove is one.

`extraction_policy degradation:` is the degradation per share of capacity taken (0: none). All of this is optional: without `effects` and with degradation 0, nothing changes.

## Inventory and economy

Outputs are ordinary items, made from the resource's prototype and handed over through `World#transfer`. That means every inventory rule applies: carrying volume, containers, stack limits, bound and unique items. Stacks are the equipment system's.

What can't be carried follows the policy's `overflow`:

| `overflow` | What happens |
|---|---|
| `drop` | on the ground where the character stands |
| `container` | into a container they carry, else the ground |
| `refuse` | not taken: it stays in the deposit |

A deposit always loses exactly the units delivered or dropped, never more, never less.

Outputs are sold, traded, crafted and priced like any other items. Fees go through the economy's ledger. `advance` progresses a statistic. `:resource_extracted` lets an advancement or reward system grant more.

## Persistence and exploits

Deposit states are written to `extraction/deposits/<area>.json`. Object deposits are kept in `_objects`.

Each change is queued into the world's next snapshot (`World#queue_write`). So a deposit's quantity is written in the same transaction as the items taken from it and the character carrying them, and a failed snapshot is queued again whole. What characters know, and their project, go to `extraction/people/<id>.json` the same way, and machines' state is saved with their items.

| Exploit | Prevented by |
|---|---|
| **Duplication** | units are made only as they come out of the deposit, in the same tick and snapshot |
| **Over-extraction** | every take is capped at what is left, worked out at that moment; the game loop is single-threaded, and the extractor limit counts everyone |
| **Negative quantities** | never below zero |
| **Restart regeneration** | regrowth is wall-clock time, saved and counted once; a clock that goes back gives nothing; `downtime_regen: false` doesn't count downtime; a restart doesn't reset a deposit |
| **Disconnection** | logging out or going link-dead ends the project with nothing delivered; after a crash, the project is dropped at the next login. After a hot reboot it carries on for the time it had left (its costs were paid) |
| **Machines** | never beyond the deposit, their storage or their fuel |
| **Overflow** | `refuse` takes nothing; `drop` and `container` take what they place |

There are no per-deposit or per-machine timers. Projects have one timer each while they run, and running machines share one.

## Commands

| Command | Use |
|---|---|
| `deposits` (and `resources here`) | the deposits you know of here, and roughly how much they hold |
| `deposits inspect <deposit>` (and `inspect deposit <deposit>`) | one deposit: resources, kind, regrowth, owner, fee, access |
| `deposits share <deposit>`, `deposits study <item>` | tell your party; learn what a map shows |
| `mine`, `chop`, `quarry`, `fish`, `gather`, `salvage`, `replant`, `survey`, `prospect` | the pack's activities (content-defined: any name) |
| `extract <deposit> [with <activity>] [x<times>]` | whatever activity suits it |
| `extraction [status \| stop]`, `stop` | what you are doing; stop |
| `machine install\|start\|stop\|refuel\|repair\|collect\|status\|uninstall <machine> [on <deposit>]` | machines |
| `depositadmin list\|info\|set\|reset\|refill\|exhaust\|clear\|reveal\|log` | staff (admin), logged |

Some names are shared with existing commands, and each keeps its old meaning:

- **Activity commands** are registered over a command of the same name. The 0.9.0 `gather`, and the equipment system's `salvage` for items, keep what isn't about deposits.
- **`resources`** stays the RPG resources command. `resources here` (and `resources inspect|share|study`) come here.
- **`inspect`** keeps its meaning. `inspect deposit` is added.

## Configuration

```yaml
extraction:
  enabled: true
  commands: {}   # rename: {resources: nodes, extract: work, machine: rig}
  aliases: {}    # add: {resources: [res]}
```

The policy (`extraction_policy`, or the `extraction_policy` record `default`):

| Group | Settings (defaults) |
|---|---|
| Delivery | `overflow` drop, `max_items` 50 |
| Regeneration | `downtime_regen` true, `max_elapsed_hours` 8760 |
| Machines | `machine_tick` 60 |
| Outcomes | `base_chance` 0.75, `min_chance` 0.05, `max_chance` 0.98, `crit_chance` 0.05, `crit_multiplier` 2, `skill_yield` 1, `quality_skill` 50 |
| Wear on deposits | `degradation` 0 |
| Surveying | `estimate_skill` none, `estimate_error` 0.5 |
| Sharing and knowledge | `share` party, `knowledge` 2000 |
| Staff and protocol | `staff_role` admin, `protocol` true, `log_size` 2000 |
| Default cycle time | `seconds` 5 |

## Script API

`api.extraction` is the system. Its methods, by purpose:

| Purpose | Methods |
|---|---|
| Deposits | `deposit(id)`, `deposits_here(room)`, `quantity(id)`, `withdraw(id, units, by:)`, `restore(id, units, by:)` |
| Knowledge | `reveal(character, deposit, by:)`, `known?(character, deposit)`, `estimate(character, deposit)` |
| Projects | `begin_activity(character, activity, words)`, `stop_project(character)` |
| Machines | `install_machine`, `start_machine`, `stop_machine`, `refuel_machine`, `collect_machine`, `machine_status` |
| Monitoring and simulation | `monitor(area:)`, `simulate(...)` |
| Staff | `admin(by, id, action, value)` |
| Statistics | `stats_h` |

Pack hooks:

- `extraction_access_rule(:id) { |character, deposit, api| }`
- `extraction_formula(:id) { |values, api| }`
- `regen_rule(:id) { |deposit, room, api| }`

## Events

| Event | Data |
|---|---|
| `extraction_started`, `extraction_stopped` | character, activity, deposit, cycles; reason (done, stopped, interrupted, disconnected, failed, hazard) |
| `before_extract` (cancellable) | character, deposit, activity, room |
| `resource_extracted` | character, deposit, resource, category, amount, quality, purity, contaminated, activity, items |
| `extraction_failed` | character, activity, deposit, resource |
| `rare_extraction` | character, deposit, resource, item, amount |
| `extraction_hazard` | character, deposit, resource, hazard |
| `deposit_low`, `deposit_depleted`, `deposit_exhausted` | deposit, quantity / by |
| `deposit_regenerated` | deposit, amount, quantity (when it is full again) |
| `deposit_restored` | character, deposit, amount |
| `deposit_environment_changed` | deposit, effect, on |
| `deposit_discovered` | character, deposit, by, scope |
| `deposit_shared`, `deposits_studied`, `area_surveyed` | character, deposit(s), scope, found |
| `machine_installed`, `machine_uninstalled`, `machine_started`, `machine_stopped`, `machine_refueled`, `machine_repaired`, `machine_collected` | machine, deposit, character, reason, amount |
| `extraction_admin` | by, action, deposit |

## GMCP

| Package | Sent | Holds |
|---|---|---|
| `Extraction.Status` | when a project starts, cycles and stops | `active`, `activity`, `name`, `deposit`, `cycle`, `cycles`, `remaining` (seconds) |
| `Extraction.Deposits` | on entering a room and on discovery | `room`, `deposits` (`id`, `name`, `amount` in words); only what the character can see |

## Studio

The **Extraction** tab has four views. (The **Resources** tab is the RPG resources designer.)

- **Definitions.** Categories, qualities, resources, activities, deposit types, deposits, machines and the policy, as global records. They are edited through the geography draft, with drafts, publishing, rollback and validation. Live and draft are shown side by side with their problems.
- **Monitor.** Every deposit's live state, worked out to now: amount, share, regrowth, kind, effects, who is working it, and the totals taken and regrown. There is also consumption and regeneration by resource, and the running machines.
- **Yield simulator.** An activity on a deposit or deposit type at a given skill, tool power, efficiency, rank and speed, over many cycles. It shows successes, criticals, units a cycle and an hour, the quality spread and the cycles until empty. Nothing is touched.
- **Administration** (admins). Set, reset, refill, exhaust or clear a deposit's effects, and read the log. Every change is audited.

The **room inspector** lists the room's deposits with their live amounts. Its builders place new ones there as their area's own records ("+ Place deposit"), published with the area.

Routes:

| Route | Who |
|---|---|
| `GET /api/extraction/defs`, `GET /api/extraction/deposits`, `GET /api/extraction/room`, `POST /api/extraction/simulate` | builders |
| `GET /api/extraction/log`, `POST /api/extraction/admin` | admins |

Records go through the usual record routes.

## Tests

| File | Covers |
|---|---|
| `test/integration/test_extraction.rb` | dormancy, and the 0.9.0 `gather` untouched; delivery and exact accounting; shared deposits; simultaneous finishes; extractor limits; tools, requirements, costs and wear; bait; interruption by moving, fights and disconnection; hot reboots and crashes; overflow; licences, fees, owners, access rules, `before_extract` and world rules; concealed and hidden deposits, prospecting, maps and party sharing; estimates; deforestation and replanting; mounted and vehicle equipment; configurable commands |
| `test/integration/test_extraction_regen.rb` | every regeneration model; nonrenewable, exhaustible and delayed deposits; no timers per deposit; restarts, downtime and clocks that go back; deposits and items in one snapshot; machines (fuel, storage, deposit limits, restarts); the Studio API; area-record deposits; 5,000 deposits |
| `test/integration/test_extraction_studio.rb` | the tab and the room inspector in the real front end |
| `test/integration/test_extraction_hardening.rb` | machines' fractions and costs at normal scheduler intervals, status checks, restarts and hot reboots; revoked licences, ownership changes, claims and offline owners; per-unit fees for machines; nothing on credit; one resource and one tool per cycle on mixed deposits; lost tools; reinstallation |

The protections were mutation-checked: removing each makes a test fail.
