# Server Administration

Running a YamiMUD server: installing, configuring, keeping it up, and keeping it safe.

Other guides: [Player](PLAYER_GUIDE.md) · [Builder](BUILDER_GUIDE.md) · [Content packs](CONTENT_PACK_DEVELOPMENT.md) · [Engine](ENGINE_DEVELOPMENT.md) · [Index](../INDEX.md)

- [Installing](#installing)
- [Running](#running)
- [Updating](#updating)
- [Configuration](#configuration)
- [Clients](#clients)
- [Security](#security)
- [Capacity](#capacity)
- [Staff in the game](#staff-in-the-game)

## Installing

You need Linux and Ruby 3.1 or later. No database, gems, accounts or internet.

Step by step for an empty Ubuntu or Debian server, with the game started by systemd: [INSTALL.md](../INSTALL.md). In short:

1. Unpack the release's ZIP where the game should live and go into the folder.
2. `sha256sum -c SHA256SUMS` beside the archive checks that it arrived whole.
3. `ruby bin/yamimud --check-config`, then `ruby bin/yamimud`.
4. Connect to port 4000, make an account and a character, and type `bootstrap <token>` with the token the server printed.
5. Set your game's name, `tls.hostname`, packs and `game.start_room` in `config/yamimud.yml`.

**Coming from 1.0.0:** [Upgrading from 1.0.0](../OPERATIONS.md#upgrading-from-100).

## Running

[OPERATIONS.md](../OPERATIONS.md): [starting](../OPERATIONS.md#starting), [launcher options](../OPERATIONS.md#launcher-options), [hot reboot](../OPERATIONS.md#hot-reboot-copyover), [backups and restores](../OPERATIONS.md#backups-and-restores), [upgrading](../OPERATIONS.md#upgrading).

## Updating

From a folder, `.zip` or `.tar.gz` on the server itself, in the game: `update import`, `update validate`, `update hotboot`, `update rollback --hotboot`. How to set it up: [Local releases](../DEPLOYMENT.md#local-releases).

## Configuration

Every setting: [Configuration Reference](../reference/CONFIGURATION.md). Players' presentation defaults (theme, width, prompt, combat messages, screen reader): [presentation](../reference/CONFIGURATION.md#presentation) and [Presentation › Preferences](../PRESENTATION.md#preferences).

## Clients

Telnet (GMCP, MSDP, MSSP, MCCP2, MXP, MTTS, NAWS, CHARSET), TLS, WebSocket and the browser client: [PROTOCOLS.md](../PROTOCOLS.md).

## Security

[SECURITY.md](../SECURITY.md), [HARDENING.md](../HARDENING.md).

## Capacity

Measured players, latency and memory: [CAPACITY.md](../CAPACITY.md).

## Staff in the game

`help administration` and [COMMANDS.md](../COMMANDS.md#admins).
