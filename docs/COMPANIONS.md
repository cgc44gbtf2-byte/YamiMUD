# Companions, pets and summons

One framework (0.26.0) for every kind of companion:

- pets, wild beasts, familiars;
- summons, spirits, undead servants;
- constructs, golems, robots, drones;
- mercenaries, recruited and rescued NPCs;
- rideable companions.

Everything about them is data: content packs declare definitions (`Companions::PackDSL`) and builders refine them as global records in the Studio. The system is genre-neutral and classless: templates describe a kind of companion and can inherit from one another, but nothing about a companion is fixed by its template after it exists.

Without definitions the system is dormant: no event subscriptions, no timers, no combat extension, and the commands answer "There are no companions in this world." Load the example pack after the packs it uses:

```yaml
game:
  content_packs: [example, worldkit, rpg, resources, equipment, combat, appearance, vehicles, economy, companions]
```

## Contents

- [Architecture](#architecture)
- [Companion data](#companion-data)
- [Definitions](#definitions)
- [Acquisition](#acquisition)
- [Ownership and limits](#ownership-and-limits)
- [Care](#care)
- [Personality](#personality)
- [Bond](#bond)
- [Progression](#progression)
- [Abilities](#abilities)
- [Evolution, rebirth and ascension](#evolution-rebirth-and-ascension)
- [Fusion, augmentation and breeding](#fusion-augmentation-and-breeding)
- [Behaviour and commands](#behaviour-and-commands)
- [Combat](#combat)
- [Defeat and recovery](#defeat-and-recovery)
- [Summoning](#summoning)
- [Synchronization](#synchronization)
- [Mounts](#mounts)
- [Appearance](#appearance)
- [Storage, logout and restarts](#storage-logout-and-restarts)
- [Transactions and events](#transactions-and-events)
- [GMCP](#gmcp)
- [Commands](#commands)
- [Studio](#studio)
- [Performance](#performance)
- [Tests](#tests)
- [Limitations](#limitations)

## Architecture

A companion is an ordinary world entity: an NPC (`Mobile`) or, for a rideable one, an NPC with a vehicle spec. It has no shadow object and no copy on its owner. What makes it a companion is its **companion data**, saved with the entity like its combat, vehicle and appearance data.

The framework reuses the existing systems and adds none that compete with them:

| Concern | Whose |
|---|---|
| Statistics and modifiers | the RPG library (the eight default statistics; there is no luck) |
| Health, energy, upkeep | the resource system |
| Equipment and body slots | the gear system (body layouts) |
| Fighting, sides, rewards, defeat | the combat system, through a combat extension (`Companions::CombatLink`) |
| Riding | the vehicle system's mounts and ownership |
| Looks, effects, summon and dismiss lines | the appearance and effects systems (props, flags, template effects, `entity_summoned` / `entity_dismissed`) |
| Prices, wages, fees, consumed items | the economy's units (`atomic`, `charge`, `set_aside`, rollback) |
| Requirements | `Gear::Conditions` plus companion keys |
| Formulas (experience curves) | `Gear::Formula` |

`Companions::System` (`engine.companions`) is split into one module per responsibility under `lib/yamimud/companions/`:

| File | |
|---|---|
| `schema.rb`, `registry.rb`, `dsl.rb` | definitions, records, validation, inheritance, pack DSL |
| `core.rb` | the owner index, requirements, costs, guarded changes, timers, events, derived state |
| `ownership.rb` | owners, limits, transfers, release, temporary control, binding |
| `acquisition.rb` | taming, capture, eggs, buying, building, recruiting, contracts and wages, grants |
| `care.rb`, `bonding.rb` | needs, feeding and tending; bond and milestones |
| `progression.rb` | experience, levels, growth, training, abilities, mastery, the modifiers it adds up to |
| `evolution.rb` | evolution, rebirth, ascension, fusion, augmentation, breeding |
| `behavior.rb` | modes, obedience, following, attack and assist, scouting, patrols, guarding |
| `summoning.rb`, `synchronization.rb`, `recovery.rb`, `storage.rb` | as named |
| `protocol.rb` | Companion.* GMCP |
| `combat_link.rb` | the combat extension |
| `system.rb` | lifecycle and event subscriptions |

Everything is driven by events and per-companion timers that exist only while something is pending (a summon's expiry, a recovery, a wage, a patrol). Nothing loops over companions, and idle companions cost nothing. See [Performance](#performance).

## Companion data

`entity.companion_data` is saved as `"companion"` in the entity's JSON (NPCs and vehicles). Short keys:

| Key | |
|---|---|
| `t` | template |
| `o`, `on` | owner id and name |
| `s` | status: `active`, `stowed`, `stored`, `recovering`, `dead` |
| `m`, `f` | mode; following |
| `p` | personality |
| `lvl`, `xp`, `gl`, `gbm` | level; experience; growth gained per statistic; rebirth growth bonus |
| `ab`, `mu` | learned abilities; uses per ability (mastery) |
| `bd`, `bm` | bond; milestones reached |
| `cr` | care: `{need => [value, time]}` |
| `ev`, `evp` | evolutions taken; the forms before them |
| `rb`, `as`, `aug` | rebirths; ascension tier; augmentations |
| `tmp` | a summon: `{id, until}` |
| `sync` | a synchronization: `{id, until, flags}` |
| `rec` | recovery: `{at, until}` or `{needs: true}` |
| `store` | storage: `{id, since}` |
| `tr`, `tl` | training sessions per statistic; last session |
| `gen`, `parents`, `bc` | generation; parents; breeding cooldown |
| `wage` | a contract: `{cur, n, every, next}` |
| `ctl` | temporary control: `{id, until}` |
| `bound`, `nm`, `away`, `waiting`, `h` | bound; renamed; stowed at logout; waiting for room; ownership history (last 20) |

What is derived from it is never saved separately; it is recomputed when the companion changes and at every boot:

- the `companion` flag and the `owner`, `bond`, `stage` and template props appearance conditions read;
- its `combat_behavior`, from its mode or, when autonomous, its personality;
- its body `layout`;
- the modifiers its abilities, mastery, milestones, evolutions, rebirths, ascension and augmentations give (transient modifiers, category `companion`);
- mount ownership.

Ids are entity ids: stable across saves and restarts. A companion is never copied. A companion's owner keeps no list: the index of who owns what is built from the world at boot.

## Definitions

Every kind has a DSL method (`companion_<kind>`), `configure_companion_<kind>` and `remove_companion_<kind>`. Each kind is also a global record type (`companion_<kind>`) that builders edit in the Studio: records add, change (merged over the pack's) or disable definitions. `companion_policy` is one record, `default`.

| Kind | What it says |
|---|---|
| `companion_category` | `capacity` (a group with its own active limit), `max_owned`, `max_active`, `recovery`, `storage`, `temporary`, `transferable`, `breedable`, `telepathic` (can be called from afar) |
| `companion_template` | `inherits`, `category`, `species` (which creatures become it), `proto`, `stats` (fixed or `[min, max]`), `growth`, `personalities`, `abilities`, `starting`, `ability_slots`, `learn`, `care`, `behavior`, `modes`, `bond`, `rebirth`, `ascension`, `bind`, `transferable`, `acquire`, `mount`, `fx`, `appearance`, `layout`, `levels` (`{curve, max}`), `props`, `recovery` |
| `companion_acquisition` | `method` (tame, capture, hatch, purchase, quest, contract, summon, craft, manufacture, recruit, rescue, breed, admin), `templates`, `targets`, `requires`, `target_requires`, `costs`, `tools`, `bait`, `trust` (`{gain, needed}`), `chance`, `skill` (`{stat: weight}`), `duration`, `interrupt`, `failure`, `npcs`, `retain`, `egg`, `incubation`, `station`, `environment`, `wage` |
| `companion_personality` | `obey`, `combat_behavior`, `follow`, `assist`, `foods` (favourites) |
| `companion_growth` | `mode` (fixed or random), `per_level`, `affinity`, `training`, `train_limit`, `cap`, `diminish` (`{above, factor}`), `rule` |
| `companion_care` | `max`, `decay` (per hour), `foods`, `tags`, `restore`, `low`, `obey`, `bond_loss` (per hour low), `offline`, `npcs`, `costs` |
| `companion_bond` | `max`, `milestones` (`{at: {name, unlocks: {abilities, modes, mods, sync}, message}}`), `gains`, `losses`, `obey` |
| `companion_ability` | `kind` (active, passive, cooperative), `action` (a combat action), `mods`, `requires`, `slots`, `learn` (`{level, bond, auto}`), `mastery` (`[{uses, name, mods}]`) |
| `companion_evolution` | `from`, `to`, `requires`, `costs`, `npcs`, `reversible`, `mods`, `grants` |
| `companion_rebirth` | `kind` (rebirth or ascension), `requires`, `costs`, `resets`, `retain`, `growth_bonus`, `max`, `mods`, `fx` |
| `companion_fusion` | `kind` (fusion or augmentation), `sources`, `result`, `item`, `requires`, `costs`, `chance`, `failure` (keep, lose_item, lose_one, lose_all), `inherit`, `mods`, `max`, `fx` |
| `companion_breeding` | `templates`, `result`, `egg`, `incubation`, `cooldown`, `requires`, `costs`, `inherit`, `mutation`, `max_generation` |
| `companion_summon` | `template`, `duration`, `upkeep` (`{resource, amount, every}`), `costs`, `requires`, `environment`, `max`, `persistent` |
| `companion_sync` | `templates`, `requires`, `bond`, `duration`, `cooldown`, `costs`, `owner_mods`, `companion_mods`, `senses`, `share_damage` |
| `companion_recovery` | `outcome` (incapacitate, retreat, dismiss, injury, death, recall, reconstruct, terminate), `delay`, `npcs`, `items`, `station`, `costs`, `health`, `bond_loss`, `permanent` |
| `companion_storage` | `rooms`, `npcs`, `hold`, `categories`, `capacity`, `fee` (per day), `care` |
| `companion_policy` | `enabled`, `max_owned`, `max_active` (per capacity group), `limbo`, `obey`, `control_stats`, `command_cooldown`, `kill_xp`, `levels`, `shared_account`, `offer_seconds`, `scout_seconds`, `patrol_seconds`, `max_eggs`, `protocol_interval`, `bond_time`, `max_summons` |

**Costs** are `{money: {currency: n}, items: [{proto, qty}], resources: {resource: n}}`.

**Requirements** are condition objects. Companion keys: `level`, `bond`, `bond_milestone`, `template`, `category`, `stage`, `ascension`, `rebirths`, `evolved`, `ability`, `companion_stat`, `trust`, `health_below`, `health_above`, `wild`, `species`, `owned_by_actor`. Pack conditions (`companion_condition`) can be named too. Everything else is `Gear::Conditions`: statistics, ranks, resources, flags, props, factions, quests, terrain, room flags, time and more. `all`, `any` and `not` nest.

**Templates** inherit: a child takes its parent's fields and replaces those it names. `stats`, `props`, `appearance` and `levels` are merged key by key. Loops and unknown parents are reported, and the template is left out.

**Validation:** shapes (ranges, costs, modifiers, formulas, milestones), references between kinds, inheritance and per-kind rules. A pack with problems fails to load (`strict_content`). A bad Studio record is reported and only that definition is left out.

**Hooks** (trusted pack code; builders never run code):

```ruby
companion_growth_rule(:wild) { |companion, stat, level, api| gain }  # for growth "rule" and custom curves
companion_condition(:full_moon) { |companion, actor, api| true }     # a requirement key
```

## Acquisition

Every acquisition is one economy unit. Costs, consumed bait, tools, eggs and items, the spawned entity and its companion data stand or fall together. Its events follow the commit.

- **Taming** (`tame <creature>`): an attempt takes `duration` seconds and offers one `bait` item each time. Moving, fighting or being hurt interrupts it (`interrupt`). Success (`chance`, plus `skill` weights times the tamer's statistics, plus the creature's own `tame_bias` prop) adds `trust.gain`; at `trust.needed` the creature is the tamer's. A failure does what `failure` says (trust lost, a message, the creature turns hostile). Trust is per tamer and per creature.
- **Capture** (`capture <creature>`): the same, with `tools` (consumed unless `retain`) and usually a `target_requires` such as `health_below`.
- **Hatching** (`hatch <egg>`): the first use starts incubation (whoever carries it keeps it warm; at most `max_eggs`). When the time has come the egg is consumed and the companion is born in one unit, so an egg hatches exactly once. Eggs from breeding carry their lineage and statistics.
- **Buying, crafting, manufacturing** (`companion offers`, `companion buy <kind>`): where an acquisition's `npcs` are present, or at a room flagged with its `station`. Money goes to a seller with its own account, or out of the economy.
- **Recruiting, contracts, rescue** (`companion recruit <someone>`): an NPC joins as it is. A contract's `wage` is charged every `every` seconds from its owner's purse while they are in the world; unpaid, the hireling leaves.
- **Quests, scripts, staff:** `engine.companions.grant!(owner, template, source:)`, and `companionadmin grant`.
- **Summoning, breeding:** below.

A tamed or recruited NPC is released from its reset: the reset may make another, and never reclaims it.

## Ownership and limits

- **One capacity check** (`capacity_after`) for every operation. It looks at what the owner would hold *after* it: companions gained, companions lost and companions that stay but change (form, or being with them). A limit is broken only if the final state is over it and worse than now, so:
  - taking a stabled companion out counts its being with you, not owning it again;
  - evolving into another group counts the same companion in its new group, once;
  - devolving and fusing check the group they end in (a fusion frees its sources' places first);
  - an owner already over a limit because the policy changed can still do what doesn't add to it;
  - a dead companion that can be brought back still holds its place (permanent death destroys it), so it can't be replaced and then resurrected past the limit; restoring it is checked before anything changes.
- `max_owned` (policy, and per category) limits how many a character keeps.
- `max_active` limits how many are with them at once, **per capacity group** (a category's `capacity`, else its id). Combat pets, mounts, familiars, summons, constructs and hirelings each have their own group.
- Summons have their own limit too (`max_summons`, and a summon's `max`).
- A companion returning (from recovery, at login, from storage) when there is no room waits, stowed. `companion active <name>` calls it when there is room.
- **Transfers:** `companion give <name> <player> [price currency]` offers it, and `companion accept` takes it in one unit (price and owner). Bound, summoned, fighting and non-transferable companions can't change hands. Everything is checked when it is offered and again inside the unit when it is accepted: the giver still owns it, both are in the world and in the same room, it can still change hands, and the taker has room. A change of hands ends any synchronization on the old owner first.
- **Temporary control:** `companion lend <name> <player> <minutes>` (or `control!` from scripts). The borrower may command it: modes, following, attacking, guarding, scouting, patrols, feeding. Everything permanent is its owner's alone (`require_owner!`, in the system and in the commands):
  - renaming, equipping and unequipping, learning and forgetting;
  - evolving and devolving, rebirth, ascension, synchronization, training;
  - storing and retrieving, restoring, dismissing;
  - giving, lending, releasing, fusing, augmenting, breeding.
  A borrower who tries is told it isn't theirs.
- **Binding:** templates with `bind` are bound from the start (`bind!` binds others).
- **Release:** `companion release <name> confirm` makes it an ordinary NPC again: flags, props, every companion modifier (abilities, mastery, milestones, evolution, rebirth, ascension, augmentation, synchronization) and mount ownership go, at once, so its statistics are the same before and after a restart; its AI resumes; a summon ends. If the unit it is part of fails, all of it comes back.
- `shared_account: true` lets characters of the same account command each other's companions.
- Every change of hands is kept in the companion's history.

## Care

Care is optional: a template lists its needs (`care`), or has none. A need is a value and the time it was set. It is worked out when read, at `decay` per hour; slower while the owner is away (`offline`) or stabled (the storage's `care`). Nothing ticks.

- A need below `low` lowers obedience (`obey`) and costs bond for the hours it stayed low (settled when the owner acts).
- Feeding (`companion feed`, or `feed <companion> <item>`) consumes an item matching the need's `foods` or `tags` and restores `restore` (or the item's `nourish` prop). A personality's favourite foods build more bond.
- Tending (`companion tend`) by a need's `npcs` restores fully, for its `costs`.

## Personality

A personality (one of the template's, at random, or given) changes:

- obedience;
- whether the companion follows from the start (`follow: false`). A following companion keeps up whether its owner walks or rides a mount or vehicle through the exit (not when the owner is inside a vehicle's own rooms);
- whether it joins fights (`assist`);
- how it fights when left to itself (`combat_behavior`, used in the `autonomous` mode);
- its favourite foods.

## Bond

Bond rises with feeding, favourite foods, training, fighting, victories, commands obeyed and time together (`gains`, per event; time per hour, times `bond_time`). It falls with defeat and neglect (`losses`, care `bond_loss`). Each milestone is reached once and keeps what it unlocked, even if bond falls again:

- abilities;
- modes;
- synchronization (`sync: true`: synchronization then needs the milestone);
- declared modifiers.

Bond never becomes statistics by itself: only modifiers a milestone declares apply. It weighs on obedience (`obey` × bond / max).

## Progression

All of it is optional.

- **Levels** follow an experience curve (any `Gear::Formula`; the policy's, or the template's `levels`) up to a `max`. Experience comes from fights (`kill_xp`, once per defeat), training and scripts (`add_xp!`).
- **Growth** on each level: a profile's `per_level` amounts (`fixed`) or rolls in a range (`random`), times `affinity` and the rebirth growth bonus, up to `cap`.
- **Training** (`companion train <name> <statistic>`) raises a statistic by the profile's `training` amount:
  - less after `diminish.above` sessions;
  - never more than `train_limit` sessions;
  - one session a minute, and not while a need is low.
- **Mastery:** each use of an ability's combat action counts. Tiers (`mastery`) add their modifiers.

## Abilities

Learned abilities take `slots` out of the template's `ability_slots`.

| Kind | What it does |
|---|---|
| active | its combat action is added to the companion's actions; the combat AI chooses among them |
| cooperative | the same, only while its owner is beside it |
| passive | its modifiers apply |

Abilities come from:

- the template's `starting` list;
- learning (`companion learn`), within `learn` requirements and slots;
- by themselves at a level (`learn.auto`);
- bond milestones;
- evolutions (`grants`).

`companion forget` frees a slot. Ordered attacks can name one: `companion attack wolf bandit with rending bite`.

## Evolution, rebirth and ascension

**Evolution** (`companion evolve <name> [form]`) is branching: every evolution `from` the companion's template is listed with what it still needs. A form is named by the evolution's id or name or the new form's name; one it can't take is refused with the list of those it can (1.0.13: never another form in its place). Evolving is one unit:

- costs are paid;
- the template changes (and with it, if the new template names them, the prototype, name, description, layout and appearance template);
- the new form's statistics replace the old form's where it names them, and growth earned is kept;
- abilities are granted;
- equipment the new body has no slot for comes off into its inventory.

A `reversible` evolution can be undone (`companion evolve <name> revert`).

**Rebirth** (`companion rebirth <name> confirm`) takes a companion back to level 1:

- it keeps `retain` of the growth it earned;
- it grows faster from then on (`growth_bonus` per rebirth);
- it may reset abilities, training, mastery or bond (`resets`);
- each rebirth adds `mods`.

**Ascension** (`companion ascend <name> confirm`) adds a tier, up to `max`, with its `mods` per tier.

Both ask for confirmation.

## Fusion, augmentation and breeding

**Fusion** (`companion fuse <a> <b> confirm`) consumes two (up to `max`) different companions (the same one can't be named twice) of its `sources` templates and makes one of its `result`, in one unit. The result inherits a share of the growth, the abilities and part of the bond, as `inherit` says. A failed roll does what `failure` says; the default keeps both.

**Augmentation** (`companion augment <name> <item>`) consumes an item for permanent modifiers, at most `max` times per kind.

**Breeding** (`companion breed <a> <b>`):

- both parents must belong to the owner, be with them, be `breedable` and be rested (`cooldown`);
- the generation (one more than the elder parent's) must be within `max_generation`;
- the young inherit a share of their parents' growth and some of their abilities, with an occasional `mutation`;
- an `egg` breeding gives an egg that carries all of that; a live birth needs room for the young.

## Behaviour and commands

| Mode | In a fight |
|---|---|
| `passive` | never fights |
| `defensive` | defends its owner |
| `aggressive` | joins its owner's attacks |
| `protective` | defends, close |
| `support` | defends, close |
| `autonomous` | fights its own way (its personality) |
| `manual` | only when ordered |
| `guard` | holds a place and defends |
| `scout` | sent ahead (below) |
| `patrol` | walks the rooms around where it was told |

A template can limit its modes, and bond milestones can unlock more.

**Obedience** is the chance an order is followed:

- the policy base, plus the personality;
- plus the bond's weight, minus neglect;
- plus the owner's statistics times `control_stats`.

A refusal holds for `command_cooldown`, so orders can't be spammed until one works.

**Following:** when its owner goes through an exit, a following companion that was with them goes the same way. It is checked by the same rules as anyone: closed or locked doors, exit conditions, terrain. One that can't follow says so and stays. Companions never pass through what their owner passed by right of a key or a condition they don't meet.

**Scouting** (`companion scout <name> <direction>`) sends it through an exit. It reports who and what is there, and comes back after `scout_seconds`.

**Patrols** (`companion patrol <name>`) visit the room and up to five open neighbours in turn, one move every `patrol_seconds`, with one timer per patrolling companion.

## Combat

Companions are combatants in their own right, with their own statistics, health, equipment, actions and AI. The companion combat extension tells combat:

- **whose side they are on:** player-against-player rules apply between owners, so a companion can't attack a player, or another player's companion, where its owner couldn't. Nobody's companion attacks its owner, and owners can't attack their own. Safe rooms hold.
- **who is rewarded:** combat rewards for a companion's share go to its owner, once per defeat (the recipient is mapped before shares are pooled).
- **which actions its abilities add**, cooperative ones only with its owner beside it.
- **that defeat is the companion system's** (below), so a defeated companion gives no combat rewards.

**Joining fights:** when someone turns hostile, companions of the people involved take a side according to their mode (`combat_hostility`, event-driven). A wild creature's call for help never recruits a companion, even of its own kind, and wild kin don't come to a companion's aid.

**Experience:** the companion that defeated someone gets `kill_xp`, and companions beside an owner who did get half, once per defeat id.

## Defeat and recovery

A defeated companion is disposed of by its recovery policy (template, else category, else the first defined):

| Outcome | |
|---|---|
| `incapacitate` | out of action where it fell; back after `delay` |
| `injury`, `retreat` | taken out of the world (limbo) while it heals; back after `delay` |
| `recall` | straight back to its owner at `health` % |
| `dismiss` | stowed; called again when wanted |
| `reconstruct` | wrecked until restored (`companion restore`) by `npcs`, at a `station`, with `items`, for `costs` |
| `death` | the same as reconstruct; with `permanent`, gone |
| `terminate` | gone |

Summons always end. Recovery restores `health` % of its vital resource. The companion comes back beside its owner if they are in the world and there is room; otherwise it waits. Bond loss applies on defeat. Synchronization, patrols and scouting end.

## Summoning

`companion summon <summon>`:

- pays the summon's costs;
- checks its requirements and environment and the limits;
- calls a companion of its template for `duration` seconds;
- while `upkeep` is due, charges the summoner every `every` seconds; when they can't pay, it goes.

A summon also ends when it is dismissed, defeated, or its summoner leaves (unless `persistent`). Summoned companions can't summon (no recursion).

Non-persistent summons are flagged `ephemeral`: they are never saved, so a restart neither duplicates them nor restarts their timers. Summoning and dismissal publish `entity_summoned` and `entity_dismissed`, so effects can add their lines.

Owned companions of a `telepathic` category (familiars, spirits) can be dismissed to wait elsewhere and summoned back by name.

## Synchronization

`companion synchronize <name>` joins owner and companion for `duration` seconds, after `cooldown`:

- it needs `bond`, the milestone that unlocks it if the bond profile has one, and the companion beside its owner;
- it applies `owner_mods` and `companion_mods` as RPG modifiers;
- it sets `senses` as flags on the owner (observer flags such as `sense_magic`, or any a pack's conditions read);
- it passes `share_damage` of each blow on the owner to the companion.

**Damage sharing** happens inside combat's damage application (the `share_damage` combat extension hook):

- The blow is split, not healed afterwards. The companion takes its share, but never more than it has left; the owner takes the rest. Both come out of one resource transaction, so the damage is conserved and nothing is ever restored.
- A companion brought to 0 is defeated by combat's own defeat check, which applies its recovery policy and ends the synchronization.
- Only the character the synchronization joined, while they still own the companion, shares harm with it.

The synchronization records whom it joined, and `end_sync!` is the one way it ends: expiry, `companion unsync`, the companion's defeat, storage, dismissal, release, transfer, fusion, destruction, and the owner's logout. Everything it gave goes, from that character: modifiers, the flags it added (not those the owner already had) and their reference to it. Inside an economy unit that fails, it comes back with its effects and its timer. A synchronization still running when the world stops is applied again at boot for its remaining time. One saved by 0.26.0, without the partner recorded, gets its owner recorded (and saved) when it is restored, so damage sharing works for it too.

## Mounts

A rideable companion is a mount through the vehicle system: a prototype with a vehicle spec, bought, tamed or granted as a companion. While its template's `mount` condition holds (a bond, a level), it is its owner's mount in the vehicle system's terms, and `mount` and riding work as for any mount. When the condition stops holding, or the companion is released, that ownership goes. `tame` stays the vehicle system's for mounts no companion acquisition covers.

## Appearance

Through the existing appearance and effects systems:

- the `companion` flag and the `owner`, `stage` and `bond` props drive entity effects (drifting shadows by stage and bond, for example);
- a template's `fx` are applied as entity effects (the old form's removed on evolution);
- an evolution's new template can bring a new prototype, layout and appearance template;
- renaming updates its keywords;
- summoning and dismissal give effects their lines.

## Storage, logout and restarts

**Stables:**

- `companion store <name>` at one of a storage's rooms, or with its NPC, leaves it there (kept in its `hold` room).
- `companion retrieve <name>` at any location of the same storage takes it out, for `fee` per day started, in one unit.
- Categories limit what goes where, and capacity how many.
- A companion must be beside its owner to be stored: nothing is stored from afar. Retrieval puts it beside them: nothing passes a locked door.

**Logout:** companions with their owner are stowed in the limbo room (`limbo`), summons end, and synchronization ends. **Login** (or reconnection after a copyover) brings back those that were stowed by the logout.

**Restarts:** companions are saved with the world like every NPC. At boot the system:

- rebuilds the owner index from the world;
- recomputes every companion's derived state and modifiers;
- starts again the timers that were running (a recovery, a running synchronization, a wage, a patrol, a scout's return), each once, for what is left of it;
- stows the active companions of owners who are not in the world.

A timer replaces any timer of its kind for the same companion, so nothing runs twice.

## Transactions and events

Every operation that pays, consumes or creates is an economy unit:

- companion data is guarded and restored when the unit fails, and so are base statistics changed by growth, training, rebirth and evolution;
- spawned entities are destroyed;
- items set aside go back;
- consumed resources are refunded.

Companions consumed by fusion are destroyed only when the unit commits. Nested in a larger unit (a script's), companion operations are savepoints of it.

Events are published **after commit**, and not at all for what was undone:

- `companion_acquired`, `companion_tamed`, `companion_hatched`
- `companion_summoned`, `companion_dismissed`
- `companion_transferred`, `companion_released`
- `companion_fed`, `companion_trained`
- `companion_bond_changed`, `companion_bond_threshold_reached`
- `companion_ability_learned`, `companion_leveled`
- `companion_evolved`, `companion_ascended`, `companion_reborn`
- `companion_fused`, `companion_bred`
- `companion_defeated`, `companion_recovered`
- `companion_synchronized`, `companion_synchronization_ended`

Each carries `companion`, `owner` and what happened.

## GMCP

To the owner only, coalesced: changes mark the owner, and one flush per `protocol_interval` sends only the packages whose content changed.

| Package | |
|---|---|
| `Companion.List` | every companion: id, name, template, category, status, level, bond, temporary |
| `Companion.Status` | active ones: mode, following, health %, here, room, needs, synchronized, fighting, expiry |
| `Companion.Stats` | effective statistics |
| `Companion.Resources` | resource rows |
| `Companion.Abilities` | known abilities, kinds, uses, slots |
| `Companion.Equipment` | what it wears, by slot |
| `Companion.Bond` | bond, milestones reached, the next one |
| `Companion.Progression` | level, experience, next level, rebirths, ascension, evolutions, generation |
| `Companion.Appearance` | how its owner sees it |

## Commands

| Command | |
|---|---|
| `companions` (`pets`) | your companions |
| `companion status <name>` | one in detail |
| `companion active [name]` | who is with you; call a waiting one |
| `companion summon <summon or name>`, `companion dismiss <name>` | summons; familiars |
| `companion rename <name> <new name>` | |
| `companion follow`, `stay`, `behavior` (`mode`) `<mode>`, `attack <target> [with <ability>]`, `defend`, `guard`, `scout <direction>`, `patrol` | commanding |
| `companion feed <item>`, `tend`, `train <statistic>`, `equip <item>`, `unequip <item>`, `inventory` | looking after |
| `companion abilities`, `learn <ability>`, `forget <ability>`, `statistics` (`stats`), `bond` | |
| `companion evolve [form or revert]`, `rebirth … confirm`, `ascend … confirm`, `synchronize`, `unsync` | growing |
| `companion fuse <a> <b> confirm`, `augment <item>`, `breed <a> <b>` | |
| `companion store`, `retrieve`, `give <player> [price currency]`, `accept`, `lend <player> <minutes>`, `release … confirm` | keeping and trading |
| `companion offers`, `buy <kind>`, `recruit <someone>`, `restore` | acquiring and restoring |
| `tame <creature>`, `capture <creature>`, `hatch <egg>` | shared `tame` and `feed` with the vehicle commands |
| `companionadmin` (alias `compadmin`) `list`, `show`, `grant`, `level`, `bond`, `release`, `recover`, `stats` | admins (0.27.0: they act on players' companions); audited |

None of these commands can be abbreviated. A companion is named by its name, a keyword or its number in `companions`.

## Studio

The **Companions** tab has three views.

- **Designer:** every kind as global records in the geography draft, with summaries, problems, the policy, and drafts, publishing and rollback as for every record. Admins edit; builders read.
- **Template preview** (`POST /api/companions/preview`): a template at a chosen level, rebirth count, ascension tier and bond, against the live or the draft definitions. It shows:
  - statistics at level 1 and at that level: fixed growth exactly, random growth as its range, with caps and training;
  - the experience curve and the total to that level;
  - the evolution tree, with requirements and costs;
  - abilities, with how and when they are learned, slots, modifiers and mastery;
  - bond milestones, gains and losses;
  - care and the hours to each low;
  - acquisition methods and costs;
  - rebirth, ascension, recovery, summons, synchronization, fusion and breeding;
  - the equipment slots of its body;
  - its appearance.
  Worked out from data: nothing is spawned.
- **Live** (`GET /api/companions/live`, admins): companions in the world with owner, status, mode, level, bond, room and pending timers, and the system's counters.

`GET /api/companions/defs` gives the live and draft definitions, record types, modes, methods and outcomes.

## Performance

Measured on 2 vCPUs with `bench/companions_bench.rb`. Figures are µs per operation (median of 5 batches) unless marked. The full results are in `bench/results/companions-0.26.0-*.txt`. 200 owners, 1,000 companions (400 active, 600 stabled):

| | |
|---|---|
| companion timers while idle | **0** |
| ten idle minutes of game time with 1,000 companions | 3.1 ms of scheduler time, 0 companion timers |
| `after_move` with the companion system, for an owner of nothing | 24.3 (baseline without it: 26.9; noise) |
| owner walks with 2 followers / with none (per step, both moves included) | 142 / 25.1 |
| combat side lookup / extra actions (per AI decision) | 2.5 / 3.8 |
| hostility with companions around, no assist | 6.0 |
| need (lazy care) / obedience / bond change / experience | 0.8 / 5.2 / 6.9 / 7.5 |
| refresh (derived props, modifiers, mount) / modifiers unchanged | 13.2 / 12.2 |
| status text | 31.4 |
| feed (one economy unit) | 299 |
| protocol payloads for an owner with 5 companions (one flush) | 246 |
| summon + dismiss | 602 |
| owner leaves and returns (2 companions stowed and back) | 552 |
| system start with 1,000 companions (index, derived state, timers) | 15.8 ms |
| definitions rebuild | 2.1 ms |

With 1,000 owners and 5,000 companions:

| | |
|---|---|
| system start | 198 ms |
| idle | 5.0 ms of scheduler time for ten minutes, 0 companion timers |
| a step with 2 followers | 145 µs |

Following costs about 60 µs per follower: the world's `move_actor`, with its room broadcasts and appearance lines.

## Tests

| File | Covers |
|---|---|
| `test/unit/test_companions.rb` (38 tests) | dormancy; inheritance and its validation; Studio records; the eight statistics; taming with trust, time and interruption; capture; eggs hatching once, and a failed hatch; buying as one unit (no entity or event when payment fails); building; wages; rescue; capacity groups; transfers and binding; release; lazy care, absent owners; milestones once; favourites; levels and growth ranges; training; slots; abilities as combat actions; mastery; branching and reversible evolution; a new body shedding equipment; rebirth and ascension; fusion, a failed fusion, a fusion undone half-way; augmentation; breeding limits; eggs with lineage |
| `test/unit/test_companions_world.rb` (34 tests) | following and closed doors; modes and refusals; scouting; patrols; renaming and equipment; defence by mode; aggressive joining; player-versus-player rules between owners; safe rooms; rewards and experience once; recovery; reconstruction; familiars; summons' cost, expiry, upkeep and limits; synchronization and its cleanup, shared harm, logout; mounts; stables and fees; logout and login; persistence across restarts with timers once; GMCP; listing; staff commands; lending; personality; appearance |
| `test/unit/test_companions_review.rb` (24 tests, 0.26.1–0.26.2) | one ingredient twice in a fusion; synchronization ended by release, transfer and destruction, and kept when the unit fails; shared damage split and capped by what the companion can lose, overkill not healed, the companion defeated through combat; borrowers can command but not change; capacity on retrieval, cross-group evolution, devolution, fusion results and fusing at the limit; recovery waiting when its group is full; offers refused once bound, fighting, apart or released; dead companions holding their place, resurrection checked first; legacy synchronizations upgraded and saved, with damage sharing; release removing companion modifiers, and keeping them when the unit fails |
| `test/unit/test_companions_random.rb` | randomized operations; invariants checked after every step (below) |
| `test/integration/test_companions_studio.rb` | the real front end's Companions tab under Node; the preview API (fixed and random growth, rebirth bonus, drafts, permissions, validation, nothing spawned) |
| `test/unit/test_leaks.rb` (companions round) | |

The randomized test runs 35 operations in random order with random time between:

- acquisition, care, training, experience and bond;
- modes and following, storage, summons, synchronization;
- defeat and restoration, evolution and reversal, fusion, breeding, hatching;
- trading, release, equipment;
- lending, and borrowers attempting permanent changes (which must be refused);
- fusing a companion with itself (which must be refused);
- synchronizing and then losing the companion (release, transfer, destruction, a failed unit);
- blows on owners, checking damage is split, never created or healed;
- logout and login, and restarts.

After every step it checks:

- the owner index: every owned companion indexed once, under its owner, and nothing else;
- capacity limits;
- where stored and stowed companions are;
- that summons are ephemeral and end on time;
- that each companion's modifiers are exactly what the system says, and that no NPC that isn't a companion keeps any;
- that nobody holds more companions than the limit, dead ones included (wolves die and are resurrected in the random runs);
- that synchronization effects (modifiers, references) are only on the character a running synchronization joined, who still owns the companion;
- that no timer belongs to a companion that is gone;
- that no money goes negative;
- that no entity is in the world twice.

The default is 4 seeds × 100 steps. `COMPANION_SEEDS=1-40 COMPANION_STEPS=300` runs more; `COMPANION_REPORT=1` (or `reasons`) prints what was done, refused and skipped.

Shared helpers are in `test/companion_support.rb`.

## Limitations

- **Following:**
  - only through exits an owner takes on foot (the `after_move` of the movement commands);
  - nobody follows a riding owner's mount or vehicle journeys;
  - nobody follows teleports or recalls; they are called back when their owner returns or with `companion active`.
- **Rideable companions** don't follow by walking: they are ridden, or left.
- **Patrol routes** are the room and its open neighbours (up to six rooms), not a drawn route.
- **Scouting** reports the names it sees, not the room's description.
- **Shared damage** applies to blows through combat's damage application; resource loss from other sources (bleeding, environment, scripts) is not shared.
- **Trust while taming** is kept in memory: a restart forgets partial trust, never a finished taming.
- **Wages** are paid only while the owner is in the world (nothing is owed for time away).
- **Synchronized senses** are flags: they do what conditions that read them make them do (the appearance system's observer flags, or a pack's). They give no remote view.
- **The Studio preview** shows growth ranges, not one roll, and the equipment slots of the prototype's layout, not a fitted kit.
- **Hireling contracts** have no negotiation, and summons no concentration rule beyond upkeep and the summoner's presence.
