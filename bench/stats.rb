# frozen_string_literal: true

# The Universal RPG Library at scale.
#
#   KEEP=1 ruby bench/autonomy.rb --seconds 5 --warmup 20     # builds and keeps a world (prints its directory)
#   ruby bench/stats.rb WORLD_DIR [--baseline] [--seconds 60] [--out FILE]
#
# The world: 25,689 rooms and 10,000 NPCs (4,000 with minds) with the
# autonomous simulation running. Added here: 1,000 player characters (in
# the world, without connections). With statistics (default) the "rpg" pack
# is loaded and every player and NPC gets the eight statistics and several
# modifiers per statistic. With --baseline the library is not enabled
# (YamiMUD 0.10.0 behaviour) and only the steady phase and persistence are
# measured, for comparison.
#
# Phases (with statistics):
#   init        bulk initialisation of 11,000 entities × 8 statistics
#   modifiers   3 modifiers per statistic per entity (264,000), mixed operations and stacking
#   micro       calculation (cold cache), cached retrieval, apply/remove, rank transitions,
#               invalidation (definitions rebuilt), expiry processing
#   concurrent  8 threads submitting changes at once through the loop's queue
#   steady      N seconds of the simulation plus a stream of changes and expiries;
#               loop probe, CPU, GC (also run with --baseline)
#   persistence full snapshot (time, size), then a restart: boot time and verification

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "optparse"
require "yamimud"

opts = { seconds: 60, out: nil, baseline: false, changes_per_second: 500 }
OptionParser.new do |o|
  o.on("--seconds N", Integer) { |v| opts[:seconds] = v }
  o.on("--baseline") { opts[:baseline] = true }
  o.on("--rate N", Integer, "statistic changes per second in the steady phase") { |v| opts[:changes_per_second] = v }
  o.on("--out FILE") { |v| opts[:out] = v }
end.parse!
root = ARGV.shift or abort("usage: ruby bench/stats.rb WORLD_DIR")

include YamiMUD # rubocop:disable Style/MixinUsage

$stdout.sync = true
def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
def rss_mb = (File.read("/proc/self/status")[/VmRSS:\s+(\d+)/, 1].to_i / 1024.0).round(1)
def cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
def pct(list, p) = list.empty? ? nil : list.sort[((list.size - 1) * p).round].round(3)
def stats_of(list) = { "n" => list.size, "p50" => pct(list, 0.5), "p99" => pct(list, 0.99), "max" => list.max&.round(3) }

dst = File.join(root, "content", "rpg")
FileUtils.cp_r(File.join(YamiMUD::ROOT, "content", "rpg"), File.dirname(dst)) unless File.directory?(dst)
packs = %w[worldkit benchsim]
packs << "rpg" unless opts[:baseline]
make_engine = lambda do
  Engine.new(Config.load(nil, root: root, overrides: {
                           "network" => { "host" => "127.0.0.1", "port" => 0 },
                           "storage" => { "autosave_interval" => 3600 },
                           "security" => { "scrypt_n" => 1024, "landlock" => "off", "hash_workers" => 1 },
                           "game" => { "content_packs" => packs, "start_room" => "city:x0_y0" },
                           "logging" => { "stdout" => false }
                         }))
end
t = now
engine = make_engine.call.boot!
boot_ms = ((now - t) * 1000).round
thread = Thread.new { engine.run }
on_loop = lambda do |&blk|
  q = Queue.new
  engine.completions.push(-> { q << (begin; blk.call; rescue StandardError => e; e; end) })
  r = q.pop
  raise r if r.is_a?(StandardError)

  r
end
w = engine.world
rpg = engine.rpg
result = { "version" => YamiMUD::VERSION, "ruby" => RUBY_VERSION, "cpus" => Etc.nprocessors, "baseline" => opts[:baseline],
           "boot_ms" => boot_ms }
sleep 3
result["rss_mb_loaded"] = rss_mb

# 1,000 player characters (in the world, no connections).
chars = on_loop.call do
  rooms = w.areas["city"].rooms.values
  existing = w.players.size
  Array.new(1000 - existing.clamp(0, 1000)) do |i|
    c = Character.new(id: "c-bench#{i}", name: "Bench#{('a'.ord + (i / 676)).chr}#{('a'.ord + (i / 26 % 26)).chr}#{('a'.ord + (i % 26)).chr}",
                      account_name: "bench#{i}")
    w.place_character(c, rooms[i % rooms.size])
  end
  w.players.to_a
end
npcs = on_loop.call { w.npcs.to_a }
entities = chars + npcs
result["entities"] = { "players" => chars.size, "npcs" => npcs.size }
puts "#{chars.size} players, #{npcs.size} NPCs, statistics #{opts[:baseline] ? 'off (baseline)' : 'on'}"

unless opts[:baseline]
  ids = on_loop.call { rpg.defs.stat_ids }
  result["statistics"] = ids.size
  # -- init ------------------------------------------------------------------------------
  gc0 = GC.stat(:total_allocated_objects)
  rss0 = rss_mb
  t = now
  on_loop.call do
    rng = Random.new(1)
    rpg.bulk(entities) { |tx, _e| ids.each { |id| tx.set_base(id, rng.rand(1..400)) } }
  end
  init = now - t
  result["init"] = { "entities" => entities.size, "seconds" => init.round(2), "us_per_entity" => (init / entities.size * 1e6).round(1) }
  # -- modifiers ----------------------------------------------------------------------------
  t = now
  on_loop.call do
    rng = Random.new(2)
    rpg.bulk(entities) do |tx, _e|
      ids.each do |id|
        tx.apply(stat: id, op: "add", value: rng.rand(1..20), source: "item:ring", category: "equipment")
        tx.apply(stat: id, op: "percent", value: rng.rand(-10..30), source: "aura", category: "passive", stacking: "highest")
        tx.apply(stat: id, op: "mult", value: 1.1, source: "blessing", category: "temporary",
                 duration: rng.rand < 0.1 ? rng.rand(20.0..200.0) : 3600)
      end
    end
  end
  mods = now - t
  count = on_loop.call { entities.sum { |e| rpg.block(e).modifier_count } }
  result["modifiers"] = { "count" => count, "seconds" => mods.round(2), "us_per_modifier" => (mods / count * 1e6).round(2),
                          "queued_expiries" => on_loop.call { rpg.queued_expiries } }
  GC.start
  result["memory"] = { "rss_mb_before_stats" => rss0, "rss_mb_with_stats" => rss_mb,
                       "allocated_objects_for_stats" => GC.stat(:total_allocated_objects) - gc0 }
  result["memory"]["rss_mb_delta"] = (result["memory"]["rss_mb_with_stats"] - rss0).round(1)
  result["memory"]["bytes_per_entity"] = (result["memory"]["rss_mb_delta"] * 1024 * 1024 / entities.size).round
  puts "init #{result['init']} modifiers #{result['modifiers']} memory #{result['memory']}"

  # -- micro --------------------------------------------------------------------------------
  micro = on_loop.call do
    rng = Random.new(3)
    sample = Array.new(20_000) { [entities.sample(random: rng), ids.sample(random: rng)] }
    m = {}
    rpg.rebuild! # every cache is now stale (new definitions version)
    t0 = now
    sample.each { |e, id| rpg.block(e).effective(id) }
    m["calculation_cold_us"] = ((now - t0) / sample.size * 1e6).round(2)
    t0 = now
    5.times { sample.each { |e, id| rpg.block(e).effective(id) } }
    m["cached_retrieval_us"] = ((now - t0) / (sample.size * 5) * 1e6).round(3)
    t0 = now
    sample.first(2000).each { |e, id| rpg.value(e, id) }
    m["api_value_cached_us"] = ((now - t0) / 2000 * 1e6).round(3)
    t0 = now
    sample.first(2000).each { |e, _| rpg.sheet(e) }
    m["sheet_8_stats_us"] = ((now - t0) / 2000 * 1e6).round(2)
    # apply / remove, without and with event listeners
    lat = lambda do
      a = []
      r = []
      sample.first(3000).each_with_index do |(e, id), i|
        t1 = now
        rpg.apply_modifier(e, stat: id, op: "add", value: 5, source: "bench#{i}", id: "bench#{i}")
        a << (now - t1) * 1e6
        t1 = now
        rpg.remove_modifier(e, "bench#{i}")
        r << (now - t1) * 1e6
      end
      [stats_of(a), stats_of(r)]
    end
    m["apply_us"], m["remove_us"] = lat.call
    engine.events.subscribe(:stat_changed, owner: :bench) { |_ev| nil }
    engine.events.subscribe(:stat_rank_changed, owner: :bench) { |_ev| nil }
    m["apply_us_with_listeners"], m["remove_us_with_listeners"] = lat.call
    # rank transitions: progression that crosses thresholds, with listeners
    ranks = 0
    engine.events.subscribe(:stat_rank_changed, owner: :bench) { |_ev| ranks += 1 }
    t0 = now
    sample.first(3000).each { |e, id| rpg.progress(e, id, 60) }
    m["progress_with_rank_events_us"] = ((now - t0) / 3000 * 1e6).round(2)
    m["rank_transitions"] = ranks
    engine.events.unsubscribe_owner(:bench)
    # invalidation: definitions rebuilt (e.g. a studio publish)
    t0 = now
    rpg.rebuild!
    m["rebuild_definitions_ms"] = ((now - t0) * 1000).round(2)
    m
  end
  # expiry: 5,000 modifiers due now
  # (applied already due, and processed in the same step, so the scheduled
  # expiry task does not get to them first)
  micro["expire_5000"] = on_loop.call do
    rng = Random.new(4)
    past = rpg.now - 1
    entities.sample(5000, random: rng).each_with_index do |e, i|
      rpg.apply_modifier(e, stat: ids.first, op: "add", value: 1, source: "flash#{i}", expires_at: past)
    end
    t0 = now
    n = rpg.expire_due(budget_ms: 10_000) # all at once, to measure the cost of each
    { "removed" => n, "ms" => ((now - t0) * 1000).round(1), "us_each" => ((now - t0) / [n, 1].max * 1e6).round(2) }
  end
  result["micro"] = micro
  puts "micro #{micro}"

  # -- concurrent ---------------------------------------------------------------------------
  t = now
  threads = Array.new(8) do |k|
    Thread.new do
      rng = Random.new(10 + k)
      1000.times do |i|
        e = entities.sample(random: rng)
        id = ids.sample(random: rng)
        q = Queue.new
        engine.completions.push(lambda do
          rpg.transaction(e) do |tx|
            tx.apply(stat: id, op: "add", value: 1, source: "t#{k}", id: "t#{k}-#{i % 50}")
            tx.progress(id, 0.5)
          end
          q << true
        end)
        q.pop
      end
    end
  end
  threads.each(&:join)
  conc = now - t
  result["concurrent"] = { "threads" => 8, "transactions" => 8000, "seconds" => conc.round(2),
                           "per_second" => (8000 / conc).round }
  puts "concurrent #{result['concurrent']}"
end

# -- steady phase -------------------------------------------------------------------------------
probe = []
probing = true
prober = Thread.new do
  while probing
    t1 = now
    q = Queue.new
    engine.completions.push(-> { q << true })
    q.pop
    probe << (now - t1) * 1000
    sleep 0.05
  end
end
changes = 0
streamer = nil
unless opts[:baseline]
  ids = on_loop.call { rpg.defs.stat_ids }
  streamer = Thread.new do
    rng = Random.new(5)
    batch = (opts[:changes_per_second] / 10.0).ceil
    while probing
      engine.completions.push(lambda do
        batch.times do |i|
          e = entities.sample(random: rng)
          rpg.apply_modifier(e, stat: ids.sample(random: rng), op: "add", value: 1, source: "stream",
                                id: "stream#{i}", duration: rng.rand(1.0..10.0))
          changes += 1
        end
      end)
      sleep 0.1
    end
  end
end
gc0 = GC.stat
gct0 = GC.stat(:time)
c0 = cpu
t = now
expired0 = rpg.stats[:expired]
sleep opts[:seconds]
elapsed = now - t
c1 = cpu
probing = false
prober.join
streamer&.join
gc1 = GC.stat
result["steady"] = {
  "seconds" => opts[:seconds], "process_cpu_pct" => ((c1 - c0) / elapsed * 100).round(1),
  "loop_probe_ms" => stats_of(probe), "gc_count" => gc1[:count] - gc0[:count],
  "gc_major" => gc1[:major_gc_count] - gc0[:major_gc_count], "gc_time_ms" => GC.stat(:time) - gct0,
  "heap_live_objects" => gc1[:heap_live_slots],
  "stat_changes_per_s" => (changes / elapsed).round, "expired_per_s" => ((rpg.stats[:expired] - expired0) / elapsed).round(1),
  "rss_mb" => rss_mb
}
puts "steady #{result['steady']}"

# -- persistence --------------------------------------------------------------------------------
snap = on_loop.call do
  t0 = now
  tx = Store::Transaction.new(engine.store)
  w.write_snapshot(tx, full: true, refresh: true)
  ser = now - t0
  bytes = tx.ops.sum { |op| op["data"].to_s.bytesize }
  { "full_serialise_ms" => (ser * 1000).round, "bytes" => bytes }
end
q = Queue.new
t = now
on_loop.call { engine.snapshot(reason: "bench", full: true) { |e| q << e } }
q.pop
snap["full_save_until_durable_ms"] = ((now - t) * 1000).round
snap["data_mb"] = (Dir.glob(File.join(root, "data", "**", "*")).sum { |f| File.file?(f) ? File.size(f) : 0 } / 1048576.0).round(1)
check = if opts[:baseline]
          nil
        else
          on_loop.call do
            n = npcs.find { |x| rpg.block(x).modifiers.all? { |m| m.expires_at.nil? || m.expires_at > rpg.now + 600 } }
            [n.id, rpg.sheet(n).map { |r| r["effective"] }]
          end
        end
engine.request_shutdown("bench", delay: 0)
thread.join(120)
# Recovery: boot the saved world again and compare.
t = now
again = make_engine.call.boot!
snap["restart_boot_ms"] = ((now - t) * 1000).round
if check
  npc = again.world.find(check[0])
  t = now
  sheet = again.rpg.sheet(npc).map { |r| r["effective"] }
  snap["first_read_after_restart_ms"] = ((now - t) * 1000).round(2)
  snap["restored_values_match"] = sheet == check[1]
end
again.shutdown!
result["persistence"] = snap
puts "persistence #{snap}"
File.write(opts[:out], JSON.pretty_generate(result)) if opts[:out]
exit!(0)
