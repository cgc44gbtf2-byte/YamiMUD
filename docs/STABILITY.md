# Stability (1.0)

From 1.0.0 YamiMUD follows semantic versioning:
- **patch releases** (1.0.x) fix bugs;
- **minor releases** (1.x.0) add;
- **only 2.0** removes or changes what is listed here.

A content pack, a client script, a configuration file or a data directory made for 1.0 keeps working on every 1.x.

## What is public

Everything below is recorded in `test/fixtures/api.json`, read from the code by `YamiMUD::APISurface` (`bin/gen-api-manifest`). `test/unit/test_public_api.rb` fails if anything recorded there disappears or is renamed. It also fails if something is added without being recorded, so the record stays complete.

| Surface | At 1.0.0 | Where it is described |
|---|---|---|
| **Pack DSL**: what `pack.rb` can call | 384 methods | [CONTENT_PACKS.md](CONTENT_PACKS.md), `examples/dsl_reference.rb`, each system's document |
| **Script API**: what a hook's `api` offers | 58 methods | `lib/yamimud/content/script_api.rb`, [CONTENT_PACKS.md](CONTENT_PACKS.md) |
| **System methods for packs**: the documented calls on `api.rpg`, `api.gear`, `api.appearance`, `api.vehicles`, `api.parties` | 15 methods | the systems' documents |
| **Events**: what packs subscribe to with `on`, the extension hooks | 278 events | `examples/dsl_reference.rb`, each system's document |
| **GMCP packages** clients read | 47 packages | [PROTOCOLS.md](PROTOCOLS.md) and each system's document |
| **Settings** in `config/yamimud.yml` | 197 settings | `config/yamimud.yml` (every one annotated; `test_docs.rb`) |
| **Launcher options** of `bin/yamimud` | 11 options | [OPERATIONS.md](OPERATIONS.md) |
| **Commands and aliases** | 273 commands | [COMMANDS.md](COMMANDS.md) |
| **Data format**: schema 10 and the saved fields of every entity | | [OPERATIONS.md](OPERATIONS.md#upgrading), `test_save_format.rb` |

## What is promised

- **Names stay.** A DSL method, script API method, event, GMCP package, setting, launcher option, command or alias in the record exists in every 1.x release, with the same meaning.
- **Data moves forward.** Every 1.x release reads data written by 1.0 or any earlier 1.x, migrating it on start after a backup. Data from before 1.0 is upgraded too; this is tested from 0.27.0 (`test_upgrades.rb`). A minor release may raise the data schema to add saved fields. It never removes one, and an older engine refuses the newer data rather than losing it.
- **Payloads only grow.** Events and GMCP packages keep the fields they have, and may gain new ones. Clients and packs should ignore fields they don't know.
- **Packs keep loading.** A pack that passes `bin/yamimud --check-content` on 1.0 loads on any 1.x.

The names are enforced by tests. Payload fields and behaviour are a promise kept by review and by each system's tests, not by a single test of their own.

## Changing something public

1. Add the new form alongside the old.
2. Mark the old deprecated in its document and the CHANGELOG. Where it can be seen at run time, log a warning once (as `security.first_account_owner` does for `dev_first_account_owner`).
3. Keep both through 1.x. Remove the old in 2.0.

Adding is always allowed in a minor release: run `bin/gen-api-manifest` and commit the updated record with the change.

## What is not public

These may change in any release:
- **Engine internals:** every Ruby class and method not listed above, including what `api.engine`, `api.world`, `api.content` and `api.events` return. These are escape hatches: packs that use them may need changes in a minor release.
- **The Studio's HTTP routes.** They serve the bundled Studio and may change with it. Who may use each route is pinned by `test_permission_audit.rb`, so security doesn't regress.
- **The data directory's file layout.** Use the launcher's tools (`--list-backups`, `--restore`, `--fsck` and the others), not the files.
- **Log lines, metric names and the text of command output.**
