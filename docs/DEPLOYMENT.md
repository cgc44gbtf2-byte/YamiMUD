# GitHub-Integrated Live Update & Deployment

YamiMUD includes a pure-Ruby GitHub-integrated live update and deployment system (`lib/yamimud/deployment/`) that lets administrators discover, stage, validate, back up, activate, and roll back engine and content updates without performing an in-place `git pull` over the running server.

## Architecture & Release Directory Layout

Releases are staged and activated in isolated directories so production data, configuration, credentials, custom packs, TLS certificates, and backups are never overwritten by engine updates:

```text
yamimud/
  current -> releases/v1.1.0   # atomically swapped symlink
  releases/
    v1.0.0/
    v1.0.1/
    v1.1.0/
  shared/
    config/
    data/
    backups/
    logs/
    custom_packs/
    secrets/                   # mode 0700; 0600 token files
  deployment/
    staging/
    history/
    logs/
    journal.json               # active transaction journal
    last_known_good.json       # last verified healthy release
    deployment.lock            # exclusive flock preventing concurrent deploys
```

During copyover, YamiMUD explicitly executes `current/bin/yamimud` (the newly activated release) rather than re-executing the previous release path.

## Update Categories

Every fetched release is automatically classified:

- **Content Update** (`content`): changes only under `content/`, `config/`, `public/`, `docs/`. Eligible for live pack reload without restarting the server when loaded packs changed.
- **Engine Update** (`engine`): changes under `lib/`, `bin/`, `Rakefile`. Activated via controlled copyover into the newly staged release.
- **Migration Update** (`migration`): changes to `Migrator::CURRENT`, persistence/storage format, or major engine version. Requires explicit administrator approval (`--approve-migration` or Studio checkbox).

## Administrative Commands

All commands require the `admin` capability (`admin` or `owner` role) and are audited in `log/audit.log` and `deployment/logs/`:

| Command | Purpose |
|---|---|
| `update check [ref]` | Check GitHub for available updates |
| `update status` | Display current version, staged release, validation, schedule, lock, and last-known-good state |
| `update versions [limit]` | List available GitHub releases or tags |
| `update changes [ref]` | Display release notes and commit changes |
| `update fetch [ref]` | Download, verify, and stage a release in `deployment/staging/` |
| `update validate [id] [--skip-tests]` | Run isolated syntax, version, schema, pack, disk, permission, copyover, and test checks |
| `update diff [id]` | Show added, modified, and removed files and affected systems |
| `update apply [id] [--approve-migration]` | Back up, save state, activate release (live-reloads content-only updates or copyovers engine updates) |
| `update hotboot [id] [--approve-migration]` | Force activation through controlled copyover |
| `update schedule <seconds> [id]` | Schedule a deployment with global player countdowns |
| `update cancel` | Cancel a pending scheduled deployment and notify players |
| `update rollback [id] [--hotboot]` | Roll back `current` to a compatible previous release without reverting player data |
| `update history [limit]` | Show deployment history |
| `update logs [id] [limit]` | Show deployment logs (secrets redacted) |
| `update config` | Show deployment configuration with all secrets redacted |

## Copyover State Preservation Audit

YamiMUD extends its existing `Engine::Copyover` rather than replacing it, and never overclaims zero-downtime compatibility:

**Preserved across compatible copyover deployments:**
- Plain Telnet and WebSocket (`ws://`) socket descriptors and active sessions.
- TLS and WSS (`wss://`) sessions when `tls.front: true` (the default TLS front helper process holds the OpenSSL state across `exec`).
- Negotiated protocol state (GMCP, MSDP, NAWS, MTTS, MXP, EOR; MCCP is cleanly stopped and renegotiated).
- Login/character-menu sessions and link-dead characters.
- Character locations, inventories, equipment, stats, resources, skills, cooldowns, and RPG modifier lineage.
- All persistent world systems (economy, companions, mounts/vehicles, parties, notes, extraction, territory, property, warfare, construction, achievements).

**Not preserved (explicitly documented):**
- In-process TLS connections when `tls.front: false` — players are notified before copyover to reconnect; their characters remain safely saved/link-dead.
- Transient in-memory combat engagement loops (persistent injuries, states, and cooldowns are saved).
- Ephemeral unpersisted scheduler timers and pending party invitations.
- In-memory Studio HTTP sessions (administrators sign back into Studio after copyover).

## Production GitHub Setup

1. Create a non-root system user (for example `yamimud`) and initialize the `shared/` directories.
2. For private repositories, create a fine-grained GitHub personal access token with read-only **Contents** access to your repository.
3. Supply the token via environment variable (`YAMIMUD_GITHUB_TOKEN`) or a `0600` file under `shared/secrets/` referenced by `deployment.token_file`. Never put tokens in `config/yamimud.yml`.
4. Enable deployment in `config/yamimud.yml`:
   ```yaml
   deployment:
     enabled: true
     repository: "owner/YamiMUD"
     branch: "main"
     channel: "stable"
     automatic_deploy: false
     require_tests: true
     require_backup: true
   ```
5. Start the server under the external supervisor for automatic startup crash recovery:
   ```bash
   bin/yamimud-supervisor --config shared/config/yamimud.yml --root /srv/yamimud
   ```

## Studio Integration

In YamiMUD Studio, open **Administration -> Updates & Deployment** (visible to administrators). Every Studio endpoint (`/api/deployment/*`) enforces `admin` capability, CSRF protection, same-origin checks, and delegates to the same `Deployment::System` service as the in-game `update` commands.

## Failure & Crash Recovery Runbook

- **Validation or test failure:** Staging fails cleanly; `current` and production data are untouched.
- **Backup failure:** Deployment aborts before activation; nothing is changed.
- **Copyover crash on boot:** `bin/yamimud-supervisor` detects a crash within `deployment.health_check_timeout` and automatically repoints `current` to `last_known_good`, then restarts. `Engine#boot!` also runs `deployment.verify_startup_health!` on startup.
- **Manual rollback:** Run `update rollback --hotboot` (or `update rollback <release_id>`). YamiMUD refuses to downgrade across an incompatible data schema unless `--confirm-data-loss` is explicitly provided, and never automatically restores an older data snapshot. To restore data offline, stop the server and run `bin/yamimud --restore <backup_name>`.
