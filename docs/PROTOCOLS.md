# Client protocols

What clients can negotiate, and the Mudlet and MUD-directory integrations. Each system adds its own GMCP packages and MSDP variables (see its document); companions, for example, send `Companion.*` to their owners ([COMPANIONS.md](COMPANIONS.md#gmcp)), parties `Party.Info`, `Party.Members` and `Party.Invites` to their members ([PARTIES.md](PARTIES.md#gmcp)), notes `Notes.Unread` and `Notes.Notify` to readers ([NOTES.md](NOTES.md#gmcp)), extraction `Extraction.Status` and `Extraction.Deposits` to players ([EXTRACTION.md](EXTRACTION.md#gmcp)), territory `Territory.Here` ([TERRITORY.md](TERRITORY.md#gmcp)), and property `Property.Here` ([PROPERTY.md](PROPERTY.md#gmcp)); skills send `Char.Skills` to the player's own client ([SKILLS.md](SKILLS.md#gmcp)). Combat sends `Char.Combat` to the player's own client; *(1.0.12)* it also carries a ranked foe's `boss` block, the player's `effects` with their time left, and `cooldown_names`, which the web client's combat HUD draws ([PRESENTATION.md](PRESENTATION.md#combat-hud)).

Everything is negotiated per connection. Plain Telnet clients see none of it.

| Protocol | What it does |
| --- | --- |
| **WebSocket** | RFC 6455 listener (`websocket.port`, default 4080) with the mudstandards.org subprotocols `telnet.mudstandards.org`, `gmcp.mudstandards.org` and `terminal.mudstandards.org` (or plain text frames), optional `wss://`, an Origin allowlist, and a built-in browser client. Advertised through MSSP `WEBSOCKET`. |
| **TLS front** | TLS (and `wss://`) is terminated in a helper process that survives copyover, so encrypted players stay connected through hot reboots. |
| **TLS** | Second listener (`tls.port`, default 4443). Use your own certificate or an auto-generated self-signed one for `tls.hostname`: a domain or an IP address (several, comma-separated), made again if the names change. Non-blocking handshake with a timeout. |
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

## Mudlet

Mudlet works out of the box: GMCP, MSDP, MSSP, MTTS, NEW-ENVIRON, CHARSET, MXP, MCCP and EOR prompts. In addition:

- **Secure connection prompt:** MSSP advertises the TLS port (`TLS` and `SSL`), so Mudlet offers to switch to an encrypted connection.
- **GMCP login:** the server announces `Char.Login.Default {"type":["password-credentials"]}`. Mudlet then logs in with the profile's stored name and password. Giving a character name goes straight into the game.
- **`Client.GUI`** (auto-install a UI package), **`Client.Map`** (map download), **`Client.Media.Default`** and `api.media_play/stop/load` (sound and music), and **`External.Discord.Info/Status`** (rich presence). All are configured under `mudlet:`.

## MudVault and other MUD listings

Directories read your game's details through MSSP. NAME, PLAYERS (live) and UPTIME (boot time, preserved across copyovers) are sent automatically, along with CODEBASE, PORT, TLS/SSL, protocol flags, colour and charset support, and world statistics (areas, rooms, mobiles, objects, help files, races, classes, skills). Add descriptive fields such as GENRE, GAMEPLAY, STATUS, WEBSITE, DISCORD, CONTACT, CREATED, LANGUAGE, LOCATION, HOSTNAME and ICON under `mssp:` in the config; anything there overrides the defaults. MudVault's MSSP test tool needs only your host and port.
