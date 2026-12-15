# frozen_string_literal: true

require_relative "support"
require "net/http"
require "open3"

# The Studio's Property tab and the room inspector's property panel: the
# endpoints (who may read, who may change, what is audited) and the real
# front end (studio.js in the harness).
class TestPropertyStudio < Minitest::Test
  include IntegrationHelpers

  NODE = ENV["NODE"] || %w[node nodejs].find { |n| system("command -v #{n} > /dev/null 2>&1") }

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def config
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[example worldkit rpg resources equipment economy territory property], "start_room" => "sanctum:hall",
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
    d = ok(http(:get, "/api/property/defs"))
    assert d["enabled"]
    assert_equal false, d["can_edit"]
    assert_includes d["live"]["property"].map { |x| x["id"] }, "rose_cottage"
    l = ok(http(:get, "/api/property/list"))
    assert_equal 5, l["properties"].size
    s = ok(http(:get, "/api/property/show?id=rose_cottage"))
    assert_equal %w[estates:cottage estates:cottage_loft], s["rooms"]
    assert_equal "available", s["state"]
    r = ok(http(:get, "/api/property/room?id=estates:cottage"))
    assert_equal "rose_cottage", r["property"]["id"]
    assert r["entrance"]
    assert_empty ok(http(:get, "/api/property/validate"))["problems"]
    assert_equal 403, http(:post, "/api/property/admin", { "id" => "rose_cottage", "action" => "assign", "owner" => "c:c-bea" })[0]
    assert_equal 403, http(:get, "/api/property/audit")[0]

    login("Ada")
    out = ok(http(:post, "/api/property/admin", { "id" => "rose_cottage", "action" => "assign", "owner" => "c:c-ada", "why" => "granted" }))
    assert_equal "owned", out["property"]["state"]
    ok(http(:post, "/api/property/admin", { "id" => "rose_cottage", "action" => "perms", "role" => "guest", "perms" => %w[enter storage] }))
    code, = http(:post, "/api/property/admin", { "id" => "rose_cottage", "action" => "perms", "role" => "guest", "perms" => %w[fly] })
    assert_equal 422, code
    code, = http(:post, "/api/property/admin", { "id" => "rose_cottage", "action" => "add_room", "room" => "estates:shop" })
    assert_equal 422, code, "a room belongs to one property"
    ok(http(:post, "/api/property/admin", { "id" => "rose_cottage", "action" => "list", "price" => 900 }))
    assert_equal 900, ok(http(:get, "/api/property/show?id=rose_cottage"))["listing"]["price"]
    a = ok(http(:get, "/api/property/audit?id=rose_cottage"))["log"]
    assert_equal %w[listed permissions granted], a.first(3).map { |e| e["event"] }
    assert(a.first(3).all? { |e| e["by"].to_s == "Studio:Ada" }, "every change says who made it")
    assert_equal({ "c:c-ada" => 100.0 }, on_loop { @engine.properties.property("rose_cottage").owners })
  end

  def test_property_tab_and_room_panel_in_the_real_front_end
    boot
    login("Ada")
    r = front([
                { "name" => "list", "wait" => 1500, "code" => "S.prView = 'properties'; S.prPick = 'rose_cottage'; await viewProperty();" },
                { "name" => "defs", "wait" => 800, "code" => "S.prView = 'definitions'; await viewProperty();" },
                { "name" => "valid", "wait" => 800, "code" => "S.prView = 'validation'; await viewProperty();" },
                { "name" => "audit", "wait" => 800, "code" => "S.prView = 'audit'; await viewProperty();" },
                { "name" => "room", "wait" => 1500, "code" => "S.area = 'estates'; await selectRoom('estates:cottage');" }
              ])
    l = step(r, "list")["view"]
    assert_includes l, "Rose Cottage"
    assert_includes l, "The Corner Shop"
    assert_includes l, "estates:cottage_loft", "the property opened"
    assert_includes l, "Administration"
    d = step(r, "defs")["view"]
    assert_includes d, "Default permissions by role"
    assert_includes step(r, "valid")["view"], "Every property is sound"
    room = step(r, "room")
    inspector = room["inspector"] || room.to_s
    assert_includes inspector, "Property"
    assert_includes inspector, "Rose Cottage"
  end
end
