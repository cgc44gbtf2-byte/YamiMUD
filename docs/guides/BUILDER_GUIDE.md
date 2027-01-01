# Builder Guide

Building a world in a running game: areas, rooms, NPCs, items, quests and the words players read, in the game and in the Studio. To ship a world as files, see [Content Pack Development](CONTENT_PACK_DEVELOPMENT.md).

Other guides: [Player](PLAYER_GUIDE.md) · [Content packs](CONTENT_PACK_DEVELOPMENT.md) · [Engine](ENGINE_DEVELOPMENT.md) · [Server administration](SERVER_ADMINISTRATION.md) · [Index](../INDEX.md)

- [Where to build](#where-to-build)
- [The world](#the-world)
- [Living worlds](#living-worlds)
- [Game systems](#game-systems)
- [Help files, themes and messages](#help-files-themes-and-messages)
- [Drafts, publishing and rollback](#drafts-publishing-and-rollback)
- [Permissions](#permissions)

## Where to build

| | |
|---|---|
| In the game | building commands (`help building`, [COMMANDS.md](../COMMANDS.md#builders)) for quick changes where you stand |
| The Studio | the browser editor: map, objects, NPCs, dialogue, quests, systems' designers, presentation, drafts ([STUDIO.md](../STUDIO.md), [builder workflows](../STUDIO.md#builder-workflows)) |

## The world

Geography and inheritance, rooms and terrain, exits, time and weather, NPC routines, shops, factions and quests, procedural generation and maps: [World Building](../WORLD_BUILDING.md) ([geography](../WORLD_BUILDING.md#2-geography-hierarchy-and-inheritance), [rooms](../WORLD_BUILDING.md#3-rooms-attributes-and-terrain), [exits](../WORLD_BUILDING.md#4-exits-and-movement), [environment](../WORLD_BUILDING.md#5-dynamic-environment), [online creation](../WORLD_BUILDING.md#7-online-creation)).

## Maps

Coordinates, map spaces, layers, markers, ferries, and the Studio's tools to move, paint, copy and check: [Maps and navigation](../MAPPING.md#for-builders). In the game: `help building maps`.

## Water, air and space

Lakes, seas and what lies under them, heights, orbits, stations and moons, and what these places do to people and vessels: [Environments](../ENVIRONMENTS.md), with [a coast built step by step](../ENVIRONMENTS.md#building-a-coast-step-by-step) and [vessels](../ENVIRONMENTS.md#vessels). Areas that were there before the packs stay as they are until staff [switch them on](../ENVIRONMENTS.md#older-areas).

## Living worlds

Autonomous NPCs with needs and occupations, dialogue, mechanisms and spreading conditions: [Autonomy](../AUTONOMY.md).

## Game systems

Each system has a designer in the Studio and a document covering its data: [RPG](../RPG.md), [Resources](../RESOURCES.md), [Equipment](../EQUIPMENT.md), [Advancement](../ADVANCEMENT.md), [Ascension](../ASCENSION.md), [Skills](../SKILLS.md), [Combat](../COMBAT.md), [Vehicles](../VEHICLES.md), [Economy](../ECONOMY.md), [Appearance](../APPEARANCE.md), [Effects](../EFFECTS.md), [Companions](../COMPANIONS.md).

## Help files, themes and messages

The Studio's **Presentation** tab ([Presentation › The Studio](../PRESENTATION.md#the-studio)):

- **Help files**: write topics for your world, or override any entry, with a live preview of the page; give each a category, summary, syntax, examples and related entries ([writing help files](../HELP.md#writing-help-files)).
- **Help categories**: add your own or retitle and reorder the built-in ones.
- **Themes**: colour roles with a sample screen that changes as you type ([themes](../PRESENTATION.md#themes)).
- **Messages**: the wording of combat exchanges, help and preferences ([message templates](../PRESENTATION.md#message-templates)).
- **Prompt designer** and **Output preview**: see prompts and screens in any width, character set and screen-reader mode.

## Drafts, publishing and rollback

Edits go to drafts; publishing makes them live; every published version is kept for rollback ([drafts and revisions](../STUDIO.md#drafts-and-revisions)).

## Permissions

Builders edit the areas they are named builders of; global records (system definitions, presentation records) are for admins. [Security](../SECURITY.md).
