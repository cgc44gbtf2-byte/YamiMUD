# Player Guide

Playing on a YamiMUD server: connecting, finding your way, and making the game look and read the way you like. Every game built on YamiMUD names its own statistics, resources and systems, so this guide speaks in general terms; `help` in the game always describes that game.

Other guides: [Builder](BUILDER_GUIDE.md) · [Content packs](CONTENT_PACK_DEVELOPMENT.md) · [Engine](ENGINE_DEVELOPMENT.md) · [Server administration](SERVER_ADMINISTRATION.md) · [Index](../INDEX.md)

- [Connecting](#connecting)
- [Your first minutes](#your-first-minutes)
- [Finding help](#finding-help)
- [Making it yours](#making-it-yours)
- [Your prompt](#your-prompt)
- [Combat messages](#combat-messages)
- [Accessibility](#accessibility)
- [Systems you may meet](#systems-you-may-meet)

## Connecting

Any MUD client works (Mudlet, TinTin++, MUSHclient, a plain telnet), as does the server's browser client when the server offers one. Colour depth, window width and character set are detected from your client; `client` shows what was detected and `color` overrides colour ([Protocols](../PROTOCOLS.md)). Create an account, then a character; `quit` saves and leaves, and your character is saved as you play.

## Your first minutes

Type `help newplayer`. In short: `look` (`l`) describes where you are; walk by typing a direction (`north`, `n`); `exits` and `map` show the ways out; `inventory` (`i`) and `equipment` show what you carry and use; `say`, `tell` and `chat` talk. Commands can be shortened while they stay unambiguous.

## Finding help

| Type | |
|---|---|
| `help` | the categories |
| `help <topic or command>` | one entry: what it does, how to type it, examples, related entries |
| `help <category>` | everything in a subject: `help combat`, `help economy` |
| `help search <words>` | find anything |
| `help topics` | every topic |
| `commands` | the commands you can use |

More: [the help system](../HELP.md). Every command, by role: [COMMANDS.md](../COMMANDS.md).

## Making it yours

`prefs` lists your preferences and `prefs <name> <value>` changes one; they are saved with your character.

| | |
|---|---|
| `theme <name>` | colours: `default`, `muted`, `high_contrast`, `plain` (none), and any the game adds; `theme` shows samples |
| `prefs width 100` | lines this long (`auto`: your window) |
| `prefs detail compact` | shorter screens; `detailed` also lays out people you look at, with each visible effect on its own line and their equipment by slot |
| `prefs charset ascii` | plain `-` and `#` instead of lines and blocks |
| `prefs page 30` | long output a page at a time; `more` for the next |
| `prefs brief on` | arriving shows a room's name, exits and who is there, without its description |
| `prefs autolook off` | arriving shows only the room's name |

All preferences: [Presentation](../PRESENTATION.md#preferences).

## Your prompt

The line before your cursor. `prompt` shows yours with a preview; `prompt minimal`, `prompt standard` or `prompt detailed` picks a ready-made one; `prompt custom <template>` builds your own from tokens (`prompt tokens` lists them), for instance:

```
prompt custom %{resources} %{?combat}[%{target}] %{/}%{?mount}(%{mount}) %{/}>
```

Tokens show only what your game has: no game is assumed to have health or mana. [Prompts](../PRESENTATION.md#prompts).

## Combat messages

`prefs combat compact` gives one short line per exchange, `standard` sentences with the amounts that concern you, `detailed` adds your chances and where blows landed. Your attacks, attacks on you, other fights, your companion's attacks, dodges and misses, and critical hits each have their own colour in your theme. You only learn what your character could perceive. [Combat messages](../PRESENTATION.md#combat-messages).

## Accessibility

`prefs screenreader on` (or a client that announces itself as a screen reader) replaces frames, rules and bars with words: titles read as "Inventory: 3 items", tables as "Item: lantern, Weight: 1", bars as "42 of 60 (70%)". `theme high_contrast` or `theme plain`, `prefs charset ascii`, `prefs width` and `prefs page` help with other needs. `help accessibility` in the game. [Clients and accessibility](../PRESENTATION.md#clients-and-accessibility).

## Systems you may meet

Each is optional; a game has the ones its builders chose. In the game, `help <category>` explains each as that game defines it.

| | |
|---|---|
| Statistics and resources | `stats`, `resources` ([RPG](../RPG.md), [Resources](../RESOURCES.md)) |
| Equipment and crafting | `equipment`, `wear`, `craft`, `recipes` ([Equipment](../EQUIPMENT.md), [Advancement](../ADVANCEMENT.md)) |
| Combat | `attack`, `combat`, `flee`, `consider` ([Combat](../COMBAT.md)) |
| Economy | `list`, `buy`, `sell`, `wallet`, `bank`, `market` ([Economy](../ECONOMY.md)) |
| Companions | `companions`, `companion` ([Companions](../COMPANIONS.md)) |
| Parties | `party`, `pchat` (alias `gt`): invite, follow, ready checks, shared rewards and loot ([Parties](../PARTIES.md)) |
| Mounts and vehicles | `mount`, `board`, `pilot`, `vehicle` ([Vehicles](../VEHICLES.md)) |
| Appearance and identity | `describe`, `introduce`, `disguise`, `effects` ([Appearance](../APPEARANCE.md), [Effects](../EFFECTS.md)) |
