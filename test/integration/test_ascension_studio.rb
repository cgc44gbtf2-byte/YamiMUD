# frozen_string_literal: true

require_relative "support"
require "net/http"
require "open3"

# The Studio and equipment ascension (1.0.0, docs/ASCENSION.md), end to
# end: the real public/studio/studio.js under Node (test/studio_harness.js)
# against a real Studio server. The Ascension view, its preview API,
# specializations as records, drafts, publishing, rollback, permissions
# and validation.
class TestAscensionStudio < Minitest::Test
  include IntegrationHelpers

  NODE = ENV["NODE"] || %w[node nodejs].find { |n| system("command -v #{n} > /dev/null 2>&1") }

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def config
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[example worldkit rpg resources equipment combat vehicles economy advancement
                                                                    appearance effects ascension],
                                             "start_room" => "sanctum:hall", "strict_content" => true },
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

  def boot_studio
    start_engine(@root, config) do |e|
      e.accounts.create("Owner", "secret123", role: "owner")
      e.accounts.create("Bob", "secret123", role: "builder")
      e.accounts.create("Pat", "secret123", role: "player")
    end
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

  def test_the_ascension_view_in_the_real_front_end
    boot_studio
    login("Bob")
    r = front([
                { "name" => "definitions", "code" => 'S.gearView = "definitions"; await viewEquipment();' },
                { "name" => "ascension", "wait" => 900, "code" => <<~JS }
                  S.gearView = "ascension"; S.ascProto = "armory:steel_sword"; S.ascTrack = "ascension"; S.ascFrom = "0"; S.ascTo = "3";
                  S.ascSpecs = "brutality=2";
                  await viewEquipment();
                JS
              ])
    d = step(r, "definitions")["view"]
    assert_includes d, "equipment specialization"
    assert_includes d, "ascension: 3 tiers"
    a = step(r, "ascension")["view"]
    assert_includes a, "Ascension III (permanent)"
    assert_includes a, "Ascension: Unascended → Ascension III"
    assert_includes a, "Brutality: suits it"
    assert_includes a, "Before and after"
    assert_match(/Ascension III → Unascended gives back/, a)
    assert_match(/permanent: Ascension III/, a)
    refute_includes a, "Edit", "builders read; admins edit"
    req = a && r["steps"].flat_map { |x| Array(x["requests"]) }.find { |x| x["path"] == "/api/gear/preview/ascension" }
    assert_equal({ "proto" => "armory:steel_sword", "track" => "ascension", "from" => "0", "to" => "3", "specializations" => { "brutality" => 2 } },
                 req["body"].slice("proto", "track", "from", "to", "specializations"))
  end

  def test_preview_api_drafts_permissions_and_validation
    boot_studio
    @cookie = @csrf = nil
    assert_equal 401, http(:post, "/api/gear/preview/ascension", { "proto" => "armory:steel_sword", "track" => "ascension" })[0]
    login("Bob")
    q = { "proto" => "armory:steel_sword", "track" => "ascension", "from" => 0, "to" => 3, "specializations" => { "brutality" => 1 } }
    r = ok(http(:post, "/api/gear/preview/ascension", q))
    assert r["eligible"]
    assert_equal ["Ascension I", "Ascension II", "Ascension III"], r["rows"].map { |x| x["name"] }
    assert_equal [{ "essence" => 100.0 }, { "essence" => 250.0 }, { "essence" => 600.0 }], r["rows"].map { |x| x["resources"] }
    assert_equal({ "essence" => 950.0 }, r["totals"]["resources"])
    assert_equal [false, false, true], r["rows"].map { |x| x["irreversible"] }
    assert_equal({ "attributes" => 1, "specialized" => 1 }, r["rows"].first["capacity"])
    assert_equal({ "attributes" => 6, "specialized" => 0 }, r["before"]["ascension"]["capacity"])
    assert_equal({ "attributes" => 9, "specialized" => 2 }, r["after"]["ascension"]["capacity"])
    assert_equal({ "gem" => 2 }, r["after"]["sockets"], "Ascension III's socket, for weapons")
    assert_includes r["after"]["looks"], "ascended_flames"
    assert(r["after"]["mods"].any? { |m| m["label"] == "Brutality" }, "the specialization asked for")
    assert_equal({ "essence" => 475.0 }, r["reversion"]["refund"]["resources"])
    assert_equal ["Ascension III"], r["reversion"]["irreversible"]
    rupture = r["specializations"].find { |x| x["id"] == "rupture" }
    assert rupture["suits"], "at Ascension III"
    low = ok(http(:post, "/api/gear/preview/ascension", q.merge("to" => 1)))
    refute low["specializations"].find { |x| x["id"] == "rupture" }["suits"]
    ring = ok(http(:post, "/api/gear/preview/ascension", q.merge("proto" => "armory:linen_shirt")))
    refute ring["eligible"]
    assert_equal 404, http(:post, "/api/gear/preview/ascension", q.merge("track" => "nope"))[0]
    assert_equal 422, http(:post, "/api/gear/preview/ascension", q.merge("track" => "refinement"))[0], "not an ascension track"
    count = on_loop { n = 0; @engine.world.each_entity { n += 1 }; n }
    ok(http(:post, "/api/gear/preview/ascension", q))
    assert_equal count, on_loop { n = 0; @engine.world.each_entity { n += 1 }; n }, "previews make nothing in the world"

    defs = ok(http(:get, "/api/gear/defs"))
    refute defs["can_edit"]
    assert defs["record_types"].key?("equipment_specialization")
    refused = http(:post, "/api/record/create", { "type" => "equipment_specialization", "id" => "glint", "where" => "global", "data" => {} })
    refute refused[0].between?(200, 299), "a builder can't change global definitions"

    # an admin: a new specialization and a changed tier in the geography
    # draft; the draft preview differs from live until it is published, and
    # back on rollback
    login("Owner")
    ok(http(:post, "/api/record/create", { "type" => "equipment_specialization", "id" => "glint", "where" => "global", "data" => {
              "name" => "Glint", "applies" => ["weapon"], "min_tier" => 1, "mods" => [{ "stat" => "perception", "value" => 1 }]
            } }))
    draft = ok(http(:post, "/api/gear/preview/ascension", q.merge("draft" => true)))
    live = ok(http(:post, "/api/gear/preview/ascension", q))
    assert(draft["specializations"].any? { |x| x["id"] == "glint" })
    refute(live["specializations"].any? { |x| x["id"] == "glint" })
    ok(http(:post, "/api/draft/publish", { "area" => "geography", "message" => "glint" }))
    assert(ok(http(:post, "/api/gear/preview/ascension", q))["specializations"].any? { |x| x["id"] == "glint" }, "published")
    assert on_loop { @engine.gear.defs.specialization("glint") }
    revs = ok(http(:get, "/api/revisions?area=geography"))["revisions"]
    ok(http(:post, "/api/revision/rollback", { "area" => "geography", "n" => revs.first["n"] - 1 }))
    refute(ok(http(:post, "/api/gear/preview/ascension", q))["specializations"].any? { |x| x["id"] == "glint" }, "rolled back")
    # validation: a draft record that can't work is reported with why, and
    # left out of what the draft builds
    ok(http(:post, "/api/record/create", { "type" => "equipment_specialization", "id" => "goo", "where" => "global",
                                           "data" => { "tracks" => ["refinement"] } }))
    probs = ok(http(:get, "/api/gear/defs"))["draft"]["new_problems"].join("\n")
    assert_match(/equipment_specialization goo: tracks: refinement is not an ascension track/, probs)
    refute(ok(http(:post, "/api/gear/preview/ascension", q.merge("draft" => true)))["specializations"].any? { |x| x["id"] == "goo" })
  end
end
