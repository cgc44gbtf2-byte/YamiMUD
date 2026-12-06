# YamiMUD

A modular, content-agnostic MUD engine in pure Ruby 3.x.

YamiMUD keeps the live game world in memory, talks Telnet to many players at once from a single non-blocking event loop, and persists everything to flat JSON files through a write-ahead journal. It ships with **no gameplay**: no races, classes, statistics, combat or progression. Those belong in *content packs* written in a native Ruby DSL, so one engine can host many independent RPG universes.

- **Dependencies:** Ruby 3.1+ standard library only (`socket`, `json`, `psych`, `openssl`, `zlib`, `logger`). `minitest` and `rake` (bundled with Ruby) for tests.
- **Status:** 0.15.0. Engine plus hot reboot, TLS, WebSocket and modern client protocols, after the hardening milestone and its follow-ups, now with a world-building framework: geography hierarchy with inheritance, terrain, rich exits, online editors with drafts (areas and geography), revisions and rollback, maps, time, weather, NPC routines with per-NPC pace and shortest paths, procedural generation, and engine-run shops, factions and quests. Large publishes run in the background without pausing the game. 0.9.0 adds autonomous NPCs (needs, personalities, memory, relationships, knowledge, occupations, utility-based decisions), branching dialogue, a dynamic economy, interactive mechanisms and structures, regenerating resources and spreading environmental conditions; see [docs/AUTONOMY.md](docs/AUTONOMY.md) (10,000 NPCs and 25,700 rooms on 2 vCPUs: 19% CPU, loop p99 6 ms). 0.10.0 adds the **World Building Studio**, a browser-based graphical editor and administration tool (explorer, map editor, NPC, dialogue, quest, mechanism, economy and environment designers, drafts, undo/redo, review, publishing and rollback) on the same validation, permission, persistence and publishing services as the in-game commands; see [docs/STUDIO.md](docs/STUDIO.md). 0.11.0 adds the optional **Universal RPG Library**: eight configurable, independent default statistics (Strength, Speed, Durability, Reflexes, Perception, Energy Control, Ability Output, Intelligence) in a content pack, with progression, modifiers (sources, stacking, expiry, persistence policies), rank ladders, players' `stats` command, GMCP/MSDP, and a Statistics Designer in the Studio; no combat, races or classes. See [docs/RPG.md](docs/RPG.md). 0.12.0 adds the **Universal Resource System**: Health, Stamina and Energy by default (independent of the statistics), any resource a pack defines (Mana, Chakra, Rage, Hunger...), capacity policies, reservations, all-or-nothing multi-entity transactions with duplicate protection, lazy event-driven recovery and decay (rest, environment, conditions, offline or online-only), thresholds with restrictions instead of death, movement costs, a `resources` command, prompt bars, change-only GMCP/MSDP and web-client bars, safe offline inspection and editing of characters, and a Resource Designer in the Studio; no combat. See [docs/RESOURCES.md](docs/RESOURCES.md). 0.13.0 adds the optional **Universal Equipment, Crafting and Item Set System** (pack `equipment`): configurable item categories, slots and body layouts, materials, quality and rarity, durability, weapon and armor data, damage types, requirements, equipment modifiers with sources, item sets, encumbrance, containers and stacks, binding, crafting jobs on the scheduler with reservations and seeded outcomes, components, enhancements, sockets, repair, salvage, loot tables, merchant services, change-only GMCP/MSDP and an Equipment tab in the Studio; no combat. See [docs/EQUIPMENT.md](docs/EQUIPMENT.md). 0.14.0 adds the optional **Universal Combat and Projectile System** (pack `combat`): engagements of timed actions on a deterministic event timeline, one resolution pipeline for hybrid (default), automatic, manual, real-time and turn-based modes, dodge/block/parry/counter/intercept/guard/cover, range bands inside rooms, ranged attacks across rooms with separate line of sight and line of effect, projectiles that travel room by room (direct, arcing, homing, piercing, area, ricochet, continuous, returning), area patterns, hit locations, injuries, states, grappling, defeat without permanent death, rewards, NPC combat AI and threat, PvP and logout rules, separate controller / combatant / target identities (for mounts, vehicles and remote units later), structured logs, a deterministic headless simulator with balance reports and replays, change-only GMCP/MSDP, a web-client combat line, and a Combat tab in the Studio (designer, previews, simulator in a separate process); no races, classes, skills or spells. See [docs/COMBAT.md](docs/COMBAT.md). 0.15.0 adds the optional **Universal Mount, Vehicle and Mechanical Entity System** (pack `vehicles`): mounts, wagons and motorcycles, tanks, mechs, aircraft, starships with walk-around interiors and hangar bays, and autonomous drones as one framework of configurable categories (biological, mechanical, supernatural, hybrid), each vehicle an independent persistent entity with its own statistic profile (pilots' attributes never become the vehicle's), resources, components and hardpoints, power channels, heat and operational states, positions and crew roles, interiors that travel by reference, docking without containment cycles, terrain- and exit-aware movement with autopilot routes, explicit scale rules, vehicle combat through the combat system (turrets on separate channels, ramming, boarding, component damage, occupant damage only by policy), sensors and locks, mount taming and behaviour, drone orders and remote control, buying, renting, registration, garages, towing, construction from blueprints, change-only GMCP/MSDP, a web-client vehicle line and a Vehicles & Mounts tab in the Studio with live previews. See [docs/VEHICLES.md](docs/VEHICLES.md). See [docs/WORLD_BUILDING.md](docs/WORLD_BUILDING.md). See [docs/HARDENING.md](docs/HARDENING.md) for the hardening report, [docs/CAPACITY.md](docs/CAPACITY.md) for measured capacity (4,000 concurrent players on 2 CPUs, p99 under 30 ms) and [contrib/yamimud.service](contrib/yamimud.service) for a hardened systemd unit.

## Quick start

```sh
bin/yamimud                       # config/yamimud.yml: telnet :4000, TLS :4443, WebSocket :4080
telnet localhost 4000             # or any MUD client (Mudlet, TinTin++, ...)
open http://localhost:4080/       # built-in browser client
open http://127.0.0.1:4100/       # World Building Studio (set studio.enabled: true; builders only)
rake test                         # full unit + integration suite
```

**Becoming owner:** on first start the server prints a one-time token (also in `data/bootstrap_token`). Log in with any account and type `bootstrap <token>`. Alternatively, with the server stopped, run `bin/yamimud --create-owner NAME`. Accounts never become owner just by being first.

Other launcher options:

```sh
bin/yamimud --config universes/dark.yml   # another universe
bin/yamimud --port 5000
bin/yamimud --list-backups
bin/yamimud --restore 20261204-035225-028-shutdown   # server must be stopped
bin/yamimud --create-owner Alice                     # offline, prompts for a password
bin/yamimud --set-role Alice=admin                   # offline role recovery
bin/yamimud --fsck [--repair]                        # offline data consistency check
bin/yamimud --pin-content [pack,...]                 # approve current content code (see Security model)
ruby bench/profile.rb                                # game-loop blocking times
ruby bench/load.rb                                   # capacity benchmark (docs/CAPACITY.md)
ruby bench/studio.rb WORLD_DIR                       # studio at 25k rooms / 10k NPCs (docs/STUDIO.md)
ruby bench/autosave.rb WORLD_DIR                     # autosave latency by phase
ruby bench/stats.rb WORLD_DIR [--baseline] [--no-resources]   # statistics and resources: 11,000 entities, 264,000 modifiers, 33,000 resources (docs/RPG.md, docs/RESOURCES.md)
```

Signals: `SIGINT`/`SIGTERM` shut down gracefully (with a save and a backup); `SIGHUP` saves the world and reloads the TLS certificate from disk without disconnecting anyone (`systemctl reload yamimud`).

## Hot reboot (copyover)

`copyover` (admin) restarts the server process with fresh code, config and content packs **without disconnecting players**:

1. **Preflight:** the config is re-read and every content pack is evaluated. Any error aborts the copyover, and the server keeps running.
2. Everything is saved, MCCP streams are ended cleanly and output is flushed.
3. `data/copyover.json` records each listener and plain-Telnet session: socket fd, account, character and the full negotiated protocol state (GMCP, MSDP, MXP, MTTS, window size and so on).
4. The process `exec`s the same command line plus `--copyover`, inheriting those sockets. The PID stays the same, so service managers don't notice.
5. The new process adopts the sockets, puts characters back where they were and prints "Hot reboot complete." MCCP is renegotiated automatically.

Players at the login prompt or character menu stay there. **TLS and `wss://` players stay connected too:** encryption is handled by a separate TLS front process that is not replaced by the copyover; it hands the engine plaintext sockets, which are carried across like any other. (With `tls.front: false`, TLS players are told to reconnect and resume their link-dead character.) If the new process fails to boot, it tells every inherited client to reconnect before exiting. Copyover is available when the server was started with `bin/yamimud`.

## Client protocols

Everything is negotiated per connection. Plain Telnet clients see none of it.

| Protocol | What it does |
| --- | --- |
| **WebSocket** | RFC 6455 listener (`websocket.port`, default 4080) with the mudstandards.org subprotocols `telnet.mudstandards.org`, `gmcp.mudstandards.org` and `terminal.mudstandards.org` (or plain text frames), optional `wss://`, an Origin allowlist, and a built-in browser client. Advertised through MSSP `WEBSOCKET`. |
| **TLS front** | TLS (and `wss://`) is terminated in a helper process that survives copyover, so encrypted players stay connected through hot reboots. |
| **TLS** | Second listener (`tls.port`, default 4443). Use your own certificate or an auto-generated self-signed one. Non-blocking handshake with a timeout. |
| **TTYPE / MTTS** | Client name, terminal type and the MTTS capability bitvector (UTF-8, 256 colours, truecolor, screen reader, TLS...). |
| **NAWS** | Window size. |
| **NEW-ENVIRON / MNES** | CLIENT_NAME, CLIENT_VERSION, CHARSET, MTTS, TERMINAL_TYPE. |
| **CHARSET** | Negotiates UTF-8; falls back to ASCII if the client rejects it. |
| **EOR / GA** | Every prompt ends with IAC EOR (or IAC GA), so Mudlet can detect prompts. |
| **MCCP2** | zlib-compressed output. |
| **GMCP** | `Core.Hello/Supports/Ping`, `Char.Name`, `Room.Info` (num, id, name, area, exits; works with Mudlet's mapper), `Comm.Channel.List/Text`, `Core.Goodbye`. Content packs can send anything (`api.gmcp`) and receive anything (`on :gmcp`). |
| **MSDP** | LIST / REPORT / UNREPORT / SEND / RESET, with built-in room and character variables and `msdp_variable` in the DSL. |
| **MSSP** | Server status for crawlers and directories (MudVault, TMC, Grapevine, MudStats), over Telnet and the plain-text `MSSP-REQUEST`. |
| **MXP** | Exits are clickable. Locked mode by default; only lines with links use secure mode, and players can't inject links. |
| **256 / truecolor** | `{c208}` and `{#ff8800}` markup, downgraded automatically to what the client supports (`color auto|16|256|truecolor|off`). |

Each protocol can be switched off under `protocols:` in the config. Players can type `client` to see what was detected.

### Mudlet

Mudlet works out of the box: GMCP, MSDP, MSSP, MTTS, NEW-ENVIRON, CHARSET, MXP, MCCP and EOR prompts. In addition:

- **Secure connection prompt:** MSSP advertises the TLS port (`TLS` and `SSL`), so Mudlet offers to switch to an encrypted connection.
- **GMCP login:** the server announces `Char.Login.Default {"type":["password-credentials"]}`. Mudlet then logs in with the profile's stored name and password. Giving a character name goes straight into the game.
- **`Client.GUI`** (auto-install a UI package), **`Client.Map`** (map download), **`Client.Media.Default`** and `api.media_play/stop/load` (sound and music), and **`External.Discord.Info/Status`** (rich presence). All are configured under `mudlet:`.

### MudVault and other MUD listings

Directories read your game's details through MSSP. NAME, PLAYERS (live) and UPTIME (boot time, preserved across copyovers) are sent automatically, along with CODEBASE, PORT, TLS/SSL, protocol flags, colour and charset support, and world statistics (areas, rooms, mobiles, objects, help files, races, classes, skills). Add descriptive fields such as GENRE, GAMEPLAY, STATUS, WEBSITE, DISCORD, CONTACT, CREATED, LANGUAGE, LOCATION, HOSTNAME and ICON under `mssp:` in the config; anything there overrides the defaults. MudVault's MSSP test tool needs only your host and port.

## Architecture

```
lib/yamimud.rb          load manifest, grouped by layer
lib/yamimud/
  engine.rb             the Engine class: state and the modules below
  engine/
    lifecycle.rb        boot!, run, shutdown!, lock file, crash marker, signals, maintenance tasks
    game_loop.rb        one loop iteration and its timed phases; input and prompt processing
    sessions.rb         connections becoming sessions; entering/leaving the game; link-dead
    persistence.rb      snapshots, durable acknowledgement (units, barriers), saves, quit
    auth.rb             password hashing via workers, accounts, owner bootstrap
    rate_limit_state.rb login rate limits across restarts
    networking.rb       listener construction (Telnet, TLS, WebSocket)
    tls_front_support.rb  the TLS front process: fork, hand-over, control protocol
    copyover.rb  copyover_support.rb   hot reboot and its engine hooks
    protocol_support.rb GMCP/MSDP/MSSP data
    instrumentation.rb  metrics registration and dumps
  config.rb  log.rb     YAML config (safe_load) and logging with incident ids
  event_bus.rb          prioritised, cancellable, isolated pub/sub
  scheduler.rb          binary-heap timer queue (after/every), failure isolation
  permissions.rb        roles → capabilities
  net/
    server.rb           reactor: listeners, accept, poll, flush
    selector.rb         epoll through Fiddle (IO.select fallback)
    activity.rb         index of connections with input, output or a close pending
    connection.rb       one client: input, Telnet/WebSocket/TLS, lifecycle
    connection_output.rb  output pipeline: barriers, notices, MCCP, flushing
    telnet.rb  tls.rb  websocket.rb  tls_front.rb  metrics_http.rb
    protocols/          per-client GMCP/MSDP/MSSP/MCCP/MXP/MTTS/CHARSET handling
  session/
    session.rb          per-connection state, output, prompts
    handlers/           login, character menu, character creation, playing, text editor, password change
  commands/             registry, dispatcher, channels, views, built-in commands
  world/
    world.rb            registry, building, spawning, movement, resets
    dirty_tracking.rb   what needs saving; hard vs soft changes
    persistence.rb      loading, snapshots, area state, integrity report
    entity.rb room.rb item.rb mobile.rb character.rb area.rb ...
  accounts/             scrypt passwords (PBKDF2 upgraded on login), accounts, player files
  security/             hash workers, rate limits, bootstrap, watchdog/guards, Landlock sandbox
  storage/
    store.rb            transactional JSON store, read-your-writes
    transaction.rb  fallback_journal.rb  journal.rb  atomic_file.rb  writer.rb
    migrator.rb  fsck.rb  backup_manager.rb
  content/              DSL definitions, pack loader, pinning, script API, behaviour runner
content/<pack>/         trusted gameplay packs (Ruby DSL + optional seed areas)
bench/                  load.rb (capacity), load_driver.rb, sampler.rb (CPU profiler), profile.rb
contrib/                hardened systemd unit
data/                   runtime state (JSON), created on first boot
backups/                timestamped snapshots
```

### Main loop

Event-driven, with one thread that owns the world. Disk writes and backups run on a writer thread, password hashing in forked worker processes, and a watchdog thread interrupts runaway scripts. Their results come back through a completion queue that wakes the loop (see [docs/HARDENING.md](docs/HARDENING.md)).

Each iteration waits (epoll on Linux, `IO.select` elsewhere) until a socket is ready, a background job completes or the next scheduled task is due. It then accepts and reads clients, runs completion callbacks, runs at most one queued command per session (token-bucket rate limited), runs due tasks (snapshots, area resets, NPC behaviours) and sends prompts, with one write per connection. The helper threads never touch the world, so there are no world locks and no shared-state races.

The loop's cost follows activity, not the number of connections: connections and sessions mark themselves in an activity index when they have a line queued, output to send, a prompt due or have closed, and each phase visits only those. Idle players cost almost nothing per iteration ([docs/CAPACITY.md](docs/CAPACITY.md)).

### Fault isolation

A malfunctioning command or a disconnected player cannot crash the server or disconnect anyone else.

| Boundary | What happens on failure |
| --- | --- |
| Command execution | Error logged with an incident id; only that player sees a message. Also catches `SystemExit` and stack overflows. |
| Session input handlers | Same, for login, character creation, editors. |
| Per-connection I/O | Only that connection is closed. |
| Event handlers | Logged; remaining handlers still run. |
| Scheduled tasks | Logged; repeating tasks are cancelled after 5 consecutive failures. |
| NPC behaviours | Disabled for that NPC only after 5 failures; nested reactions are depth-capped. |
| Main loop | Logged and continued; 50 errors in 10 seconds triggers a controlled shutdown with a save. |
| Content packs | A broken pack is skipped (or aborts boot with `strict_content`); a failed hot reload keeps the old version. |

Each client also has its own limits: line length, queued lines (flood), output buffer (stalled readers are dropped), connections per host, login timeout and idle timeout.

### Persistence

**Durable acknowledgement.** Output describing a change is held until the snapshot containing it is on disk, so a crash can never undo something a player was told happened (`storage.durable_ack`). Only the players who received output about the change wait; everyone else's output flows on. If the data directory cannot be written, commits go to a **fallback journal** (`storage.fallback_dir`, ideally another disk) and are replayed into the data directory when it recovers, or at the next boot. If neither can be written, the default `hold` policy keeps the result held (the player is told it is pending) rather than acknowledging unsaved work; `storage release` lets an owner choose availability instead. NPCs and their inventories persist with their area.

**Consistent snapshots.** Ownership changes (get, drop, put, give, spawn, destroy) go through `World#transfer`, which is atomic in memory and marks both owners dirty. Every save writes all dirty owners in one journalled transaction stamped with a snapshot number. A crash can roll back to the last snapshot, but never duplicates or loses an item between two owners. Item transfers reach disk within `storage.snapshot_delay` (0.25 s). A character is only removed from the world after its save succeeded.


| File | Contents |
| --- | --- |
| `data/accounts/<name>.json` | Credentials (scrypt), role, character list |
| `data/players/<name>.json` | Character and nested inventory |
| `data/world/areas/<key>.json` | Rooms, exits, prototypes, resets, records (builder-authored) |
| `data/world/geography.json` | Zones, builder terrains, global records |
| `data/world/environment.json` | Game time offsets, weather, persistent conditions |
| `data/drafts/<area>.json`, `data/world/revisions/<area>/` | Drafts and revision history |
| `data/world/state/<area>.json` | Items lying in that area's rooms (snapshot-stamped) |
| `data/meta.json` | Data schema version and last snapshot number |
| `data/journal/wal.jsonl` | Write-ahead journal |
| `data/content.lock` | Approved content pack hashes (only after `--pin-content`) |
| `data-fallback/wal-fallback.jsonl` | Fallback journal, used only while the data directory is failing |

Every save is a **transaction** (journal format 3: checksummed headers, SHA-256 per payload, raw payload framing; schema migrations run at boot): payloads are serialised first (so a bad value aborts before anything is written), the whole transaction is journalled with CRC32 checksums and fsynced, then each file is replaced atomically (temp file, fsync, rename, directory fsync). On boot, committed but unapplied transactions are replayed and incomplete ones are discarded. Readers never see a half-written file.

**Crash recovery.** A lock file stops two servers sharing a data directory. A `.running` marker detects an unclean exit; the next boot snapshots the data (`*-pre-recovery`) before replaying the journal. Corrupt individual items are skipped and logged rather than blocking boot, and duplicate entity ids are reassigned.

**Backups** are taken on an interval and at shutdown, built in a hidden directory and renamed into place, then pruned to `backup_retention`.

### World model

0.9.0 makes the world act on its own: NPCs with minds decide what to do (sleep, eat, work, trade, socialize, investigate, gather, flee, ...) from needs, personality, memory and relationships, under bounded, event-driven budgets; players talk to them in branching dialogue; shops keep stock and money; levers, gates, furniture and structures have state, links, durability and repairs; resources deplete and regrow; conditions such as fire spread, decay and interact. **[docs/AUTONOMY.md](docs/AUTONOMY.md)** describes it. 0.8.0 made the legacy building commands draft-aware, adds geography drafts and revisions, runs shops, factions and quests in the engine, publishes large areas as background jobs, and gives NPCs their own pace and guaranteed-shortest paths. 0.7.0 added a geography above areas (universes, worlds, continents and regions by default), inherited environment attributes, rules and restrictions, terrain, conditional, secret, temporary, destructible and dynamic exits, time, seasons and weather, NPC routines, maps, and a draft-based building workflow. **[docs/WORLD_BUILDING.md](docs/WORLD_BUILDING.md)** describes all of it.

Every `Entity` has a unique id, name, description, keywords, flags and a JSON-safe `props` hash. **`props` is where content packs keep all gameplay data**; the engine only checks that values are JSON types.

- `Room`: exits (with door, closed, locked, hidden and key options), contents.
- `Item`: optional container with capacity; flags `container`, `closed`, `locked`, `no_take`, `ephemeral`.
- `Mobile` (NPC): named behaviours, inventory.
- `Character`: account owner, settings, inventory.
- `Area`: rooms, prototypes, resets and its builder list.
- `Prototype`: data template for spawning items and NPCs.

Builder references look like `area:key` (e.g. `sanctum:hall`). Runtime instances get generated ids (e.g. `i-mx8g6qjm0edb0`).

## Security model

- **Hardening:** scrypt hashing in worker processes, rate limits per IP and per account, owner bootstrap token, owner-only files, an audit log (`log/audit.log`), a watchdog, recursion limits and circuit breakers. Details are in [docs/HARDENING.md](docs/HARDENING.md).
- **Roles:** `player` (play), `builder` (build, only in areas listing them), `admin` (build anywhere, administration), `owner` (also hot-reloads content and grants any role). Admins can only manage roles below their own.
- **Kernel sandbox:** on Linux 5.13+ the whole server process (and its helpers) runs under a Landlock filesystem sandbox: it can write only its data, log, backup and fallback directories, read only Ruby, system libraries, `/etc` and its own files, and execute nothing but the Ruby interpreter (for copyover). Content code that tries to read keys or other users' files gets `EACCES` (`security.landlock`).
- **Content pinning:** `bin/yamimud --pin-content` records SHA-256 hashes of the approved content packs; afterwards boot, `reload` and copyover refuse changed code until the operator approves it again (`game.content_pinning`).
- **No in-game code execution.** There is no `eval` command. Builders work only with data: text, flags, JSON property values and *names* of behaviours that trusted developers defined. Executable Ruby enters only through content pack files on disk, loaded by the operator. Content packs are therefore trusted code: the sandbox limits what they can reach outside the game, not what they can do inside it (Ruby cannot isolate code in-process).
- **World Building Studio:** off by default and loopback-only unless explicitly allowed. It uses the same login path and rate limits as Telnet, with HttpOnly SameSite=Strict session cookies, a CSRF token and an origin check on every change, and a strict Content Security Policy. Static files come from a fixed whitelist. Every request is authorized on the server with the same per-area and per-zone rules as the commands, so there is no cross-universe access. Every write is audited, and no Ruby is executed. Details are in [docs/STUDIO.md](docs/STUDIO.md#security).
- Pack names and `include_file` paths are confined to the content directory. Storage paths are confined to the data directory.
- Config is loaded with `YAML.safe_load` (no objects, no aliases). JSON is parsed without object creation.
- Passwords use scrypt (memory-hard) with a per-user salt and constant-time comparison, hashed in worker processes; older PBKDF2 hashes are upgraded at the next login. Login responses take similar time whether or not the account exists. Clients hide password input via Telnet ECHO. Login attempts are limited.
- Player input is stripped of control characters and escape sequences before any handler sees it. Players can use colour tags but not MXP link tags, so they can't plant clickable commands in chat.
- TLS 1.2 minimum by default. Telnet subnegotiation buffers, GMCP JSON nesting, MSDP nesting and NEW-ENVIRON variable counts are all bounded.

## Content packs and the DSL

Enable packs in config (`game.content_packs`). A pack is `content/<name>/pack.rb`, evaluated with a `PackContext` as `self`. Everything a pack declares is staged and registered only if the whole pack evaluates, so a pack can be hot-reloaded (`reload <pack>`) and unloaded cleanly.

```ruby
# Generic definitions: the engine stores them, your game gives them meaning.
race :elf do
  name "Elf"
  traits :night_vision
  modifiers agility: 2
  on_apply { |character| character[:race] = "elf" }   # hook
end
define_kind :spell                                     # invent new kinds
spell(:spark) { cost 3 }

# NPC behaviour, attached by builders by name.
behavior :greeter do
  on(:actor_entered) { |npc, event, api| api.say(npc, "Welcome!") }
  every(60, jitter: 20) { |npc, api| api.wander(npc) }
end

# Extra character-creation steps after the name prompt.
chargen_step :choose_race, order: 10 do
  prompt { |session, char| "Choose a race: " }
  handle { |session, char, input| char[:race] = input; true }   # or return an error String
end

command("score", help: "Your sheet.") { |ctx| ctx.reply("Race: #{ctx.actor[:race]}") }
on(:before_move) { |e| e.cancel!("Not now.") if e[:actor][:rooted] }
channel :newbie
help_topic :rules, "Be kind."
every(600) { |api| api.announce("The wind howls.") }
include_file "skills.rb"
```

Built-in kinds are `race`, `character_class`, `trait`, `skill`, `ability`, `transformation`, `quest`, `behavior`, `chargen_step` and `help_topic`. They are only names. World-building kinds (0.7.0) are `terrain`, `climate`, `calendar`, `room_flag`, `exit_condition`, `exit_resolver`, `movement_rule`, `generator`, `world_action` and `record_type`; 0.9.0 adds `personality`, `need`, `activity`, `occupation`, `dialogue`, `mechanism`, `resource` and `condition_type` ([docs/AUTONOMY.md](docs/AUTONOMY.md#9-content-pack-dsl-and-api)); see [docs/WORLD_BUILDING.md](docs/WORLD_BUILDING.md#11-content-pack-dsl-reference). The bundled `worldkit` pack defines generic, setting-neutral terrains, a calendar and climates. `examples/dsl_reference.rb` is a complete, loadable tour, including the full list of engine events. Hooks receive a `ScriptAPI` (`say`, `emote`, `move`, `wander`, `tell`, `broadcast`, `spawn`, `destroy`, `after`, `every`, ...) as a stable facade over engine internals.

Packs may also ship seed areas in `content/<pack>/world/*.json`. These are copied into the data directory once, then builders can edit them online.

### Multiple universes

Since 0.7.0 one server can host several independent universes: each is a top-level zone with its own worlds, calendar, climates, rules and map coordinate space (see [docs/WORLD_BUILDING.md](docs/WORLD_BUILDING.md)). For complete isolation (separate accounts and data) a universe can still be its own config file with its own `data_dir`, `backup_dir`, `content_packs` and `start_room`, run from the same checkout with `--config` on its own port.

## Commands

**Anyone logged in:** `bootstrap <token>` (claim ownership of a fresh server).

**Players:** `look`/`l`, `examine`, `exits`, `inventory`/`i`, directions (`n`, `ne`, `u`, ...), `go <exit>`, `open`/`close`/`lock`/`unlock`, `get [all|all.x] [from y]`, `drop`, `put x in y`, `give x to y`, `say`/`'`, `emote`/`:`, `tell`, `reply`, `chat`, `channels`, `who`, `help`, `commands`, `color [auto|16|256|truecolor|off]`, `client`, `password`, `save`, `uptime`, `quit`.

**Players (0.7.0):** `map [radius|floor ±n]`, `time`, `weather`, `search`.

**Players (0.9.0):** `talk` with numbered dialogue choices and `bye`; `pull`, `push`, `turn`, `press`, `use`, `operate <object> <action>`; `sit`, `rest`, `stand`; `repair`/`rebuild`; `gather`/`harvest`. **Builders (0.9.0):** `mind`, `mech`, `shopstate`, `envcond`, `simstat`; `medit ... set mind|dialogue`, `oedit ... set mechanism|resource`, `recedit dialogue|condition_type`.

**Players (0.11.0, with statistics):** `stats [statistic | compact | table]` (configurable name). **Builders/admins (0.11.0):** `rpgstat <who> [statistic] | base | progress | mod | unmod | reset | omit | restore | defs`; `medit ... set stats {...}`.

**Players (0.12.0, with resources):** `resources [resource]` (aliases `vitals`, `res`; configurable), and resource values or bars in the prompt (`rpg.prompt`). **Builders/admins (0.12.0):** `rpgres <who> [resource] | set | consume | restore | max | progress | mod | unmod | reset | omit | give`; `medit ... set resources {...}`. Admins may use `rpgstat` and `rpgres` on players who are not in the game (their save file, locked against logins, never written over a changed file).

**Players (0.13.0, with equipment):** `equipment` (`eq`), `wear`/`wield`/`hold`, `remove`, `inspect`, `compare`, `sets`, `craft` (`craft cancel`), `recipes` (`recipes learn <item>`), `crafting`, `repair`, `salvage`, `enhance`, `socket`, `detach`, `appraise`, `split`. `get`/`drop`/`put`/`give` take a number for part of a stack (`drop 5 ingot`). **Staff (0.13.0):** `gear <who|item> [give | unequip | durability | repair | bind | unbind | learn | forget | cancel | loot]`, audited; admins may also change players who are not in the game (their save file, locked and compare-and-swap); `gear unique [proto [release]]` for world-unique items. See [docs/EQUIPMENT.md](docs/EQUIPMENT.md).

**Players (0.14.0, with combat):** `attack`/`kill`/`k`, `target`, `assist`, `defend`/`stance`, `block`, `parry`, `dodge`, `counter`, `grapple`, `escape`, `approach`, `retreat`, `flee`, `disengage`, `scan`, `aim`, `shoot`, `fire`, `throw`, `load`, `takecover`, `surrender`, `perform <action>`, `combat [history|actions|mode]`, `consider`, `injuries`, `duel`, `spar` (names configurable). **Staff (0.14.0):** `combatadmin [engagements | show | log | peace | mode | injure | heal | state | stats | sim]`, audited. See [docs/COMBAT.md](docs/COMBAT.md).

**Players (0.15.0, with vehicles):** `mount`/`ride`, `board`, `pilot`/`drive`, `dismount`/`disembark`/`exit`, `eject`, `start`, `powerdown`, `accelerate`, `brake`, `steer` (or a plain direction at the controls), `navigate`/`autopilot`, `dock`, `undock`, `land`, `takeoff`, `sensors`, `lockon`, `gun`, `ram`, `vehicle [status | history | mode | move | list | buy | rent | sell | share | revoke | transfer | register | repair | salvage | shutdown]`, `crew`, `cargo`, `refuel`, `recharge`, `install`, `uninstall`, `components`, `diagnostics`, `power`, `tow`, `park`, `tame`, `feed`, `order`, `remote`, `construct`. **Staff (0.15.0):** `vehicleadmin`/`vadmin [list | show | spawn | owner | repair | wreck | destroy | power | stats]`, audited. See [docs/VEHICLES.md](docs/VEHICLES.md#players-commands).

**Players (0.8.0):** `list`, `buy <item|n> [qty]`, `sell <item>`, `value <item>`, `balance`, `reputation`, `talk <npc>`, `quest [list|info|accept|complete|abandon]`. Admins: `grant <player> <amount> [currency]`, `repset <player> <faction> <value>`.

**Builders:** `alist`, `aset`, `asave`, `rlist`, `rcreate`, `dig`, `link`, `unlink`, `rset` (`rset desc` opens a line editor), `eset`, `pcreate`, `pset`, `plist`, `pshow`, `spawn`, `purge`, `reset list|add|del|run`, `goto`, `stat`, `buildnet`. Since 0.8.0 the editing commands among these edit the builder's draft while they work on one.

**World building (0.7.0):**
- zones: `zcreate`, `zedit`, `zlist`, `zdelete`;
- editors (menu or `set <field> <value>`): `aedit`, `redit`, `xedit`, `medit`, `oedit`, `tedit`, `sedit`, `qedit`, `fedit`, `eedit`, `recedit`, `reclist`;
- drafts and history: `draft start|use|goto|stop|list|show|diff|validate|publish|discard|map`, `revision list|show|diff|save|rollback` (also with `geography` in place of an area, 0.8.0);
- reuse: `template`, `clone`, `bulk`, `generate`;
- maps and environment: `map area`, `envinfo`, `envset`, `wevent`.

**Admins:** `metrics [json]`, `integrity`, `storage [release]`, `tls [status|reload]`, `copyover`/`hotboot`, `acreate`, `users` (with client and TLS info), `transfer`, `setrole`, `kick`, `ban`/`unban`, `announce`, `shutdown [secs|now|cancel]`, `saveall`, `backup`, `adminnet`. **Owner:** `reload <pack>`.

Commands resolve by exact name, then alias, then unambiguous prefix by priority. They are filtered by role, so players never see staff commands at all.

## Testing

```sh
rake test               # everything (~235 s): 523 runs, 8406 assertions, no warnings (also with RUBYOPT=-W2)
YAMIMUD_TEST_SELECTOR=select rake test   # same suite on the IO.select fallback reactor
rake test:unit          # subsystems in isolation
rake test:integration   # real TCP clients against a live engine
```

Protocol tests use a scripted client that behaves like Mudlet: it answers negotiation, cycles MTTS, decompresses MCCP2 and collects GMCP, MSDP and MSSP. They cover negotiation, every GMCP message, GMCP auto-login, MSDP reporting, MSSP over Telnet and plain text, TLS sessions and garbage handshakes, and malformed GMCP/MSDP payloads. Copyover tests run the real launcher as a child process. They check that a Mudlet-style client, a plain client and a not-yet-logged-in client survive a hot reboot with new code loaded and MCCP renegotiated, that a TLS player reconnects to their link-dead character, that a broken content pack aborts the copyover safely, and that nothing is logged as an error.

Vehicles (docs/VEHICLES.md#tests) are tested at unit level (every required property of the milestone), over Telnet/GMCP and through the Studio. Combat (docs/COMBAT.md#tests) is tested at unit level (including property, fault-injection and stress tests and the controller/combatant separation), over Telnet/GMCP, through the Studio, and with the real launcher (SIGKILL recovery, copyover). Resources (docs/RESOURCES.md#tests) are tested at unit level, over Telnet/GMCP/MSDP, through the Studio, offline, and with the real launcher (SIGKILL recovery, copyover). Statistics (docs/RPG.md#tests) are tested at unit level, over Telnet/GMCP/MSDP, through the Studio, and with the real launcher (SIGKILL recovery, copyover). The World Building Studio is tested over real HTTP: authentication, CSRF, authorization across universes, draft isolation, concurrent editing, undo/redo, publishing, rollback and the background paths ([docs/STUDIO.md](docs/STUDIO.md#testing)). Other integration tests cover account and character creation, multi-player communication, doors, containers, online building that survives a restart, crashing commands (exceptions, `exit`, stack overflow) not affecting other players, garbage, flood and oversized input, abrupt disconnects, link-dead and reconnect, session takeover, login lockout, permission enforcement, kick and ban, graceful shutdown, journal crash recovery and the data-directory lock.

## Extending the engine

- New built-in command sets: a module with `register(registry)`, added in `Engine#register_core`.
- Protocol data for clients: `msdp_variable` and `api.gmcp` in content packs; engine-level messages live in `engine/protocol_support.rb`.
- New persistent entity types: subclass `Entity`, implement `self.kind`, `to_h` and `self.from_h`.
- Engine events are the main seam. Prefer publishing an event over hard-coding gameplay rules.

Not yet included: MSP over Telnet option 90 (sound is supported through GMCP Client.Media), and MCCP3 (client-to-server compression).
