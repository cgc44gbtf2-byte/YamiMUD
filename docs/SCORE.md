# The score sheet (1.0.19, Ashen Dominion's refined in 1.0.21)

`score` puts a character on one sheet: who and where they are, their
vitals, statistics, combat, progression, equipment and companions, and
whatever the game adds. A game may also take sections away: Ashen
Dominion's sheet is the character alone ([below](#ashen-dominion)). Every value comes from the system that keeps it, the same
calls `stats`, `resources`, `equipment`, `wallet` and the rest make. The
sheet calculates nothing of its own and changes nothing by being looked at.
Every individual command stays as it was.

## Contents

- [For players](#for-players)
- [Sections](#sections)
- [Ashen Dominion](#ashen-dominion)
- [For content packs](#for-content-packs)
- [How it is built](#how-it-is-built)

## For players

| command | |
|---|---|
| `score` | your overview: the sections you chose, in your order (also `sheet`) |
| `score full` | every section that applies to you |
| `score compact`, `score detailed` | the overview in that mode, this once |
| `score <section>` | one section in full: `score stats`, `score survival`, `score progression` (the start of a name is enough when only one section starts so; otherwise those that do are named; a section the game took off the sheet names the command that has it) |
| `score customize` | the sections in order, shown or hidden, and your mode |
| `score customize hide <section>`, `show <section>` | choose what `score` shows |
| `score customize move <section> <place>` | reorder: `score customize move stats 1` (a place from 1 to the number of sections) |
| `score customize compact`, `standard`, `detailed` | how much `score` shows |
| `score reset` | back to the defaults |

Your choices are kept with your character, through restarts, reconnections
and copyovers. Choices that name a section the game no longer has are
passed over (never an error), and dropped the next time you change your
choices; looking never rewrites them. A section added since you chose an
order goes where the game puts it. Section headings are links (in clients that show MXP links)
to that section in full; a section in full ends with a link to the command
that has the rest (`More: stats`).

The sheet follows your width, theme, character set and screen-reader
setting: a screen reader hears `label: value` lines without frames or bars.
Only your own sheet can be shown.

## Sections

| section | shown by default | what it reads |
|---|---|---|
| `identity` | yes | location (and whose territory), faction memberships, a transformation, condition (resource thresholds, injuries) |
| `vitals` | yes | each resource: bar, value, maximum, percentage, recovery per minute, reserved, thresholds |
| `stats` | yes | each statistic: effective value, rank, and how far modifiers move it; in full, natural value and every modifier's source |
| `combat` | yes | fighting whom, weapons in hand, active states (buffs and afflictions), injuries, automatic techniques and the rotation in use |
| `progression` | yes | the best skills with rank and progress to the next, techniques known; in full, every skill by category |
| `equipment` | yes | sets and their completion, armor and weapon ranks, condition of what is worn, load and encumbrance |
| `companion` | yes | each companion (level, bond, mode, form, health) and the mount or vehicle you are in |
| `reputation` | no | standing with each faction and its rank, memberships, titles held |
| `economy` | no | purse and bank accounts |
| `property` | no | properties and territories held |

A section is left out when its system is off or there is nothing in it:
no companions, no companion section.

## Ashen Dominion

Ashen Dominion's sheet is about the character alone: their own
capabilities, resources and condition. It has seven sections, all shown
by default, and `score full` has the same seven:

| section | what it shows |
|---|---|
| `identity` (Identity) | name and title at the head; civilization, standing with it (Trusted, Citizen, Honoured, Exalted), other faction memberships, the active transformation (or your own form); the same in full (standing with the other civilizations is `reputation`) |
| `vitals` | health, stamina and energy: bar, maximum, recovery per minute |
| `stats` (Statistics) | the eight statistics: effective value and rank, with the natural value and the modifiers' sum when they differ; in full, every modifier's source |
| `survival` | weather and temperature, hydration and aether exposure with their rates, visibility, hazards, protection, survival penalties |
| `condition` (Character condition) | combat status, injuries, buffs and debuffs (in full, with time left), resource thresholds, encumbrance |
| `progression` | proficiencies and mastery, techniques known, combined and synchronized techniques, passive gifts, Legacy; in full, starting proficiencies |
| `equipment` (Equipment summary) | sets, armor rank, weapon rank, the bound heirloom with its lineage and tier; in full, what the next tier needs (each item and its condition is `equipment`) |

Not on Ashen Dominion's sheet, each with its own command: companions,
mounts and vehicles (`companions`, `vehicle`), parties (`party`), money
(`wallet`, `bank`), property and territory (`property`, `territory`),
reputation beyond your own civilization (`reputation`), the homestead
(`handbook 15`). `score companion` and the like say which command to use.

It is built only with the interfaces above
(content/ashen_dominion/lib/score.rb): `remove_score_section` for
`companion`, `combat`, `reputation`, `economy` and `property`; its own
`identity`, `survival` and `condition`; options for `vitals` (water and
aether left to Survival) and `equipment` (`config: { omit: %w[Condition
Load Weapons], items: false }`: load is Character condition's, each item and its condition `equipment`'s); and
rows added to `progression` and `equipment`.

## For content packs

```ruby
score_section :deeds, title: "Deeds", priority: 15, default: true, command: "deeds" do
  visible  { |char, api, view| char["deeds"] }              # shown only when true
  standard { |char, api, view| [["Dragons", char["deeds"]["dragons"].to_s]] }
  compact  { |char, api, view| ["#{char['deeds']['dragons']} dragons"] }
  detailed { |char, api, view| [["Dragons", "..."], ["Last", "..."]] }
end
```

- **id**: stable and unique; a section a player hides, shows or moves is
  remembered by it. The same id as an engine section replaces it.
- **title**, **priority** (lower first; the engine's run 0-95), **default**
  (`false`: only in `score full` unless a player shows it), **command** (the
  `More:` link of the section in full).
- **views** return rows: `[label, value]` pairs (aligned), strings (a line
  each) or nil (nothing to show). `standard` is required; `compact` and
  `detailed` fall back to it. Values may use colour tags.
- **view** helpers: `view.mode`, `view.detailed?`, `view.compact?`,
  `view.bar(value, max)`, `view.pct(value, max)`, `view.num(v)`,
  `view.link(command, label)`, `view.dim/good/warn/bad(text)`,
  `view.signed(n)`, `view.config` and `view.f` (the formatter).

Adding to a section instead: `score_section :mine, extends: "progression" do
standard { ... } end` appends rows to that section (`extends: "name"`: a
line under the character's name). Options only, no views: `score_section
:vitals, config: { skip: %w[hydration] }` keeps the section and sets its
options (`title:`, `priority:`, `default:` work too). `remove_score_section
:reputation` takes a section away. A section's `config` may name rows to
leave out by label: `score_section :equipment, config: { omit: %w[Load] }`;
the engine's `equipment` also takes `items: false` (no worn list in detail).
Each id is defined once across packs: a pack loaded after another uses its
own ids rather than one the earlier pack defined or removed.

Every view runs guarded: a section that raises is left out and logged,
never the sheet. Views are only run for sections being shown.

## How it is built

`Presentation::Score` (lib/yamimud/presentation/score.rb) holds sections,
customization and layout; the engine's sections are in
`Presentation::Score::Builtin` (score_sections.rb); the command is
`Commands::Builtin::ScoreSheet`. The player's choices are the character
setting `score_sheet` (`hidden`, `shown`, `order`, `mode`). Nothing runs in
the background: the sheet is made when asked for. No GMCP package is added.
