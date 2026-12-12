# YamiMUD Capacity

Measured with `bench/load.rb` against the real launcher (`bin/yamimud`) with production settings: fsync on, durable acknowledgement on, the Landlock sandbox active, epoll reactor, and metrics over HTTP. Version 0.6.0.

**Host:** 2 vCPUs, 8 GB RAM, Linux 6.18, Ruby 3.3.6. The load driver ran **on the same 2 CPUs** as the server (its own CPU is shown), so these numbers understate what the server alone can do.

**Workload:** each simulated player logs in, is placed in a random room of a 20 × 20 grid (400 rooms), then sends one command every *interval* seconds (jittered 0.5–1.5×): 60% moves, 25% `look`, 15% room `say`. Round-trip time is measured from sending a command to receiving the specific reply it causes (the destination room, the room, or "You say"). Room chatter does not count. Loop figures come from the server's own `loop.work_ms`, restricted to the 20-second measurement window (`/metrics.json?window=20`).

## Busy players: one command every 3 s

A very active player; this is several times the average command rate of a real MUD.

| Players | Commands/s | RTT p50 | p95 | p99 | Loop p50 | Loop p99 | Server CPU | Driver CPU | RSS |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 100 | 33 | 1.2 ms | 1.9 ms | 3.2 ms | 0.6 ms | 2.2 ms | 3.1% | 2.2% | 40 MB |
| 250 | 83 | 1.2 ms | 2.4 ms | 3.8 ms | 0.6 ms | 2.5 ms | 6.2% | 4.2% | 45 MB |
| 500 | 167 | 1.5 ms | 3.9 ms | 6.0 ms | 0.7 ms | 3.8 ms | 12.0% | 9.0% | 47 MB |
| 1000 | 333 | 2.4 ms | 6.3 ms | 9.2 ms | 0.8 ms | 5.2 ms | 24.1% | 23.1% | 55 MB |
| 2000 | 667 | 4.3 ms | 12.0 ms | 18.8 ms | 0.8 ms | 8.4 ms | 48.3% | 47.9% | 77 MB |

## Typical players: one command every 10 s

| Players | Commands/s | RTT p50 | p95 | p99 | Loop p50 | Loop p99 | Server CPU | Driver CPU | RSS |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1000 | 100 | 1.8 ms | 4.3 ms | 7.1 ms | 0.7 ms | 4.7 ms | 9.6% | 11.2% | 59 MB |
| 2000 | 200 | 2.6 ms | 7.1 ms | 10.7 ms | 0.9 ms | 6.1 ms | 18.8% | 28.8% | 72 MB |
| 3000 | 300 | 3.6 ms | 10.9 ms | 20.5 ms | 1.0 ms | 8.3 ms | 29.7% | 44.7% | 85 MB |
| 4000 | 400 | 5.4 ms | 16.5 ms | 26.7 ms | 1.2 ms | 12.2 ms | 46.1% | 60.7% | 94 MB |

No connections were lost at any level.

## Worst case: everyone in one room (`--crowded`)

Every `say` reaches every player, so output grows with the square of the player count.

| Players | RTT p50 | p95 | p99 | Loop p99 | Server CPU |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 100 | 2.3 ms | 6.1 ms | 7.3 ms | 4.9 ms | 2.4% |
| 250 | 3.2 ms | 11.0 ms | 13.4 ms | 7.9 ms | 6.5% |
| 500 | 5.9 ms | 18.9 ms | 23.8 ms | 14.5 ms | 18.8% |
| 1000 | 15.1 ms | 48.8 ms | 65.1 ms | 30.8 ms | 49.1% |

## 0.28.0: the whole engine

The tables above load only a bare grid pack. Since 0.9.0 the engine has gained combat, equipment, economy, vehicles, appearance, effects and companions, and each of them does something on a move, a look or a say. 0.28.0 measures with every content pack loaded (`--full`). It also measures with clients that accept GMCP as Mudlet does (`--gmcp`). Same host and workload: busy players, one command every 3 s.

| Every pack, plain telnet | 0.27.1 p50 | p95 | p99 | CPU | 0.28.0 p50 | p95 | p99 | CPU |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 100 | 5.5 ms | 10.6 ms | 15.8 ms | 12.1% | 2.0 ms | 3.7 ms | 5.7 ms | 5.9% |
| 500 | 7.6 ms | 32.4 ms | 67.5 ms | 48.2% | 2.4 ms | 6.0 ms | 9.5 ms | 20.3% |
| 1000 | 189.5 ms | 1,134.6 ms | 1,403.8 ms | 87.2% | 4.0 ms | 12.9 ms | 42.7 ms | 42.9% |
| 2000 | | | | | 187.2 ms | 588.4 ms | 798.5 ms | 97.9% |

| Every pack, GMCP clients | 0.27.1 | 0.28.0 p50 | p95 | p99 | CPU |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 500 | 256 of 500 disconnected while logging in (output buffer overflow) | 2.9 ms | 9.4 ms | 16.1 ms | 27.8% |
| 1000 | (not reached) | 5.9 ms | 32.3 ms | 86.3 ms | 60.2% |

| Everyone in one room, every pack | 0.27.1 p50 | p95 | p99 | CPU | 0.28.0 p50 | p95 | p99 | CPU |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 100 plain | 7.4 ms | 28.7 ms | 48.5 ms | 19.8% | 2.8 ms | 6.6 ms | 8.8 ms | 7.9% |
| 250 plain | 24.1 ms | 2,238 ms | 2,931 ms | 62.1% | 4.1 ms | 16.0 ms | 39.1 ms | 23.3% |
| 500 plain | 19,242 ms | 19,336 ms | 21,119 ms | 98.1% | 6.3 ms | 26.2 ms | 78.0 ms | 45.8% |
| 100 GMCP | 8.0 ms | 37.9 ms | 64.0 ms | 21.8% | 2.9 ms | 9.6 ms | 26.6 ms | 12.6% |
| 250 GMCP | 26.3 ms | 2,667 ms | 2,837 ms | 62.0% | 4.7 ms | 50.4 ms | 73.1 ms | 37.4% |

How to read these:
- **The core is unchanged.** The bare grid at 1,000 players measured 22.9% CPU in 0.27.1 and 18.9% in 0.28.0 (p99 7.9 and 8.0 ms).
- **A full server holds about 1,000 very busy players** on this 2-CPU host, which runs the load driver too. 2,000 saturates it.
- **Disconnections:** no connections were lost in any 0.28.0 run.
- **The save log is bounded.** Over four minutes at 500 players the data directory stayed at 0.68 MB, and the journal stays below its 1 MB checkpoint. Memory grew from 92 to 96 MB in those four minutes. A longer run would tell whether that levels off.
- **One unexplained spike.** One GMCP run at 1,000 had a single command take 3.3 s. A 30-second rerun had a worst case of 162 ms and no slow server iterations. The cause wasn't found, so the table shows the rerun.
- **Where the time goes:** `bench/load.rb --timing FILE` reports CPU per command, event handler and scheduled task inside the server, and CPU per thread. What changed, with these numbers before and after, is in [reports/0.28.0-performance.md](reports/0.28.0-performance.md).

## Reading the numbers

- **Verified on this 2-CPU host:** 4,000 concurrent players at a typical command rate (p99 27 ms) with the server using under half a core, and 2,000 very busy players (667 commands/s, p99 19 ms). The ceiling here is the shared machine: at the top levels the driver uses more CPU than the server.
- **Server cost:** about 0.7 ms of CPU per command at 1,000 busy players, all-in (network, the command, output to every recipient, writer and hash threads). Idle connections cost almost nothing per iteration, so the limit is commands per second, not players: roughly 1,400 commands/s per loop core with this workload.
- **Memory:** about 35 MB at boot plus 15–25 KB per connected player. The larger per-player figure at 100 players is mostly one-off heap growth.
- **What players do matters more than how many there are.** Crowded rooms and global channels cost one rendered message per listener.
- **Logins** are CPU-heavy by design (scrypt). The benchmark uses `scrypt_n: 1024` so that it can create thousands of accounts quickly. With the production default (32768), each login costs tens of milliseconds of CPU in a hash worker, not on the game loop, so a mass reconnect is limited by `security.hash_workers`.
- The game loop is single-threaded. Content code that does heavy work per command lowers these numbers in proportion; `loop.cpu_ms`, `loop.input_ms` and the slow-iteration log show where the time goes.

## 0.7.0 re-check and large worlds

0.7.0 adds work to every player command: movement rules, exploration history, darkness checks and richer GMCP. Re-measured with the same busy-player workload, capacity is unchanged:

| Players | RTT p50 | p95 | p99 | Loop p99 | Server CPU |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1000 | 2.3 ms | 6.3 ms | 8.7 ms | 5.3 ms | 23.0% |
| 2000 | 3.9 ms | 11.4 ms | 18.7 ms | 8.0 ms | 44.6% |

(A first 0.7.0 measurement at 2,000 players showed 56% CPU. `look` was checking for light sources in every room, even where no day/night is configured; a fast path fixed it.)

## 0.8.0 re-check

0.8.0 adds shop, faction and quest handling (one extra event subscriber on movement, which returns at once for players without active quests) and background jobs. Same workload:

| Players | RTT p50 | p95 | p99 | Loop p99 | Server CPU |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1000 | 1.3 ms | 3.3 ms | 5.4 ms | 2.8 ms | 13.2% |
| 2000 | 2.7 ms | 7.4 ms | 15.3 ms | 6.3 ms | 31.8% |

No connections were lost. Capacity is unchanged or better (run-to-run variation on this shared machine is around ±20%).

## 0.9.0 re-check

| Players | RTT p50 | p95 | p99 | Loop p99 | Server CPU |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1000 | 1.1 ms | 3.3 ms | 4.4 ms | 2.8 ms | 11.2% |
| 2000 | 2.5 ms | 6.7 ms | 9.9 ms | 5.0 ms | 28.2% |

No connections lost. The event bus and room broadcasts allocate less in 0.9.0 (see AUTONOMY.md), which helps here too. For 10,000 NPCs (4,000 autonomous) in 25,700 rooms with 200 simulated players, see `bench/autonomy.rb` and [AUTONOMY.md](AUTONOMY.md#11-performance).

For large worlds (21,403 rooms and 5,501 NPCs with routines and routes: generation, publishing while the game runs, boot, saving, pathfinding, maps), see `bench/world.rb` and [WORLD_BUILDING.md](WORLD_BUILDING.md#13-performance).

## Optimization history

### 0.6.0: the loop does work proportional to activity, not connections

Profiling at 2,000 busy players (with `bench/load.rb --profile`) showed most of the CPU going to work that grew with the *number of connections* on every iteration, even though only a few had anything to do.

| Cause | Share of profile samples | Fix |
| --- | --- | --- |
| Scanning every session/connection each iteration: input queued?, output pending?, buffered TLS bytes?, prompt needed?, closed?, and again in `compute_timeout` | ~35% | **Activity index** (`net/activity.rb`): connections mark themselves when a line is queued, output is queued or released, or they close; sessions mark themselves when they need a prompt. Each phase visits only marked connections. Only in-process TLS, handshaking and WebSocket connections are checked every iteration. |
| `IO.select` hands the kernel all sockets on every call (~250 µs at 2,000 sockets) | 9%, then 24% once the scans were gone | **epoll reactor** (`net/selector.rb`) through Fiddle: the interest list lives in the kernel; a wait costs ~3 µs plus the ready sockets. The wait releases Ruby's lock and is interrupted by signals. Sockets are deregistered before they close, and registrations are checked for ownership, so reused descriptor numbers are safe. `IO.select` remains the fallback (`network.selector`). |
| Memory baseline read from `/proc/self/status` (a multi-line parse) for every guarded section, that is, every command | ~4% | One-line `/proc/self/statm`, cached for 50 ms; the watchdog's own check still reads fresh. |
| Nested timeout safe points (`Session#write` → `Connection#write` → `raw_write` → `transmit`) each masked interrupts, with method calls to check state | ~5% | The outermost safe point masks once; state lives in module variables read without method calls. A content section entered inside a safe point resets the flag, so its own engine calls are still protected. |
| Colour rendering split text into lines and scanned each, translating each tag from scratch | ~9% | One substitution pass (per-line handling only for MXP link lines); each distinct tag string is translated once per colour mode. |
| Newline conversion used a regex on every write | ~3% | Plain string replacement when the text has no `\r`. |

Results for the same workload, before and after (busy players, one command every 3 s):

| | 0.5.0 | 0.6.0 |
| --- | --- | --- |
| 1,000 players: server CPU | 67.1% | **24.1%** |
| 1,000 players: RTT p95 / p99 | 11.7 / 16.3 ms | **6.3 / 9.2 ms** |
| 2,000 players: server CPU | 98.3% (saturated) | **48.3%** |
| 2,000 players: RTT p50 / p95 / p99 | 17.8 / 62.5 / 85.8 ms | **4.3 / 12.0 / 18.8 ms** |
| 3,000 typical players (one command every 10 s): server CPU / p99 | 94.0% / 37.5 ms | **29.7% / 20.5 ms** |

### 0.5.0: per-recipient allocation

The first measurement found about 15,000 object allocations per command and a GC on most iterations. The timeout safe-point wrapper allocated an interrupt-mask hash and argument splats on every call. Colour rendering, colour-depth detection, re-encoding and IAC escaping were all repeated for every recipient. Fixing these cut engine allocations about 33-fold.

## Running it

```sh
ruby bench/load.rb                                   # 100, 250, 500, 1000 players, 1 command / 3 s
ruby bench/load.rb --levels 1000,2000,3000 --interval 10
ruby bench/load.rb --crowded --levels 100,250,500    # worst case: one room
ruby bench/load.rb --phases                          # per-phase loop timings
ruby bench/load.rb --levels 2000 --profile prof.txt  # CPU sampling profile of the server (no gems needed)
YAMIMUD_PROFILE_ALLOC=1 ruby bench/load.rb --phases  # plus allocations per phase
ruby bench/load.rb --out results.json                # machine-readable results
ruby bench/load.rb --full                            # every content pack loaded (0.28.0)
ruby bench/load.rb --full --gmcp                     # clients accept GMCP, as Mudlet does
ruby bench/load.rb --full --timing t.txt             # CPU per command, event handler, scheduled task and thread
YAMIMUD_SAMPLE_TOP=150 ruby bench/load.rb --profile p.txt  # a deeper sampling report
```

Raise `ulimit -n` above the player count first. Results from the runs above are in `bench/results/`. `test/integration/test_capacity.rb` keeps a 300-player regression check in the test suite.
