# frozen_string_literal: true

# Mounts, vehicles and mechs at scale (0.15.0).
#
#   ruby bench/vehicles.rb [--active 1000] [--persistent 10000] [--seconds 30] [--out FILE]
#   ruby bench/vehicles.rb --active 100 --persistent 10000 --seconds 30
#   ruby bench/vehicles.rb --disabled          # the same world without the vehicles pack
#
# A self-contained world: the default packs plus "vehicles", and a
# generated 100 x 100 road grid (10,000 rooms). Added, all at once:
#
#   persistent   --persistent vehicles parked around the grid (jeeps, bikes,
#                mechs, drones): they cost nothing until something happens
#   active       --active vehicles powered and driving autopilot routes
#                across the grid with NPC drivers (a new route on arrival)
#   autonomous   --drones of the active ones are drones on patrol orders
#   interiors    --ships corvettes with six-room interiors, flying routes
#                with --ship-crew NPCs walking around inside each
#   cargo        one freighter jeep carrying --cargo items, driving
#   combat       --mech-pairs mech duels (NPC pilots, automatic attacks,
#                component damage, hull topped up) and --mixed fights of a
#                soldier against a mech (mixed scale)
#   micro        latencies: board, plan a step, a step's arrival, a gunnery
#                action, a Char.Vehicle payload, a sensor sweep, a preview
#   steady       the game pulse (scheduler + combat timeline every 20 ms,
#                in-process), CPU, GC, RSS
#   persistence  a full snapshot with every vehicle, component, cargo item
#                and interior, then a cold reload counting duplicates
#
# Measured on whatever machine runs it; results go to bench/results.

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "optparse"
require "etc"
require "tmpdir"
require "fileutils"
require "yamimud"

opts = { active: 1000, persistent: 10_000, seconds: 30, drones: 200, ships: 20, ship_crew: 4, cargo: 2000,
         mech_pairs: 100, mixed: 50, disabled: false, out: nil, grid: 100 }
OptionParser.new do |o|
  o.on("--active N", Integer) { |v| opts[:active] = v }
  o.on("--persistent N", Integer) { |v| opts[:persistent] = v }
  o.on("--seconds N", Integer) { |v| opts[:seconds] = v }
  o.on("--drones N", Integer) { |v| opts[:drones] = v }
  o.on("--ships N", Integer) { |v| opts[:ships] = v }
  o.on("--ship-crew N", Integer) { |v| opts[:ship_crew] = v }
  o.on("--cargo N", Integer) { |v| opts[:cargo] = v }
  o.on("--mech-pairs N", Integer) { |v| opts[:mech_pairs] = v }
  o.on("--mixed N", Integer) { |v| opts[:mixed] = v }
  o.on("--grid N", Integer) { |v| opts[:grid] = v }
  o.on("--disabled") { opts[:disabled] = true }
  o.on("--out FILE") { |v| opts[:out] = v }
end.parse!

include YamiMUD # rubocop:disable Style/MixinUsage
$stdout.sync = true
def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
def rss_mb = (File.read("/proc/self/status")[/VmRSS:\s+(\d+)/, 1].to_i / 1024.0).round(1)
def cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
def pct(list, p) = list.empty? ? 0 : list.sort[((list.size - 1) * p).round]
def ms(x) = (x * 1000).round(3)

def micro(n)
  t = now
  n.times { yield }
  ms((now - t) / n)
end

# PROFILE=1: wall time per subsystem during the steady phase.
PROF = Hash.new { |h, k| h[k] = [0.0, 0] }
if ENV["PROFILE"]
  wrap = lambda do |mod, names|
    mod.prepend(Module.new do
      names.each do |n|
        define_method(n) do |*a, **k, &b|
          t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          begin
            super(*a, **k, &b)
          ensure
            x = PROF["#{mod.name.split('::').last(2).join('::')}##{n}"]
            x[0] += Process.clock_gettime(Process::CLOCK_MONOTONIC) - t
            x[1] += 1
          end
        end
      end
    end)
  end
  wrap.(YamiMUD::Vehicles::System, %i[arrive drive relocate plan_step power_tick autonomy_think flush_protocols continue_route find_route
                                      evaluate_damage damage_applied navigate mark dirty history! publish])
  wrap.(YamiMUD::Combat::System, %i[run_timeline])
  wrap.(YamiMUD::World, %i[move_actor mark_dirty])
end

root = Dir.mktmpdir("yami-vbench")
FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), root)
# The grid: roads in every direction, huge rooms, a garage and a fuel stop.
g = opts[:grid]
rooms = []
g.times do |y|
  g.times do |x|
    ex = []
    ex << { "direction" => "east", "to" => "grid:r#{x + 1}_#{y}", "flags" => [] } if x < g - 1
    ex << { "direction" => "west", "to" => "grid:r#{x - 1}_#{y}", "flags" => [] } if x.positive?
    ex << { "direction" => "north", "to" => "grid:r#{x}_#{y + 1}", "flags" => [] } if y < g - 1
    ex << { "direction" => "south", "to" => "grid:r#{x}_#{y - 1}", "flags" => [] } if y.positive?
    flags = []
    flags << "fuel_station" << "charging_station" if (x % 10).zero? && (y % 10).zero?
    rooms << { "kind" => "room", "id" => "grid:r#{x}_#{y}", "name" => "Road #{x},#{y}", "description" => "A road.", "keywords" => [],
               "flags" => flags, "props" => {}, "exits" => ex, "attrs" => { "terrain" => "road", "size" => "huge" }, "coords" => [x, y, 0] }
  end
end
FileUtils.mkdir_p(File.join(root, "content", "benchgrid", "world"))
File.write(File.join(root, "content", "benchgrid", "pack.rb"), "# generated road grid\n")
File.write(File.join(root, "content", "benchgrid", "world", "grid.json"),
           JSON.generate({ "format" => 2, "key" => "grid", "name" => "Grid", "builders" => [], "reset_interval" => 0, "flags" => [],
                           "props" => {}, "rooms" => rooms, "prototypes" => [], "resets" => [] }))

packs = %w[example worldkit rpg resources equipment combat] + (opts[:disabled] ? [] : %w[vehicles]) + %w[benchgrid]
cfg = Config.load(nil, root: root, overrides: {
                    "game" => { "content_packs" => packs, "start_room" => "sanctum:hall" },
                    "network" => { "host" => "127.0.0.1", "port" => 0 },
                    "storage" => { "fsync" => false, "autosave_interval" => 100_000, "backup_interval" => 100_000 },
                    "logging" => { "enabled" => false }, "ai" => { "enabled" => false },
                    "security" => { "landlock" => "off" }
                  })
t0 = now
engine = Engine.new(cfg).boot!
boot_ms = ms(now - t0)
w = engine.world
vs = engine.vehicles
cmb = engine.combat
rpg = engine.rpg
result = { "version" => YamiMUD::VERSION, "ruby" => RUBY_VERSION, "cpus" => Etc.nprocessors, "vehicles_enabled" => vs.enabled?,
           "boot_ms" => boot_ms, "rooms" => g * g, "options" => opts.transform_keys(&:to_s), "rss_mb_booted" => rss_mb }
puts "booted in #{boot_ms} ms, #{g * g} grid rooms, vehicles #{vs.enabled? ? 'enabled' : 'disabled'}"
rng = Random.new(7)
room_at = ->(x, y) { w.room("grid:r#{x}_#{y}") }
rand_room = -> { room_at.(rng.rand(g), rng.rand(g)) }

unless vs.enabled?
  # The same world with no vehicles: the pulse costs nothing extra.
  lat = []
  c0 = cpu
  t_end = now + opts[:seconds]
  while now < t_end
    t = now
    engine.scheduler.run_due
    cmb.run_timeline(cmb.send(:now)) if cmb.enabled?
    lat << now - t
    sleep 0.02
  end
  result["pulse_ms"] = { "p50" => ms(pct(lat, 0.5)), "p99" => ms(pct(lat, 0.99)), "max" => ms(lat.max) }
  result["cpu_pct"] = ((cpu - c0) / opts[:seconds] * 100).round(1)
  result["rss_mb"] = rss_mb
  puts JSON.pretty_generate(result)
  File.write(opts[:out], JSON.pretty_generate(result)) if opts[:out]
  exit
end

# -- persistent vehicles ------------------------------------------------------------------
t = now
protos = %w[motorpool:jeep motorpool:motorcycle motorpool:mech_frame motorpool:drone]
persistent = Array.new(opts[:persistent]) do |i|
  v = w.spawn(protos[i % protos.size], into: rand_room.())
  vs.prepare(v)
  v
end
result["spawn_persistent_ms_each"] = ms((now - t) / [opts[:persistent], 1].max)
result["rss_mb_persistent"] = rss_mb
puts "#{persistent.size} persistent vehicles, #{rss_mb} MB"

# -- active vehicles: NPC drivers on autopilot ----------------------------------------------
cars = opts[:active] - opts[:drones]
drivers = []
active = Array.new([cars, 0].max) do |i|
  r = rand_room.()
  v = w.spawn(i.even? ? "motorpool:jeep" : "motorpool:motorcycle", into: r)
  vs.prepare(v)
  d = w.spawn("arena:sparrer", into: r)
  vs.set_owner(v, d)
  vs.board(d, v, want: "control", silent: true)
  vs.power_on(v, by: d)
  vs.throttle(v, to: 1.0)
  drivers << d
  v
end
replan = lambda do |v|
  dest = rand_room.()
  begin
    vs.navigate(v, [dest]) unless dest.equal?(v.room)
  rescue ValidationError
    nil
  end
end
active.each { |v| replan.(v) }
steps = [0]
engine.events.subscribe(:vehicle_moved, owner: :bench) { |_e| steps[0] += 1 }
engine.events.subscribe(:vehicle_route_done, owner: :bench) { |e| replan.(e[:vehicle]) }
engine.events.subscribe(:vehicle_route_failed, owner: :bench) { |e| replan.(e[:vehicle]) }
# Fuel never runs out here (fuel use itself is measured in steps).
active.each { |v| rpg.set_resource(v, :fuel, 100, reason: :bench) }
# Bench upkeep (fuel, batteries, hulls) is spread over time, a slice a
# second, so it doesn't show up as pulse spikes of its own.
def sliced(engine, list, every: 10)
  i = 0
  engine.scheduler.every(1.0, owner: :bench) do
    n = (list.size / every.to_f).ceil
    list[i, n]&.each { |x| yield x if x.world }
    i = (i + n) % [list.size, 1].max
  end
end
sliced(engine, active) { |v| rpg.set_resource(v, :fuel, 100, reason: :bench) }

drones = Array.new(opts[:drones]) do
  r = rand_room.()
  d = w.spawn("motorpool:drone", into: r)
  vs.prepare(d)
  owner = w.spawn("arena:medic", into: r)
  vs.set_owner(d, owner)
  x, y = r.id[/r(\d+)_(\d+)/, 1].to_i, r.id[/_(\d+)\z/, 1].to_i
  a = room_at.([x + 3, g - 1].min, y)
  b = room_at.(x, [y + 3, g - 1].min)
  vs.order(owner, d, "patrol", rooms: [a, b]) rescue nil # rubocop:disable Style/RescueModifier
  d
end
drones.each { |d| rpg.set_resource(d, :battery, 100, reason: :bench) }
sliced(engine, drones) { |d| rpg.set_resource(d, :battery, 100, reason: :bench) }

# -- ships with crews walking inside ----------------------------------------------------------
ships = Array.new(opts[:ships]) do
  r = rand_room.()
  s = w.spawn("motorpool:corvette", into: r)
  vs.prepare(s)
  pilot = w.spawn("arena:sparrer", into: r)
  vs.set_owner(s, pilot)
  vs.board(pilot, s, want: "control", silent: true)
  vs.power_on(s, by: pilot)
  vs.set_movement_mode(s, "flight") rescue nil # rubocop:disable Style/RescueModifier
  opts[:ship_crew].times { w.spawn("arena:medic", into: vs.interior_room(s, "corridor")) }
  rpg.set_resource(s, :reactor_energy, 300, reason: :bench)
  s
end
crew_walk = engine.scheduler.every(1.0, owner: :bench) do
  ships.each do |s|
    vs.interior_rooms(s).each do |ir|
      ir.npcs.first(2).each do |n|
        ex = ir.exits.values.sample(random: rng)
        dest = ex && w.room(ex.to)
        w.move_actor(n, dest, silent: true) if dest
      end
    end
  end
end
_ = crew_walk
ships.each { |s| replan.(s) }

# -- a freighter with a large cargo -------------------------------------------------------------
freighter = w.spawn("motorpool:jeep", into: room_at.(0, 0))
vs.prepare(freighter)
opts[:cargo].times { w.spawn("motorpool:cooling_unit", into: freighter) }
t = now
vs.relocate(freighter, room_at.(1, 0), direction: "east")
result["cargo_move_ms"] = ms(now - t)
result["cargo_items"] = freighter.items.size

# -- combat: mech duels and mixed fights ----------------------------------------------------------
mechs = []
opts[:mech_pairs].times do
  r = rand_room.()
  pair = Array.new(2) do
    m = w.spawn("motorpool:war_mech", into: r)
    vs.prepare(m)
    p = w.spawn("arena:sparrer", into: r)
    vs.set_owner(m, p)
    vs.board(p, m, want: "control", silent: true)
    vs.power_on(m, by: p)
    mechs << m
    m
  end
  cmb.engage(pair[0], pair[1], quiet: true)
end
opts[:mixed].times do
  r = rand_room.()
  m = w.spawn("motorpool:war_mech", into: r)
  vs.prepare(m)
  p = w.spawn("arena:sparrer", into: r)
  vs.set_owner(m, p)
  vs.board(p, m, want: "control", silent: true)
  vs.power_on(m, by: p)
  mechs << m
  soldier = w.spawn("arena:sparrer", into: r)
  cmb.engage(soldier, m, quiet: true)
end
hits = [0]
engine.events.subscribe(:combat_damage_applied, owner: :bench) { |e| hits[0] += 1 if vs.controllable?(e[:target]) || e[:act] && vs.controllable?(e[:act].actor) }
sliced(engine, mechs, every: 5) do |m|
  rpg.set_resource(m, :hull, 500, reason: :bench)
  if vs.vd(m)["dfx"]
    vs.installed(m).each_key { |i| engine.gear.change_item(i) { |gd| gd.delete("dur") } }
    vs.evaluate_damage(m)
  end
end
result["rss_mb_loaded"] = rss_mb
result["entities"] = { "vehicles" => vs.count, "active_moving" => active.size + ships.size, "drones" => drones.size,
                       "mechs_fighting" => mechs.size, "interior_rooms" => ships.sum { |s| vs.interior_rooms(s).size } }
puts "loaded: #{vs.count} vehicles, #{rss_mb} MB"

# -- micro-latencies ----------------------------------------------------------------------------
probe_room = room_at.(g / 2, g / 2)
pv = w.spawn("motorpool:jeep", into: probe_room)
vs.prepare(pv)
pc = w.spawn("arena:sparrer", into: probe_room)
vs.set_owner(pv, pc)
mic = {}
mic["board_leave_ms"] = micro(500) do
  vs.board(pc, pv, want: "control", silent: true)
  vs.leave(pc, silent: true)
end
vs.board(pc, pv, want: "control", silent: true)
vs.power_on(pv, by: pc)
mic["plan_step_ms"] = micro(2000) { vs.plan_step(pv, "east") }
mic["relocate_ms"] = micro(1000) do
  vs.relocate(pv, room_at.((g / 2) + 1, g / 2), direction: "east")
  vs.relocate(pv, probe_room, direction: "west")
end
mic["payload_ms"] = micro(2000) { vs.payload(pv, pc) }
mic["sensor_sweep_ms"] = micro(500) { vs.scan(mechs.first || pv) }
mic["engineering_ms"] = micro(2000) { vs.engineering(mechs.first || pv) }
mic["preview_ms"] = micro(200) { vs.preview("motorpool:war_mech") }
mic["find_route_20_rooms_ms"] = micro(50) { vs.find_route(pv, room_at.([(g / 2) + 10, g - 1].min, [(g / 2) + 10, g - 1].min)) }
if (m = mechs.first)
  target = mechs[1]
  mic["gun_declare_ms"] = micro(100) do
    a = vs.gun(vs.controller(m), target)
    cmb.cancel(a) if a.respond_to?(:id)
  rescue ValidationError
    nil
  end
end
result["micro"] = mic
puts "micro: #{mic}"

# -- steady state ----------------------------------------------------------------------------------
PROF.clear
GC.start
gc0 = GC.stat
lat = []
steps[0] = 0
hits[0] = 0
c0 = cpu
t_start = now
t_end = t_start + opts[:seconds]
while now < t_end
  t = now
  engine.scheduler.run_due
  cmb.run_timeline(cmb.send(:now)) if cmb.enabled?
  lat << now - t
  sleep [0.02 - (now - t), 0.001].max
end
wall = now - t_start
unless PROF.empty?
  result["profile_ms"] = PROF.sort_by { |_, (tt, _)| -tt }.first(25).to_h { |k, (tt, n)| [k, { "ms" => ms(tt), "calls" => n }] }
  PROF.clear
end
gc1 = GC.stat
result["steady"] = {
  "seconds" => wall.round(1), "pulse_ms" => { "p50" => ms(pct(lat, 0.5)), "p90" => ms(pct(lat, 0.9)), "p99" => ms(pct(lat, 0.99)), "max" => ms(lat.max) },
  "pulses" => lat.size, "cpu_pct" => ((cpu - c0) / wall * 100).round(1),
  "movement_steps_per_s" => (steps[0] / wall).round(1), "vehicle_hits_per_s" => (hits[0] / wall).round(1),
  "gc_runs" => gc1[:count] - gc0[:count], "gc_ms" => (gc1[:time] - gc0[:time]), "rss_mb" => rss_mb,
  "summary" => vs.summary.except("stats")
}
puts "steady: #{result['steady']}"

# -- persistence -------------------------------------------------------------------------------------
w.mark_all_dirty! if w.respond_to?(:mark_all_dirty!)
t = now
engine.save_all!
result["snapshot_ms"] = ms(now - t)
data_dir = File.join(root, "data")
result["data_mb"] = (Dir.glob(File.join(data_dir, "**", "*")).select { |f| File.file?(f) }.sum { |f| File.size(f) } / 1_048_576.0).round(1)
ids = vs.vehicles.map(&:id).sort
comp_ids = vs.vehicles.flat_map { |v| v.items.map(&:id) }.sort
engine.shutdown!
t = now
e2 = Engine.new(cfg).boot!
result["reload_ms"] = ms(now - t)
v2 = e2.vehicles
ids2 = v2.vehicles.map(&:id).sort
comp2 = v2.vehicles.flat_map { |v| v.items.map(&:id) }.sort
result["reload"] = { "vehicles_before" => ids.size, "vehicles_after" => ids2.size, "same_vehicles" => ids == ids2,
                     "items_before" => comp_ids.size, "items_after" => comp2.size, "same_items" => comp_ids == comp2,
                     "duplicate_vehicles" => ids2.size - ids2.uniq.size, "duplicate_items" => comp2.size - comp2.uniq.size }
e2.shutdown!
puts JSON.pretty_generate(result)
File.write(opts[:out], JSON.pretty_generate(result)) if opts[:out]
FileUtils.rm_rf(root) unless ENV["KEEP"]
