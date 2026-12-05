# frozen_string_literal: true

require_relative "support"
require "net/http"

# The world building studio over real HTTP: authentication, sessions, CSRF,
# authorization (per area, per zone, admin-only), input checks, the editing
# APIs and their draft isolation, undo/redo, concurrent edits, validation,
# publishing, rollback and persistence.
class TestStudio < Minitest::Test
  include IntegrationHelpers

  # A tiny browser: keeps the cookie and CSRF token, sends JSON.
  class Client
    attr_reader :csrf, :last

    def initialize(port, origin: nil)
      @port = port
      @cookie = nil
      @csrf = nil
      @origin = origin
    end

    def login(account, password)
      r = request(:post, "/api/login", { "account" => account, "password" => password }, csrf: false)
      if r[0] == 200
        @cookie = @last["set-cookie"].to_s.split(";").first
        @csrf = r[1]["csrf"]
      end
      r
    end

    def get(path, params = {})
      qs = URI.encode_www_form(params)
      request(:get, qs.empty? ? path : "#{path}?#{qs}")
    end

    def post(path, body = {}, csrf: true, content_type: "application/json", raw: nil)
      request(:post, path, body, csrf: csrf, content_type: content_type, raw: raw)
    end

    def request(verb, path, body = nil, csrf: true, content_type: "application/json", raw: nil)
      http = Net::HTTP.new("127.0.0.1", @port)
      http.read_timeout = 15
      req = verb == :get ? Net::HTTP::Get.new(path) : Net::HTTP::Post.new(path)
      req["Cookie"] = @cookie if @cookie
      req["Origin"] = @origin if @origin
      if verb == :post
        req["Content-Type"] = content_type
        req["X-CSRF-Token"] = @csrf if csrf && @csrf
        req.body = raw || JSON.generate(body || {})
      end
      @last = http.request(req)
      data = begin
        JSON.parse(@last.body.to_s)
      rescue JSON::ParserError
        @last.body
      end
      [@last.code.to_i, data]
    end

    def ok!(r)
      raise "expected success, got #{r[0]}: #{r[1].inspect}" unless r[0].between?(200, 299)

      r[1]
    end
  end

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def config(extra = {})
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[example worldkit], "start_room" => "sanctum:hall" },
                                 "studio" => { "enabled" => true, "port" => 0 } }, extra)
  end

  def on_loop
    q = Queue.new
    @engine.completions.push(-> { q << (begin; yield; rescue StandardError => e; e; end) })
    r = q.pop
    raise r if r.is_a?(StandardError)

    r
  end

  def boot_with_accounts(extra = {})
    start_engine(@root, config(extra)) do |e|
      e.accounts.create("Owner", "secret123", role: "owner")
      e.accounts.create("Bob", "secret123", role: "builder")
      e.accounts.create("Carol", "secret123", role: "builder")
      e.accounts.create("Pete", "secret123")
    end
    @port = @engine.studio.port
  end

  def client(account = nil, origin: nil)
    c = Client.new(@port, origin: origin)
    c.ok!(c.login(account, "secret123")) if account
    c
  end

  def test_static_files_and_security_headers
    boot_with_accounts
    c = client
    code, body = c.get("/")
    assert_equal 200, code
    assert_includes body, "YamiMUD Studio"
    csp = c.last["content-security-policy"]
    assert_includes csp, "default-src 'self'"
    assert_equal "DENY", c.last["x-frame-options"]
    assert_equal "nosniff", c.last["x-content-type-options"]
    assert_equal 200, c.get("/studio.js")[0]
    # No path from the request reaches the filesystem.
    ["/../config/yamimud.yml", "/%2e%2e/%2e%2e/etc/passwd", "/studio.js/../../lib/yamimud.rb", "/public/studio/studio.js"].each do |path|
      code, = c.get(path)
      assert_equal 404, code, path
    end
  end

  def test_authentication_sessions_and_csrf
    boot_with_accounts
    anon = client
    assert_equal 401, anon.get("/api/tree")[0]
    assert_equal 401, anon.login("Owner", "wrong-password")[0]
    assert_equal 403, anon.login("Pete", "secret123")[0], "players cannot use the studio"
    c = client("Owner")
    assert_equal 200, c.get("/api/session")[0]
    assert_includes c.last.body, "csrf"
    cookie = c.instance_variable_get(:@cookie)
    assert_match(/HttpOnly; SameSite=Strict/, c.ok!(c.login("Owner", "secret123")) && c.last["set-cookie"])
    _ = cookie
    # Changes need the CSRF token, JSON, and a same-origin Origin.
    assert_equal 403, c.post("/api/zone/create", { "level" => "universe", "key" => "u1", "name" => "U" }, csrf: false)[0]
    assert_equal 403, c.post("/api/zone/create", {}, content_type: "application/x-www-form-urlencoded", raw: "level=universe")[0]
    evil = Client.new(@port, origin: "https://evil.example")
    evil.instance_variable_set(:@cookie, c.instance_variable_get(:@cookie))
    evil.instance_variable_set(:@csrf, c.csrf)
    assert_equal 403, evil.post("/api/zone/create", { "level" => "universe", "key" => "u1", "name" => "U" })[0]
    same = Client.new(@port, origin: "http://127.0.0.1:#{@port}")
    same.instance_variable_set(:@cookie, c.instance_variable_get(:@cookie))
    same.instance_variable_set(:@csrf, c.csrf)
    assert_equal 200, same.post("/api/zone/create", { "level" => "universe", "key" => "u1", "name" => "U" })[0]
    # Malformed input.
    assert_equal 400, c.post("/api/zone/create", {}, raw: "{not json")[0]
    assert_equal 400, c.post("/api/zone/create", {}, raw: "[1,2]")[0]
    assert_equal 400, c.get("/api/room", "id" => "../../etc/passwd")[0]
    assert_equal 400, c.get("/api/area", "area" => "../x")[0]
    assert_equal 413, c.post("/api/zone/create", {}, raw: JSON.generate({ "x" => "a" * 600_000 }))[0]
    # Logging out ends the session; a demoted account loses access at once.
    c.ok!(c.post("/api/logout"))
    assert_equal 401, c.get("/api/tree")[0]
    b = client("Bob")
    on_loop { a = @engine.accounts.find("bob"); a.role = "player"; @engine.accounts.save(a) }
    assert_equal 403, b.get("/api/tree")[0]
  end

  def test_rate_limited_logins
    boot_with_accounts("security" => { "account_failures" => 3 })
    c = client
    codes = Array.new(8) { c.login("Carol", "nope")[0] }
    assert_includes codes, 429
  end

  def test_authorization_by_area_and_zone
    boot_with_accounts
    o = client("Owner")
    o.ok!(o.post("/api/zone/create", { "level" => "universe", "key" => "alpha", "name" => "Alpha" }))
    o.ok!(o.post("/api/zone/create", { "level" => "universe", "key" => "beta", "name" => "Beta" }))
    o.ok!(o.post("/api/zone/set", { "key" => "alpha", "field" => "owners", "value" => "+bob" }))
    o.ok!(o.post("/api/draft/publish", { "area" => "geography" }))
    o.ok!(o.post("/api/area/create", { "key" => "aland", "name" => "A Land", "zone" => "alpha" }))
    o.ok!(o.post("/api/room/create", { "area" => "aland", "key" => "gate", "name" => "Gate", "x" => 0, "y" => 0 }))
    o.ok!(o.post("/api/draft/publish", { "area" => "aland" }))
    o.ok!(o.post("/api/area/create", { "key" => "bland", "name" => "B Land", "zone" => "beta" }))
    o.ok!(o.post("/api/room/create", { "area" => "bland", "key" => "gate", "name" => "B Gate" }))
    o.ok!(o.post("/api/draft/publish", { "area" => "bland" }))
    b = client("Bob")
    tree = b.ok!(b.get("/api/tree"))
    assert_equal ["alpha"], tree["zones"].map { |z| z["key"] }, "Bob sees only his universe"
    assert_equal 200, b.get("/api/room", "id" => "aland:gate")[0]
    # Cross-universe access is refused for reads and writes alike.
    assert_equal 403, b.get("/api/room", "id" => "bland:gate")[0]
    assert_equal 403, b.get("/api/area", "area" => "bland")[0]
    assert_equal 403, b.post("/api/room/set", { "id" => "bland:gate", "field" => "name", "value" => "Mine" })[0]
    assert_equal 403, b.post("/api/room/create", { "area" => "bland", "name" => "x" })[0]
    assert_equal 403, b.get("/api/map", "area" => "bland")[0]
    assert_equal [], b.ok!(b.get("/api/search", "q" => "gate"))["results"].map { |r| r["area"] }.reject { |a| a == "aland" }
    assert_equal 403, b.post("/api/zone/set", { "key" => "beta", "field" => "name", "value" => "x" })[0]
    # No exits into another universe, whether or not the room exists.
    assert_equal 403, b.post("/api/exit/create", { "room" => "aland:gate", "dir" => "portal", "to" => "bland:gate" })[0]
    assert_equal 403, b.post("/api/exit/create", { "room" => "aland:gate", "dir" => "portal", "to" => "bland:nothing" })[0]
    # Admin-only operations.
    assert_equal 403, b.post("/api/record/create", { "type" => "faction", "id" => "f", "where" => "global" })[0]
    assert_equal 403, b.post("/api/environment/time", { "calendar" => "default", "hour" => 3 })[0]
    assert_equal 403, b.post("/api/zone/create", { "level" => "universe", "key" => "gamma", "name" => "G" })[0]
    assert_equal 403, b.post("/api/area/create", { "key" => "free", "name" => "Free" })[0]
    # Within his zone Bob builds freely.
    b.ok!(b.post("/api/room/set", { "id" => "aland:gate", "field" => "name", "value" => "Bob's Gate" }))
    c = client("Carol")
    assert_equal [], c.ok!(c.get("/api/tree"))["zones"]
    assert_equal 403, c.get("/api/room", "id" => "aland:gate")[0]
  end

  def test_editing_goes_to_drafts_with_undo_redo_and_publishing
    boot_with_accounts
    o = client("Owner")
    w = @engine.world
    o.ok!(o.post("/api/room/set", { "id" => "sanctum:hall", "field" => "name", "value" => "Studio Hall" }))
    assert_equal "Studio Hall", o.ok!(o.get("/api/room", "id" => "sanctum:hall"))["fields"].find { |f| f["name"] == "name" }["value"]
    refute_equal "Studio Hall", on_loop { w.room("sanctum:hall").name }, "the live world is untouched until publishing"
    r = o.ok!(o.post("/api/room/create", { "area" => "sanctum", "name" => "Studio Annex", "x" => 5, "y" => 0, "from" => "sanctum:hall", "dir" => "northeast" }))
    annex = r["id"]
    o.ok!(o.post("/api/exit/set", { "room" => "sanctum:hall", "dir" => "northeast", "field" => "flags", "value" => "+hidden" }))
    o.ok!(o.post("/api/exit/set", { "room" => "sanctum:hall", "dir" => "northeast", "field" => "requires", "value" => "time:night" }))
    assert_equal 422, o.post("/api/exit/set", { "room" => "sanctum:hall", "dir" => "northeast", "field" => "requires", "value" => "bogus" })[0]
    o.ok!(o.post("/api/room/move", { "id" => annex, "x" => 3, "y" => 2, "z" => 1 }))
    o.ok!(o.post("/api/bulk", { "area" => "sanctum", "ids" => ["sanctum:hall", annex], "field" => "terrain", "value" => "forest" }))
    proto = o.ok!(o.post("/api/proto/create", { "area" => "sanctum", "kind" => "npc", "key" => "scribe", "name" => "a scribe" }))
    o.ok!(o.post("/api/proto/set", { "id" => proto["id"], "field" => "mind", "value" => JSON.generate({ "home" => annex, "traits" => { "curiosity" => 0.9 } }) }))
    assert_equal 422, o.post("/api/proto/set", { "id" => proto["id"], "field" => "mind", "value" => '{"traits":{"curiosity":9}}' })[0]
    o.ok!(o.post("/api/reset/add", { "area" => "sanctum", "room" => annex, "proto" => proto["id"], "limit" => 2 }))
    map = o.ok!(o.get("/api/map", "area" => "sanctum", "z" => 1))
    room = map["rooms"].find { |x| x["id"] == annex }
    assert_equal [3, 2], [room["x"], room["y"]]
    assert_equal "forest", room["terrain"]
    assert_equal 1, room["placed"].size
    assert_nil on_loop { w.room(annex) }
    # Undo walks back the edits one by one; redo replays them.
    st = o.ok!(o.get("/api/draft", "area" => "sanctum"))
    assert_operator st["history"]["undo"].size, :>=, 8
    o.ok!(o.post("/api/draft/undo", { "area" => "sanctum" })) # placement
    assert_empty o.ok!(o.get("/api/room", "id" => annex))["placed"]
    o.ok!(o.post("/api/draft/redo", { "area" => "sanctum" }))
    assert_equal 1, o.ok!(o.get("/api/room", "id" => annex))["placed"].size
    # A publication preview, then publishing.
    pv = o.ok!(o.get("/api/draft/preview", "area" => "sanctum"))
    assert_operator pv["diff"]["total"], :>=, 3
    assert pv["validation"]["ok"], pv["validation"].inspect
    rev = o.ok!(o.post("/api/draft/publish", { "area" => "sanctum", "message" => "from the studio" }))["revision"]
    assert_equal "Studio Hall", on_loop { w.room("sanctum:hall").name }
    assert on_loop { w.room("sanctum:hall").get_exit("northeast").hidden? }
    assert_equal [3, 2, 1], on_loop { w.room(annex).coords }
    refute_nil on_loop { w.prototype(proto["id"])["mind"] }
    # Rollback to before the studio's publish.
    revs = o.ok!(o.get("/api/revisions", "area" => "sanctum"))["revisions"]
    assert_equal rev, revs.first["n"]
    o.ok!(o.post("/api/revision/rollback", { "area" => "sanctum", "n" => rev - 1 }))
    assert_nil on_loop { w.room(annex) }
    # Persistence across a restart.
    o.ok!(o.post("/api/room/set", { "id" => "sanctum:hall", "field" => "description", "value" => "Saved in a draft." }))
    stop_engine
    start_engine(@root, config)
    @port = @engine.studio.port
    o = client("Owner")
    desc = o.ok!(o.get("/api/room", "id" => "sanctum:hall"))["fields"].find { |f| f["name"] == "description" }["value"]
    assert_equal "Saved in a draft.", desc
    assert_equal rev + 1, o.ok!(o.get("/api/revisions", "area" => "sanctum"))["revisions"].first["n"]
  end

  def test_concurrent_builders
    boot_with_accounts
    o = client("Owner")
    o.ok!(o.post("/api/zone/create", { "level" => "universe", "key" => "shared", "name" => "Shared" }))
    o.ok!(o.post("/api/zone/set", { "key" => "shared", "field" => "owners", "value" => "+bob +carol" }))
    o.ok!(o.post("/api/draft/publish", { "area" => "geography" }))
    o.ok!(o.post("/api/area/set", { "area" => "sanctum", "field" => "parent", "value" => "shared" }))
    o.ok!(o.post("/api/draft/publish", { "area" => "sanctum" }))
    b = client("Bob")
    c = client("Carol")
    seen = b.ok!(b.get("/api/room", "id" => "sanctum:hall"))["etag"]
    c.ok!(c.post("/api/room/set", { "id" => "sanctum:hall", "field" => "name", "value" => "Carol's Hall" }))
    code, data = b.post("/api/room/set", { "id" => "sanctum:hall", "field" => "name", "value" => "Bob's Hall", "etag" => seen })
    assert_equal 409, code, "Bob edited a stale copy"
    refute_nil data.dig("current", "etag")
    b.ok!(b.post("/api/room/set", { "id" => "sanctum:hall", "field" => "name", "value" => "Bob's Hall", "etag" => data.dig("current", "etag") }))
    # Carol's undo would now overwrite Bob's later change: refused unless forced.
    assert_equal 409, c.post("/api/draft/undo", { "area" => "sanctum" })[0]
    editors = b.ok!(b.get("/api/drafts"))["drafts"].find { |d| d["key"] == "sanctum" }["editors"]
    assert_equal %w[bob carol], editors.sort - ["owner"]
    # A live change made after the draft began is detected at publish.
    on_loop { w = @engine.world; w.room("sanctum:garden").name = "Changed Live"; w.room("sanctum:garden").definition_changed! }
    assert o.ok!(o.get("/api/draft/preview", "area" => "sanctum"))["stale"]
    assert_equal 422, o.post("/api/draft/publish", { "area" => "sanctum" })[0]
    o.ok!(o.post("/api/draft/publish", { "area" => "sanctum", "force" => true }))
  end

  def test_designers_dialogue_quests_mechanisms_economy_environment
    boot_with_accounts
    o = client("Owner")
    nodes = { "hi" => { "text" => "Hello.", "choices" => [{ "text" => "Work?", "to" => "job", "if" => ["!quest_active:fetch"] },
                                                         { "text" => "Secret", "to" => "secret", "if" => ["flag:trusted"] },
                                                         { "text" => "Buy (5)", "to" => "hi", "do" => ["charge:5", "set_flag:trusted"] }] },
              "job" => { "text" => "Fetch my lamp.", "do" => ["accept:fetch"] }, "secret" => { "text" => "Shh.", "end" => true },
              "orphan" => { "text" => "Nobody gets here." } }
    o.ok!(o.post("/api/record/create", { "type" => "dialogue", "id" => "talk", "where" => "global" }))
    assert_equal 422, o.post("/api/record/set", { "type" => "dialogue", "id" => "talk", "where" => "global", "data" => { "nodes" => { "a" => { "choices" => [{ "text" => "x", "to" => "nope" }] } } } })[0]
    o.ok!(o.post("/api/record/set", { "type" => "dialogue", "id" => "talk", "where" => "global", "data" => { "start" => "hi", "nodes" => nodes } }))
    chk = o.ok!(o.get("/api/dialogue/check", "id" => "talk", "where" => "global"))
    assert(chk["problems"].any? { |p| p["node"] == "orphan" })
    assert(chk["problems"].any? { |p| p["problem"].include?("accept:fetch") })
    pv = o.ok!(o.post("/api/dialogue/preview", { "id" => "talk", "where" => "global", "state" => { "money" => 3 }, "path" => [2] }))
    assert_includes pv["transcript"].join, "cannot afford"
    pv = o.ok!(o.post("/api/dialogue/preview", { "id" => "talk", "where" => "global", "state" => { "money" => 9 }, "path" => [2] }))
    assert(pv["choices"].find { |c| c["text"] == "Secret" }["available"])
    assert_equal 4, pv["state"]["money"]
    # Quests: references and requirement cycles.
    o.ok!(o.post("/api/record/create", { "type" => "quest", "id" => "a", "where" => "global", "data" => { "name" => "A", "requires" => ["quest:b"], "objectives" => ["visit:sanctum:hall"] } }))
    o.ok!(o.post("/api/record/create", { "type" => "quest", "id" => "b", "where" => "global", "data" => { "name" => "B", "requires" => ["quest:a"], "objectives" => ["visit:sanctum:nowhere"] } }))
    o.ok!(o.post("/api/record/create", { "type" => "quest", "id" => "c", "where" => "global", "data" => { "name" => "C", "requires" => ["quest:zzz", "faction:guild>=5000"] } }))
    qc = o.ok!(o.get("/api/quests/check"))
    probs = qc["problems"].map { |p| "#{p['quest']}: #{p['problem']}" }
    assert(probs.any? { |p| p.start_with?("a: part of a requirement cycle") })
    assert(probs.any? { |p| p.start_with?("b: visit:sanctum:nowhere") })
    assert(probs.any? { |p| p.include?("unknown quest zzz") })
    assert(probs.any? { |p| p.include?("can never be reached") })
    assert_equal 2, qc["edges"].size
    # Mechanisms: graph and preview through a channel.
    o.ok!(o.post("/api/proto/create", { "area" => "sanctum", "kind" => "item", "key" => "lever" }))
    o.ok!(o.post("/api/proto/set", { "id" => "sanctum:lever", "field" => "mechanism", "value" => JSON.generate({ "states" => %w[up down], "actions" => { "pull" => { "from" => ["up"], "to" => "down" } }, "effects" => { "down" => [{ "signal" => "g", "value" => "open" }] } }) }))
    o.ok!(o.post("/api/proto/create", { "area" => "sanctum", "kind" => "item", "key" => "gate" }))
    o.ok!(o.post("/api/proto/set", { "id" => "sanctum:gate", "field" => "mechanism", "value" => JSON.generate({ "states" => %w[shut open], "channel" => "g", "effects" => { "open" => [{ "exit" => "sanctum:hall/east", "do" => "open" }] } }) }))
    m = o.ok!(o.get("/api/mechanisms", "area" => "sanctum"))
    assert(m["links"].any? { |l| l["from"] == "sanctum:lever" && l["to"] == "sanctum:gate" })
    pr = o.ok!(o.post("/api/mechanism/preview", { "id" => "sanctum:lever", "state" => "up", "verb" => "pull" }))
    assert_equal "up → down", pr["result"]
    assert(pr["steps"].any? { |s| s["object"] == "sanctum:gate" && s["to"] == "open" })
    assert(pr["steps"].any? { |s| s.dig("effect", "exit") == "sanctum:hall/east" })
    # Economy: shops with stock; live state and restocking.
    o.ok!(o.post("/api/proto/set", { "id" => "sanctum:lever", "field" => "value", "value" => "5" }))
    o.ok!(o.post("/api/draft/publish", { "area" => "sanctum" }))
    o.ok!(o.post("/api/record/create", { "type" => "shop", "id" => "stall", "where" => "sanctum", "data" => { "name" => "Stall", "room" => "sanctum:hall", "sells" => ["sanctum:lever"], "stock" => { "sanctum:lever" => 2 }, "wallet" => 10 } }))
    o.ok!(o.post("/api/draft/publish", { "area" => "sanctum" }))
    eco = o.ok!(o.get("/api/economy"))
    stall = eco["items"].find { |s| s["key"] == "sanctum:stall" }
    assert_equal 2, stall["items"].first["stock"]
    o.ok!(o.post("/api/economy/restock", { "shop" => "sanctum:stall" }))
    # Environment: conditions with intensity, admin weather/time/events.
    o.ok!(o.post("/api/environment/condition", { "scope" => "area:sanctum", "name" => "foggy", "intensity" => 40 }))
    env = o.ok!(o.get("/api/environment"))
    assert(env["conditions"]["items"].any? { |c| c["name"] == "foggy" && c["value"] == 40.0 })
    o.ok!(o.post("/api/environment/time", { "calendar" => "default", "hour" => 7 }))
    assert_equal "07:00", o.ok!(o.get("/api/environment"))["calendars"].find { |c| c["id"] == "default" }["time"]
    # Read-only content definitions (no code is exposed or executable).
    defs = o.ok!(o.get("/api/content", "kind" => "terrain"))["definitions"]
    refute_empty defs
    assert_equal 400, o.get("/api/content", "kind" => "eval")[0]
  end

  def test_npc_inspection_and_generation_preview
    boot_with_accounts
    o = client("Owner")
    o.ok!(o.post("/api/proto/create", { "area" => "sanctum", "kind" => "npc", "key" => "monk", "name" => "a monk" }))
    o.ok!(o.post("/api/proto/set", { "id" => "sanctum:monk", "field" => "mind", "value" => '{"home": "sanctum:hall"}' }))
    o.ok!(o.post("/api/draft/publish", { "area" => "sanctum" }))
    npc = on_loop { @engine.world.spawn("sanctum:monk", into: @engine.world.room("sanctum:hall")) }
    info = o.ok!(o.get("/api/npc", "id" => npc.id))
    assert info["mind"]
    assert_includes info["explain"]["needs"].keys, "energy"
    refute_empty info["explain"]["scores"]
    o.ok!(o.post("/api/npc/think", { "id" => npc.id }))
    list = o.ok!(o.get("/api/npcs", "area" => "sanctum"))
    assert(list["items"].any? { |n| n["id"] == npc.id && n["mind"] })
    g = o.ok!(o.post("/api/generate/preview", { "type" => "dungeon", "params" => { "rooms" => "12" }, "seed" => 4 }))
    assert_equal 12, g["count"]
    assert_equal 12, g["rooms"].size
    o.ok!(o.post("/api/generate/create", { "type" => "forest", "params" => { "width" => "4", "height" => "4" }, "area" => "grove" }))
    assert_equal 16, o.ok!(o.get("/api/area", "area" => "grove"))["area"]["rooms"]
    assert_nil on_loop { @engine.world.areas["grove"] }, "generated areas are drafts"
  end

  # Large areas (here: any area, via world.background_rooms) take the
  # background paths: draft start, diff, validation, publish, revision
  # diff and rollback answer 202 until their job is done.
  def test_background_paths_for_large_areas
    boot_with_accounts("world" => { "background_rooms" => 1 })
    o = client("Owner")
    poll = lambda do |&req|
      50.times do
        code, data = req.call
        return data if code == 200
        raise "unexpected #{code}: #{data}" unless code == 202

        sleep 0.1
      end
      flunk "still pending"
    end
    code, = o.post("/api/room/set", { "id" => "sanctum:hall", "field" => "name", "value" => "Background Hall" })
    assert_equal 202, code, "the draft is prepared in the background"
    poll.call { st = o.get("/api/draft", "area" => "sanctum"); st[1]["exists"] && !st[1]["preparing"] ? [200, st[1]] : [202, st[1]] }
    o.ok!(o.post("/api/room/set", { "id" => "sanctum:hall", "field" => "name", "value" => "Background Hall" }))
    diff = poll.call { o.get("/api/draft/diff", "area" => "sanctum") }
    assert_equal 1, diff["total"]
    assert poll.call { o.get("/api/draft/validate", "area" => "sanctum") }["ok"]
    assert_equal 202, o.post("/api/draft/publish", { "area" => "sanctum" })[0]
    poll.call { st = o.get("/api/draft", "area" => "sanctum"); st[1]["exists"] ? [202, st[1]] : [200, st[1]] }
    assert_equal "Background Hall", on_loop { @engine.world.room("sanctum:hall").name }
    n = o.ok!(o.get("/api/revisions", "area" => "sanctum"))["revisions"].first["n"]
    rd = poll.call { o.get("/api/revision/diff", "area" => "sanctum", "a" => n - 1) }
    assert(rd["lines"].any? { |l| l.include?("sanctum:hall") })
    assert_equal 202, o.post("/api/revision/rollback", { "area" => "sanctum", "n" => n - 1 })[0]
    poll.call { r = o.get("/api/revisions", "area" => "sanctum"); r[1]["rolling_back"] ? [202, r[1]] : [200, r[1]] }
    refute_equal "Background Hall", on_loop { @engine.world.room("sanctum:hall").name }
    assert_equal n + 1, o.ok!(o.get("/api/revisions", "area" => "sanctum"))["revisions"].first["n"]
  end
end
