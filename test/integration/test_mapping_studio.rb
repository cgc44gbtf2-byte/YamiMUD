# frozen_string_literal: true

require_relative "../test_helper"
require_relative "test_studio"

# (1.1.4) The Studio's map tools over real HTTP: who may use them, that they
# change the draft only, that each is one step of undo, and what the map says.
class TestMappingStudio < Minitest::Test
  include IntegrationHelpers

  Client = TestStudio::Client

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    cfg = { "game" => { "content_packs" => %w[example worldkit], "start_room" => "sanctum:hall" }, "studio" => { "enabled" => true, "port" => 0 } }
    start_engine(@root, cfg) do |e|
      e.accounts.create("Owner", "secret123", role: "owner")
      e.accounts.create("Bob", "secret123", role: "builder")
    end
    @port = @engine.studio.port
    @o = client("Owner")
    @o.ok!(@o.post("/api/area/create", { "key" => "vale", "name" => "Vale" }))
    # a - b - c in a row; d north of a without coordinates; e in the cellar
    room("a", 0, 0)
    room("b", 1, 0, from: "a", dir: "east")
    room("c", 2, 0, from: "b", dir: "east")
    room("d", nil, nil, from: "a", dir: "north")
    room("e", 0, 0, z: -1, from: "a", dir: "down")
  end

  def client(name)
    c = Client.new(@port)
    c.ok!(c.login(name, "secret123"))
    c
  end

  def on_loop
    q = Queue.new
    @engine.completions.push(-> { q << (begin; yield; rescue StandardError => e; e; end) })
    r = q.pop
    raise r if r.is_a?(StandardError)

    r
  end

  def room(key, x, y, z: 0, from: nil, dir: nil)
    @o.ok!(@o.post("/api/room/create", { "area" => "vale", "key" => key, "name" => key.upcase, "x" => x, "y" => y, "z" => z, "from" => from && "vale:#{from}", "dir" => dir }.compact))
  end

  def map(z = 0, **o) = @o.ok!(@o.get("/api/map", { "area" => "vale", "z" => z }.merge(o.transform_keys(&:to_s))))["rooms"].to_h { |r| [r["id"].split(":").last, r] }
  def at(z = 0) = map(z).transform_values { |r| [r["x"], r["y"]] }
  def post(path, **o) = @o.ok!(@o.post(path, { "area" => "vale" }.merge(o.transform_keys(&:to_s))))
  def undo = @o.ok!(@o.post("/api/draft/undo", { "area" => "vale" }))

  def test_info_says_what_there_is
    i = @o.ok!(@o.get("/api/map/info", "area" => "vale"))
    assert_equal 1, i["spaces"].size
    assert_equal [[-1, 1], [0, 4]], i["spaces"][0]["floors"].map { |f| [f["z"], f["rooms"]] }
    assert_equal 1, i["auto"], "d has no coordinates"
    assert(i["layers"].any? { |l| l["id"] == "underwater" })
    assert(i["kinds"].any? { |k| k["id"] == "bank" && k["color"] })
    assert_empty i["clashes"]
    assert_equal({ "a" => [0, 0], "b" => [1, 0], "c" => [2, 0], "d" => [0, 1] }, at)
  end

  def test_moving_several_at_once
    r = post("/api/map/move", ids: %w[vale:b vale:c], dx: 0, dy: 1, dz: 0, check: true)
    assert_equal [0, []], [r["moved"], r["clashes"]]
    assert_equal [1, 0], at["b"], "only asked"
    r = post("/api/map/move", ids: %w[vale:b], dx: -1, check: true)
    assert_equal [%w[vale:b vale:a]], r["clashes"]
    post("/api/map/move", ids: %w[vale:b vale:c], dy: 1)
    assert_equal [[1, 1], [2, 1]], at.values_at("b", "c")
    assert_equal %w[vale:a vale:c], map["b"]["exits"].map { |e| e["to"] }.sort, "exits stay as they are"
    undo
    assert_equal [[1, 0], [2, 0]], at.values_at("b", "c"), "one step back"
    post("/api/map/move", all: true, dx: 10, dy: -10, dz: 2)
    assert_equal({ "a" => [10, -10], "b" => [11, -10], "c" => [12, -10], "d" => [10, -9] }, at(2))
    assert_equal({ "e" => [10, -10] }, at(1))
    assert_equal 400, @o.post("/api/map/move", { "area" => "vale", "ids" => %w[vale:a], "dx" => 0 })[0]
    assert_equal 400, @o.post("/api/map/move", { "area" => "vale", "dx" => 1 })[0]
    assert_equal 404, @o.post("/api/map/move", { "area" => "vale", "ids" => %w[vale:nope], "dx" => 1 })[0]
  end

  # (1.1.7) Rooms without coordinates were laid out again around the one that
  # had been moved: the map looked as before, and the room as if it came back.
  def test_the_others_stay_where_the_map_shows_them
    here = { "area" => "sanctum" } # (the example's first area has no coordinates at all)
    shown = -> { @o.ok!(@o.get("/api/map", here.merge("z" => 0, "x0" => -50, "x1" => 50, "y0" => -50, "y1" => 50)))["rooms"].to_h { |r| [r["id"].split(":").last, [r["x"], r["y"]]] } }
    move = ->(**o) { @o.ok!(@o.post("/api/map/move", here.merge(o.transform_keys(&:to_s)))) }
    assert_equal shown.call.size, @o.ok!(@o.get("/api/map/info", here))["auto"]
    before = shown.call
    assert_operator before.size, :>=, 3
    (one, from), (other, there) = before.first(2)
    by = { dx: there[0] - from[0], dy: there[1] - from[1] }
    assert_equal [["sanctum:#{one}", "sanctum:#{other}"]], move.call(ids: ["sanctum:#{one}"], check: true, **by)["clashes"], "a place that is only shown is taken too"
    r = move.call(ids: ["sanctum:#{one}"], dx: 3, dy: 2)
    assert_equal [1, before.size - 1], r.values_at("moved", "settled")
    assert_equal before.merge(one => [from[0] + 3, from[1] + 2]), shown.call, "one is somewhere else, all others where they were"
    @o.ok!(@o.post("/api/draft/undo", here))
    assert_equal before, shown.call, "one step back, for all of them"
    assert_equal 0, move.call(all: true, dx: 1)["settled"]
  end

  def test_settling_and_clashes
    assert_equal 1, post("/api/map/settle")["settled"]
    assert_equal 0, @o.ok!(@o.get("/api/map/info", "area" => "vale"))["auto"]
    assert_equal 0, post("/api/map/settle")["settled"]
    post("/api/map/move", ids: %w[vale:c], dx: -1)
    i = @o.ok!(@o.get("/api/map/info", "area" => "vale"))
    assert_equal [%w[vale:b vale:c]], i["clashes"].map(&:sort)
    assert_equal 4, at.values.uniq.size, "both are on the map all the same"
    assert(map.values.any? { |r| r["moved"] })
    f = @o.ok!(@o.get("/api/map/check", "area" => "vale"))["findings"]
    hit = f.find { |x| x["message"].include?("same coordinates") }
    assert_equal ["warning", %w[vale:b vale:c]], [hit["severity"], hit["rooms"].sort]
  end

  def test_copying_a_floor
    r = post("/api/map/floor", z: 0, to: 1, link: true)
    assert_equal 4, r["created"].size
    up = map(1)
    assert_equal [[0, 0], [1, 0], [2, 0], [0, 1]], up.values_at("a_f1", "b_f1", "c_f1", "d_f1").map { |x| [x["x"], x["y"]] }
    ways = ->(m, k) { m[k]["exits"].to_h { |e| [e["dir"], e["to"].split(":").last] } }
    assert_equal({ "east" => "b_f1", "north" => "d_f1", "down" => "a" }, ways.(up, "a_f1").slice("east", "north", "down"))
    assert_equal "a_f1", ways.(map, "a")["up"]
    assert_equal 422, @o.post("/api/map/floor", { "area" => "vale", "z" => 0, "to" => 1 })[0], "taken"
    assert_equal 422, @o.post("/api/map/floor", { "area" => "vale", "z" => 0, "to" => 0 })[0]
    assert_equal 404, @o.post("/api/map/floor", { "area" => "vale", "z" => 7, "to" => 8 })[0]
    undo
    assert_empty map(1)
    refute_includes ways.(map, "a").keys, "up"
  end

  def test_painting_spaces_and_markers
    r = post("/api/bulk", ids: %w[vale:a vale:b], field: "map_layer", value: "underwater")
    assert_equal 2, r["changed"]
    assert_equal %w[underwater underwater surface], map.values_at("a", "b", "c").map { |x| x["layer"] }
    post("/api/bulk", ids: %w[vale:c vale:d], field: "map_space", value: "undercity")
    i = @o.ok!(@o.get("/api/map/info", "area" => "vale"))
    assert_equal ["area:vale", "undercity"], i["spaces"].map { |s| s["id"] }.sort
    assert_equal %w[c d], map(space: "undercity").keys.sort
    @o.ok!(@o.post("/api/record/create", { "where" => "vale", "type" => "map_marker", "id" => "oak", "data" => { "name" => "The Oak", "kind" => "landmark", "room" => "vale:a" } }))
    i = @o.ok!(@o.get("/api/map/info", "area" => "vale"))
    assert_equal ["The Oak", "landmark", "vale:a"], i["markers"][0].values_at("name", "kind", "room")
    assert_equal 422, @o.post("/api/record/create", { "where" => "vale", "type" => "map_marker", "id" => "bad", "data" => { "room" => "vale:a", "shown" => "nobody" } })[0]
    @o.ok!(@o.post("/api/record/delete", { "where" => "vale", "type" => "map_marker", "id" => "oak" }))
    assert_empty @o.ok!(@o.get("/api/map/info", "area" => "vale"))["markers"]
  end

  def test_players_see_nothing_until_it_is_published
    refute on_loop { @engine.world.areas.key?("vale") }
    @o.ok!(@o.post("/api/draft/publish", { "area" => "vale" }))
    post("/api/map/move", all: true, dx: 5)
    post("/api/bulk", ids: %w[vale:a], field: "map_layer", value: "underwater")
    @o.ok!(@o.post("/api/record/create", { "where" => "vale", "type" => "map_marker", "id" => "oak", "data" => { "name" => "The Oak", "room" => "vale:a" } }))
    live = on_loop { r = @engine.world.room("vale:a"); [r.coords, @engine.mapping.layer_id(r), @engine.mapping.area_markers(r.area).size] }
    assert_equal [[0, 0, 0], "surface", 0], live
    @o.ok!(@o.post("/api/draft/publish", { "area" => "vale" }))
    live = on_loop { r = @engine.world.room("vale:a"); [r.coords, @engine.mapping.layer_id(r), @engine.mapping.area_markers(r.area).values.flatten.map(&:name)] }
    assert_equal [[5, 0, 0], "underwater", ["The Oak"]], live
  end

  def test_links_between_areas
    @o.ok!(@o.post("/api/exit/create", { "room" => "vale:c", "dir" => "east", "to" => "sanctum:hall", "back" => false }))
    l = @o.ok!(@o.get("/api/map/links", "area" => "vale"))
    assert_equal [["vale:c", "east", "sanctum:hall", false]], l["out"].map { |x| x.values_at("from", "dir", "to", "back") }
    @o.ok!(@o.post("/api/draft/publish", { "area" => "vale" }))
    l = @o.ok!(@o.get("/api/map/links", "area" => "sanctum"))
    assert_equal [["vale:c", "east", "sanctum:hall"]], l["in"].map { |x| x.values_at("from", "dir", "to") }
  end

  def test_who_may
    b = client("Bob")
    %w[info links check].each { |p| assert_equal 403, b.get("/api/map/#{p}", "area" => "vale")[0], p }
    assert_equal 403, b.post("/api/map/move", { "area" => "vale", "all" => true, "dx" => 1 })[0]
    assert_equal 403, b.post("/api/map/settle", { "area" => "vale" })[0]
    assert_equal 403, b.post("/api/map/floor", { "area" => "vale", "z" => 0, "to" => 1 })[0]
    anon = Client.new(@port)
    assert_equal 401, anon.get("/api/map/info", "area" => "vale")[0]
    assert_equal 403, @o.post("/api/map/move", { "area" => "vale", "all" => true, "dx" => 1 }, csrf: false)[0]
    assert_equal [0, 0], at["a"]
  end
end
