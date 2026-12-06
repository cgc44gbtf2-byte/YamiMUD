# frozen_string_literal: true

require_relative "support"
require "net/http"

# Combat in a running server: Telnet commands, Char.Combat over GMCP
# (change-only), and the Studio's Combat tab (definitions, previews in
# the worker process, simulation batches and jobs, permissions, drafts,
# publishing and rollback, live view for admins).
class TestCombatIntegration < Minitest::Test
  include IntegrationHelpers

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def config(extra = {})
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[example rpg resources equipment combat], "start_room" => "sanctum:hall" },
                                 "studio" => { "enabled" => true, "port" => 0 },
                                 "combat" => { "protocol_interval" => 0.1 } }, extra)
  end

  def on_loop
    q = Queue.new
    @engine.completions.push(-> { q << (begin; yield; rescue StandardError => e; e; end) })
    r = q.pop
    raise r if r.is_a?(StandardError)

    r
  end

  def to_yard(name)
    on_loop do
      c = @engine.world.character(name)
      @engine.world.move_actor(c, @engine.world.room("arena:yard"), silent: true)
    end
  end

  def test_commands_and_change_only_gmcp
    start_engine(@root, config)
    m = client(mudlet: true)
    m.expect("Account name:")
    m.cmd("Mia", "(y/n)")
    m.cmd("y", "Choose a password:")
    m.cmd("secret123", "Repeat")
    m.cmd("secret123", "Choice:")
    m.cmd("new", "Character name:")
    m.cmd("Mira", "> ")
    to_yard("Mira")
    dummy = on_loop { @engine.world.spawn("arena:dummy", into: @engine.world.room("arena:yard")) }
    m.cmd("consider dummy", /training dummy/)
    m.cmd("combat actions", /attack/)
    count = -> { m.gmcp.count { |p, _| p == "Char.Combat" } }
    sleep 0.4
    idle = count.()
    sleep 0.4
    assert_equal idle, count.(), "out of combat and nothing changes: nothing is sent"
    m.cmd("attack dummy", /dummy/)
    m.wait_for { m.gmcp.reverse.find { |p, d| p == "Char.Combat" && d["engaged"] } }
    c = m.gmcp.reverse.find { |p, d| p == "Char.Combat" && d["engaged"] }[1]
    assert_equal "a training dummy", c["target"]["name"]
    m.cmd("stance block", /block|stance/i)
    m.cmd("combat", /dummy|engag/i)
    on_loop { @engine.combat.end_engagement(@engine.combat.engagement_of(dummy), :peace) }
    m.wait_for { m.gmcp.reverse.find { |p, _| p == "Char.Combat" }[1]["engaged"] == false }
    m.cmd("combat history", /.+/)
    m.cmd("injuries", /.+/)
    m.cmd("scan", /.+/)
  end

  def test_safe_room_and_consent
    start_engine(@root, config)
    a = new_player("Alice", "Aria")
    b = new_player("Bobby", "Bram")
    on_loop do
      %w[Aria Bram].each { |n| @engine.world.move_actor(@engine.world.character(n), @engine.world.room("arena:infirmary"), silent: true) }
    end
    a.cmd("attack bram", /safe|peace|not here|can't/i)
    on_loop do
      %w[Aria Bram].each { |n| @engine.world.move_actor(@engine.world.character(n), @engine.world.room("arena:yard"), silent: true) }
    end
    a.cmd("attack bram", /consent|duel|spar|not allowed|can't/i)
    refute(on_loop { @engine.combat.engaged?(@engine.world.character("Aria")) })
    a.cmd("spar bram", /spar/i)
    b.cmd("spar aria", /spar/i)
    a.cmd("attack bram", /Bram/)
    assert(on_loop { @engine.combat.engaged?(@engine.world.character("Aria")) })
  end

  # -- studio ----------------------------------------------------------------------

  def http(method, path, body = nil)
    net = Net::HTTP.new("127.0.0.1", @engine.studio.port)
    net.read_timeout = 120
    req = method == :get ? Net::HTTP::Get.new(path) : Net::HTTP::Post.new(path)
    req["Cookie"] = @cookie if @cookie
    if method == :post
      req["Content-Type"] = "application/json"
      req["X-CSRF-Token"] = @csrf.to_s
      req.body = JSON.generate(body || {})
    end
    res = net.request(req)
    data = JSON.parse(res.body) rescue res.body # rubocop:disable Style/RescueModifier
    if path == "/api/login" && res.code == "200"
      @cookie = res["set-cookie"].split(";").first
      @csrf = data["csrf"]
    end
    [res.code.to_i, data]
  end

  def ok(r)
    raise "#{r[0]}: #{r[1]}" unless r[0].between?(200, 299)

    r[1]
  end

  def studio_login(name)
    @cookie = @csrf = nil
    ok(http(:post, "/api/login", { "account" => name, "password" => "secret123" }))
  end

  def test_combat_studio
    start_engine(@root, config) do |e|
      e.accounts.create("Owner", "secret123", role: "owner")
      e.accounts.create("Bob", "secret123", role: "builder")
    end
    studio_login("Bob")
    d = ok(http(:get, "/api/combat/defs"))
    assert d["enabled"]
    refute d["can_edit"]
    assert(d["live"]["combat_action"].any? { |x| x["id"] == "attack" })
    assert(d["live"]["combat_scenario"].any? { |x| x["id"] == "equal_duel" })
    assert_equal 403, http(:post, "/api/record/create", { "type" => "range_band", "id" => "far", "where" => "global" })[0]
    assert_equal 403, http(:get, "/api/combat/live")[0], "live engagements are for admins"

    # Previews: in the worker process, deterministic for a seed.
    body = { "attacker" => { "stats" => { "all" => 20 } }, "defender" => { "stats" => { "all" => 20 } }, "trials" => 100, "seed" => 3 }
    pv = ok(http(:post, "/api/combat/preview/attack", body))["result"]
    assert_equal 100, pv["resolved"]
    assert_operator pv["damage"]["avg_raw"], :>, 0
    assert pv["example"]["sources"], "a traced breakdown"
    again = ok(http(:post, "/api/combat/preview/attack", body))["result"]
    assert_equal pv, again, "same seed, same preview"
    tr = ok(http(:post, "/api/combat/preview/trajectory", { "room" => "arena:lane1", "direction" => "east" }))
    assert_equal "arena:lane2", tr["steps"].first["room"]
    assert(tr["steps"].find { |s| s["room"] == "arena:lane4" }["effect"], "the gate is open")
    on_loop { @engine.world.room("arena:lane3").get_exit("east").set_flag("closed") }
    tr = ok(http(:post, "/api/combat/preview/trajectory", { "room" => "arena:lane1", "direction" => "east" }))
    gate = tr["steps"].find { |s| s["room"] == "arena:lane4" }
    assert gate.nil? || !gate["effect"], "the closed gate stops shots"
    ar = ok(http(:post, "/api/combat/preview/area", { "room" => "arena:lane2", "pattern" => "blast" }))
    assert(ar["rooms"].any? { |r| r["room"] == "arena:lane2" })
    assert_equal 404, http(:post, "/api/combat/preview/area", { "room" => "arena:nowhere", "pattern" => "blast" })[0]

    # Simulations: direct batches and jobs; the game loop keeps running.
    rep = ok(http(:post, "/api/combat/simulate", { "scenario" => "equal_duel", "battles" => 50 }))["result"]
    assert_equal 50, rep["battles"]
    assert_equal 2, rep["sides"].size
    t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    job = ok(http(:post, "/api/combat/simulate", { "scenario" => "equal_duel", "battles" => 520 }))["job"]
    assert job
    on_loop { :still_answering }
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0, :<, 5
    res = nil
    200.times do
      res = ok(http(:get, "/api/combat/job?id=#{job}"))
      break unless res["state"] == "running"

      sleep 0.2
    end
    assert_equal "done", res["state"], res["error"].to_s
    assert_equal 520, res["result"]["battles"]
    rp = ok(http(:post, "/api/combat/replay", { "scenario" => "equal_duel", "seed" => 1, "index" => 2 }))["result"]
    assert_equal rp, ok(http(:post, "/api/combat/replay", { "scenario" => "equal_duel", "seed" => 1, "index" => 2 }))["result"]
    assert_equal 422, http(:post, "/api/combat/simulate", { "scenario" => "no_such" })[0]

    # Definitions through the geography draft; previews can use the draft.
    studio_login("Owner")
    ok(http(:post, "/api/record/create", { "type" => "combat_action", "id" => "haymaker", "where" => "global",
                                           "data" => { "name" => "Haymaker", "category" => "melee_attack", "mult" => 3 } }))
    d = ok(http(:get, "/api/combat/defs"))
    assert(d["draft"]["combat_action"].any? { |x| x["id"] == "haymaker" })
    assert_nil on_loop { @engine.combat.defs.action("haymaker") }, "live untouched until published"
    dp = ok(http(:post, "/api/combat/preview/attack", body.merge("action" => "haymaker", "draft" => true)))["result"]
    assert_equal "haymaker", dp["action"]
    assert_operator dp["damage"]["avg_raw"], :>, pv["damage"]["avg_raw"]
    assert_equal 422, http(:post, "/api/combat/preview/attack", body.merge("action" => "haymaker"))[0], "not live yet"
    assert_equal 422, http(:post, "/api/record/create", { "type" => "range_band", "id" => "bad", "where" => "global", "data" => { "meters" => -5 } })[0]
    ok(http(:post, "/api/record/create", { "type" => "combat_action", "id" => "broken", "where" => "global",
                                           "data" => { "category" => "ranged_attack", "projectile" => "no_such" } }))
    code, err = http(:post, "/api/draft/publish", { "area" => "geography" })
    assert_equal 422, code
    assert_match(/combat_action broken/, err["error"])
    ok(http(:post, "/api/record/delete", { "type" => "combat_action", "id" => "broken", "where" => "global" }))
    ok(http(:post, "/api/draft/publish", { "area" => "geography", "message" => "haymaker" }))
    assert on_loop { @engine.combat.defs.action("haymaker") }
    revs = ok(http(:get, "/api/revisions?area=geography"))["revisions"]
    ok(http(:post, "/api/revision/rollback", { "area" => "geography", "n" => revs.first["n"] - 1 }))
    assert_nil on_loop { @engine.combat.defs.action("haymaker") }

    # Live view and log export.
    a = on_loop { @engine.world.spawn("arena:sparrer", into: @engine.world.room("arena:yard")) }
    b = on_loop { @engine.world.spawn("arena:dummy", into: @engine.world.room("arena:yard")) }
    on_loop { @engine.combat.engage(a, b) }
    live = ok(http(:get, "/api/combat/live"))
    assert_equal 1, live["engagements"].size
    sleep 1.5
    ok(http(:get, "/api/combat/log?engagement=#{live['engagements'][0]['id']}"))
    assert_equal 1, ok(http(:post, "/api/combat/peace", {}))["ended"]
    refute(on_loop { @engine.combat.engaged?(a) })
  end
end
