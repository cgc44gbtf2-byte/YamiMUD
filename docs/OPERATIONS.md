# Running a server

Starting, configuring, restarting without disconnecting players, backups and recovery. For the systemd unit see [contrib/yamimud.service](../contrib/yamimud.service); for measured capacity see [CAPACITY.md](CAPACITY.md).

## Starting

```sh
bin/yamimud                       # config/yamimud.yml (Ashen Dominion): telnet :4000, TLS :4443, WebSocket :4080
```

**Becoming owner:** on first start the server prints a one-time token (also in `data/bootstrap_token`). Log in with any account and type `bootstrap <token>`. Alternatively, with the server stopped, run `bin/yamimud --create-owner NAME`. Accounts never become owner just by being first.

## Launcher options

```sh
bin/yamimud --config universes/dark.yml   # another universe
bin/yamimud --port 5000
bin/yamimud --list-backups                           # with schema, players, accounts, size
bin/yamimud --check-backup 20261204-035225-028-shutdown   # consistency check, on a copy
bin/yamimud --restore 20261204-035225-028-shutdown   # server must be stopped
bin/yamimud --create-owner Alice                     # offline, prompts for a password
bin/yamimud --set-role Alice=admin                   # offline role recovery
bin/yamimud --fsck [--repair]                        # offline data consistency check
bin/yamimud --pin-content [pack,...]                 # approve current content code (see SECURITY.md)
bin/yamimud --check-content [pack,...] [--strict]    # check packs offline (CONTENT_PACKS.md#checking-packs-before-using-them)
bin/yamimud --check-config                           # load and check the configuration only
bin/yamimud --boot-check                             # boot the world without listening, print a JSON report, exit
bin/yamimud --migrate                                # offline: migrate the data to this release's schema, then fsck
bin/yamimud --expand-seeds [pack,...]                # preview a pack's world expansion for an existing world (1.0.9)
bin/yamimud --expand-seeds [pack,...] --apply        # back up, verify, then apply it [--skip-conflicts]
bin/yamimud --expand-seeds [pack,...] --verify       # (1.0.10) check that every expansion is applied and the world is valid
bin/yamimud --expand-seeds [pack,...] --json         # (1.0.10) the preview as JSON (exit 3: it can't be previewed safely)
bin/yamimud --fallback-status                        # this universe's fallback journals, digests and who owns them (read-only)
bin/yamimud --adopt-fallback FILE                    # preview an adoption and its digest (exit 2: confirmation needed)
bin/yamimud --adopt-fallback FILE --confirm DIGEST   # (1.0.10) adopt exactly what was previewed [--partial for a damaged journal]
bin/yamimud --set-aside-fallback FILE                # (1.0.10) rename a journal out of the way without replaying it
bin/yamimud --confirm-relocation                     # (1.0.10) this data directory was moved: replay its pending journal
```

The preview (`--expand-seeds` without `--apply`) is read-only: it opens the data read-only and, when recovery or a migration would be needed first, works on an isolated temporary copy and reports that requirement. It never replays journals, migrates, seeds, or touches the universe record, fallback journals, the expansion ledger or characters.

The last three are what deployment validation and the supervisor's maintenance run against a candidate release ([DEPLOYMENT.md](DEPLOYMENT.md)).

Signals: `SIGINT`/`SIGTERM` shut down gracefully (with a save and a backup); `SIGHUP` saves the world and reloads the TLS certificate from disk without disconnecting anyone (`systemctl reload yamimud`).

## Benchmarks

Each writes JSON results (`--out FILE`) and is described in the document it measures; recorded results are in `bench/results/`.

```sh
ruby bench/profile.rb                                # game-loop blocking times
ruby bench/load.rb                                   # concurrent players (CAPACITY.md)
ruby bench/world.rb                                  # world building at scale: areas, NPC walkers (WORLD_BUILDING.md)
KEEP=1 ruby bench/autonomy.rb --seconds 5 --warmup 20   # 25,700 rooms, 10,000 NPCs; KEEP=1 keeps the world for the WORLD_DIR benches (AUTONOMY.md)
ruby bench/studio.rb WORLD_DIR                       # the Studio at that size (STUDIO.md)
ruby bench/autosave.rb WORLD_DIR                     # autosave latency by phase
ruby bench/stats.rb WORLD_DIR [--baseline] [--no-resources]   # statistics and resources (RPG.md, RESOURCES.md)
ruby bench/gear.rb WORLD_DIR                         # equipment and crafting (EQUIPMENT.md)
ruby bench/environments.rb                           # water, air and space: seas, sectors, ships, people exposed, routes (ENVIRONMENTS.md)
ruby bench/combat.rb WORLD_DIR                       # live combat (COMBAT.md)
ruby bench/combat_sim.rb                             # headless battle simulation (COMBAT.md)
ruby bench/vehicles.rb [--active 1000]               # mounts and vehicles, self-contained world (VEHICLES.md)
```

## Configuration

Everything is in `config/yamimud.yml` (loaded with `YAML.safe_load`; every key is documented there). Content packs are listed under `game.content_packs` in load order; see [CONTENT_PACKS.md](CONTENT_PACKS.md).

The title screen is `server.banner_file` (colour tags allowed; 1.0.14: `%{name}`, `%{version}` and `%{online}`, how many players are in the game, are filled in), and `server.motd_file` is shown after entering the game. `config/yamimud.yml` and `config/ashen_dominion.yml` use Ashen Dominion's (`content/ashen_dominion/banner.txt` and `motd.txt`); with `null` the banner is one plain line.

Without a `banner_file`, a game that goes by the engine's name greets with the YamiMUD logo in text, the version and how many are online *(1.1.5)*; `server.banner_art: false`, or a name of your own in `server.name`, makes it one line. `%{logo}` puts the logo into a file of your own. `who` and `wizlist` are headed by the same name. `wizlist` lists whoever holds the role builder, admin or owner now (`setrole <account> <role>`); there is no list to keep.

**Policies and terms of service** *(1.1.5)*. `policies` (also `rules`, `tos`) shows them in the game, section by section, and typed instead of an account name it shows them to somebody who has no account yet. The text is [POLICIES.md](POLICIES.md) while the game goes by the engine's name. For a game of your own, name a file in `server.policy_file`: plain text with `## ` before the title of each section. Two things in it only you can say: `server.policy_contact` (whom to ask about personal data) and `server.policy_retention` (how long which data are kept, in a sentence). Until they are set, the section on privacy says that they are not published yet. The server does not ask anybody to accept the policies, and keeps no record of who has read them.

**Staff tools (1.0.14).** `goto` takes builders and admins to a room by id or name, a player (or the start of a name), an NPC or an object (`goto npc sentry`, `goto 2.sentry`). Rooms have no numbers: when several things match, the list is numbered and `goto #2` goes to the second. `where` shows where everyone online is, or every player, NPC and object of a name; `rooms <words | area>` searches rooms. Admins: `restore <player | here | all>` refills every resource, heals injuries, clears combat states and every cooldown (1.0.15), for them and their companions, audited; a pack clears its own timers on the `staff_restored` event. Ashen Dominion adds `max` and `profset` (`help ashen_staff`).

## Looking inside

*(1.3.0)* `sysdiag` shows what the server holds, `sysdiag snapshot` and `sysdiag compare` what grows, `sysdiag leaks` what should be gone, and `netdiag` how each connection is doing: [DIAGNOSTICS.md](DIAGNOSTICS.md). `reload <pack> check` tells what a reload would change, and `reload <pack> triggers` (or `timers`, `conditions`) takes up only those: [CONTENT_PACKS.md](CONTENT_PACKS.md#reloading-some-of-a-pack).

## Hot reboot (copyover)

`copyover` (admin) restarts the server process with fresh code, config and content packs **without disconnecting players**:

1. **Preflight:** the config is re-read, every content pack is evaluated and validated, and pending world expansions are refused. Any error aborts the copyover, and the server keeps running. (1.0.13) The command runs these checks as a sliced background job, one pack at a time, so players are served while a large content set is checked; the reboot starts only once every check has passed. A second `copyover` while one is being checked is refused.
2. Everything is saved, MCCP streams are ended cleanly and output is flushed.
3. `data/copyover.json` records each listener and plain-Telnet session: socket fd, account, character and the full negotiated protocol state (GMCP, MSDP, MXP, MTTS, window size and so on).
4. The process `exec`s the same command line plus `--copyover`, inheriting those sockets. The PID stays the same, so service managers don't notice.
5. The new process adopts the sockets, puts characters back where they were and prints "Hot reboot complete." MCCP is renegotiated automatically.

Players at the login prompt or character menu stay there. **TLS and `wss://` players stay connected too:** encryption is handled by a separate TLS front process that is not replaced by the copyover; it hands the engine plaintext sockets, which are carried across like any other. (With `tls.front: false`, TLS players are told to reconnect and resume their link-dead character.) If the new process fails to boot, it tells every inherited client to reconnect before exiting. Copyover is available when the server was started with `bin/yamimud`.

## Backups and restores

### What is backed up, and when

A backup is a copy of the whole data directory: accounts, players, world state, the economy ledger, the journal and `meta.json`. It does not include:
- the runtime lock;
- **content packs, `config/yamimud.yml` and TLS keys**: keep those in version control or back them up yourself.

A backup is taken:

| When | Name ends in | Setting |
|---|---|---|
| Every hour while running | `-auto` | `storage.backup_interval` (seconds, default 3600) |
| At every shutdown | `-shutdown` | `storage.backup_on_shutdown` (default true) |
| Before a data migration (an upgrade) | `-pre-migration-vN` | always |
| Before journal recovery after a crash | `-pre-recovery` | always |
| When an admin types `backup` | `-manual` | |

- **Location:** backups go to `storage.backup_dir` (default `backups/`, never inside the data directory).
- **Retention:** the newest `storage.backup_retention` are kept (default 24). Older ones are deleted as new ones are taken, so with the defaults you have about a day of hourly backups.

### Consistency

A running server takes its backup on the writer thread, straight after a full save. No other write can happen in between, so each backup is one consistent snapshot.

A backup being written is a hidden `.NAME.partial` directory, renamed into place only when complete. So an off-site copy that skips dot-names never picks up a half-written one:

```sh
rsync -a --exclude='.*' /srv/yamimud/backups/ backup-host:/srv/yamimud-backups/   # e.g. hourly from cron
```

Keep copies somewhere other than the game's disk: the local backups protect against mistakes, not against losing the machine.

### Restoring

```sh
systemctl stop yamimud                    # the launcher refuses to restore while the server runs
bin/yamimud --list-backups                # pick one: the schema, players, accounts and size of each
bin/yamimud --check-backup NAME           # checks it on a temporary copy; exit 0 when consistent
bin/yamimud --restore NAME                # the current data directory is moved aside, never deleted
systemctl start yamimud
```

- **Staged and checked (1.0.0):** `--restore` first copies the backup to `data.restore-staging` and runs the data check (`fsck`) on that copy. If the check finds an error, the copy is removed and nothing has changed. Only then does it swap the directories: the current data to `data.pre-restore-<time>`, the checked copy into `data`.
- **Rolled back or recovered:** if the swap fails part-way, everything is moved back. If the process is killed during the swap, `data.restore-journal` records where things were. The next `--restore` and the next server start finish the restore if the backup was already in place, or put the previous data back if not, before anything opens the data directory.
- **One at a time:** a restore, the recovery of an interrupted one, a server's start, and the offline tools (`--fsck`, `--fsck --repair`, `--create-owner`, `--set-role`, held until they exit) each hold `data.maintenance.lock`. An offline tool also finishes or undoes an interrupted restore before reading anything. It sits beside the data directory, not in it, because the directory itself is what gets replaced. A second restore, or a server starting during a restore, is refused at once and changes nothing. A restore also refuses while a server holds the data directory's own lock. The locks are released when the process ends, so a crash leaves nothing to clean up.
- **Checked thoroughly:** the check refuses a backup if any player, account, area, world-state or `meta.json` document is `null` or anything other than a JSON object, or if an area's rooms aren't a list of objects.
- **Journal trusted only if it is sound:** recovery acts on `data.restore-journal` only if it is exactly what a restore writes. That means a JSON object in the swapping state, whose staging and moved-aside paths are this data directory's own siblings. Anything else (unreadable, null, a list, paths elsewhere) stops recovery and the server's start, touching nothing. Check `data` and its `.pre-restore-*` siblings by hand, then remove the journal.
- **Moved aside:** the previous data stays in `data.pre-restore-<time>`, and `--restore` reports where. Keep it until you're satisfied.
- **Older backups:** a backup from an older release (lower schema) is migrated on the next start, after another backup.
- **Newer backups:** a backup written by a newer engine than the one you're running is refused before anything is changed. Restore it with the release that wrote it.
- **After starting:** check the world with the `integrity` and `ledger audit` admin commands.

**Practise a restore before you need one.** Restore last night's backup into a copy of the installation (another `--root`) and log in. `test/integration/test_backups.rb` does exactly this on every test run, through the launcher, starting from a real 0.27.0 save.

## Upgrading

With deployment enabled, run the server under `bin/yamimud-supervisor` and upgrade with the `update` commands instead ([DEPLOYMENT.md](DEPLOYMENT.md)): fetch and validation run in the background, activation is recorded and undone if interrupted, a release is accepted only after its health window, and migrations run offline in maintenance. The supervisor's own commands:

```sh
bin/yamimud-supervisor --config shared/config/yamimud.yml --root /srv/yamimud   # start (and watch) the server
bin/yamimud-supervisor --config ... --status                                    # state, pointer, last known good
bin/yamimud-supervisor --config ... --clear-intervention                        # after fixing what it stopped for (exit code 3)
```

The supervisor also watches every start: startup and first-heartbeat deadlines, stale heartbeats, hangs, an unresponsive loop, release identity, verification progress, graceful-shutdown deadlines, and restart loops. A restarted supervisor adopts the server that is still running instead of starting a second one. Run it from systemd with `contrib/yamimud-supervisor.service`.

When the supervisor stops for an administrator (exit 3), it has not changed the data. Read `--status` and `deployment/engine/logs/`, decide, and if older data must come back, restore the named backup yourself with the server stopped (`bin/yamimud --restore NAME`). Nothing restores a backup automatically. [RECOVERY.md](RECOVERY.md) lists what is recovered automatically, what stops for you, and the exit codes: `bin/yamimud` 75 (restart requested by a deployment) and 78 (refused: an unfinished migration or content transaction); the supervisor 3.

The manual procedure, without the deployment system:

1. **Read the [CHANGELOG](../CHANGELOG.md)** for the releases you are skipping. A new data schema is always mentioned there.
2. **Stop the server.** The shutdown backup is your way back.
3. **Replace the code.** Keep `config/`, `data/`, `backups/` and your own content packs.
4. **Start it.** Pending data migrations run before anything else, each as one journalled transaction, after a `-pre-migration-vN` backup.
5. **(1.0.9) Expand the world if a pack says so.** Seed areas are copied into a world only once, so a pack release that adds to its world declares a *world expansion*. A server that finds one pending logs it and does not seed the new areas on its own. With the server stopped:
   - `bin/yamimud --expand-seeds` shows what would be added and any conflicts, and changes nothing;
   - `bin/yamimud --expand-seeds --apply` backs the data up, verifies the backup (the same check results as the data, file by file identical), then applies the expansion in one transaction and records it.
   It only adds: rooms, exits into the new rooms, prototypes, resets and records the release lists. It never changes or removes a room, NPC, item, structure, property, territory, character or account. Applying it twice adds nothing. A conflict refuses the whole apply and leaves the data untouched. Conflicts are: an id already taken, a direction an existing room already uses for somewhere else, coordinates another room holds, or an addition leading nowhere. `--skip-conflicts` leaves out exactly the conflicting parts. To undo, stop the server and `--restore` the `-pre-expansion` backup the command named.

### Upgrading from 1.0.0

1.1 saves data in the same format (schema 10) as 1.0.0, so nothing is migrated.

1. In the game: `backup`, then `shutdown`. Keep a copy of the whole folder.
2. Unpack it into a new folder. Copy your `config/yamimud.yml`, `data/`, `backups/`, and packs of your own from `content/` into it. If you changed a bundled pack, bring your change over by hand.
3. In your configuration, set `game.content_dir: "auto"` if you want to use in-game updates. New settings have defaults; `ruby bin/yamimud --check-config` checks the file.
4. `ruby bin/yamimud --fsck` checks the data; `ruby bin/yamimud` starts the game.

What you may notice:

- Fights look different, not play differently: they are told by the new combat presentation. `combat compact` is the shortest. Round-based combat is off unless you choose it (`combat: { mode: rounds }`).
- A journal in a shared `storage.fallback_dir` that still holds transactions nobody can be shown to own stops the start with what to do (`--fallback-status`). Nothing is thrown away or replayed into another game's world.
- The data can still be opened by 1.0.0, since the format is the same. 1.0.0 doesn't know what 1.1 added (aliases, automatic techniques, score choices), so restore your copy if you go back for good.

There is **no downgrade across a schema bump**. An older engine refuses data with a newer schema rather than load it and silently drop what it doesn't know. To go back, stop the server, restore the `-pre-migration` backup and run the old release. Anything done since the upgrade is lost.

| Schema | Since | What it protects |
|---|---|---|
| 1 | 0.1 | (no `meta.json`) |
| 2 | consistent snapshots | area state split per area |
| 3 | persistent NPCs | rooms list items and NPCs |
| 4 | 0.7.0 | world building: zones, environment, records |
| 5 | 0.11.0 | statistics |
| 6 | 0.13.0 | equipment and crafting |
| 7 | 0.14.0 | combat: injuries, pending defeats |
| 8 | 0.15.0 | mounts and vehicles |
| 9 | 0.23.0 | equipment advancement |
| 10 | 0.29.0 | companions (written since 0.26.0) |

How each release's saves are checked:
- **Saved fields:** they are pinned to the schema by `test/unit/test_save_format.rb`. A new field without a schema bump fails it.
- **Real older saves:** `test/integration/test_upgrades.rb` boots the current engine on data written by earlier releases (`test/fixtures/saves/`). It checks that players, money, equipment, companions and vehicles come through, and that the world and the ledger check out.

