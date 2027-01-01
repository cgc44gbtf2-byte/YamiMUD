# frozen_string_literal: true

# Environments at size (docs/ENVIRONMENTS.md#performance): a sea of 10,000
# rooms on four levels, a network of 2,000 space sectors, hundreds of vessels
# moving at once, hundreds of ships with rooms and life support, and hundreds
# of people under water. Measures what each thing costs, and what share of one
# processor all of it takes while it runs.
#
#   ruby bench/environments.rb [--sea 10000] [--sectors 2000] [--boats 200] [--ships 200] [--people 400] [--pilots 24] [--seconds 60]

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "json"
require "optparse"
require "tmpdir"
require "yamimud"

opts = { sea: 10_000, sectors: 2000, boats: 200, ships: 200, people: 400, pilots: 24, seconds: 60 }
OptionParser.new { |o| opts.each_key { |k| o.on("--#{k} N", Integer) { |v| opts[k] = v } } }.parse!

include YamiMUD # rubocop:disable Style/MixinUsage

def rss_mb = (File.foreach("/proc/self/status").find { |l| l.start_with?("VmRSS:") }.split[1].to_i / 1024.0).round(1)
def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

def ms
  t = now
  r = yield
  [((now - t) * 1000), r]
end

def spread(list, unit = 1)
  s = list.sort
  { "median" => s[s.size / 2], "95%" => s[(s.size * 0.95).floor], "longest" => s.last }.map { |k, v| "#{k} #{(v * unit).round(unit == 1 ? 2 : 1)}" }.join(", ")
end

def times(n, unit = 1) = spread(Array.new(n) { |i| ms { yield i }[0] }, unit)

$stdout.sync = true
Log.null!
$clock = 0.0

def boot(packs)
  root = Dir.mktmpdir("env-bench")
  at_exit { FileUtils.rm_rf(root) }
  FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), root)
  cfg = Config.load(nil, root: root, overrides: { "network" => { "host" => "127.0.0.1", "port" => 0 }, "game" => { "content_packs" => packs, "start_room" => "sanctum:hall" },
                                                 "storage" => { "fsync" => false }, "security" => { "landlock" => "off", "hash_workers" => 0 }, "logging" => { "enabled" => false } })
  e = Engine.new(cfg)
  e.scheduler.instance_variable_set(:@clock, -> { $clock })
  e.boot!
  e.environment.define_singleton_method(:weather) { |_r| "clear" } # (no storm that keeps anybody at home)
  e
end

class Ear
  def initialize(char) = @char = char
  attr_reader :char
  def character = @char
  def closed? = false
  def gmcp(*) = nil
  def method_missing(*) = nil
  def respond_to_missing?(*) = true
end

def person(engine, name, room)
  c = Character.new(id: "c-#{name}", name: name, account_name: name)
  engine.world.place_character(c, room)
  engine.rpg.ensure_stats(c, nil)
  c.define_singleton_method(:send_text) { |_t| nil }
  c.session = Ear.new(c)
  c
end

BASE = %w[example worldkit rpg resources equipment combat vehicles economy parties].freeze
plain = boot(BASE)
engine = boot(BASE + %w[environments aquatic aviation space])
w = engine.world
env = engine.environs
vs = engine.vehicles
rng = Random.new(1)

# -- an ordinary step costs what it did --------------------------------------------------------------
steps = [plain, engine].map do |e|
  c = person(e, "walker", e.world.room("sanctum:hall"))
  ex = c.room.exits.values.find { |x| !x.door? } || c.room.exits.values.first
  2000.times { e.world.plan_move(c, c.room, ex) rescue nil }
  times(4000, 1000) { e.world.plan_move(c, c.room, ex) rescue nil }
end
puts "One step in an ordinary place, µs: without the packs #{steps[0]}; with them #{steps[1]}"

# -- the sea, and the sectors ---------------------------------------------------------------------------
side = Math.sqrt(opts[:sea] / 4.0).ceil
t, sea = ms do
  a = w.create_area("greatsea", "The Great Sea")
  rooms = {}
  4.times do |z|
    side.times do |y|
      side.times do |x|
        r = w.create_room(a, "s#{x}_#{y}_#{z}", "Sea #{x} #{y} #{z}")
        r.coords = [x, y, -z]
        r.set_attr("terrain", z.zero? ? "open_sea" : "midwater")
        r.set_attr("water_depth", z.zero? ? 300 : z * 60)
        r.set_attr("current", "east #{rng.rand(6)}") if rng.rand < 0.2
        rooms[[x, y, z]] = r
      end
    end
  end
  rooms.each do |(x, y, z), r|
    { "east" => [x + 1, y, z], "north" => [x, y + 1, z], "down" => [x, y, z + 1] }.each do |d, at|
      to = rooms[at] or next
      w.link(r, d, to.id)
      w.link(to, Directions.reverse(d), r.id)
    end
  end
  rooms
end
puts "A sea of #{sea.size} rooms on 4 levels: made in #{(t / 1000).round(1)} s, #{rss_mb} MB in use"
wide = Math.sqrt(opts[:sectors]).ceil
_, sectors = ms do
  a = w.create_area("greatvoid", "The Great Void")
  rooms = {}
  wide.times { |y| wide.times { |x| (rooms[[x, y]] = w.create_room(a, "v#{x}_#{y}", "Sector #{x} #{y}")).tap { |r| r.coords = [x, y, 0]; r.set_attr("terrain", "open_space") } } }
  rooms.each { |(x, y), r| { "east" => [x + 1, y], "north" => [x, y + 1] }.each { |d, at| (to = rooms[at]) && w.link(r, d, to.id) && w.link(to, Directions.reverse(d), r.id) } }
  rooms
end
w.geo_changed!
all = sea.values
puts "What a place is like, µs: the first time #{times([all.size, 5000].min, 1000) { |i| env.at(all[i]) }}; again #{times(5000, 1000) { |i| env.at(all[i % all.size]) }}"

# -- ways through them ---------------------------------------------------------------------------------------
know = lambda do |c, rooms|
  rooms.each { |r| c.explore!(r.id) }
  c
end
pilot = know.(person(engine, "pilot", w.room("saltmere:basin")), all)
sub = vs.prepare(w.spawn("saltmere:submarine", into: sea[[0, 0, 0]]))
w.move_actor(pilot, vs.interior_room(sub, "control"), silent: true)
vs.board(pilot, sub, position: "captain")
vs.power_on(sub)
goals = Array.new(30) { sea[[rng.rand(side), rng.rand(side), 1 + rng.rand(3)]] }
puts "A submarine's way through the sea, ms: #{times(30) { |i| engine.mapping.find_route(pilot, goals[i], engine.mapping.route_options) rescue nil }}"
swimmer = know.(person(engine, "swimmer", sea[[side / 2, side / 2, 0]]), all)
near = Array.new(30) { sea[[(side / 2) + rng.rand(-12..12), (side / 2) + rng.rand(-12..12), 0]] || sea[[0, 0, 0]] }
puts "A swimmer's way of up to 24 rooms, ms: #{times(30) { |i| engine.mapping.find_route(swimmer, near[i], engine.mapping.route_options) rescue nil }}"
flyer = know.(person(engine, "flyer", sectors[[0, 0]]), sectors.values)
shuttle = vs.prepare(w.spawn("starport:shuttle", into: sectors[[0, 0]]))
vs.board(flyer, shuttle, position: "pilot")
vs.power_on(shuttle)
far = Array.new(30) { sectors[[rng.rand(wide), rng.rand(wide)]] }
puts "A shuttle's way through #{sectors.size} sectors, ms: #{times(30) { |i| engine.mapping.find_route(flyer, far[i], engine.mapping.route_options) rescue nil }}"

# -- people under water ------------------------------------------------------------------------------------------
crowd = Array.new(opts[:people]) { |i| person(engine, "diver#{i}", sea[[rng.rand(side), rng.rand(side), rng.rand(2)]]) }
crowd.each { |c| env.look(c) }
puts "One look after somebody in the water, µs: #{times(4000, 1000) { |i| env.tick(crowd[i % crowd.size], 2.0) if env.exposed?(crowd[i % crowd.size]) }} (every #{env.interval.to_i} s each)"

# -- ships with rooms ------------------------------------------------------------------------------------------------
ships = Array.new(opts[:ships]) { sectors[[rng.rand(wide), rng.rand(wide)]].then { |r| vs.prepare(w.spawn("starport:freighter", into: r)) } }
puts "#{ships.size} ships of 7 rooms each, nobody aboard: #{ships.count { |v| env.ship_active?(v) }} of them need looking after"
crew = ships.first(ships.size / 2).each_with_index.map { |v, i| person(engine, "crew#{i}", vs.interior_room(v, "bridge")) }
ships.first(ships.size / 2).each { |v| vs.power_on(v) }
ships.first(ships.size / 4).each { |v| env.breach!(v, "medbay") }
puts "Half of them crewed, a quarter with a hole: #{ships.count { |v| env.ship_active?(v) }} looked after; one look, µs: #{times(3000, 1000) { |i| (v = ships[i % (ships.size / 2)]) && env.ship_tick(v, 4.0) }} (every #{env.ship_interval.to_i} s each)"

# -- everything at once -------------------------------------------------------------------------------------------------
boats = Array.new(opts[:boats]) do |i|
  v = vs.prepare(w.spawn("saltmere:launch", into: sea[[rng.rand(side), rng.rand(side), 0]]))
  c = person(engine, "skipper#{i}", v.room)
  vs.board(c, v, position: "helm")
  vs.power_on(v)
  [v, c]
end
pilots = Array.new(opts[:pilots]) { |i| boats[i][1].tap { |c| know.(c, all) } }
goal = -> { sea[[rng.rand(side), rng.rand(side), 0]] }
moved = 0
engine.events.subscribe(:vehicle_moved, owner: :bench) { |_e| moved += 1 }
GC.start
slices = []
busy = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
(opts[:seconds] * 10).times do |i|
  $clock += 0.1
  if (i % 20).zero?
    boats.each { |v, c| vs.moving?(v) || (d = v.room.exits.keys.reject { |x| x == "down" }.sample(random: rng)) && (vs.drive(v, d, by: c) rescue nil) }
    pilots.each { |c| engine.dispatcher && (engine.mapping.find_route(c, goal.(), engine.mapping.route_options) rescue nil) } if (i % 200).zero?
  end
  slices << ms { engine.scheduler.run_due; engine.jobs.run }[0]
  crowd.each { |c| engine.rpg.set_resource(c, "health", 100, reason: :bench) } if (i % 50).zero?
end
busy = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - busy
puts "#{boats.size} boats under way (#{moved} steps), #{crowd.size} people in the water, #{crew.size} crews in space, #{pilots.size} pilots looking for a way every 20 s, for #{opts[:seconds]} s:"
puts "  #{(100 * busy / opts[:seconds]).round(1)} % of one processor; the game loop was held, ms: #{spread(slices)}"
puts "  #{env.tracks.size} people and #{env.summary['vessels']} vessels being looked after, #{rss_mb} MB in use"
[plain, engine].each(&:shutdown!)
