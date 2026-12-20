# YamiMUD Milestone 2: Engine Hardening Report

Version 0.3.0, plus the 0.4.0 follow-up that resolved its remaining limitations and the 0.5.0 follow-up that addressed the remaining architectural concerns (last two sections). No gameplay systems were added (no races, classes, statistics, combat or progression). The engine is still pure Ruby with the standard library only, flat-file JSON persistence and the native Ruby content DSL.

## Summary

| Area | Before | After |
| --- | --- | --- |
| Item ownership on crash | Player files and world state saved at different times; crash could duplicate or lose items; duplicate ids were renumbered (silent duplication) | Consistent snapshots: all changed owners written in one journalled transaction, stamped with a sequence number; newest copy wins on load; verified with repeated `kill -9` |
| Failed saves | Character removed anyway; "saved" always reported | Character stays in the world, player and staff told, retried with back-off; success reported only after a durable write |
| First owner | First account to connect became owner | One-time bootstrap token or offline `--create-owner`; dev shortcut only on loopback |
| Content reload | Failure after unloading lost the pack | Validate, swap, and restore the previous version on any registration failure |
| Journal | Partial records possible after disk-full; corruption silently discarded; no payload checksums | Rollback of failed appends, SHA-256 per payload, corrupt journals quarantined, raw payload framing, schema migrations |
| Loop stalls | Autosave 143–168 ms, every login 46 ms, backups on the loop | Autosave 33 ms, incremental snapshot 1.1 ms, login hashing 0.1 ms, backups 0 ms of loop time |
| Script safety | `exit` in a hook/timer/behaviour killed the server; unbounded event recursion; no runaway protection | All boundaries contain `exit` and timeouts; recursion limits; circuit breakers; watchdog |
| Security | Per-connection login limit only; PBKDF2 120k; files 0640 | IP and account rate limits with back-off, connection rate limit, scrypt, owner-only files, audit log, optional TLS-only login, `wss://` |
| Observability | Logs only | Metrics (loop latency by phase and CPU, connections, queues, storage, memory, GC), `metrics` and `integrity` commands, `log/metrics.json` |
| Web clients | None | WebSocket listener (mudstandards.org subprotocols), `wss://`, built-in browser client |
| Tests | 94 runs / 236 assertions (124 / 401 after the protocol milestone) | **179 runs / 663 assertions**, all passing, including fault-injection, crash and stress tests |

## Architecture changes

### Threads and processes

The game loop is still the only thread that reads or changes the world. Three kinds of helpers were added:

- **Writer thread** (`storage/writer.rb`). It performs journalled commits, backups and metric dumps strictly in submission order. Serialisation stays on the game loop, so every snapshot captures one consistent moment. Disk I/O and fsync move off the loop.
- **Hash worker processes** (`security/hash_pool.rb`). Measurement showed OpenSSL's scrypt and PBKDF2 hold Ruby's global lock: another thread made zero progress during a hash. A thread pool would not help, so two worker processes are forked at boot, before any listener or data file is opened. A feeder thread per worker talks to it over pipes, which releases the lock. Dead workers are replaced, and the request is retried.
- **Watchdog thread** (`security/guard.rb`). It interrupts runaway content code and reports game-loop stalls.

Background results return through `Completions`, a queue plus a self-pipe that wakes `IO.select`. Callbacks, and therefore all world mutations, run on the loop thread. A session waiting on a background result is marked `busy`: its further input stays queued and no prompt is printed.

### Persistence model: consistent snapshots

- Every change to persisted ownership marks its owner dirty: a character, or an area's state (rooms with items), tracked down to the room. Moves mark both the old and the new owner.
- A **snapshot** writes every dirty owner plus `meta.json` in **one** journalled transaction. Each file carries the same increasing `snapshot` number. Files on disk therefore always describe a single moment: a crash can roll the world back to the last snapshot, but cannot duplicate or lose an item between two owners.
- `World#transfer` is the atomic ownership API used by get, drop, put and give. It validates, moves with rollback on any exception, detaches the item from its reset, marks owners dirty, publishes `:transferred` and schedules a group-commit snapshot (`storage.snapshot_delay`, default 0.25 s).
- Autosave is a full snapshot. Quit, link-death and `save` are incremental snapshots that always include everything dirty, never a partial view.
- World state moved from one `world/state.json` to `world/state/<area>.json`. Unchanged rooms reuse cached JSON fragments, so an incremental snapshot costs about 1 ms however large the area is. Full snapshots recompute everything.
- On load, a duplicate id (possible only from hand edits or restored files) keeps the copy from the newest snapshot and removes the other; it is logged and counted. The old renumber-on-conflict behaviour, which created a second item, is no longer used.

### Write-ahead journal (format 3)

- Each record is `crc32 \t JSON header \n`, followed for writes by the raw payload bytes and a newline. The header carries the payload length and SHA-256. Payloads are not JSON-escaped, which keeps the writer thread's CPU use low. Format 2 records are still read.
- A failed append truncates the journal back to its previous length, so a partial record can never sit in the middle.
- Recovery replays committed-but-unapplied transactions after verifying each payload's checksum (a mismatch skips that transaction). A torn final record is ignored as normal. Corruption anywhere else copies the journal to `journal/corrupt-*.jsonl`, and only the intact prefix is trusted.
- `AtomicFile` keeps the previous version of every file as `.name.prev` (a hard link, costing no copy). A data file that fails to parse falls back to it.
- **Read your writes:** queued writes are visible to reads immediately, so a player who quits and logs straight back in never sees a stale file.

### Schema migrations

`storage/migrator.rb` records the data layout version in `data/meta.json`. On boot, pending steps run in order, each as one transaction, after a `pre-migration` backup. Data from a newer engine is refused, so a downgrade can never corrupt it. Migration 1 → 2 splits the legacy `world/state.json` per area.

### Content packs

`Loader#reload` and `Loader#check` (copyover preflight) evaluate the new files into an unregistered context and validate everything against the live registries:
- unknown kinds and duplicate definitions, inside the pack or against other packs;
- command names, owners and options;
- channel, MSDP variable and hook conflicts;
- timer intervals.

They then swap. If registration still fails (for example a fault injected during `apply`), the partial new version is unregistered and the previous version is re-registered.

### Script safeguards

- Every content entry point is a guarded section: commands, event handlers, timers, NPC behaviours, MSDP variables and session input handlers. Each catches `StandardError`, `ScriptError`, `SystemStackError`, `SystemExit` and `ScriptTimeout`.
- *(0.27.0)* Anything else content raises (a bare `Exception`, `Interrupt` or another `SignalException`, `NoMemoryError`, `SecurityError`) is turned into `ContentFailure` (a `StandardError`) by `Guard.section` itself, so every boundary contains it. Before, it passed them all and the game loop's own rescue, and stopped the server. The engine traps INT and TERM itself, so inside content these come from code, not signals.
- *(0.27.0)* The OS restrictions also cover `Signal.trap` (content could replace the engine's shutdown handlers), `Thread#kill`/`exit`/`terminate` (the loop thread, or the watchdog's, which would lift every time limit) and `Thread#raise` on another thread.
- `ScriptTimeout` deliberately does not inherit from `StandardError`, so a script's own `rescue => e` cannot swallow it.
- **Watchdog:** a guarded section running longer than `scripts.watchdog_seconds` (default 10) is interrupted, and interrupted again if it stays stuck. Loop stalls longer than `scripts.stall_warning` are logged.
- **Event bus:** nested publish depth is capped at 32, and re-entry of the same event at 8. A handler that fails 10 times in a row is unsubscribed.
- Scheduled tasks and behaviours keep their existing circuit breakers (5 failures).
- Players and builders still cannot run Ruby. Builders work only with data and the names of behaviours that developers defined.

### Security

- **Passwords:** scrypt (N=32768, r=8, p=1) by default. PBKDF2 hashes still verify and are upgraded on the next login. Absurd stored costs and passwords over 256 bytes are refused. Unknown accounts are checked against a real dummy hash so responses take the same time.
- **Rate limits (in memory, survive reconnects):**
  - new connections per IP per minute;
  - failed logins per IP (a block after 10 in 10 minutes);
  - consecutive failures per account (a temporary lock starting at 30 s and doubling up to an hour).

  Messages never reveal which limit applied.
- **Owner bootstrap:** while no owner exists, a one-time token is generated. Only its SHA-256 is stored in `data/bootstrap.json`; the plaintext goes to the console/log and `data/bootstrap_token` (0600). `bootstrap <token>` in game claims ownership, limited to 3 tries per session and audited. `bin/yamimud --create-owner NAME` and `--set-role ACCOUNT=ROLE` work offline and refuse to run while the server holds the lock. `security.dev_first_account_owner` still exists for development, but config validation rejects it unless every listener binds to loopback.
- **Filesystem:** umask 077, data directory 0700, files and lock 0600, and existing loose permissions tightened at boot.
- **Audit log** (`log/audit.log`): role changes, bans, kicks, bootstrap attempts, account creation with elevated roles, copyover, reload and shutdown.
- **Encryption:** TLS (from milestone 1.5), plus `wss://` on the WebSocket listener, plus optional `security.allow_plaintext_login: false` to require encrypted logins.

### WebSocket listener

`net/websocket.rb` implements RFC 6455:
- handshake with a request-size limit;
- mandatory client masking and reserved-bit checks;
- control-frame rules, fragmentation rules, and frame and message size limits;
- UTF-8 validation of text frames;
- close and ping handling;
- an Origin allowlist and a handshake deadline;
- X-Forwarded-For only from configured trusted proxies.

Subprotocols follow the mudstandards.org proposal (<https://mudstandards.org/websocket/>):
- `telnet.mudstandards.org` / `telnet`: the full Telnet stream in binary frames, so GMCP, MSDP, MCCP and the rest work unchanged;
- `gmcp.mudstandards.org`: binary ANSI text plus GMCP in text frames;
- `terminal.mudstandards.org`;
- no subprotocol: plain text frames.

MSSP advertises `WEBSOCKET` and `WEBSOCKET_SUBPROTOCOLS`. A plain GET serves `public/webclient.html`, a small browser client that renders 16, 256 and 24-bit colour, masks password input through the `Yami.Input` GMCP hint and shows `Room.Info`. Text is always inserted as text, never as HTML. Plain `ws://` connections survive copyover; `wss://` and TLS connections cannot.

### Metrics

`Metrics` provides thread-safe counters, sampled gauges and latency histograms. The engine records:
- **latency:** loop iteration time and per-phase time (completions, input, tasks, prompts), loop CPU time and GC time, command latency, storage commit latency, writer queue wait, hash latency;
- **counts:** commands executed and failed, logins, auth failures and blocks, snapshots ok/failed, script errors and timeouts, recursion blocks, slow iterations, duplicates suppressed;
- **current values:** connections by listener, sessions by state, queued input, characters, entities, NPCs, scheduled tasks, writer and hash queues, journal size, storage degraded flag, RSS memory and GC statistics.

Admins see them with `metrics` (or `metrics json`). They are also dumped to `log/metrics.json` every `metrics.interval` seconds and at shutdown. Iterations over 50 ms log a warning with the phase breakdown, CPU time and GC time. `integrity` checks world invariants: single ownership, consistent containers, unique ids.

## Defects identified and fixed

| # | Defect | Impact | Fix |
| --- | --- | --- | --- |
| 1 | Duplicate ids on load were renumbered (`on_conflict: :reid`) | A crash between a player save and a world save turned one item into two | Newest-snapshot-wins dedupe; renumbering kept only as an unused API option |
| 2 | Player files saved on quit/link-death, world state only on autosave | Items moved between them could be duplicated or lost after a crash | Consistent snapshots, group commit after transfers |
| 3 | `remove_character` extracted the character even when the save failed; `quit` and `save` always reported success | Silent loss of progress | Save first, extract only after a durable write, retry with back-off, truthful messages, staff alerts |
| 4 | First account became owner | Anyone reaching a fresh public server first owned it | Bootstrap token / offline creation; dev shortcut restricted to loopback |
| 5 | Reload unloaded the old pack before registration could fail | A bad reload left the game without its content | Validation plus restore of the previous version |
| 6 | A failed journal append could leave a partial record that later appends followed | Mid-file corruption, so valid later transactions were discarded | Truncate back on failure |
| 7 | A corrupt journal was silently truncated | Evidence destroyed | Quarantine copy plus problem report |
| 8 | No payload checksums in the journal | Replaying damaged data | SHA-256 per payload, verified on replay |
| 9 | `exit` in an event handler, timer or behaviour terminated the server | One script bug stopped the game | `SystemExit` contained at every boundary |
| 10 | Event handlers re-publishing their own event recursed until the stack overflowed | Error storms | Depth and re-entry limits; circuit breaker |
| 11 | No protection against infinite loops in content | Hung server | Watchdog plus `ScriptTimeout` |
| 12 | Login limits applied per connection only | Unlimited password guessing by reconnecting | IP and account limits, connection rate limit |
| 13 | Files created 0640, directories with the default umask | Password hashes readable by the group | 0600/0700, umask 077, tightening at boot |
| 14 | PBKDF2 at 120k iterations, below current guidance | Weaker offline resistance | scrypt with transparent upgrade |
| 15 | `Entity#move_to` not exception-safe | An item could end up nowhere | Rollback to the original location |
| 16 | Whole-world `state.json` rewritten on every save | Save cost grew with world size | Per-area files plus per-room fragment cache |
| 17 | Autosave, backups and password hashing on the loop | Every player froze for 46–170 ms | Writer thread, worker processes, incremental snapshots |
| 18 | Shipped config had `first_account_owner: true` with a public bind | Insecure default | Removed; validation rejects it |

Two more defects were introduced during this milestone and caught by its new tests before release:
- An async transaction helper reused one block as both the transaction body and the completion callback, so a stale account save overwrote a newly created character.
- A malformed `Sec-WebSocket-Key` raised an exception instead of returning a 400.

## Measurements

`ruby bench/profile.rb` uses a synthetic world: 500 rooms, 2,000 floor items, 100 online characters with 30 items each (about 2.2 MB of JSON), on this 2-vCPU sandbox.

| Operation (game-loop blocking time) | Before | After |
| --- | --- | --- |
| Autosave (full) | 143–168 ms | 33 ms (serialisation only; writes on the writer thread) |
| Snapshot after an item transfer | n/a (no per-transfer persistence) | 1.1 ms |
| Backup snapshot | 9 ms (grows with data size) | 0 ms (writer thread) |
| Login / account creation password hash | 46 ms (PBKDF2 120k) | 0.1 ms (scrypt N=32768 in workers; about 96 ms if run inline) |
| Synchronous full save (shutdown, copyover, `saveall`) | 143–168 ms | about 110 ms |

**Stress test:** 30 simultaneous players, each creating an account and character and then issuing 20 commands, with the load generator on the same 2-vCPU host.
- Command latency: p50 0.3 ms, p99 1.3 ms.
- Loop CPU time per iteration: p99 about 20 ms.
- Loop wall-clock time: p95 between 18 and 64 ms across repeated runs. The slow iterations spent only 9–11 ms of CPU and were waiting for a core shared with the load generator, so the test asserts a strict CPU bound (p99 < 50 ms) and treats wall-clock time only as a stall detector (p95 < 150 ms).

## Test results

179 runs, 663 assertions, 0 failures and 0 errors, on three consecutive runs (about 32 s). The 124 tests / 401 assertions that existed before this milestone all still pass unchanged.

Test infrastructure changed in only one way: the shared test config now enables the loopback-only `dev_first_account_owner` shortcut and cheap scrypt parameters, because "first account is owner" is no longer the default.

| Suite | Runs | Assertions | Focus |
| --- | --- | --- | --- |
| unit/test_hardening_storage | 11 | 48 | disk-full appends, failures between file writes, corrupt and torn journals, checksum mismatches, `.prev` fallback, async writer ordering and read-your-writes, migrations, permissions |
| unit/test_hardening_world | 7 | 40 | transfer rollback, capacity, dirty tracking, crash part-way through a snapshot, newest-snapshot-wins, integrity checks |
| unit/test_hardening_security | 10 | 50 | scrypt/PBKDF2 and rehash, worker processes and worker death, rate limits, bootstrap tokens, loopback-only dev option, watchdog, event recursion, circuit breakers, metrics |
| unit/test_websocket | 10 | 56 | handshake, subprotocols, origins, the served client, fragmentation, every close code (1002/1007/1009) |
| integration/test_hardening | 14 | 45 | quit/save with a failing disk, link-dead retries, reload rollback and validation, bootstrap flow, lockout across reconnects, TLS-only login, WebSocket gameplay in every mode including `wss://`, WebSocket protocol abuse, telnet fuzzing from 8 clients, item conservation with 7 concurrent players, metrics/integrity commands |
| integration/test_crash | 3 | 23 | three rounds of `kill -9` during concurrent item shuffling with every item exactly once on disk afterwards, a torn journal after a kill, 30-player stress |
| Pre-existing suites | 124 | 401 | unchanged |

## Limitations resolved in 0.4.0

Every limitation listed at the end of milestone 2 was addressed. The table below says how, and what (if anything) is inherent and therefore remains.

| Former limitation | Resolution | Tests |
| --- | --- | --- |
| **Rollback window:** a crash lost changes since the last snapshot | **Durable acknowledgement** (`storage.durable_ack`, on by default). Each loop iteration that makes a hard change (items, props, flags, fields, area definitions) starts a snapshot, or queues one behind the snapshot in flight, and holds *all* output produced so far until that snapshot is on disk. Players never see the result of a change the server could forget in a crash. Actors changing rooms is a soft change, saved with the next snapshot without holding output (losing a position in a crash is harmless). If storage fails, output is released with a staff alert and commits retry with back-off (1–30 s), so the game never freezes. Measured cost: one journalled write per mutating iteration, a few milliseconds of extra latency on mutating commands only. | unit `test_output_barrier_holds_until_released`; integration `test_acknowledged_changes_are_already_on_disk` (the reply arrives only after the write, and the file already holds the item when it does), `test_failing_storage_does_not_freeze_output` |
| **NPC inventories not persisted** | NPCs are saved with their area's state (state format 3: `{"items": [...], "npcs": [...]}` per room), including inventory, props and reset tags, so resets don't double-spawn them. NPCs flagged `ephemeral` opt out. Format-2 files still load; schema 3 stops older engines from misreading the new files. | `test_npcs_and_their_inventories_persist_and_resets_do_not_double_spawn`, `test_format_2_state_files_still_load`, `test_npc_inventory_survives_restart` |
| **Direct field edits outside dirty tracking** | Persisted attributes (name, description, keywords, last_login, item proto/capacity/key, NPC behaviours/home) mark their owner dirty when assigned. Prop values, settings, flags and keyword/behaviour lists are deep-frozen, so in-place mutation (`entity[:list] << x`) raises `FrozenError` instead of silently going unsaved; reassigning saves. | `test_field_edits_mark_owner_dirty_and_props_are_frozen` |
| **Watchdog `Thread#raise` could interrupt engine code** | **Safe points.** The loop runs with `ScriptTimeout` deferred (`Thread.handle_interrupt :never`). Guarded content sections enable it, and every engine operation content can call (listed in `security/critical_sections.rb`: moves, transfers, spawn/destroy, snapshots, storage submission, output buffering, scheduling, registrations, reloads) defers it again. A timeout is delivered only after the operation completes. Interrupts that arrive after their section ended are discarded rather than hitting the next script. | `test_timeout_never_interrupts_a_critical_engine_operation`, `test_stale_interrupt_does_not_hit_the_next_section`, integration `spin` command |
| **Content contained, not sandboxed** | Added per-section **allocation** (`scripts.max_allocations`) and **memory-growth** (`scripts.max_memory_mb`) budgets, and **OS restrictions** (`scripts.restrict_os`): shell commands, backticks, exec, fork, spawn, popen, pipe-open, kill, exit!, abort, trap, syscall and `Thread.new` raise `ContentSecurityError` inside content sections; engine code opts in with `Guard.privileged`. *Inherent:* Ruby cannot sandbox hostile code in-process (it could still read files or monkey-patch), so content packs remain trusted code, now with guard rails against accidents and obvious abuse. | `test_allocation_budget`, `test_os_restrictions_only_inside_content_sections`, `test_content_cannot_shell_out_but_server_continues` |
| **Synchronous full saves (shutdown, copyover, `saveall`/`asave`)** | `saveall`, `asave` and `backup` are asynchronous and reply truthfully when the write completes or fails. Shutdown and copyover write only dirty owners: complete dirty tracking makes a full rewrite redundant, and durable acknowledgement leaves little dirty, so the pause is normally a few milliseconds. | `test_admin_saves_are_asynchronous_and_truthful` |
| **Encrypted connections dropped by copyover** | **TLS front process** (`tls.front`, default on). A helper process forked at first boot (before the data lock) owns the TLS and `wss://` listeners and terminates TLS. For each client it passes one end of a Unix socket pair to the engine over a control socket (SCM_RIGHTS) and relays plaintext. Copyover carries the control socket, the listeners and the relayed descriptors like any other socket, so encrypted players stay connected. The engine re-forks a front that dies; the front exits when the engine goes away. | `test_hot_reboot_keeps_players_connected` (TLS player chats after the reboot), `test_killed_tls_front_is_restarted`, all TLS and `wss://` tests run through the front |
| **Rate limits reset on restart/copyover** | Lockouts, IP blocks and failure counts are saved as remaining times (`data/ratelimits.json`): every minute, at shutdown and before copyover. They are restored at boot, minus the elapsed time. | `test_rate_limits_survive_restart` (unit and integration) |
| **Hash workers needed `fork`** | `security.hash_backend`: `auto` uses forked workers where available and otherwise **Ractors** (verified: OpenSSL scrypt runs in parallel in a Ractor). `fork`, `ractor` and `inline` can be forced. | `test_ractor_hash_backend` |
| **Metrics only in game / JSON file** | Optional HTTP endpoint (`metrics.http`) on the same reactor: `/metrics` (Prometheus text), `/metrics.json`, `/health` (503 when storage is degraded). Loopback-only by default, IP allowlist, optional bearer token, read-only, 2 s / 4 KB request limits. | `test_metrics_http_endpoint`, `test_prometheus_format` |
| **Hand edits had to keep snapshot numbers meaningful** | `bin/yamimud --fsck [--repair]` (offline) checks unreadable or too-new files, missing snapshot numbers, duplicate ids across players, area states and NPC inventories, items in missing rooms, characters without accounts, and accounts listing missing characters. `--repair` fixes them in one transaction (newest snapshot wins; ties favour the player's copy). | `test_fsck_reports_and_repairs`, `test_fsck_cli` |
| **Wall-clock latency depends on the host** | *Inherent* to running on a shared or overloaded machine, not something engine code can remove. The engine now separates the two: `loop.cpu_ms` (engine work) versus `loop.work_ms` (wall clock), and slow-iteration warnings report CPU and GC time, so operators can tell engine cost from host contention. | stress test asserts on CPU time |

### 0.4.0 measurements and test results

- Durable acknowledgement under the 30-player stress test: commit-to-release delay p50 2.9 ms, p95 39 ms (when a commit waits behind an autosave). Command execution p99 1.9 ms; loop CPU p99 32 ms.
- `bench/profile.rb`: shutdown/copyover save 1.8 ms (was about 110 ms); incremental snapshot 2.3 ms; full autosave loop share 37 ms.
- Test suite: **200 runs, 755 assertions, 0 failures**, on three consecutive runs. New suites: `unit/test_limitations.rb` (12 tests) and `integration/test_limitations.rb` (9 tests). The copyover test now asserts that the TLS player *stays connected* (it previously asserted the opposite).

### Defects found while fixing these

- `SecurityError` is not a `StandardError` in Ruby, so the first version of the OS restrictions escaped the isolation boundaries and stopped the engine thread in a test. Denials now raise `ContentSecurityError` (a `StandardError`), and the main loop and command boundaries also catch `SecurityError` from stdlib or C extensions.
- The first version of the output barrier computed the sendable byte range backwards, so it released held bytes instead of holding them. A dedicated unit test caught it. With holding in effect, each player *movement* triggered a commit, so movement was reclassified as a soft change. That brought loop CPU p99 back under 50 ms.
- The watchdog could queue a second (re-armed) interrupt while the first was still deferred. Section exit now discards undelivered interrupts.

### Still true, by design

- Content packs are trusted Ruby (see above). The guards stop accidents and obvious abuse; isolation from hostile code would need a separate process per pack, which conflicts with the in-memory, single-world design.
- Durable acknowledgement holds a player's *view*, not other players' screens in other rooms. Everyone's output after a hard change waits for the same commit, so nobody sees a result that could be lost. *(0.5.0: only players who received output about the change wait; see below.)*
- If storage keeps failing, the engine prefers staying playable (releasing output with alerts) over freezing. Changes made during that window are lost if the server then crashes before storage recovers. *(0.5.0: superseded by the fallback journal and the `hold` failure policy.)*

## Remaining concerns addressed in 0.5.0

After 0.4.0 the suite was green, but six architectural concerns were open. Each one is below with what changed, what remains inherent, and the tests that cover it.

| Priority | Concern | Status |
| --- | --- | --- |
| Medium | Storage failures could still cause acknowledged progress loss | **Fixed** (fallback journal + `hold` policy) |
| Medium | Native Ruby content cannot be securely sandboxed in-process | **Mitigated** (kernel sandbox, content pinning, systemd unit); in-process isolation remains impossible |
| Medium | Maximum concurrent player capacity unverified | **Measured**: 3,000 players on 2 CPUs; a 5× hot-path speed-up found on the way |
| Medium | Global output barriers could delay unrelated players | **Fixed** (per-connection barriers per unit of work) |
| Low | Metrics HTTP responses could be truncated by partial writes | **Fixed** (buffered, write-on-writable) |
| Low | TLS front process adds operational complexity | **Reduced** (status, health, certificate reload without restart, documented systemd unit) |

### 1. Storage failures and acknowledged progress (Medium): fixed

**The gap.** With durable acknowledgement, a failed commit used to *release* the held output (to keep the game playable), so a player could be told about a change that then died with the process.

**Now:**

- **Fallback write-ahead journal** (`storage.fallback_dir`, default `data-fallback`; put it on another disk). If a primary commit fails (disk full, I/O error, permissions, read-only remount), the same transaction is journalled and fsynced to the fallback. It counts as durable, so held output is released normally and players notice nothing. Reads see the fallback's data (an overlay), so the next save, login or reload is consistent. While the fallback holds transactions, later commits go there too (order preserved). Every 2 s, and at every commit, the engine tries to replay the fallback into the primary, then empties it. At boot, a non-empty fallback is replayed after the primary journal. A crash with the primary still broken therefore loses nothing either.
- **Failure policy** (`storage.failure_policy`):
  - **`hold`** (default): if neither location can be written, the output stays held and the commit is retried with back-off (1–30 s). The affected players get an out-of-band notice ("The server cannot save right now. Your last action is pending…"), and staff get an alert. The held output arrives when saving succeeds, followed by "Storage recovered". *Nothing unsaved is ever acknowledged.*
  - **`release`**: the previous behaviour (availability first).
- **Notices inside held output.** Held output is now kept uncompressed until it is released. MCCP compression moved from queue time to release time, with recorded stream switch points. A notice can therefore be placed ahead of held output even inside a compressed Mudlet stream, and the stream stays valid.
- **`storage` admin command:** policy, failures, held bytes and connections, primary error, fallback state. **`storage release`** lets an owner deliberately choose availability during an outage. It is audit-logged and lasts until the next successful commit.
- Forced saves (`quit`, `save`) no longer count as new changes, so the failure report itself is never held behind the failed commit.
- `/health` reports `storage` and `storage_fallback` problems (HTTP 503), plus the held byte count.

*Inherent:* if the primary **and** the fallback are both unwritable and the operator chooses `release`, changes acknowledged in that window can be lost in a crash. That is the trade-off the policy names.

**Universe isolation (1.0.9).** Several configurations (the default world and Ashen Dominion, say) may share a fallback location:
- **Dedicated directories.** Each universe journals in its own directory inside the fallback location, `<data dir name>-<universe id>`. The universe id lives in `<data dir>/universe.json`, created at the first 1.0.9 boot, and the directory's `owner.json` records the id and the data directory.
- **Tagged operations.** Every journalled operation carries the universe id. Nothing tagged with another universe is ever replayed, even from the universe's own directory.
- **Unknown ownership blocks the boot.** These cases refuse to start, with a message naming the file:
  - a journal from before 1.0.9 with transactions still pending, either at the fallback location or under `storage.legacy_fallback_dirs`;
  - a journal claimed by another data directory;
  - a journal with pending transactions whose data directory has moved.
  Nothing is replayed or deleted. `bin/yamimud --fallback-status` lists what the universe would read, read-only. `bin/yamimud --adopt-fallback FILE`, with the server stopped, is the administrator's decision that those transactions belong to this universe: they are copied into its journal and replayed at its next boot, and the source is kept, renamed. An empty journal follows a moved data directory without fuss.
- **Offline tools.** `--fsck`, `--create-owner`, `--set-role` and `--migrate` now read the fallback journal as the server does, with the same blocking.

`config/ashen_dominion.yml` also gives Ashen Dominion its own fallback location, logs, metrics file, deployment directories and ports, and lists the shared `data-fallback` as a legacy location.

**Identity and recovery (1.0.10).** The 1.0.9 scheme named directories after the data directory's name and the first 8 characters of the id, so a renamed data directory lost its journal, and a copy could not be told from a move.

- **Complete ids.** Each universe journals in `u-<complete uuid>`. `universe.json` and `owner.json` are sealed with a checksum; a record that is unreadable, tampered with or holds an incomplete id stops the boot (nothing is guessed). Every journalled operation carries the universe id and its **restore epoch**.
- **Restores.** `--restore` raises the epoch of the restored data. Operations journalled before the restore belong to the old epoch and are never replayed over it.
- **Recovery generations (1.0.11).** 1.0.10 took the new epoch from the backup's own record, so restoring the same backup twice gave both restorations the same epoch, and fallback transactions journalled after the first matched the second and could be replayed into it. Each restoration now also gets a **generation**: a fresh random id, never derived from the backup. The epoch is one above the highest the universe has had (the backup's, the live data's being replaced, its recorded high-water mark), and the live data's history carries on. Journalled operations, owner records and adoptions carry the generation; only the current generation's are replayed. A backup without a universe record (before 1.0.9) takes the live universe's identity. Operations written before 1.0.11 (no generation) are replayed only while the universe has had no 1.0.11 restore. Tests: the same backup restored twice with a stranded transaction between (not replayed, kept byte for byte, `--fallback-status` shows it), different backups in turn (epochs only increase, generations all differ), an interrupted restoration (the live generation untouched, the next one new), and a pre-1.0.9 backup.
- **Moved or cloned.** A data directory found somewhere other than where its record says is a **clone** if the original is still there with the same id: the clone becomes a new universe and never reads the original's journal. Otherwise it is a **move**: the record follows the data directory; pending transactions wait for `--confirm-relocation`. A location that can't be checked (permissions, Landlock) is treated as unknown, never as a move.
- **Changed fallback location.** The universe record remembers the location last used; a journal left there with transactions is found and blocks the boot until decided.
- **Never silently replayed:** another universe's operations, an earlier epoch's, a damaged journal (kept as it is, never truncated), an owner record that doesn't verify.
- **Administrator decisions** (server stopped): `--fallback-status` (read-only: each journal's digest, owner, pending count, what blocks); `--adopt-fallback FILE` shows a preview and exits 2; `--adopt-fallback FILE --confirm DIGEST` adopts exactly what was previewed (`--partial` also adopts the readable part of a damaged journal). Adoption refuses foreign transactions, a journal already adopted, and transactions already present (duplicates); it is recorded in `adoptions.jsonl` (started, done) so an interrupted adoption finishes at the next run without duplicating anything; the source is kept, renamed `.adopted-<time>-by-<uuid>`. `--set-aside-fallback FILE` renames a journal out of the way (`.set-aside-<time>`) without replaying it. Nothing is ever deleted.
- **From 1.0.9.** A 1.0.9 `<name>-<id8>` directory that verifiably belongs to this universe is renamed to `u-<uuid>` at the first 1.0.10 boot.

Tests: `test/integration/test_fallback_isolation.rb` (12): two universes sharing a location; an unowned legacy journal (preview, confirm, duplicates, set aside, the ledger); a legacy location; foreign operations; a renamed, a cloned and a moved data directory; a changed fallback location; a restored backup's epoch; a missing owner record and a damaged journal; an interrupted adoption; a 1.0.9 directory taken over.

**Tests:** `test_fallback_journal_keeps_acknowledgements_durable_and_drains` (primary fails, player acknowledged at once, data readable through the overlay, drained after recovery), `test_fallback_journal_replays_at_boot`, `test_failing_storage_holds_acknowledgement_until_saved` (no acknowledgement while failing, notice shown, unrelated player unaffected, held output after recovery), `test_admin_can_release_held_output_during_outage`, `test_release_policy_acknowledges_during_outage`, `test_urgent_write_inside_mccp_stream`. The 0.4.0 test that asserted output was released on failure was replaced by the `hold` test, because that behaviour was the defect.

### 2. Sandboxing native Ruby content (Medium): mitigated

**The gap.** Content packs are Ruby running inside the engine. Ruby cannot isolate code in-process: a pack can reach any object, and the 0.4.0 guards (timeouts, allocation and memory budgets, blocked shell and process calls) stop accidents, not a determined attacker.

**Now, three layers outside Ruby:**

- **Kernel filesystem sandbox** (`security.landlock`: `auto` default, `on` to refuse to boot without it, `off`). It uses Linux Landlock (5.13+), called through Fiddle, so nothing needs compiling. It is applied once on the loop thread at boot, before any helper thread, hash worker or TLS front exists, so all of them inherit it. Copyover's exec keeps it and does not stack layers. The whole process can then only:
  - **read** Ruby and its gems, system libraries, `/etc`, its own `/proc` entry, the application, the content and config directories, and the certificate directories;
  - **write** the data, log, backup and fallback directories;
  - **execute** only the Ruby interpreter (for copyover) and the dynamic loader.

  On ABI 6+ kernels it also blocks signals to processes outside the sandbox and abstract Unix sockets. A pack that tries to read `~/.ssh`, another service's files or anything outside the server gets `EACCES`, and so does any exec of a shell. Networking is not restricted (the engine serves sockets).
- **Content pinning** (`game.content_pinning`: `auto` default, `required`, `off`). `bin/yamimud --pin-content [packs]` records a SHA-256 over every file of each approved pack in `data/content.lock`. Once the lock exists, boot, `reload` and the copyover preflight refuse a pack whose files changed. Someone who can modify the content directory (a deploy mistake, a compromised builder workflow) cannot get new Ruby executed without the operator approving it.
- **Hardened systemd unit** (`contrib/yamimud.service`): read-only system, writable data paths only, no capabilities, `NoNewPrivileges`, a syscall allow-list, restricted address families, private `/tmp` and devices, `UMask=0077`.

*Inherent, documented:* inside its allowed directories the server can still do what the server can do, so a malicious pack can still alter game data, read the config (including the metrics token) or misbehave in-game. Content packs remain **trusted code**. The layers limit the blast radius to the game itself, and pinning controls what code runs. True isolation of untrusted code would need a separate process per pack, which conflicts with the single in-memory world. Player and builder access is unchanged: data only, never Ruby.

**Tests:** `test_content_is_confined_to_server_directories_across_copyover` (a real server process with `landlock: on`: a content command cannot read or write outside, list the home directory or exec; it can write its data directory; still true after copyover), `test_pinned_content_refuses_unapproved_changes` (reload refused, boot refused, approved after `--pin-content`). The copyover and crash suites now also run their server subprocesses under the sandbox (`auto`).

### 3. Concurrent player capacity (Medium): measured

A new single-threaded load driver (`bench/load_driver.rb`, `bench/load.rb`) ran against the real launcher with production settings. Full results and method are in **[CAPACITY.md](CAPACITY.md)**. On a 2-vCPU host shared with the driver:

- **1,000 very busy players** (one command every 3 s, 334 commands/s): command round trip p95 9.1 ms, p99 13 ms. Server 55% of one core.
- **3,000 players at a typical rate** (one command every 10 s, 302 commands/s): p95 25 ms, p99 37.5 ms. No connections lost. The machine is saturated.
- Memory: about 35 MB at boot plus 16–20 KB per player.

**Defect found by measuring.** The first run showed about 15,000 allocations per command and p95 above 100 ms at 1,000 players. The timeout safe-point wrapper allocated a hash and argument splats on every hot engine call. Colour rendering, colour-depth detection, re-encoding and IAC escaping were all repeated per recipient. Fixing these (see CAPACITY.md) cut engine allocations about 33-fold on the same workload. The first run had also crowded every bot into the start room, which the benchmark now avoids by default (`--crowded` measures that worst case on purpose).

`/metrics.json?window=N` (new) summarises latencies over the last N seconds only. `YAMIMUD_PROFILE_ALLOC=1` records allocations per loop phase.

**Tests:** `test_three_hundred_concurrent_players` (real server, 300 players, a command every 2 s: no losses, every command answered, round trip p99 < 250 ms and loop CPU p99 < 50 ms, both generous for shared CI hosts).

### 4. Global output barriers (Medium): fixed

**The gap.** After any hard change, *every* connection's output was held until the commit, so one player's `get` delayed everyone's screen by the commit time.

**Now** the loop processes work in **units**: the network poll, completions, each player command, and the task phase. Connections record that they were written during the current unit. If the unit made a hard change (a world mutation counter moved), only the connections written during that unit get a barrier. Everyone else's output flows immediately. A held connection's later output still queues behind its barrier, so ordering is preserved for that player. Forced saves of unchanged state don't count as changes.

**Tests:** `test_slow_commit_does_not_delay_unrelated_players` (a commit slowed to 1 s: the acting player waits for durability while an unrelated player's `say` returns in under 0.6 s), `test_output_marks_connection_touched_in_unit`, plus all existing durability tests.

### 5. Metrics HTTP partial writes (Low): fixed

The response used to be written with one non-blocking write and the socket closed at once, so anything the kernel did not take was lost. Responses are now buffered per connection and flushed whenever the socket is writable: the engine's `select` watches metrics sockets for writability. A connection closes only after the whole response is sent, or after a 10 s write deadline for a stalled reader.

**Tests:** `test_metrics_http_large_response_to_slow_reader`: an 8 MB `/metrics.json` to a reader with a small receive window and a delayed start. It asserts that the first write was partial and that the body is byte-exact against Content-Length.

### 6. TLS front operations (Low): reduced

The front process stays: it is what keeps encrypted players connected through copyover. What was missing was visibility and routine operations.

- **Control protocol** over the existing SEQPACKET socket (JSON request and reply, alongside descriptor hand-over): `status` and `reload_tls`.
- **Certificate rotation without a restart.** The `tls reload` admin command, or `SIGHUP` (`systemctl reload yamimud`, the certbot deploy hook), validates the new files in the engine first, switches in-process TLS listeners, and has the front load them. New handshakes use the new certificate; established sessions are untouched. A broken certificate is rejected and the current one stays.
- **Status:** the `tls` command, the `tls_front` metrics gauge (alive, pid, restarts, open and handshaking clients, days until the certificate expires) and `/health` (503 when the front is down; it is restarted within 2 s).
- **Process model documented** in `contrib/yamimud.service`: `KillMode=mixed`; why not `process` or `control-group`; copyover keeps the PID; which processes belong to the unit.

**Tests:** `test_tls_certificate_reload_through_front`: the first client sees CN=alpha; after rotation a new client sees CN=beta while the first session keeps working; a garbage certificate is refused and new clients still get beta; status reports clients.

### 0.5.0 test results

- Suite: **212 runs, 806 assertions, 0 failures** on three consecutive full runs (about 70 s; unit and integration suites also pass when run separately), including new suites `unit/test_concerns.rb`, `integration/test_concerns.rb`, `integration/test_sandbox.rb` and `integration/test_capacity.rb`.
- Existing tests were preserved. One test was intentionally replaced: `test_failing_storage_does_not_freeze_output` asserted release-on-failure, the behaviour this release removes by default. `test_release_policy_acknowledges_during_outage` keeps it covered as an opt-in.

### Defects found during 0.5.0

- `remark_dirty` after a failed save counted as a new mutation, which would have held the failure report behind the failed commit.
- When all barriers cleared, the connection's released-position marker lagged behind bytes already sent, so a notice inserted later could land in the held region and never be sent.
- The hot-path allocation issues described under capacity.


## 0.6.0: code organization and game-loop CPU

No behaviour changes for players or builders. Details and measurements are in [CAPACITY.md](CAPACITY.md).

**Organization.** `engine.rb` (800 lines) is now the Engine's state plus eleven focused modules under `engine/`: lifecycle, game loop, sessions, persistence, auth, rate-limit state, networking, TLS front, copyover hooks, protocol data and instrumentation. `World` keeps registry, building, spawning and resets; dirty tracking and persistence are modules. `Connection` keeps input and lifecycle; the output pipeline is `connection_output.rb`. `Store`'s transaction class and fallback journal have their own files. Each session handler has its own file. `lib/yamimud.rb` loads files in named layers. Method visibility was preserved, and a static check confirmed that every constant in moved code still resolves.

**Safety-relevant changes, and how they stay safe:**

- *Timeout safe points.* Nested `Guard.critical` operations now mask interrupts once, at the outermost level, instead of at every level. A content section entered inside a critical operation clears the flag on entry and restores it on exit, so engine calls made by that content code are still masked. Existing tests `test_timeout_never_interrupts_a_critical_engine_operation` and `test_stale_interrupt_does_not_hit_the_next_section` pass unchanged.
- *epoll reactor.* Descriptor numbers are reused after close. Sockets are therefore deregistered just before they close (`Activity#closing!`), and every registration change checks that the descriptor still belongs to the same IO object. `test_descriptor_reuse` covers this. The full suite passes on both reactors (`YAMIMUD_TEST_SELECTOR=select rake test`).
- *Activity index.* A connection that is never marked would be starved, so every place that queues input or output, or releases a barrier, marks the connection. Sessions created after their first line arrived are marked when created. `test_idle_connections_are_not_visited` checks that idle connections are skipped and busy ones are found.

**Tests:** 217 runs, 825 assertions, 0 failures (new: `unit/test_reactor.rb`, 5 tests).

## 0.7.0: world building, and what it means for hardening

The world-building framework is described in [WORLD_BUILDING.md](WORLD_BUILDING.md). For the hardening guarantees:

- **No new code paths for builders.** Editors, records, templates, events, routines and generators accept data only: JSON is parsed with a nesting limit, identifiers are validated, and lists and strings are capped. Content packs can add conditions, resolvers, movement rules, actions, record types and generators, and builders reference them by name. Packs remain pinned, sandboxed trusted code, and their hooks run inside guarded sections (timeouts, budgets, blocked process calls). An error in one counts as "no" for a condition and is logged.
- **Durability unchanged.** Zones, area files, drafts, revisions and environment state go through the snapshot transaction (journal, fallback journal, durable acknowledgement). `test_world_crash.rb` kills the server after acknowledged building work and verifies all of it. NPC routine progress is deliberately a *soft* change, saved with the next snapshot without forcing a commit.
- **Permissions extend the role model.** Zone owners inherit build rights over everything beneath their zone; `world.require_review` separates drafting from publishing; publishing and rollback are audit-logged.
- **No per-iteration scans.** The game-hour tick, weather, events and routines are indexed; the large-world benchmark keeps loop p99 at 1.5 ms with 21,000 rooms and 5,500 active NPCs.
- **Schema 4.** Older engines refuse the migrated data directory instead of dropping fields.
