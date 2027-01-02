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
| **GMCP** | `Core.Hello/Supports/Ping`, `Char.Name`, `Room.Info` (num, id, name, area, exits; works with Mudlet's mapper), `Comm.Channel.List/Text`, `Core.Goodbye`. Content packs can send anything (`api.gmcp`) and receive anything (`on :gmcp`). The server lists what it supports: [below](#what-the-server-supports). |
| **MSDP** | LIST / REPORT / UNREPORT / SEND / RESET, with built-in room and character variables and `msdp_variable` in the DSL. |
| **MSSP** | Server status for crawlers and directories (MudVault, TMC, Grapevine, MudStats), over Telnet and the plain-text `MSSP-REQUEST`. |
| **MXP** | Exits are clickable. Locked mode by default; only lines with links use secure mode, and players can't inject links. |
| **256 / truecolor** | `{c208}` and `{#ff8800}` markup, downgraded automatically to what the client supports (`color auto|16|256|truecolor|off`). |

Each protocol can be switched off under `protocols:` in the config. Players can type `client` to see what was detected.

## What the server supports

**Experimental (1.0.28).** In GMCP, a client tells the server which packages it handles (`Core.Supports.Set`). YamiMUD also says it the other way round: as soon as a client agrees to GMCP, the server sends its own `Core.Supports.Set`, listing the packages it can send or take. This is a YamiMUD extension, not part of any GMCP standard: a client may use it, and one that doesn't know it ignores it.

```
server  IAC WILL GMCP
client  IAC DO GMCP
server  Core.Supports.Set ["Achievements.Earned 1","Char.Login 1","Char.Vitals 1","Room.Info 1", ...]
server  Char.Login.Default {"type":["password-credentials"]}
client  Core.Hello {"client":"Mudlet","version":"4.19"}
client  Core.Supports.Set ["Char 1","Room 1"]
```

- **When.** Before any other GMCP message, without waiting for `Core.Hello`. Once for each agreement: a client that withdraws (`IAC DONT GMCP`) and agrees again is told again. A copyover keeps what was agreed, so nothing is sent again; a new connection is told. The list is not sent again if packages change while someone is connected.
- **Transports.** Telnet, TLS, and Telnet inside a WebSocket (`telnet.mudstandards.org`) as above. With the `gmcp.mudstandards.org` subprotocol choosing it is the agreement, and the list is the first TEXT frame. Clients without GMCP, and other WebSockets, get nothing.
- **Two lists.** The server's list is its registry (`engine.gmcp_packages`). The client's (`session.protocols.gmcp_supports`) comes only from the client's own `Core.Supports.Set/Add/Remove`. Neither changes the other, and `protocols.gmcp_strict_supports` filters by the client's list only: it never holds back the server's.

```yaml
protocols:
  gmcp: true
  gmcp_advertise_supports: true   # false: GMCP exactly as before 1.0.28
```

**Compatibility.** `Core.Supports.Set` from a server is unusual. A client should store or ignore it. If one misbehaves, switch it off. A client that sends the list back is taken at its word (those become the packages it supports) and is not answered.

### Versions

A package's version is a whole number from 1, and is raised only when its messages change so that an older client would misread them. New fields don't raise it. Every package is at version 1.

### Registering packages

A content pack registers what it sends with `api.gmcp` or takes with `on :gmcp`:

```ruby
gmcp_package "Desert.Weather"                               # version 1
gmcp_package "Desert.Map", version: 2, requires: "mudlet.map_url"
gmcp_package "Desert.Beta", enabled: false                  # registered, not listed
gmcp_package("Desert.Web") { |client| client.nil? || !client.telnet? }
```

| | |
|---|---|
| `version:` | 1 to 999; 1 if left out |
| `requires:` | one configuration key or several, which must all be set (not false, null or empty) |
| `enabled:` | false registers it without listing it |
| block | asked for each client, with its `Protocols::Client` (nil: the server in general); a block that fails leaves the package out |

A pack's packages go when it is unloaded and are replaced when it is reloaded. Two owners may register the same package: it is listed once, with the highest version. Listing a package changes nothing about sending it. Engine code uses `engine.register_gmcp_package(name, owner:, ...)`, `engine.unregister_gmcp_owner(owner)`, and `engine.gmcp_packages.enable(name, on, owner:)`; each system registers its own beside the code that sends them (`register_gmcp`). `engine.gmcp_packages.supported` is the list.

### Packages listed

Names cover the messages under them: `Char.Login` is `Char.Login.Default`, `.Credentials` and `.Result`. `Core` (`Hello`, `Supports`, `Ping`, `Goodbye`) is always there and isn't listed.

With every bundled pack loaded, 61:

| From | Packages (all version 1) |
|---|---|
| Engine | `Char.Name`, `Char.Login`, `Room.Info`, `Comm.Channel`, `Yami.Line` ([what a line is about](#what-a-line-is-about), *1.3.0*), `Yami.Input` and `Yami.UI` (GMCP WebSocket only, so 58 over Telnet) |
| Maps | `Yami.Map` ([Maps and navigation](MAPPING.md#gmcp)) |
| Statistics, resources, skills | `Char.Stats`, `Char.Vitals`, `Char.Resources`, `Char.Skills` |
| Combat | `Char.Combat`, `Char.Techniques`, `Char.Autotech` |
| Equipment | `Char.Equipment`, `Char.Inventory`, `Char.Crafting` |
| Vehicles | `Char.Vehicle` (with `environment` for vessels, 1.1.5) |
| Environments | `Char.Environment` ([what it says](ENVIRONMENTS.md#gmcp)), only with the pack `environments` *(1.1.5)* |
| Economy | `Char.Wallet`, `Economy.Notice`, `Economy.Shop`, `Economy.Market`, `Economy.Business`, `Economy.Trade`, `Economy.Shipment` |
| Appearance | `Room.Occupants`, `Char.Appearance`, `Char.Look` |
| Companions | `Companion.List`, `Companion.Status`, `Companion.Stats`, `Companion.Resources`, `Companion.Abilities`, `Companion.Equipment`, `Companion.Bond`, `Companion.Progression`, `Companion.Appearance` |
| Parties | `Party.Info`, `Party.Members`, `Party.Invites` |
| Notes | `Notes.Notify`, `Notes.Unread` |
| Extraction | `Extraction.Status`, `Extraction.Deposits` |
| Territory, property | `Territory.Here`, `Property.Here` |
| Warfare | `War.Status`, `War.Objectives`, `War.Territory`, `War.Contribution`, `War.Faction` |
| Construction | `Construction.Here`, `Construction.Projects`, `Construction.Structures` |
| Achievements | `Achievements.Summary`, `Achievements.Earned`, `Achievements.Progress`, `Achievements.Titles`, `Achievements.Season` |

`Yami.UI` is the [web client's](WEB_CLIENT.md#what-the-server-sends): sent only to a client that asks for it.

Listed only when configured under `mudlet:`: `Client.GUI` (`gui_url`), `Client.Map` (`map_url`), `Client.Media` (`media_url`), `External.Discord` (`discord_invite`, `discord_application_id` or `discord_status`). A pack that plays sounds without `media_url` registers `Client.Media` itself. A system switched off, without content, or with its `gmcp`/`protocol` setting off is left out.

## What a line is about

*(1.3.0)* A client that declares `Yami.Line 1` (`Core.Supports.Add ["Yami.Line 1"]`) is told what each line of text is about, just before the line:

```
Yami.Line {"category": "quest"}
Yami.Line {"category": "communication", "channel": "say"}
Yami.Line {"category": "economy", "reply": true}
Yami.Line {"category": ""}
```

It holds for everything that follows, until the next one; an empty category is a line about nothing in particular. `reply` marks the answer to something this player typed: show it where they typed it. `channel` is the channel of `communication`. The [categories](PRESENTATION.md#what-a-line-is-about) are the same everywhere. The text is sent as ever, in order and only once, so a script that fails to understand loses nothing. Clients that do not declare it get no messages.

In Mudlet: `sendGMCP('Core.Supports.Add ["Yami.Line 1"]')`, then an event handler for `gmcp.Yami.Line` that notes `gmcp.Yami.Line.category`, and a trigger for every line that copies it to a miniconsole of that name.

## Connections that misbehave

`netdiag` *(1.3.0)* shows each connection's client, agreed options, options asked for and never answered, buffers and protocol errors: [Diagnostics](DIAGNOSTICS.md#connections-netdiag).

## Watching GMCP

For staff (`admin`), to find out what a client sends and takes (1.0.29). `users` lists connections with their clients and hosts; `gmcp` adds:

| Command | Shows |
|---|---|
| `gmcp` | every connection: its client, whether it uses GMCP, how many packages it has declared |
| `gmcp <player>` | one player's client and what it declares (a connection's number works too) |
| `gmcp server` | the packages the server supports |
| `gmcp watch <player>` | that player's messages as they pass, `sent` and `received` |
| `gmcp watch new` | the same for every connection opened from now on, from its first message |
| `gmcp stop` | ends it |

It is not for reading what people write. Login credentials are hidden, as is any field that looks like a password or token, and of written text (channels, tells, notes) only the length is shown. Admins can't watch staff of their own rank or above, and a connection stops being shown when such a person logs in on it; owners can watch anyone. Starting to watch is written to the audit log. A watch ends after 10 minutes or 500 messages, shows at most 20 a second, and doesn't survive a copyover.

## Mudlet

Mudlet works out of the box: GMCP, MSDP, MSSP, MTTS, NEW-ENVIRON, CHARSET, MXP, MCCP and EOR prompts. In addition:

- **Secure connection prompt:** MSSP advertises the TLS port (`TLS` and `SSL`), so Mudlet offers to switch to an encrypted connection.
- **GMCP login:** the server announces `Char.Login.Default {"type":["password-credentials"]}`. Mudlet then logs in with the profile's stored name and password. Giving a character name goes straight into the game.
- **`Client.GUI`** (auto-install a UI package), **`Client.Map`** (map download), **`Client.Media.Default`** and `api.media_play/stop/load` (sound and music), and **`External.Discord.Info/Status`** (rich presence). All are configured under `mudlet:`.

## MudVault and other MUD listings

Directories read your game's details through MSSP. NAME, PLAYERS (live) and UPTIME (boot time, preserved across copyovers) are sent automatically, along with CODEBASE, PORT, TLS/SSL, protocol flags, colour and charset support, and world statistics (areas, rooms, mobiles, objects, help files, races, classes, skills). Add descriptive fields such as GENRE, GAMEPLAY, STATUS, WEBSITE, DISCORD, CONTACT, CREATED, LANGUAGE, LOCATION, HOSTNAME and ICON under `mssp:` in the config; anything there overrides the defaults. MudVault's MSSP test tool needs only your host and port.
