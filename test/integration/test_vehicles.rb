# frozen_string_literal: true

require_relative "support"
require "net/http"

# Vehicles and Mounts through the real server: commands over telnet, the
# change-driven Char.Vehicle GMCP package (only to those aboard), and the
# Studio tab (definitions in the geography draft, previews, live view).
class TestVehiclesIntegration < Minitest::Test
  include IntegrationHelpers

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def config(extra = {})
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[example worldkit rpg resources equipment combat vehicles],
                                             "start_room" => "sanctum:hall", "strict_content" => true },
                                 "studio" => { "enabled" => true, "port" => 0 } }, extra)
  end

  def on_loop
    q = Queue.new
    @engine.completions.push(-> { q << (begin; yield; rescue StandardError => e; e; end) })
    r = q.pop
    raise r if r.is_a?(StandardError)

    r
  end

  def http(method, path, body = nil)
    net = Net::HTTP.new("127.0.0.1", @engine.studio.port)
    net.read_timeout = 60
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

  def test_driving_and_gmcp_only_aboard
    start_engine(@root, config)
    m = client(mudlet: true)
    m.expect("Account name:")
    m.cmd("Mia", "(y/n)")
    m.cmd("y", "Choose a password:")
    m.cmd("secret123", "Repeat")
    m.cmd("secret123", "Choice:")
    m.cmd("new", "Character name:")
    m.cmd("Mira", "> ")
    on_loop do
      w = @engine.world
      c = w.character("Mira")
      w.move_actor(c, w.room("motorpool:yard"), silent: true)
      bike = w.spawn("motorpool:motorcycle", into: w.room("motorpool:yard"))
      @engine.vehicles.prepare(bike)
      @engine.vehicles.set_owner(bike, c)
    end
    count = -> { m.gmcp.count { |p, _| p == "Char.Vehicle" } }
    sleep 0.6
    assert_equal 0, count.(), "not aboard: nothing is sent"
    m.cmd("look", /red motorcycle is here/)
    m.cmd("pilot motorcycle", /get on a red motorcycle/)
    m.cmd("start", /powers up/)
    m.wait_for { m.gmcp.reverse.find { |p, d| p == "Char.Vehicle" && d["state"] == "running" } }
    v = m.gmcp.reverse.find { |p, _| p == "Char.Vehicle" }[1]
    assert v["controlling"]
    assert_equal "a red motorcycle", v["name"]
    n = count.()
    sleep 0.6
    assert_equal n, count.(), "nothing changes: nothing is sent"
    m.cmd("north", /drives north/)
    m.wait_for { on_loop { @engine.world.character("Mira").room.id } == "motorpool:road1" }
    m.cmd("vehicle", /Fuel \d+\/100/)
    m.cmd("dismount", /climb out/)
    m.wait_for { m.gmcp.reverse.find { |p, _| p == "Char.Vehicle" }[1]["id"].nil? }
  end

  def test_vehicles_studio
    start_engine(@root, config) do |e|
      e.accounts.create("Owner", "secret123", role: "owner")
      e.accounts.create("Bob", "secret123", role: "builder")
    end
    studio_login("Bob")
    d = ok(http(:get, "/api/vehicles/defs"))
    assert d["enabled"]
    refute d["can_edit"]
    assert(d["live"]["vehicle_category"].any? { |x| x["id"] == "mech" })
    assert(d["prototypes"].any? { |x| x["id"] == "motorpool:mech_frame" })
    assert(d["components"].any? { |x| x["id"] == "motorpool:autocannon" && x["weapon"] })
    pv = ok(http(:post, "/api/vehicles/preview", { "prototype" => "motorpool:mech_frame",
                                                   "components" => { "mech_reactor" => "motorpool:fusion_core", "mech_right_arm" => "motorpool:autocannon" },
                                                   "controller" => { "reflexes" => 40 } }))
    assert_equal 100.0, pv["statistics"]["reactor_output"]["effective"]
    assert_equal 41.0, pv["engineering"]["power"]
    assert_equal %w[mech_left_arm mech_right_arm], pv["weapons"]["motorpool:autocannon"]["fits"].sort
    assert_in_delta 10.0, pv["control"]["reflexes"]["from_controller"], 0.01
    bad = ok(http(:post, "/api/vehicles/preview", { "prototype" => "motorpool:mech_frame", "components" => { "mech_head" => "motorpool:laser_turret" } }))
    refute_empty bad["problems"]
    assert_equal 403, http(:get, "/api/vehicles/live")[0], "live vehicles are for admins"
    assert_equal 0, on_loop { @engine.vehicles.count }, "previews never spawn anything"

    # Definitions through the geography draft; previews can use the draft.
    studio_login("Owner")
    ok(http(:post, "/api/record/create", { "type" => "vehicle_scale", "id" => "mech", "where" => "global", "data" => { "rank" => 6, "size" => 12 } }))
    d = ok(http(:get, "/api/vehicles/defs"))
    assert_equal 6, d["draft"]["vehicle_scale"].find { |x| x["id"] == "mech" }["rank"]
    assert_equal 4, on_loop { @engine.vehicles.defs.scale("mech")["rank"] }, "live untouched until published"
    dp = ok(http(:post, "/api/vehicles/preview", { "prototype" => "motorpool:mech_frame", "draft" => true }))
    assert_equal 6, dp["scale_rank"]
    ok(http(:post, "/api/draft/publish", { "area" => "geography", "message" => "bigger mechs" }))
    assert_equal 6, on_loop { @engine.vehicles.defs.scale("mech")["rank"] }
    revs = ok(http(:get, "/api/revisions?area=geography"))["revisions"]
    ok(http(:post, "/api/revision/rollback", { "area" => "geography", "n" => revs.first["n"] - 1 }))
    assert_equal 4, on_loop { @engine.vehicles.defs.scale("mech")["rank"] }
    id = on_loop do
      v = @engine.world.spawn("motorpool:jeep", into: @engine.world.room("motorpool:garage"))
      @engine.vehicles.prepare(v)
      v.id
    end
    # a control policy's mounted combat settings go through the Studio's
    # records (and its checks)
    ok(http(:post, "/api/record/create", { "type" => "control_policy", "id" => "lancer", "where" => "global",
                                           "data" => { "mounted_combat" => "rider", "mounted_modes" => %w[rider mount] } }))
    d = ok(http(:get, "/api/vehicles/defs"))
    assert_equal %w[rider mount], d["draft"]["control_policy"].find { |x| x["id"] == "lancer" }["mounted_modes"]
    bad = http(:post, "/api/record/create", { "type" => "control_policy", "id" => "sidesaddle", "where" => "global",
                                              "data" => { "mounted_modes" => %w[rider sideways] } })
    refute_equal 200, bad[0], "an unknown mode is refused"
    assert_match(/sideways is not a mode/, bad[1].to_s)
    rider, horse = on_loop do
      c = YamiMUD::Character.new(id: "c-lancer", name: "Lancer", account_name: "lancer")
      @engine.world.place_character(c, @engine.world.room("motorpool:paddock"))
      @engine.rpg.ensure_stats(c, nil)
      h = @engine.world.spawn("motorpool:horse", into: @engine.world.room("motorpool:paddock"))
      @engine.vehicles.prepare(h)
      @engine.vehicles.set_owner(h, c)
      lucky = Object.new
      def lucky.rand(*) = 0.0
      @engine.vehicles.rng = lucky # (a mount always lets its owner up: no chance in this test)
      @engine.vehicles.board(c, h, want: "control")
      [c.id, h.id]
    end
    live = ok(http(:get, "/api/vehicles/live"))
    assert(live["vehicles"].any? { |x| x["id"] == id })
    m = live["vehicles"].find { |x| x["id"] == horse }&.[]("mounted")
    assert m, "a ridden mount shows who fights (#{rider})"
    assert_equal "Lancer", m["rider"]
    assert_includes %w[auto rider mount], m["mode"]
    assert_includes %w[rider mount], m["fighting"]
    ok(http(:post, "/api/vehicles/restore", { "id" => id }))
  end
end
