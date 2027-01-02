# Content Pack Development

A content pack is a folder of Ruby DSL (`pack.rb`) and data that adds a world, a game system's definitions, or both. Packs are how games built on YamiMUD differ: the engine assumes no genre, statistics or resources.

Other guides: [Player](PLAYER_GUIDE.md) · [Builder](BUILDER_GUIDE.md) · [Engine](ENGINE_DEVELOPMENT.md) · [Server administration](SERVER_ADMINISTRATION.md) · [Index](../INDEX.md)

- [Start here](#start-here)
- [A game of its own](#a-game-of-its-own)
- [The DSL](#the-dsl)
- [Systems](#systems)
- [Help, themes and messages](#help-themes-and-messages)
- [Checking a pack](#checking-a-pack)
- [Stability](#stability)

## Start here

[CONTENT_PACKS.md](../CONTENT_PACKS.md): the bundled packs, [writing a pack](../CONTENT_PACKS.md#writing-a-pack), multiple universes. The `example` and `worldkit` packs are small working references.

## A game of its own

A game is a pack, a configuration and nothing in the engine. Keep them in a folder beside it, laid out as the engine is, and copy it over a clean engine:

```text
mygame/
  content/mygame/pack.rb          # what the game defines, loaded last
  content/mygame/world/*.json     # its areas
  config/mygame.yml               # its name, packs, start room, data folders and ports
  test/unit/test_mygame*.rb       # its own tests
```

- Start it with `bin/yamimud --config config/mygame.yml`. Give each game its own `storage.data_dir`, `backup_dir`, `fallback_dir`, logs, ports and `deployment` folders, and several run side by side.
- `game.content_packs` lists only the bundled packs it uses, then its own. None of them needs any game.
- Choose the way of fighting in the pack (`combat_policy default_mode: "rounds"`) or leave it to `combat.mode`.
- Names, colours and words are the pack's: `presentation_theme`, `combat_presentation`, `score_section`, `help_topic`, `who_detail`, `server.banner_file`.
- Test it with everything on: `test/bundled_support.rb` boots all the bundled packs with yours after them.

## The DSL

Every DSL method with its parameters: [API Reference › Pack DSL](../reference/API_REFERENCE.md#pack-dsl); hooks receive the [script API](../reference/API_REFERENCE.md#script-api) and subscribe to [events](../reference/API_REFERENCE.md#events). The whole DSL in one runnable file: [examples/dsl_reference.rb](../../examples/dsl_reference.rb). World content: [World Building › DSL](../WORLD_BUILDING.md#11-content-pack-dsl-reference).

## Systems

Each system's DSL is in its document: [RPG](../RPG.md), [Resources](../RESOURCES.md), [Equipment](../EQUIPMENT.md), [Advancement](../ADVANCEMENT.md), [Ascension](../ASCENSION.md), [Skills](../SKILLS.md), [Combat](../COMBAT.md), [Vehicles](../VEHICLES.md), [Economy](../ECONOMY.md), [Appearance](../APPEARANCE.md), [Effects](../EFFECTS.md), [Companions](../COMPANIONS.md), [Autonomy](../AUTONOMY.md).

## Help, themes and messages

```ruby
help_topic :sailing, "Ships go where the wind lets them...", category: :vehicles, summary: "Ships and the wind.",
  syntax: ["sail <direction>"], examples: ["sail north"], related: %w[board vehicle]
help_category :sorcery, title: "Sorcery", order: 35
presentation_theme :parchment, base: :muted, roles: { "heading" => "{#c8a060}{bold}" }
message_template "combat.critical", "{@critical}A telling blow!{x}"
```

[Writing help files](../HELP.md#writing-help-files), [Presentation › Packs](../PRESENTATION.md#packs).

## Checking a pack

`bin/yamimud --check-content` loads packs without starting a server and reports problems ([checking packs](../CONTENT_PACKS.md#checking-packs-before-using-them)).

## Stability

What 1.x keeps working for your packs: [STABILITY.md](../STABILITY.md).
