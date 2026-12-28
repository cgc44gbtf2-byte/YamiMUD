# Engine API

Where things are in the engine's code, for people writing content packs or working on the engine. As HTML with every class and method: `rake docs:api`, then `docs/generated/api/index.html` ([how](DEVELOPMENT.md#documentation)). The recorded public surface, as tables: [reference/API_REFERENCE.md](reference/API_REFERENCE.md).

## What is public

| | Promise |
|---|---|
| `YamiMUD::Content::PackContext` and the `PackDSL` modules it includes | public: what a pack's files can call |
| `YamiMUD::Content::ScriptAPI` | public: the `api` hooks and timers receive |
| Events, GMCP packages, settings, commands, launcher options | public: listed in the [API Reference](reference/API_REFERENCE.md) |
| `api.rpg`, `api.combat`, ... (the systems) | the methods the documents and bundled packs use |
| Everything else in `YamiMUD` | internal: it may change in any release |

1.x adds to what is public and never removes or renames ([STABILITY.md](STABILITY.md)).

## Rules that hold everywhere

- **Threads.** The world belongs to the game loop. Commands, hooks, timers and events all run there, one at a time, so content needs no locks and must never touch the world from a thread of its own. Password hashing, disk writes, TLS and updates run elsewhere and report back through the loop.
- **Time.** A hook that runs too long is stopped (`ScriptTimeout`) and logged against its pack. An engine operation under way is never cut in half.
- **Errors.** `ValidationError` is a refusal, with words fit to show the player. `ContentError` is a wrong pack: it isn't loaded, or its previous version stays. Anything else a hook raises is logged with an incident number, and the server carries on.
- **Permissions.** Commands and the Studio's routes check the user's role (`YamiMUD::Permissions`). The script API checks nothing: the pack that calls it decides.
- **Persistence.** Characters, items, rooms and the systems' records are saved by themselves: changed things with the next autosave, through a journal, so that a crash loses at most what was not yet confirmed. Timers and what a pack keeps in memory are not saved. Keep a pack's own data about a character in `character[:my_pack]`.

## Map

| Area | Start at | Document |
|---|---|---|
| Architecture | `YamiMUD::Engine`, `Engine::GameLoop`, `Engine::Lifecycle` | [ARCHITECTURE.md](ARCHITECTURE.md) |
| Content packs and the DSL | `Content::PackContext`, `Content::Loader`, `Content::ScriptAPI` | [CONTENT_PACKS.md](CONTENT_PACKS.md) |
| Events and hooks | `EventBus` | [examples/dsl_reference.rb](../examples/dsl_reference.rb) |
| Statistics, resources | `RPG::Library`, `RPG::PackDSL` | [RPG.md](RPG.md), [RESOURCES.md](RESOURCES.md) |
| Skills, proficiencies, techniques | `RPG::SkillService` | [SKILLS.md](SKILLS.md) |
| Combat | `Combat::System`, `Combat::PackDSL` | [COMBAT.md](COMBAT.md), [AUTOMATION.md](AUTOMATION.md) |
| Equipment and crafting | `Gear::System`, `Gear::PackDSL` | [EQUIPMENT.md](EQUIPMENT.md), [ADVANCEMENT.md](ADVANCEMENT.md) |
| Companions | `Companions::System` | [COMPANIONS.md](COMPANIONS.md) |
| Mounts, vehicles, mechs | `Vehicles::System` | [VEHICLES.md](VEHICLES.md) |
| Economy | `Economy::System` | [ECONOMY.md](ECONOMY.md) |
| Resource extraction | `Extraction::System` | [EXTRACTION.md](EXTRACTION.md) |
| Territory, property, construction | `Territory::System`, `Property::System`, `Construction::System` | [TERRITORY.md](TERRITORY.md), [PROPERTY.md](PROPERTY.md), [CONSTRUCTION.md](CONSTRUCTION.md) |
| Factions and war | `Warfare::System` | [WARFARE.md](WARFARE.md) |
| NPC behaviour and scripting | `AI::Brain`, `AI::Mind`, `Content::BehaviorRunner` | [AUTONOMY.md](AUTONOMY.md) |
| Persistence | `Store`, `Journal`, `Migrator`, `Engine::Persistence` | [ARCHITECTURE.md](ARCHITECTURE.md), [RECOVERY.md](RECOVERY.md) |
| Networking and the two reactors | `Server`, `Connection`, `Selector` | [ARCHITECTURE.md](ARCHITECTURE.md) |
| GMCP, MSDP, MSSP and the rest | `Protocols::Client`, `Protocols::GmcpPackages` | [PROTOCOLS.md](PROTOCOLS.md) |
| Hot reload, hot reboot, updates | `Content::Loader`, `Engine::Copyover`, `Deployment::System` | [DEPLOYMENT.md](DEPLOYMENT.md) |
| Output, themes, help | `Presentation::System`, `Presentation::Format` | [PRESENTATION.md](PRESENTATION.md), [HELP.md](HELP.md) |
| Translations | `Localization` | [LOCALIZATION.md](LOCALIZATION.md) |
| Optional gems | `OptionalGem`, `Presentation::Markdown` | [DEVELOPMENT.md](DEVELOPMENT.md) |

## A system through a pack

```ruby
# content/duels/pack.rb
command "challenge", usage: "challenge <player>", help: "Offer a duel." do |ctx|
  foe = ctx.engine.api.find_player(ctx.args) or ctx.fail!("No one by that name is here.")
  ctx.engine.api.tell(foe, "#{ctx.actor.name} challenges you.")
  ctx.reply("You challenge #{foe.name}.")
end

every 300, name: "herald" do |api|
  api.announce(api.t("duels.herald", "The duelling ground is open."))
end
```

`ctx.fail!` ends the command with those words; it is a `ValidationError`, so nothing is logged. Adding a system of your own to the engine: [guides/ENGINE_DEVELOPMENT.md](guides/ENGINE_DEVELOPMENT.md).
