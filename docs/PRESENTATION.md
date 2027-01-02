# Presentation

How YamiMUD shows the game to each player (1.0.0): one formatting framework, colour themes, player preferences, prompts, combat message modes and message templates, all editable by packs and in the Studio. None of it changes gameplay: the same things happen, told more clearly.

Related: [the help system](HELP.md), [Player Guide](guides/PLAYER_GUIDE.md), [Studio](STUDIO.md), [Configuration Reference](reference/CONFIGURATION.md#presentation).

- [Design](#design)
- [Formatting](#formatting)
- [Themes](#themes)
- [Preferences](#preferences)
- [The display command](#the-display-command)
- [HUD](#hud)
- [Prompts](#prompts)
- [Combat messages](#combat-messages)
- [Combat presentation](#combat-presentation) *(1.0.12)*
- [Screens](#screens)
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
| `hud.rb` | the HUD: its line above the prompt and the `hud` screen (1.0.0) |
| `messages.rb` | message templates and their precedence |
| `help.rb`, `help_topics.rb` | the [help system](HELP.md) |
| `html.rb` | text with colour tags as HTML (Studio previews) |
| `sample.rb` | sample screens and values for previews |
| `combat_text.rb` | *(1.0.12)* combat modes, filters, glyphs and their ASCII and screen-reader forms, settings checks |
| `narration.rb` | *(1.0.12)* combat narration: sentences from an exchange's outcome, builders' templates |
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
| `table(rows, headers:, align:, indent:, min:, rule:, wrap:)` | aligned columns, measured without colour tags; too wide, the last column wraps under itself (others shrink, to 8 columns at least, and end in `…`); still too wide, each row is stacked (1.0.0); screen readers get `header: value` rows |
| `stacked(rows, headers, indent)` | a row at a time: its first cell, then the others on one wrapped line, `Value: 12 · Rank: E+`; a row with one cell filled in (a category) is that cell alone (1.0.0) |
| `kv(pairs)` | aligned `Label: value` lines; long labels give way, long values wrap under themselves |
| `fit(text, width)` | every line at most the width: longer lines wrap under their own indent (1.0.0) |
| `list(items, bullet:)` | a bulleted list |
| `bar(value, max, size:, label:)` | a progress bar coloured by fullness; screen readers: `42 of 60 (70%)` |
| `success`, `warning`, `error`, `hint` | messages with a symbol (`✔ ! ✘`, ASCII `+ ! x`) or words for screen readers |
| `status(ok, text)` | a ✔ / ✘ status indicator |
| `notice(kind, text)` | `:success`, `:warning`, `:error` or `:info`, marked as the theme or player chooses (1.0.0) |
| `section(title, lines)` | a titled section, or nothing when it has nothing to show (1.0.0) |
| `sections(groups)` | categorized lists: `{"Weapons" => [...]}`, empty groups left out (1.0.0) |
| `signed(n, unit)` | `+2.5` / `-1` in the positive or negative colour (1.0.0) |
| `tier(text, n)`, `tier_of(i, size)` | text in a tier's colour (0 lowest to 6 highest); a ladder position as a tier (1.0.0) |
| `progress(value, goal, label:)` | progress toward something: `to Steel: ███░ 38/45` (1.0.0) |
| `compare(rows, headers:, higher:)` | values side by side with the change, coloured better or worse (1.0.0) |
| `suggest(commands)` | `Try: look, inventory` (1.0.0) |
| `paginate(items, page:, per:)` | one page and its `Page 2 of 5` footer (1.0.0) |
| `wrap(text, width, indent:)` | word wrap that ignores colour tags |
| `pad`, `truncate`, `visible` | colour-aware alignment |
| `pages(text)` | split into the viewer's page length |
| `lines(*parts)` | join parts; `nil` is left out, `""` is one blank line |

**Widths** *(1.0.0)*. Text is measured in terminal columns: wide characters (CJK, fullwidth forms, most emoji) take two, combining marks and zero-width characters none (`ANSI.visible_length`, `ANSI.display_width`). Tables, padding, truncation and wrapping all use it, so columns line up with any script. A word wider than the line (a long URL, CJK text without spaces) is broken to fit. When the client reports no window size, `presentation.fallback_width` (80) is used.

**Narrow screens** *(1.0.0)*. Every component stays within the viewer's width (40 to 250 columns):

- **Tables:** when columns can't fit even at 8 columns each, the table is stacked, one row at a time. Its first cell goes on a line, then the other cells on one wrapped line under it, as `Value: 12 · Rank: E+`. A category's title row stays a title.
- **Wrapped last columns:** wrapped to the column's own width. The old floor of 10 columns could make a first piece wider than a narrower column, and the row was laid out again for ever (a stack overflow at 40 columns with four columns and long words).
- **Wrapping and truncation:** `wrap` never makes a line wider than asked (at least one column). `truncate` keeps colour tags whole and drops the `…` when there is no room for it.
- **Headers:** drop their right-hand text, then shorten their title.
- **Bars:** shrink, to 3 cells at least.
- **Cards:** are never wider than the screen.
- **`fit`:** wraps long text lines (rank lines, hints, effect lines) under their indent.
- **Screens on `fit`:** `stats`, `equipment`, `sets`, `effects`, `inventory`, `display` and rooms in `sections` use it. A room's own description in the `classic` layout is left to the client's wrapping, as before.

**Packs** use the same formatter through the script API, without writing colour codes: `api.format(player)` (or `api.format` for plain 80-column text).

`Commands::Views.table(rows, headers)` (used by many commands since 0.x) is now this table with a rule under its headers, and `Views.heading(viewer, title, right)` the shared heading. Long output (help pages, command lists) is paged with `engine.presentation.paged(session, text)` when the player sets a page length; `more` shows the next page.

Screens on the formatter in 1.0.0: help (index, categories, topics, search, entries), `commands`, `prefs`, `prompt`, `theme`, inventory, equipment, statistics, resources, recipes, shops, quests, companions (list and status), vehicle status and combat status. Every table drawn by `Views.table` follows it too.

## Themes

Roles (`Presentation::Theme::ROLES`):

| | |
|---|---|
| layout | `heading`, `subheading`, `border`, `label`, `value`, `dim` (secondary), `emphasis`, `accent`, `link`, `text`, `command` |
| state | `good`, `warn`, `bad`, `error`, `info` |
| combat | `you_hit`, `hit_you`, `others`, `companion`, `critical`, `avoid`, `status`, `heal`, `defeat`, `physical`, `magical` |
| game meanings *(1.0.0)* | `health`, `stamina`, `energy`, `positive`, `negative`, `friendly`, `neutral`, `hostile`, `exit`, `currency` |
| tiers *(1.0.0)* | `tier_0` to `tier_6`, lowest to highest: equipment rarity (by its rank), statistic ranks and equipment ranks (by their place on their ladder) |

Built in *(1.0.0: the five named themes first)*:

| Theme | |
|---|---|
| `yamimud` *(1.1.3)* | the YamiMUD logo's colours: white titles, ruby headings and room names, rose commands and exits, on black. What `default` names while the game is called YamiMUD |
| `classic` | the engine's colours before 1.1.3 (what `default` names for a game with its own name, unless a pack says which theme is the game's: `presentation_theme …, default: true`, 1.0.36) |
| `modern_dark` | a restrained true-colour palette (clients with fewer colours get the nearest), shaded bars, ruled tables, the standard prompt |
| `minimal` | little colour, no frames, ASCII bars, compact spacing and detail, the minimal prompt |
| `high_contrast` | bold and bright, heavy rules, words for notices |
| `monochrome` | no colour at all, but bold and underline still mark headings, warnings, errors and critical hits (nothing relies on colour alone). Its `colour: none` style removes colour from everything the player sees, not only the theme's roles: prompts, messages, room lines and content that write colours themselves *(1.0.0)* |
| `muted`, `plain` | quieter colours; no styling from the theme |

**Layout** *(1.0.0)*: besides colours, a theme sets `style`:

| Style | Values | |
|---|---|---|
| `header` | `rule`, `box`, `underline`, `bracket`, `plain` | how screen titles are drawn |
| `border` | `single`, `double`, `heavy`, `ascii`, `none` | rules and frames (ASCII clients always get `ascii`) |
| `bars` | `blocks`, `shades`, `dots`, `ascii`, `brackets` | progress bars |
| `spacing` | `compact`, `normal`, `relaxed` | space between columns |
| `table_rule` | `on`, `off` | a rule under table headings |
| `notices` | `symbols`, `words`, `brackets` | how success, warnings and errors are marked |
| `density` | `compact`, `standard`, `detailed` | detail for players who haven't chosen |
| `prompt` | `classic`, `minimal`, `standard`, `detailed` | prompt for players who haven't chosen |
| `separator` | up to 5 characters | between parts of a line (prompts, the HUD) |
| `colour` *(1.0.0)* | `full`, `none` | `none`: no colour reaches the player at all, whatever wrote it; bold, dim, italic, underline and reverse still do (the session renders in the `:mono` mode). The player's colour setting still applies: colour `off` sends no codes at all. Studio previews render such themes the same way |

A theme names a `base` and changes only what it lists:

```ruby
presentation_theme :ember, base: :modern_dark, description: "Warm tones",
  roles: { "heading" => "{#ffb060}{bold}", "border" => "{#7a3b10}", "good" => "{#9ccc65}" },
  style: { header: :box, bars: :dots }
```

**Palette** *(1.1.3)*: much is written with plain colours (`{cyan}`, `{bgreen}`), not roles. A theme's `palette` says what those look like, so that all of a game's text follows it:

```ruby
presentation_theme :ember, base: :modern_dark, palette: { cyan: "#ffb060", bcyan: "#ff8a3c", blue: "#7a8fb0" }
```

It is used for clients that show 256 colours or more. With sixteen, a client's own stay, but `yamimud` takes bright red for its ruby and white for its rose. The names are the sixteen of `ANSI::CODES`, from `black` to `bwhite`. The [web client](WEB_CLIENT.md#for-the-games-maker) has its own for each of its themes (`text` in `web_theme`), and shows the player's.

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
| `combat` | `compact`, `standard`, `cinematic`, `detailed` | [combat messages](#combat-messages), [combat presentation](#combat-presentation) |
| `charset` | `auto`, `unicode`, `ascii` | lines, bars and symbols; `auto` uses ASCII when the client refused UTF-8 |
| `page` | `0`, 10-200 | lines per page of long output |
| `screenreader` | `auto`, `on`, `off` | words instead of frames and bars; `auto` follows the client (MTTS) |
| `autolook` | `on`, `off` | the room when you arrive (off: its name only) |
| `brief` | `on`, `off` | arriving shows rooms without their description (`look` shows all) |

*(1.0.0)* `combat` also takes `minimal` (the compact form) and `technical`. New:

| Preference | Values | |
|---|---|---|
| `hud` | `off`, `compact`, `full` | a status line above the prompt ([HUD](#hud)) |
| `map` | `off`, `on` | a small map under the room when you look or arrive |
| `room` | `classic`, `sections` | rooms as classic lines, or [grouped by kind](#screens) |
| `bars` | `theme`, `blocks`, `shades`, `dots`, `ascii`, `brackets` | progress bars (theme: the theme's) |
| `slots` | `filled`, `all` | equipment: filled slots, or every slot |
| `notices` | `theme`, `symbols`, `words`, `brackets` | how success, warnings and errors are marked |

They are stored in the character's settings (`settings.prefs`, only the ones that differ from the defaults), saved and restored with the character, and survive hot reboots. `theme <name>` and `prompt <preset>` are shortcuts. A player who hasn't chosen a detail level or a prompt gets their theme's (`density`, `prompt`), else the server's.

## The display command

*(1.0.0)* `display` shows every display choice with what it is now, the choices, and a sample. It changes them in plain words, writing the same stored preferences `prefs`, `theme`, `prompt` and `color` use:

| | |
|---|---|
| `display` | everything, with a sample |
| `display themes` / `display theme <name>` | the themes; use one |
| `display mode compact\|standard\|detailed` | how much commands show |
| `display color auto\|off\|16\|256\|truecolor` | colour depth (the `color` setting) |
| `display unicode on\|off\|auto` | Unicode or ASCII lines, bars and symbols |
| `display width <n>\|auto` | columns |
| `display hud off\|compact\|full`, `display map on\|off` | the HUD and the minimap |
| `display gap on\|off` | a blank line between a command's output and the prompt (on unless the player or the server, `presentation.gap`, turns it off); none after Enter alone, when nothing was output; the prompt's own text is unchanged |
| `display bars`, `slots`, `notices`, `room`, `combat`, `prompt`, `screenreader`, `page` | the other preferences |
| `display reset` | the game's defaults (every preference, and colour back to auto) |

## HUD

*(1.0.0)* `hud` shows your status at a glance. Only the rows that apply right now appear:
- where you are and your resources (as bars, in the game's own resources);
- combat and your target, as far as combat lets you perceive them;
- states;
- your mount or vehicle, on its own resources (never yours);
- companions by their own condition;
- your party;
- equipment ranks, active sets and load.

With `display hud compact` (or `full`), the HUD's one line (name, place, resources, fight, mount) comes above your prompt. A custom prompt can place it itself with `%{hud}`. The line is never wider than the screen. Everything comes from the prompt's tokens, so the HUD sees exactly what the prompt sees, and needs no graphical client.

## Prompts

`prompt` shows yours with a preview; `prompt <preset>` picks one; `prompt custom <template>` builds your own; `prompt tokens` lists the tokens.

| Preset | |
|---|---|
| `classic` | the prompt before 1.0 (`rpg.prompt`: numbers or bars of `rpg.prompt_resources`); the default |
| `minimal` | resources |
| `standard` | resources, combat and your target, your mount or vehicle |
| `detailed` | all of that, your weapon, states, companions and the time and weather |
| `off` | `> ` |

*(1.0.0)* A prompt wider than the player's screen wraps between its parts, never inside a value such as `100/100`. The rest goes on the next lines, indented by two, and the prompt still ends in its space for typing. That space counts when fitting, so no line passes the width. A label stays with the number after it (`HP 100/100`, `cub 50%`). A prompt that fits is sent exactly as before. The HUD line above it is shortened to fit, as it always was.

Tokens: `%{resources}`, `%{res:ID}`, `%{max:ID}`, `%{pct:ID}`, `%{bar:ID}` (by resource id or abbreviation), `%{combat}`, `%{target}`, `%{move}`, `%{weapon}`, `%{effects}`, `%{companion}`, `%{mount}`, `%{env}`, `%{room}`, `%{exits}`, `%{territory}` (the territory you are in, [TERRITORY.md](TERRITORY.md#commands)). *(1.0.0)* `%{name}`, `%{hud}` (the HUD's line), `%{sep}` (the theme's separator) and `%{n}` (a new line: prompts of several lines). A section `%{?token}...%{/}` shows only when its token has something to show. Colour with tags or roles: `{@warn}`.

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
| `minimal` (also `compact`) | `> the bandit -12!`, `< the bandit hit`, `Aria > the bandit: hit` |
| `standard` | the sentence and, for those involved, the amount and `critical!` |
| `detailed` | as standard, plus your chance to hit or defend and the damage before armour |
| `technical` *(1.0.0)* | as detailed, plus what your own side may know (below) |

The technical note is read from the resolved outcome: its components, one record per damage type with what it was before (`raw`) and after (`final`) mitigation.

- **Both sides:** the body part, and the damage dealt by type (`blunt 2.3 + fire 0`).
- **The attacker:** their critical chance, and how much was prevented in all (`prevented 7.4`), but not by what.
- **The defender:** what prevented it, source by source: `prevented 6.6: immunity 6, durability 0.6`. Sources are armour, resistance, durability, shield and immunity, plus `vulnerable +2` where a weakness added damage.
  - Mitigation records what each stage took in each component (`"by"`), for this view only; the calculation is unchanged.
  - Where the minimum that always gets through gave some back, the stages are scaled down to what was actually prevented.
  - What a pack's mitigation formula took beyond the stages is shown as `other`.
- **Onlookers:** no note in any mode.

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

## Combat presentation

*(1.0.14)* On Telnet, output nobody typed for (a fight, a tell) shares one prompt: it follows once the run has been quiet for `server.prompt_quiet` seconds (0.8), and at least every `server.prompt_hold` (3) while it goes on, with no blank line inside the run; the reply to a command is prompted at once, as before (`prompt_quiet: 0`: a prompt after every line). The warning before each plain attack is now a filter, off by default.

*(1.0.12)* How fights read: display modes, narration, ability headers, a damage breakdown, filters and condensed party lines, boss announcements and telegraphs, effects, cooldowns, encounter summaries and a combat HUD, in any client. It is built on the combat messages above (who may learn what is unchanged) and lives in `combat/feed.rb`, `combat/summary.rb`, `presentation/combat_text.rb` and `presentation/narration.rb`.

**Nothing here changes a fight.** The feed reads an outcome after the combat system has resolved it and never draws on its random numbers. `test/unit/test_combat_feed.rb` runs the same seeded fight twice (six players, companions, a healer and Grimjaw for a minute): once with every reader compact and every filter hiding, once in every mode with every option. Every strike, resource, cooldown, state, target, AI action and reward must come out the same. A deliberate change that made narration draw one combat random number made that test fail.

### Modes

`combat compact|standard|cinematic|detailed` (or `prefs combat ...`; `technical` and `minimal` are kept):

| Mode | What it says |
|---|---|
| `compact` | one line per event: `> Grimjaw -27`, `< Grimjaw -31`, `Kael > Grimjaw: hit` |
| `standard` | a narrated sentence and, for those involved, its result on a line of its own: `  ↳ 27 slashing damage [CRITICAL]` |
| `cinematic` | standard, with fuller narration (the attacker's transformation, size, the surroundings), the activation line under others' ability headers, the boss banner again at each phase, framed victories |
| `detailed` | standard, with your chances and a breakdown of each number you are entitled to |

Other players' techniques are headed in every mode (`◆ Vex — CRESCENT STRIKE`; compact `◆ Vex: Crescent Strike`), and their blows are told one by one, never folded into a condensed party line. Filters for allies' attacks cover basic attacks only.

### Layout and spacing (1.0.12)

How the feed is laid out is separate from how much it says.

**Blocks.** An action with a heading forms one block:

```
◆ Ren — CONTROLLED BURST
  Ren's Controlled Burst pierces Grimjaw's legs.
    ↳ 28 piercing damage
  Ren's Controlled Burst goes wide of Grimjaw.

◇ GRIMJAW — QUAKE
  Grimjaw's Quake clips your arms.
    ↳ 8 blunt damage
  Grimjaw's Quake smashes a bulwark hound's head.
    ↳ 18 blunt damage
  ✷ Also caught: Vex, Darius and 13 more; Oda avoids it.
```

- **What a block holds.** The heading comes first: an ability, or an area attack when it lands. Under it, indented, come its narration and damage, what it applied, and each hit of a multi-hit attack.
- **Lines from the same moment.** A notice to you ("You stagger!") stays inside the block. Another action's line is told as it is, and the block carries on.
- **Ordinary blows stay single lines.**

**Spacing** (`combat spacing auto|tight|normal|roomy`, the preference `combat_spacing`):

| Spacing | Blank lines |
|---|---|
| `tight` | none |
| `normal` | one before each block and each major event (a telegraph, a phase, the boss banner, victory) |
| `roomy` | the same, plus one after each |
| `auto` (default) | compact → tight, standard and detailed → normal, cinematic → roomy |

- **Never doubled.** There is never more than one blank line in a row, and never one between ordinary blows.
- **No indents or blank lines** for compact readers and screen readers.

**What stands out:**

| Event | Mark |
|---|---|
| Your abilities | `◆ TECHNIQUE — …` |
| A party member's ability | `◆ Vex — …` |
| Your companion's | `◦` in every mode, and its technique headed `◦ BULWARK HOUND — GUARD BITE` to you alone |
| Enemy abilities | `◇` |
| Critical blows | `✦`, plus `[CRITICAL]` |
| Healing | `✚` |
| Status | `●` and `○` |
| Telegraphs | `⚠` |
| Phase changes | framed by a light rule: `── ⚠ PHASE II — ENRAGED ──────` |
| Defeats | `†` |
| Victory | `★` |
| Area summaries | `✷` |

Each event has its colour role too, but colour is never the only sign. ASCII readers get ASCII marks.

**Area attacks.** In compact, standard and cinematic, what you see of an area attack that reaches three or more is gathered into one line. What stays told on its own:

- your own blow;
- your companion's;
- any blow that kills.

The detailed modes show every hit. Others' companions are condensed with the party's blows: they're on their owner's side, with numbers. Condensed lines name the six who did most and add up the rest ("+7 more: 37").

**Narrow screens.** An indented line is wrapped at the player's width (`prefs width`) and keeps its indent: a result line wraps under its words, not under the arrow. An unindented line is left for the client to wrap.

**News during a fight.** Achievements, titles, their rewards and skill progress ("You have learned...", "You can now use...") earned while a character fights are held back. They come in order after the fight's summary, under `── While you fought ──`. Nothing is lost: notices still waiting after 300 seconds are given anyway.

**The web client.**

- **Lines.** Each line is a block, and a line's leading spaces become a hanging indent, so wrapped text stays under itself.
- **Text.** Line height defaults to 1.5, the log has padding, and the colours are softened for a dark background, with secondary grey at 4.5:1 contrast or better.
- **Your settings.** Text size and line spacing are set from the header and kept in that browser.
- **HUD and scrolling.** The combat HUD sits above the log, so it stays in view while you scroll. Nothing flashes.

A pack or the server sets the default for players who haven't chosen (`combat_presentation defaults: { combat: "cinematic" }`, or `presentation.combat` in the configuration).

#
**Measured per reader.** A combat line is wrapped after its names are resolved for that reader, in terminal columns, at the window's width as the client reports it now (a resized Telnet window applies at once). Condensed lines count each reader's own allies.

## Narration

`Presentation::Narration` writes the sentence from the facts of the outcome: the attack's name, its main damage type and how hard it landed against the defender's health (six tiers, a critical one tier higher), the body part, the defence that stopped it, and in the cinematic mode the attacker's transformation, relative size and the surroundings (a storm, darkness). It never says more than the outcome holds: a parry is never told as a dodge, a graze never as a wound. Variety comes from going round each attacker's choices; it never uses chance.

Verbs follow the damage type: a slashing blow nicks, cuts, slashes, carves into or cleaves through; a blunt one taps, strikes, batters, smashes or crushes; fire singes, burns, sears or engulfs. Types without verbs of their own keep the old words (grazes, hits, wounds, badly wounds, devastates). Ordinary weapon attacks may be told with the attacker as subject ("Kael slashes Grimjaw across the flank"). Abilities are told by their name ("Your Crescent Strike splits Grimjaw's flank open"), by their own verb (`messages: { verb: }`), by what a pack calls them (`presentation: { noun: }`), or by what they loose ("Mage's lance of frost").

A builder's message templates (`combat.hit.you` and the rest, [below](#message-templates)) still win over narration when they are set. So do, in order of precedence:

1. an action's own lines: `messages: { hit:, crit:, miss:, avoid:, activate:, prepare: }`;
   a line may carry a severity range so that it is told only for blows that hard: `hit: [{ text: "%{attackers} Crescent Strike skims %{location}.", max_severity: 1 }, { text: "%{attacker} carve%{s} a devastating arc through %{location}.", min_severity: 5 }]`. Severity is the blow's share of the defender's maximum health, counted against at most 200 health (`combat_presentation severity_health: 200`; so a 56-point cut into a boss reads as a wound, not a scratch), 0 (a scratch) to 5 (devastating), as the damage verbs climb; when no line fits, the built-in narration is used. Out-of-range values are refused when the pack loads;
2. templates for an action, a weapon (an item prototype or a weapon class), an attacking or attacked creature, or a damage type, as packs (`combat_narration`) or Studio records (`combat_narration`) define them; the most specific one applies.

```ruby
combat_narration :grimjaw_bite, when: { creature: "example:grimjaw", action: "bite", contact: :hit },
                 text: ["%{attackers} glass teeth rake %{location}!"]
```

Conditions: `action`, `weapon`, `creature`, `target`, `damage`, `contact` (`hit crit glancing partial dodged parried blocked missed activate`), `min_severity` (0-5). Each may list several values. Tokens: `%{attacker}` `%{attackers}` `%{target}` `%{targets}` `%{defender}` `%{location}` `%{part}` `%{at}` `%{weapon}` `%{item}` `%{ability}` `%{verb}` `%{verb3}` `%{damage}` `%{shield}` `%{form}` `%{env}` `%{own}` (the attacker's possessive: "your", or "his", "her", "their" from the look; "its" for a creature, so a line names the user once: "Ren tucks the stock to %{own} shoulder"). Agreement with "you": `%{s}` `%{es}` `%{ies}` `%{is}` `%{has}` follow the attacker's verbs, and `%{ds}` `%{des}` `%{dies}` `%{dis}` follow the defender's. So `%{attacker} slash%{es} %{target}` reads "You slash Bo" to Aria and "Aria slashes Bo" to everyone else. Unknown tokens, conditions and links are refused when the pack loads or the record is saved.

**Build-ups (1.0.12).** Every technique shows a build-up line under its heading, in every mode but compact, and to everyone who sees the heading (party, allies, onlookers), not only in cinematic:

```
◆ Oda — HUNDRED-HAND RUSH
  Oda's hands tense and begin to blur, gathering for something big.
```

The line is the action's own `activate:` message, else a builder's `activate` template, else one chosen for what the action is (a flurry for several hits, an area build-up, an unarmed, heavy or ranged attack, a defence, a utility). Give each technique its own line: the fallback is there so nothing is ever announced by its name alone.


### Abilities

An ability is an action a technique uses, one with a cooldown, a special action, or one whose `presentation: { kind: }` says so. It gets a header as it is used:

```
◆ TECHNIQUE — CRESCENT STRIKE
You unleash a sweeping arc against Grimjaw.
You carve a devastating arc through Grimjaw's flank.
  ↳ 84 slashing damage [CRITICAL]
  4 stamina · cooldown 5s          (detailed)
```

- **Header word.** `presentation: { kind: technique|spell|tech|ultimate|ability|defense }`, else a pack's word for its category (`labels: { categories: { heavy_attack: "technique" } }`), else what it is.
- **Header audience.** The user always gets the header. Foes get `◇ GRIMJAW — SAND BLAST`, unless the attack was already telegraphed. Allies and onlookers get it in the cinematic mode.
- **Healing and effects.** A technique's healing is told with the amount actually restored ("Your Font of Life restores 42 health to Kael"). Effects it gives are told with their duration ("Fortified (12s)"), and one that took no hold is told as such.
- **Interruptions.** Told to both sides ("You interrupt Grimjaw's crushing blow!").
- **Recognised in compact.** It keeps its name.

### Damage breakdown

The detailed modes add a breakdown under the result line. It only ever shows your own side's numbers. The combat system records them as it resolves the blow; they are never recomputed and never decide anything.

- **To the attacker:** the base damage and the weapon, the statistic bonus and its statistics, the critical multiplier, any other multiplier (a pack's formula, the environment), and how much was prevented in all.
  - `base 9 (a steel sword) · +60% strength · ×1.5 critical · = 22 · prevented 4 → 18`
- **To the defender:** what came in and what prevented it, source by source.
  - `22 incoming · armour -3 · durability -1 → 18`

An opponent's statistics and protections are never shown.

### Filters

`combat filter <what> <how>` (each is a preference, `combat_<what>`):

| Filter | Choices | |
|---|---|---|
| `allies` | `auto`, `show`, `condense`, `hide` | your party's and allies' basic attacks (`auto`: condensed while four or more allies fight with you) |
| `companions` | `show`, `condense`, `hide` | companions' basic attacks |
| `misses` | `show`, `hide` | attacks that miss |
| `environment` | `show`, `hide` | damage from the surroundings (lines a pack marks so) |
| `ticks` | `show`, `hide` | damage over time (bleeding) |
| `regen` | `show`, `hide` | resources recovering during a fight (a resource's rising thresholds) |
| `healing` | `show`, `hide` | healing others give you |
| `cooldowns` | `show`, `hide` | "Crescent Strike is ready." |
| `warnings` (1.0.14) | `show`, `hide` (default) | "A rock raptor swings at you!" before each plain attack. A foe's own warnings (a heavy blow's wind-up, a telegraph) always show |

Filters only ever hold back routine lines. Critical hits, abilities, telegraphs, phases, victories, defeats, interruptions, blows that land on you and changes to your own states are always told. Your resources stay in the prompt and the HUD whatever you filter.

### Party combat

Lines are told differently by who acts:

- your own blows in `you_hit`;
- your party's and allies' in `ally`;
- your companions' in `companion`;
- enemies' in `hostile` or `enemy_ability`;
- machines (mechs, tanks) in `vehicle`, marked `▣`.

The maker's party sees the numbers of their own side's blows; nobody else learns a number for a blow they weren't part of. With four or more allies fighting (or `combat filter allies condense`), allies' and companions' basic attacks are gathered for three seconds into one line, whose total adds up to what the log says they dealt:

```
≡ Party damage: 186
  Kael: 84 | Vex: 42 | Darius: 60
```

Strangers see a count of hits instead. Critical hits and abilities are never condensed.

### Bosses

A pack says which creatures are elites, bosses and world bosses: `combat_rank { |entity, api| ... }`, or `rank:` in a prototype's combat data. A fight with one is announced once to each player who joins it, with the pack's line (`bosses: { "<prototype>" => { announce:, victory: } }`):

```
The dunes heave. Something vast is moving beneath the sand.
━━━━ WORLD BOSS: GRIMJAW ━━━━━━━━━━━━━━━━━━━━━━
Health    [████████░░░░░░░░░░░░] 40%
Phase     II — Enraged
Target    Kael
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
```

- **Health.** A ranked foe's health is shown as a percentage. Every other foe is still a condition word.
- **Phase and notes.** These come from the pack's `combat_boss_status { |entity, api| { phase:, label:, notes: } }`, which reports what the encounter actually does.
- **Target.** Shown when the reader can see who it is.
- **Telegraphs.** An attack being wound up is telegraphed from the action itself: the time its preparation actually takes, whether it covers the area or is aimed at you, and whether a staggering hit can still interrupt it. A ranked foe's attack, an area attack or an ability stands out (`⚠ GRIMJAW — QUAKE`); an ordinary one stays one line ("The bandit readies a heavy attack. (at you)").
- **Phases.** A pack calls `combat.present_phase(boss, say:, phase:, label:, summons:)` as a phase begins, and the feed tells it with any reinforcements.
- **Victory.** A ranked foe's defeat is a victory line, framed in the cinematic mode. It is told in the room and to everyone who struck it, wherever they are by then (a fighter knocked out and carried off still hears it).

### Effects, cooldowns and endings

`affects` (or `effects active`, or `combat effects`) lists what is on you, with time left and stacks:

```
── ACTIVE EFFECTS ──────────
  Rampart Stance  12s
  Deep cut        until treated (2 stacks)
```

The list covers combat states, timed effects of techniques and items (by name: Sources), and injuries grouped by kind with their bleeding. `effects` alone shows it before your equipment's effects when something is on you. When timed effects end together they are told as one line ("Effects ended: Fortified, Haste."). `cooldowns` lists your abilities' cooldowns. An ability with a cooldown of five seconds or more says so when it is ready again.

### Summary

When a fight ends, a summary (`combat summary on|boss|off`; `boss`, the default, after elites and bosses only; `combat summary` shows the last one):

```
── COMBAT COMPLETE ─────────
  Duration:         2m 34s
  Damage dealt:     4,281
  Damage received:  517
  Damage absorbed:  240
  Healing received: 380
  Critical strikes: 12
  Defeated:         Grimjaw
  Skill progress:   Weapon Mastery +5.3, Evasion +3.3
  Rewards:          120 coins; 7 items on Grimjaw
  Party (Grimjaw):   Kael 31% (1,204 dmg) · Sela 22% (380 support) · ...
```

- **Sources.** The numbers come from the same outcomes the combat log records. The party's contributions are the reward system's own figures, shown only to its members.
- **Rewards.** Summaries never change who gets what.
- **Classless games.** A game without experience points shows the skills that improved.

### Combat HUD

- **Web client.** `Char.Combat` carries, as data:
  - `boss` (name, rank, label, health %, phase, phase label, target, notes) for a ranked foe;
  - `target.health` for a ranked foe only;
  - `effects` (name, kind, seconds left, stacks);
  - `cooldown_names` (the names of the actions in `cooldowns`).

  The web client draws a boss bar, effect and cooldown chips that count down, and its party's vitals and companions' health from `Party.Members` and `Companion.Status`. It never reads narration for numbers. It also has text size and line spacing buttons, kept in the browser.
- **Telnet.** `combat hud on` puts a combat line above the prompt while you fight (`⚔ Grimjaw ████░░░░░░ 40% II — Enraged | Bleeding 6s x2 | Crescent Strike 4s`). `combat hud` prints the whole HUD: the boss banner, your resources, target, effects, cooldowns, companions, vehicle and party.

### Accessibility

- **Never colour alone.** Every line says in words what its colour means ([CRITICAL], [BLOCKED], [GLANCING], [OPENING], "Incoming: you!", "dodges", "misses").
- **Readable colours.** The default themes use the readable base colours for combat, not the bright ones. `colorblind` uses the Okabe-Ito palette (blue and orange, never red against green). `monochrome` and `high_contrast` mark the same lines with weight and underline.
- **ASCII.** ASCII readers get ASCII marks and punctuation (`->`, `|`, `<>`, `!!`).
- **Screen readers.** They get no marks and no bars, only words and percentages.
- **Narrow screens.** Banners and the combat line fit the screen.
- **Spacing and order.** Lines keep their order, prompts are not repeated, and condensed lines come at most every three seconds.

### Vehicles, mechs and companions

- **Machines.** A machine's crew is told damage to its systems as one block: `▣ SYSTEM DAMAGE — WAR MECH`, what the damage policy says happened, "Shields have failed!" when a shield system goes, the systems taken offline, and "Back online: ..." when they return. Its wreck is a defeat line. Hurt through the hull is told in the incoming colour.
- **Companions.** Companions and living mounts are told to their owner by name, in the companion colour.
- **Separate statistics.** A vehicle's statistics stay its own: the HUD shows its condition, never the rider's resources as its own.

### Commands

| | |
|---|---|
| `combat settings` | every combat display setting, what it is, the choices |
| `combat compact\|standard\|cinematic\|detailed` | the mode |
| `combat filter [<what> <show\|hide\|condense\|auto>]` | filters |
| `combat summary [on\|boss\|off]` | the last summary, or when to show them |
| `combat hud [on\|off]` | the HUD, or the combat line above the prompt |
| `combat effects`, `affects`, `effects active` | what is on you |
| `combat cooldowns`, `cooldowns` | your cooldowns |
| `target` | alone: your target, or the boss banner |

### Packs and builders

```ruby
combat_presentation labels: { spell: "AETHER ART", boss: "REGIONAL BOSS", categories: { heavy_attack: "technique" } },
                    terms: { party_damage: "Crew damage", victory: "TRIUMPH" },
                    defaults: { combat: "cinematic", combat_summary: "on" },
                    bosses: { "zone:dragon" => { announce: "The sky darkens.", victory: "The dragon falls." } },
                    effects: { bleeding: "Losing blood until treated" }
combat_rank { |entity, api| entity.props&.[]("rank") }
combat_boss_status { |entity, api| { phase: 2, label: "Enraged" } }
combat_narration :id, when: { ... }, text: [...]
combat_action :crescent_strike, ..., presentation: { kind: :technique },
              messages: { activate: "%{attacker} unleash%{es} a sweeping arc against %{target}." }
combat_state :aether_form, ..., transform: true, presentation: { phrase: "Wreathed in aether", announce: "..." }
presentation_theme :ember, roles: { telegraph: "{bold}{#f2a65a}", boss: "{bold}{#d9534f}" }
```

- **Studio records.** The same are `combat_narration` and `combat_presentation` records in the Studio's Presentation tab. They are checked when saved, and the Studio's record wins over a pack's.
- **Studio preview.** The "combat" sample screen previews the feed in a theme, width, character set and screen-reader mode.
- **Genre.** Nothing in the engine names a genre: the words of every header and summary are terms a pack can change, so the same feed tells fantasy, science fiction, martial arts or mechs.

### Combat roles

`dmg_out` (your numbers), `dmg_in` (numbers against you), `ally`, `miss`, `dodge`, `parry`, `block`, `absorb`, `environment`, `ability`, `enemy_ability`, `telegraph`, `transform`, `interrupt`, `reward`, `boss`, `vehicle`, besides those of 1.0.0 (`you_hit`, `hit_you`, `others`, `companion`, `critical`, `avoid`, `status`, `heal`, `defeat`). Every built-in theme defines them.

## Screens

*(1.0.0)* The game's screens are built on the formatter. None of them computes anything new: values, ranks, totals and visibility come from their systems as before.

- **`stats`**: one aligned table: abbreviation, statistic, value, rank (in its tier's colour), natural value, and the modifiers' total as one signed number, under the game's own categories. Progression is a column when any statistic has some. Where each modifier comes from is still shown by `stats <statistic>`.
- **`equipment`**: slot by slot. Names are in their rarity's tier colour, with enhancement levels (`+3`), sockets filled (`[1/2]`), condition when not pristine, appearance effects and why an item isn't working. Then active sets with how many bonuses are on, equipment ranks and the load (with a bar).
  - `detailed` adds quality, rarity and condition columns; `compact` shows names and levels only.
  - Empty slots: `equipment all`, or always with `display slots all`.
  - Slots are the game's own.
- **`inspect`**: a card (see Cards below).
  - At the top: rarity and quality (`EPIC · PERFECT QUALITY`), the name in its tier's colour, the weapon rank and score, and material and kind (`Steel · One-handed sword`).
  - Then only the parts that apply: condition, weight, slots and requirements; Attack profiles side by side (damage, type, interval, reach, range, penetration, parry; a column per profile); Defence; Bonuses; Effects; Upgrades (enhancements as `Sharpen III` with the capacity used, each gem with what it gives, `◆ Ruby  +2.5 STR`, empty sockets, components); armour ranks; the set with how many pieces you wear; Notes (binding, trading, who made it).
  - **Bonuses** adds up modifiers only where that is honest: the same statistic, the same operation and the same condition. A total from several sources says so, with every source on the line below: `+10 Strength  total bonus` / `Sharpen x3 +5, a ruby x2 +5`. Multipliers, overrides and conditional modifiers stay on their own rows.
  - A gem's share is its own modifiers divided among identical gems; nothing new is computed.
- **`sets`**: completion as a bar, worn pieces ✔ and missing ones `·`, every bonus marked on or `(inactive)`, abilities unlocked, the next bonus.
- **`companions`**: a card for each (up to six): name and level, kind and mode, bond as a bar and where it is. With more, in `compact` mode or for screen readers: one table as before.
- **`companion status`**: a card: name and level, kind and mode; what it is doing; Progress (level and xp, bond and obedience as bars); Condition (its own resources and needs, never its owner's); Abilities; Equipment; Ranks. Only what applies.
- **Rooms**: `classic` (the lines as before), or `sections`:
  - The title with its area, the description, sky and annotations.
  - Then Players, Others, Companions (yours marked), Mounts and vehicles, Objects and Features (fixtures), and the exits in the exit colour. Groups with nothing in them don't appear.
  - Both layouts come from one list of what the viewer perceives: darkness, concealment, invisibility, disguises and names are decided before layout, so sections can never show, count or give away anyone classic wouldn't.
  - *(1.0.0 hardening)* Grouping and colour use only what the viewer can tell. Someone seen vaguely (dim light, from inside a vehicle) or in a disguise not seen through is one of the Others, never Players or Companions. They are not in the players' colour and are not marked link-dead. Classic colours such figures alike too (before, NPCs were yellow and players white even as "a figure").
  - Hostile colour means fighting you, never a creature's hidden `aggressive` nature.
  - A builder sets a room's or an area's `room_style` prop; a player's own `display room` choice wins over it; the server default is `presentation.room`.
- **Minimap** (`display map on`): a radius-2 map under the room, with the same exploration and visibility rules as `map` (unexplored neighbours as `?`, hidden exits not drawn).
  - In Unicode, links are drawn with `─ │ ╱ ╲`; rooms with a way up or down show `▲ ▼ ↕`; rooms flagged `landmark` show `◆` (`*` in ASCII).
  - One-way and closed exits are drawn faint, in both `map` and the minimap.
  - *(1.0.0 hardening)* Only exits the viewer can see count: hidden exits never, secret ones once found, expired ones not at all. That holds for the `▲ ▼ ↕` symbols (and their colour, in ASCII too), for whether a link is drawn two-way, and for the legend's "way up", "way down" and "exits up/down here". Builders see every exit.
  - The world stays room-based: coordinates only help draw.

### Cards

*(1.0.0)* `Format#card(head, blocks, max: 64)` frames one thing. `head` is its top lines; each block is `[title or nil, rows]`. A row is a line of text, `[left, right]` (the right side aligned right) or `[:table, rows, headers]`. Blocks with no rows are left out.

- The frame follows the theme's border (single, double, heavy, ASCII), with a rule between parts. With border `none` there is no frame, only blank lines between parts.
- A card is at most `max` columns wide and never wider than the screen. Long text wraps inside the frame. When a `[left, right]` row doesn't fit, the right side goes on its own line.
- A table too wide for the card turns into one line per column: `Slash: damage 5–11, reach 1`.
- Screen readers get no frame or alignment: `Condition: Pristine — 300/300`, `Damage: Slash 5–11, Thrust 3–10`, and each part titled.
- Packs reach it through `api.format(player).card(...)`.

## What a line is about

*(1.3.0)* The server knows what each line of text is about, and tells clients that can sort lines. **The text itself never changes**: everyone reads the same lines in the same order, and a Telnet client sees nothing of this.

| Category | |
|---|---|
| `combat` | fights |
| `dialogue` | what characters of the game say |
| `environment` | weather, places and what happens in them |
| `survival` | hunger, thirst, heat and what they do to you |
| `quest` | quests, achievements and progress |
| `loot` | what you find, win and gather |
| `companion` | companions and pets |
| `vehicle` | mounts and vehicles |
| `economy` | trade, money and businesses |
| `faction` | factions, territories and wars |
| `communication` | what people say, with its channel |
| `system` | the server itself |

A line nobody labelled is a line like any other. Who gets the labels:

- the [web client](WEB_CLIENT.md), which shows them as tabs and can take some out of the running text;
- a GMCP client that declares `Yami.Line 1` ([Protocols](PROTOCOLS.md#what-a-line-is-about));
- a WebSocket client without GMCP, and Telnet: nobody is told, nothing is lost.

Packs label their own:

```ruby
api.about("survival") { api.tell(c, "Your mouth is dry.") }
```

Triggers have `about` on an action. Answers to a command are marked as answers, so that a client shows them where they were asked for. `combat`, `environment`, `survival` and `system` are never taken out of the running text: one may have to act on them.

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
| `presentation_theme id, roles:, base:, description:, style:, default:` | a theme; `default: true` (1.0.36): what players who chose none see |
| `message_template id, text` | a message's wording |

The last pack loaded wins; the Studio's records win over packs. `--check-content` checks all of them.

## The Studio

The **Presentation** tab ([STUDIO.md](STUDIO.md)):

| View | |
|---|---|
| Help files | every entry your role may read, with its category, kind, source and permission; preview any `help ...` query; edit or override (a `help_topic` record) |
| Help categories | titles and order; preview a category page |
| Themes | edit roles and *(1.0.0)* layout (header, borders, bars, spacing, notices, density, prompt, separator, colour) and see any sample screen change as you type; save as a record |
| Messages | every template with its source; try changes with sample values; override |
| Combat *(1.0.12)* | the combat feed in every mode (a sample fight, in the chosen theme, width, characters and screen-reader mode), the narration templates in force with their source, the merged settings (`combat_presentation`), the filters; new template and settings records |
| Prompt designer | presets, your template, sample values, the token list |
| Output preview | the game's screens with made-up values (*1.0.0*: character sheet, equipment, item inspection, room in both layouts, combat in every verbosity, HUD), any read-only screen (`help ...`, `commands`), any text, or every role |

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

`test/unit/test_presentation.rb` (formatting, themes, preferences, prompts, messages, help, HTML), `test/unit/test_presentation_overhaul.rb` (1.0.0: display widths, components, named themes and layout, the display command, the HUD, prompts of several lines, combat verbosity, the redesigned screens, visibility in room sections, the minimap, the script API's formatter, sample screens, speed), `test/unit/test_presentation_hardening.rb` (1.0.0 hardening: tables that recursed, stacked tables, wrapping and truncation bounds, components at narrow widths; dim light, disguises, hostility, hidden and secret exits in rooms and the minimap; the technical note from real resolved outcomes, vulnerability and the floor), the overhaul test's `test_gameplay_screens_fit_every_width` (14 screens, five themes, three modes, 40 to 120 columns), `test/integration/test_presentation_clients.rb` (Telnet with and without NAWS, UTF-8 and screen readers; WebSocket; GMCP unchanged; persistence across logins and hot reboot; pack and Studio overrides; permissions; combat modes as seen by each reader), `test/integration/test_presentation_studio.rb` (the Presentation tab in the real front end under Node; admins' records through drafts and publishing), `test_permission_audit.rb` and `test_hostile_input.rb` (the new Studio routes).

## Limitations

- Themes colour roles, not individual commands; a command that does not use the formatter keeps its own colours (some older detail screens colour a few words directly; they follow `color` and the client's depth, not the theme). In 1.0.0 the main character screens (stats, equipment, inspect, sets, companions, the HUD and rooms in sections) moved onto the formatter. Others (shops, quests, crafting, parties, notes, territories, properties, extraction) were already on it, or use the shared table and heading.
- Repetitive combat lines are not merged; `minimal` keeps each exchange to one short line instead.
- `detail` changes help and the formatted screens; other commands' wording is the same in every mode.
- Combat message modes cover exchanges (hits, avoids, misses, cover); status, healing and defeat lines are worded by their systems.
- Previews in the Studio use sample values, not a live character.
