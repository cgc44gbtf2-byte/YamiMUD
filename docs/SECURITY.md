# Security model

A summary; the full hardening report is [HARDENING.md](HARDENING.md), and the Studio's own model is in [STUDIO.md](STUDIO.md#security).

- **Hardening:** scrypt hashing in worker processes, rate limits per IP and per account, owner bootstrap token, owner-only files, an audit log (`log/audit.log`), a watchdog, recursion limits and circuit breakers. Details are in [docs/HARDENING.md](HARDENING.md).
- **Roles:** `player` (play), `builder` (build, only in areas listing them), `admin` (build anywhere, administration), `owner` (also hot-reloads content and grants any role). Admins can only manage roles below their own.
- **Staff commands follow the Studio's rules** *(0.27.0)*. A build command that acts on something checks who may act on it (`Commands::Builtin::StaffAccess`): players and what they carry are admins'; NPCs, objects, vehicles, shops and environment scopes belong to whoever builds their area; players' vehicles are admins'. Since 0.27.1 "a player's" has one definition for commands and the Studio (`YamiMUD::Ownership`): a character, a companion a player owns or controls, a vehicle a player owns, co-owns or rents, an item bound to a character or account, a player's corpse, and anything held by one of these; destroying something also checks what is inside it. Commands that act on players everywhere (`companionadmin`, the listing and ownership parts of `vehicleadmin`, combat's engagement views) are admins'. `test/integration/test_permission_audit.rb` holds who may do what for every command and every Studio route as tables, and fails on a new staff command or route until it is classified.
- **Kernel sandbox:** on Linux 5.13+ the whole server process (and its helpers) runs under a Landlock filesystem sandbox: it can write only its data, log, backup and fallback directories, read only Ruby, system libraries, `/etc` and its own files (and, 1.0.20, the resolver's and TLS's files by name, wherever their links lead: on Ubuntu `/etc/resolv.conf` points into `/run` and the certificate store into `/usr/share/ca-certificates`; each file is allowed through its link, nothing beside it), and execute nothing but the Ruby interpreter (for copyover). Content code that tries to read keys or other users' files gets `EACCES` (`security.landlock`).
- **Content pinning:** `bin/yamimud --pin-content` records SHA-256 hashes of the approved content packs; afterwards boot, `reload` and copyover refuse changed code until the operator approves it again (`game.content_pinning`).
- **No in-game code execution.** There is no `eval` command. Builders work only with data: text, flags, JSON property values and *names* of behaviours that trusted developers defined. Executable Ruby enters only through content pack files on disk, loaded by the operator. Content packs are therefore trusted code: the sandbox limits what they can reach outside the game, not what they can do inside it (Ruby cannot isolate code in-process).
- **World Building Studio:** off by default and loopback-only unless explicitly allowed. It uses the same login path and rate limits as Telnet, with HttpOnly SameSite=Strict session cookies, a CSRF token and an origin check on every change, and a strict Content Security Policy. Static files come from a fixed whitelist. Every request is authorized on the server with the same per-area and per-zone rules as the commands, so there is no cross-universe access. Every write is audited, and no Ruby is executed. Details are in [docs/STUDIO.md](STUDIO.md#security).
- Pack names and `include_file` paths are confined to the content directory. Storage paths are confined to the data directory.
- Config is loaded with `YAML.safe_load` (no objects, no aliases). JSON is parsed without object creation.
- Passwords use scrypt (memory-hard) with a per-user salt and constant-time comparison, hashed in worker processes; older PBKDF2 hashes are upgraded at the next login. Login responses take similar time whether or not the account exists. Clients hide password input via Telnet ECHO, retries included: an offer to take echo again while the client has not yet answered a WONT is queued and sent once it does (1.0.0; before, a retried password after "Incorrect password" or "Passwords did not match" was echoed). Web clients get a `Yami.Input` GMCP hint to mask the field. Login attempts are limited.
- Player input is stripped of control characters and escape sequences before any handler sees it. Players can use colour tags but not MXP link tags, so they can't plant clickable commands in chat.
- TLS 1.2 minimum by default. Telnet subnegotiation buffers, GMCP JSON nesting, MSDP nesting and NEW-ENVIRON variable counts are all bounded.
- **Deployment** *(1.0.1)*. Details are in [DEPLOYMENT.md](DEPLOYMENT.md) and [RECOVERY.md](RECOVERY.md).
  - **Landlock stays on.** The sandboxed server can write only `deployment/engine/`. It can't move `current` or change releases, the release registry or last known good. It asks the external supervisor (`bin/yamimud-supervisor`, a small unsandboxed process that starts and watches the server and acts on its requests). The supervisor checks each request:
    - its expiry;
    - that it wasn't cancelled;
    - the server's pid;
    - that the server's journal shows that deployment activating;
    - the validated digest;
    - the data schema.

    Without a supervisor, a sandboxed server refuses to deploy.
  - **Bound to the tree.** Releases are identified by a digest of their tree. Validation, approval, content pin approval, scheduling and activation are bound to it; promoted releases are read-only and never overwritten. A validation stops counting when production changes.
  - **Bounded input.** Downloads are size- and time-limited and pinned to a resolved commit SHA. GitHub JSON is size-limited while it streams, and redirects are limited. Extraction refuses traversal, links, duplicates and special files, and limits entries, sizes, depth and time as it reads.
  - **Candidate isolation** (`deployment.validation.isolation`: `required`, `automatic` or `disabled`). Candidates run on a verified copy of a consistent data snapshot, never the production data. Every run has a scrubbed environment (no token or secrets; secrets stripped from its configuration), its own process group killed on timeout or cancellation, and resource limits. Where the kernel allows, a nested Landlock jail adds:
    - writes only to its scratch copy;
    - execution of the Ruby interpreter only;
    - no TCP connections (ABI 4+);
    - scoped signals (ABI 6+).

    `required` refuses to run candidates unless all the configured isolation can be established, the network restriction included when it is configured (1.0.3), and an apply accepts only a validation made under it. `automatic` runs them and reports **NOT isolated**. The effective isolation is in every validation and in `update status`.
  - **Credentials.** The GitHub token reaches only the fetch worker, on stdin. It is redacted from logs, operations, events, Studio responses and HTTP errors.
  - **Permissions.** Every `update` command and `/api/deployment/*` route needs `admin` (`test_permission_audit.rb`) and is audited.
  - **CI** (1.0.3). Where CI is required (automatic deployments by default; manual ones with `deployment.ci.require_for_manual`), a missing, pending, failed, unreadable or mismatched CI record refuses the deployment. Check runs (every page) and commit statuses both count.
  - **Data.** Rollback never downgrades data, nothing restores a backup automatically, migrations need a verified backup, and an unfinished migration blocks every ordinary start.

## Production hosting recommendations

- **Run the server under the supervisor** (`bin/yamimud-supervisor`), with Landlock on (`security.landlock: on`), as a dedicated non-root user that owns the installation. Use the systemd unit `contrib/yamimud-supervisor.service`: systemd restarts the *supervisor* (`Restart=on-failure`), never on its exit 3, which means an administrator must decide (`RestartPreventExitStatus=3`).
- **Use a kernel with Landlock ABI 4 or later** (Linux 6.7+) so validation can deny candidates the network as well as the filesystem.
- **Set `deployment.validation.isolation: required`,** so a host change that loses Landlock stops deployments instead of running unisolated candidates.
- **Keep `game.content_dir` at `auto`** (or `current/content`) (content follows releases; live reloads work under the sandbox). Pin content (`bin/yamimud --pin-content`) and approve changed pins per release.
- **Keep `shared/` on one filesystem** with `deployment/` so snapshots are hard links (cheap), and leave room for at least two backups and two releases (`deployment.min_disk_mb`).
- **Leave `automatic_deploy` off** unless the repository's CI is required (`deployment.ci.required_checks`), and set a maintenance window.
- **Watch `update status`** (or the Studio's *Transactions & Recovery*) after deployments, and the supervisor log (`deployment/engine/logs/supervisor.log`).
