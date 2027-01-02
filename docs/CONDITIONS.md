# Conditions

A condition is a question about somebody and the place they are in: do they carry the card, is it night, is the door's lever down? Since 1.3.0 there is one way to write it everywhere, and one list of what can be asked.

```
item:town:red_card and skill:hacking>=200
(item:town:red_card and skill:hacking>=200) or faction:wardens>=150
time:night and not weather:storm
```

Conditions are words, never Ruby: what is not in the list below is refused when it is written.

## Where conditions are used

| Place | How |
|---|---|
| [triggers](TRIGGERS.md) | `if` (only then) and `require` (or it is refused) |
| [timers](TIMERS.md) | `if` |
| mechanisms, quests, dialogue, shops' discounts and everything else with a `requires` list | any condition as an entry of the list, beside the entries it always had. In an editor, a quest's entries are separated by a vertical bar, so write `or` inside one |
| exits | a requirement with `and`, `or` or brackets, or `condition:<name>`: `xedit east set requires item:keep:badge or role:builder`; `+ <condition>` and `- <condition>` add and remove one |
| equipment, sets, crafting recipes, techniques, construction, companions: whatever has a `requires` or `when` with fields | `{ "when": "..." }`, or `{ "condition": "<name>" }` |
| territories' policies | `condition:<name>` in a rule |
| the pack API | `api.meets?(character, "...")` |

Everything written before 1.3.0 works as it did: the old forms are read by their old rules.

## Writing one

- `and`, `or`, `not` and brackets. `not` binds most tightly, then `and`, then `or`. When a condition mixes `and` and `or`, the game shows it with brackets, so that nobody has to remember that.
- Comparisons: `>=`, `<=`, `>`, `<`, `=`, `!=`. Where a number is expected, `skill:smithing:200` and `skill:smithing>=200` are the same.
- As JSON or YAML: `{ "all": ["...", "..."] }`, `{ "any": [...] }`, `{ "not": "..." }`, nested as needed.
- At most 1,000 characters, 48 questions and 10 brackets deep.

## What can be asked

Entries marked * are never named to a player who fails them: they would give away something the player has no way to know.

| Condition | Asks for |
|---|---|
| `stat:<statistic>>=<n>` | a statistic, as it is now |
  | `skill:<skill>[>=<n>]` | a skill or proficiency: has it, or has that much of it |
  | `proficiency:<id>[>=<n>]` | the same as skill |
  | `knows:<technique>` | a technique they have learned |
  | `resource:<resource>>=<n>[%]` | health, energy and the like: the value, or a percentage of the most one can have |
  | `transformation:<id>` | being in that form |
  | `combat_state:<id>` | being stunned, burning, ... |
  | `capability:<id>` | being able to swim, fly, dive, ... |
  | `fighting` | being in a fight |
  | `flag:<flag>` | a flag on the character * |
  | `role:<role>` | a staff role, or a higher one * |
  | `player` | a player, not an NPC * |
  | `item:<prototype>[>=<n>]` | carrying it, or so many of it |
  | `equipped:<prototype>` | wearing or wielding that item |
  | `wielding:<class or tag>` | a kind of weapon in hand, or equipment with that tag |
  | `money>=<n>` | money carried, in the usual currency |
  | `pass:<id>` | a pass given by a trigger, until it runs out |
  | `quest:<quest>` | a quest completed |
  | `quest_active:<quest>` | a quest taken and not finished |
  | `quest_available:<quest>` | a quest that could be taken now * |
  | `achievement:<id>` | an achievement earned |
  | `faction:<faction>>=<n>` | standing with a faction |
  | `member:<faction>[:<rank>]` | a member of a faction or organization, of that rank or higher |
  | `companion[:<template>]` | a companion out with them, of any kind or that one |
  | `vehicle[:<prototype>]` | being in or on a vehicle or mount |
  | `party>=<n>` | so many people in the party |
  | `time:<from>-<to> or time:<phase>` | the hour (8-18) or part of the day (night) |
  | `phase:<phase>` | a part of the day: dawn, day, dusk, night |
  | `season:<season>` | the season |
  | `weather:<weather>` | the weather there |
  | `light>=<n>` | how bright it is, 0 to 100 |
  | `terrain:<terrain>` | the ground there |
  | `indoors` | under a roof |
  | `environment:<type>` | the kind of environment: underwater, vacuum, ... |
  | `state:<name>` | a condition of the place, such as flooded * |
  | `rule:<rule>` | a rule of the zone * |
  | `room:<area:key>` | being in that room * |
  | `territory:<who>` | who one is in the territory there: controller, members, allies, neutral, hostile, permit, officers, claimed, unclaimed |
  | `controls:<territory>` | acting for whoever controls that territory |
  | `mechanism:<prototype>=<state>` | a mechanism in the room is in that state * |
  | `here:<prototype>` | an NPC or thing of that kind is in the room * |
  | `timer:<id>` | a timer is running * |
  | `affinity>=<n>` | affinity of the NPC one talks to * |
  | `familiarity>=<n>` | familiarity of the NPC one talks to * |
  | `memory:<kind>` | the NPC remembers that about them * |
  | `seen:<node>` | they have been at that point of the conversation * |
  | `condition:<name>` | another condition, by its name |
  | `chance:<percent>` | so many times out of a hundred * |

Content packs add their own; `condition kinds` in the game shows all there are, with those of packs.

## Conditions with a name

A condition used in many places is better kept in one:

```
condition create vault_access item:town:red_card or role:builder
condition set vault_access message You need a red card.
condition test condition:vault_access for Anna
```

Then `condition:vault_access` is used like any other. Named conditions are records (type `condition`) of an area, a zone or the game, with drafts, revisions and the Studio as for every record. Fields: `when`, `message` (what a player is told who fails it), `hidden` (true: they are told nothing in particular), `name`, `notes`.

In a pack:

```ruby
condition :vault_access do
  set :when, "item:town:red_card or role:builder"
  message "You need a red card."
end
```

A name is looked for in the area it is used in first. Without the area's key a name of another area is found only if there is just one. Conditions that ask each other in a circle are refused, and nobody meets them.

## Going back to an earlier release

Releases before 1.3.0 can't read combined conditions, triggers or timers. They start all the same: triggers and timers rest, and what asked for a combined condition stays shut, never open. After the update their conditions are there again, except on exits of an area that was saved by the older release meanwhile; the log names those, and they stay shut until `requires` is set again.

## The command

| Command | |
|---|---|
| `condition` | the named conditions |
| `condition show <name>` | one, with every place that uses it |
| `condition test <condition> [for <player>]` | each part of it and whether it holds, for you or somebody else |
| `condition kinds [word]` | what can be asked |
| `condition create`, `set`, `delete` | needs the builder's role for that area |

## Kinds of a pack's own

```ruby
condition_kind :tide do
  usage "tide:<high|low>"
  help  "the tide at the harbour"
  check { |value| raise "high or low" unless %w[high low].include?(value) }
  met   { |c, value| c.engine.integrations.get(:tides).now == value }
end
```

`c.actor` is who is asked about (nil when a timer asks), `c.place` the room, `c.engine` the engine. A kind that fails with an error counts as not met, and the error is in the log. An engine kind can't be replaced.
