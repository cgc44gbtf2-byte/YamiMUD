# Diagnostics

What the server holds, what has changed since an earlier look, what should be gone and isn't, and how each connection is doing (1.3.0). For administrators, in the game and in the Studio. `perf`, `status`, `security` and `integrity` are as they were; this goes beside them.

## The server: `sysdiag`

| Command | |
|---|---|
| `sysdiag` | everything at a glance |
| `sysdiag memory`, `garbage`, `entities`, `activity`, `tasks`, `listeners`, `packs`, `saving`, `network` | one part in full |
| `sysdiag snapshot [name]` | keeps the numbers as they are now (12 are kept, until the server restarts) |
| `sysdiag compare <name> [name]` | what changed since, or between two |
| `sysdiag history` | the main numbers once an hour, for two days |
| `sysdiag tables` | the longest lists the engine's own parts keep |
| `sysdiag leaks` | looks for what should be gone (below) |

All but the last read counters the engine keeps anyway, and cost no more than `perf`.

### Is something growing?

1. `sysdiag snapshot morning`
2. Later, with about as many people online: `sysdiag compare morning`. It lists what changed, the largest changes first.
3. Memory that rises while nothing else does is usually Ruby keeping room it has already had; `heap used %` falls then. Entities, tasks or listeners that only ever rise are worth a look: `sysdiag tables`, then `sysdiag leaks`.

### What should be gone: `sysdiag leaks`

Goes through every object in memory and names what the game no longer knows but something still holds: characters who left, destroyed NPCs and things, closed sessions, fights that are over, timers and tasks whose owner is gone, listeners of packs that are not loaded.

**It holds the game up** while it looks: a few tenths of a second for a large world. So it runs only when an administrator asks, at most once a minute, and is written to the audit log. Nothing in the engine ever does it by itself.

A few objects right after people leave are normal: they go with the next full collection. The same ones an hour later are a leak; please report them with the lines shown.

Where passwords are hashed in Ractors (`security.hash_backend: ractor`, or `auto` on a system without `fork`, such as Windows), Ruby shows this search none of the game's objects. It says so then, and does not claim that all is well.

## Connections: `netdiag`

| Command | |
|---|---|
| `netdiag` | every connection: client, how it came, size, GMCP, what waits to go out, troubles |
| `netdiag <player or number>` | all about one: options agreed on and those never answered, character set, colors, compression, bytes and lines each way, the most that ever waited, what went wrong |
| `netdiag slow` | those that take nothing while something waits |
| `netdiag trouble` | those with protocol errors: cut off or oversized negotiations, unknown commands, malformed GMCP |

It never shows what anyone types, is sent or says, and no passwords: only counts and sizes. `gmcp watch` (docs/PROTOCOLS.md#watching-gmcp) shows messages, with its own rules.

## In the Studio

**Diagnostics** under Administration has the same, with the buttons *Keep these numbers*, *Compare* and *Look for what should be gone*.

## For packs and tools

`engine.diagnostics` answers `overview`, `take_snapshot(name)`, `compare(from, to)`, `connection_report(session)` and `leak_scan` with plain hashes.

## Testing clients

The tests in `test/integration/test_diagnostics.rb` play difficult clients: negotiations that arrive in pieces, a client that stops reading, GMCP that isn't JSON, a window of no size. Take them as a pattern for a client you have trouble with. Related: `test/integration/test_gmcp*.rb`, `test_webclient*.rb`.
