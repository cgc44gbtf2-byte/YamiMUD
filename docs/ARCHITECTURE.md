# Architecture

How the engine is put together: source layout, the main loop, fault isolation, persistence and the world model. Hardening details are in [HARDENING.md](HARDENING.md).

## Source layout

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

## Main loop

Event-driven, with one thread that owns the world. Disk writes and backups run on a writer thread, password hashing in forked worker processes, and a watchdog thread interrupts runaway scripts. Their results come back through a completion queue that wakes the loop (see [docs/HARDENING.md](HARDENING.md)).

Each iteration waits (epoll on Linux, `IO.select` elsewhere) until a socket is ready, a background job completes or the next scheduled task is due. It then accepts and reads clients, runs completion callbacks, runs at most one queued command per session (token-bucket rate limited), runs due tasks (snapshots, area resets, NPC behaviours) and sends prompts, with one write per connection. The helper threads never touch the world, so there are no world locks and no shared-state races.

The loop's cost follows activity, not the number of connections: connections and sessions mark themselves in an activity index when they have a line queued, output to send, a prompt due or have closed, and each phase visits only those. Idle players cost almost nothing per iteration ([docs/CAPACITY.md](CAPACITY.md)).

## Fault isolation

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

## Persistence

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

## World model

0.9.0 makes the world act on its own: NPCs with minds decide what to do (sleep, eat, work, trade, socialize, investigate, gather, flee, ...) from needs, personality, memory and relationships, under bounded, event-driven budgets; players talk to them in branching dialogue; shops keep stock and money; levers, gates, furniture and structures have state, links, durability and repairs; resources deplete and regrow; conditions such as fire spread, decay and interact. **[docs/AUTONOMY.md](AUTONOMY.md)** describes it. 0.8.0 made the legacy building commands draft-aware, adds geography drafts and revisions, runs shops, factions and quests in the engine, publishes large areas as background jobs, and gives NPCs their own pace and guaranteed-shortest paths. 0.7.0 added a geography above areas (universes, worlds, continents and regions by default), inherited environment attributes, rules and restrictions, terrain, conditional, secret, temporary, destructible and dynamic exits, time, seasons and weather, NPC routines, maps, and a draft-based building workflow. **[docs/WORLD_BUILDING.md](WORLD_BUILDING.md)** describes all of it.

Every `Entity` has a unique id, name, description, keywords, flags and a JSON-safe `props` hash. **`props` is where content packs keep all gameplay data**; the engine only checks that values are JSON types.

- `Room`: exits (with door, closed, locked, hidden and key options), contents.
- `Item`: optional container with capacity; flags `container`, `closed`, `locked`, `no_take`, `ephemeral`.
- `Mobile` (NPC): named behaviours, inventory.
- `Character`: account owner, settings, inventory.
- `Area`: rooms, prototypes, resets and its builder list.
- `Prototype`: data template for spawning items and NPCs.

Builder references look like `area:key` (e.g. `sanctum:hall`). Runtime instances get generated ids (e.g. `i-mx8g6qjm0edb0`).
