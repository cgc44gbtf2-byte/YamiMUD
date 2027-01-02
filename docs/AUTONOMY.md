# YamiMUD 0.9.0: Autonomous NPCs and an Interactive World

0.9.0 turns 0.8's world into one that changes by itself. NPCs can decide what to do from their needs, personality, memory and relationships. Players can talk to them in branching dialogue. Shops run out of stock and restock, merchants have money, and prices can follow supply. Levers, gates, furniture and structures have state, links, durability and repairs. Resource nodes deplete and regrow. Fires, floods and the like spread, decay and leave marks.

Everything from 0.8 is kept: pure Ruby, room-and-exit movement, the Ruby DSL, flat-file transactional persistence, the building tools and the networking work. There are still no character statistics, combat formulas, races, classes or lore. Needs and personality traits are numbers the decision system uses; they never touch player characters.

Contents:
1. Architecture
2. Autonomous NPCs
3. Dialogue
4. Economy
5. Interactive objects
6. Natural resources
7. Environmental simulation
8. Builder commands and editors
9. Content pack DSL and API
10. Persistence and crash recovery
11. Performance
12. Tests
13. Limitations

---

*(1.3.0)* What happens by itself when somebody comes, touches, fights or waits is made with [triggers](TRIGGERS.md) and [timers](TIMERS.md); every `requires` list takes any [condition](CONDITIONS.md). Areas travel as [files](PORTABLE.md).

## 1. Architecture

| Piece | Files | Responsibility |
| --- | --- | --- |
| Mind specs | `ai/spec.rb` | Validates prototype `mind` data |
| Mind state | `ai/mind.rb` | Needs, memory, relationships, knowledge, current activity of one NPC |
| Activities | `ai/activities.rb` | Built-in activities (sleep, eat, work, travel, trade, socialize, investigate, gather, flee, wander) and content-defined ones |
| Decision context | `ai/context.rb` | What an activity sees: the NPC, its mind, helpers over the world |
| Brain | `ai/brain.rb` | Decision queue, budgets, detail levels, perception and stimuli (`engine.brain`) |
| Dialogue | `gameplay/dialogue.rb`, `session/handlers/conversation.rb` | Branching dialogue and the conversation prompt |
| Economy | `gameplay/economy.rb` (+ `commerce.rb`) | Stock, merchant money, budgets, restocking, supply pricing |
| Interactions | `interact/specs.rb`, `interact/system.rb` | Mechanisms, links, durability, furniture, resource nodes (`engine.interactions`) |
| Dynamics | `interact/dynamics.rb` | Condition intensity, spread, decay, interactions, recovery (`engine.dynamics`) |
| Commands | `commands/builtin/interaction.rb`, `gameplay.rb` | Player and builder commands |

**The design rules from 0.7 and 0.8 still hold:**
- One thread owns the world.
- Long work is sliced.
- Every change goes through the snapshot transaction.
- Nothing scans the world during play.

The new systems keep to these rules as follows:
- **Event-driven scheduling.** Each system has one time-ordered queue and one scheduler task:
  - NPC decisions (`ai.tick`);
  - condition updates (`env.dynamics_tick`);
  - one task per regenerating resource node and per restocking shop.

  Work happens only for what is due.
- **Bounded budgets.** At most `ai.decisions_per_tick` decisions and `ai.tick_budget_ms` of loop time per decision batch. At most `env.max_updates_per_tick` condition updates per batch, and no spreading beyond `env.max_active` simulated conditions. Anything left waits for the next batch, and the delay is reported (`ai.lag_ms`).
- **Indexes.** The brain and the interaction system each keep indexes:
  - **Brain:** minds by area, for stimuli.
  - **Interaction system:**
    - mechanisms by link channel;
    - resource nodes by what they yield;
    - furniture users.

  Records, shops and quests keep the 0.8 index. Paths use the area graph described below.
- **Cached pathfinding.** Paths are cached per structure version. 0.9 adds an *area graph*: which areas have exits into which. Long trips are routed area by area, so each search is bounded by one area's size, not the world's (see §11).
- **Simulation detail.** In areas without players, NPCs decide `ai.low_detail_factor` (4) times less often. They travel by arriving after the time the walk would take, without moving room by room.

## 2. Autonomous NPCs

An NPC is autonomous when its prototype has a `mind`. All other NPCs keep 0.8's lightweight routines, routes and reactions, and cost nothing here. When a prototype has both, the mind wins.

```
medit baker set mind {"personality": "cheerful", "occupation": "baker",
                      "home": "town:cottage", "work": "town:bakery", "market": "town:square",
                      "work_hours": "5-13", "wage": 4, "food": ["town:bread"],
                      "traits": {"sociability": 0.8},
                      "schedule": [{"at": "21-5", "activity": "sleep"}],
                      "activities": ["sleep", "eat", "work", "socialize", "travel", "wander"]}
```

| Field | Meaning |
| --- | --- |
| personality | A `personality` definition (content pack): default trait values |
| traits | Own trait values 0–1. Built in: `sociability`, `diligence`, `curiosity`, `courage`, `greed`, `caution`; content packs may use more |
| occupation | An `occupation` definition (hours, wage, a `work` hook) or just a word |
| home, work, market | Rooms the NPC knows from the start |
| work_hours, wage | When it works and what it earns per game hour (into its own wallet) |
| needs | Per-NPC overrides: `{"hunger": {"decay": 8, "start": 50}}` |
| activities | Which activities it may choose (default: all built-in ones) |
| schedule | Scheduled activities: `{"at": "22-6", "activity": "sleep", "weight": 1}` strongly favour an activity in those hours |
| food, gather, sells | Items it eats, resources it gathers (by what they yield), items it sells |
| detail | `auto` (default), `full` or `low` simulation detail |
| memory | How many memories it keeps (default 20) |

**Needs.** Every need is a number from 0 to 100; 100 means satisfied. Needs decay per *game* hour: energy 4, hunger 6, social 3, purpose 5, curiosity 2. Safety recovers by itself (decay −20). Content packs add needs (`need :faith do decay 2; start 50 end`). Needs are brought up to date only when the NPC decides; nothing sweeps them.

**Deciding.** Every activity gives itself a score for the current situation. The NPC starts the activity with the highest score (with a little noise and a small bonus for continuing), and an activity scored 0 is never chosen. If a destination is unreachable, the NPC avoids that destination for five minutes and takes its next-best option. The NPC walks to the destination at its pace, performs the activity, and stays busy for the time the activity says. When that time ends, the activity's `finish` runs with the game time spent (for example, sleep restores 25 energy per hour) and the NPC decides again.

| Activity | Chosen when | Where | Does |
| --- | --- | --- | --- |
| sleep | energy low; much more at night | home | `sleeping` flag; restores energy per hour |
| eat | hunger low and food at hand, at home, or at a known shop it can afford | – / home / shop | eats carried food, buys food, or eats at home |
| work | diligence × work hours × lack of purpose | work | occupation `work` hook; purpose and wage per hour |
| travel | going home at dusk and night (caution) | home | – |
| trade | it carries things it sells and knows a shop that buys them (greed) | that shop | sells through the shop system |
| socialize | sociability × lack of social | company here, a friend's room, the market | chats: relationships both ways, memory, social need |
| investigate | curiosity × salience of something noticed elsewhere (courage if dangerous) | that room | learns shops and resources there |
| gather | it gathers something it knows of or can find nearby | the node's room | harvests through the resource system |
| flee | danger here, or safety low (less with courage) | home if safe, else the nearest safe room within 4 exits | remembers and learns the danger |
| wander | baseline, more with curiosity | a neighbouring room | perceives the room |

**Memory.** A memory is a short record: kind, subject, room, time and salience from 1 to 10. Repeating a memory refreshes it instead of storing a copy. When memory is full, the least salient, oldest memory is forgotten. Memories come from:
- players seen (`saw`);
- people met (`met`), conversations (`talked`) and trades (`traded`);
- things noticed (`noticed`) and dangers fled (`fled`);
- dialogue effects (`remember:<kind>`) and content packs.

**Relationships.** For each character (`c:<name>`) or NPC (`n:<id>`), an NPC keeps affinity (−100 to 100) and familiarity (0 to 100). The NPC keeps up to 32 relationships, dropping the least familiar first. Relationships change through:
- seeing someone and chatting (both NPCs' views change);
- being talked to and trading with a keeper NPC;
- dialogue effects (`affinity:<n>`);
- the content-pack API.

Dialogue can check relationships (`affinity>=10`, `familiarity>=5`).

**Knowledge.** An NPC keeps up to 48 facts:
- its home, work and market;
- shops (`shop:<key>`);
- resources (`resource:<proto>`);
- dangers (`danger:<room>`).

It learns them by perceiving rooms it reaches, by finding resource nodes, and by fleeing. Content packs can add facts too.

**Awareness and reactions:**
- A player arriving in a room with NPCs, or an NPC arriving where players are, is noticed.
- A dangerous condition (`ai.danger_conditions`, or a `condition_type` with `danger`) appearing in a room, area or zone is noticed by the minds there, which then reconsider within a few seconds and usually flee or investigate.
- Weather changes nudge some minds in that region to reconsider.
- `api.danger(room, level:, seconds:)` raises an alarm in a room and its neighbours.

Sleeping NPCs only wake for something salient.

**Inspection.** `mind <npc>` shows needs, traits, the current activity, the top options with scores, the detail level and when the next decision is due. `mind <npc> memory | relations | knowledge | think` shows each part, or forces a decision now.

## 3. Dialogue

Set a dialogue on an NPC prototype (`medit <proto> set dialogue <id>`). `talk <npc>` then opens a conversation:
- the NPC's text, then numbered choices;
- typing a number picks a choice, and `bye` ends the conversation;
- any other command still works while the conversation is open;
- walking away ends it.

NPCs without a dialogue keep 0.8's greeting and quest offers.

Builders write dialogues as records (`recedit dialogue <id> in global ...`, fields `name`, `start` and `nodes`, validated when set). Content packs can also define them in the DSL (§9).

```json
{"hello": {"text": "Flour's dear this year.",
           "redirect": [{"if": ["quest:sacks"], "to": "thanks"}],
           "choices": [{"text": "Need help?", "to": "job", "if": ["!quest_active:sacks"]},
                       {"text": "Buy a map (5)", "to": "hello", "do": ["charge:5", "give:town:map"], "once": true},
                       {"text": "Bye", "to": "end"}]},
 "job":    {"text": "Find my sacks?", "do": ["accept:sacks", "affinity:5", "remember:helping"]},
 "thanks": {"text": "My sacks!", "do": ["complete:sacks"]}}
```

Node fields:
- `text`;
- `redirect`: the first `{if, to}` whose conditions hold jumps to another node, which gives conditional responses;
- `do`: effects run on entering;
- `choices`: `{text, to, if, do, once}`;
- `next`: continue automatically to another node;
- `end`: finish after showing.

**Conditions** (any of them can be negated with a leading `!`):
- `flag:<f>` and `item:<proto>`;
- `quest:<id>` (completed), `quest_active:<id>`, `quest_available:<id>`;
- `faction:<id>>=<n>`;
- `affinity>=<n>`, `familiarity>=<n>`, `memory:<kind>` (the NPC's view of this player);
- `seen:<node>` (this player's history), `money>=<n>`, `phase:<day phase>`.

**Effects:**
- flags: `set_flag:<f>`, `clear_flag:<f>`;
- items and money: `give:<proto>`, `take:<proto>`, `pay:<n>`, `charge:<n>`;
- standing: `reputation:<faction>:<n>`, `affinity:<n>`;
- quests: `accept:<quest>`, `complete:<quest>` (through the quest system, with its checks and rewards);
- `remember:<kind>`, `action:<world_action>`;
- flow: `goto:<node>`, `end`.

Charges and takes are checked before anything happens, so a choice the player cannot afford changes nothing. A `once` choice disappears after it has been used.

**History.** Each character keeps, per dialogue, the nodes seen, the number of conversations, the time of the last one and the once-only choices used. It is saved in `players/<name>.json` under `conversations`. The NPC also remembers the conversation if it has a mind.

Events: `:dialogue_started`, `:dialogue_node`, and `:talked`, which the brain uses for relationships.

## 4. Economy

Shops without the new fields behave exactly as in 0.8, with unlimited stock and unlimited money. The new shop fields are:

| Field | Meaning |
| --- | --- |
| stock | Starting stock, e.g. `{"town:bread": 10}`. Makes stock limited |
| unlimited | `yes` keeps unlimited stock even when `stock` is set |
| max_stock | Per item (default: twice the starting stock, at least 10) |
| restock_every, restock_amount | Seconds between restocks, and items added per item each time |
| wallet | The merchant's money. Sales add to it; buying from players needs it |
| budget | Most the merchant spends buying from players per restock period |
| dynamic, elasticity | Prices follow supply: `1 + elasticity × (target − stock) / target`, target = max/2, kept between 0.5× and 2× |

Selling and buying with a limited shop:
- **Players buying.** `list` shows stock.
- **Players selling.** The merchant must have the money and the budget. An item the shop sells joins its stock, up to `max_stock`.
- **NPCs.** NPC traders buy and sell through the same system with their own wallets (§2).

State is kept in `world/economy.json`, written in the snapshot transaction: stock, merchant money, money spent and the time of the last restock. Each restocking shop has one scheduler task. After a restart, restocks missed while the server was down are applied (up to 50).

`shopstate <shop> [restock]` shows stock, maximums, prices and supply factors.

## 5. Interactive objects

A mechanism is an item whose prototype has `mechanism` data, or the id of a `mechanism` definition from a content pack:

```json
{"states": ["up", "down"], "initial": "up",
 "actions": {"pull": {"from": ["up"], "to": "down", "message": "$n hauls on $o.", "requires": ["item:town:key"]},
             "push": {"from": ["down"], "to": "up"}},
 "effects": {"down": [{"signal": "gate1", "value": "open"}, {"message": "Chains rattle."}],
             "up":   [{"signal": "gate1", "value": "close"}]},
 "durability": 50, "repair": {"items": {"town:plank": 2}}, "debris": "town:rubble",
 "furniture": {"capacity": 2, "positions": ["sit", "rest"]}}
```

- **Actions** are verbs: `pull`, `push`, `turn`, `press` and `use` are commands, and `operate <object> <verb>` works for any verb. `requires` uses the exit-condition syntax (time, season, weather, item, flag, role, light, terrain, rule, state, condition).
- **Effects** run when the object enters a state:
  - `{"exit": "room/dir", "do": "open|close|lock|unlock|toggle"}` changes both sides of a door;
  - `{"signal": "<channel>", "value": "<v>"}` reaches every mechanism with that `channel`, which moves to `listen[v]` (or to state `v`), at most 8 links deep;
  - `{"condition": "here|room:..|area:..|zone:..", "name": "...", "intensity": n, "seconds": s}` and `{"clear": ...}` set or clear a condition;
  - `{"message": "...", "room": "..."}` shows a message;
  - `{"event": "<name>"}` publishes `:mechanism_event`;
  - `{"action": "<world_action>"}` runs a content-pack world action.
- **Durability:**
  - Content packs (and builders with `mech <object> damage <n>`) damage objects. The engine has no combat.
  - At 0 the object is *broken*: no actions until `repair <object>` uses up the `repair` items.
  - With `debris`, the object is replaced by its debris, and `repair <debris>` (alias `rebuild`) builds it again in the state it was in.
- **Furniture:** `sit`, `rest`, `sleep` and `stand` (`wake`), with a capacity. Without furniture they work on the ground (1.0.33: `rest`, `sleep on floor`), which gives half the recovery bonus unless the room has the flag `bed`. Not in a fight; leaving the room or being drawn into one stands you up. Seats are not saved across restarts.

State is kept on the item (`mech`: state, hp, broken), so it persists with the room and is a hard change: "The lever clicks" is only shown once it is on disk. Content hooks: `on_change(item, from, to, api)` on a mechanism definition. Events: `:before_operate` (cancellable), `:operated`, `:mechanism_changed`, `:mechanism_broken`, `:mechanism_repaired`, `:furniture_used`, `:furniture_left`, `:posture_changed` (`actor`, `position`, `item`: nil on the ground).

## 6. Natural resources

*(1.0.0: the optional extraction system, [EXTRACTION.md](EXTRACTION.md), adds deposits with shared quantities, regeneration models, qualities, tools, machines and discovery. The nodes below keep working beside it.)*

A resource node is an item whose prototype has `resource` data, or a `resource` definition id. Give nodes the `no_take` flag so they stay put.

```json
{"yields": "town:ore", "amount": 1, "quantity": 10, "max": 10,
 "requires": ["item:town:pick", "time:day"],
 "regen": {"amount": 1, "every": 300}, "seasons": {"winter": 0, "summer": 1.5},
 "message": "$n chips at $o.", "depleted": "The vein is worked out."}
```

`gather <node>` (alias `harvest`) checks the requirements and the season, then gives `amount × season factor` items. A season factor of 0 means nothing can be gathered or regrown in that season.

Regeneration is event-driven: a node below its maximum has one scheduler task, which stops once the node is full. The quantity and the time of the last regrowth are saved on the item (`res`). After a restart, the regrowth missed meanwhile is applied when the node is loaded.

Players and NPCs use the same `harvest`. NPCs find nodes through the yield index, looking at a bounded sample in their own area first, and remember where nodes are. Events: `:before_harvest` (cancellable; may change `:amount`), `:harvested`, `:resource_depleted`, `:resource_regenerated`.

## 7. Environmental simulation

A condition's value is now its intensity, from 1 to 100 (`envcond <scope> <name> <intensity> [seconds]`). Conditions of a *condition type* are simulated. A type comes from a content pack (`condition_type`, §9) or a builder record (`recedit condition_type <id> in global ...`):

| Field | Meaning |
| --- | --- |
| interval | Seconds between updates |
| decay | Intensity lost per update |
| spread, spread_loss, min_spread | Chance per update to spread through each open exit, the intensity lost when spreading, and the intensity below which it does not spread |
| grows_with, suppressed_by, interaction | Weather states or conditions in the same place that add or remove `interaction` intensity per update (fire suppressed by rain, fed by wind) |
| blocked_by | Room flags it cannot spread into (`indoors` uses the attribute) |
| recovery, recovery_seconds | Condition left behind when it ends (scorched, waterlogged), which also stops re-ignition |
| danger | Weight for NPCs (§2) |

Only existing conditions of such types are simulated. They sit in a queue, and one batch every `env.dynamics_tick` seconds updates the due ones. Spreading works between rooms and stops at `env.max_active` conditions.

An intensity update does not announce itself or force a save. The environment file is serialised once per snapshot rather than on every change. Events: `:condition_changed` (new or cleared) and `:condition_ended`. The engine attaches no damage to any condition; content packs decide what fire does to people.

## 8. Builder commands and editors

| Command | Purpose |
| --- | --- |
| `medit <proto> set mind {...}` / `set dialogue <id>` | Autonomy and dialogue |
| `oedit <proto> set mechanism {...}\|<id>` / `set resource {...}\|<id>` | Interactive objects and resource nodes |
| `recedit dialogue <id> in global ...` | Dialogues as records |
| `recedit condition_type <id> in global ...` | Simulated condition types |
| `sedit <shop> set stock {...}`, `max_stock`, `restock_every`, `restock_amount`, `wallet`, `budget`, `dynamic`, `elasticity`, `unlimited` | Economy fields |
| `mind <npc> [think \| memory \| relations \| knowledge]` | Inspect an autonomous NPC |
| `mech <object> [state <s> \| damage <n> \| repair \| signal <channel> <value>]` | Inspect or drive a mechanism or resource node |
| `shopstate <shop> [restock]` | Stock, money and prices of a tracked shop |
| `envcond <scope> <name> <intensity> [seconds] \| clear` | Conditions with intensity |
| `simstat` | AI, routines, interactions, dynamics and economy at a glance |

Player commands: `talk`, numbered choices and `bye`; `pull`, `push`, `turn`, `press`, `use`, `operate`; `sit`, `rest`, `stand`; `repair`/`rebuild`; `gather`/`harvest`; `list`, which now shows stock. Every field is validated when set; for example, a dialogue choice that leads to an unknown node, a mechanism whose initial state is not one of its states, or a trait above 1 are all refused.

## 9. Content pack DSL and API

```ruby
personality :gossip do
  traits sociability: 0.95, curiosity: 0.9
end

need :faith do
  decay 2; start 50
end

occupation :scribe do
  hours "9-17"; wage 3
  work { |ctx| ctx.npc.set_flag("writing") }          # runs when work starts
end

activity :pray do                                      # enable with "activities": ["pray", ...]
  score { |ctx| ctx.need(:faith) < 30 ? 5.0 : 0.0 }
  target { |ctx| ctx.known_room("place:shrine") }       # nil: here
  perform { |ctx| ctx.satisfy(:faith, 60); 20 }        # game minutes busy
  finish { |ctx, hours| ... }
end

mechanism :bell do                                     # oedit bell set mechanism bell
  states %w[still ringing]
  actions ring: { to: "ringing", message: "$n rings $o." }
  on_change { |item, from, to, api| api.notice(item.room, "bell", salience: 6) }
end

resource :well do
  yields "town:water"; quantity 5; max 5; regen amount: 1, every: 120
end

condition_type :fire do
  interval 20; decay 5; spread 0.3; spread_loss 25; min_spread 30
  suppressed_by %w[rain flooded]; interaction 15; blocked_by %w[indoors]
  recovery "scorched"; recovery_seconds 600; danger 3
end

dialogue :scribe_talk do
  start :hello
  nodes hello: { text: "Ink?", choices: [{ text: "Friendly?", to: :warm, if: [->(t) { t.player.flag?("kind") }] },
                                          { text: "Bye", to: :end }] },
        warm:  { text: "Always.", do: [->(t) { t.player.set_flag("befriended"); "The scribe smiles." }], end: true }
end
```

DSL dialogues may use lambdas as conditions and effects. A lambda receives a `Dialogue::Turn`, which has `player`, `npc`, `dialogue`, `node`, `api` and `mind`. An effect lambda that returns a string adds that line to the output.

**Activity context** (`ctx`) gives activities:
- the NPC: `npc`, `mind`, `spec`, `room`, `room_id`, `need`, `satisfy`, `trait`;
- time: `phase`, `hour`, `work_hours?`, `scheduled?`;
- places and people: `known_room`, `company`, `chat_with`, `perceive_room`;
- output: `emote` and `say`, shown only where players are;
- the rest of the engine: `world`, `api`, `engine`.

**ScriptAPI additions:**
- minds: `mind(npc)`, `think(npc)`, `remember(npc, kind, subject)`, `affinity(npc, actor)`, `adjust_affinity`;
- alarms: `danger(room, level:, seconds:)`, `notice(room, subject)`;
- mechanisms and resources: `mechanism_state`, `set_mechanism`, `damage`, `harvest`, `resource_left`;
- conditions: `set_condition(scope, name, intensity)`, `condition_intensity`.

The 0.8 calls (`records`, `pay`, `standing`, ...) work for NPC wallets too: NPCs now have wallets.

## 10. Persistence and crash recovery

| Data | Where | Kind of change |
| --- | --- | --- |
| Mind state (needs, memory, relationships, knowledge, activity) | NPC entry in the area state (`mind`) | Soft: saved by the next snapshot, never forces a commit |
| NPC wallets | NPC entry (`wallet`) | Soft for wages, hard for trades |
| Mechanism and resource state | Item properties (`mech`, `res`) | Hard |
| Shop stock, merchant money, restock times | `world/economy.json` | With the trade's command |
| Condition intensities | `world/environment.json` | Saved with the next snapshot |
| Dialogue history | `players/<name>.json` (`conversations`) | With the player |

All of it goes through the snapshot transaction, the journal and the fallback journal.

`test_acknowledged_interactions_survive_sigkill` kills the server with SIGKILL right after a series of acknowledged actions, then restarts it and checks that each one survived:
- a lever pulled;
- a vein harvested;
- a limited shop bought from (stock and merchant money);
- a dialogue choice that paid the player and set a flag.

Mind state is a soft change, so a crash can lose up to one autosave interval of NPC thoughts. NPCs then simply decide again.

After a restart:
- decisions resume spread over a few seconds (more for large populations);
- busy NPCs finish what they were doing;
- regrowth and restocks missed while the server was down are applied.

**Snapshot cost.** Each item and NPC in a room now has its JSON cached until it changes. When someone walks into a room, the room is re-serialised from cached pieces. This brought the autosave stall in the benchmark from 133 ms to 44 ms. Every sixth autosave and every full save still re-serialise everything, as a safety net. (0.10.0: autosaves no longer do; the safety net is a per-second audit of cached JSON instead, which removed the remaining 265–372 ms spike. See [STUDIO.md](STUDIO.md#other-0100-changes).)

## 11. Performance

`bench/autonomy.rb`: 2 vCPUs, Ruby 3.3, fsync on, in-process engine, default pace (time_scale 12). Results are in `bench/results/autonomy-*.json`.

**World:**
- 25,689 rooms (five 70 × 70 wildernesses linked in a chain, and a city);
- 10,000 NPCs:
  - 4,000 with minds (20 kinds of citizen, each with a home, work, market, food, wages and random traits; half gather ore and sell it);
  - 2,700 with daily routines, 300 on patrol routes, and 3,000 idle;
- 2,000 regenerating ore veins and 300 lever–gate pairs;
- 100 limited, restocking shops with wallets, budgets and dynamic prices;
- a spreading `fire` condition type, with a new fire every 1.5 s.

**Workload:** 200 simulated players act at random moments, about 165 actions/s in total. 50% move, 15% buy, 10% gather, 10% pull or push levers, 10% hold a dialogue turn and 5% render a map. Measured over 60 s after a 90 s warm-up, so that the first decisions, which are deliberately spread out, are done.

| Measurement | Default GC | GC-tuned (see below) |
| --- | --- | --- |
| Process CPU (all threads) | 19.1% of one core | 18.0% |
| Loop work per iteration p50 / p99 / max | 0.18 / 6.0 / 28 ms | 0.19 / 7.0 / 21 ms |
| Major GCs in 60 s | 1 | 0 |
| AI decisions | 19.4/s, ≤ 16 per batch; lag p50 218 ms (the batch interval), p99 250 ms | 18.0/s; lag p50 214 ms |
| NPC walking steps | 618/s | 591/s |
| Minds in low detail (no player in their area) | 797 | 796 |
| Player actions | 165/s | 167/s |
| Environmental updates | 17/s; 251 spreads in 60 s, 293 simulated conditions at the end | 15/s; 238 spreads |
| Resource nodes regrowing at the end | 448 | 464 |
| Autosave serialisation on the loop | 190 ms (one run; 44–76 ms in others) | 52 ms |
| Full save | 0.9 s, mostly on the writer thread; 29.7 MB | 0.85 s |
| Boot (25,689 rooms, 10,000 NPCs, 4,000 minds) | 2.1 s | 1.7 s |
| Memory | 533 MB RSS | 578 MB |
| Setup: generate and publish the world / place things / spawn 10,000 NPCs | 1.8 s / 0.2 s / 0.6 s | |

**GC tuning.** At this size most loop spikes are major garbage collections. The tuned column sets `RUBY_GC_HEAP_FREE_SLOTS_MIN_RATIO=0.40` and `RUBY_GC_HEAP_FREE_SLOTS_GOAL_RATIO=0.65` in the server's environment (for example in `contrib/yamimud.service`). The heap stays roomier, at about 50 MB more memory, and major collections almost disappear.

**Found by benchmarking and fixed:**
- **Unbounded path searches.** Long trips searched up to 5,000 rooms and often failed in a 25,000-room world, at 7–11 ms per decision.
  - Paths are now routed through an *area graph* (built per structure version in the background), searching one area at a time.
  - Searches kept inside one area use that area's own exit span, so links to other areas no longer weaken A*.
  - Low-detail travel estimated its length from coordinates instead of searching. (0.10.0 uses the real route instead: see the limitations below.)
  - An unreachable destination is avoided for five minutes, and the next-best activity is taken instead.
- **Resource lookups scanned every node of a kind** (2,000) for every gathering decision. They now look at a bounded sample, in the NPC's own area first.
- **Path searches allocated an array per visited room.** They now use two flat hashes and a heap with parallel arrays: 6.5 M → 0.24 M allocations per minute.
- **Moving NPCs built departure and arrival messages for empty rooms, and every event publish copied its subscriber list and built a label string.** Messages are now built only when someone is there to see them. Subscriber lists are copy-on-write, and labels are built when subscribing.
- **Unbounded state.** Mind state grew without useful bound: every visited room became knowledge, and up to 64 relationships were kept. Knowledge is now limited to useful facts (48), and relationships to 32.

Together these took major GCs from 11 to 1 per minute and loop max from 99 ms to 28 ms.
- **Room re-serialisation at autosave.** NPCs walking in and out made rooms re-serialise all their contents. Per-entity JSON caching took this from 133 ms to 44–76 ms.
- **The decision budget was too tight.** At 4 ms every 0.5 s, 4,000 minds took minutes to start. The default is now 8 ms every 0.25 s (at most about 3% of the loop). First decisions are spread over population size ÷ 40 seconds (5–120 s).

**Earlier benchmarks, re-run on 0.9.0:**
- **`bench/world.rb` (0.8 world):** loop p99 1.3 ms and max 4.5 ms; publishing while running has a worst gap of 10–17 ms. CPU is 18% because NPCs now reach destinations that 0.8's search limit gave up on: 226 moves/s, against 108.
- **`bench/load.rb`:** 2,000 busy players use 28.2% CPU with RTT p99 9.9 ms, against 0.8's 31.8% / 15.3 ms.

## 12. Tests

**New:**
- `test/unit/test_world_v09.rb` (22 tests), against a booted engine with every step driven by the test:
  - **AI decisions:**
    - a hungry NPC eats food it carries;
    - a tired NPC goes home at night and sleeps (low-detail travel), then wakes restored;
    - schedules and personality steer choices, and wages are paid per game hour worked;
    - needs decay per game hour;
    - simple NPCs keep their routines;
    - decisions are bounded per batch.
  - **Memory and relationships:**
    - memory is bounded and refreshes duplicates;
    - socializing builds relationships both ways;
    - NPCs notice and remember players.
  - **Danger, gathering and persistence:**
    - danger leads to fleeing to a safe room and remembering the danger, and `api.danger` works the same way;
    - an NPC gathers from a node and sells the yield to a shop through the shared systems;
    - mind state and NPC wallets persist.
  - **Dialogue:**
    - conditions, effects, an unaffordable charge, once-only choices, redirects, affinity-gated branches, quests through dialogue and the history round trip;
    - dialogue validation.
  - **Economy:**
    - limited stock, sold out, merchant money, the budget, `max_stock`, restocking;
    - dynamic prices;
    - unlimited shops unchanged;
    - economy state persisted through a save.
  - **Mechanisms:**
    - levers linked to a gate that opens both sides of a door;
    - durability, breaking, repair with materials, debris and rebuilding;
    - furniture capacity.
  - **Resources:** requirements, season factor, depletion, regrowth scheduling and catch-up after a "restart", and the NPC lookup.
  - **Environmental simulation:** decay, spreading, suppression by another condition, recovery that prevents re-ignition, and builder record types.
  - **DSL:** a pack defining one of every new kind (personality, need, occupation with a work hook, activity, mechanism with `on_change`, resource, dialogue with lambdas), all of them used.
- `test/integration/test_world_v09.rb` (3 tests, real connections):
  - dialogue through `talk`, numbers and `bye`, including validation, a flag-gated choice and commands in the middle of a conversation;
  - mechanisms, furniture, resources and a limited shop with merchant money, all persisted across a restart;
  - an autonomous NPC that decides, moves and remembers the player on its own while the server runs, with `mind` and `simstat`.
- `test/integration/test_world_crash.rb`: the new SIGKILL test (§10).

**Minitest deprecation warnings.** The one warning was "Use assert_nil if expecting nil", from comparing against a path that can be nil in `test_world_v08.rb`. It is resolved; the full suite runs with no deprecation warnings.

**Result:** 283 runs, 4,033 assertions, 0 failures, 0 errors. That is the same on the epoll and the select reactor, and all earlier tests are unchanged.

## 13. Limitations

- **Decisions are made in batches of 0.25 s**, so NPCs react to stimuli within about 0.25–3 s, not instantly. Under heavy load they queue (`ai.lag_ms`) rather than slowing the game.
- **Low-detail NPCs (in areas without players) do not walk the rooms in between.** They arrive after the time the walk would take. Since 0.10.0 a trip uses the walker's route (which now keeps out of terrain the NPC cannot enter, such as water) and timing, is checked for doors and conditions at departure and arrival, is walked for real when any area on the way is watched, and is turned into a real walk from the right room when a player arrives somewhere along it (see [STUDIO.md](STUDIO.md#other-0100-changes)). NPCs travelling at low detail when the server restarts simply arrive when their time is up.
- **Routes between areas** take the fewest area crossings, then the shortest path within each area. That is not always the overall shortest path. Within one area, paths are still guaranteed shortest.
- **Mind state is a soft change**, so a crash can lose up to one autosave interval of NPC needs, memories and relationships.
- **Relationships are kept by the NPC only.** Players have no stored opinions of NPCs (games can keep them in flags or props).
- **Memory, knowledge and relationships are capped** at 20 (configurable per mind), 48 and 32.
- **Shops sell new items made from prototypes.** Stock is a count, not the actual items players sold them. Restocking tops up every stocked item by the same amount.
- **Furniture seats are not saved**, so a restart stands everyone up.
- **Spreading conditions** stay between rooms through open, non-secret exits; area- and zone-scoped conditions decay and interact but do not spread. Spreading uses randomness.
- **At very large sizes, the garbage collector** causes most of the remaining loop spikes. The tuning above removes most of them at the cost of memory.
- **Everything defined in content packs is trusted Ruby**: activities, occupations, dialogue lambdas, mechanism hooks and condition types. Builders only reference these by name and enter data.
