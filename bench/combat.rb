# frozen_string_literal: true

# Live combat at scale (0.14.0).
#
#   KEEP=1 ruby bench/autonomy.rb --seconds 5 --warmup 20     # builds and keeps a world (prints its directory)
#   ruby bench/combat.rb WORLD_DIR [--seconds 60] [--no-combat] [--out FILE]
#
# The world: 25,689 rooms and 10,000 NPCs (4,000 with minds) with the
# autonomous simulation running, statistics, resources and equipment, and
# 1,000 player characters. Added here, all running at once:
#
#   melee        1,000 one-on-one engagements (500 player against NPC, 500
#                NPC against NPC), automatic attacks and defenses, AI,
#                injuries, wear, with health topped up so fights go on
#   ranged       200 archers in city streets shooting at targets two and
#                three rooms east: arrows travel room by room (projectiles
#                in flight are counted every probe)
#   area         a room-wide shockwave every 100 ms somewhere in the city
#   micro        latencies: declaring an action, one full strike, one
#                launch, one area attack, a Char.Combat payload
#   steady       loop latency probe (every 50 ms), CPU, GC, RSS
#   persistence  a full snapshot with every fighter's combat data
#
# --no-combat runs the same world and characters without the combat pack
# (the 0.13.0 workload) for comparison.

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "optparse"
require "etc"
require "yamimud"

opts = { seconds: 60, out: nil, combat: true, pairs: 1000, archers: 200, area: true }
OptionParser.new do |o|
  o.on("--seconds N", Integer) { |v| opts[:seconds] = v }
  o.on("--no-combat") { opts[:combat] = false }
  o.on("--pairs N", Integer, "one-on-one engagements (half player against NPC)") { |v| opts[:pairs] = v }
  o.on("--archers N", Integer) { |v| opts[:archers] = v }
  o.on("--no-area") { opts[:area] = false }
  o.on("--out FILE") { |v| opts[:out] = v }
end.parse!
root = ARGV.shift or abort("usage: ruby bench/combat.rb WORLD_DIR")

include YamiMUD # rubocop:disable Style/MixinUsage

# Why actions end without executing (diagnostics: CANCELS=1).
CANCELS = Hash.new(0)
if ENV["CANCELS"]
  YamiMUD::Combat::System.prepend(Module.new do
    def cancel(a, reason: :cancelled, message: nil)
      CANCELS["#{a.actor.class.name.split('::').last}/#{a.name}/#{reason}/#{message.to_s[0, 40]}"] += 1
      super
    end

    def begin_action(a)
      CANCELS["started #{a.actor.class.name.split('::').last}/#{a.name}"] += 1
      super
    end

    def commit!(a)
      CANCELS["commit #{a.actor.class.name.split('::').last}/#{a.name}"] += 1 unless a.committed
      super
    end
  end)
end

# Wall time spent inside the combat timeline (the rest of the loop's time
# is the world, persistence, GC and the probe).
COMBAT_TIME = [0.0, 0]
YamiMUD::Combat::System.prepend(Module.new do
  def run_timeline(*args)
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    super
  ensure
    COMBAT_TIME[0] += Process.clock_gettime(Process::CLOCK_MONOTONIC) - t
    COMBAT_TIME[1] += 1
  end
end)

$stdout.sync = true
def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
def rss_mb = (File.read("/proc/self/status")[/VmRSS:\s+(\d+)/, 1].to_i / 1024.0).round(1)
def cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
def pct(list, p) = list.empty? ? nil : list.sort[((list.size - 1) * p).round].round(3)
def stats_of(list) = { "n" => list.size, "p50" => pct(list, 0.5), "p99" => pct(list, 0.99), "max" => list.max&.round(3) }

%w[rpg resources equipment combat].each do |p|
  dst = File.join(root, "content", p)
  FileUtils.rm_rf(dst)
  FileUtils.cp_r(File.join(YamiMUD::ROOT, "content", p), File.join(root, "content"))
end

packs = %w[worldkit benchsim rpg resources equipment]
packs << "combat" if opts[:combat]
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
thread = Thread.new do
  Thread.current.name = "yamimud-loop" # (bench/sampler.rb samples this thread)
  engine.run
end
on_loop = lambda do |&blk|
  q = Queue.new
  engine.completions.push(-> { q << (begin; blk.call; rescue StandardError => e; e; end) })
  r = q.pop
  raise r if r.is_a?(StandardError)

  r
end
w = engine.world
rpg = engine.rpg
cs = engine.combat
result = { "version" => YamiMUD::VERSION, "ruby" => RUBY_VERSION, "cpus" => Etc.nprocessors, "combat" => opts[:combat], "boot_ms" => boot_ms,
           "options" => opts.except(:out) }
sleep 3
result["rss_mb_loaded"] = rss_mb
puts "booted #{boot_ms} ms, combat #{cs.enabled?}"

city = on_loop.call { w.areas["city"].rooms.values }
grid = city.to_h { |r| [r.id, r] }
chars = on_loop.call do
  Array.new(1000) do |i|
    c = Character.new(id: "c-bench#{i}", name: "Bench#{('a'.ord + (i / 676)).chr}#{('a'.ord + (i / 26 % 26)).chr}#{('a'.ord + (i % 26)).chr}",
                      account_name: "bench#{i}")
    w.place_character(c, city[i % city.size])
    rpg.ensure_stats(c)
    w.spawn("armory:steel_sword", into: c).then { |s| engine.gear.equip(c, s, force: true) }
    c
  end
end
npcs = on_loop.call { w.npcs.to_a }
puts "#{chars.size} players, #{npcs.size} NPCs"

fighters = []
archers = []
if opts[:combat]
  t = now
  setup = on_loop.call do
    rng = Random.new(5)
    pairs = 0
    # 500 player against NPC: the NPC is brought to the player.
    chars.first(opts[:pairs] / 2).each_with_index do |c, i|
      n = w.spawn("arena:sparrer", into: c.room)
      cs.engage(c, n)
      fighters.push(c, n)
      pairs += 1
      rng.rand if i.zero?
    end
    # 500 NPC against NPC, in other streets.
    (opts[:pairs] - (opts[:pairs] / 2)).times do |i|
      r = city[(i * 7 + 3) % city.size]
      a = w.spawn("arena:sparrer", into: r)
      b = w.spawn(%w[arena:sparrer arena:wolf][i % 2], into: r)
      cs.engage(a, b)
      fighters.push(a, b)
      pairs += 1
    end
    # 200 archers along the streets, targets two or three rooms east.
    shots = 0
    city.each do |r|
      break if archers.size >= opts[:archers]
      next unless r.id =~ /\Acity:x(\d+)_y(\d+)\z/

      x = Regexp.last_match(1).to_i
      y = Regexp.last_match(2).to_i
      dist = 2 + (archers.size % 2)
      tgt = grid["city:x#{x + dist}_y#{y}"] or next
      next unless (1..dist).all? { |k| grid["city:x#{x + k}_y#{y}"] }

      a = w.spawn("arena:archer", into: r)
      q = w.spawn("arena:arrow", into: a)
      engine.gear.change_item(q) { |g| g["n"] = 500 }
      d = w.spawn("arena:dummy", into: tgt)
      cs.engage(a, d)
      archers << [a, d]
      shots += 1
    end
    { "engagements" => cs.engagements.size, "melee_pairs" => pairs, "archers" => shots }
  end
  setup["seconds"] = (now - t).round(2)
  result["setup"] = setup
  puts "setup #{setup}"

  result["micro"] = on_loop.call do
    m = {}
    rng = Random.new(7)
    # A full strike through the pipeline (resolution only).
    st = []
    500.times do
      c = chars.sample(random: rng)
      f = c.fighter or next
      tgt = f.target or next
      act = cs.act(c, "attack", target: tgt, by: :ai) rescue next # rubocop:disable Style/RescueModifier
      t1 = now
      cs.strike(act, tgt)
      st << (now - t1) * 1e6
      cs.cancel(act, reason: :bench)
    end
    m["strike_us"] = stats_of(st)
    de = []
    500.times do
      c = chars.sample(random: rng)
      tgt = c.fighter&.target or next
      t1 = now
      a = (cs.act(c, "attack", target: tgt) rescue nil) # rubocop:disable Style/RescueModifier
      de << (now - t1) * 1e6
      cs.cancel(a, reason: :bench) if a
    end
    m["declare_action_us"] = stats_of(de)
    pl = []
    chars.first(500).sample(300, random: rng).each do |c|
      t1 = now
      cs.combat_payload(c)
      pl << (now - t1) * 1e6
    end
    m["char_combat_payload_us"] = stats_of(pl)
    m
  end
  puts "micro #{result['micro']}"
end

# -- steady phase -------------------------------------------------------------------------------
probe = []
inflight = []
probing = true
prober = Thread.new do
  while probing
    t1 = now
    q = Queue.new
    engine.completions.push(-> { q << (opts[:combat] ? cs.summary["projectiles"] : 0) })
    inflight << q.pop
    probe << (now - t1) * 1000
    sleep 0.05
  end
end
ops = Hash.new(0)
streamer = nil
if opts[:combat]
  streamer = Thread.new do
    rng = Random.new(9)
    tick = 0
    while probing
      tick += 1
      engine.completions.push(lambda do
        # Health top-ups keep fights going; ended pairs start again.
        fighters.each_slice(2).to_a.sample(100, random: rng).each do |a, b|
          [a, b].each do |f|
            next unless f.world

            m = rpg.resource_max(f, :health).to_f
            if rpg.resource_value(f, :health).to_f < m * 0.4
              rpg.set_resource(f, :health, m)
              ops[:top_up] += 1
            end
          end
          next unless a.world && b.world && !cs.engaged?(a) && a.room.equal?(b.room)

          begin
            cs.engage(a, b)
            ops[:re_engaged] += 1
          rescue ValidationError
            nil
          end
        end
        archers.sample(20, random: rng).each do |a, d|
          next unless a.world && d.world

          rpg.set_resource(d, :health, rpg.resource_max(d, :health)) if rpg.resource_value(d, :health).to_f < 20
          next if cs.engaged?(a)

          begin
            cs.engage(a, d)
          rescue ValidationError
            nil
          end
        end
        # One area attack (a shockwave from a fighter in a crowded room).
        f = opts[:area] ? fighters.sample(random: rng) : nil
        if f&.world && f.is_a?(Mobile)
          begin
            rpg.set_resource(f, :energy, 100) if rpg.resource_max(f, :energy)
            cs.act(f, "shockwave", by: :ai)
            ops[:area] += 1
          rescue ValidationError => e
            ops[:"area_refused_#{e.message[0, 20]}"] += 1 if tick < 20
          end
        end
      end)
      sleep 0.1
    end
  end
end
gc0 = GC.stat
gct0 = GC.stat(:time)
c0 = cpu
ct0 = COMBAT_TIME.dup
Process.kill("USR2", Process.pid) if defined?(YamiSampler) # profile the steady phase only
s0 = opts[:combat] ? on_loop.call { cs.summary["stats"].dup } : {}
t = now
sleep opts[:seconds]
elapsed = now - t
c1 = cpu
if defined?(YamiSampler)
  Process.kill("USR1", Process.pid)
  sleep 0.5
end
s1 = opts[:combat] ? on_loop.call { cs.summary["stats"].dup } : {}
probing = false
prober.join
streamer&.join
gc1 = GC.stat
rates = s1.to_h { |k, v| [k.to_s, ((v - s0[k].to_i) / elapsed).round(1)] }.select { |_, v| v.positive? }
result["steady"] = {
  "seconds" => opts[:seconds], "process_cpu_pct" => ((c1 - c0) / elapsed * 100).round(1),
  "loop_probe_ms" => stats_of(probe), "gc_count" => gc1[:count] - gc0[:count],
  "gc_major" => gc1[:major_gc_count] - gc0[:major_gc_count], "gc_time_ms" => GC.stat(:time) - gct0,
  "heap_live_objects" => gc1[:heap_live_slots], "rss_mb" => rss_mb,
  "combat_per_s" => rates, "driver_ops_per_s" => ops.transform_values { |v| (v / elapsed).round(1) },
  "projectiles_in_flight" => { "avg" => inflight.empty? ? 0 : (inflight.sum.to_f / inflight.size).round(1), "max" => inflight.max },
  "combat_timeline_pct_of_wall" => ((COMBAT_TIME[0] - ct0[0]) / elapsed * 100).round(1),
  "combat_wakeups_per_s" => ((COMBAT_TIME[1] - ct0[1]) / elapsed).round(1),
  "engagements_at_end" => opts[:combat] ? on_loop.call { cs.engagements.size } : 0,
  "timeline_size_at_end" => opts[:combat] ? on_loop.call { cs.timeline.size } : 0
}
puts "steady #{result['steady']}"
puts "cancels #{CANCELS.sort_by { -_2 }.first(12)}" if ENV["CANCELS"]

snap = on_loop.call do
  t0 = now
  tx = Store::Transaction.new(engine.store)
  w.write_snapshot(tx, full: true, refresh: true)
  { "full_serialise_ms" => ((now - t0) * 1000).round, "bytes" => tx.ops.sum { |op| op["data"].to_s.bytesize },
    "actors_with_combat_data" => (chars + npcs + fighters).uniq.count { |a| a.world && a.combat_data? } }
end
result["persistence"] = snap
puts "persistence #{snap}"
engine.request_shutdown("bench", delay: 0)
thread.join(180)
File.write(opts[:out], JSON.pretty_generate(result)) if opts[:out]
exit!(0)
