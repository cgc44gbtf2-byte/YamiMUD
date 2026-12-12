# Engine Development

Working on YamiMUD itself: pure Ruby, no gems at run time, classless and genre-independent.

Other guides: [Player](PLAYER_GUIDE.md) · [Builder](BUILDER_GUIDE.md) · [Content packs](CONTENT_PACK_DEVELOPMENT.md) · [Server administration](SERVER_ADMINISTRATION.md) · [Index](../INDEX.md)

- [Architecture](#architecture)
- [Adding a system](#adding-a-system)
- [Output](#output)
- [Tests](#tests)
- [Compatibility](#compatibility)

## Architecture

[ARCHITECTURE.md](../ARCHITECTURE.md): [source layout](../ARCHITECTURE.md#source-layout), [main loop](../ARCHITECTURE.md#main-loop), [fault isolation](../ARCHITECTURE.md#fault-isolation), [persistence](../ARCHITECTURE.md#persistence), [world model](../ARCHITECTURE.md#world-model). Protocols: [PROTOCOLS.md](../PROTOCOLS.md). The Studio's API: [STUDIO.md](../STUDIO.md#api-reference).

## Adding a system

Systems are wired in `lib/yamimud/engine/world_systems.rb`, declare their record types (`RECORD_TYPES`, `check_record`), content kinds (`Content::Registry::BUILTIN_KINDS`), DSL methods and commands, and stay dormant until a pack gives them definitions. Reuse the shared services: the economy's transactions, the RPG library's statistics and resources, the perception rules of appearance.

## Output

Every screen goes through the presentation layer: `engine.presentation.format_for(viewer)` for layout, theme roles for colour, `presentation.messages` for wording players may change, `Commands::Views.heading` and `Views.table` for the common pieces. Never hard-code a heading style or align columns by hand. [Presentation](../PRESENTATION.md#formatting).

## Tests

[TESTING.md](../TESTING.md): `rake test`, `rake test:parallel`, both reactors (`YAMIMUD_TEST_SELECTOR=select`), randomized stability runs, integration and security tests.

## Compatibility

The public surface is recorded in `test/fixtures/api.json`; removals fail the suite and additions are recorded with `bin/gen-api-manifest` ([STABILITY.md](../STABILITY.md), [API Reference](../reference/API_REFERENCE.md)). Generated documents: `rake docs:commands`, `rake docs:reference`.
