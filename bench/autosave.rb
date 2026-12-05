# frozen_string_literal: true

# Autosave latency, phase by phase, on a saved benchmark world.
#
#   KEEP=1 ruby bench/autonomy.rb --seconds 5 --warmup 20   # prints the world's directory
#   ruby bench/autosave.rb /tmp/yamimud-autonomy... [--rounds 12] [--out FILE]
#
# Boots the world, lets it run, then times the periodic autosave on the
# game loop (what a player waits behind): the serialisation inside
# World#write_snapshot by phase, and the whole snapshot call. Every sixth
# autosave also re-serialises from scratch (the "refresh" safety net).

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "optparse"
require "yamimud"

opts = { rounds: 12, out: nil, moves: 2000 }
OptionParser.new do |o|
  o.on("--rounds N", Integer) { |v| opts[:rounds] = v }
  o.on("--moves N", Integer, "NPC moves between autosaves") { |v| opts[:moves] = v }
  o.on("--all-at-once") { opts[:all_at_once] = true }
  o.on("--out FILE") { |v| opts[:out] = v }
end.parse!
root = ARGV.shift or abort("usage: ruby bench/autosave.rb WORLD_DIR")

include YamiMUD # rubocop:disable Style/MixinUsage

$stdout.sync = true

def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

PHASES = Hash.new { |h, k| h[k] = [] }
module PhaseTimer
  %i[area_state_json definition_json].each do |m|
    define_method(m) do |*a, **k|
      t = now
      r = super(*a, **k)
      (Thread.current[:phase] ||= Hash.new(0))[m] += now - t
      r
    end
  end
end
World.prepend(PhaseTimer)

engine = Engine.new(Config.load(nil, root: root, overrides: {
                                  "network" => { "host" => "127.0.0.1", "port" => 0 },
                                  "storage" => { "autosave_interval" => 3600 },
                                  "security" => { "scrypt_n" => 1024, "landlock" => "off", "hash_workers" => 1 },
                                  "game" => { "content_packs" => %w[worldkit benchsim], "start_room" => "city:x0_y0" },
                                  "logging" => { "stdout" => false }
                                }))
engine.boot!
thread = Thread.new { engine.run }
on_loop = lambda do |&blk|
  q = Queue.new
  engine.completions.push(-> { q << blk.call })
  q.pop
end
w = engine.world
sleep 3
npcs = on_loop.call { w.npcs.to_a }
rooms = on_loop.call { w.areas.values.flat_map { |a| a.rooms.values } }
rounds = []
opts[:rounds].times do |i|
  # As the periodic autosave does it (cached JSON for what did not change);
  # --all-at-once: every sixth save re-serialises everything, as before 0.10.
  refresh = opts[:all_at_once] && ((i + 1) % 6).zero?
  # Some activity between saves: NPCs moving (dirty rooms and fragments).
  on_loop.call do
    opts[:moves].times do
      n = npcs.sample
      next unless n.room

      w.move_actor(n, rooms.sample, silent: true)
    end
  end
  r = on_loop.call do
    Thread.current[:phase] = Hash.new(0)
    t = now
    tx = Store::Transaction.new(engine.store)
    w.write_snapshot(tx, full: true, refresh: refresh)
    ser = now - t
    { "refresh" => refresh ? "all" : "none", "serialise_ms" => (ser * 1000).round(1),
      "phases_ms" => Thread.current[:phase].transform_keys(&:to_s).transform_values { |v| (v * 1000).round(1) } }
  end
  # The real call (also commits on the writer): what the loop is blocked for.
  q = Queue.new
  t = nil
  on_loop.call do
    t = now
    engine.snapshot(reason: "bench", full: true, refresh: refresh) { |e| q << e }
    r["snapshot_call_ms"] = ((now - t) * 1000).round(1)
  end
  q.pop
  r["until_durable_ms"] = ((now - t) * 1000).round(1)
  # The safety net that replaces the all-at-once refresh: one second's slice.
  r["audit_slice_ms"] = on_loop.call do
    t1 = now
    w.audit_fragments(engine.config["storage.fragment_audit_per_second"].to_i)
    ((now - t1) * 1000).round(2)
  end
  gc = GC.stat
  r["gc_major"] = gc[:major_gc_count]
  rounds << r
  puts r.inspect
end
plain = rounds.reject { |r| r["refresh"] == "all" }
summary = { "version" => YamiMUD::VERSION, "rooms" => rooms.size, "npcs" => npcs.size, "moves_between" => opts[:moves],
            "serialise_ms_plain" => plain.map { |r| r["serialise_ms"] }.minmax,
            "serialise_ms_refresh_all" => rounds.select { |r| r["refresh"] == "all" }.map { |r| r["serialise_ms"] },
            "snapshot_call_ms_max" => rounds.map { |r| r["snapshot_call_ms"] }.max,
            "audit_slice_ms_max" => rounds.map { |r| r["audit_slice_ms"] }.max,
            "audit" => on_loop.call { w.audit_stats }, "rounds" => rounds }
puts JSON.pretty_generate(summary.except("rounds"))
File.write(opts[:out], JSON.pretty_generate(summary)) if opts[:out]
engine.request_shutdown("bench", delay: 0)
thread.join(60)
exit!(0)
