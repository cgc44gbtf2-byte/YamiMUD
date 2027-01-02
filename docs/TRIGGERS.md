# Triggers

A trigger is a line of cause and effect kept as data: *when this happens here, if that holds, do these things*. Builders make them in the game or the Studio, packs in their files. Nothing in one is Ruby (1.3.0).

```
trigger create alarm after_enter room:town:vault
trigger set alarm if not item:town:red_card
trigger add alarm message A bell begins to ring.
trigger add alarm spawn town:guard 2
trigger set alarm cooldown 300
```

## Parts

| Field | |
|---|---|
| `target` | what it is on (below) |
| `on` | the event it waits for (below) |
| `match` | facts the event must have: `state=open`; a list means any of them |
| `who` | `players` (the default), `npcs` or `anyone` |
| `if` | a [condition](CONDITIONS.md): otherwise nothing happens |
| `require` | a condition: otherwise what they wanted to do is refused (`before_...` events only) |
| `deny` | what they are told then. Without `require` the trigger always refuses |
| `do` | what happens, in order |
| `priority` | higher ones first; 0 is usual |
| `chance` | so many times out of a hundred |
| `cooldown`, `limit`, `per` | not again for so many seconds; at most so many times in all; counted per `trigger`, `actor` or `entity` (thing, creature or place) |
| `enabled`, `name`, `owner`, `notes` | |

**Targets:** `room:<area:key>`, `exit:<area:key>/<direction>`, `area:<key>`, `zone:<key>`, `world`, `npc:<prototype>`, `item:<prototype>`, `companion:<template>`, `mount:<prototype>`, `vehicle:<prototype>`, `structure:<blueprint>`, `territory:<id>`, `deposit:<id>`, `quest:<id>`. In an area's own trigger the area's key can be left out. One on a prototype holds for every thing made from it.

## Events

Those called `before_...` happen before the thing is done, and can refuse it. Something else may still refuse it after them, so their `do` may only say things (`message`, `tell`); everything that changes the game belongs to the event that comes after.

| Event | When | Facts for `match` |
|---|---|---|
| `before_enter` | someone is about to come in | from, direction |
  | `after_enter` | someone has come in | from, direction |
  | `before_leave` | someone is about to go | to, direction |
  | `after_leave` | someone has gone | to, direction |
  | `before_pass` | someone is about to go through this exit | to, direction |
  | `after_pass` | someone has gone through this exit | to, direction |
  | `before_open` | someone is about to open, close, lock or unlock this door | do |
  | `after_open` | a door was opened, closed, locked or unlocked | open, locked |
  | `before_interact` | someone is about to pull, press or use it | verb, state |
  | `interact` | someone has pulled, pressed or used it | verb |
  | `talk` | someone talks to this NPC |  |
  | `examine` | someone looks at it closely | item, npc |
  | `before_pickup` | someone is about to pick it up | item |
  | `pickup` | someone has picked it up | item |
  | `before_drop` | someone is about to drop it | item |
  | `drop` | someone has dropped it | item |
  | `before_equip` | someone is about to put it on or take it in hand | item |
  | `equip` | someone has put it on or taken it in hand | item |
  | `before_unequip` | someone is about to take it off | item |
  | `unequip` | someone has taken it off | item |
  | `combat_start` | a fight begins for it, or there |  |
  | `damaged` | it is hurt, or someone is hurt there | amount, type |
  | `defeated` | it is defeated, or someone is defeated there |  |
  | `before_extract` | someone is about to gather from it | deposit, activity |
  | `extract` | someone has gathered from it | resource, deposit, amount |
  | `before_quest_complete` | someone is about to finish a quest there | quest |
  | `quest_complete` | someone has finished a quest there | quest |
  | `technique` | someone has used a technique or skill there | technique |
  | `weather_change` | the weather turns | from, to |
  | `hour` | a game hour strikes | hour |
  | `phase` | dawn, day, dusk or night begins | phase |
  | `expire` | a timer on it runs out | timer |
  | `mechanism` | its state changes | state, from |
  | `signal` | another trigger or mechanism sends this signal | name, value |
  | `before_board` | someone is about to get on or in |  |
  | `board` | someone has got on or in |  |
  | `summon` | a companion is called |  |
  | `built` | a structure is finished |  |
  | `captured` | a territory changes hands (claimed, granted or taken in war) | by |

Areas and zones hear of `after_enter` and the like when their border is crossed, not at every step inside.

## Actions

| Action | What it does |
|---|---|
| `message <text>` | everyone in the room reads it ($n who did it, $o what it is about) |
  | `tell <text>` | only the one who did it reads it |
  | `announce <text>` | everyone in the area reads it |
  | `take <item> <count>` | takes that from them; without it, nothing of the whole list happens |
  | `charge <amount>` | takes that much money from them; without it, nothing of the whole list happens |
  | `give <item> <count>` | gives them that. *A reward* |
  | `pay <amount>` | gives them money. *A reward* |
  | `standing <faction> <amount>` | raises or lowers their standing with a faction. *A reward* |
  | `flag <flag>` | sets a flag on them |
  | `unflag <flag>` | takes a flag off them |
  | `pass <id> <seconds>` | lets them do what asks for pass:<id>, for a while (or for good) |
  | `revoke <id>` | takes that pass away |
  | `open <exit>` | opens a door, from both sides |
  | `close <exit>` | closes a door, from both sides |
  | `lock <exit>` | locks a door, from both sides |
  | `unlock <exit>` | unlocks a door, from both sides |
  | `toggle <exit>` | toggles a door, from both sides |
  | `passage <exit> <to> <seconds>` | a way opens for so long, where there is none |
  | `state <item> <state>` | puts a mechanism in the room (or 'self') into a state |
  | `signal <name> <value>` | tells mechanisms on that channel, and triggers waiting for the signal |
  | `condition <name> <seconds> <intensity>` | marks the room (or scope: area) as flooded, dark, alarmed, ... |
  | `clear <name>` | takes such a mark away |
  | `spawn <proto> <limit>` | an NPC or thing appears in the room, at most so many at a time |
  | `remove <proto>` | those this trigger's spawn brought, or the things lying there, go away |
  | `resource <resource> <amount>` | restores (+) or takes (-) health, energy and the like; never below 1 |
  | `start <timer> <seconds>` | starts a timer (again) |
  | `stop <timer>` | ends a timer without what it would have done |
  | `pause <timer>` | holds a timer where it is |
  | `resume <timer>` | lets a held timer go on |
  | `event <name>` | tells content packs (:mechanism_event) |
  | `run <hook>` | a content pack's world_action of that name |

- Texts know `$n` (who did it), `$o` (what it is about), `$r` (the room), and go to players as written: no codes of a player's making get in.
- Several actions on one line are separated by ` | `: `trigger add bell message Ding. | flag heard_bell`. An action with more to say is written as JSON: `{ "do": "message", "text": "...", "to": "others", "about": "quest" }`. `to` is `room` (the default), `others` (all but the one who did it), `actor`, `area`, `zone`, `world` or a room's id; `about` says [what the line is about](PRESENTATION.md#what-a-line-is-about); `room` (spawn, remove) and `scope` (condition, clear) put an action elsewhere.
- **All or nothing:** what is taken, charged, given, paid and set on a person in one trigger happens together or not at all. Who cannot pay gets nothing, loses nothing, and is told why.
- **Rewards** need something that keeps them from being had without end: a `limit`, a `cooldown` of at least 60 seconds, or something taken or charged in the same list.

## What keeps them safe

- A trigger of an area acts in that area only, and listens there only. Reaching further takes a trigger of a zone or the game, which takes the right to edit those.
- Triggers may set each other off, 6 deep and 64 for one event; never the same one inside itself. What is cut off is counted and shown.
- One that fails 5 times in a row is switched off, and staff who are online are told. `trigger on <id>` switches it on again.
- Nothing is listened for until a trigger wants it: a game without triggers does no more work than before.
- Limits, cooldowns and passes outlive restarts and hot reboots (`data/world/triggers.json`).

## Order of things

For one event, triggers run by priority, then by id. Those with `before_...` are asked first; the first that refuses ends it, and nothing any of them would do has been done by then. Only then do their actions run. An exit's own requirements and doors come before the triggers.

## Trying and watching

| Command | |
|---|---|
| `trigger` | the triggers here; `trigger list <area, event or word>` others |
| `trigger show <id>` | one in words, with how often it ran, was refused or skipped, and how long it took |
| `trigger test <id> [player]` | what would happen now, part by part. Nothing is done |
| `trigger trace <what> [minutes]` | shows what triggers do as they do it: a trigger's id, a target, an event, a player or `all`. Ends by itself after 10 minutes, 60 at most |
| `trigger log` | the lines kept of it |
| `trigger on`, `off`, `reset` | `reset` forgets cooldowns and limits |
| `trigger events`, `trigger actions` | the two lists above |

A trace costs something only for what is watched, keeps its last 200 lines, and never shows what people say, type or own.

In the Studio: **Triggers** under Systems, with the same test and trace.

## In a pack

```ruby
trigger :alarm do
  set :target, "room:town:vault"
  set :on, "after_enter"
  set :if, "not item:town:red_card"
  set :do, ["message A bell begins to ring.", "spawn town:guard 2"]
  set :cooldown, 300
end
```

A record of the same id in the world replaces a pack's. The action `run <hook>` calls a `world_action` of a pack, which is where Ruby belongs; its `run` block gets the api, what the trigger is about (a thing, creature or room) and who did it. In YAML files write `"on":` with quotes: without them YAML reads the word as *true*.

## Examples

A door that opens for a card or a hacker, and remembers them for ten minutes:

```
trigger create reader before_pass exit:bunker:gate/north
trigger set reader require pass:bunker or item:bunker:card
trigger set reader deny The reader blinks red.
trigger create hack technique room:bunker:gate
trigger set hack match technique=backdoor
trigger add hack pass bunker 600
```

A toll, paid once an hour:

```
trigger create gate before_pass exit:town:bridge/east
trigger set gate require pass:toll or money>=5
trigger set gate deny The toll is five.
trigger create toll after_pass exit:town:bridge/east
trigger set toll if not pass:toll
trigger add toll charge 5
trigger add toll pass toll 3600
```

The Ashen Dominion's own are in `content/ashen_dominion/data/triggers.yml`.

## Measured

On 2 vCPUs, in a world of 2,000 rooms (`ruby bench/triggers.rb`; `bench/results/triggers.txt`):

| | |
|---|---|
| a step from room to room, no triggers | 59 µs (as in 1.2.0) |
| the same with 5,000 triggers on other events | 81 µs |
| with 2.5 on every room, their condition not met | 179 µs |
| with one on every room that sets a flag | 111 µs |
| asking a condition with four questions | 24 µs |
| taking up 5,000 triggers (start, reload) | 0.26 s |
| starting 10,000 timers | 0.34 s, 6 MB |
