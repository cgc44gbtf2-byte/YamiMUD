# The help system

One searchable, categorized index of everything a player can ask about (1.0.0). Related: [Presentation](PRESENTATION.md), [Player Guide](guides/PLAYER_GUIDE.md), [Commands](COMMANDS.md).

- [Using help](#using-help)
- [Entries](#entries)
- [Categories](#categories)
- [Writing help files](#writing-help-files)
- [Permissions](#permissions)
- [Search](#search)

## Using help

| Type | Shows |
|---|---|
| `help` | the contents: the categories, in columns |
| `help newplayer` | the first steps (also `help basics`) |
| `help <topic>` | a topic: title, summary, usage, arguments, requirements, text, commands, examples, related entries |
| `help <command>` | a command, generated from its own metadata (and the command it abbreviates: `help inv`) |
| `help <category>` | a category's topics (with their summaries) and its commands (names, in columns): `help combat`, `help companion`, `help mounts` |
| `help category <name>` | a category when a topic shares its name: `help category getting started` |
| `help command <name>` | a command when a topic or category shares its name: `help command combat` |
| `help search <words>` | every entry that matches all the words, best first |
| `help topics` | the categories that have topics, with how many |
| `help topics <category>` | that category's topics, with their summaries |
| `help topics all` | every topic by name, by category |
| `commands [category]` | the commands you can use, by category |

(1.0.17) Pages are laid out like a book's contents: short, one level at a
time, each ending with the way back (`Back: help`, `More: help combat`).
Every category, topic and command on them is a link: clickable in clients
that show MXP links, and otherwise the very words to type. A topic is shown
by its title ("Automatic techniques"), and typing the title finds it; where
two topics share a title, or a title would find something else, its own
name is shown instead ("Ember equipment"). A link is never cut by word
wrap, at any width; a screen reader hears each list as one line.

A word that is a topic's own name or one of its aliases shows the topic,
even when a command has that word (`help autotech`: the game's guide; its
page ends with the command's syntax and a link to `help command autotech`).
A topic's title comes after commands and categories: `help combat` is the
Combat category even where a topic is called "Combat". A word that is a
category and a command shows the category with the command's syntax at the
top. Nothing found: the closest entries are suggested, as links. Long
pages follow the player's `prefs page`.

### A topic page (1.0.19)

A page reads top to bottom: the title as written (not in capitals), the
summary in one dim line, **Usage** with one form a line (`attack <who> |
attack <who> <dir>` becomes two), the text, **Commands** as a table of what
to type and what it does, **Examples** with what each does beside it, then
**Related** and the way back. A command's page also shows its aliases; a
topic's aliases are only for finding it. Where a topic shares a word with a
command and doesn't already show it (in its usage or commands table), the
command's usage follows, with a link to its full page. Long names in a
table put their text on the next line rather than push every row over.

Every command a topic names in its commands table or examples is checked
by the tests to exist (a command, its alias, or a technique shortcut).

## Entries

| Field | |
|---|---|
| `title`, `aliases` | what it is called; every alias finds it |
| `category` | one of the [categories](#categories) |
| `summary` | one line, shown in lists and search results |
| `text` | the body: short paragraphs; a block of indented `name  what it is` lines (two spaces or more between) is shown as an aligned table |
| `syntax` | usage lines |
| `arguments` | `{"<name>" => "what it is"}` |
| `requirements` | what is needed to use it |
| `examples` | lines a player can type, each with a note on what it does: `["autotech on", "and go"]` (a plain string works too) |
| `commands` | (1.0.19) the commands that go with a topic: `[["autotech add <technique>", "put one in your list"], ...]`, shown as a table |
| `related` | other entries (shown only if the reader may see them) |
| `keywords` | extra search words |
| `permission` | `play` (default), `build`, `admin` or `owner` |

Entries come from four places, merged by id, later winning:

1. **Commands**, generated from their registration: name, aliases, usage (syntax and `<argument>` names), help text (the first sentence is the summary), capability (permission) and category; examples, related commands, arguments and requirements for the engine's main commands are in `Presentation::HelpTopics::COMMANDS`.
2. **The engine's topics** (`Presentation::HelpTopics::TOPICS`): getting started, character creation, preferences, prompts, accessibility and one overview per system; a system's overview only when that system is on.
3. **Packs' topics** (`help_topic`).
4. **The Studio's records** (`help_topic`), which override anything.

A topic merged over a command of the same name keeps the command's syntax and aliases.

## Pages for everything in the game (1.0.36)

`help <name>` also answers for every statistic, resource, skill, technique (by its shortcut too), combat state, and whatever kinds a pack adds. They are made from the definitions (`Presentation::Reference`, `Presentation::TechniquePage`), so nobody keeps numbers up to date by hand, and what a technique does is worked out for the character reading it: its damage from them, its cost, rounds, reach, needs, the statistics behind it, what each rank of its skill gives, and whether they have it.

A help topic or a command of the same name comes first, with a line saying how to reach the other (`help skill healing`). `help search` lists these pages too.

- A technique's, skill's or state's `description` is the page's first line.
- `does:` (a list, on a `combat_action`) says in words what a pack's own code does.
- `help_topic ..., reference: "passive"` files a page under a kind of its own: `help passive <name>`.

## Descriptions (1.1.2)

A page begins with what its subject is, in three lines or more on a screen of 80 columns: the one line that lists and search results show, and then what it leaves out, such as when to use it and what to expect. `test/unit/test_help_descriptions.rb` checks every page of the engine and its packs.

- The engine's commands: `lib/yamimud/presentation/help_details.rb`.
- A pack's own, in `pack.rb` or a file it includes. Of several packs' texts for one page the last pack's is shown, so a game can use its own words for an engine pack's skill *(1.2.0)*:

```ruby
help_details :command, ponder: "Everyone in the room can see that you are lost in thought. It has no other effect."
help_details :skill, parrying: "You need a weapon in your hands. You cannot parry arrows, bullets or an attack you do not see."
```

**How to write them** (1.1.3). Say what the thing does, what you need for it and what to type, in short sentences and everyday words. Leave out sayings, pictures and hints the reader has to work out. "You defend yourself by pushing the attacker's weapon away with your own", not "Turning a blow aside".

The kinds are `command`, `topic`, `statistic`, `resource`, `skill`, `technique`, `state`, and a pack's own kinds of reference page. A pack's text for a command takes the place of the engine's.

## Categories

Getting Started, Character Creation, Statistics and Resources, Skills and Abilities, Combat, Equipment, Crafting, Economy, Companions and Summons, Mounts and Vehicles, Appearance, World Exploration, Communication, Roleplay, Building, Administration. A command's own category decides its help category (with a few names placed by subject: crafting, roleplay, abilities); builders' commands are Building, staff commands Administration. Packs and the Studio add categories (`help_category`) or retitle and reorder these.

## Writing help files

In a pack:

```ruby
help_topic :fishing, <<~TEXT,
  Cast from any room by water. What bites depends on the water, the hour and your bait.
TEXT
  title: "Fishing", category: :exploration, summary: "Catching fish: where, when and with what.",
  syntax: ["fish", "fish with <bait>"], arguments: { "<bait>" => "something edible you carry" },
  requirements: "a rod, held", examples: ["fish", "fish with worm"], related: %w[gather cook],
  keywords: %w[angling rod bait]

help_category :seafaring, title: "Seafaring", order: 95, description: "Ships, ports and the sea."
```

In the Studio: Presentation → Help files → **+ new help file** (or **Override** on any entry), with a live preview of the page as players see it. A help file needs a text or a summary; a permission must be a capability.

## Permissions

An override never lowers who may read an entry. A topic, a pack's or a Studio record keeps the stricter of its own permission and that of the entry it replaces, so a topic named after an admin command stays an admin page (1.0.0). A stricter override does apply.

Players see only entries their role allows: a builder's topic, a staff command and anything marked `permission: admin` are missing from their index, categories, search and suggestions, and `help <it>` answers as for an unknown word. `related` links to entries the reader cannot see are left out. The Studio follows the same rule everywhere help records can be read. On the Presentation tab, and through the general record routes (`GET /api/records`, `GET /api/record`, and creating, changing or deleting a record), and in the game through `reclist` and `recedit` (show, set, create, delete), a `help_topic` record is only available to a role that may read it. The permission checked is the strictest of the record's own, the entry in force and the command of that name. To anyone else it doesn't exist (404) or can't be changed (403). Its help index, categories and previews (`help ...`, `commands`) are what the signed-in builder's role may read.

## Search

`help search <words>` matches every word against names and aliases (strongest), titles, keywords, summaries, then text, syntax and examples, and ranks topics above commands of equal score. The first 25 are shown.

## Mistyped commands (1.0.26)

A line no command, exit or technique answers gets the nearest name back instead of "Huh?":

| Typed | Answer |
|---|---|
| `equpiment` | `Unknown command. Did you mean 'equipment'?` |
| `wield swrod` | the command's own refusal, then `Did you mean 'sword'?` |
| `inspect` | `Inspect what?` and the usage line |

- **Words only.** Nothing suggested is ever run.
- **Only what the player may know.** Commands their role may use (never staff commands), exits they can see, techniques they know, things they carry or can see here, people by a name they know, help they may read. Hidden and invisible things are left out.
- **Near means near.** One slip for words up to five letters, two up to nine, three for longer; swapping two letters is one slip. Nothing near: "Huh? (Type 'help' for a list of commands.)", as before.
- `game.suggestions: false` switches it off.

`Suggestions` (`lib/yamimud/commands/suggestions.rb`) reads the tables the commands themselves use. For packs, two events follow every command run through the dispatcher: `command_completed` (`ctx`, `actor`, `command`, `args`) and `command_failed` (the same, with `message`, the refusal). They are published after the reply, can't be cancelled, and carry the command's own name, not the alias typed.
