# Running a server

Starting, configuring, restarting without disconnecting players, backups and recovery. For the systemd unit see [contrib/yamimud.service](../contrib/yamimud.service); for measured capacity see [CAPACITY.md](CAPACITY.md).

## Starting

```sh
bin/yamimud                       # config/yamimud.yml: telnet :4000, TLS :4443, WebSocket :4080
```

**Becoming owner:** on first start the server prints a one-time token (also in `data/bootstrap_token`). Log in with any account and type `bootstrap <token>`. Alternatively, with the server stopped, run `bin/yamimud --create-owner NAME`. Accounts never become owner just by being first.

## Launcher options

```sh
bin/yamimud --config universes/dark.yml   # another universe
bin/yamimud --port 5000
bin/yamimud --list-backups
bin/yamimud --restore 20261204-035225-028-shutdown   # server must be stopped
bin/yamimud --create-owner Alice                     # offline, prompts for a password
bin/yamimud --set-role Alice=admin                   # offline role recovery
bin/yamimud --fsck [--repair]                        # offline data consistency check
bin/yamimud --pin-content [pack,...]                 # approve current content code (see SECURITY.md)
```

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
ruby bench/combat.rb WORLD_DIR                       # live combat (COMBAT.md)
ruby bench/combat_sim.rb                             # headless battle simulation (COMBAT.md)
ruby bench/vehicles.rb [--active 1000]               # mounts and vehicles, self-contained world (VEHICLES.md)
```

## Configuration

Everything is in `config/yamimud.yml` (loaded with `YAML.safe_load`; every key is documented there). Content packs are listed under `game.content_packs` in load order; see [CONTENT_PACKS.md](CONTENT_PACKS.md).

## Hot reboot (copyover)

`copyover` (admin) restarts the server process with fresh code, config and content packs **without disconnecting players**:

1. **Preflight:** the config is re-read and every content pack is evaluated. Any error aborts the copyover, and the server keeps running.
2. Everything is saved, MCCP streams are ended cleanly and output is flushed.
3. `data/copyover.json` records each listener and plain-Telnet session: socket fd, account, character and the full negotiated protocol state (GMCP, MSDP, MXP, MTTS, window size and so on).
4. The process `exec`s the same command line plus `--copyover`, inheriting those sockets. The PID stays the same, so service managers don't notice.
5. The new process adopts the sockets, puts characters back where they were and prints "Hot reboot complete." MCCP is renegotiated automatically.

Players at the login prompt or character menu stay there. **TLS and `wss://` players stay connected too:** encryption is handled by a separate TLS front process that is not replaced by the copyover; it hands the engine plaintext sockets, which are carried across like any other. (With `tls.front: false`, TLS players are told to reconnect and resume their link-dead character.) If the new process fails to boot, it tells every inherited client to reconnect before exiting. Copyover is available when the server was started with `bin/yamimud`.
