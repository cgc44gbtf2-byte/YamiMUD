# frozen_string_literal: true

require_relative "support"
require "net/http"
require "open3"

# The Studio's Territory tab and the room inspector's territories panel:
# the endpoints (who may read, who may change, what is audited) and the
# real front end (studio.js in the harness).
class TestTerritoryStudio < Minitest::Test
  include IntegrationHelpers

  NODE = ENV["NODE"] || %w[node nodejs].find { |n| system("command -v #{n} > /dev/null 2>&1") }

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def config
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[example worldkit rpg resources equipment economy territory], "start_room" => "sanctum:hall",
                                             "strict_content" => true },
                                 "studio" => { "enabled" => true, "port" => 0 } }, {})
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

  def login(name)
    @cookie = @csrf = nil
    ok(http(:post, "/api/login", { "account" => name, "password" => "secret123" }))
  end

  def front(steps)
    skip "Node.js is not installed" unless NODE
    env = { "STUDIO_BASE" => "http://127.0.0.1:#{@engine.studio.port}", "STUDIO_COOKIE" => @cookie.to_s, "STUDIO_CSRF" => @csrf.to_s }
    out, err, st = Open3.capture3(env, NODE, File.join(YamiMUD::ROOT, "test/studio_harness.js"), JSON.generate(steps),
                                  File.join(YamiMUD::ROOT, "public/studio/studio.js"))
    raise "harness failed: #{err}" unless st.success?

    r = JSON.parse(out)
    assert_empty r["errors"], "front-end errors"
    r
  end

  def step(r, name) = r["steps"].find { |x| x["name"] == name }

  def boot
    start_engine(@root, config) do |e|
      e.accounts.create("Ada", "secret123", role: "admin")
      e.accounts.create("Bea", "secret123", role: "builder")
    end
  end

  def test_the_endpoints_read_for_builders_and_change_for_admins
    boot
    login("Bea")
    d = ok(http(:get, "/api/territory/defs"))
    assert d["enabled"]
    assert_equal false, d["can_edit"]
    assert_includes d["live"]["territory"].map { |x| x["id"] }, "highwater"
    l = ok(http(:get, "/api/territory/list"))
    assert_operator l["total"], :>=, 5
    s = ok(http(:get, "/api/territory/show?id=highwater"))
    assert_equal "faction:wardens", s["controller"]
    assert_equal %w[marches:gate marches:keep marches:market], s["room_ids"].sort
    assert_nil s["audit"], "the audit is for admins"
    r = ok(http(:get, "/api/territory/room?id=marches:keep"))
    assert_equal %w[the_marches highwater wardens_keep], r["territories"].map { |x| x["id"] }
    assert_empty ok(http(:get, "/api/territory/validate"))["problems"]
    assert_equal 403, http(:post, "/api/territory/admin", { "id" => "wildwood", "action" => "assign", "controller" => "c:c-bea" })[0]
    assert_equal 403, http(:get, "/api/territory/audit")[0]

    login("Ada")
    out = ok(http(:post, "/api/territory/admin", { "id" => "wildwood", "action" => "assign", "controller" => "org:ferrymen", "why" => "granted" }))
    assert_equal "org:ferrymen", out["territory"]["controller"]
    ok(http(:post, "/api/territory/admin", { "id" => "wildwood", "action" => "policy", "topic" => "entry", "rule" => "members" }))
    ok(http(:post, "/api/territory/admin", { "id" => "wildwood", "action" => "stat", "stat" => "security", "value" => 75 }))
    out = ok(http(:post, "/api/territory/admin", { "id" => "wildwood", "action" => "add_room", "room" => "marches:crossroads" }))
    assert_includes out["territory"]["room_ids"], "marches:crossroads"
    code, err = http(:post, "/api/territory/admin", { "id" => "wildwood", "action" => "add_room", "room" => "marches:shrine" })
    assert_equal 422, code, "boundary rules hold for staff too: #{err}"
    ok(http(:post, "/api/territory/admin", { "id" => "wildwood", "action" => "remove_room", "room" => "marches:crossroads" }))
    code, = http(:post, "/api/territory/admin", { "id" => "wildwood", "action" => "policy", "topic" => "entry", "rule" => "{\"default\": \"maybe\"}" })
    assert_equal 422, code
    a = ok(http(:get, "/api/territory/audit?id=wildwood"))["log"]
    assert_equal %w[contracted expanded stat policy claimed], a.first(5).map { |e| e["event"] }
    assert(a.first(5).all? { |e| e["by"].to_s == "Studio:Ada" }, "every change says who made it")
    h = on_loop { @engine.territories.holding("wildwood") }
    assert_equal 75.0, h.stat("security")
    assert_equal "members", h.st["policies"]["entry"]
  end

  def test_territory_tab_and_room_panel_in_the_real_front_end
    boot
    login("Ada")
    r = front([
                { "name" => "list", "wait" => 1500, "code" => "S.trView = 'territories'; S.trPick = 'highwater'; await viewTerritory();" },
                { "name" => "defs", "wait" => 800, "code" => "S.trView = 'definitions'; await viewTerritory();" },
                { "name" => "valid", "wait" => 800, "code" => "S.trView = 'validation'; await viewTerritory();" },
                { "name" => "audit", "wait" => 800, "code" => "S.trView = 'audit'; await viewTerritory();" },
                { "name" => "room", "wait" => 1500, "code" => "S.area = 'marches'; await selectRoom('marches:keep');" }
              ])
    l = step(r, "list")["view"]
    assert_includes l, "Highwater"
    assert_includes l, "The Wildwood"
    assert_includes l, "marches:market", "the boundary of the territory opened"
    assert_includes l, "Administration"
    d = step(r, "defs")["view"]
    assert_includes d, "Settlement"
    assert_includes d, "Valid state changes"
    assert_includes step(r, "valid")["view"], "Every territory is sound"
    room = step(r, "room")
    inspector = room["inspector"] || room.to_s
    assert_includes inspector, "Territories"
    assert_includes inspector, "The Wardens' Keep"
  end
end
