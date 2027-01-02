# frozen_string_literal: true

require "open3"
require_relative "../test_helper"
require_relative "test_studio"

# (1.1.5) The Studio's environments over real HTTP: definitions as records in
# the geography draft, places, what equipment and vehicles say of themselves,
# the preview, older areas; and the tab itself in a real browser.
class TestEnvironsStudio < Minitest::Test
  include IntegrationHelpers

  Client = TestStudio::Client
  PACKS = %w[example worldkit rpg resources equipment combat vehicles environments aquatic space].freeze
  SCRIPT = File.join(YamiMUD::ROOT, "test", "webclient", "studio_environs.js")
  NODE = ENV["NODE"] || %w[node nodejs].find { |n| system("command -v #{n} > /dev/null 2>&1") }

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    start_engine(@root, { "game" => { "content_packs" => PACKS, "start_room" => "sanctum:hall" }, "studio" => { "enabled" => true, "port" => 0 } }) do |e|
      e.accounts.create("Owner", "secret123", role: "owner")
      e.accounts.create("Bob", "secret123", role: "builder")
    end
    @port = @engine.studio.port
    @o = client("Owner")
  end

  def client(name) = Client.new(@port).tap { |c| c.ok!(c.login(name, "secret123")) }
  def get(path, **o) = @o.ok!(@o.get("/api/environs/#{path}", o.transform_keys(&:to_s)))
  def post(path, **o) = @o.ok!(@o.post("/api/environs/#{path}", o.transform_keys(&:to_s)))

  def on_loop
    q = Queue.new
    @engine.completions.push(-> { q << (begin; yield; rescue StandardError => e; e; end) })
    r = q.pop
    raise r if r.is_a?(StandardError)

    r
  end

  def test_definitions_are_records_in_the_geography_draft
    d = get("defs")
    assert d["active"]
    assert_equal YamiMUD::Environs::RECORD_TYPES.keys.sort, d["record_types"].keys.sort
    assert(d["live"]["hull_profile"].any? { |h| h["id"] == "submarine" && h["origin"] == "pack:aquatic" })
    @o.ok!(@o.post("/api/record/create", { "type" => "atmosphere", "id" => "marsh_gas", "where" => "global", "data" => { "name" => "Marsh gas", "env" => { "oxygen" => 70, "toxicity" => 15 } } }))
    d = get("defs")
    assert(d["draft"]["atmosphere"].any? { |a| a["id"] == "marsh_gas" })
    refute(d["live"]["atmosphere"].any? { |a| a["id"] == "marsh_gas" }, "nothing is live before it is published")
    r = @o.post("/api/record/create", { "type" => "atmosphere", "id" => "bad", "where" => "global", "data" => { "composition" => { "neon" => 140 } } })
    assert_equal 422, r[0].to_i, r.inspect unless r[0].to_i == 400
    p = post("preview", room: "saltmere:gate", values: { atmosphere: "marsh_gas" }, draft: true)
    assert_equal ["thin", ["Poison"]], [p["breathing"], p["exposures"].map { |x| x["name"] } - ["Thin air"]]
    @o.ok!(@o.post("/api/draft/publish", { "area" => "geography" }))
    on_loop { assert_equal 70, @engine.environs.defs.atmosphere("marsh_gas")["env"]["oxygen"] }
  end

  def test_places_say_where_their_values_come_from
    r = get("places", area: "starport")
    crater = r["rooms"].find { |x| x["id"] == "starport:crater" }["values"]
    assert_equal [[0.16, "room"], [0, "room"], ["none", "room"]], crater.values_at("gravity", "pressure", "atmosphere")
    orbit = r["rooms"].find { |x| x["id"] == "starport:low_orbit" }["values"]
    assert_equal [0, "kind"], orbit["gravity"]
    @o.ok!(@o.post("/api/room/set", { "id" => "starport:crater", "field" => "atmosphere", "value" => "toxic" }))
    @o.ok!(@o.post("/api/room/set", { "id" => "starport:crater", "field" => "wind", "value" => "north 20" }))
    crater = get("places", area: "starport")["rooms"].find { |x| x["id"] == "starport:crater" }["values"]
    assert_equal [["toxic", "room"], [40, "atmosphere"], ["north 20", "room"]], crater.values_at("atmosphere", "toxicity", "wind"), "the draft's"
    on_loop { assert_equal 0, @engine.environs.at(@engine.world.room("starport:crater"))["toxicity"] }
    @o.ok!(@o.post("/api/draft/undo", { "area" => "starport" }))
    refute get("places", area: "starport")["rooms"].find { |x| x["id"] == "starport:crater" }["values"].key?("wind")
  end

  def test_equipment_and_vessels
    rows = get("protos", kind: "vehicle")["protos"]
    assert_includes rows.map { |x| x["id"] }, "saltmere:submarine"
    e = post("proto", id: "saltmere:fins", environment: { swim: 2, grants: %w[dive], protects: {} })["environment"]
    assert_equal({ "swim" => 2, "grants" => ["dive"] }, e)
    bad = @o.post("/api/environs/proto", { "id" => "saltmere:fins", "environment" => { "flipper" => 1 } })
    assert_match(/unknown fields flipper/, bad.to_s)
    post("proto", id: "saltmere:rowboat", environment: { hull: "nothing" })
    v = @o.ok!(@o.get("/api/area/validate", { "area" => "saltmere" })) rescue nil
    assert_match(/unknown hull_profile nothing/, v.to_s) if v
    2.times { @o.ok!(@o.post("/api/draft/undo", { "area" => "saltmere" })) }
    refute(get("protos")["protos"].find { |x| x["id"] == "saltmere:fins" }["environment"].key?("grants"))
    bob = client("Bob")
    assert_equal 403, bob.post("/api/environs/proto", { "id" => "saltmere:fins", "environment" => { "swim" => 9 } })[0].to_i
  end

  def test_the_preview_works_it_out_and_changes_nothing
    before = on_loop { @engine.world.entity_count }
    bare = post("preview", room: "starport:crater")
    assert_equal ["none", true], [bare["breathing"], bare["can_go"]]
    assert_includes bare["exposures"].map { |x| x["id"] }, "vacuum"
    v = bare["exposures"].find { |x| x["id"] == "vacuum" }
    assert_equal 2, v["harm_after"]
    s = bare["exposures"].find { |x| x["id"] == "suffocation" }
    assert_equal [25, 25], [s["holds"], s["harm_after"]], "a full breath first"
    suited = post("preview", room: "starport:crater", items: %w[starport:space_suit])
    assert_equal ["supply", 2400, ["radiation"]], [suited["breathing"], suited["air"], suited["exposures"].map { |x| x["id"] }]
    deep = post("preview", room: "saltmere:wreck_hold")
    assert_equal false, deep["can_go"]
    assert_match(/34 m deep/, deep["refusal"])
    assert post("preview", room: "saltmere:wreck_hold", skills: { diving: 600 })["can_go"]
    assert post("preview", room: "saltmere:wreck_hold", flags: %w[gills])["breathing"] == "natural"
    refute post("preview", room: "saltmere:reef", values: { water_depth: 400 })["can_go"]
    assert_equal(before, on_loop { @engine.world.entity_count })
    assert_equal(1.9, on_loop { @engine.environs.at(@engine.world.room("saltmere:reef"))["pressure"] }, "what was worked out is not remembered for the place")
    assert_match(/not something|unknown/, @o.post("/api/environs/preview", { "room" => "saltmere:reef", "values" => { "luck" => 3 } }).to_s)
  end

  def test_older_areas_and_who_may_switch_them
    assert_equal 200, client("Owner").post("/api/environs/switch", { "area" => "saltmere", "on" => false })[0].to_i
    on_loop { assert_equal "ground", @engine.environs.at(@engine.world.room("saltmere:reef")).medium }
    assert get("areas")["areas"].find { |a| a["key"] == "saltmere" }["ordinary"]
    post("switch", area: "saltmere", on: true)
    on_loop { assert_equal "underwater", @engine.environs.at(@engine.world.room("saltmere:reef")).medium }
    bob = client("Bob")
    assert_equal 403, bob.post("/api/environs/switch", { "area" => "saltmere", "on" => false })[0].to_i
    assert_equal 403, bob.get("/api/environs/live")[0].to_i
    assert_equal 403, bob.get("/api/environs/places", { "area" => "saltmere" })[0].to_i, "an area that is not his"
  end

  def test_the_tab_in_a_browser
    env = { "NODE_PATH" => [ENV["NODE_PATH"], "/opt/npm-tools/node_modules"].compact.join(":") }
    skip "Node.js with Playwright is not installed" unless NODE && Open3.capture2(env, NODE, SCRIPT, "available").first == "yes"

    out, err, st = Open3.capture3(env, NODE, SCRIPT, "run", "http://127.0.0.1:#{@port}/")
    skip "Playwright has no browser installed" if err.include?("Executable doesn't exist")
    assert st.success?, err
    r = JSON.parse(out)
    assert_empty r["errors"]
    assert_match(/hulls \(\d+\).*life support systems/m, r["definitions"])
    assert_match(/The Grey Crater.*-40/m, r["places"])
    assert_equal "0.38", r["changed"]
    assert_match(/swim: 1\.8/, r["protos"])
    assert_match(/They cannot breathe there.*Vacuum/m, r["bare"])
    assert_match(/They breathe from what they carry, for 40 min.*Radiation/m, r["suited"])
    assert_match(/Older areas.*Vessels.*Narwhal/m, r["live"])
    assert_equal "Moon dust", r["record"]
  end
end
