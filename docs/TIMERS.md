# Timers

Timers do something after a while, or again and again, and **outlive the server**: irrigation, a refinery's shift, a lockdown that ends, a field that holds for an hour (1.3.0).

```
timer create irrigation every 1800 room:farm:field
timer add irrigation message Water runs through the channels.
timer add irrigation spawn farm:wheat 6
timer set irrigation downtime catch_up
```

They run on the engine's own scheduler. `every` blocks and `after` in packs are as they were, and still end with the server. Packs start and stop these with `api.start_timer`, `api.stop_timer` and `api.timer_running?`.

## Parts

| Field | |
|---|---|
| `target` | what it is on: `room:`, `area:`, `zone:`, `world`, `territory:`, `structure:`, or a kind of thing: `item:`, `npc:`, `companion:`, `mount:`, `vehicle:` |
| `every` | again and again, every so many seconds (5 at least) |
| `after` | once, after so many seconds |
| `times` | ends after so many times |
| `jitter` | up to so many seconds later each time, so that not everything happens at once |
| `start` | `auto` (the default), or `manual`: a trigger, another timer or a command starts it |
| `if` | a [condition](CONDITIONS.md) about the place, looked at each time it is due |
| `do` | [actions](TRIGGERS.md#actions); nobody did it, so none that need a person |
| `downtime` | what the time the server was down means (below) |
| `catch_up` | 1 to 24, for `downtime catch_up` |

Every room, territory or single thing a timer is on has its own clock, and never more than one. A timer on `item:farm:sprinkler` runs for each sprinkler there is, and ends with it.

## When the server was down

| `downtime` | |
|---|---|
| `resume` | its clock stood still: it goes on with what was left |
  | `pause` | it is held, until someone or something lets it go on |
  | `skip` | its clock went on; what came due meanwhile is left out |
  | `catch_up` | its clock went on; what came due is done now, at most catch_up times |

`resume` is the default. However long the server was down, `catch_up` does what was missed at most `catch_up` times, 24 at the very most, and the clock goes on from now. After a hot reboot timers go on as if nothing had happened. After a crash the server knows within a minute when it stopped.

## The command

| Command | |
|---|---|
| `timer` | those running here, and when each is due |
| `timer show <id>` | one, and everything it is running on |
| `timer start`, `stop`, `pause`, `resume <id>` | |
| `timer orphans [clear]` | clocks whose room, territory or thing is gone |
| `timer create`, `set`, `add`, `drop`, `delete` | needs the builder's role for that area |

The Studio has them beside the triggers. `expire` is the trigger event for a timer that runs out; `timer:<id>` the condition that one is running.

## Kept

Clocks are in `data/world/timers.json`. A reload keeps the clocks of definitions that stay, and starts those of new ones. A definition that is taken away or switched off ends its clocks; one whose thing is destroyed ends with it. A thing that leaves the world without being destroyed, with a player who logs out or into storage, keeps its clock: it stands still until the thing is back (for half a year at most). `timer orphans` finds what such cases may have left behind.

## In a pack

```ruby
timer :irrigation do
  set :target, "room:farm:field"
  set :every, 1800
  set :downtime, "catch_up"
  set :do, ["spawn farm:wheat 6"]
end
```
