# Presentation

How YamiMUD shows the game to each player (1.0.0): one formatting framework, colour themes, player preferences, prompts, combat message modes and message templates, all editable by packs and in the Studio. None of it changes gameplay: the same things happen, told more clearly.

Related: [the help system](HELP.md), [Player Guide](guides/PLAYER_GUIDE.md), [Studio](STUDIO.md), [Configuration Reference](reference/CONFIGURATION.md#presentation).

- [Design](#design)
- [Formatting](#formatting)
- [Themes](#themes)
- [Preferences](#preferences)
- [Prompts](#prompts)
- [Combat messages](#combat-messages)
- [Message templates](#message-templates)
- [Packs](#packs)
- [The Studio](#the-studio)
- [Clients and accessibility](#clients-and-accessibility)
- [Tests](#tests)
- [Limitations](#limitations)

## Design

- **One formatter per viewer.** `engine.presentation.format_for(session_or_character)` returns a `Presentation::Format` built from that viewer's style: theme, width, character set, screen-reader mode, detail and page length. Commands lay out output with it and nothing else, so every screen follows the viewer's choices and no command formats on its own.
- **Semantic colour.** Text is coloured by role (`heading`, `good`, `warn`, `you_hit`, ...), never by a fixed colour; a theme maps roles to colour tags. `{@role}` in any template takes the reader's colour.
- **Preferences in the character.** Kept in the character's settings with the existing persistence: no new save format, nothing to migrate.
- **Records and packs.** Help files, help categories, themes and message templates are records (Studio) and pack definitions, merged over the engine's own: the Studio's record wins, then the last pack's, then the engine's.

`lib/yamimud/presentation/`:

| File | |
|---|---|
| `format.rb` | `Style`, `Format`: headers, tables, lists, key-value pairs, bars, dividers, messages, wrapping, pages |
| `theme.rb` | roles, built-in themes, validation |
| `prefs.rb` | preferences: names, values, defaults, storage |
| `prompt.rb` | prompt presets, tokens, templates |
| `messages.rb` | message templates and their precedence |
| `help.rb`, `help_topics.rb` | the [help system](HELP.md) |
| `html.rb` | text with colour tags as HTML (Studio previews) |
| `sample.rb` | sample screens and values for previews |
| `system.rb` | `engine.presentation`: themes, styles, messages, help, prompts, paging |

## Formatting

```ruby
f = engine.presentation.format_for(ctx.session || ctx.actor)
ctx.reply(f.lines(
  f.header("Inventory", "3 items"),
  f.table(rows, headers: %w[Item Weight], align: %i[l r]),
  "",
  f.kv([["Carried", "12/40"]]),
  f.bar(42, 60, label: "Health"),
  f.success("Saved.")
))
```

| Method | |
|---|---|
| `header(title, right = nil)` | a framed title line (screen readers: `title: right`) |
| `subheader(title)` | a section title |
| `divider` | a full-width rule |
| `table(rows, headers:, align:, indent:, min:, rule:, wrap:)` | aligned columns, measured without colour tags; too wide, the last column wraps under itself (others shrink and end in `…`); screen readers get `header: value` rows |
| `kv(pairs)` | aligned `Label: value` lines |
| `list(items, bullet:)` | a bulleted list |
| `bar(value, max, size:, label:)` | a progress bar coloured by fullness; screen readers: `42 of 60 (70%)` |
| `success`, `warning`, `error`, `hint` | messages with a symbol (`✔ ! ✘`, ASCII `+ ! x`) or words for screen readers |
| `status(ok, text)` | a ✔ / ✘ status indicator |
| `wrap(text, width, indent:)` | word wrap that ignores colour tags |
| `pad`, `truncate`, `visible` | colour-aware alignment |
| `pages(text)` | split into the viewer's page length |
| `lines(*parts)` | join parts; `nil` is left out, `""` is one blank line |

`Commands::Views.table(rows, headers)` (used by many commands since 0.x) is now this table with a rule under its headers, and `Views.heading(viewer, title, right)` the shared heading. Long output (help pages, command lists) is paged with `engine.presentation.paged(session, text)` when the player sets a page length; `more` shows the next page.

Screens on the formatter in 1.0.0: help (index, categories, topics, search, entries), `commands`, `prefs`, `prompt`, `theme`, inventory, equipment, statistics, resources, recipes, shops, quests, companions (list and status), vehicle status and combat status. Every table drawn by `Views.table` follows it too.

## Themes

Roles (`Presentation::Theme::ROLES`): `heading`, `subheading`, `border`, `label`, `value`, `dim`, `emphasis`, `accent`, `link`, `good`, `warn`, `bad`, `info`, `you_hit`, `hit_you`, `others`, `companion`, `critical`, `avoid`, `status`, `heal`, `defeat`.

Built in: `default`, `muted`, `high_contrast` and `plain` (no colour at all). A theme names a `base` and changes only the roles it lists:

```ruby
presentation_theme :ember, base: :default, description: "Warm tones",
  roles: { "heading" => "{#ffb060}{bold}", "border" => "{#7a3b10}", "good" => "{#9ccc65}" }
```

Roles are colour tags only (`{red}`, `{bold}`, `{#rrggbb}`, `{c208}`, `{bg_blue}`); anything else is refused when the pack loads or the record is saved. Colour depth follows each client (16, 256 or truecolor), and `color off` still turns all colour off.

## Preferences

`prefs` lists them; `prefs <name> <value>` changes one; `prefs <name> default` resets it. Server defaults come from [`presentation.*`](reference/CONFIGURATION.md#presentation).

| Preference | Values | |
|---|---|---|
| `theme` | a theme's name | colours |
| `width` | `auto`, 40-250 | `auto`: the client's window (NAWS), else 80 |
| `detail` | `compact`, `standard`, `detailed` | how much commands show (help leaves out arguments and examples when compact; `detailed` lays out people you look at: description, one coloured line per effect you perceive, equipment by slot in its effect's colour) |
| `prompt` | `off`, `classic`, `minimal`, `standard`, `detailed`, `custom` | the [prompt](#prompts) |
| `prompt_custom` | a template | set with `prompt custom <template>` |
| `combat` | `compact`, `standard`, `detailed` | [combat messages](#combat-messages) |
| `charset` | `auto`, `unicode`, `ascii` | lines, bars and symbols; `auto` uses ASCII when the client refused UTF-8 |
| `page` | `0`, 10-200 | lines per page of long output |
| `screenreader` | `auto`, `on`, `off` | words instead of frames and bars; `auto` follows the client (MTTS) |
| `autolook` | `on`, `off` | the room when you arrive (off: its name only) |
| `brief` | `on`, `off` | arriving shows rooms without their description (`look` shows all) |

They are stored in the character's settings (`settings.prefs`, only the ones that differ from the defaults), saved and restored with the character, and survive hot reboots. `theme <name>` and `prompt <preset>` are shortcuts.

## Prompts

`prompt` shows yours with a preview; `prompt <preset>` picks one; `prompt custom <template>` builds your own; `prompt tokens` lists the tokens.

| Preset | |
|---|---|
| `classic` | the prompt before 1.0 (`rpg.prompt`: numbers or bars of `rpg.prompt_resources`); the default |
| `minimal` | resources |
| `standard` | resources, combat and your target, your mount or vehicle |
| `detailed` | all of that, your weapon, states, companions and the time and weather |
| `off` | `> ` |

Tokens: `%{resources}`, `%{res:ID}`, `%{max:ID}`, `%{pct:ID}`, `%{bar:ID}` (by resource id or abbreviation), `%{combat}`, `%{target}`, `%{move}`, `%{weapon}`, `%{effects}`, `%{companion}`, `%{mount}`, `%{env}`, `%{room}`, `%{exits}`. A section `%{?token}...%{/}` shows only when its token has something to show. Colour with tags or roles: `{@warn}`.

```
prompt custom %{res:hp}/%{max:hp} %{?combat}{@bad}[%{target}]{x} %{/}%{?mount}(%{mount}) %{/}>
```

`%{target}` shows an opponent only as far as combat lets the player perceive them. It uses the same rules as `combat`: sight, distance, darkness, concealment, disguises and a vehicle's sensors. Its forms:

- in full view: the name they know the opponent by, and a condition word;
- glimpsed: a shape ("a hooded figure", "a contact");
- out of sight: "someone".

Conditions, there and in `%{companion}`, come from the combat system's vital resource for each creature, mount, vehicle or mech (`combat.vital`, or what a pack's extension names for it). They fall back to the first resource shown in prompts. No resource is assumed: tokens read the game's own resource definitions, and a token whose system is off (no combat pack, no vehicles) is empty. Templates are at most 300 characters and checked when set.

## Combat messages

Each exchange is told three ways, as before: to the attacker, the defender and onlookers, with the same perception rules (who is seen, what a shot from out of sight reveals, numbers only to those involved). Each reader now gets it in their own colours and mode:

| Mode | |
|---|---|
| `compact` | `> the bandit -12!`, `< the bandit hit`, `Aria > the bandit: hit` |
| `standard` | the sentence and, for those involved, the amount and `critical!` |
| `detailed` | as standard, plus your chance to hit or defend and the damage before armour |

What a blow is called, the first of these that applies:

1. the action's own `messages: { verb: }` ("Grakk's earthshatter");
2. the weapon profile's `noun` ("a war mech's cannon burst");
3. for a weapon that shoots (not a thrown one), its ammunition ("Dov's arrow"), else "shot";
4. for a weaponless attack with a projectile (a spell, a creature's spit), the projectile type's noun ("Mage's lance of frost");
5. the profile's name ("slash", "bite");
6. the action's name ("shockwave").

An action's range never makes a spell or a natural attack a "shot".

An area attack made in the same room names its maker and its attack ("Grakk's earthshatter wounds your arms!"), but only to readers who perceive the maker. That covers the one hit and the onlookers, each by their own sight. With the appearance system, its rules decide: darkness, hiding and invisibility (unless the reader sees hidden things), blindness, and disguises and unlearned names, so a stranger reads "a red-haired, masked woman's shockwave". Without it, combat's own rule applies: a hidden or invisible maker isn't named. Readers who can't perceive the maker, and anyone the attack reaches from another room, read "The attack grazes your legs!".

Roles tell lines apart: `you_hit` your attacks, `hit_you` incoming, `others` other combatants, `companion` your companion's attacks, `avoid` dodges, blocks and parries, `dim` misses, `critical`. Status, healing and defeat lines keep their wording.

Companions and living mounts (a tamed griffin as much as a companion warhorse): their owner, and the rider of a mount, hear their fight by name, injuries and bleeding included ("A griffin suffers a deep wound to its legs.") ("A black warhorse's bite hits a grey wolf's legs. (7)"): its attacks in the `companion` colour, blows it takes and attacks aimed at it ("A grey wolf swings at a black warhorse!") in the `hit_you` colour, with the amounts. A machine's pilot still hears "you" of the machine. Onlookers get no numbers in any mode. The prompt's `%{combat}` and `%{target}` follow the fight of the mount or vehicle a player rides.

## Message templates

`Presentation::Messages::DEFAULTS` holds the engine's wording for combat exchanges, help and preferences; `engine.presentation.messages.ids` lists them. Override any in a pack or as a Studio record (a record's id is the template's with underscores for dots: `combat_hit_you`):

```ruby
message_template "combat.hit.you", "You %{severity} %{target} with your %{action}!"
message_template "combat.critical", "{@critical}*CRITICAL*{x}"
```

Placeholders are `%{name}` (unknown ones are empty), colours are tags or `{@role}`; links (`{send}`) are refused. Combat placeholders: `attacker`, `attackers` (possessive), `defender`, `action`, `severity`, `target` (with the body part, from the reader's point of view), `thing`, `avoid`, `avoids`, `source`, `result`.

## Packs

| DSL | |
|---|---|
| `help_topic id, text, title:, aliases:, category:, summary:, syntax:, arguments:, requirements:, examples:, related:, keywords:, permission:` | a help file ([HELP.md](HELP.md)) |
| `help_category id, title:, order:, description:` | a help category |
| `presentation_theme id, roles:, base:, description:` | a theme |
| `message_template id, text` | a message's wording |

The last pack loaded wins; the Studio's records win over packs. `--check-content` checks all of them.

## The Studio

The **Presentation** tab ([STUDIO.md](STUDIO.md)):

| View | |
|---|---|
| Help files | every entry your role may read, with its category, kind, source and permission; preview any `help ...` query; edit or override (a `help_topic` record) |
| Help categories | titles and order; preview a category page |
| Themes | edit roles and see a sample screen change as you type; save as a record |
| Messages | every template with its source; try changes with sample values; override |
| Prompt designer | presets, your template, sample values, the token list |
| Output preview | any read-only screen (`help ...`, `commands`), any text, or a sample screen |

Every preview takes a theme, width, character set, detail and screen-reader mode, and is rendered by the server exactly as a truecolor client shows it (`POST /api/presentation/preview`). Edits are records in the geography draft, published and rolled back like any other.

## Clients and accessibility

| Client | |
|---|---|
| Telnet | ANSI at the client's depth; widths from NAWS; ASCII when CHARSET refuses UTF-8; screen-reader mode from MTTS |
| WebSocket, web client | the same text; the web client renders colour |
| GMCP | unchanged: packages carry data, not formatting |
| Screen readers | no frames, rules or bars: titles as `Title: detail`, tables as `Header: value` rows, bars as `42 of 60 (70%)`, symbols as words (`Done:`, `Warning:`, `Error:`) |

The `plain` and `high_contrast` themes, `charset ascii`, `width`, `page` and `color off` cover terminals without colour, Unicode or wide windows.

## Tests

`test/unit/test_presentation.rb` (formatting, themes, preferences, prompts, messages, help, HTML), `test/integration/test_presentation_clients.rb` (Telnet with and without NAWS, UTF-8 and screen readers; WebSocket; GMCP unchanged; persistence across logins and hot reboot; pack and Studio overrides; permissions; combat modes as seen by each reader), `test/integration/test_presentation_studio.rb` (the Presentation tab in the real front end under Node; admins' records through drafts and publishing), `test_permission_audit.rb` and `test_hostile_input.rb` (the new Studio routes).

## Limitations

- Themes colour roles, not individual commands; a command that does not use the formatter keeps its own colours (most older detail screens colour a few words directly; they follow `color` and the client's depth, not the theme).
- `detail` changes help and the formatted screens; other commands' wording is the same in every mode.
- Combat message modes cover exchanges (hits, avoids, misses, cover); status, healing and defeat lines are worded by their systems.
- Previews in the Studio use sample values, not a live character.
