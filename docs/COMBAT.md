# Universal Combat and Projectile System (0.14.0)

An optional, data-driven combat framework: engagements, timed actions,
one resolution pipeline for every mode, defenses, range bands inside a
room, ranged attacks across rooms with real projectiles, area attacks,
hit locations, injuries, states, grappling, defeat without permanent
death, rewards, NPC combat AI, PvP rules, a headless simulator with
balance reports, and a Combat tab in the World Building Studio.

The engine ships **no** combat content of its own. Everything a game
fights with (actions, formulas, projectile types, anatomies, injuries,
behaviours, death policies, scenarios) comes from content packs and global
records. The pack `combat` is a complete, renameable example; leave it out
and the system is dormant (no commands, no events, no cost).

Races, classes, skills, spells and transformations are not implemented:
they plug in through the integration points described under
[Integration points](#integration-points).

## Contents

- [Using it](#using-it)
- [Architecture](#architecture)
- [Controller, combatant, target](#controller-combatant-target)
- [Engagements and modes](#engagements-and-modes)
- [Actions and timing](#actions-and-timing)
- [Rounds (1.0.35)](#rounds-1035)
- [Resolution pipeline](#resolution-pipeline)
- [Defenses](#defenses)
- [Positioning and range](#positioning-and-range)
- [Ranged combat across rooms](#ranged-combat-across-rooms)
- [Projectiles](#projectiles)
- [Area attacks](#area-attacks)
- [Body, injuries and states](#body-injuries-and-states)
- [Damage, mitigation and critical hits](#damage-mitigation-and-critical-hits)
- [Resources and equipment](#resources-and-equipment)
- [Defeat, death and rewards](#defeat-death-and-rewards)
- [NPC combat AI and threat](#npc-combat-ai-and-threat)
- [Environment](#environment)
- [PvP, safe rooms, logging out](#pvp-safe-rooms-logging-out)
- [Practice targets (1.0.26)](#practice-targets-1026)
- [Events, hooks and logs](#events-hooks-and-logs)
- [Headless simulation and balance](#headless-simulation-and-balance)
- [Content-pack DSL](#content-pack-dsl)
- [Policy reference](#policy-reference)
- [Ruby API](#ruby-api)
- [Players' commands](#players-commands)
- [Staff](#staff)
- [World Building Studio](#world-building-studio)
- [GMCP, MSDP, web client](#gmcp-msdp-web-client)
- [Persistence](#persistence)
- [Security and exploit prevention](#security-and-exploit-prevention)
- [Integration points](#integration-points)
- [Performance (measured)](#performance-measured)
- [Tests](#tests)
- [Limitations](#limitations)

## Using it

```yaml
game:
  content_packs: [example, rpg, resources, equipment, combat]
combat:
  commands: {}          # rename or alias player commands: { shoot: [fire, loose] }
  protocol_interval: 0.25 # Char.Combat / MSDP updates at most this often (seconds)
  batch_ms: 15            # longest one wake-up of the combat timeline runs before yielding
```

`combat` needs `rpg` (statistics) and `resources` (Health and Stamina) to
mean anything; `equipment` adds weapons, armour, shields and ammunition.
The seed area `arena` (start with `goto arena:yard`) has a yard, a duelling
ring (PvP), a safe infirmary, an armoury, a six-room shooting lane with a
gate and a window, training NPCs (dummy, sparring partner, archer, wolf,
coward, medic) and bows, crossbows, thrown weapons and ammunition.

```
> attack dummy                  automatic attacks begin (hybrid mode)
> stance parry                  how you defend until changed
> perform heavy                 a heavy attack (prep, then a big blow)
> scan east                     who you can see along the lane
> shoot archer east             an arrow flies room by room
> combat                        your fight: opponents, distance, actions, states
> injuries
```

## Architecture

```
lib/yamimud/combat/
  schema.rb        record kinds, fields, DEFAULT_POLICY, prototype "combat" field
  registry.rb      definitions from packs and global records (versioned, checked)
  dsl.rb           pack DSL (records, policy, formula/restriction/check hooks)
  formulas.rb      reference formulas, Wilson interval, the Timeline (min-heap)
  context.rb       Combatant, Side, Context (value tracing), Control
  engagement.rb    Fighter (per-entity transient state), Engagement, Act
  system.rb        Combat::System = the mixins below + lifecycle and events
    engagements.rb actions.rb resolution.rb weapons.rb ranged.rb projectiles.rb
    area.rb body.rb states.rb defeat.rb rules.rb ai.rb tactics.rb presentation.rb
  simulation.rb    headless Runner, Aggregate reports, Studio worker process
lib/yamimud/commands/builtin/combat.rb    player and staff commands
lib/yamimud/studio/endpoints/combat.rb    Studio API
content/combat/                            the example pack and arena
```

`engine.combat` is one `Combat::System`. Time is a deterministic
**Timeline** (a binary heap ordered by time, phase order, priority, a
stable per-fighter key and sequence). In the game one scheduler task wakes
it at the next due event; in simulations and tests the same code runs on a
virtual clock. Every event at one instant runs as a **batch**, and defeats
are resolved at the end of the batch, so blows that land at the same moment
all land and both fighters can fall.

### Decisions

- **Event-driven, not a combat round.** Each action schedules its own
  phase changes; an idle world with no fights costs nothing.
- **One pipeline for every mode.** Hybrid (the default), automatic,
  manual, real-time and turn-based differ only in who chooses actions and
  when; detection, defense, contact, damage, mitigation and effects are
  the same code.
- **Formulas are data.** The reference formulas are policy numbers
  (ratios, saturating bonuses, weights per statistic); a pack can reweight
  them or replace a stage with a hook, and every hook result is clamped.
- **No statistic guarantees anything.** Contests are ratios
  `(a + ref) / (a + d + 2·ref)`, bonuses saturate `w·s / (s + ref)`, speed
  scales time by `(2·ref / (ref + v))^curve` within bounds, every chance is
  clamped to [min, max], and there is a fumble and an exceptional defense.
- **Determinism.** Each engagement has a seed and counts its draws; the
  order of simultaneous events never depends on object ids or hash order.
  The same seed and decisions give the same fight (replays are exact).
- **Rooms stay rooms.** Range inside a room is a band (grapple … long);
  between rooms it is a count of rooms along exits, with metres from room
  sizes only where a policy wants them. No coordinate system replaces
  exits.
- **Nothing persists that should not.** Engagements, actions and
  projectiles live in memory; injuries, timed states, cooldowns, pending
  defeats, stance and lost body parts are saved with the entity.

## Controller, combatant, target

Every action has three separately identified entities:

| | |
|---|---|
| controller | who decides: a player, an NPC's mind, an AI |
| combatant | the entity that physically acts (its body, its weapons, its resources) |
| target | the entity acted upon |

In personal combat controller and combatant are the same entity. A
controller may operate another combatant (`combat.control(pilot, mech)`):
a mount, a vehicle, a mobile suit, a turret, a remote drone. A combatant
is any entity with a room that is an actor or says it can fight (a
`combatant?` method or the `combatant` flag); combat asks for
capabilities (statistics, resources, equipment, anatomy, scale, sensors,
occupants), never for classes.

- A controller's statistics **never** become the combatant's. Formula
  weights name the combatant's statistics (`speed`) or, explicitly, the
  controller's (`controller.reflexes`). Only a policy that names a
  controller statistic makes it count, e.g.
  `combat_policy timing: { reaction_stats: { "controller.reflexes" => 0.5, reflexes: 0.5 } }`.
- Costs are paid by the entity the action definition names (`costs:
  { stamina: 2 }` is the combatant's, `{ "controller.energy" => 5 }` the
  controller's); damage lands on
  the combatant that was hit. Occupant damage is for a vehicle system to
  decide (`combat_occupants` hook, and `combat_damage_applied` carries the
  list).
- Equipment modifiers stay on whoever wears the item. Switching
  controllers changes nothing on the combatant.
- `Combat::Context` carries controller, combatant, target, the target's
  controller, weapon, profile, rooms and environment, and records where
  every value came from (`controller`, `combatant`, `weapon`, `target`,
  `environment`), shown in traced logs and in the Studio's preview.
- Projectiles record controller, originating combatant, weapon, target and
  origin room at launch; they keep them whatever happens later (the
  shooter changing controller, dying, or moving).

The automated tests cover: identical controller and combatant; separate
controller and combatant; controller Strength not raising mechanical
damage; controller Durability not protecting the combatant; controller
Reflexes counting only with an explicit policy; costs paid by the right
entity; damage applied to the right entity; switching controllers leaving
the combatant unchanged; equipment modifiers not leaking; projectiles
keeping their launch identities.

## Engagements and modes

An engagement is the set of entities fighting each other, possibly across
rooms. `engage(a, b)` joins or merges engagements; hostility is pairwise
(an ally can join an engagement without becoming anyone's enemy). An
engagement ends when fewer than two hostile sides remain, after
`engage_timeout` seconds without action, or by staff/peace. Modes:

| mode | attacks | defenses |
|---|---|---|
| hybrid (default) | basic attacks automatic, specials chosen | chosen stance (default dodge) or reactive `dodge`/`block`/`parry` |
| automatic | automatic | automatic |
| manual | chosen | chosen |
| real-time | chosen | automatic |
| turn-based | one action per turn in initiative order | automatic |

`combat mode <mode>` (where the policy's `modes` allow it) or
`combatadmin mode`.

## Actions and timing

An action passes through: declaration → validation → preparation →
execution (validated again, then **committed**: costs spent, ammunition
taken, projectile made, all at once) → contact/resolution → effects →
recovery → completion. A fighter does one thing at a time and may queue
`queue` more; commands faster than `flood.per_second` are refused, so
spamming cannot skip timing, queues or cooldowns.

- Costs are reserved at the start of a preparation and committed at
  execution (an interruption refunds them by the action's `refund`
  policy); an action with no preparation spends them in one change at
  execution.
- Timing: `prep`, `exec`, `recovery` from the action (else policy),
  multiplied by a speed factor from `timing.exec_stats` /
  `recovery_stats`, bounded by `factor_min`..`factor_max`.
- Reaction time from `timing.reaction_stats` decides whether a defender
  can respond inside the window between perceiving an attack and its
  contact: perceiving an attack does not mean reacting in time.
- Cooldowns are kept in wall-clock time in the entity's saved data
  (logging out does not reset them).

## Rounds (1.0.35)

A combat mode with `rounds: true`. Everyone in an engagement acts on the same beat, every `round_seconds`, at the same instant; rounds go on by themselves and nobody waits for anybody. The bundled mode is `rounds`; the other modes are as they were.

It is not a second timing system. An action keeps the stages it has in every mode (preparation, execution, recovery), its place as the one thing a fighter is doing, its queue, costs, cooldown and cancellation. In rounds the stages last whole rounds and begin on a beat.

```
round n                round n+1              round n+2
|-- preparation -------|-- execution ---------|-- recovery -------|
^ told; can be broken   ^ checked again, paid   ^ nothing new begins
                          for, strikes
```

An attack strikes at the beat its execution begins (its last execution round, if it has several) and holds its fighter until the round is over. A choice made during a round begins at the next beat, so a cooldown or a stumble that will be over by then doesn't refuse it; one made within a quarter of a second after a beat still counts as on it. Beats run from the start of the engagement, so a round in which nobody does anything costs nothing and says nothing.

### Choosing it

A game: `combat_policy default_mode: "rounds"`, or a mode of its own. A server: `combat.mode` in its configuration. A room or an area: its `combat_mode` property. A server's `combat.<key>` comes before the mode's field, which comes before the default:

| Key | Default | |
| --- | --- | --- |
| `round_seconds` | 2 | 0.5 to 30 |
| `queue_limit`, `queue_full` | 1, `replace` | actions waiting their turn; a further one takes the last one's place, or (`refuse`) is refused |
| `reactions`, `reactions_per_round`, `reaction_stages` | on, 1, ready/executing/preparing | below |
| `reaction_bonus`, `reaction_costs` | 0.15, 3 stamina | a chosen defence's better chance (twice that against a prepared attack), and its price if the action names none |
| `interruptions` | on | off: nothing breaks a preparation but its fighter's defeat, movement or loss of the weapon |
| `show_round_headers` | on | each player's own: `combat rounds on\|off` |
| `max_prep` | 4 | rounds of preparation at most |
| `technique_recovery` | 0 | rounds of recovery after every technique (below) |
| `weapons`, `weapon_worth` | | `{ sniper_rifle: { fire: [1, 1, 0] } }`, `{ sniper_rifle: 0.88 }` |
| `tempo` | gain 0.3, 0.5 to 4 | damage, below |
| `basic_attacks` | off | (1.0.36) ordinary attacks beside techniques, [below](#basic-attacks-beside-techniques-1036) |
| `round_stats`, `resist` | | statistics, below |
| `npc_counter`, `npc_flee`, `npc_tactics`, `defense_span` | 0.25, 0.25, 0.2, 3 | how often a creature counters an opening, runs when it would, and takes cover or backs away when it would; how much longer the policy's defence limit looks back |

### How long an action takes

Fields of `combat_action`:

```ruby
combat_action :rocket_strike, name: "Rocket Strike", category: :special, kind: :attack, uses: :ranged, cooldown: 12 do
  preparation_rounds 1       # 0-10
  execution_rounds 1         # 1-10 (default 1)
  recovery_rounds 0          # 0-10
  interruptible true         # (every mode)
  interrupt_resist 0.2       # added to what statistics give
  interrupted_by %w[stun technique]   # only these; default: anything
  movement :cancel           # free, hold (can't walk off), cancel (walking or being moved loses it)
  on_lost :cancel            # or miss: made at nothing, paid for, cooling down
  pay :execution             # or preparation: gone if it is broken off
  cooldown_from :execution   # or preparation, completion
  stages preparation: { state: "braced", requires: { stat: "strength", min: 15 } }
  message :preparation, "%{attacker} heave%{s} a rocket launcher onto %{own} shoulder, aiming toward %{target}."
  message :execution, "%{attacker} unleash%{es} a rocket."
  message :interruption, "%{attacker} lose%{s} %{own} aim."
end
```

One text serves the actor, the target and onlookers: the tokens become "you" or a name for each. `requires`, `costs`, `stats`, `range`, ammunition and equipment are the fields every mode uses.

What an action doesn't say comes from its weapon profile (`rounds: [1, 1, 0]`) or the mode's `weapons`, else from its seconds: a `prep` of 0.75 or more is a round, 1.9 or more two, 3.2 or more three; a `recovery` of 1.5 or more is a round. A game made for another mode can be fought in rounds as it is.

### What takes a place in the rounds

| | |
| --- | --- |
| Attacks, techniques, spells, healing, summoning, transformations, reloading, aiming, taking cover, moving in and out, fleeing | One at a time. Another waits in the queue. Different cooldowns don't get round it. |
| Reactions: an action with `reaction: true` (dodge, block, parry, counter) | Beside whatever is being prepared or has just been done, at once, `reactions_per_round` times, for its price. Not while recovering. It holds to the end of the next beat's blows. |
| A stance (`defend dodge`) | Kept; no action. Passive defence is the policy's, limited as ever (`defense.limit`). |
| A weapon system on its own channel (a turret and its gunner) | One action each, on the same beat. |
| Talk, looking, `combat`, `cooldowns`, inventory | Free. |

Creatures, companions and summoned ones keep the same rules; a creature decides on the beat, before its ordinary attack takes the round. Bosses' surroundings (hazards, reinforcements) are their pack's own and not actions.

### Basic attacks beside techniques (1.0.36)

With `basic_attacks: true` (or a hash of the fields below) everyone who fights strikes with what they hold every round by themselves, whatever technique they prepare, use or recover from. The one action a round is for techniques, chosen defences and movement. The Ashen Dominion fights this way; the bundled `rounds` mode does it only when asked: `basic_attacks` in a mode of your own, or for a server

```yaml
combat: { mode: rounds, basic_attacks: true }
```


How many a round is the weapon's own pace (its interval, execution and recovery, quickened by whatever quickens it: a specialist's proficiency) times `density + stat_gain x statistic`. It needn't be whole: 1.5 is one, then two. Each blow is worth what it stands for, so the damage per second is that of the other modes in fewer, weightier blows.

| Field | Default | |
| --- | --- | --- |
| `stat`, `stats` | `speed`, `{}` | the statistic behind the number; another by weapon class: `{ rifle: "perception" }` |
| `density`, `densities` | 0.55, `{}` | the share of the weapon's own blows; by weapon class: `{ pistol: 0.3 }` |
| `stat_gain`, `density_max` | 0.004, 1.0 | what each point adds; the most it comes to |
| `max` | 5 | blows a round at most |
| `defense_cost` | 0 | the share of a passive defence's price that is paid (with blows every round stamina would never come back; a chosen defence has its own price) |

Typing `attack` turns them on someone and takes no round. A technique's worth no longer counts the ordinary attacks it takes the place of, as it takes none (`tempo: { gain: }`). A weapon that shoots every other round is brought to bear in between. `combat` shows how many a round, and `Char.Combat` carries `basic_attacks`.

### Breaking a preparation

Stuns and anything that forbids everything, a state that forbids this action (silence), being seized, a staggering blow, `interrupt(actor, source: "technique")` from a pack, moving, and losing the weapon. An ordinary hit doesn't. Against a stagger or a technique its fighter may hold on: `interrupt_resist` plus Durability (physical) or Energy Control (energy), at most 0.4 from the statistic. An interrupted action does no damage, uses no ammunition, starts no cooldown, completes nothing (no practice, no completed event); what was paid as it began stays paid. What goes wrong costs that beat.

When a prepared attack comes, everything is checked again: the target, its distance, line of sight, door, visibility, the weapon still in hand, ammunition, costs, states, requirements.

### Statistics

Whole rounds change only at a threshold, within bounds (`round_stats`): Energy Control (energy), Intelligence (technical) or Strength (physical) at 45 takes a round off a preparation of two or more, never the last one (`preparation_stat`: another statistic, or `none`); Speed at 45 takes one off a recovery (never below the mode's `technique_recovery`); Reflexes at 60 gives one more reaction. Among actions on the same beat Reflexes go first (what fells someone and what they had begun still both count). Perception keeps its part in accuracy, detection and reactions, Ability Output in damage.

### Damage keeps its worth

A jab every 0.8 seconds and a shot every 2.5 can't both become "one attack a round" unchanged. A blow is multiplied by the time it stands for: its rounds, over the seconds it takes in the other modes (with Speed, encumbrance and the game's `timing` hooks in them). Armour and shields take from it what they took from the blows it stands for. So fast weapons, heavy ones, Speed and specialists keep their places.

An action with a cooldown is used as often as before, and only keeps its fighter from ordinary attacks for longer; multiplying it outright would make it worth far more. With *g* the `gain` (what a technique is worth beyond ordinary attacks per second of cooldown):

`(g x cooldown + rounds) / (g x cooldown + seconds)`

`round_gain` sets *g* for one action, `round_worth` multiplies the result, `tempo: { enabled: false }` turns all of it off.

### Players' commands

Typing a technique (its name or its shortcut) in a fight chooses it for the next free round; there is no need to type `queue`. Also: `queue <action> [who]`, `queue list`, `queue clear`, `cancel action`, `cancel queue` (they work in the other modes too), `combat` (round, action and stage, rounds left, next, reactions, cooldowns), `combat rounds on|off`. Everything else is as it was, shortcuts included; automatic techniques take their turn when nothing else has been chosen, one a round, and never break off what was typed.

### Told by its stages

An action that takes more than its own round is told to its maker under PREPARATION, EXECUTION and RECOVERY, a stage's lines under its name and the damage in the sentence. One with no round of preparation has the first two in the same round. Its messages are `preparation` (else its `activate` line), `execution`, `recovery` and `interruption`; each has engine wording when it is missing. The names are presentation `terms` (`preparation`, `execution`, `recovery`). What a foe prepares is told as a warning, as before; ordinary one-round attacks are told as in every mode.

`technique_recovery: 1` (a mode's; 0 by default) gives every technique, and every special attack of a creature, a round of recovery unless it says its own `recovery_rounds`.

### A fight, as its player reads it

A beginner with a heavy gun against an elite, 46 columns wide (tutorial and achievement notices left out):

```
> kill captain

COMBAT — The Old Highway
Yami vs. the Reaver captain
──────────── ROUND 1 ────────────
⚠ ELITE: the Reaver captain
You attack the Reaver captain!
PREPARATION
You bring your thresher cannon to bear, aiming at the Reaver captain.

⚠ REAVER CAPTAIN — REND
the Reaver captain shifts its grip and winds up for Rend.
  Incoming: you! (1 round, can be interrupted)
> queue braced fire
Next: Braced Fire.
> dodge
You ready yourself to dodge.

──────────── ROUND 2 ────────────
EXECUTION
Your burst punctures the Reaver captain's torso, dealing 30 piercing damage and leaving a cut.
The Reaver captain's Rend finds only air as you sidestep. [OPENING]
An opening! You could counter.

──────────── ROUND 3 ────────────
PREPARATION
You heave your heavy gun onto your shoulder, aiming toward the Reaver captain.
> queue shrapnel volley
Next: Shrapnel Volley.

──────────── ROUND 4 ────────────
EXECUTION
Locked and loaded, you let it go.
Your Braced Fire drives deep into the Reaver captain's back, dealing 54 piercing damage and leaving a deep wound.

◇ REAVER CAPTAIN — RIM SLAM
  The Reaver captain plants its feet, drawing
  back for Rim Slam.
  The Reaver captain's Rim Slam misses you.

──────────── ROUND 5 ────────────
RECOVERY
You steady your stance as smoke pours from the barrel.
Braced Fire is recovering. Next action available in 1 round.

──────────── ROUND 6 ────────────
PREPARATION
You heave the barrel up as the loader rattles with jagged scrap.
The Reaver captain's chop grazes your torso.
  ↳ 6 slashing damage

...

──────────── ROUND 14 ────────────
◇ Braced Fire is ready.
PREPARATION
You heave the barrel up as the loader rattles with jagged scrap.
> queue braced fire
Next: Braced Fire.
† The Reaver captain is slain!

★ VICTORY — The Reaver captain is defeated!
── COMBAT COMPLETE ───────────────────────────
  Duration: 22s
  Dealt:    171
  Taken:    32
  Hits:     4 of 5 (80%)
  Defeated: the Reaver captain
  Progress: Evasion +7.2, Heavy Weapons +5.3
  Rewards:  6 items on the Reaver captain
```

### Performance and limits

Fifty creatures fighting in one room for a minute: 3.4 seconds of processor time in rounds, 4.2 in the hybrid mode (fewer, weightier blows). They all act at the same instant, though, and an instant is never split: a beat of that fight takes about a tenth of a second, a third at worst. Fights elsewhere have beats of their own.

- Time is whole rounds: a reaction can't be timed within one, and statistics below a threshold show in damage, not in rounds.
- An engagement of many in one room is one beat's work, as above.
- An action begun before two fights joined ends at its own time, off the new beat, once.
- Damage over time, healing over time and hazards tick in seconds, as in every mode.
- What a round is worth is set from averages: a weapon with an unusual ability may need `round_worth`.

### When things end

| | |
| --- | --- |
| The connection drops | What is under way goes on or not by policy `linkdead` (`defend`: it finishes, and nothing automatic follows). |
| Reconnecting | The fight as it stands, ordinary attacks included. |
| Leaving, defeat, the end of the fight | Cancelled; what was only set aside comes back. |
| Restart, copyover | Fights end, as in every mode; nothing half done is saved, so nothing can happen twice. Cooldowns and what was paid are saved. |
| Content reload | What is under way finishes as it began; what follows is by the new definitions. |
| Two fights become one | The larger one's beat; an action under way finishes at its own time. |

## Resolution pipeline

For each strike: interception → restrictions and hooks → **detection**
(the defender perceives it) → **defense** choice and roll → **contact**
(`missed`, `dodged`, `blocked`, `parried`, `glancing`, `partial`, `hit`)
→ **critical** → **hit location** → **damage** components (base range ×
action multiplier + statistic bonus per damage category, falloff with
distance) → **mitigation** (armour on the part hit with layers, shields,
cover, Durability for physical categories, resistances, immunities only
when declared) → **apply** (one resource transaction with a duplicate-proof
op id) → injury, stagger, wear, threat, messages, log, events.

Every stage can be reweighted in policy or replaced by
`combat_formula(stage)` hooks (`accuracy`, `detection`, `defense`,
`timing`, `damage`, `mitigation`, `crit`, and (1.0.38) `cooldown`: how
long an action takes to come back); a hook that raises is logged
and skipped, and NaN or huge results are clamped (`max_damage`).

## Defenses

`dodge`, `block` (needs a shield), `parry` (a weapon that parries),
`counter` (strike back through the opening a parry or dodge gave),
`intercept` and `guard` (protect an ally: take or deflect a blow meant for
them), `takecover`. Each defense has a base chance, weights, opposing
weights, an execution time and a cost; several attackers at once reduce
each defense (`defense.extra_attack` per distinct other attacker in the
last `per_seconds`, at most `limit` defenses in that time); counters do
not chain.

## Positioning and range

Inside a room fighters stand at range bands (default grapple 0.5 m, close
1, melee 2, extended 4, short 15, medium 40, long 150). Weapons have a
reach and a minimum band; `approach` and `retreat` move a band with a time
from `movement`; a ranged-only fighter starts at the ranged band.

## Ranged combat across rooms

`range_model`: `rooms` (count of rooms), `physical` (metres from room
sizes, `room_size`) or `hybrid`. A shot needs a straight line of exits in
one direction (or a builder's explicit `combat.sightlines` on a room).
**Line of sight** and **line of effect** are separate: a closed window is
seen through but not shot through; `opaque` blocks sight; `barrier` and
`nofire` block effect; `low` exits let arcing shots over; hidden exits
reveal nothing beyond them. Accuracy falls off per room (`per_room`),
weapons have `rooms`, `effective` and `falloff`. `scan [dir]` shows what
you can see; NPCs shot from out of reach answer by pursuing, taking cover
or shooting back. A vehicle that is locked on to its target aims without
seeing it, as far as that sensor reaches *(1.1.5)*.

A weapon's own `projectile` counts, whatever action fires it: a torpedo
tube launches torpedoes *(1.1.5; before, the projectile of the action took
its place, and ship guns shot arrows)*.

## Projectiles

Behaviours: `instant`, `direct`, `arcing`, `homing`, `piercing`, `area`,
`ricochet`, `continuous`, `returning`. A projectile has a speed and travels
room by room (`room_time`); a door shut in its path stops it, a target
that moves away is missed (homing ones follow within their `tracking`
limits), it can hit someone in the way (crossfire), be seen and dodged or
deflected (`visibility`, `sound`), intercepted, ricochet, embed or break.
Ammunition: taken at commit, recovered with `recover` probability where it
lands (never more arrows than were shot), `load` for weapons that need
reloading. Limits: `projectiles.max_active`, `per_actor`, `max_life`,
`max_rooms`. (1.0.14) A fighter with only a firearm in hand and nothing to
shoot (no rounds carried, or not loaded) attacks automatically with fists
instead, and is told once a fight why.

The `max_active` and `per_actor` limits are checked when the shot is
validated, before anything is spent (0.15.4): a shot that couldn't fly is
refused ("Too much is in the air already.") with its ammunition, stamina
and costs untouched. A place in the air is claimed when the shot is
committed (so two shots validated together can't both take the last one)
and given back when the projectile is launched, or the action is
cancelled or recovers without launching. Whether an attack launches is
settled at commit, with its place (0.15.5): a shot at someone in the same
room whose target steps out before it is loosed misses ("X is no longer
there."); it never becomes a launch without a place in the air. (The other
way round, a ranged target that comes into the room is struck directly and
its place given back.)

## Area attacks

Patterns: `single`, `targets`, `room`, `adjacent`, `radial`, `line`,
`cone`, `custom`; `rooms`, `depth`, `falloff` per depth, `targets` cap,
`through_doors`. Safe rooms are never covered; `area.max_rooms` and
`max_targets` bound every pattern; persistent areas are bounded by
`max_persist`. Everyone in covered rooms gets an awareness message by
distance (`awareness.hear`, `see`). Those in the attacker's own room are
told who made it and with what ("Grakk's earthshatter hits Aria's legs"),
as for any blow there; those further off hear only "the attack".

## Body, injuries and states

Anatomies (`hit_anatomy`) have parts with weights, vital flags, covering
slots, grips and the actions they are required for; aimed attacks pick a
part. Injuries (`injury_type`) appear when a hit passes a threshold for
its damage type and part: modifiers (source `injury:<id>`), bleeding,
disabled parts, a state (a concussion stuns), worsening, healing time,
treatment. (1.0.13) A bleed may say what it is: `bleed: { rate:,
interval:, seconds:, text: "You burn.", short: "burn", proxy: "%s burns." }`
(`%s` is the bleeding one's name); the default is bleeding's wording.
States (`combat_state`) have priority, exclusions, duration,
modifiers and restrictions (`restricts: [categories]` or `all`); resource
thresholds from the Resource System restrict actions too. Grappling: an
opposed roll, upkeep cost every `interval`, `max_seconds`, escape and
release.

## Damage, mitigation and critical hits

Damage types and categories come from the Equipment System's damage-type
records (physical, energy, elemental, mental, chemical by default).
`damage_stats` says which statistics add to which category (a weapon
profile's own `stats:` come first, 1.0.39). Mitigation is
`subtractive` or `percent`, capped at `mitigation.max`. Critical hits are
optional (`crit.enabled`), from weighted statistics with a cap; there is
no Luck statistic. Fumbles and exceptional defenses exist so no build is
ever certain.

## Resources and equipment

Costs (`costs: { stamina: 2 }`) are reserved and committed through the
Resource System's all-or-nothing transactions; damage is
`consume(health, partial: true)` with a unique op id, so a retried event
never hits twice. Weapons come from what is wielded (one- and two-handed,
dual wielding alternates hands, natural weapons from the prototype,
unarmed otherwise); a broken weapon is not used. Equipment cannot be
swapped in the middle of an attack (`equip_lock`). Wear: weapons on
contact, armour and shields on the blows they take, by
`wear.weapon/armor/shield/types`; wear gathers per item until
`wear.flush` (1) durability and then lands in one change (the rest when
its holder leaves the fight).

## Defeat, death and rewards

`death_policy` records: outcome `death`, `incapacitate` or `surrender`;
corpse (with `items: corpse|keep|drop`, `decay`), respawn room and delay,
health on return, penalties (resource losses, timed modifiers), recovery.
Default: players are struck down and return at the start room after 10
seconds with half health and a stamina penalty, keeping their items (no
permanent death); NPCs leave corpses with their belongings that decay;
duels end in surrender, spars in a short incapacitation, both without
rewards. Rewards (`reward_policy`): the victim's purse split by
contribution (`min_share`), loot tables into the corpse, a loot lock for
contributors, faction changes, quest `kill` objectives; rewards go to the
controllers, once.

**Contribution (1.0.10).** A reward policy's `contribution` weighs more
than damage: `{ damage: 1, taken: 0.5, support: 1 }` counts damage dealt,
damage taken from the victim (holding it), and support given to allies
in the fight (healing restored, buffs and protective states, 10 points
each; healing oneself doesn't count). Techniques note support
automatically; packs call `combat.note_support(actor, ally, amount)`.
`combat_reward_distributed` carries `contribution` ({id => {damage,
taken, support}}). Without `contribution` a policy shares by damage, as
before.

(1.0.11) Support is recorded per ally and kept when engagements merge
(1.0.10 lost the merged engagement's support, and counted support given
against one enemy towards every enemy of the engagement). It counts for a
defeat only when it was meaningful there:
- given to someone who fought that enemy (struck it or was struck by it);
- by an ally of theirs (a party, a companion's owner, the same foes),
  never to oneself, one's own companion, a bystander, a stranger or an
  enemy;
- healing up to the harm the ally suffered in the fight (topping up, or
  drawing a fight out to heal more, adds nothing);
- a buff or protective state only when newly given (a refresh counts
  nothing);
- and all support together no more than the damage the enemy received.

A companion's part is its owner's (one share, never two); a player whose
connection drops (still in the world) keeps their part. A fight broken
off and taken up again within five minutes (a foe that fled a room and
was caught) is the same encounter: what was done before comes with each
combatant into the new engagement, once (`Engagements::CARRY_SECONDS`). Tests:
`test/unit/test_combat_contribution.rb`.

## NPC combat AI and threat

Behaviours (`combat_behavior`): aggression, caution, flee/surrender
thresholds, target choice (`threat`, `weakest`, `nearest`, `attacker`),
defense preference, pursuit, alerting and assisting allies, protecting,
ranged preference, cover, reloading, berserk, territorial. Threat grows
with damage and taunts and decays; a target is switched only past
`threat.switch` times the current one. NPCs whose minds are busy
(autonomy) are not driven by their autonomous brain while engaged.

## Environment

Darkness (lighting), weather (`weather` per condition), cover in the room
or taken, elevation, room size, safe rooms and the `nofire` exit flag all
feed detection, accuracy and damage. With the pack `environments`, so do
water, vacuum and gravity: which weapons work there, how far, how fast and
how well ([Environments](ENVIRONMENTS.md#fighting)) *(1.1.5)*. All six
modes ask the same rules.

## PvP, safe rooms, logging out

`pvp: false` by default: players fight each other only in rooms or areas
whose rules allow it, or by consent (`duel`, `spar`). Rooms flagged
`safe` (policy `safe_flag`) allow no combat; protected NPCs cannot be
attacked. `logout: block` keeps a fighter from quitting for
`logout_seconds` after their last combat action; a link-dead fighter
`defend`s (stays and defends) or `flee`s; packs can add rules with
`combat_restriction`.

**Creatures with guns** (1.0.38). `combat_policy npc_ammo:` says where a
creature's rounds come from. `carried`, the default, is as for players: with
none it fights with its fists. `supplied`: with none of its own it still has
what its weapon fires, never reloads, and leaves none behind. A player's
companion carries its own either way. A creature whose `actions` say
`attack`, with nothing but a loaded gun in its hands, shoots.

## Practice targets (1.0.26)

An NPC to train on: `combat: { practice: true }` in its prototype, or `npc["practice"] = true` on one in the world (which decides first).

- It can be struck in a `safe` room, by typed and area attacks; everything else there stays safe.
- It gives nothing: no skill or technique practice, no damage records or achievements, no bond or ability mastery to a companion set on it; weapons and armour don't wear. A game may let some through: `npc["practice"] = ["skills"]` (`"skills"`: practice, and a companion's ability mastery; `"bond"`: a companion's bond, apart from skills since 1.0.32; `"records"`).
- It is an ordinary combatant otherwise, so damage, armour, accuracy, costs and cooldowns are the real ones. Keep it standing by restoring its health on `combat_damage_applied`.

A player character is never a practice target. Ruby: `api.combat.practice_target?(entity)`, `practice_withholds?(entity, "skills")`.

## Events, hooks and logs

Events (all `combat_*`): `started`, `ended`, `merged`, `participant_joined`,
`participant_left`, `hostility`, `target_selected`, `action_declared`
(cancellable), `action_validated`, `action_started`,
`action_performed`, `action_completed`, `before_strike`,
`attack_detected`, `attack_intercepted`, `defense_attempted`,
`defense_succeeded`, `defense_failed`, `defense_readied`,
`damage_calculated`, `damage_mitigated`, `damage_applied`,
`resource_consumed`, `injury_applied`, `injury_treated`, `bleed`,
`state_changed`, `grapple_started`, `grapple_escaped`, `grapple_ended`,
`projectile_launched`, `projectile_entered`, `projectile_collided`,
`projectile_deflected`, `projectile_intercepted`, `projectile_retargeted`,
`projectile_returned`, `projectile_stopped`, `projectile_expired`,
`ammo_recovered`, `reloaded`, `area_resolved`, `equipment_damaged`,
`cover_taken`, `fled`, `surrendered`, `character_defeated`,
`character_incapacitated`, `character_died`, `character_recovered`,
`corpse_created`, `corpse_decayed`, `reward_distributed`,
`control_changed`. Recursion is bounded by the event bus.

Every strike writes a structured log entry (time, act, action, controller,
combatant, target, weapon, profile, timing, detection, defense and its
result, contact, part, damage components, raw/prevented/final, costs,
injury, chances, seed and draw), kept per engagement (`log.engagement`)
and for `log.retained` finished engagements; `combatadmin log` and the
Studio export them as JSON lines.

## Headless simulation and balance

`Combat::Simulation::Runner` boots the same engine in a temporary
directory with no network, AI and autonomy off, saving off, and the same
combat code on a virtual clock. Scenarios (`combat_scenario`) give sides
(statistics, weapon, armour, shield, ammunition, health, behaviour, count,
starting room, moving), rooms and room attributes. A side may instead
name a game prototype (`"proto": "area:id"`, 1.0.10): it fights exactly
as the game spawns it (statistics, health, equipment, actions, the
pack's hooks), so balance is measured at the content's real difficulty. A batch of N battles
uses seeds `seed .. seed+N-1`; a battle can be replayed exactly. Reports:
win rates with 95% Wilson intervals, draws, durations (mean, p95), damage
per battle and distribution, hit, defense and critical rates, projectile
hit and interception rates, injuries, survival, resources spent, actions
used, hit rate by distance, and flags (one side dominating, long
encounters, many draws, ranged attackers taking no damage).

### Reference scenarios (measured)

500 battles each with the example pack's policy, weapons and NPC
definitions (`bench/results/combat-scenarios-0.14.json`). Statistics are
20 unless said; "+20" doubles one statistic. 95% Wilson intervals.

| scenario | result | draws | mean length |
|---|---|---|---|
| equal fighters | A 47.2% (42.9–51.6), B 50.0% (45.6–54.4) | 2.8% | 27.4 s |
| Strength +20 against equal | 60.6% (56.3–64.8) | 0% | 24.7 s |
| Speed +20 | 82.4% (78.8–85.5), flagged | 0% | 24.8 s |
| Durability +20 | 60.0% (55.7–64.2) | 2.4% | 29.3 s |
| Reflexes +20 | 77.0% (73.1–80.5) | 1.4% | 29.5 s |
| Perception +20 | 80.0% (76.3–83.3), flagged | 2.6% | 23.3 s |
| Strength 40/Speed 10 against Speed 40/Strength 10 | Fast 73.8% (69.8–77.5) | 0% | 25.9 s |
| sword against war hammer | sword 65.6% (61.3–69.6) | 0% | 28.6 s |
| mail against leather | mail 64.0% (59.7–68.1) | 0% | 36.8 s |
| armed against unarmed | armed 100% (99.2–100), flagged | 0% | 31.2 s |
| swordsman against an archer two rooms away | swordsman 80.8% (77.1–84.0), flagged | 0% | 37.1 s |
| complete set against partial set | complete 72.4% (68.3–76.1) | 2.2% | 25.9 s |
| one fighter (all 40, 200 health) against three | group 100% (99.2–100), flagged | 0% | 20.1 s |
| archer against a target that keeps moving | archer 63.8% (59.5–67.9) | 0% | 44.4 s |
| archers in cover against archers in the open | covered 96.8% (94.9–98.0), flagged | 1.0% | 26.8 s |

What this says about the reference policy: a doubled statistic wins
60–82% of duels, none guarantees a win; Speed, Perception and Reflexes
(which act on timing, accuracy and defense) are worth more than Strength
and Durability (which act on damage), so a game that wants them even
should reweight `damage_stats` or `timing.curve`. Equipment and numbers
matter more than any single statistic. The flags are the report doing
its job; a game tunes its policy against its own scenarios.


## Content-pack DSL

```ruby
combat_policy random: 1.0, accuracy: { base: 0.8, attack: { perception: 0.6, speed: 0.2, reflexes: 0.2 } }
combat_mode :hybrid, auto_attack: true, manual_defense: true, default_stance: :dodge
range_band :melee, meters: 2, melee: true, order: 2
projectile_type :arrow, behavior: :direct, speed: 60, visibility: 35, recover: 0.5
area_pattern :blast, shape: :radial, rooms: 5, depth: 1, falloff: 0.5, targets: 12
combat_action :heavy, category: :heavy_attack, kind: :attack, uses: :weapon, prep: 0.8, mult: 1.6,
                      stagger: 0.25, costs: { stamina: 6 }, cooldown: 4
hit_anatomy :humanoid do
  part :head, weight: 1, vital: true, covers: %w[head face]
end
injury_type :fracture, types: %w[blunt], parts: %w[arms legs], threshold: 25, heal: 7200, disable: true
combat_state :stunned, priority: 60, duration: 2.5, restricts: %w[all]
combat_behavior :cautious, aggression: 0.3, caution: 0.9, flee_at: 40, cover: true, ranged: true
death_policy :npc_death, outcome: :death, corpse: true, items: :corpse, decay: 600
reward_policy :standard, distribution: :contribution, purse: true, loot: true
combat_scenario :duel, battles: 1000, seed: 1, sides: [{ name: "A", stats: { all: 20 } }, { name: "B", stats: { all: 20 } }]

combat_formula(:damage) { |comps, ctx, api| comps }       # replace or adjust a stage
combat_restriction { |attacker, target, api| "Not during the festival." if api.world_time.festival? }
combat_action_check(:heavy) { |act, api| "Too tired." if act.actor.flag?("exhausted") }
combat_occupants { |combatant, api| combatant.crew }      # for vehicle systems
on_combat_event(:damage_applied) { |e, api| ... }
```

All records are also global records (`combat_mode`, `range_band`,
`projectile_type`, `area_pattern`, `hit_anatomy`, `injury_type`,
`combat_state`, `combat_behavior`, `death_policy`, `reward_policy`,
`combat_scenario`, `combat_action`, `combat_policy`) editable in the
geography draft. Prototypes take a `combat` field: `behavior`, `anatomy`,
`death`, `reward`, `natural` (natural weapons), `actions`, `protected`,
`aggressive`, `hostile`, `mode`, `assist`, `allies`, `scale`, `immune`,
`sensor_rooms`. Exit flags: `window`, `barrier`, `opaque`, `nofire`,
`low`.

## Policy reference

The defaults (`Combat::DEFAULT_POLICY`); every number is checked (finite,
bounded) when definitions load.

| key | default | meaning |
|---|---|---|
| default_mode | hybrid | mode of new engagements |
| random | 1.0 | 0 = deterministic rolls (tests, previews) |
| stat_ref | 20 | the reference statistic in ratio and saturating formulas |
| timing | prep 0, exec 0.6, recovery 0.8, reaction 0.25, factor 0.35–2.5, curve 0.35 | action timing and speed scaling |
| accuracy | base 0.8, attack/evade weights, min 0.05, max 0.97, per_room 0.08 | hit chance |
| detection | base 0.85, perception, per_room 0.1 | perceiving an attack |
| defense | dodge/block/parry/… base, weights, against, exec, multi | defenses |
| damage | rounding, glancing 0.5, partial 0.5, unarmed 1–3, falloff | damage |
| damage_stats | physical: strength 1.5, energy: ability_output … | statistic bonus per category |
| mitigation | subtractive, durability 0.5 (physical), layers 0.5, max 0.9 | mitigation |
| crit | enabled, base 0.05, max 0.35, multiplier 1.5, fumble 0.02 | critical hits |
| range_model | rooms | rooms, physical, hybrid |
| max_rooms | 10 | furthest any ranged attack or scan goes |
| projectiles | max_active 5000, per_actor 8, max_life 30 s, max_rooms 12 | projectile limits |
| area | max_rooms 25, max_targets 50, max_persist 5 | area limits |
| pvp / safe_flag / friendly_fire | false / safe / false | rules |
| logout / logout_seconds / linkdead | block / 15 / defend | leaving a fight |
| death / reward | per kind | policies used |
| threat | damage 1, decay 0.05, switch 1.2 | NPC targeting |
| wear | weapon 0.5, armor 0.05, shield 0.2, flush 1 | equipment wear |
| flood | 6 per second, burst 10 | command flood limit |
| scale | hit 0.08, max 0.3 | hit bonus against bigger targets |
| vital | health | the resource whose exhaustion is defeat |

## Ruby API

```ruby
c = engine.combat
c.engage(attacker, target)            # starts or joins an engagement
c.act(who, "heavy", target: t)        # declares an action (ValidationError if not allowed)
c.cancel(act); c.leave(actor); c.end_engagement(eng)
c.control(pilot, vehicle); c.release_control(pilot); c.combatant_of(pilot); c.controller_of(vehicle)
c.set_state(e, "stunned", duration: 2); c.apply_injury(e, c.defs.injury("cut"), part: "arms")
c.alive?(e); c.injuries(e); c.states(e); c.history(e); c.export_log(id); c.summary
Combat::Simulation::Runner.new(nil).run("equal_duel", battles: 1000)    # headless
```

## Who may use an action

(1.0.11) `users: :npcs` on a `combat_action` makes it a creature's or
companion's own: characters can't perform it and don't see it. A
character's list (`combat actions`, GMCP `Char.Combat`) also leaves out
techniques' actions not learned and natural-weapon attacks a person
doesn't have.

## Players' commands

`attack`/`kill`/`k`/`hit`, `target`, `assist`, `defend`/`stance`,
`block`, `parry`, `dodge`, `counter`, `grapple`, `escape`, `approach`
(`advance`), `retreat`, `flee`, `disengage`, `scan`, `aim`, `shoot`,
`fire`, `throw`, `load` (reload a weapon), `takecover`, `surrender`,
`perform <action>` (1.0.11: by display name, "perform rampart stance [who]"),
`combat [history|actions|mode]` (`combat actions`: the actions you may use,
by name), `consider`,
*(1.0.12)* `combat settings|compact|standard|cinematic|detailed|filter|summary|hud|effects|cooldowns`,
`cooldowns`, `affects`, `target` alone (your target, or a boss's banner):
how fights are told is [Presentation: combat presentation](PRESENTATION.md#combat-presentation),
`injuries`, `duel`, `spar`. Names and aliases can be changed with
`combat.commands`.

### Technique shortcuts (1.0.16)

A player's and administrator's guide: [AUTOMATION.md](AUTOMATION.md).

A technique can be used by a short word or by its name, with whom after it:
`tf bandit` or `twin fang bandit` does what `perform twin fang bandit` does
(every check, cost, cooldown and timing), at your current target when no one
is named.

- **Defaults** are content's: a combat action's `aliases`
  (`combat_action :twin_fang, aliases: %w[tf]`, or another pack's
  `configure_combat_action :twin_fang, aliases: %w[tf]`). When content loads,
  an alias that is badly formed (a letter, then up to 11 letters or digits),
  a command's name or alias, a direction, a reserved word (`alias`,
  `autotech`, `rotation`, `perform`, `quit`, `help`, `look`, `say`, `tell`,
  `who`, `abilities`, `combat`, `target`, `attack`, `flee`, `kill`, `stop`,
  `yes`, `no`, `all`, `self`, `me`, `here`), or two actions' is reported
  (an error to `--check-content`) and not used. A creature's own actions
  (`users: npcs`) have none.
- **A player's own**: `alias <word> <technique>`, `alias remove <word>`
  (a default too, for them), `alias reset <word | all>`, `alias` (yours),
  `abilities aliases` or `alias all` (every technique you know, with its
  shortcuts). They are kept on the character by the action's id
  (`tech_aliases`), so a renamed technique keeps them, through saves,
  restarts and copyovers. At most `combat.aliases.max_personal` (100).
- **Reading a line**: a command's exact name or alias; your own shortcut;
  a default; a command's abbreviation; an exit; a technique's name (the
  longest run of words that is one name, or that starts exactly one; a
  single word that only starts a name must be 4 letters or more). A command
  always wins: a technique whose name begins with a command's word ("Fire
  Lance" with `fire`) is reached by `perform` or a shortcut. A shortcut that
  shadows a command's abbreviation says so when made.
- **Never the wrong technique**: a word or the start of a name that fits two
  techniques you know (usable now or not) runs nothing and lists them;
  `perform` does the same (before 1.0.16 it took the first). A default for a
  technique you don't know isn't a shortcut for you; your own for one you
  can't use now says why.
- Settings: `combat.aliases.enabled` (true), `combat.aliases.names` (true:
  names work as commands), `combat.aliases.max_personal` (100).

### Automatic techniques (1.0.16)

`autotech` lets a player choose techniques to be used for them in a fight,
in their order, when conditions hold. When the combat system's own
automatic attack comes round (the fighter idle, in a fight, able), it asks
`Combat::AutoTech` first: the first entry that is ready is used through
`Combat#act`, exactly as if typed (every validation, cost, cooldown,
timing, refusal); with none ready, the basic attack goes on. Nothing is
scheduled of its own, nothing computes damage, nothing runs per player
outside the combat timeline.

- **Commands**: `autotech` (the status box), `on`, `off`, `add <technique>`,
  `remove`, `enable`, `disable` (kept in place), `priority <technique> <n>`,
  `condition <technique> <condition | always>`, `target <technique> <who>`,
  `reserve <resource> <n% | off>`, `reserve override <technique> on|off`,
  `refresh <technique> on|off`, `ultimates on|off`, `announce on|off`,
  `clear`. A technique is named as anywhere (its name, a shortcut, the start
  of one name).
- **Order**: entries are tried by priority; one that isn't ready is passed
  over, never waited on. Statuses: Ready, CD (cooldown), Unavailable (a
  technique they can't use now: a set's power, a lent ability; the entry is
  kept), Missing equipment, Conditions not met, No valid target, Already
  active (a state it sets that the target has: not refreshed unless
  `refresh on`), Not enough resources, Below reserve, Can't now (the
  action's own check refused: range, a weapon, a restriction), Failed:
  waiting (it was refused when used: passed over for `combat.autotech.retry`
  seconds, 4), Needs ultimates on, Not allowed, Disabled, Gone.
- **Manual first**: a typed action is used before anything automatic (the
  automatic attack only runs when the fighter is idle; a typed one queued
  behind the current action goes next).
- **Conditions** are a restricted language parsed into a small tree, never
  code: `self.hp < 40%`, `self.stamina >= 30` (an amount), `target.hp <= 25%`,
  `companion.hp < 50%`, `party.hp < 60%` (the lowest of you, your companions
  and your party here), `enemies >= 3`, `self has <state>`, `self lacks
  <state>`, `target has <state>` (a state's id or name; one that doesn't
  exist is refused), `after block|dodge|parry|defense` (within
  3 s), `weapon <class, category or word of its name>`, `transformed`, `not
  transformed`, `target.distance <= 1` (rooms), `target in melee`, `target at
  range`, `outnumbered`, `always`; joined by `and` and `or` (`and` first). Any
  resource the game has works (`hp`, `sta`, `eng`, `mp` are short for
  health, stamina, energy, mana). At most `combat.autotech.max_conditions` (6)
  parts and 200 characters; a condition that no longer reads is never true.
- **Targets**: `opponent` (your target), `self`, `companion` (the most hurt of
  yours here), `party.lowest_hp`, `enemy.highest_threat` (the enemy most set
  on you), `enemy.lowest_hp`, `enemy.nearest`, `leader.target` (your party
  leader's). An enemy target is always someone already fighting you:
  automation never starts a fight. Whom a technique is for comes from the
  action's `auto_target` (`enemy`, `ally`, `self`, `area`; else its kind:
  attacks at enemies, defense and utility for yourself or an ally); a target
  that doesn't fit is refused when set. Visibility, range, safe rooms and
  PvP are the action's own checks.
- **Reserves**: a technique is not used if it would leave a resource below
  the reserve (percent of its maximum), unless the entry may (`reserve
  override`); never below what it actually costs.
- **Ultimates**: content marks an action `automation: permission` (an
  ultimate, a transformation, a summoning) and it is used only after
  `autotech ultimates on`; `automation: never`, and `combat.autotech.restricted`
  (action ids), are never used automatically.
- **When it stops**: outside a fight (there is no automatic attack), for a
  fighter who is down, for a player not connected (link-dead: the existing
  policy goes on, automation doesn't).
- **Kept** on the character (`autotech`: on, ultimates, announce, reserves,
  entries by the action's id with priority, target, condition, refresh,
  override); an older character gets defaults. Last use and a failure's pause
  are in memory only.
- **Settings**: `combat.autotech.enabled` (true), `pvp` (true: automation
  against players' combatants is allowed where PvP is), `max_entries` (10),
  `max_conditions` (6), `retry` (4), `restricted` ([]), `default_reserves`
  ({}), `announce` (true: each automatic use is marked "[auto] Twin Fang"),
  `max_profiles` (8), `gmcp` (true).

#### Where automation may land (1.0.18)

An automatic area technique (`auto_target: area` or a pattern) is used only
when someone it may hit is fighting the user's side, and where it lands
(`Combat::Area#pattern_targets`, after the usual safe-room and impact
restrictions) `AutoTech#impact_allowed?` keeps only those already fighting
the user or, for a companion, its owner, and none barred by
`combat.autotech.pvp`. With PvP automation off, the player behind a
combatant is its character, its controller, or a companion's owner, on
both sides. A target with no straight-line route (`distance_rooms` nil) is
neither within a room nor in melee nor at range, for `enemies`,
`target.distance` and `target in melee|at range`.

#### Saved rotations

`rotation` keeps named copies of the list (entries, reserves, the
ultimates permission, companions' lists): `rotation` (names; the one in
use), `rotation create <name>` (the list as it is now, in use), `rotation
save [name]` (the one in use when no name), `rotation load <name>`,
`rotation inspect <name>`, `rotation rename <old> <new>`, `rotation delete
<name>`. Names are matched without regard to case (the start of one
name is enough when only one starts so; two are named back, never chosen
between; `delete` takes the whole name), at most 24 characters,
at most `combat.autotech.max_profiles` (8). Loading changes the list only:
no cooldown, action, queue or state is touched, and whether automation is
on stays as it was. The status box shows the rotation in use, or
"(unsaved)" when the list was changed since.

#### Companions

`companion autotech <companion> ...` takes the same words (`on`, `off`,
`add`, `remove`, `enable`, `disable`, `priority`, `condition`, `target`,
`clear`) for a companion's own list, used when the companion's own
automatic attack comes round, through `Combat#act` with the companion as
the actor: its own resources, cooldowns and checks, with the owner's
reserve percentages kept back from its own pools. Targets add `owner`.
Its behavior mode still decides whether it fights at all; automation never
makes it start a fight. Reserves and the ultimates permission are the
owner's settings, not each companion's. Only techniques the companion
knows (and its body allows: content's own checks) can be added. A
synchronized or combined technique is validated by its own action, which
checks both participants: with the partner away, down or unable it shows
"Can't now" and is passed over.

#### GMCP and the web client

- `Char.Techniques` (at login, when shortcuts change, a technique is learned
  or unlocked, a cooldown of the player's begins, or staff restore them):
  `techniques`, a list of `{name, aliases, usable, ready, cooldown}` for
  what the player knows (`cooldown`: seconds left when sent; clients count
  down).
- `Char.Autotech` (change-only, at login, after a change and while in a
  fight): `on`, `profile`, `profiles`, `ultimates`, `reserves`, and
  `entries` of `{name, alias, priority, enabled, condition, target, status,
  status_text, cooldown}`.

Names only: no internal identifier is sent. The web client draws a
techniques row from them: an "Auto on/off" toggle, each entry's status, and
up to 16 buttons that send a technique's shortcut. `combat.autotech.gmcp`
(true) turns both packages off.

## Staff

`combatadmin` (builders; `sim` admins): `engagements`, `show <id>`,
`log [id]`, `peace <who|here>`, `mode <who> <mode>`,
`injure <who> <injury> [part]`, `heal <who>`,
`state <who> <state> [seconds]`, `state <who> clear <state>`, `stats`,
`sim <scenario> [n]` (a forked process; the game does not pause). Every
change is audited and acknowledged only once saved.

## World Building Studio

The **Combat** tab:

- **Designer**: every combat definition kind as global records, edited in
  the geography draft (drafts, review, publishing with validation,
  revisions and rollback are the Drafts tab's).
- **Attack preview**: an attacker and a defender (statistics, weapon,
  armour, ammunition), an action, a defense, a distance; N trials through
  the real pipeline: timing, costs, detection, defense outcomes, contact
  rates, raw/prevented/final damage with a histogram, and one traced
  strike showing which values came from the controller, combatant, weapon,
  target and environment. Against the draft or live definitions.
- **Trajectory & area**: the rooms a shot passes through from a room in a
  direction (sight, effect, what blocks it); the rooms an area pattern
  covers.
- **Simulator**: scenario batches (up to 500 battles answer at once;
  larger batches are jobs the page polls, up to 100,000), exact replays,
  report export as JSON.
- **Live** (admins): engagements, ending one, exporting its log.

Previews and simulations run in a child process with its own sandbox,
never in the game loop; the worker restarts when definitions change and
closes every inherited socket and file.

API (all need the `build` capability; editing definitions needs `admin`,
as for every global record; live view, logs and ending fights need
`admin`):

| route | |
|---|---|
| `GET /api/combat/defs` | live definitions, the draft's, problems, record field types |
| `POST /api/combat/preview/attack` | `attacker`, `defender` (`stats`, `weapon`, `armor`, `ammo`), `action`, `defense`, `rooms`, `trials`, `seed`, `draft` |
| `POST /api/combat/preview/trajectory` | `room`, `direction`, `rooms`, `arcing` |
| `POST /api/combat/preview/area` | `room`, `pattern` (id or object), `direction` |
| `POST /api/combat/simulate` | `scenario`, `battles` (≤ 500 answer directly, more → `202 {job}`), `seed`, `draft` |
| `GET /api/combat/job?id=` | a job's state and report |
| `POST /api/combat/replay` | `scenario`, `seed`, `index` → one battle with its full log |
| `GET /api/combat/live` | summary and engagements |
| `GET /api/combat/log?engagement=` | log entries (last 2,000) |
| `POST /api/combat/peace` | end one engagement (`engagement`) or all; audited |

## GMCP, MSDP, web client

`Char.Combat` (change-only): engaged, mode, controlling, target (name,
band, rooms, direction, condition word), current action (phase, progress),
queue, cooldowns, stance, states, injuries, incoming attacks, available
actions. MSDP: `COMBAT`, `COMBAT_TARGET`, `COMBAT_TARGET_CONDITION`,
`COMBAT_TARGET_DISTANCE`, `COMBAT_TARGET_DIRECTION`, `COMBAT_ACTION`,
`COMBAT_INCOMING`, `COMBAT_INJURIES`. The web client shows a combat line.
Other fighters' health is shown as a condition word, never a number.

*(1.0.12)* `Char.Combat` also carries `boss` (name, rank, label, health %,
phase, phase label, target, notes) and `target.health` for a ranked foe
(an elite, a boss, a world boss: the one exception to condition words),
`effects` (name, kind, seconds left, stacks) and `cooldown_names`. The web
client draws a combat HUD from them ([Presentation](PRESENTATION.md#combat-hud)).

*(1.0.35)* In a rounds fight `Char.Combat` adds `round`, `round_seconds`, `action.stage`
(waiting, preparing, executing, recovering), `action.rounds_left`, `action.rounds`
(`[preparation, execution, recovery]`), `reactions` (names of those that can be made now)
and `last_action` (`name`, `result`: completed, interrupted or cancelled). Only the
reader's own: an opponent's preparation is told in words, to those who can see it.
No new package: clients that ignore the new fields go on as before.

## Persistence

Saved with characters and NPCs (`combat` object): injuries, timed states,
cooldowns, a pending defeat (respawn time), stance, lost and disabled
parts. Corpses are items (`corpse` property) whose decay is rescheduled at
start. Not saved: engagements, actions, projectiles, threat (after a
restart or copyover nobody is mid-fight, reserved costs are released and
nothing is charged twice). Schema 7 (migration 6→7 rewrites nothing; it
stops older engines from loading these files).

At start, NPCs resume like players at login (0.15.1): a pending defeat
recovers on time, timed states expire, bleeding goes on (each bleed
interval is numbered from the injury, so none is skipped or repeated).
Resource operation ids carry a per-boot prefix: act numbers restart with
the process, and an entity remembers recent operation ids (saved with
it), so without the prefix a new act could be taken for an old one and
its hit or cost silently not happen.

## Security and exploit prevention

No Ruby from builders or players: everything editable is data, checked
(types, ranges, finite numbers, references) before it is published; pack
hooks are trusted code from the server's content directory and run
guarded. Commands are flood-limited and timing cannot be skipped; costs
and damage use duplicate-proof transactions; ammunition and loot cannot be
duplicated (tests check it); equipment cannot be swapped mid-attack;
quitting mid-fight is blocked; safe rooms and PvP rules are checked for
every target of an area or cross-room attack; players never see other
players' exact numbers.

## Integration points

**Extensions** (`Combat::System#extend_with`): an engine system answers
questions combat can't (the vehicle system, [VEHICLES.md](VEHICLES.md#combat)
is one). Each answer is optional; `nil` means "not mine":
`authorize?(who, combatant, channel)`, `max_channels`, `vital_for`,
`stat_map`, `scale_of`, `damage_factor`, `hit_bonus`, `weapon_items`,
`occupants`, `listeners`, `defeated` (handled its own way, e.g. a wreck),
`action_restriction`, `injuries?`, `cost_applies?` (a cost in a resource
the entity lacks), `exit_usable?` and `move_combatant` (fleeing and
pursuit move the whole vehicle with everyone aboard), `cover_of` and
`shielded?` (someone enclosed in a vehicle is fought through it, can't
strike out, and isn't caught by area attacks), `fights_in_person?(controller,
combatant)` (true: a controller fights as themselves while still in control,
as a rider does from the saddle; `combatant_of` then answers the
controller, and `controlled(controller)` still names the mount),
`ready_combatant(controller, combatant, action)` (who performs an action,
possibly after a hand-over; may refuse with a ValidationError),
`passive?(e)` (in a fight, but not the one its controller fights with: it
defends, never attacks on its own), `moves_with(e)` (who shares its place:
they flee, disengage and close distance together), `carrier_of(e)` (whose
legs a flight runs on).

**Hand-overs** (1.0.0). `Combat#hand_over(controller, from, to, reason:, delay:)` changes the combatant a controller fights with, mid-fight.

It is all or nothing. Everything is checked before anything changes:
- neither may be grappling;
- `to` must be able to fight;
- in a turn-based fight it must be `from`'s turn;
- `to` must be allowed to fight each of `from`'s opponents (PvP and the other rules are the controller's).

A refusal is a ValidationError, with targets, engagements, queued actions and the caller's settings exactly as they were. Then:
- `to` takes up `from`'s opponents and target, at `from`'s distance;
- `from`'s queued actions, and one still being prepared, are cancelled with their refund policy. A blow already being delivered finishes, recovery and all;
- `to` can't begin anything before `from`'s recovery would have ended, nor before `delay` seconds have passed (the switch itself). What it is told meanwhile waits in its queue;
- `from`'s running cooldowns hold for `to` too, for the rest of the engagement. Its record is the fighter's `inherited_cd`; neither entity's own cooldown record changes;
- in a turn-based fight the switch uses `from`'s turn. A member of a mounted pair that isn't fighting passes its turns at once;
- hostility stays where it was (the opponents may still go for either). Resources, injuries and states stay each one's own;
- it publishes `combat_combatant_switched` (controller, from, to, reason).

So no switch buys a controller time, a fresh cooldown, free costs or an extra turn.

`Combat#ready_combatant(controller, action, targets:, dir:, room:, item:, data:)` is what commands and `act` use to pick the performer. `Combat#preflight!(controller, actor, action, ...)` takes the same arguments. It checks that the action could be declared and paid for, exactly as asked (every target, a direction, a room, an item, its data), without declaring, reserving or spending anything. It works on copies, so the caller's arguments come through untouched.

An automatic hand-over runs `preflight!` first, so a request that would fail changes nothing.

In a turn-based fight, queued actions begin only on their actor's turn, including when a hold ends mid-round.

An action that is still being delivered when the fight is handed over starts its cooldown when it completes, and that cooldown holds for the new combatant too.

An action may say whose it is when ridden: `mounted: :rider`, `:mount` or `:active`. See [VEHICLES.md](VEHICLES.md) under "Mounted combat". *(1.0.0, the party system,
[PARTIES.md](PARTIES.md#combat))* `ally?(a, b)` (true: on the same side,
spared by area attacks and stray shots without friendly fire),
`attack_restriction(controller, target_controller, combatant, target)`
(why not: a party without friendly fire), `reward_weights(victim,
weights, info)` (a defeat's shares, re-weighted: a party's distribution;
`info[:room]` is where it fell; nil: not mine; an empty hash is an
answer, and then no one is rewarded)
and `distribute_loot(victim, drops, into, weights, defeat)` (true when it
placed the loot itself).

Still open:

- **Skills, spells, classes**: actions are records; `combat_action_check`
  and `combat_formula` hooks; costs in any resource; states and
  injuries for effects.

## Performance (measured)

Measured on this development machine: 2 vCPUs, Ruby 3.3.6 without YJIT,
epoll reactor. The target server (dedicated AMD, 2 vCPU, 12 GB) should be
at least as fast; YJIT, if its Ruby has it, should help further
(not measured).

### Live: the bench world with fights (`bench/combat.rb`)

The world: 25,689 rooms, 10,002 NPCs with the autonomous simulation
running, statistics, resources, equipment, 1,000 player characters with
swords. On top of that, all at once: N one-on-one engagements (half player
against NPC, half NPC against NPC, sparring partners and wolves, health
topped up so fights go on), archers shooting arrows at targets two and
three rooms east along city streets, and a room-wide shockwave about 5
times a second. 60 s steady state each; loop latency probed every 50 ms.

| | no combat | 100 fights + 20 archers | 250 + 50 | 500 + 100 | 1,000 + 200 |
|---|---|---|---|---|---|
| process CPU | 18.9% | 48.7% | 71.1% | 91.9% | 99.8% |
| loop latency p50 | 0.21 ms | 0.49 ms | 0.96 ms | 2.9 ms | 16.9 ms |
| loop latency p99 | 2.4 ms | 23.1 ms | 37.3 ms | 54.3 ms | 70.2 ms |
| loop latency max | 28 ms | 56 ms | 64 ms | 156 ms | 228 ms |
| strikes resolved / s | – | 143 | 355 | 702 | 968 |
| injuries / s | – | 35 | 86 | 167 | 202 |
| projectiles launched / s | – | 6.0 | 15.0 | 30.8 | 44.3 |
| projectiles in flight (avg / max) | – | 3.1 / 10 | 8.1 / 25 | 18.2 / 56 | 72.1 / 120 |
| combat timeline, share of wall time | – | 26% | 50% | 73% | 79% |
| GC time in 60 s (major GCs) | 1.4 s (5) | 2.9 s (7) | 4.3 s (9) | 5.8 s (9) | 7.1 s (9) |
| RSS | 268 MB | 294 MB | 327 MB | 379 MB | 458 MB |
| full snapshot serialisation | 0.61 s | 0.77 s | 0.94 s | 1.40 s | 1.51 s |

Reading it: up to a few hundred simultaneous fights the game stays
responsive (p99 under 40 ms at 250 fights, with a typical tick under
1 ms). At 1,000 one-on-one engagements plus 200 archers the single game
loop is saturated (100% of one core): combat keeps going at about 970
strikes a second and the loop still answers within 17 ms (p50) and
70 ms (p99), because a wake-up of the combat timeline runs at most
`combat.batch_ms` (15 ms) of whole instants before letting input and other
tasks through. Before that bound the same run had p50 222 ms and p99
652 ms.

Micro-benchmarks in the 1,000-fight world (p50 / p99): one strike
through the whole pipeline 0.35 / 1.5 ms; declaring an action 0.11 /
0.31 ms; building a `Char.Combat` payload 0.48 / 0.76 ms (sent only on
change, at most every `protocol_interval`, with the action list
recomputed at most once a second).

### Headless (`bench/combat_sim.rb`)

`equal_duel` (two sword fighters with all statistics 20), battles split
over 2 forked processes, each its own sandbox:

| battles | wall time | battles / s | strikes / s | simulated combat time | per-process peak RSS | result |
|---|---|---|---|---|---|---|
| 10,000 | 135.9 s | 73.6 | 3,738 | 2,022× real time | 64 MB | A 48.2% (47.2–49.2), B 48.8% (47.8–49.8), draws 3.0% |
| 100,000 | 1,418.4 s | 70.5 | 3,578 | 1,935× real time | 64.5 MB | A 48.9% (48.6–49.2), B 48.3% (48.0–48.6), draws 2.8% |
| 1,000,000 | **not run**; estimated about 3.9 hours on 2 processes at the measured rate | | | | | |

Memory stays flat (reports are summed in chunks of 5,000 battles). One
process does about 37 battles a second; throughput scales with processes
until the cores are used. Studio simulations and `combatadmin sim` run the
same code in a forked worker, so the game loop is not affected.

### Measuring

```sh
KEEP=1 ruby bench/autonomy.rb --seconds 5 --warmup 20     # builds and keeps a world (prints its directory)
ruby bench/combat.rb WORLD_DIR --seconds 60 [--pairs 1000 --archers 200 | --no-combat] --out FILE
ruby bench/combat_sim.rb --battles 100000 --procs 2 --out FILE
```

Results: `bench/results/combat-0.14-*.json`, `combat-sim-*.json`,
`combat-scenarios-0.14.json`.


## Tests

73 combat tests (plus the existing suite, which still passes):

| file | what |
|---|---|
| `test/unit/test_combat.rb` (20) | definitions as content, dormancy, engagements, modes (manual, automatic, turn-based, real-time/hybrid share one pipeline), timing and reaction, command spam, interrupted preparation refunds, cooldowns across logout, simultaneous defeats, no statistic guaranteeing anything, and the controller/combatant/target requirements listed above |
| `test/unit/test_combat_equipment.rb` (11) | weapon profiles (two-handed, natural, unarmed), dual wielding, equipment modifiers and sets in combat, broken weapons, wear (gathered and flushed), armour by part with layers and a cap, immunity only when declared, shields, parry and counters that do not chain, dodge costs and being overwhelmed, interception, no swaps mid-attack |
| `test/unit/test_combat_ranged.rb` (14) | scan and range along a line, no shooting round corners or through a window, hidden exits, an arrow travelling room by room, a door shut in flight, moving targets and homing, projectiles keeping launch identities, interception, deflection, expiry, ammunition never spent for nothing or duplicated, thrown weapons landing, area bursts with falloff sparing safe rooms, cross-room PvP and safe zones, NPCs answering attacks from out of reach |
| `test/unit/test_combat_advanced.rb` (16) | hit locations, injuries and their effects, bleeding and healing, states (restrictions, expiry, priority), grappling and escape, NPC death with corpse, loot lock and rewards once, player defeat and respawn, duels and spars, kill objectives, AI (fleeing, surrendering, aggression, allies helping, berserkers), darkness and weather, no quitting mid-fight, hooks that return NaN, bounded recursion |
| `test/unit/test_combat_properties.rb` (7) | **property**: random builds and seeds keep health within 0..max, stamina non-negative, chances in [0, 1], mitigation never adding damage, both sides landing and defending; ammunition conserved; the simulator deterministic and isolated (two sandboxes, exact replays). **fault injection**: a hook that raises, targets and shooters vanishing mid-action and mid-flight, a full disk during a fight (combat goes on; the save succeeds once the disk is back). **stress**: 150 simultaneous engagements for 20 s |
| `test/integration/test_combat.rb` (3) | Telnet commands with change-only `Char.Combat`, safe rooms and consent, the Studio's Combat tab over HTTP (permissions, previews in the worker, deterministic previews, trajectory and area, direct simulations and jobs while the game keeps answering, replays, draft definitions previewed before publishing, publish validation, rollback, live view, log export, ending fights) |
| `test/integration/test_rpg_processes.rb` `TestCombatProcesses` (2) | the real launcher: injuries and states survive SIGKILL; a fight through copyover ends cleanly with no reservation kept |


## Limitations

- **Throughput of the game loop.** Combat runs on the single game loop.
  At full load a resolved strike with its defense, AI decision, messages,
  area attacks and garbage collection costs about 0.8 ms of loop time in
  the bench world on this machine (0.56 ms of CPU per strike in the
  headless simulator). About 250 simultaneous one-on-one fights keep p99
  under 40 ms; 1,000 fights plus 200 archers saturate the loop (it stays
  responsive, p99 70 ms, but has no headroom). Simulations use separate
  processes and scale with cores.
- **1,000,000 battles were not run.** 10,000 and 100,000 were measured;
  1,000,000 is an extrapolation (about 3.9 hours on 2 processes here).
- **Pending defeats, injuries and states are saved; fights are not.** A
  restart or copyover ends every engagement (by design), and injuries or
  states caused in the last seconds before a SIGKILL are lost with the
  rest of the unsaved world state (staff changes are acknowledged only once
  saved).
- **Wear lands in whole points.** Less than `wear.flush` durability per
  item waits until its holder leaves combat; a crash loses it.
- **Geometry.** Straight lines follow one compass direction (or a
  builder's explicit sightline); there is no line of sight through
  diagonal room layouts that are not linked by exits, and no elevation map
  beyond a room's attribute.
- **AI.** Behaviours are parameterised rules (target choice, thresholds,
  ranged, cover, pursuit), not planning; group tactics are limited to
  alerting and assisting allies.
- **Balance.** The reference policy is a starting point. Its measured
  results (above) are for the example pack's weapons and NPCs; a game's
  own content needs its own scenarios.
- **Not implemented:** mounted, vehicle and mobile-suit combat beyond the
  control interfaces; races, classes, skills, spells, transformations.

