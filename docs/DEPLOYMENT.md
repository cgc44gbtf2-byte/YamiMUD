# GitHub-Integrated Live Update & Deployment

YamiMUD can discover, stage, validate, back up, activate, verify and roll back engine and content updates from GitHub (`lib/yamimud/deployment/`), without an in-place `git pull` over the running server. This document describes what it actually does since the deployment hardening (CHANGELOG, Unreleased), including what it can't do.

Summary of the rules it enforces:

- Long work (GitHub requests, downloads, extraction, hashing, candidate tests) runs in **background worker processes**; the game loop never waits for it.
- A release is identified by the **digest of its tree**. Validation, approval and activation are all bound to that digest; a staged tree that changed after validation is refused, and a promoted release id is never overwritten with different content.
- Moving the `current` link is **not success**. A deployment is `healthy` (and the release becomes *last known good*) only after the new server has passed its health checks for the whole verification window.
- Rollback is automatic only when the policy allows it **and** the target release runs on the production data's schema as it is now. Persistent data is **never** downgraded and an older snapshot is **never** restored automatically.
- Migrations never hot-boot: they run offline, in maintenance, under the supervisor.
- Landlock stays on. Activation under the sandbox goes through the external supervisor.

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
      inbox/                       # local archives an admin may stage (update fetch --local)
      ops/                         # background operations (state, progress, result)
      requests/                    # activation requests to the supervisor
      health/                      # verification reports
      history/  logs/
      journal.json                 # the deployment in progress
      attempts.json                # failed attempts (survive restarts)
      heartbeat.json               # pid, boot id, release, deployment, health
      deployment.lock              # flock; kept across the copyover exec
    supervisor/                    # written only by the supervisor (or in-process mode)
      pointer.json                 # activation record (undo information)
      releases/<id>.json           # release registry: digest, version, schema, verified
      last_known_good.json         # what actually ran healthy
      state.json                   # supervisor failures, deployment phase, intervention
      responses/  supervisor.json
```

Config, data, backups, logs, custom packs and secrets keep the same paths whichever release runs; validation fails (`production_paths`) when a configured path would resolve inside a release tree. A 1.0.0 `deployment/` directory is migrated to this split on first start.

## Activation modes

`update status` shows the mode:

| Mode | When | Who moves `current` |
|---|---|---|
| `supervisor` | started by `bin/yamimud-supervisor` (its heartbeat is fresh) | the supervisor, on the server's request |
| `in_process` | no supervisor and Landlock not active | the server itself |
| unavailable | Landlock active without a supervisor | nobody: deployments are refused with a message |

Under Landlock the server can read releases, `deployment/` and `shared/`, and can write only `deployment/engine/`. It cannot touch `current`, `releases/`, the registry or last known good. It writes a request, and the supervisor carries it out after checking the digest, the schema compatibility and the requesting pid. The supervisor is a small, unsandboxed process that only starts the server and acts on these requests; it does not load the world.

```bash
bin/yamimud-supervisor --config shared/config/yamimud.yml --root /srv/yamimud
bin/yamimud-supervisor --config ... --status               # its state, the pointer, last known good
bin/yamimud-supervisor --config ... --clear-intervention   # after an administrator has fixed things
```

## The deployment, step by step

1. **Fetch** (`update fetch [ref]`; background). A tag or branch is resolved to a commit SHA *before* downloading; only that commit's archive is accepted. The download streams to disk with size and time limits. Extraction (see *Archives*) writes `staging/<id>/`, and its manifest and digest are recorded.
2. **Validate** (`update validate [id]`; background). Checks are listed under *Validation*. The result is bound to the digest.
3. **Apply** (`update apply`, `update hotboot`, `update schedule`). This runs on the game loop, at a controlled boundary. In order:
   - re-hashes the staged tree and refuses it if it changed since validation;
   - refuses an approval given for another digest (`--approve DIGEST`, or the Studio's Apply);
   - checks the activation mode, migration rules, maintenance window, Studio publish activity and content conflicts;
   - takes the lock, opens the journal, makes and verifies a backup, saves everything, then requests activation.
4. **Activation.** The pointer record is written *before* the link moves: previous release, candidate, deployment and state `activating`. Then the tree is promoted (frozen; never overwritten), its digest is checked again, the link moves, and the state becomes `activated`. An interruption at any point (including a kill) is undone at the next start (`recover!`): `activating` goes back to the previous release.
5. **Copyover or reload.** An engine update copyovers into `current/bin/yamimud`, and the lock descriptor is handed to the new process. A content-only update is reloaded live as one transaction (see *Content updates*). Any failure before the new release is confirmed running puts every reference back: the link, the pointer, the content pins and the pack files.
6. **Verification.** The new server checks itself for `deployment.health_check_timeout` seconds, timed from *this* activation and not from when the process first started:
   - `engine_identity`: it runs the expected version and commit;
   - `engine_started`, `world_loaded`, `content_packs`;
   - `persistence`: a write/read probe;
   - `data_schema`, `listeners`;
   - `loop_responsive`: the worst loop lag must stay at or below `health_max_loop_lag`;
   - `sessions_restored`: every copyover session came back;
   - `services`;
   - `fatal_errors`: no errors were logged since the boot.

   The checks run at the start and every second through the window; any failure ends it. Only then does the deployment become `healthy` and the release last known good. Under the supervisor, both must agree: the server's report must name the boot the supervisor saw, and the supervisor must have seen heartbeats for the whole window.
7. **Failure.** See *Rollback and recovery*.

States: `activating` → `activated` → `copyover` → `verifying` → `healthy`, or `failed` / `rolled_back`; migrations use `maintenance`.

## Validation

All checks run against the staged tree, never the running one:

| Check | What it does |
|---|---|
| `structure`, `ruby_syntax`, `engine_version` | Required files present; every Ruby file compiles; VERSION readable. |
| `artifact_integrity` | The archive SHA-256 (when given) and the tree digest match what was fetched. |
| `ruby_version`, `dependencies` | The candidate's Ruby requirement (gemspec/Gemfile/`min_ruby_version`). Every gem locked in Gemfile.lock must be installed; a Gemfile without a lock fails (unpinned). |
| `schema_compatibility`, `copyover_compatibility` | Schema change (and a migration path for it); copyover format. |
| `permissions`, `disk_space`, `production_paths` | Readable tree, executable launcher; free space (statvfs) ≥ `min_disk_mb` + tree size; stable shared paths. |
| `candidate_config` | `bin/yamimud --check-config` of the candidate on an isolated copy of the configuration. |
| `content_packs` | `--check-content --strict` on the production packs overlaid with the candidate's. |
| `world_data` | `--fsck` (migrating if needed) on a **copy** of the production data. |
| `candidate_boot` | `--boot-check` on the data copy: world loaded, packs registered, persistence. |
| `automated_tests` | The candidate's tests (`test_files`, or its unit suite). |

The candidate runs in a scratch directory, with these protections:

- Its environment has only `PATH`, `LANG`, `TZ` and the `LC_*` variables: no token, no secrets.
- Network port 0.
- Paths point at the copies.
- It runs inside its own process group, with a timeout.
- Where Landlock is available, it runs in a nested jail that can write only the scratch directory, so its tests cannot modify production files.

Test results come from the minitest summary:

- Missing tests fail.
- Zero runs fail.
- Failures and errors fail.
- Skipped tests fail unless an administrator recorded an exception (`update validate --skip-tests --exception REASON`). The exception is bound to the digest and audited.

Validation needs a candidate that includes this hardening (it uses the launcher's `--check-config`, `--boot-check` and `--migrate`).

## Archives

Download and extraction are bounded, and the limits are enforced while reading (`deployment.archive.*`):

- compressed size;
- total uncompressed size;
- per-file size;
- file count;
- depth and path length;
- time.

The gzip stream must end properly; a truncated archive is refused. Entries that are refused:

- absolute paths and `..`;
- symlinks and hardlinks;
- devices and FIFOs;
- duplicate entries;
- unsupported types;
- a wrapper directory that doesn't belong to the resolved commit.

On any failure the partial download and staging directory are removed.

## Content updates

A content-only release whose changed packs are loaded can be reloaded without a copyover. This is one transaction across every changed pack.

**Refused (conflicts):**

- a configured pack that the release removes;
- a content directory the server can't write;
- pin changes without `--approve-content-pins`;
- Studio drafts in areas the release changes.

**How it runs:**

1. All packs are staged and their definitions and cross-pack dependencies are checked.
2. Pins are updated together.
3. Packs reload in dependency order.
4. On any failure, every changed pack is put back: files, pins, and the packs already reloaded.

**What it leaves alone:**

- Custom packs (`shared/custom_packs/`).
- Player progress.
- Builder content: never overwritten.
- New packs are only added; a removed pack is never unloaded silently.

**When it can't be atomic:** under Landlock, with `game.content_dir` outside `current/`, it falls back to a copyover or restart. Point `game.content_dir` at `current/content` for live reloads.

## Migrations (maintenance)

A release that changes the data schema is a migration. It is never hot-booted and needs both explicit approval (`update apply --approve-migration`) and the supervisor. Approval does not override any technical check: the migration path must be supported, and validation must have migrated a copy of the data successfully.

The server then:

1. announces the downtime;
2. refuses new connections;
3. saves everything;
4. makes and verifies a backup;
5. records the request and shuts down.

The supervisor activates the release and runs the candidate's own `bin/yamimud --migrate` (migrate, then fsck). It starts the new release only if that succeeded, and the new release is then verified like any other.

If the migration fails, the supervisor's next step depends on the data:

- If the data still has the old schema, the previous release starts again.
- Otherwise it stops and asks for an administrator. It names the pre-deployment backup, but restoring it is that administrator's decision (`bin/yamimud --restore NAME`, offline).

## Rollback and recovery

- **Rollback** (`update rollback [id] [--hotboot]`, or automatically) targets last known good, or a release you name. It is refused when:
  - that release's schema differs from the production data's;
  - the production schema can't be read.

  `--confirm-data-loss` no longer overrides this.
- **The supervisor's policy (`deployment.rollback_policy`):**
  - `auto_on_crash`: a crash or hang during the verification window rolls back, if the schema is compatible.
  - `manual`, an incompatible schema, or `max_attempts` failures in a row: the supervisor stops with exit code 3 and records that an administrator must intervene. It won't start again until `--clear-intervention`.
- **Persistence:**
  - Failure counters are stored in `attempts.json` and the supervisor's `state.json`, so they survive restarts of the server and of the supervisor.
  - Automatic deploys stop at `max_attempts`; `update reset-attempts` clears the counter.
- **Interruptions** are recovered at the next start:
  - an interrupted activation is undone;
  - an interrupted rollback is completed;
  - a deployment that was `copyover`/`verifying` when the process died is verified again, or failed.
- **Connections:**
  - A rollback by copyover, which the server does itself when verification fails, keeps players connected.
  - A rollback after a **crash** is a cold restart, which drops connections; characters were saved before the deployment.
- **In-process mode** has no automatic restart after a crash; run under the supervisor in production.

## Commands

All commands need the `admin` capability and are audited. Long operations reply at once and report when they end.

| Command | Purpose |
|---|---|
| `update check [ref]` / `versions` / `changes [ref]` | Background GitHub queries |
| `update fetch [ref] [--sha256 HEX] [--local FILE]` | Background fetch; `--local` takes an archive or directory from `deployment/engine/inbox/` |
| `update validate [id] [--skip-tests --exception REASON]` | Background validation |
| `update ops [id]` / `update cancel-op ID` | Operations, their progress and result; cancel one (its processes are killed) |
| `update status` | Mode, current/running release, pointer, health, attempts, operations |
| `update diff [id]` | Files and systems a staged release changes |
| `update apply [id] [--approve DIGEST] [--approve-migration] [--approve-content-pins]` | Deploy |
| `update hotboot [id] ...` | Deploy through a copyover |
| `update schedule <seconds> [id]` / `update cancel` | Countdown (bound to the validated digest) |
| `update rollback [id] [--hotboot]` | Roll back (schema-compatible only) |
| `update history` / `logs` / `config` / `reset-attempts` | History (in-flight first), logs, redacted config, attempt counter |

The Studio's **Administration → Updates & Deployment** uses the same service. It follows operations with progress and cancel, records test exceptions, and Apply/Hotboot/Schedule send the approval of the validated digest. Its routes are listed in `docs/STUDIO.md`.

## Copyover: what is preserved

**Kept:**

- Telnet and WebSocket descriptors and sessions;
- TLS/WSS sessions with `tls.front: true`;
- negotiated protocol state (MCCP is renegotiated);
- login-menu and link-dead sessions;
- all persistent character and world state.

**Not kept:**

- in-process TLS (`tls.front: false`): players are told to reconnect;
- transient combat loops;
- unpersisted timers and pending invitations;
- Studio sessions.

A session that fails to come back fails the verification (`sessions_restored`).

## Credentials

The GitHub token comes from `YAMIMUD_GITHUB_TOKEN` or a 0600 `token_file` under `shared/secrets/`, never YAML. It is passed to a fetch worker on stdin only, never through the environment or the operation file. It is never given to validation or candidate processes. It is redacted from logs, operations, events and Studio responses.

## Configuration

```yaml
deployment:
  enabled: true
  repository: "owner/YamiMUD"
  automatic_deploy: false
  require_tests: true
  require_backup: true
  maintenance_window: "03:00-05:00"   # automatic deploys only inside it
  health_check_timeout: 30
  rollback_policy: "auto_on_crash"    # or manual
  max_attempts: 3
game:
  content_dir: "current/content"      # live content reloads under Landlock
storage:
  data_dir: "shared/data"
  backup_dir: "shared/backups"
```

Every key, with its default, is in `config/yamimud.yml`.

## Known limitations

- Validation needs candidates that include this hardening (the 1.0.0 launcher lacks `--check-config`, `--boot-check` and `--migrate`).
- Live content reloads only cover packs in `game.content_dir`.
- A crash rollback is a cold restart.
- In-process mode has no crash restart.
- GitHub JSON responses are size-checked after they are read (bounded by `MAX_JSON_BYTES`).
- An unreadable Studio draft state counts as a conflict.
