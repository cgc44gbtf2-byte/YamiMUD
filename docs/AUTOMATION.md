# Technique shortcuts and automatic techniques (1.0.16)

A guide for players, builders and administrators. The reference, with
every status and setting, is in [COMBAT.md](COMBAT.md#technique-shortcuts-1016);
Ashen Dominion's defaults and build examples are in
[ASHEN_DOMINION.md](games/ASHEN_DOMINION.md#shortcuts-and-automatic-techniques-1016).

## Contents

- [For players](#for-players)
- [Conditions](#conditions)
- [Targets](#targets)
- [Companions](#companions)
- [For builders](#for-builders)
- [For administrators](#for-administrators)
- [For client authors](#for-client-authors)
- [Safety](#safety)
- [Upgrading](#upgrading)

## For players

**Shortcuts.** Every technique can be used by a short word or by its
name, then whom: `tf bandit` does what `perform twin fang bandit` does.
Without a name it goes at your current target. Nothing that fits two
techniques runs: you are shown both.

| command | |
|---|---|
| `alias` | your own shortcuts |
| `alias all`, `abilities aliases` | every technique you know with its shortcuts |
| `alias <word> <technique>` | your own (a word of 1-12 letters and digits) |
| `alias remove <word>` | take one away (a default too, for you only) |
| `alias reset <word>`, `alias reset all` | back to the game's defaults |

A command's own name always comes first, so no shortcut can be `look` or
`north`. Your shortcuts follow the technique, not its name: if the game
renames it, they still work.

**Automatic techniques.** `autotech add <technique>` puts a technique in
your list; `autotech on` switches them on. In a fight, whenever your
automatic attack would come round, the first entry that is ready is used
for you exactly as if you had typed it: the same costs, cooldowns, timing
and checks. If none is ready, your basic attack goes on. Anything you
type comes first.

| command | |
|---|---|
| `autotech` | the status box: each entry and why it is or isn't ready |
| `autotech on`, `off` | switch them on or off |
| `autotech add <technique>`, `remove <technique>`, `clear` | the list |
| `autotech enable <technique>`, `disable <technique>` | keep its place, skip it |
| `autotech priority <technique> <n>` | move it |
| `autotech condition <technique> <condition>` | when (`always` to clear) |
| `autotech target <technique> <who>` | whom |
| `autotech reserve <resource> <n%>`, `reserve <resource> off` | keep some back |
| `autotech reserve override <technique> on` | this one may dip into it |
| `autotech refresh <technique> on` | renew a buff that is still active |
| `autotech ultimates on` | allow ultimates, transformations, summonings |
| `autotech announce off` | no "[auto] Twin Fang" line |

**Rotations.** `rotation create Solo` keeps your list, reserves, the
ultimates setting and your companions' lists under a name. `rotation load
<name>` switches, even in a fight, without resetting a cooldown or an
action. Also `rotation`, `rotation save [name]`, `rotation inspect
<name>`, `rotation rename <old> <new>`, `rotation delete <name>`. Up to 8
(the game may set another limit). A rotation can be named by the start of
its name when only one starts so; when two do, both are named back and
nothing is chosen. Deleting takes the whole name.

**Statuses**: Ready, CD (cooling down), Conditions not met, No valid
target, Already active, Not enough resources, Below reserve, Out of range,
Missing equipment, Unavailable (you can't use it now; it stays in the
list), Can't now (the technique's own check refused), Failed: waiting (it
was refused when used; tried again after a few seconds), Needs ultimates
on, Not allowed, Disabled, Gone.

## Conditions

Conditions are words the game reads, never code. Join them with `and`
and `or` (`and` binds first), at most 6 parts and 200 characters.

| condition | true when |
|---|---|
| `self.hp < 40%` | your health is below 40% of its maximum |
| `self.stamina >= 30` | you have at least 30 stamina (an amount) |
| `target.hp <= 25%` | your target is badly hurt |
| `companion.hp < 50%` | your most hurt companion here is |
| `party.hp < 60%` | the most hurt of you, your companions and your party here is |
| `enemies >= 3` | at least three are fighting you |
| `outnumbered` | more are fighting you than stand with you (you and your allies here) |
| `self has <state>`, `self lacks <state>` | a state on you (as `target has`, `companion lacks`), by its name; a name the game doesn't have is refused |
| `after block`, `after dodge`, `after parry`, `after defense` | you did, in the last 3 seconds |
| `weapon <word>` | what you wield (a class, a category or a word of its name) |
| `transformed`, `not transformed` | |
| `target.distance <= 1` | rooms away |
| `target in melee`, `target at range` | |
| `always` | (clears a condition) |

`hp`, `sta`, `eng` and `mp` are short for health, stamina, energy and mana;
any resource the game has works. Comparisons: `<`, `<=`, `>`, `>=`, `=`, `!=`.

## Targets

`opponent` (your current target; also `target`), `self` (`me`),
`companion` (`pet`: the most hurt of yours here), `party` (the most hurt
ally here), `threat` (the enemy most set on you), `weakest`, `nearest`,
`leader` (your party leader's target); for a companion's list also
`owner`. An enemy is always someone already fighting you or your side:
automation never starts a fight and never picks a new one. An automatic
area technique lands only on those already fighting your side, never on
anyone else its pattern reaches (typed, it works as it always has). With
PvP automation off, another player's character, what they control and
their companions are all theirs: never a target, never hit by an area.
Someone with no route to you counts as neither near nor at range.

## Companions

`companion autotech <companion> ...` takes the same words for a
companion's own list (`on`, `off`, `add`, `remove`, `enable`, `disable`,
`priority`, `condition`, `target`, `clear`). The companion uses them with
its own resources and cooldowns, and only its own techniques. Its behavior
mode still decides whether it fights at all. Reserves and the ultimates
setting are yours, for every list: a companion keeps your reserve
percentages back from its own pools. A synchronized technique is checked by
the technique itself, for both of you: when your partner is away, down or
unable, it shows "Can't now" and the next entry is used.

## For builders

Three fields on a combat action (content data, checked when content loads):

- `aliases: [tf]`: default shortcuts. A badly formed alias, a command's
  name, a direction, a reserved word, or one two actions share is an error
  to `--check-content` and is not used.
- `automation: allowed | permission | never`: `permission` needs the
  player's `autotech ultimates on` (ultimates, transformations,
  summonings); `never` is never used automatically.
- `auto_target: enemy | ally | self | area`: whom it is for; without it the
  action's kind decides (attacks at enemies, defense and utility for an
  ally).

A pack can add them to actions defined elsewhere with
`configure_combat_action <id>, aliases: [...], automation: "permission"`.
Nothing in the engine is particular to one game.

## For administrators

In `config/yamimud.yml` (all optional; defaults shown):

```yaml
combat:
  aliases:
    enabled: true          # shortcuts at all
    max_personal: 100      # each player's own
    names: true            # a technique's name works as a command
  autotech:
    enabled: true          # automatic techniques at all
    pvp: true              # against players' combatants, where PvP is allowed
    max_entries: 10        # entries in a list
    max_conditions: 6      # parts in a condition
    max_profiles: 8        # saved rotations
    retry: 4               # seconds an entry waits after being refused
    restricted: []         # action ids never used automatically
    default_reserves: {}   # e.g. { energy: 20 } for players who set none
    announce: true         # "[auto] Twin Fang" lines
    gmcp: true             # Char.Techniques and Char.Autotech
```

Staff permissions are unchanged; these commands are players'. Automation
leaves no mark on game balance: it uses nothing a typed command couldn't.

## For client authors

- `Char.Techniques`: `{ "techniques": [ { "name", "aliases", "usable", "ready", "cooldown" } ] }`:
  `usable` is false when something other than a cooldown stands in the way,
  `cooldown` the seconds left when sent (count it down yourself). Sent at
  login, when shortcuts change, when a technique is learned or unlocked,
  when one of the player's cooldowns begins, and after a staff `restore`.
- `Char.Autotech` (change-only): `{ "on", "profile", "profiles", "ultimates",
  "reserves", "entries": [ { "name", "alias", "priority", "enabled",
  "condition", "target", "status", "status_text", "cooldown" } ] }`.

Names only; no internal identifier is sent. The bundled web client draws a
techniques row: an Auto on/off toggle, each entry's status, and buttons
that send a technique's shortcut.

## Safety

- Automation runs only inside the combat system's own automatic attack:
  no timer of its own, no scan of every action per tick, no separate damage
  calculation. Each use goes through `Combat#act` with every validation.
- It stops when the fight ends, when the fighter falls, and when the player
  is not connected (link-dead). It never moves, explores, picks a fight,
  loots or farms.
- One action at a time, as the combat system allows; a refused use pauses
  that entry only.
- Only the configuration is saved (on the character). Last use and pauses
  are memory, gone after a restart or copyover.
- Diagnostics in the log are rate-limited (once a minute per player and
  technique).

## Upgrading

No migration step. A character from before 1.0.16 has no shortcuts of its
own and an empty list with automation off; the game's default shortcuts
work at once. Nothing else about the character changes.
