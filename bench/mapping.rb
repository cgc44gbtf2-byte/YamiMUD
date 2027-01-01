# frozen_string_literal: true

# Maps, routes and travel in a large world (docs/MAPPING.md#performance):
# 12 areas of 30 x 30 rooms on several floors (10,800 rooms) with gaps, one-way
# ways, rough ground, tolls-free crossings between areas, and characters who
# know all of it. Measures what each thing costs, and how long the game loop
# is held while many players look for routes, open maps and travel at once.
#
#   ruby bench/mapping.rb [--areas 12] [--size 30] [--players 16] [--routes 200] [--seconds 15]

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "json"
require "optparse"
require "tmpdir"
require "yamimud"

opts = { areas: 12, size: 30, players: 16, routes: 200, seconds: 15.0 }
OptionParser.new do |o|
  o.on("--areas N", Integer) { |v| opts[:areas] = v }
  o.on("--size N", Integer) { |v| opts[:size] = v }
  o.on("--players N", Integer) { |v| opts[:players] = v }
  o.on("--routes N", Integer) { |v| opts[:routes] = v }
  o.on("--seconds N", Float) { |v| opts[:seconds] = v }
end.parse!

include YamiMUD # rubocop:disable Style/MixinUsage

def rss_mb = (File.foreach("/proc/self/status").find { |l| l.start_with?("VmRSS:") }.split[1].to_i / 1024.0).round(1)
def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

def ms
  t = now
  r = yield
  [((now - t) * 1000), r]
end

def spread(list)
  s = list.sort
  { "median" => s[s.size / 2], "95%" => s[(s.size * 0.95).floor], "longest" => s.last }.map { |k, v| "#{k} #{v.round(2)}" }.join(", ")
end

def times(n) = spread(Array.new(n) { |i| ms { yield i }[0] })

$stdout.sync = true
rng = Random.new(1)
root = Dir.mktmpdir("map-bench")
at_exit { FileUtils.rm_rf(root) }
FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), root)
packs = %w[example worldkit rpg resources equipment combat vehicles economy parties territory property]
Log.null!
cfg = Config.load(nil, root: root, overrides: { "network" => { "host" => "127.0.0.1", "port" => 0 }, "game" => { "content_packs" => packs, "start_room" => "sanctum:hall" },
                                               "storage" => { "fsync" => false }, "security" => { "landlock" => "off", "hash_workers" => 0 }, "logging" => { "enabled" => false } })
engine = Engine.new(cfg)
engine.boot!
w = engine.world
m = engine.mapping

size = opts[:size]
across = Math.sqrt(opts[:areas]).ceil
terrains = %w[plains forest hills road swamp]
t, = ms do
  w.geography.create("bench_world", level: "world", name: "Bench") unless w.geography.key?("bench_world")
  opts[:areas].times do |a|
    area = w.create_area("land#{a}", "Land #{a}")
    area.parent = "bench_world"
    ox = (a % across) * size
    oy = (a / across) * size
    size.times do |y|
      size.times do |x|
        r = w.create_room(area, "r#{x}_#{y}", "Place #{a}-#{x}-#{y}")
        r.coords = [ox + x, oy + y, 0]
        r.set_attr("terrain", terrains.sample(random: rng)) if rng.rand < 0.4
        r.set_flag("bank") if rng.rand < 0.002
      end
    end
  end
  w.geo_changed!
  lookup = {}
  w.areas.each_value { |a| a.rooms.each_value { |r| lookup[r.coords] = r if r.coords && a.key.start_with?("land") } }
  lookup.each do |(x, y, _), r|
    [["east", "west", 1, 0], ["north", "south", 0, 1], ["northeast", "southwest", 1, 1]].each do |dir, back, dx, dy|
      next if (dx + dy == 2 && rng.rand > 0.1) || rng.rand < 0.15

      o = lookup[[x + dx, y + dy, 0]] or next
      w.link(r, dir, o)
      w.link(o, back, r) unless rng.rand < 0.02
    end
  end
end
rooms = w.areas.values.select { |a| a.key.start_with?("land") }.flat_map { |a| a.rooms.values }
puts "#{w.rooms.size} rooms (#{rooms.size} made in #{(t / 1000).round(1)} s), Ruby #{RUBY_VERSION}, #{rss_mb} MB"

Sess = Struct.new(:character, :bytes, :messages) do
  def send_line(*) = nil
  def send_text(*) = nil
  def gmcp(_name, data) = (self.bytes += JSON.generate(data).bytesize) && (self.messages += 1)
  def gmcp?(*) = true
  def web_ui = nil
  def closed? = false
  def idle_seconds = 0
  def handler = nil
  def needs_prompt! = nil
  def draft_area = nil
  def account = @account ||= Struct.new(:role, :name).new("player", character.name.downcase)
  def protocols = @protocols ||= Struct.new(:gmcp_supports, :width).new({ "yami.map" => 1 }, 80).tap { |p| p.define_singleton_method(:method_missing) { |*| nil } }
end

before = rss_mb
people = Array.new(opts[:players]) do |i|
  c = Character.new(id: "c-bench#{i}", name: "Bench#{('a'.ord + i).chr}", account_name: "bench#{i}")
  w.place_character(c, rooms.sample(random: rng))
  c.session = Sess.new(c, 0, 0)
  rooms.each { |r| c.explore!(r.id) }
  c
end
a = people.first
puts "#{people.size} characters who know all of it: #{(rss_mb - before).round(1)} MB more"

puts "\nWhat things cost (ms, on the game loop unless it says otherwise)"
show = ->(what, value) { puts "  #{what.ljust(46)} #{value}" }
show.call("map (first time in an area)", times(12) { |i| w.move_actor(a, w.areas["land#{i % opts[:areas]}"].rooms.values[400], silent: true) && m.around_text(a) })
show.call("map (again)", times(50) { m.around_text(a) })
show.call("one move with a client's map open", times(300) { (ex = a.room.exits.values.sample(random: rng)) && w.move_actor(a, w.room(ex.to), silent: true) })
show.call("list of areas for a client", times(20) { m.areas_payload(a) })
show.call("finding a place by name", times(20) { |i| m.found(a, "place #{i % 12}-7-#{i}") })
show.call("first search after a new room (names again)", times(10) { |i| a.explore!("x:#{i}") && m.found(a, "place 3-3-3") })
bytes = 0
show.call("one area for a client, #{size * size} rooms (job)", times(12) { |i| m.each_area_slice(a, w.areas["land#{i % opts[:areas]}"], places: true) { |d| bytes += JSON.generate(d).bytesize } })
show.call("  its size", "#{(bytes / 12 / 1024.0).round} KB in #{(size * size / 200.0).ceil} parts")
show.call("overlay of an area (job)", times(12) { |i| m.overlay_payload(a, w.areas["land#{i % opts[:areas]}"], "danger") })
show.call("map world", times(10) { m.world_text(a) })

puts "\nRoutes between places anywhere (ms of work, in slices on the game loop)"
# (the longest step a way of this map space makes is worked out once, in the
# background; until then, and in spaces with ways out of them, no distance is
# known and the search looks at more rooms: "economical" always does)
w.space_span("bench_world")
500.times { engine.jobs.run }
Mapping::Routes::MODES.each do |mode|
  len = []
  seen = []
  t = Array.new(opts[:routes]) do
    from, to = rooms.sample(2, random: rng)
    ms do
      r = m.find_route(a, to, m.route_options(mode: mode), from: from)
      len << r.size
      seen << r.searched
    rescue Mapping::Routes::NoRoute
      nil
    end[0]
  end
  show.call("#{mode} (#{len.size} found, #{len.sum / [len.size, 1].max} rooms on average)", "#{spread(t)}; looked at #{seen.sum / [seen.size, 1].max} rooms")
end

# -- all at once, on the real loop -----------------------------------------------------------------
gaps = []
last = nil
stop = false
probe = lambda do
  t = now
  gaps << (t - last - 0.01) * 1000 if last
  last = t
  engine.scheduler.after(0.01, owner: :bench, name: "probe", &probe) unless stop
end
loop_thread = Thread.new { engine.run }
sleep 0.5
ask = Queue.new
engine.completions.push(-> { probe.call; ask << 1 })
ask.pop
sleep 2
quiet = gaps.dup
gaps.clear
routes = 0
moved = 0
engine.completions.push(lambda do
  engine.events.subscribe(:actor_entered, owner: :bench) { |e| moved += 1 if e[:actor].is_a?(Character) }
  people.each_with_index do |c, i|
    look = lambda do
      next if stop

      if i.even?
        m.send_area(c, w.areas["land#{rng.rand(opts[:areas])}"], places: true) { |d| c.session.gmcp("x", d) }
      else
        m.request_route(c, rooms.sample(random: rng), m.route_options(mode: Mapping::Routes::MODES[i % 4])) { |r, _| routes += 1 if r }
      end
      engine.scheduler.after(2.0 + (i * 0.05), owner: :bench, name: "bench #{i}", &look)
    end
    # half of them travel all the time, half look at maps and routes
    go = lambda do
      next if stop

      m.travel!(c, rooms.sample(random: rng), m.route_options) unless m.travelling?(c)
      engine.scheduler.after(5.0, owner: :bench, name: "bench #{i}", &go)
    end
    engine.scheduler.after(i * 0.1, owner: :bench, name: "bench #{i}", &(i < people.size / 2 ? go : look))
  end
end)
cpu0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
sleep opts[:seconds]
load = ((Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - cpu0) / opts[:seconds] * 100).round
stop = true
puts "\nThe game loop with #{people.size} players half of them travelling all the time, half opening whole maps or looking for routes every 2 seconds"
show.call("routes found, rooms walked", "#{routes}, #{moved} in #{opts[:seconds].round} s, #{load}% of one processor")
show.call("how late a 10 ms timer was, before (ms)", spread(quiet))
show.call("how late a 10 ms timer was, meanwhile (ms)", spread(gaps))
show.call("memory", "#{rss_mb} MB")
engine.completions.push(-> { engine.stop! }) if engine.respond_to?(:stop!)
loop_thread.kill
