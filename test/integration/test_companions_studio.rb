# frozen_string_literal: true

require_relative "support"
require "net/http"
require "open3"

# The Studio's Companions tab (0.26.0), end to end: the real
# public/studio/studio.js under Node against a real Studio server. The
# designer, the template preview (statistics by level, the experience
# curve, the evolution tree, abilities, bond, care, costs, recovery,
# equipment slots, appearance), draft records, the live list, permissions
# and validation.
class TestCompanionsStudio < Minitest::Test
  include IntegrationHelpers

  NODE = ENV["NODE"] || %w[node nodejs].find { |n| system("command -v #{n} > /dev/null 2>&1") }

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def config
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[example worldkit rpg resources equipment combat appearance vehicles economy companions],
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

  def test_companions_tab_in_the_real_front_end
    boot_studio
    login("Bob")
    r = front([
                { "name" => "designer", "wait" => 800, "code" => "S.compView = 'definitions'; await viewCompanions();" },
                { "name" => "preview", "wait" => 1200, "code" => "S.compView = 'preview'; S.compPreviewTemplate = 'wolf_pup'; S.compLevel = 12; S.compBond = 30; await viewCompanions();" }
              ])
    v = step(r, "designer")["view"]
    assert_includes v, "template (14)"
    assert_includes v, "Dire wolf"
    assert_includes v, "wolf_pup → dire_wolf"
    assert_includes v, "Modes: passive, defensive, aggressive"
    p = step(r, "preview")["view"]
    assert_includes p, "Wolf · Beasts · level 12/50"
    assert_includes p, "Dire wolf (dire_growth)"
    assert_includes p, "Spirit wolf (spirit_awakening)", "the tree goes on past the first form"
    assert_includes p, "Shadow wolf (shadow_turn), reversible"
    assert_includes p, "Rending bite"
    assert_includes p, "Trusting"
    assert_includes p, "Hunger"
    assert_includes p, "Taming a wolf"
    assert_includes p, "Licking its wounds"
    assert_includes p, "equipment slots: head, neck, back, legs, feet, tail"
    req = step(r, "preview")["requests"].find { |x| x["path"] == "/api/companions/preview" }
    assert_equal 12, req["body"]["level"]
  end

  def test_preview_api_drafts_live_permissions_and_validation
    boot_studio
    @cookie = @csrf = nil
    assert_equal 401, http(:post, "/api/companions/preview", { "template" => "wolf_pup" })[0]
    assert_equal 403, http(:post, "/api/login", { "account" => "Pat", "password" => "secret123" })[0], "players have no Studio"
    login("Bob")
    count = on_loop { n = 0; @engine.world.each_entity { n += 1 }; n }
    r = ok(http(:post, "/api/companions/preview", { "template" => "warhorse", "level" => 11 }))
    assert_equal({ "start" => [24.0], "at_level" => [34.0], "per_level" => 1.0, "cap" => nil, "training" => nil }, r["statistics"]["strength"],
                 "fixed growth: exactly 24 + 10 × 1")
    wolf = ok(http(:post, "/api/companions/preview", { "template" => "wolf_pup", "level" => 11 }))
    lo, hi = wolf["statistics"]["speed"]["at_level"]
    assert_in_delta 12 + 10 * 0.5 * 1.2, lo, 0.01
    assert_in_delta 16 + 10 * 1.2 * 1.2, hi, 0.01
    assert_equal 100.0, wolf["curve"][0][1]
    assert_equal 125.0, wolf["curve"][1][1]
    assert_equal 4, wolf["bond"]["milestones"].size
    reborn = ok(http(:post, "/api/companions/preview", { "template" => "wolf_pup", "level" => 11, "rebirths" => 2 }))
    assert_operator reborn["statistics"]["speed"]["at_level"][1], :>, hi, "growth bonus from rebirths"
    assert_equal 404, http(:post, "/api/companions/preview", { "template" => "dragon_king" })[0]
    assert_equal count, on_loop { n = 0; @engine.world.each_entity { n += 1 }; n }, "previews make nothing in the world"
    assert_equal 403, http(:get, "/api/companions/live")[0]

    login("Owner")
    ok(http(:post, "/api/record/create", { "type" => "companion_template", "id" => "storm_hound", "where" => "global",
                                           "data" => { "inherits" => "wolf_pup", "name" => "Storm hound", "stats" => { "speed" => 30 } } }))
    d = ok(http(:get, "/api/companions/defs"))
    assert(d["draft"]["companion_template"].any? { |t| t["id"] == "storm_hound" })
    refute(d["live"]["companion_template"].any? { |t| t["id"] == "storm_hound" }, "live untouched until published")
    pv = ok(http(:post, "/api/companions/preview", { "template" => "storm_hound", "draft" => true }))
    assert_equal [30.0], pv["statistics"]["speed"]["start"]
    assert_equal "beast", pv["template"]["category"], "inherited"
    bad = http(:post, "/api/record/create", { "type" => "companion_template", "id" => "bad", "where" => "global",
                                              "data" => { "stats" => { "speed" => [1, 2, 3] } } })
    assert_equal 422, bad[0]
    live = ok(http(:get, "/api/companions/live"))
    assert_equal [], live["companions"]
    assert live["enabled"]
  end
end
