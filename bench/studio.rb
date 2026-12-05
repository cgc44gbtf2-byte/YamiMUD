# frozen_string_literal: true

# The world building studio at scale, over real HTTP.
#
#   KEEP=1 ruby bench/autonomy.rb --seconds 5 --warmup 20   # builds and keeps a world
#   ruby bench/studio.rb /tmp/yamimud-autonomy... [--out FILE]
#
# The world: five 70x70 wildernesses and a city (25,689 rooms), 10,000
# NPCs (4,000 with minds), shops, resources, mechanisms; the server keeps
# simulating while the studio is used. Each studio request is timed from
# the client (Net::HTTP on another thread, keep-alive off) with its
# response size; meanwhile a probe measures how long the game loop takes
# to answer (what players would feel), every 50 ms.

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "optparse"
require "net/http"
require "yamimud"

opts = { out: nil, repeat: 5 }
OptionParser.new do |o|
  o.on("--repeat N", Integer) { |v| opts[:repeat] = v }
  o.on("--out FILE") { |v| opts[:out] = v }
end.parse!
root = ARGV.shift or abort("usage: ruby bench/studio.rb WORLD_DIR")

include YamiMUD # rubocop:disable Style/MixinUsage

$stdout.sync = true
def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

engine = Engine.new(Config.load(nil, root: root, overrides: {
                                  "network" => { "host" => "127.0.0.1", "port" => 0 },
                                  "studio" => { "enabled" => true, "port" => 0 },
                                  "security" => { "scrypt_n" => 1024, "landlock" => "off", "hash_workers" => 1,
                                                  "pbkdf2_iterations" => 1000 },
                                  "game" => { "content_packs" => %w[worldkit benchsim], "start_room" => "city:x0_y0" },
                                  "logging" => { "stdout" => false }
                                }))
engine.boot!
engine.accounts.create("Studiobench", "bench-password", role: "owner") unless engine.accounts.find("studiobench")
thread = Thread.new { engine.run }
port = engine.studio.port
on_loop = lambda do |&blk|
  q = Queue.new
  engine.completions.push(-> { q << blk.call })
  q.pop
end
world_info = on_loop.call { { "rooms" => engine.world.areas.values.sum { |a| a.rooms.size }, "npcs" => engine.world.npcs.size, "minds" => engine.brain.size } }
puts "world: #{world_info}"

# -- loop probe -------------------------------------------------------------------------------------
probe = []
probing = true
prober = Thread.new do
  while probing
    t = now
    q = Queue.new
    engine.completions.push(-> { q << true })
    q.pop
    probe << (now - t) * 1000
    sleep 0.05
  end
end

# -- client -----------------------------------------------------------------------------------------
class Client
  attr_reader :log

  def initialize(port)
    @port = port
    @log = []
  end

  def call(label, verb, path, body = nil, params: nil)
    path = "#{path}?#{URI.encode_www_form(params)}" if params
    http = Net::HTTP.new("127.0.0.1", @port)
    http.read_timeout = 120
    req = verb == :get ? Net::HTTP::Get.new(path) : Net::HTTP::Post.new(path)
    req["Cookie"] = @cookie if @cookie
    if verb == :post
      req["Content-Type"] = "application/json"
      req["X-CSRF-Token"] = @csrf if @csrf
      req.body = JSON.generate(body || {})
    end
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    res = http.request(req)
    ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) * 1000
    @log << { "label" => label, "status" => res.code.to_i, "ms" => ms.round(1), "bytes" => res.body.to_s.bytesize }
    data = JSON.parse(res.body) rescue {} # rubocop:disable Style/RescueModifier
    if label == "login" && res.code == "200"
      @cookie = res["set-cookie"].split(";").first
      @csrf = data["csrf"]
    end
    [res.code.to_i, data]
  end

  # Polls a 202 until the condition holds; returns elapsed ms.
  def wait(label, timeout: 300)
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    loop do
      break if yield

      raise "#{label}: timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) - t > timeout

      sleep 0.1
    end
    ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) * 1000).round
  end
end

c = Client.new(port)
c.call("login", :post, "/api/login", { "account" => "Studiobench", "password" => "bench-password" })
results = { "background" => {} }
opts[:repeat].times do
  c.call("tree", :get, "/api/tree")
  c.call("search rooms (full scan, 25k)", :get, "/api/search", params: { q: "zzz-no-match", kind: "room" })
  c.call("search rooms (match)", :get, "/api/search", params: { q: "x10_y1", kind: "room", limit: 50 })
  c.call("search prototypes", :get, "/api/search", params: { q: "citizen", kind: "proto", limit: 50 })
  c.call("area info (4,900 rooms)", :get, "/api/area", params: { area: "wild1" })
  c.call("rooms page (100)", :get, "/api/rooms", params: { area: "wild1", limit: 100, offset: 2000 })
  c.call("map window 40x30", :get, "/api/map", params: { area: "wild1", z: 0, x0: 10, x1: 50, y0: 10, y1: 40 })
  c.call("map window max (3,000 rooms)", :get, "/api/map", params: { area: "wild1", z: 0, x0: 0, x1: 70, y0: 0, y1: 70 })
  c.call("room info", :get, "/api/room", params: { id: "wild1:x10_y10" })
  c.call("npcs page (50)", :get, "/api/npcs", params: { area: "city", limit: 50 })
  c.call("economy (shops page)", :get, "/api/economy", params: { limit: 50 })
  c.call("economy activity", :get, "/api/economy/activity", params: { limit: 50 })
  c.call("environment", :get, "/api/environment", params: { limit: 50 })
  c.call("quests check", :get, "/api/quests/check")
  c.call("mechanisms (city)", :get, "/api/mechanisms", params: { area: "city" })
  c.call("drafts", :get, "/api/drafts")
end
_, npcs = c.call("npcs page (50)", :get, "/api/npcs", params: { area: "city", limit: 50 })
mindful = npcs["items"].find { |n| n["mind"] } || npcs["items"].first
opts[:repeat].times { c.call("npc inspect", :get, "/api/npc", params: { id: mindful["id"] }) } if mindful

# -- drafts on a 4,900-room area: background start, edits, validation, publish ----------------------
code, = c.call("first edit (starts a background draft)", :post, "/api/room/set", { "id" => "wild2:x5_y5", "field" => "name", "value" => "Studio clearing" })
results["background"]["first_edit_status"] = code
results["background"]["draft_ready_ms"] = c.wait("draft") do
  code, st = c.call("draft status (poll)", :get, "/api/draft", params: { area: "wild2" })
  raise "draft: #{code} #{st}" if code >= 400

  st["exists"] && !st["preparing"]
end
c.call("room edit in draft", :post, "/api/room/set", { "id" => "wild2:x5_y5", "field" => "name", "value" => "Studio clearing" })
opts[:repeat].times do |i|
  c.call("room edit in draft", :post, "/api/room/set", { "id" => "wild2:x#{6 + i}_y5", "field" => "description", "value" => "Edited from the studio (#{i})." })
end
c.call("room create in draft", :post, "/api/room/create", { "area" => "wild2", "name" => "A studio glade", "x" => 90, "y" => 90 })
c.call("bulk edit 50 rooms", :post, "/api/bulk", { "area" => "wild2", "ids" => (0...50).map { |i| "wild2:x#{i}_y20" }, "field" => "terrain", "value" => "forest" })
c.call("undo", :post, "/api/draft/undo", { "area" => "wild2" })
c.call("redo", :post, "/api/draft/redo", { "area" => "wild2" })
c.call("map window in draft", :get, "/api/map", params: { area: "wild2", z: 0, x0: 70, x1: 110, y0: 0, y1: 30 })
results["background"]["diff_ms"] = c.wait("diff") do
  code, = c.call("diff (poll)", :get, "/api/draft/diff", params: { area: "wild2" })
  raise "diff: #{code}" if code >= 400

  code == 200
end
results["background"]["validate_ms"] = c.wait("validate") do
  code, data = c.call("validate (poll)", :get, "/api/draft/validate", params: { area: "wild2" })
  raise "validate: #{code} #{data}" if code >= 400

  results["background"]["validation_ok"] = data["ok"]
  code == 200 && !data["pending"]
end
c.call("publication preview", :get, "/api/draft/preview", params: { area: "wild2" })
code, = c.call("publish (background)", :post, "/api/draft/publish", { "area" => "wild2", "message" => "bench" })
results["background"]["publish_status"] = code
results["background"]["publish_ms"] = c.wait("publish") do
  !c.call("draft status (poll)", :get, "/api/draft", params: { area: "wild2" })[1]["exists"]
end
live_name = on_loop.call { engine.world.room("wild2:x5_y5").name }
results["background"]["published_name_live"] = live_name
_, revs = c.call("revisions", :get, "/api/revisions", params: { area: "wild2" })
n = revs["revisions"].first["n"]
results["background"]["revision_diff_ms"] = c.wait("revision diff") do
  code, = c.call("revision diff (poll)", :get, "/api/revision/diff", params: { area: "wild2", a: n - 1 })
  raise "revision diff: #{code}" if code >= 400

  code == 200
end
code, = c.call("rollback (4,900 rooms)", :post, "/api/revision/rollback", { "area" => "wild2", "n" => n - 1 })
results["background"]["rollback_status"] = code
results["background"]["rollback_ms"] = c.wait("rollback") do
  code, data = c.call("revisions (poll)", :get, "/api/revisions", params: { area: "wild2" })
  raise "rollback: #{data}" if code >= 400 || data["rollback_error"]

  !data["rolling_back"]
end
results["background"]["rolled_back_name_live"] = on_loop.call { engine.world.room("wild2:x5_y5").name }

probing = false
prober.join
pct = ->(list, p) { list.empty? ? nil : list.sort[((list.size - 1) * p).round].round(2) }
rows = c.log.reject { |r| r["label"].include?("(poll)") }.group_by { |r| r["label"] }.map do |label, list|
  ms = list.map { |r| r["ms"] }
  { "request" => label, "n" => list.size, "status" => list.map { |r| r["status"] }.uniq, "ms_p50" => pct.(ms, 0.5),
    "ms_max" => ms.max, "kb" => (list.map { |r| r["bytes"] }.max / 1024.0).round(1) }
end
results.merge!("version" => YamiMUD::VERSION, "ruby" => RUBY_VERSION, "cpus" => Etc.nprocessors, "world" => world_info,
               "requests" => rows,
               "loop_probe_ms" => { "n" => probe.size, "p50" => pct.(probe, 0.5), "p99" => pct.(probe, 0.99), "max" => probe.max&.round(2) },
               "slow_requests_over_100ms" => c.log.count { |r| r["ms"] > 100 })
rows.each { |r| puts format("%-42s %3d  %4s  p50 %8.1f ms  max %8.1f ms  %8.1f KB", r["request"], r["n"], r["status"].join("/"), r["ms_p50"], r["ms_max"], r["kb"]) }
puts JSON.pretty_generate(results.except("requests"))
File.write(opts[:out], JSON.pretty_generate(results)) if opts[:out]
engine.request_shutdown("bench", delay: 0)
thread.join(60)
exit!(0)
