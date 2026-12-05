# frozen_string_literal: true

# Large-world benchmark: generates a world of thousands of rooms through
# the real draft/publish path, adds thousands of NPCs with daily routines
# and patrol routes, runs the engine with time accelerated (one game hour
# per real second) and measures the game loop, then measures saving,
# restarting (boot) and the costs of lookups, pathfinding and mapping.
#
#   ruby bench/world.rb [--areas 4] [--size 70] [--npcs 5000] [--walkers 500] [--seconds 20]

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "optparse"
require "tmpdir"
require "yamimud"

opts = { areas: 4, size: 70, npcs: 5000, walkers: 500, seconds: 20, out: nil, time_scale: 3600 }
OptionParser.new do |o|
  o.on("--areas N", Integer) { |v| opts[:areas] = v }
  o.on("--size N", Integer, "rooms per side of each wilderness area") { |v| opts[:size] = v }
  o.on("--npcs N", Integer, "NPCs with daily routines") { |v| opts[:npcs] = v }
  o.on("--walkers N", Integer, "NPCs walking patrol routes") { |v| opts[:walkers] = v }
  o.on("--seconds N", Float) { |v| opts[:seconds] = v }
  o.on("--out FILE") { |v| opts[:out] = v }
  o.on("--time-scale N", Float, "game seconds per real second (3600 = an hour per second)") { |v| opts[:time_scale] = v }
end.parse!

include YamiMUD # rubocop:disable Style/MixinUsage

def rss_mb = File.foreach("/proc/self/status").find { |l| l.start_with?("VmRSS:") }.split[1].to_i / 1024.0
def cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

$stdout.sync = true

def timed
  t = now
  r = yield
  [r, ((now - t) * 1000).round(1)]
end

root = Dir.mktmpdir("yamimud-world")
FileUtils.cp_r(File.expand_path("../content", __dir__), root)
config = lambda do
  Config.load(nil, root: root, overrides: {
                "network" => { "host" => "127.0.0.1", "port" => 0 },
                "security" => { "scrypt_n" => 1024, "landlock" => "off", "hash_workers" => 1, "dev_first_account_owner" => true },
                "storage" => { "fsync" => true },
                "game" => { "content_packs" => %w[example worldkit], "start_room" => "sanctum:hall" },
                "world" => { "time_scale" => opts[:time_scale], "max_draft_rooms" => 20_000 },
                "logging" => { "file" => "server.log", "stdout" => false }
              })
end

results = { "version" => VERSION, "ruby" => RUBY_VERSION, "cpus" => Etc.nprocessors, "params" => opts }
rss0 = rss_mb
engine = Engine.new(config.call)
engine.boot!
thread = Thread.new { engine.run }
thread.name = "yamimud-loop" # bench/sampler.rb samples this thread
if ENV["YAMIMUD_SAMPLE_OUT"]
  require_relative "sampler"
  Signal.trap("USR2") { YamiSampler.reset! }
end
on_loop = lambda do |&blk|
  q = Queue.new
  engine.completions.push(-> { q << (begin; blk.call; rescue StandardError => e; e; end) })
  r = q.pop
  raise r if r.is_a?(StandardError)

  r
end
w = engine.world
puts "YamiMUD #{VERSION} world benchmark: #{opts[:areas]} x #{opts[:size]}x#{opts[:size]} wilderness + city + dungeon, " \
     "#{opts[:npcs]} routine NPCs, #{opts[:walkers]} walkers"

# -- generation, validation, publishing -------------------------------------------
gen_ms = []
val_ms = []
pub_ms = []
on_loop.call do
  w.geography.create("bench", level: "universe", name: "Bench")
  w.geography.create("land", level: "world", name: "Land", parent: "bench")
  w.geography["land"].replace_env("climate" => "temperate", "calendar" => "standard")
end
specs = (1..opts[:areas]).map { |i| ["wilderness", "wild#{i}", { width: opts[:size], height: opts[:size], origin: "#{(i - 1) * opts[:size]},0" }] }
specs << ["city", "city", { blocks: 12, origin: "0,-60" }] << ["dungeon", "deep", { rooms: 600, floors: 4, origin: "0,-200" }]
specs.each_with_index do |(type, key, params), i|
  area, ms = timed { Generation.generate(type, key: key, seed: 100 + i, params: params) }
  gen_ms << ms
  area.parent = "land"
  report, ms = timed { on_loop.call { Building::Validator.new(engine).validate(area) } }
  val_ms << ms
  raise "#{key}: #{report.errors.first(3)}" unless report.errors.empty?

  _, ms = timed do
    on_loop.call do
      engine.workspace.adopt(area, by: "bench", origin: "generated")
      engine.workspace.publish(key, by: "bench", message: "generated")
    end
  end
  pub_ms << ms
end
rooms = on_loop.call { w.areas.values.sum { |a| a.rooms.size } }
results["generation"] = { "rooms" => rooms, "generate_ms" => gen_ms, "validate_ms" => val_ms, "publish_ms" => pub_ms }
puts format("world: %d rooms; generate %s ms; validate %s ms; publish %s ms", rooms, gen_ms.inspect, val_ms.inspect, pub_ms.inspect)

# -- NPCs with routines and routes --------------------------------------------------------
on_loop.call do
  area = w.areas["wild1"]
  ids = area.rooms.keys.sort
  24.times do |h|
    proto = w.create_prototype(area, "villager#{h}", "npc", { "name" => "a villager" })
    proto["routine"] = [{ "at" => h, "goto" => ids[(h * 97) % ids.size], "emote" => "stretches." },
                        { "at" => (h + 12) % 24, "goto" => ids[(h * 31) % ids.size] }]
  end
  walker = w.create_prototype(area, "walker", "npc", { "name" => "a walker" })
  walker["route"] = { "rooms" => [ids[0], ids[opts[:size] * 3 + 5], ids[opts[:size] * 6 + 2]], "interval" => 5 }
  opts[:npcs].times { |i| w.spawn("wild1:villager#{i % 24}", into: w.room(ids[(i * 13) % ids.size])) }
  opts[:walkers].times { |i| w.spawn("wild1:walker", into: w.room(ids[(i * 7) % ids.size])) }
end
npcs = on_loop.call { w.npcs.size }
results["npcs"] = npcs
results["rss_mb_world"] = (rss_mb - rss0).round(1)
puts format("NPCs: %d (%s); RSS growth %.1f MB", npcs, on_loop.call { engine.routines.counts }.inspect, rss_mb - rss0)

# -- running: one game hour per second ------------------------------------------------------
thread_cpu = lambda do
  Dir.glob("/proc/self/task/*").to_h do |t|
    stat = File.read("#{t}/stat")
    name = stat[/\((.*)\)/, 1]
    f = stat.split(") ", 2).last.split
    ["#{name}/#{File.basename(t)}", (f[11].to_i + f[12].to_i) / 100.0]
  end
end
sleep 2
tc0 = thread_cpu.call
c0 = cpu
t0 = now
moves0 = on_loop.call { engine.routines.moves }
YamiSampler.reset! if defined?(YamiSampler)
sleep opts[:seconds]
wall = now - t0
used = cpu - c0
m = on_loop.call { engine.metrics_snapshot(window: opts[:seconds].ceil) }
loop_ms = m.dig("latency_ms", "loop.work_ms") || {}
tasks_ms = m.dig("latency_ms", "loop.tasks_ms") || {}
moved = on_loop.call { w.npcs.count { |n| n["routine_state"] } }
moves = on_loop.call { engine.routines.moves } - moves0
tc1 = thread_cpu.call
per_thread = tc1.to_h { |k, v| [k, ((v - tc0.fetch(k, 0)) / wall * 100).round(1)] }.select { |_, v| v > 0.5 }
results["thread_cpu_pct"] = per_thread
puts "CPU by thread: #{per_thread.inspect}"
YamiSampler.report if defined?(YamiSampler)
results["running"] = {
  "game_hours" => (wall * 1).round, "process_cpu_pct" => (used / wall * 100).round(1),
  "loop_work_ms" => loop_ms.slice("count", "p50", "p99", "max"), "tasks_ms" => tasks_ms.slice("p50", "p99", "max"),
  "npcs_with_walk_state" => moved, "npc_moves_per_s" => (moves / wall).round(1),
  "cpu_us_per_npc_move" => moves.positive? ? (used / moves * 1e6).round(1) : nil
}
puts format("running %.0fs (= %.1f game hours): process CPU %.1f%%, loop work p50 %.2f / p99 %.2f / max %.2f ms, " \
            "task phase p99 %.2f ms; %.0f NPC moves/s (%.0f us CPU each, all-in)", wall, wall * opts[:time_scale] / 3600,
            used / wall * 100, loop_ms["p50"].to_f, loop_ms["p99"].to_f, loop_ms["max"].to_f, tasks_ms["p99"].to_f,
            moves / wall, moves.positive? ? used / moves * 1e6 : 0)

# -- publishing while the game runs (sliced background jobs) ------------------------------------------
# A probe task every 2 ms records the longest gap between loop iterations:
# that is the pause players would notice.
gaps = []
last = nil
probe = on_loop.call { engine.scheduler.every(0.002, name: "bench probe") { t = now; gaps << (t - last) * 1000 if last; last = t } }
job = lambda do |&start|
  q = Queue.new
  sleep 0.2
  gaps.clear
  t = now
  on_loop.call { start.call(->(r, e) { q << [r, e] }) }
  r, e = q.pop
  raise e if e

  [r, ((now - t) * 1000).round, gaps.max.to_f.round(1)]
end
ws = engine.workspace
big = "wild1"
size = on_loop.call { w.areas[big].rooms.size }
_, start_ms, start_gap = job.call { |k| ws.start_async(big, by: "bench", jobs: engine.jobs) { |d, e| k.(d, e) } }
on_loop.call do
  s = ws.scope_for(big, use_draft: true)
  r = s.area.rooms.values[size / 2]
  r.name = "An edited clearing"
  s.changed!(r)
end
_, one_ms, one_gap = job.call { |k| ws.publish_async(big, by: "bench", jobs: engine.jobs) { |n, e| k.(n, e) } }
on_loop.call do
  d = ws.start(big, by: "bench")
  d.area.rooms.each_value { |r| r.description = "Rewritten by the benchmark." }
  d.area.dirty = true
  ws.save(d)
end
_, all_ms, all_gap = job.call { |k| ws.publish_async(big, by: "bench", jobs: engine.jobs) { |n, e| k.(n, e) } }
on_loop.call { probe.cancel! }
results["publish_while_running"] = {
  "rooms" => size, "draft_start_ms" => start_ms, "draft_start_worst_gap_ms" => start_gap,
  "publish_one_room_ms" => one_ms, "publish_one_room_worst_gap_ms" => one_gap,
  "publish_all_rooms_ms" => all_ms, "publish_all_rooms_worst_gap_ms" => all_gap
}
puts "publishing #{size} rooms while running: #{results['publish_while_running'].inspect}"

# -- lookups ----------------------------------------------------------------------------------------
micro = on_loop.call do
  all = w.areas["wild1"].rooms.values
  w.geo_changed!
  _, cold = timed { all.each { |r| w.env(r) } }
  _, warm = timed { 10.times { all.each { |r| w.env(r) } } }
  far = all.max_by { |r| r.coords[0] + r.coords[1] }
  path, path_ms = timed { w.path(all.min_by { |r| r.coords[0] + r.coords[1] }, far) }
  renderer = Mapping::Renderer.new(w)
  _, map_ms = timed { renderer.local_map(far, radius: 8, builder: true) }
  _, area_map_ms = timed { renderer.area_map(w.areas["city"]) }
  { "env_uncached_us" => (cold * 1000 / all.size).round(2), "env_cached_us" => (warm * 1000 / (all.size * 10)).round(3),
    "path_steps" => path&.size, "path_bfs_ms" => path_ms, "local_map_ms" => map_ms, "city_map_ms" => area_map_ms }
end
sleep 0.5 # the map space's exit span is computed in the background; then paths use A*
micro.merge!(on_loop.call do
  all = w.areas["wild1"].rooms.values
  w.instance_variable_set(:@path_cache, {})
  far = all.max_by { |r| r.coords[0] + r.coords[1] }
  path, ms = timed { w.path(all.min_by { |r| r.coords[0] + r.coords[1] }, far) }
  { "path_astar_steps" => path&.size, "path_astar_ms" => ms, "span" => w.space_span(w.map_space(w.areas["wild1"])) }
end)
results["lookups"] = micro
puts "lookups: #{micro.inspect}"

# -- what a snapshot costs the game loop ---------------------------------------------------------------
results["snapshot_loop_ms"] = on_loop.call do
  tx = Store::Transaction.new(engine.store)
  w.areas.each_value { |a| a.dirty = true } # worst case: every area definition changed
  _, all_defs = timed { w.write_snapshot(tx, full: true) }
  tx2 = Store::Transaction.new(engine.store)
  _, states = timed { w.write_snapshot(tx2, full: true) } # all area states re-serialised, no definitions
  tx3 = Store::Transaction.new(engine.store)
  _, cached = timed { w.write_snapshot(tx3, full: true, refresh: false) } # routine autosave: per-room cache
  w.areas.each_value { |a| a.dirty = true }
  { "all_definitions_and_states" => all_defs, "states_refresh" => states, "states_cached_autosave" => cached }
end
puts "snapshot serialisation on the loop: #{results['snapshot_loop_ms'].inspect}"

# -- saving and restarting -------------------------------------------------------------------------
_, save_ms = timed do
  q = Queue.new
  on_loop.call { engine.snapshot(reason: "bench", full: true) { |e| q << e } }
  q.pop
end
data_mb = Dir.glob(File.join(root, "data", "**", "*")).select { |f| File.file?(f) }.sum { |f| File.size(f) } / 1024.0 / 1024
engine.request_shutdown("bench done", delay: 0)
thread.join(60)
rss_before_boot = rss_mb
e2 = Engine.new(config.call)
_, boot_ms = timed { e2.boot! }
results["persistence"] = { "full_save_ms" => save_ms, "data_mb" => data_mb.round(1), "boot_ms" => boot_ms,
                           "rooms_loaded" => e2.world.areas.values.sum { |a| a.rooms.size }, "npcs_loaded" => e2.world.npcs.size,
                           "boot_rss_growth_mb" => (rss_mb - rss_before_boot).round(1) }
puts "persistence: #{results['persistence'].inspect}"
e2.instance_variable_get(:@server)&.stop rescue nil # rubocop:disable Style/RescueModifier
if opts[:out]
  File.write(opts[:out], JSON.pretty_generate(results))
  puts "wrote #{opts[:out]}"
end
FileUtils.rm_rf(root) unless ENV["KEEP"]
puts "root kept: #{root}" if ENV["KEEP"]
$stdout.flush
exit!(0) # skip at_exit handlers of the stopped engines
