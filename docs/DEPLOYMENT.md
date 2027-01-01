# Updating a server

YamiMUD can stage, validate, back up, activate, verify and roll back engine and content updates (`lib/yamimud/deployment/`) without copying files over the running server. A release comes from this machine: a folder, a `.zip`, a `.tar.gz` or a `.tar` (1.1.0: [local releases](#local-releases)). Nothing needs the internet. A GitHub repository can be configured as a further source; it is off by default.

This document describes what the system actually does, including what it can't do. Recovery from interruptions, and migrations in detail, are in [RECOVERY.md](RECOVERY.md).

The rules it enforces:

- **Off the game loop.** Long work runs in bounded background workers (one at a time), with progress, cancellation and timeouts. This covers reading archives, GitHub requests, downloads, archive checks, hashing, snapshots and their verification, backups and their checks, content preparation, candidate tests and release cleanup. The loop only makes the final, quick changes.
- **Bound to the validated tree.** A release is identified by the **digest of its tree**, and validation, approval, content pin approval, scheduling and activation are all bound to it. A staged tree that changed after validation is refused. A promoted release id is never overwritten with different content. A validation stops counting if production changes (data schema, configuration, pins, packs).
- **Success means a full health window.** Moving the `current` link is not success. A deployment is `healthy`, and the release becomes *last known good*, only after the new server has passed its health checks for the whole verification window.
- **Durable transactions.** Every deployment, content update and migration is recorded on disk before each step that changes something. It is undone or finished after any interruption, or it stops for an administrator.
- **No automatic data downgrades.** Rollback is automatic only when the policy allows it **and** the target release runs on the production data's schema as it is now. Persistent data is **never** downgraded, and a backup is **never** restored automatically.
- **Migrations run offline.** They never hot-boot: they run in maintenance, under the supervisor, with a verified backup.
- **Landlock stays on.** Activation under the sandbox goes through the external supervisor. Candidate code runs isolated as far as the host allows, and the result says how far that was.

## Layout

```text
yamimud/
  current -> releases/v1.0.1       # the release that runs
  releases/
    baseline-1.0.0/                # the tree that ran before the first update (read-only)
    v1.0.1/                        # promoted releases are frozen read-only (0444/0555)
  shared/                          # stable across releases
    config/  data/  backups/  logs/  custom_packs/  secrets/
  deployment/
    engine/                        # the only deployment directory the server may write
      staging/<id>/                # fetched trees (+ <id>.meta.json, <id>.validation.json)
      inbox/                       # releases an admin may import (update import)
      ops/                         # background operations (state, progress, child processes, result)
      requests/                    # activation requests to the supervisor (+ .lock, .cancel)
      snapshots/                   # consistent data snapshots (removed after use)
      health/                      # verification reports
      content_tx.json              # an open content transaction (until verified)
      content_tx/<dep>/            # its previous content.lock, then its final record
      migration.json               # a migration's server-side states
      history/  logs/
      journal.json                 # the deployment in progress
      attempts.json                # failed attempts (survive restarts)
      heartbeat.json               # pid, boot id, release, deployment, health, loop delay
      deployment.lock              # flock; kept across the copyover exec
    supervisor/                    # written only by the supervisor (or in-process mode)
      pointer.json                 # activation record (undo information)
      releases/<id>.json           # release registry: digest, version, schema, verified
      last_known_good.json         # what actually ran healthy
      migration.json               # a migration's supervisor-side states
      state.json                   # failures, restarts, watchdog, deployment phase, intervention
      responses/  supervisor.json
```

Config, data, backups, logs, custom packs and secrets keep the same paths whichever release runs. Validation fails (`production_paths`) when a configured path would resolve inside a release tree.

## Activation modes

`update status` shows the mode:

| Mode | When | Who moves `current` |
|---|---|---|
| `supervisor` | started (or adopted) by `bin/yamimud-supervisor` (its presence file is fresh) | the supervisor, on the server's request |
| `in_process` | no supervisor and Landlock not active | the server itself, from a background thread |
| unavailable | Landlock active without a supervisor | nobody: deployments are refused with a message |

Under Landlock, the server:

- can read releases, `deployment/` and `shared/`;
- can write only `deployment/engine/`;
- can't touch `current`, `releases/`, the registry or last known good.

It writes a request, and the supervisor carries it out after its checks (see *Requests*). The supervisor is a small, unsandboxed process that starts the server, watches it and acts on its requests; it does not load the world.

```bash
bin/yamimud-supervisor --config shared/config/yamimud.yml --root /srv/yamimud
bin/yamimud-supervisor --config ... --status               # state, watchdog, pointer, last known good, migration, content
bin/yamimud-supervisor --config ... --clear-intervention   # after an administrator has fixed things
```

Without options it uses this folder's `config/yamimud.yml` and data, as `bin/yamimud` does (1.0.27; before, it opened an empty world inside the release).

## First update

For a server unpacked into one folder and started by hand:

1. In the game: `save`, `shutdown`.
2. In the folder, inside `tmux` or from `contrib/yamimud-supervisor.service`: `ruby bin/yamimud-supervisor`. From now on start only this; it starts the server.
3. Put the release in `deployment/engine/inbox/`. In the game, one after the other, waiting for each to finish: `update import <file>`, `update validate vX.Y.Z`, `update hotboot vX.Y.Z`.

A release that changes the format of saved data, or adds to the world, says so and is installed with `update apply` and the approval it names.

A configuration from before 1.0.27 has `game.content_dir: "content"`. Under the sandbox the server can't write there, so set it to `"auto"` (or, on 1.0.26 and earlier, `"current/content"`) and restart the supervisor.

## Local releases

*(1.1.0)* `deployment.enabled: true` is all it needs; `repository` may stay `null`. The game's own configurations (`config/yamimud.yml`, `config/ashen_dominion.yml`) ship with deployment on and its repository set (1.0.23). `auto_check` and `automatic_deploy` stay off: nothing is fetched or applied until staff ask.

1. Copy the release into `deployment/engine/inbox/`: a folder, or a `.zip`, `.tar.gz`, `.tgz` or `.tar`. Other folders can be approved with `deployment.local_sources`:

   ```yaml
   deployment:
     enabled: true
     local_sources: ["/srv/yamimud-releases"]
   ```

2. In the game (admins only):

   | Type | It does |
   |---|---|
   | `update import` | lists what the approved folders hold |
   | `update import YamiMUD-Engine-v1.1.0.zip` | stages it, named by the version it holds (`v1.1.0`); `as <id>` gives another name, `--sha256 HEX` a checksum it must match |
   | `update validate 1.1.0` | tests it on a copy of a snapshot of your data |
   | `update hotboot 1.1.0` | installs it without disconnecting anyone, or `update apply 1.1.0` |
   | `update status`, `update history` | where things stand |
   | `update rollback --hotboot` | goes back to the release before, without disconnecting anyone (without `--hotboot`, at the next restart or `copyover`) |

The Studio's **Updates & Deployment** has the same (*Import Local Release*).

**What is refused, before anything is staged:**

- anything outside the inbox and the approved folders, after following every link on the way; a release that is itself a link;
- an archive or folder with a symbolic link, a hard link, a special file, an absolute path or `..` in it, the same name twice, or more or larger files than [the limits](#archives-and-http);
- a ZIP that is encrypted, split, ZIP64 or uses a method other than stored and deflate, whose headers disagree, whose entries overlap, or with a file that fails its checksum;
- a file that doesn't match its checksum: the one given, or one lying beside it in `<file>.sha256` or `SHA256SUMS`;
- something that isn't YamiMUD, and a different tree under the id of a release that is already installed.

A checksum shows that a file arrived whole, not who made it: only put releases there that you trust. Validation runs a release's code, isolated as [described below](#candidate-isolation).

Don't import the folder of a running server: its data would come along. Use a clean copy or an archive made with `rake release`.

## Starting the right copy

Updates are installed in `releases/`; the folder the game was first unpacked in keeps its first version. Started from there by hand (`ruby bin/yamimud`), that old copy would run against the current release's content, without the packs that need newer code. From 1.0.29 on `bin/yamimud` refuses to start when an installed release is as new or newer, and when it is a release's own copy started without `--config` and `--root` (it would open an empty world inside the release). It says how to start the game instead. Offline commands (`--check-content`, `--restore`, ...) aren't affected.

A folder first unpacked before 1.0.29 still has a copy that doesn't know this. Replace its programs once, after installing 1.0.29 or later (the game can keep running):

```
cd /path/to/YamiMUD && cp -a bin bin.old && cp -a lib lib.old && cp -a current/bin current/lib current/VERSION .
```

## The deployment, step by step

1. **Fetch** (`update fetch [ref]`; background worker).
   - A tag or branch is resolved to a commit SHA *before* downloading; only that commit's archive is accepted.
   - The download streams to disk with size and time limits (*Archives and HTTP*). Extraction writes `staging/<id>/`, and its manifest and digest are recorded.
   - The commit's CI state is recorded with it (*Continuous integration*).
2. **Validate** (`update validate [id]`; background worker).
   - First the server's writer takes a consistent snapshot of the data (*Snapshots*).
   - Then the checks under *Validation* run, and the candidate runs against a verified copy of the snapshot.
   - The result is bound to the digest and to the production fingerprint.
3. **Apply** (`update apply`, `update hotboot`, `update schedule`). On the loop, at once:
   - the validation must have passed;
   - an approval (`--approve DIGEST`, or the Studio's Apply) must name exactly the validated digest, and so must a content pin approval;
   - production must not have changed since validation;
   - then the activation mode, migration rules, maintenance window, Studio publish activity, the attempt limit, and content conflicts.

   It then takes the lock, opens the journal (`preparing`) and replies. It does not wait.
4. **Preparation** (background worker, kind `prepare`).
   - **Backup** (when `require_backup`): everything is saved, and the writer takes a snapshot after the last save. The worker copies the snapshot into the backup directory, hashing every file and checking it against the snapshot, runs fsck on it, and only then names it as a backup. The result is in the journal (`backup_verification`).
   - **Tree:** the staged tree is hashed again and must still be the validated digest.
   - **Content:** the new pack digests (for the pins) are computed and, in copy mode, the new pack files are staged.
5. **Activation** (supervisor, or in-process thread). The pointer record is written *before* the link moves: previous release, candidate, deployment, state `activating`. Then:
   1. the tree is promoted (frozen; never overwritten) and its digest checked again;
   2. the link moves;
   3. the state becomes `activated`.

   An interruption at any point, a kill included, is undone at the next start.
6. **Content and pins** (on the loop): a content transaction (*Content transactions*) writes the new pins and, in copy mode, swaps the packs in. The previous files and pins are kept.
7. **Copyover, reload, or restart.**
   - An engine update copyovers into `current/bin/yamimud`; the lock descriptor is handed to the new process.
   - A content-only update reloads the changed packs live.
   - Without copyover, the release runs from the next restart (`restart_pending`), and is verified then.

   Any failure before the new release is confirmed running puts every reference back: content files and pins, then the link and the pointer.
8. **Verification.** The new server checks itself for `deployment.health_check_timeout` seconds, timed from *this* activation (*Health*). Only then:
   - the deployment becomes `healthy`;
   - the content transaction is committed (its rollback material removed);
   - the release becomes last known good.

   Under a supervisor, the server's own pass is not enough: the journal moves to `confirming` and the supervisor, which watches the same window independently, records last known good and commits the content. The deployment becomes `healthy` only once the server sees the supervisor's confirmation. In-process, the server does both itself.

   **The commit point** (1.0.3) is the last-known-good record naming the deployment. Under a supervisor, the supervisor finishes its part (its state, the content commit, the migration record) and then marks the record complete (`completed_at`, 1.0.4). The server keeps its journal `confirming` until that mark exists *and* the deployment's content transaction is no longer open. A supervisor interrupted anywhere in that sequence is found at its next start, or after a server crash, by those records (confirmed but not marked complete), never by the phase it may already have saved, and finishes it (1.0.5). It never reports `healthy` while the supervisor is still finishing, and a server that restarts meanwhile waits the same way. It is written first; the content commit, the journal and the supervisor's own state come after it. From that write on, the deployment is complete: an interruption anywhere after it (a crash, a power loss, the supervisor killed) is finished at the next start, by the server's pre-boot recovery and journal check and by the supervisor (whether the server is still running or not). It is never rolled back, verified again, counted as a failure, or recorded as anything but `healthy`.

   A commit is crash-safe: it records `committing` first, and from then on a start never reverts it (it finishes the commit instead). A revert that finds rollback material missing is a failure (`revert_failed`, start blocked), never a partial success.

   A start that interrupts verification (a crash, a power loss) is a failure, never a second chance: content, pins and the link are put back before any pack loads, and the deployment is recorded `rolled_back` (or `failed`). The exception is a migrated release: its data can't go back, so it is started and verified again; a failure then needs an administrator.

   A release that "runs from the next restart" (`restart_pending`) is not watched until a boot of that release reports, so the old server is never killed for not running a release it was not meant to run yet.
9. **Failure.** See *Rollback* and [RECOVERY.md](RECOVERY.md).

Journal states: `preparing` → `backing_up` → `saving` → `activating` → `activated` → `copyover` → `verifying` → (`confirming`, supervised) → `healthy`; or `rolling_back` → `failed` / `rolled_back`. Migrations use `maintenance` (see *Migrations*).

## Snapshots

Validation and backups never copy the live data directory while the game writes to it. A **snapshot** (`Deployment::Snapshot`) is a consistent cut of the data.

**How it is taken:**

- It runs as a job on the persistence writer thread. Every save queued before it is on disk, and none queued after it is.
- It holds the store's commit lock while it records the files, so no synchronous commit can interleave.
- It is cheap: the store replaces documents only by rename, never in place, so each document is hard-linked. Files written in place (the write-ahead journal, markers) are copied. Locks and runtime markers are left out.
- The commit lock is separate from the store's read lock: reads never wait for it.
- Gameplay continues meanwhile. Reads never wait. Saves queued on the writer wait and stay visible to reads. A synchronous save made during the capture waits for it to end: about 0.5 s with 20,000 documents, longer when the data directory is on another filesystem than `deployment/` (then it is a full copy).
- If the store is degraded (the fallback journal holds transactions the files don't), no snapshot is taken and the operation fails.

**How it is used:**

- A worker makes a verified copy (`materialize!`). Every file is hashed. A file whose size or inode changed since the snapshot fails the copy (*snapshot integrity*). The copy's digest is recorded (`update status`: snapshot).
- Candidates only ever see the copy, never the hard links.
- Snapshots are removed when the operation ends, fails or is cancelled. Leftovers from a dead server are removed at its next start.

Measured with 20,000 documents (17.5 MB):

- capture: about 0.4–0.5 s, on the writer, not the loop;
- the verified copy: 1.3–2.1 s, in a worker;
- a whole background deployment (snapshot, verified backup, activation): worst game-loop tick gap 61–85 ms, against 2.7–2.9 s of blocked loop for the same work done synchronously.

The bench is `bench/deployment_reliability.rb`; details are in the report.

## Validation

All checks run against the staged tree, never the running one:

| Check | What it does |
|---|---|
| `structure`, `ruby_syntax`, `engine_version` | Required files present; every Ruby file compiles; VERSION readable. |
| `artifact_integrity` | The archive SHA-256 (when given) and the tree digest match what was fetched. |
| `ruby_version`, `dependencies` | The candidate's Ruby requirement. Every gem locked in Gemfile.lock must be installed; a Gemfile without a lock fails. |
| `schema_compatibility`, `copyover_compatibility` | Schema change (and a migration path for it); copyover format. |
| `permissions`, `disk_space`, `production_paths` | Executable launcher, no world-writable/setuid/foreign files; free space; stable shared paths. |
| `candidate_isolation` | The isolation actually available under the policy (*Candidate isolation*). Required and unavailable: fails, and no candidate code runs. |
| `data_snapshot` | The candidate's data: a verified copy of a consistent snapshot. |
| `content_pins` | Pinning stays as in production: the candidate's data copy gets a content.lock with the new digests. |
| `candidate_config` | `bin/yamimud --check-config` of the candidate on an isolated copy of the configuration (secrets stripped). |
| `content_packs` | `--check-content --strict` on the production packs overlaid with the candidate's. |
| `world_data` | `--fsck`, migrating the copy if needed. |
| `candidate_boot` | `--boot-check` on the data copy: world loaded, packs registered, persistence. |
| `automated_tests` | The candidate's tests: `test_files`; when empty, the release's own short list, `test/deployment_tests.txt` (1.0.27); without one, its unit suite. They must finish within `test_timeout` (120 s). |

**Test results.**

- Missing tests, zero runs, failures and errors fail.
- Tests that leave processes running after they finish fail.
- Skips fail unless an administrator recorded an exception (`update validate --skip-tests --exception REASON`), bound to the digest and audited.

**What a validation is valid for.** A validation records the production fingerprint it was made against: data schema, configuration file hash, content.lock hash, configured packs and the pinning mode. If any of them changes before apply, the apply is refused ("production changed since … was validated").

Validation needs candidates that include the deployment hardening. The 1.0.0 launcher lacks `--check-config`, `--boot-check` and `--migrate`.

## Candidate isolation

`deployment.validation.isolation` is the policy:

| Policy | Effect |
|---|---|
| `required` | Candidate code runs only under the whole configured isolation: a Landlock jail, and (1.0.3) the network restriction when `deployment.validation.network` is `deny` (Landlock ABI 4+). If any of it can't be established, validation fails before any candidate code runs. A validation counts for an apply only if it ran under the isolation required now: one made unisolated, or before `required` was set, must be done again. |
| `automatic` (default) | Jailed when the kernel can. Otherwise it runs anyway, and the result and `update status` say **NOT filesystem-isolated** (a warning, never "isolated"). |
| `disabled` | Never jailed, and reported as such. |

What a jail gives (Linux Landlock, in the candidate process only; the server's own sandbox is unchanged):

| Restriction | Scope | Needs |
|---|---|---|
| Filesystem | Read the scratch copy, Ruby and system libraries; write only the scratch copy. No production data, configuration, secrets, home directories or other releases. | ABI 1 |
| Execution | Only the Ruby interpreter and its loader. | ABI 1 |
| Network | No TCP connections; binding only an ephemeral port (`deployment.validation.network: deny`, the default). | ABI 4 |
| Signals and abstract sockets | Scoped to the candidate. | ABI 6 |

Without the ABI a restriction needs, that restriction is missing and is listed as a limitation.

Always, whatever the policy:

- **Environment:** only `PATH`, `LANG`, `LC_*`, `TZ` and what the run sets.
- **Process group:** its own. Timeouts and cancellation kill the whole group, and a run that leaves processes alive is not a success.
- **Resource limits** (`deployment.validation.limits`): address space, CPU time, file size, open files, no core dumps.

The effective result (`isolated`, `partial` or `none`, with its limitations) is in every validation and in `update status`. Isolation needs no Docker and no other language.

## Subprocesses

`Deployment::Sandbox.run` runs every deployment subprocess: workers' candidate runs and the supervisor's migration steps.

- **Deadlines:** the deadline holds until the process **and** its output pipes are done. A descendant that keeps stdout or stderr open after the leader exited is found within `pipe_grace` (2 s), killed with its group, and the run is not a success. Processes of the group still alive at the end are killed the same way. Every child is reaped.
- **Output:** bounded (`max_output` per stream). The rest is read and dropped.
- **Workers:** each records the process groups it starts in its operation file. A timeout, a cancel or the server's next start kills them too. A worker whose server died stops itself.
- **Reporting:** an operation is never reported done while processes it started still run.
- **Cleanup:** after a cancel or a failure the operation's temporary files are removed: validation scratch copies, partial downloads, half-staged trees and snapshots.

## Archives and HTTP

Download and extraction are bounded, and every limit is enforced while reading:

- `deployment.archive.*`: compressed size, uncompressed size, per-file size, files, **entries** (directories and metadata headers included), depth, path length, extraction time and download time;
- `deployment.http.*`: JSON response size (counted while it streams in, never read whole), redirects, and the duration of one request, redirects included.

Error bodies are read only up to a few hundred bytes, never containing the token.

The gzip stream must end properly; a truncated archive is refused. Entries that are refused:

- absolute paths and `..`;
- symlinks and hardlinks;
- devices and FIFOs;
- duplicates;
- unsupported types;
- a wrapper directory that doesn't belong to the resolved commit.

On any failure the partial download and staging directory are removed. Commit identity and the tree digest are checked again before promotion.

## Content transactions

A content update is one durable transaction across every changed pack (`Content::Transaction`, `Deployment::ContentState`). It covers live content reloads, copyovers, cold restarts and migrations. Its record (`deployment/engine/content_tx.json`) is written **before** anything changes:

- the plan;
- the previous content.lock (copied aside);
- in copy mode, the packs swapped so far.

**Content modes:**

- **release:** `game.content_dir` is inside `current` (`auto` under the supervisor, or `current/content`), so the packs follow the link.
- **copy:** an external directory. The changed packs are staged in the background as `<pack>.deploy-next`, then swapped in together. The previous files stay as `<pack>.deploy-prev`.

**Pins.** The new digests of the changed packs are written to content.lock with the content, each marked `approved_for: "<release>@<digest>"`. Pinning is never switched off to get a deployment through. Changed packs need `--approve-content-pins` **with** `--approve <validated digest>`.

**Kept until verified.** Rollback material (previous files and pins) stays in place until the deployment passes its whole health window (`committed`).

**Kept after it, as undo records** (1.0.3). A commit moves the previous pack files into `<content_dir>/.yamimud-undo/<deployment>/` (a rename, same filesystem) and keeps the previous content.lock in `deployment/engine/content_tx/<deployment>/`. Each record names the release it went from and to. The newest `deployment.release_retention` (default 5) are kept. A rollback past completed deployments uses them (*Rollback*).

**On failure, every changed pack is put back:**

- **A failed live reload:** the packs already reloaded are reloaded from their previous files, then the files and pins are restored.
- **A live update that fails its verification:** the same, in the running process; players stay connected.
- **A copyover deployment that fails:** files and pins are restored before the rollback copyover.
- **A crash, an interrupted copyover, a supervisor rollback:** the supervisor restores the files and pins before starting the previous release. The server's pre-boot recovery does the same before any pack loads, unless this start is the one the deployment asked for (its copyover, its restart, or the migrated release's start).
- **Previous content that can't be loaded in-process:** a controlled restart (exit status 75; the supervisor restarts it). The registries are never left half-updated.
- **A transaction that can't be reverted** (`revert_failed`): the server refuses to start (exit 78) until an administrator restores the files.

**Conflicts are refused, never resolved silently:**

- a configured pack the release removes;
- an unwritable content directory (copy mode);
- unapproved pins;
- Studio drafts in areas whose seeds the release changes (an unknown draft state counts as a conflict).

Custom packs, player progress and builder content are never touched. Added packs are reported, not loaded.

**Health checks** compare the running packs' digests (computed off the loop) with content.lock (`content_consistency`).

## Migrations

A release that changes the data schema is a migration. It needs:

- explicit approval (`update apply --approve-migration`), bound to the validated digest;
- the supervisor;
- a verified backup, whatever `require_backup` says.

Approval never overrides a technical check: the path must be supported and validation must have migrated a copy of the data.

The migration is a durable state machine (`Deployment::Migration`). Each state is recorded before its step begins:

| State | Where | What happens |
|---|---|---|
| `pending` | server | approved and accepted |
| `preparing` | server | maintenance announced, new logins refused, countdown |
| `quiescing` | server | the new packs and pins staged (durably); everything saved; the request handed over; the server stops |
| `backing_up` | supervisor | a backup of the final data (nothing can change it now), checked with fsck, recorded as verified |
| `activating` | supervisor | the release becomes `current` (idempotent) |
| `migrating` | supervisor | the candidate's own `bin/yamimud --migrate`; each schema step is one journalled transaction, so a re-run continues where it stopped |
| `validating` | supervisor | fsck and the schema checked, before anyone can connect |
| `starting` → `verifying` | supervisor | the release starts and is verified like any deployment |
| `completed` | supervisor | verified; last known good |
| `failed` | either | stopped before the data changed; the previous release, content and pins run again |
| `intervention_required` | supervisor | the data may have changed (a failure part-way, a failed check, a migrated release that failed verification); nothing starts until an administrator decides |

Backing up after quiescing is deliberate: a backup taken while players still played would leave out what they did before the stop.

While a migration is unfinished, no ordinary start may run: `bin/yamimud` refuses with exit 78, the offline tools refuse too, and only the supervisor's own steps run. Under deployment management, an ordinary start never migrates data by itself (`deployment.allow_startup_migration: true` restores 1.0.0's behaviour). An interrupted migration is resumed from its state by the next supervisor, or stops for an administrator. Details: [RECOVERY.md](RECOVERY.md#migrations).

## Health

Verification checks, every second through the window. Any failure ends it.

| Check | Passes when |
|---|---|
| `engine_identity` | It runs the expected release, version and commit. |
| `engine_started`, `world_loaded` | The engine is running and the world is loaded. |
| `content_packs` | Every configured pack is registered. |
| `content_consistency` | The running packs' digests match content.lock (when pinning is enforced). |
| `persistence` | A write/read probe succeeds. |
| `data_schema` | The data schema matches the engine's. |
| `listeners` | The server is listening. |
| `loop_responsive` | The worst loop delay *during the window* stays at or below `health_max_loop_lag`. |
| `sessions_restored` | Every copyover session came back. |
| `services` | The writer and workers are running. |
| `fatal_errors` | No errors were logged since the start (or since the live reload). |

Under the supervisor both sides must agree: the report must name the boot the supervisor saw, it must keep moving (no stall), and the supervisor must have seen heartbeats for the whole window.

## The supervisor watchdog

For every launch (not only deployments), the supervisor checks:

| Check | Fails when |
|---|---|
| Startup deadline | The server isn't "running" `deployment.boot_timeout` after it was started. |
| First heartbeat | None arrives within `watchdog.first_heartbeat_timeout`: a server hung before its first heartbeat is caught. |
| Freshness and identity | A heartbeat doesn't name the supervised pid, predates this launch, or comes from a boot known dead: it is stale and ignored. Then no fresh heartbeat for `heartbeat_timeout` = hung. |
| Release identity | The server runs a release it was neither started from nor asked to activate. |
| Responsiveness | The loop delay it reports stays beyond `watchdog.max_loop_lag` for `watchdog.lag_grace`: alive but unresponsive. |
| Verification progress | A deployment's health report stops moving for `watchdog.verification_stall`. |
| Graceful shutdown | The server is still running `shutdown_timeout` after TERM: KILL. |

A hung or unresponsive server is stopped (TERM, then KILL) and handled as a crash.

**Restart loops.** Failures and restarts are counted on disk and survive supervisor restarts. The supervisor stops for an administrator (exit 3) instead of looping after:

- `max_attempts` failures in a row (a run healthy for `watchdog.stable_after` resets the count);
- more than `watchdog.max_restarts` restarts in `watchdog.restart_window`.

**Supervisor restarts.** The server keeps running when its supervisor dies. The next supervisor **adopts** it (same pid and start time) instead of starting a second one, and the server keeps its supervisor connection.

**Exit codes:** `bin/yamimud` exits 75 when a deployment needs a clean restart (the supervisor restarts it), and 78 when it must not start (an unfinished migration or content transaction). The supervisor exits 3 for an intervention.

## Requests and concurrency

- **One at a time.** One deployment transaction at a time: the deployment lock (kept across the copyover exec), the journal's in-flight states, and a single operation slot.
- **Request lifetime.** Each activation request names its deployment and expires (`deployment.request_timeout`). The supervisor handles it under a per-request lock and refuses it when it is:
  - expired;
  - cancelled;
  - from another pid;
  - an activation for a deployment the server's journal doesn't show as `activating`.
- **Cancellation.** When the server stops waiting, it cancels the request under the same lock, so a late supervisor can never carry it out. If the supervisor answered first, that answer is used.
- **Answers.** Every answer names its request and deployment, and an answer for another deployment is refused.
- **After a restart.** A start cancels the requests a previous process left unanswered.
- **Last known good** is recorded only after a whole healthy window.
- **Retention** (the supervisor's, or a background worker's in-process) never removes recovery material:
  - the current and running releases;
  - last known good;
  - the pointer's previous release and candidate;
  - the baseline;
  - an open content transaction's release;
  - an unfinished migration's releases.
- **Consistency.** `update status` reports when the running code and `current` differ outside a deployment (`consistency`).

## World expansions

(1.0.10) A release whose content packs bring a world expansion the production world hasn't applied (`<pack>/world/expansions/<name>.json`, see [WORLD_BUILDING.md](WORLD_BUILDING.md#world-expansions)) changes the world, not only the code. It is deployed like a migration:

1. **Detected.** Validation lists the pending expansions (`expansion.pending`) by comparing the candidate's manifests with the production ledger (`world/expansions.json`).
2. **Previewed on a copy.** Validation runs the preview against an isolated copy of the production data (read-only, recovery and migration done on the copy if needed) and records the additions by kind, the conflicts, and how many additions depend on others. The candidate itself then applies the expansion to its own scratch copy inside the sandbox (`--expand-seeds --apply`, check `world_expansion`), so a release whose expansion can't apply fails validation. `update status` shows what the staged release brings.
3. **Approved.** `update apply <id> --approve-expansion`. Without it the apply is refused with what the expansion adds; with it, approval never overrides a failed preview or a conflict.
4. **Maintenance only.** `update hotboot` and `update schedule ... --hotboot` refuse it, and so does `copyover` while the packs on disk bring an unapplied expansion.
5. **Backed up and verified.** The supervisor takes the backup after the server stopped (`backing_up`), checks it, records it as verified.
6. **Applied.** State `expanding`: the release's own `bin/yamimud --expand-seeds --apply` (after migrating, when the schema changes too). The expansion boots a copy of the expanded world first, then applies it in one journalled transaction, recorded in the ledger with each addition's state.
7. **Validated before anyone connects.** `validating` runs `--fsck` and `--expand-seeds --verify`. Then the release starts and is verified as usual.

Interrupted at any point, the next supervisor resumes from the recorded state (the apply is idempotent, all-or-nothing); a failure after the data changed stops for an administrator with the backup named ([RECOVERY.md](RECOVERY.md#migrations)). **Rollback** to a release (or, in copy mode, to packs) that doesn't know an applied expansion is refused: the world can't go back except by restoring the pre-expansion backup offline. Content pinning, builder protection and every other safeguard apply unchanged.

Tested in `test/unit/test_seed_expansion.rb`.

## Rollback

`update rollback [id] [--hotboot]` (or automatically) targets last known good, or a release you name. It is refused when:

- that release's schema differs from the production data's;
- the production schema can't be read;
- `game.content_packs` names a pack that release does not have: it would not start with it (1.1.5). Take the pack out, restart, and roll back then.

It puts back an open content transaction first. `--confirm-data-loss` no longer overrides anything.

**Past completed deployments** (1.0.3). Code and content go back together. The rollback traces the completed deployments from the current release back to the target through their undo records, and puts their packs (copy mode) and pins (both modes; in release mode the files follow the link) back as they were before the oldest of them. This happens as the rollback's own content transaction, so a rollback refused by the supervisor puts it back too. It is refused, with the reason and nothing changed, when:

- a pack was changed since its deployment (an edit by hand or from the Studio is never overwritten);
- a needed undo record was pruned, or its files are missing;
- a content transaction on the way was recorded before 1.0.3 (it doesn't name the release it replaced);
- after the rollback, a pinned pack would not match its pin.

**An interrupted rollback** (1.0.4) is resolved at the next start, before any pack loads, by where the link is, never by the content transaction alone:

- **The link names the target:** the rollback took effect. Its content and pins stay; it is finished (content committed, records marked undone, last known good, journal `rolled_back`).
- **The link names the release it started from:** it never took effect. Its content is reverted, and it is recorded `failed`; it can simply be run again.
- **Anything else:** the server refuses to start (exit 78) for an administrator.

In-process, a link move the activator had recorded (`rolling_back`) is completed first; a supervisor does that before it starts the server.

The way forward is then to deploy the target again (`update fetch`/`validate`/`apply`, approving its pins), or to restore the packs and content.lock by hand. After a rollback, last known good is the target if it was verified before (or is the baseline). An automatic rollback goes back to the release the failed deployment replaced, whose content was just put back with it, and only otherwise to last known good.

The supervisor's policy (`deployment.rollback_policy`):

- `auto_on_crash` rolls back a crash, hang or failure during the window when the schema allows.
- `manual` stops for an administrator. A failed copyover deployment's content is then *held*, not reverted, until the administrator decides.

## Checking a release before it is made

`rake validate` runs every check on this machine: [DEVELOPMENT.md](DEVELOPMENT.md#validating-a-release). No outside service takes part.

### With a GitHub repository

Only for servers that set one. The deployment system reads the commit's checks when it fetches (`deployment.ci`): every page of its check runs and (1.0.3) its commit statuses, for CI systems that report statuses instead.

- **Automatic deployments** only promote commits whose CI passed (`require_for_automatic`, default on). This is checked when the release is fetched and again at its scheduled apply.
- **Manual applies** can be required to pass too (`require_for_manual`).
- **Required checks:** `required_checks` names the check runs or status contexts that must succeed. Empty means everything reported must pass, and at least one must exist.
- **Never a pass** where CI is required: no CI record (a local source, `ci.check: false`, nothing reported), CI unavailable, a pending or failed check or status, more results than can be read, or a record for another commit.

## Commands

All commands need the `admin` capability and are audited. Long operations reply at once and report when they end.

| Command | Purpose |
|---|---|
| `update import [<file or folder>] [as <id>] [--sha256 HEX]` | Stage a release from this machine; alone, list what there is ([local releases](#local-releases)) |
| `update check [ref]` / `versions` / `changes [ref]` | Background GitHub queries |
| `update fetch [ref] [--sha256 HEX] [--local FILE]` | Background fetch; `--local` takes an archive or directory from `deployment/engine/inbox/` |
| `update validate [id] [--skip-tests --exception REASON]` | Background validation on a snapshot copy |
| `update ops [id]` / `update cancel-op ID` | Operations, progress and result; cancel one (its processes are killed) |
| `update status` | Mode, releases, transaction, migration, content transaction, backup and snapshot verification, isolation, heartbeat, watchdog, attempts, pending recovery, interventions |
| `update diff [id]` | Files and systems a staged release changes |
| `update apply [id] [--approve DIGEST] [--approve-migration] [--approve-content-pins]` | Deploy (background preparation, then activation) |
| `update hotboot [id] ...` | Deploy through a copyover |
| `update schedule <seconds> [id] [--approve DIGEST]` / `update cancel` | Countdown (bound to the validated digest) |
| `update rollback [id] [--hotboot]` | Roll back (schema-compatible only); without `--hotboot` it takes effect at the next restart or `copyover` |
| `update history` / `logs` / `config` / `reset-attempts` | History (in-flight first), logs, redacted config, attempt counter |

The Studio's **Administration → Updates & Deployment** uses the same service and shows the same status (*Transactions & Recovery*). Its routes are listed in [STUDIO.md](STUDIO.md).

## Copyover: what is preserved

**Kept:**

- Telnet and WebSocket descriptors and sessions;
- TLS/WSS sessions with `tls.front: true`;
- negotiated protocol state (MCCP is renegotiated);
- login-menu and link-dead sessions;
- all persistent state.

**Not kept:**

- in-process TLS (`tls.front: false`): players are told to reconnect;
- transient combat loops;
- unpersisted timers and pending invitations;
- Studio sessions.

A session that fails to come back fails the verification. A live content update keeps every connection. A rollback after a crash is a cold restart.

## Credentials

The GitHub token comes from `YAMIMUD_GITHUB_TOKEN` or a 0600 `token_file` under `shared/secrets/`, never YAML.

- **Where it goes:** to a fetch worker on stdin only, never through the environment or the operation file. Validation and candidate processes never get it.
- **Where it never appears:** logs, operations, events, Studio responses or HTTP error messages.
- **Candidates' configuration:** has secrets stripped.

## Configuration

Deployment ships off (`enabled: false`, no repository). Set `enabled: true`
and your own `repository`, and keep that change when installing a release by
hand. `auto_check` and `automatic_deploy` stay off: nothing is fetched or
applied until staff ask.

```yaml
deployment:
  enabled: true
  repository: "owner/YamiMUD"
  automatic_deploy: false
  maintenance_window: "03:00-05:00"   # automatic deploys only inside it
  health_check_timeout: 30
  rollback_policy: "auto_on_crash"    # or manual
  validation:
    isolation: "required"             # production: refuse unisolated candidates
    network: "deny"
  ci:
    required_checks: ["Unit tests (Ruby 3.3, ubuntu-24.04)", "Deployment regression (Linux ubuntu-24.04)"]
game:
  content_dir: "auto"                 # the current release's content under the supervisor
storage:
  data_dir: "shared/data"
  backup_dir: "shared/backups"
```

Every key, with its default and limits, is in `config/yamimud.yml` and [reference/CONFIGURATION.md](reference/CONFIGURATION.md).

## Known limitations

- **Candidate versions.** Validation needs candidates that include the deployment hardening.
- **Isolation needs Landlock.** On kernels without it, candidates can't be isolated (`automatic` runs them and says so; `required` refuses them). Network isolation needs Landlock ABI 4. Candidate tests that open TCP connections fail under `network: deny`.
- **Live reload coverage.** Live content reloads only cover packs in `game.content_dir`. Under Landlock that must be `auto` or `current/content` (copy mode needs a writable directory). Packs of your own that no release contains need a content directory of their own, which the sandbox keeps read-only: such a server is updated with the server stopped.
- **Crash rollbacks** are cold restarts (connections drop; saved progress is kept).
- **In-process mode** has no automatic restart. A controlled restart (exit 75) there needs someone to start the server again.
- **Adopted servers** (after a supervisor restart) report no exit status. A clean stop and a crash are told apart by the data directory's crash marker.
- **Releases before 1.0.10** have no expansion step: a 1.0.8 or 1.0.9 server's own `update apply` can't deploy a release with an expansion (its validation's boot check reports the pending expansion and fails). Upgrade such a server once offline (stop it, install 1.0.10, `bin/yamimud --expand-seeds <pack>` then `--apply`, start), or upgrade the engine first with the old content and then deploy the content.
- **Migration recovery** never downgrades data. After a part-way failure an administrator decides, typically restoring the recorded backup offline.
- **Unknown Studio draft state** counts as a conflict.
- **CI gating** depends on GitHub's check runs being readable with the configured token.
