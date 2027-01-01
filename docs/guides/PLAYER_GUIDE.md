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

## Finding your way

The map fills in as you explore. `map` shows the rooms around you, `map area` the whole area, `map world` the areas you know, `map find bank` where a bank is. `route bank` shows the way there and `travel bank` walks it, one ordinary step at a time; type a direction to take over. `map mark old camp` marks a place, and `travel old camp` brings you back. In the browser, Alt+M opens the full map. `help maps` and `help navigation` explain everything ([Maps and navigation](../MAPPING.md)).

## Water, air and space

In a game that has them, `environment` tells what a place is like and what it does to you, and which ways of moving you have. In water, `swim north`, `dive`, `surface` and `float` do what they say; look at your breath and your stamina. Buy a tank before you dive deep, warm clothes before you climb high, and a suit before you open an airlock. Boats, planes and ships are vehicles: `board`, `pilot`, `start`, then a direction. `help swimming`, `help sailing`, `help flying`, `help spacecraft` and `help vessel combat` say more.

## Finding help

| Type | |
|---|---|
| `help` | the categories |
| `help <topic or command>` | one entry: what it does, how to type it, examples, related entries |
| `help <category>` | everything in a subject: `help combat`, `help economy` |
| `help search <words>` | find anything |
| `help topics` | the categories that have topics (`help topics <category>`, `help topics all`) |
| `commands` | the commands you can use |

More: [the help system](../HELP.md). Every command, by role: [COMMANDS.md](../COMMANDS.md).

## Making it yours

`prefs` lists your preferences and `prefs <name> <value>` changes one; they are saved with your character. *(1.0.0)* `display` shows the same choices with a sample and changes them in plain words: `display theme modern_dark`, `display mode compact`, `display unicode off`, `display hud compact` (a status line above your prompt; `hud` shows it all), `display map on` (a small map under each room), `display room sections` (rooms grouped by kind), `display gap off` (no blank line before the prompt), `display reset`.

| | |
|---|---|
| `theme <name>` | colours and layout: `yamimud` (the logo's colours; `default` while the game is called YamiMUD), `classic`, `modern_dark`, `minimal`, `high_contrast`, `monochrome`, `muted`, `plain` (none), and any the game adds; `theme` shows samples |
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

`combat compact` gives one short line per exchange. `combat standard` tells each blow in a sentence, with the amount that concerns you on the line under it ("  ↳ 27 slashing damage [CRITICAL]"). `combat cinematic` adds fuller narration and announcements. `combat detailed` adds your chances and how each number came about. Your attacks, attacks on you, your party's, your companion's, enemies' abilities, dodges, misses and critical hits each have their own colour in your theme, and their own words too, so colour is never needed.

*(1.0.12)* Bosses are announced with their health, phase and target, and the attacks they wind up stand out (⚠) with the time left. In a big party, `combat filter allies condense` (the default with four or more allies) gathers the others' ordinary blows into one line every few seconds; `combat filter misses hide` and the other filters keep routine lines out. Critical hits, abilities, warnings and what happens to you are always told. `affects` lists what is on you, `cooldowns` your cooldowns, `combat summary` the last fight's summary, and `combat hud on` puts a combat line above your prompt. `combat settings` shows them all. You only learn what your character could perceive. [Combat messages](../PRESENTATION.md#combat-messages), [combat presentation](../PRESENTATION.md#combat-presentation).

## Accessibility

`prefs screenreader on` (or a client that announces itself as a screen reader) replaces frames, rules and bars with words: titles read as "Inventory: 3 items", tables as "Item: lantern, Weight: 1", bars as "42 of 60 (70%)". `theme high_contrast` or `theme plain`, `prefs charset ascii`, `prefs width` and `prefs page` help with other needs. `help accessibility` in the game. [Clients and accessibility](../PRESENTATION.md#clients-and-accessibility).

## Systems you may meet

Each is optional; a game has the ones its builders chose. In the game, `help <category>` explains each as that game defines it.

| | |
|---|---|
| Your character at a glance | `score` (`score full`, `score <section>`, `score customize`: [Score sheet](../SCORE.md)) |
| Statistics and resources | `stats`, `resources` ([RPG](../RPG.md), [Resources](../RESOURCES.md)) |
| Equipment and crafting | `equipment`, `wear`, `craft`, `recipes` ([Equipment](../EQUIPMENT.md), [Advancement](../ADVANCEMENT.md)) |
| Skills | `skills`, `skill`, `abilities`, `techniques`, `spells`, `train`, `learn`, `practice`, `masteries`, `teach` ([Skills](../SKILLS.md)) |
| Ascension | `ascension`, `ascend`, `specializations`, `specialize`, `revert` ([Ascension](../ASCENSION.md)) |
| Combat | `attack`, `combat`, `flee`, `consider` ([Combat](../COMBAT.md)) |
| Economy | `list`, `buy`, `sell`, `wallet`, `bank`, `market` ([Economy](../ECONOMY.md)) |
| Companions | `companions`, `companion` ([Companions](../COMPANIONS.md)) |
| Gathering resources | `deposits`, `survey`, `prospect`, `mine`, `chop`, `fish`, `gather`, `salvage`, `stop`, `machine` (as a game names them): take ore, timber, fish and more from the world ([Resource extraction](../EXTRACTION.md)) |
| Territories | `territory`: who holds the land you stand in and what they allow; claim, buy or found land, grow it, set its policies, give permits, keep its treasury and upkeep ([Territorial claims](../TERRITORY.md)) |
| Property | `property`: who owns the room you're in; buy, sell, auction or lease houses, shops, warehouses and land; invite guests, hand out keys or a code, furnish, extend and upgrade; pay taxes and upkeep from its account; `property reclaim` returns anything held for you ([Property](../PROPERTY.md)) |
| Boards and writing | `boards`, `board`, `note`, `journal`, `read`, `write`, `sign`, `seal`: bulletin boards, letters, your journal, books and scrolls ([Notes and boards](../NOTES.md)) |
| Parties | `party`, `pchat` (alias `gt`): invite, follow, ready checks, shared rewards and loot ([Parties](../PARTIES.md)) |
| Mounts and vehicles | `mount`, `board`, `pilot`, `vehicle` ([Vehicles](../VEHICLES.md)) |
| Appearance and identity | `describe`, `introduce`, `disguise`, `effects` ([Appearance](../APPEARANCE.md), [Effects](../EFFECTS.md)) |
