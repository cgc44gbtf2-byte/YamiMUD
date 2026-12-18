# Deployment Recovery and Migrations

What happens when a deployment, a content update or a migration is interrupted (a crash, a power loss, a killed supervisor, a failed copyover, a failed health check), and what an administrator does when the system stops for one. The deployment itself is described in [DEPLOYMENT.md](DEPLOYMENT.md).

## The principles

1. **Durable first.** Everything needed to undo or finish a step is written to disk (fsynced) before the step:
   - the deployment journal;
   - the activation pointer;
   - the content transaction;
   - the migration record.
2. **Idempotent recovery.** Every recovery step is safe to run again after it was itself interrupted.
3. **Never backwards on data.** No automatic recovery downgrades the data, restores a backup, or discards saved progress.
4. **Stop when unsure.** When safe recovery can't be guaranteed, nothing starts. The supervisor exits 3 (intervention), a server exits 78 (blocked), and `update status` / `bin/yamimud-supervisor --status` say why.

## What is recovered automatically

| Interrupted | Found by | Recovery |
|---|---|---|
| Activation (`activating`) | supervisor or in-process start | the previous release is put back (`pointer.json`) |
| Rollback (`rolling_back`) | same | completed |
| Preparation (worker killed) | next start | the operation is marked failed, its processes killed, its files removed; nothing had changed |
| Content swap, part-way (copy mode) | pre-boot recovery (before any pack loads), or the supervisor | swapped packs and content.lock put back from their recorded copies |
| Live content reload, then a crash | supervisor (before the restart) and pre-boot recovery | content and pins put back; the link rolled back (schema-compatible only) |
| Copyover into a new release, which fails or hangs | the old process (exec error) or the watchdog | content and pins, then the link, put back; rollback by copyover or restart |
| Manual rollback interrupted (1.0.4) | pre-boot recovery (before any pack loads) | by the link: at the target, completed (content and pins kept, `rolled_back`); at the source, undone (`failed`); elsewhere, the start is refused for an administrator |
| Finalization interrupted after verification passed (1.0.3) | pre-boot recovery, the journal check at start, the supervisor | finished: last known good already names the deployment, so its content commit, journal (`healthy`) and supervisor state are completed; never rolled back |
| Verification interrupted (crash, power loss) | pre-boot recovery (in-process), or the next supervisor | handled as a failed verification: content, pins and link put back before packs load. A migrated release is started and verified again instead (its data can't go back) |
| Health verification failed | the server itself | live: packs reloaded from their previous files in the same process, then the link put back whatever the rollback policy (a live update never leaves the link on an unverified release). Otherwise: content and pins put back, then rollback (policy permitting). If the registries can't be trusted: a controlled restart (exit 75) |
| Supervisor killed while the server runs | the next supervisor | the server is adopted, not duplicated |
| Unanswered activation requests | the next server start | cancelled: never carried out later |
| Snapshot or validation scratch left behind | next start / operation end | removed |

An open content transaction is **kept** at a start only when that start is the one its deployment asked for:

- the copyover the deployment executed;
- the restart into the activated release (`restart_pending`);
- the migrated release's start.

Any other start puts the previous content back first. A transaction recorded `committing` is the exception: it was verified, so the commit is finished instead. A transaction held for an administrator (manual rollback policy) is never reverted by another deployment: a new apply is refused until it is resolved.

Offline tools (`bin/yamimud --migrate`, `--fsck`, `--restore`) refuse to migrate managed data outside the supervisor's migration step (exit 78), so a migration can't happen behind the deployment system's back.

## Migrations

The states are described in [DEPLOYMENT.md](DEPLOYMENT.md#migrations). The records:

- **Server side:** `deployment/engine/migration.json` (`pending`, `preparing`, `quiescing`).
- **Supervisor side:** `deployment/supervisor/migration.json`, from `backing_up` on.
- **History:** each record keeps every transition with its time and detail (`bin/yamimud-supervisor --status`).

Interrupted at each state, the next supervisor (or the next start) does this:

| State | The data | Recovery |
|---|---|---|
| `pending`, `preparing` | unchanged | Recorded `failed` at the old release's next start; it runs on. The new release is refused. |
| `quiescing` | unchanged | The supervisor takes it over when the server has stopped. Without a supervisor, the old release's start records it `failed`. |
| `backing_up` | unchanged | The backup is taken again (a verified one already recorded is reused). If it can't be made or checked: `failed`, and the previous release, content and pins run again. |
| `activating` | unchanged | Needs a verified backup recorded (else `failed`); activation is idempotent. |
| `migrating` | possibly part-migrated | `--migrate` again: each schema step is one journalled transaction (schema bump included), so it continues where it stopped. It fails before any step: `failed` (data unchanged; previous release back). It fails after one: `intervention_required`. |
| `validating` | migrated | Checked again (fsck, schema). A failure: `intervention_required`. |
| `starting`, `verifying` | migrated | The migrated release starts and is verified again (a new window). A failure: `intervention_required` (the data can't go back). |
| `expanding` (1.0.10) | possibly expanded | `--expand-seeds --apply` again. An expansion is one journalled transaction: either all of it is in the data or none of it, and an applied one is never applied twice. If it fails before the data changed (the ledger and the journal show nothing new): `failed`, previous release back. If it fails after: `intervention_required`; the verified pre-deployment backup holds the world from before. |
| `validating` with expansions (1.0.10) | expanded | `--fsck`, then `--expand-seeds --verify` (every pending expansion applied, the world valid). A failure: `intervention_required`; nothing starts. |

While a migration is unfinished, nothing else starts:

- `bin/yamimud` (any release) exits 78 with the reason.
- The offline data tools refuse too (`--fsck`, `--create-owner`, `--set-role`, `--migrate`). `--restore` stays available, because restoring a backup is how an administrator goes back.
- Only the supervisor's own steps run (they carry `YAMIMUD_MIGRATION_ID`).
- Once the data is migrated (`starting`, `verifying`), only the migrated release may start. The previous one can't run on the new schema anyway.

Every migration needs a **verified** backup of the final data. It is taken by the supervisor after the server stopped, so nothing done before the stop is missing from it. Without that backup the migration doesn't run.

## When the system stops for you

`update status` (or the Studio's *Transactions & Recovery*) and `bin/yamimud-supervisor --status` show:

- the intervention reason;
- the pre-deployment or pre-migration backup;
- the migration record and the content transaction;
- what is pending.

Typical cases:

- **A migration failed part-way** (`intervention_required`, data at an intermediate schema). The recorded backup holds the data from before the migration. With the supervisor stopped (it exited 3):
  1. Run `bin/yamimud-supervisor --clear-intervention`. This records the migration as `failed` (cleared by an administrator) and lifts the start block. It never resumes or restores anything by itself.
  2. Choose one:
     - Finish forward: fix the release (or the data) and run the release's `bin/yamimud --migrate` yourself.
     - Go back: `bin/yamimud --restore <backup>`, which checks the backup first and keeps the current data aside. Then point `current` back at the previous release (`ln -sfn releases/<previous> current`, as the supervisor's user; the migrated release would refuse to start on restored data).
  3. Start the supervisor again.
- **A content transaction couldn't be reverted** (`revert_failed`; the server exits 78). The record lists the packs and the problem. Put the packs back from `<pack>.deploy-prev`, and content.lock from `deployment/engine/content_tx/<id>/content.lock.prev`. Then remove `deployment/engine/content_tx.json`.
- **The server keeps failing to start** (max attempts, or too many restarts). Read the supervisor log (`deployment/engine/logs/supervisor.log`) and the server log, fix the cause, then `--clear-intervention`.
- **A world expansion failed after changing the data** (1.0.10, `intervention_required`). `bin/yamimud --expand-seeds <pack>` shows the ledger: what was completed, skipped or failed. Finish forward (fix the cause and run `--expand-seeds <pack> --apply` again, or `--skip-conflicts` and link the rest in the Studio), or go back by restoring the recorded backup offline. Then `--clear-intervention`.
- **Rollback past an expansion** (1.0.10) is refused: the release (or, in copy mode, the packs the rollback would put back) doesn't know an expansion the world has had. Going back means restoring the pre-expansion backup, deliberately, offline.
- **Manual rollback policy.** A failed deployment stops for you. Its content is held (not reverted) until you decide: `update rollback` puts it back with the release, or deploy a fix.

Recovery never needs editing the supervisor's records by hand. Clearing an intervention is the only reset.

## Exit codes

| Program | Code | Meaning |
|---|---|---|
| `bin/yamimud` | 75 | a deployment asked for a clean restart (the supervisor restarts it) |
| `bin/yamimud` | 78 | refused to start: an unfinished migration or content transaction |
| `bin/yamimud-supervisor` | 3 | administrator intervention required (it won't start until `--clear-intervention`) |

## Testing recovery

The regression suite exercises every case above:

- **Real processes** (`test/integration/test_deployment_recovery_e2e.rb`, `test_deployment_supervisor.rb`):
  - the supervisor, launcher and servers are real;
  - crashes are real SIGKILLs at named points (`YAMIMUD_TEST_CRASH_AT`: `content:reloaded:<pack>`, `content:swapped:<pack>`, `content:pins`, `migration:<state>`);
  - hangs are real.
- **Unit level, with real subprocesses** (`test/unit/test_deployment_migration_recovery.rb`, `test_deployment_reliability.rb`): interruptions after every durable migration state, using the Faults points `migration_state`, `content_swap` and `content_pins`.

- **Slow steps** (1.0.2): `YAMIMUD_TEST_DELAY_AT="<point>=<seconds>"` pauses the process at a named point (`boot:recovered`: after pre-boot recovery, before packs load), to test slow boots against the watchdog.

The crash and delay points act only when their environment variable is set.
