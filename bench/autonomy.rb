# frozen_string_literal: true

# 0.9.0 benchmark: autonomous NPCs and an interactive world under a mixed
# workload, in-process with the real engine (fsync on).
#
# World: five 70x70 wildernesses and a city (~25,800 rooms), 10,000 NPCs
# (by default 4,000 with minds - homes, work, food shops, resources to
# gather and sell - and 6,000 simple ones: daily routines, patrol routes,
# idle), 2,000 regenerating resource nodes, 600 linked mechanisms, 100
# limited-stock shops with restocking, and spreading fires. Simulated
# players move, buy, gather, pull levers and talk (dialogue) every second.
#
#   ruby bench/autonomy.rb [--minds 4000] [--simple 6000] [--players 200] [--seconds 30]
#                          [--time-scale 12] [--detail auto|full|low] [--out FILE]

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "optparse"
require "tmpdir"
require "yamimud"

opts = { minds: 4000, simple: 6000, players: 200, seconds: 30, time_scale: 12, detail: "auto", out: nil, fires: 20, warmup: 60 }
OptionParser.new do |o|
  o.on("--minds N", Integer) { |v| opts[:minds] = v }
  o.on("--simple N", Integer) { |v| opts[:simple] = v }
  o.on("--players N", Integer) { |v| opts[:players] = v }
  o.on("--seconds N", Float) { |v| opts[:seconds] = v }
  o.on("--time-scale N", Float) { |v| opts[:time_scale] = v }
  o.on("--detail MODE") { |v| opts[:detail] = v }
  o.on("--fires N", Integer) { |v| opts[:fires] = v }
  o.on("--warmup N", Float, "seconds before measuring (first decisions are spread out)") { |v| opts[:warmup] = v }
  o.on("--out FILE") { |v| opts[:out] = v }
end.parse!

include YamiMUD # rubocop:disable Style/MixinUsage

$stdout.sync = true
def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
def cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
def rss_mb = File.read("/proc/self/status")[/VmRSS:\s+(\d+)/, 1].to_i / 1024.0

def timed
  t = now
  r = yield
  [r, ((now - t) * 1000).round(1)]
end

root = Dir.mktmpdir("yamimud-autonomy")
FileUtils.cp_r(File.expand_path("../content", __dir__), root)
FileUtils.mkdir_p(File.join(root, "content", "benchsim"))
File.write(File.join(root, "content", "benchsim", "pack.rb"), <<~RUBY)
  condition_type :fire do
    interval 10; decay 4; spread 0.15; spread_loss 15; min_spread 40
    suppressed_by %w[rain storm]; interaction 20; recovery "scorched"; recovery_seconds 600; danger 3
  end
RUBY
engine = Engine.new(Config.load(nil, root: root, overrides: {
                                  "network" => { "host" => "127.0.0.1", "port" => 0 },
                                  "security" => { "scrypt_n" => 1024, "landlock" => "off", "hash_workers" => 1 },
                                  "storage" => { "fsync" => true },
                                  "game" => { "content_packs" => %w[worldkit benchsim], "start_room" => "city:x0_y0" },
                                  "world" => { "time_scale" => opts[:time_scale], "max_draft_rooms" => 20_000, "background_rooms" => 1_000_000 },
                                  "ai" => { "detail" => opts[:detail] },
                                  "logging" => { "file" => "server.log", "stdout" => false }
                                }))
engine.boot!
thread = Thread.new { engine.run }
thread.name = "yamimud-loop"
require_relative "sampler" if ENV["YAMIMUD_SAMPLE_OUT"] # profile the loop: see bench/sampler.rb
on_loop = lambda do |&blk|
  q = Queue.new
  engine.completions.push(-> { q << (begin; blk.call; rescue StandardError => e; e; end) })
  r = q.pop
  raise r if r.is_a?(StandardError)

  r
end
w = engine.world
results = { "version" => VERSION, "ruby" => RUBY_VERSION, "cpus" => Etc.nprocessors, "params" => opts }
rss0 = rss_mb
puts "YamiMUD #{VERSION} autonomy benchmark: #{opts.inspect}"

# -- world -----------------------------------------------------------------------------------
_, gen_ms = timed do
  specs = (1..5).map { |i| ["wilderness", "wild#{i}", { width: 70, height: 70, origin: "#{(i - 1) * 70},0" }] }
  specs << ["city", "city", { blocks: 12, origin: "0,-60" }]
  specs.each_with_index do |(type, key, params), i|
    area = Generation.generate(type, key: key, seed: 7 + i, params: params)
    on_loop.call do
      engine.workspace.adopt(area, by: "bench", origin: "generated")
      engine.workspace.publish(key, by: "bench")
    end
  end
end
# Join the wildernesses to each other and the city so everything is reachable,
# through rooms on land (NPCs cannot swim: since 0.10.0 their routes avoid water).
on_loop.call do
  land = ->(r) { w.terrain_of(r).requires.none? { |q| q != "none" } }
  5.times do |i|
    a = w.areas["wild#{i + 1}"].rooms.values.select(&land).max_by { |r| r.coords[0] * 1000 - r.coords[1] }
    b = i < 4 ? w.areas["wild#{i + 2}"].rooms.values.select(&land).min_by { |r| r.coords[0] * 1000 + r.coords[1] } : nil
    w.link(a, "portal", b) && w.link(b, "back", a) if b
  end
  c = w.areas["city"].rooms.values.first
  wr = w.areas["wild1"].rooms.values.find(&land)
  w.link(c, "out", wr)
  w.link(wr, "town", c)
  w.geo_changed!
end
rooms = on_loop.call { w.areas.values.sum { |a| a.rooms.size } }
puts "world: #{rooms} rooms in #{gen_ms} ms"

# -- things ----------------------------------------------------------------------------------
_, things_ms = timed do
  on_loop.call do
    city = w.areas["city"]
    croom = city.rooms.values
    wild = (1..5).flat_map { |i| w.areas["wild#{i}"].rooms.values }
    rng = Random.new(1)
    w.create_prototype(city, "bread", "item", "name" => "a loaf", "value" => 4, "flags" => ["food"])
    w.create_prototype(city, "ore", "item", "name" => "ore", "value" => 6)
    w.create_prototype(city, "map", "item", "name" => "a map", "value" => 2)
    w.create_prototype(city, "vein", "item", "name" => "an ore vein", "flags" => ["no_take"],
                                            "resource" => { "yields" => "city:ore", "quantity" => 5, "max" => 5,
                                                            "regen" => { "amount" => 1, "every" => 30 } })
    2000.times { w.spawn("city:vein", into: wild[rng.rand(wild.size)]) }
    300.times do |i| # each lever works its own gate somewhere in the city
      w.create_prototype(city, "lever#{i}", "item", "name" => "a lever", "flags" => ["no_take"],
                                                    "mechanism" => { "states" => %w[up down],
                                                                     "actions" => { "pull" => { "to" => "down" }, "push" => { "to" => "up" } },
                                                                     "effects" => { "down" => [{ "signal" => "g#{i}", "value" => "open" }],
                                                                                    "up" => [{ "signal" => "g#{i}", "value" => "close" }] } })
      w.create_prototype(city, "gate#{i}", "item", "name" => "a gate winch", "flags" => ["no_take"],
                                                   "mechanism" => { "states" => %w[shut open], "channel" => "g#{i}",
                                                                    "listen" => { "open" => "open", "close" => "shut" } })
      w.spawn("city:lever#{i}", into: croom[rng.rand(croom.size)])
      w.spawn("city:gate#{i}", into: croom[rng.rand(croom.size)])
    end
    shops = {}
    100.times do |i|
      shops["shop#{i}"] = { "name" => "Shop #{i}", "room" => croom[(i * 13) % croom.size].id, "sells" => %w[city:bread city:map],
                            "buys" => ["city:ore"], "stock" => { "city:bread" => 20, "city:map" => 5 }, "max_stock" => 40,
                            "restock_every" => 20, "restock_amount" => 5, "wallet" => 500, "budget" => 300, "dynamic" => true }
    end
    w.geography.records["shop"] = shops
    w.geography.records["dialogue"] = { "chat" => Records.check("dialogue", {
                                                                  "start" => "a", "nodes" => {
                                                                    "a" => { "text" => "Hello.", "choices" => [{ "text" => "News?", "to" => "b" }, { "text" => "Bye", "to" => "end" }] },
                                                                    "b" => { "text" => "Fires in the hills.", "do" => ["affinity:1", "remember:asked"], "next" => "a" }
                                                                  }
                                                                }) }
    engine.world_definitions_changed
  end
end
puts "things: 2,000 resource nodes, 600 mechanisms, 100 limited shops in #{things_ms} ms"

# -- NPCs --------------------------------------------------------------------------------------
_, npc_ms = timed do
  on_loop.call do
    city = w.areas["city"]
    croom = city.rooms.values.map(&:id)
    wild = (1..5).flat_map { |i| w.areas["wild#{i}"].rooms.keys }
    shops = w.geography.records["shop"].map { |k, s| [k, s["room"]] }
    rng = Random.new(2)
    occupations = 20.times.map do |i|
      p = w.create_prototype(city, "citizen#{i}", "npc", "name" => "a citizen", "dialogue" => "chat")
      home = croom[rng.rand(croom.size)]
      p["mind"] = { "home" => home, "work" => croom[rng.rand(croom.size)], "market" => shops[i % shops.size][1],
                    "food" => ["city:bread"], "gather" => i.even? ? ["city:ore"] : [], "sells" => ["city:ore"],
                    "wage" => 2, "traits" => { "sociability" => rng.rand, "diligence" => rng.rand, "curiosity" => rng.rand,
                                               "courage" => rng.rand, "greed" => rng.rand } }
      p
    end
    opts[:minds].times do |i|
      proto = occupations[i % occupations.size]
      start = i % 3 == 0 ? wild[rng.rand(wild.size)] : croom[rng.rand(croom.size)]
      n = w.spawn(proto.id, into: w.room(start))
      n.adjust_balance("coins", 40)
      m = engine.brain.mind(n)
      sk, sr = shops[rng.rand(shops.size)]
      m.learn!("shop:#{sk}", room: sr, now: Time.now.to_f)
    end
    ids = wild
    24.times do |h|
      p = w.create_prototype(city, "villager#{h}", "npc", "name" => "a villager")
      p["routine"] = [{ "at" => h, "goto" => ids[(h * 97) % ids.size] }, { "at" => (h + 12) % 24, "goto" => ids[(h * 31) % ids.size] }]
    end
    walker = w.create_prototype(city, "walker", "npc", "name" => "a walker")
    walker["route"] = { "rooms" => [croom[0], croom[40], croom[80]], "interval" => 10 }
    w.create_prototype(city, "idler", "npc", "name" => "an idler")
    s = opts[:simple]
    (s * 0.45).to_i.times { |i| w.spawn("city:villager#{i % 24}", into: w.room(ids[(i * 13) % ids.size])) }
    (s * 0.05).to_i.times { |i| w.spawn("city:walker", into: w.room(croom[(i * 7) % croom.size])) }
    (s * 0.5).to_i.times { |i| w.spawn("city:idler", into: w.room(ids[(i * 11) % ids.size])) }
  end
end
counts = on_loop.call { { "npcs" => w.npcs.size, "minds" => engine.brain.size, "routines" => engine.routines.counts } }
puts "NPCs: #{counts.inspect} in #{npc_ms} ms; RSS +#{(rss_mb - rss0).round} MB"
results.merge!("rooms" => rooms, "setup_ms" => { "world" => gen_ms, "things" => things_ms, "npcs" => npc_ms }, "population" => counts)

# -- players -------------------------------------------------------------------------------------
players = on_loop.call do
  croom = w.areas["city"].rooms.values
  Array.new(opts[:players]) do |i|
    c = Character.new(id: "bp#{i}", name: "Bench#{i}", account_name: "bench#{i}")
    w.register(c)
    w.place_character(c, croom[(i * 17) % croom.size])
    c.adjust_balance("coins", 1_000_000)
    c
  end
end
# Each second every player does one thing: 50% move, 15% buy, 10% gather,
# 10% pull/push a lever, 10% talk (a dialogue turn), 5% look at the map.
stats = Hash.new(0)
# Players act at random moments, as real ones do: every 50 ms a twentieth of them.
slice = 0
player_tick = lambda do
  gp = engine.gameplay
  inter = engine.interactions
  slice = (slice + 1) % 20
  players.each_with_index do |pc, idx|
    next unless idx % 20 == slice

    room = pc.room or next
    r = rand
    begin
      if r < 0.5
        ex = room.exits.values.reject(&:closed?).sample or next
        plan = w.plan_move(pc, room, ex)
        w.move_actor(pc, plan.to, direction: ex.direction)
        stats["moves"] += 1
      elsif r < 0.65
        found = gp.commerce.shop_in(room)
        found ||= begin
          w.move_actor(pc, w.room(w.geography.records["shop"]["shop#{rand(100)}"]["room"]), silent: true)
          gp.commerce.shop_in(pc.room)
        end
        offer = gp.commerce.offers(found[0], pc).sample or next
        items, = gp.commerce.buy(pc, found[0], offer, 1)
        items.each { |i| w.destroy(i) }
        stats["buys"] += 1
      elsif r < 0.75
        node = inter.find_available("city:ore", near: room) or next
        w.move_actor(pc, node.room, silent: true) unless node.room.equal?(room)
        inter.harvest(pc, node).each { |i| w.destroy(i) }
        stats["harvests"] += 1
      elsif r < 0.85
        lever = room.items.find { |i| i.proto_id&.start_with?("city:lever") } or next
        inter.operate(pc, lever, inter.state_of(lever) == "up" ? "pull" : "push")
        stats["levers"] += 1
      elsif r < 0.95
        npc = room.actors.find { |a| a.is_a?(Mobile) && a.proto_id&.start_with?("city:citizen") } or next
        _, conv = gp.dialogue.start(pc, npc)
        gp.dialogue.choose(pc, conv, 1) if conv
        stats["dialogues"] += 1
      else
        Mapping::Renderer.new(w).local_map(room, radius: 5)
        stats["maps"] += 1
      end
    rescue ValidationError
      stats["refused"] += 1
    end
  end
end
fire_tick = lambda do
  wild = w.areas["wild#{rand(1..5)}"].rooms.values
  room = wild.sample
  engine.environment.set_condition("room:#{room.id}", "fire", 90)
  stats["fires"] += 1
end
on_loop.call do
  engine.scheduler.every(0.05, name: "bench players") do
    g = GC.stat(:total_allocated_objects)
    player_tick.call
    $player_allocs += GC.stat(:total_allocated_objects) - g if $allocs
  end
  engine.scheduler.every(opts[:seconds] / [opts[:fires], 1].max, name: "bench fires") { fire_tick.call } if opts[:fires].positive?
end

# -- run -------------------------------------------------------------------------------------------
if ENV["ALLOC_DEBUG"]
  $allocs = Hash.new(0)
  counter = lambda do |klass, meths, label|
    mod = Module.new do
      meths.each do |mm|
        define_method(mm) do |*a, **k, &bl|
          g = GC.stat(:total_allocated_objects)
          r = super(*a, **k, &bl)
          $allocs["#{label}.#{mm}"] += GC.stat(:total_allocated_objects) - g
          $allocs["#{label}.#{mm}.calls"] += 1
          r
        end
      end
    end
    klass.prepend(mod)
  end
  counter.(RoutineRunner, %i[step], "routines")
  counter.(AI::Brain, %i[tick entered], "brain")
  counter.(Interact::Dynamics, %i[tick], "dynamics")
  counter.(World, %i[move_actor plan_move path search area_path], "world")
  counter.(EventBus, %i[publish], "events")
  $player_allocs = 0
end
# The first decisions of a large population are spread out (see
# AI::Brain#attach); measure the steady state after that.
warm = {}
t_w = now
sleep opts[:warmup]
warm = on_loop.call { { "seconds" => (now - t_w).round, "decisions" => engine.brain.decisions, "undecided" => engine.brain.instance_variable_get(:@minds).values.count { |mi| mi.act.nil? || mi.act.empty? } } }
puts "warm-up: #{warm.inspect}"
results["warmup"] = warm
stats.clear
YamiSampler.reset! if defined?(YamiSampler)
if ENV["AI_DEBUG"]
  on_loop.call do
    b = engine.brain
    due = b.instance_variable_get(:@due)
    t = Time.now.to_f
    puts "queue #{b.instance_variable_get(:@queue).size} due-map #{due.size} overdue #{due.count { |_, v| v <= t }} next #{(due.values.min - t).round(1)}"
    $acc = Hash.new(0.0)
    timer = Module.new do
      %i[path search area_path segment space_span area_span area_graph].each do |m|
        define_method(m) do |*a, **k, &bl|
          t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          r = super(*a, **k, &bl)
          $acc[m] += Process.clock_gettime(Process::CLOCK_MONOTONIC) - t
          r
        end
      end
    end
    w.singleton_class.prepend(timer)
    ctxt = Module.new do
      %i[food_shop gather_node selling_shop company friend_room curious_about safe_room random_neighbour work_hours? scheduled? clock].each do |m|
        define_method(m) do |*a, &bl|
          t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          r = super(*a, &bl)
          $acc[m] += Process.clock_gettime(Process::CLOCK_MONOTONIC) - t
          r
        end
      end
    end
    AI::Context.prepend(ctxt)
    t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    b.instance_variable_set(:@budget_ms, 1000)
    n = b.tick
    puts $acc.transform_values { |v| (v * 1000).round(1) }.inspect
    puts "manual tick: #{n} in #{((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000).round(1)} ms"
  end
end
d0 = on_loop.call { [engine.brain.decisions, engine.dynamics.updates, engine.dynamics.spreads, engine.routines.moves, w.geo_version] }
gc0 = GC.stat.slice(:major_gc_count, :minor_gc_count)
c0 = cpu
t0 = now
reasons = Hash.new(0)
last_major = GC.stat(:major_gc_count)
(opts[:seconds] * 10).to_i.times do
  sleep 0.1
  mc = GC.stat(:major_gc_count)
  if mc != last_major
    reasons[GC.latest_gc_info(:major_by).inspect] += mc - last_major
    last_major = mc
  end
end
puts "major GC reasons: #{reasons.inspect}"
if $allocs
  total = GC.stat(:total_allocated_objects)
  puts "allocations: #{$allocs.sort_by { |_, v| -v }.to_h.merge("players" => $player_allocs).inspect}"
end
results["major_gc_reasons"] = reasons
wall = now - t0
used = cpu - c0
d1 = on_loop.call { [engine.brain.decisions, engine.dynamics.updates, engine.dynamics.spreads, engine.routines.moves, w.geo_version] }
puts "structure versions during the run: #{d1[4] - d0[4]}; area graph ready: #{on_loop.call { !w.instance_variable_get(:@area_graph).nil? }}"
m = on_loop.call { engine.metrics_snapshot(window: opts[:seconds].ceil) }
lat = m["latency_ms"] || {}
pick = ->(k) { (lat[k] || {}).slice("p50", "p99", "max").transform_values { |v| v.round(2) } }
acts = on_loop.call { engine.brain.instance_variable_get(:@minds).values.map { |mi| mi.act&.dig("id") }.tally }
low = on_loop.call { engine.brain.instance_variable_get(:@minds).keys.count { |n| engine.brain.low_detail?(n, engine.brain.mind(n)) } }
gc1 = GC.stat.slice(:major_gc_count, :minor_gc_count)
results["gc_during_run"] = gc1.to_h { |k, v| [k, v - gc0[k]] }.merge("live_slots" => GC.stat(:heap_live_slots), "old_objects" => GC.stat(:old_objects))
puts "GC during the run: #{results['gc_during_run'].inspect}"
if ENV["YAMIMUD_PROFILE_ALLOC"]
  al = (m["latency_ms"] || {}).select { |k, _| k.start_with?("alloc.") }
  al = m.select { |k, _| k.to_s.include?("alloc") } if al.empty?
  puts "allocations per iteration: #{al.transform_values { |v| v.is_a?(Hash) ? v.slice('p50', 'p99', 'count') : v }.inspect}"
end
results["running"] = {
  "seconds" => wall.round(1), "process_cpu_pct" => (used / wall * 100).round(1),
  "loop_work_ms" => pick.("loop.work_ms"), "tasks_ms" => pick.("loop.tasks_ms"), "gc_ms" => pick.("loop.gc_ms"),
  "jobs_ms" => pick.("loop.jobs_ms"), "slow_iterations" => (m.dig("counters", "loop.slow_iterations") || 0),
  "ai_decisions_per_s" => ((d1[0] - d0[0]) / wall).round(1), "ai_lag_ms" => pick.("ai.lag_ms"),
  "ai_decisions_per_tick" => pick.("ai.decisions_per_tick"), "minds_low_detail" => low,
  "npc_steps_per_s" => ((d1[3] - d0[3]) / wall).round(1),
  "env_updates_per_s" => ((d1[1] - d0[1]) / wall).round(1), "fire_spreads" => d1[2] - d0[2],
  "player_actions_per_s" => (stats.values_at("moves", "buys", "harvests", "levers", "dialogues", "maps").sum / wall).round(1),
  "player_actions" => stats.dup, "activities_now" => acts,
  "interactions" => on_loop.call { engine.interactions.stats }, "dynamics" => on_loop.call { engine.dynamics.stats },
  "economy" => on_loop.call { engine.gameplay.economy.stats }
}
YamiSampler.report if defined?(YamiSampler)
puts JSON.pretty_generate(results["running"])
puts "score time by activity (s): #{AI::Brain::PROFILE.transform_values { |v| v.round(3) }.inspect}" if AI::Brain::PROFILE

# -- persistence ---------------------------------------------------------------------------------------
_, save_ms = timed do
  q = Queue.new
  on_loop.call { engine.snapshot(reason: "bench", full: true) { |e| q << e } }
  q.pop
end
autosave = on_loop.call do
  tx = Store::Transaction.new(engine.store)
  _, ms = timed { w.write_snapshot(tx, full: true, refresh: false) }
  ms
end
data_mb = Dir.glob(File.join(root, "data", "**", "*")).select { |f| File.file?(f) }.sum { |f| File.size(f) } / 1024.0 / 1024
engine.request_shutdown("bench done", delay: 0)
thread.join(120)
e2 = Engine.new(Config.load(nil, root: root, overrides: {
                              "network" => { "host" => "127.0.0.1", "port" => 0 },
                              "security" => { "scrypt_n" => 1024, "landlock" => "off", "hash_workers" => 1 },
                              "game" => { "content_packs" => %w[worldkit benchsim], "start_room" => "city:x0_y0" },
                              "logging" => { "file" => "server2.log", "stdout" => false }
                            }))
_, boot_ms = timed { e2.boot! }
results["persistence"] = { "full_save_ms" => save_ms, "autosave_serialise_ms" => autosave, "data_mb" => data_mb.round(1),
                           "boot_ms" => boot_ms, "npcs_loaded" => e2.world.npcs.size, "minds_loaded" => e2.brain.size,
                           "rss_mb" => rss_mb.round }
puts "persistence: #{results['persistence'].inspect}"
if opts[:out]
  File.write(opts[:out], JSON.pretty_generate(results))
  puts "wrote #{opts[:out]}"
end
FileUtils.rm_rf(root) unless ENV["KEEP"]
$stdout.flush
exit!(0)
