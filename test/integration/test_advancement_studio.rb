# frozen_string_literal: true

require_relative "support"
require "net/http"
require "open3"

# The Studio and equipment advancement (0.23.0), end to end: the real
# public/studio/studio.js under Node (test/studio_harness.js) against a
# real Studio server. Advancement and resonance previews, the new record
# types, drafts, publishing and rollback, permissions and validation.
# (1.0.0) And equipment ranks: the Ranks view and its preview.
class TestAdvancementStudio < Minitest::Test
  include IntegrationHelpers

  NODE = ENV["NODE"] || %w[node nodejs].find { |n| system("command -v #{n} > /dev/null 2>&1") }

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def config(extra = [])
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[example worldkit rpg resources equipment combat vehicles economy advancement] + extra,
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

  def boot_studio(extra = [])
    start_engine(@root, config(extra)) do |e|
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

  def test_advancement_and_resonance_views_in_the_real_front_end
    boot_studio
    login("Bob")
    r = front([
                { "name" => "definitions", "code" => 'S.gearView = "definitions"; await viewEquipment();' },
                { "name" => "advancement", "wait" => 900, "code" => <<~JS },
                  S.gearView = "advancement"; S.advProto = "armory:steel_sword"; S.advTrack = "refinement"; S.advFrom = "0"; S.advTo = "12";
                  await viewEquipment();
                JS
                { "name" => "resonance", "wait" => 900, "code" => <<~JS }
                  S.gearView = "resonance";
                  S.resRows = [["armory:steel_sword", "refinement=3", ""], ["armory:mail_hauberk", "refinement=3", "chest"]];
                  await viewEquipment();
                  findNode($("view"), (n) => n.tagName === "button" && n.textContent === "Calculate").click();
                JS
              ])
    d = step(r, "definitions")["view"]
    %w[advancement schema advancement resource advancement service resonance category].each { |w| assert_includes d, w }
    assert_includes d, "Novice → Adept → Master"
    assert_includes d, "tiers: three_tiers"

    a = step(r, "advancement")
    assert_includes a["view"], "Refinement: levels 0 → 12 (most 15)"
    assert_includes a["view"], "Novice 1-5"
    assert_includes a["view"], "Master 11-15 ×2"
    assert_includes a["view"], "master_smithing", "the master tier's service"
    assert_includes a["view"], "Before and after"
    assert_match(/slash\.damage/, a["view"])
    req = a["requests"].find { |x| x["path"] == "/api/gear/preview/advancement" }
    assert_equal({ "proto" => "armory:steel_sword", "track" => "refinement", "from" => "0", "to" => "12" }, req["body"].slice("proto", "track", "from", "to"))

    res = step(r, "resonance")["view"]
    assert_includes res, "Attunement: 12.5 points"
    assert_includes res, "reached: 10"
    assert_includes res, "×1.5"
  end

  def test_previews_api_drafts_permissions_and_validation
    boot_studio
    @cookie = @csrf = nil
    assert_equal 403, http(:post, "/api/login", { "account" => "Pat", "password" => "secret123" })[0], "players can't use the Studio"
    assert_equal 401, http(:post, "/api/gear/preview/advancement", { "proto" => "armory:steel_sword", "track" => "refinement" })[0]
    login("Bob")
    r = ok(http(:post, "/api/gear/preview/advancement", { "proto" => "armory:steel_sword", "track" => "refinement", "from" => 10, "to" => 11 }))
    assert_equal ["Master"], r["levels"].map { |l| l["tier"] }
    assert_equal ["master_smithing"], r["levels"].first["service"]
    assert_equal({ "essence" => 373.0 }, r["levels"].first["resources"], "40 × 1.25^(11 − 1), rounded")
    assert r["eligible"]
    h = ok(http(:post, "/api/gear/preview/advancement", { "proto" => "armory:silver_ring", "track" => "refinement" }))
    refute h["eligible"]
    assert_match(/works on weapon, armor, shield/, h["why"])
    assert_equal 404, http(:post, "/api/gear/preview/advancement", { "proto" => "armory:steel_sword", "track" => "nope" })[0]
    assert_equal 404, http(:post, "/api/gear/preview/advancement", { "proto" => "armory:nope", "track" => "refinement" })[0]
    big = ok(http(:post, "/api/gear/preview/advancement", { "proto" => "armory:steel_sword", "track" => "refinement", "from" => 0, "to" => 500 }))
    assert_equal 15, big["levels"].size, "clamped to the track's most"
    assert_equal 422, http(:post, "/api/gear/preview/resonance", { "items" => Array.new(30) { { "proto" => "armory:steel_sword" } } })[0]
    assert_equal 422, http(:post, "/api/gear/preview/resonance", { "items" => [{ "levels" => {} }] })[0]
    count = on_loop { n = 0; @engine.world.each_entity { n += 1 }; n }
    ok(http(:post, "/api/gear/preview/resonance", { "items" => [{ "proto" => "armory:steel_sword", "levels" => { "refinement" => 9 } }] }))
    assert_equal count, on_loop { n = 0; @engine.world.each_entity { n += 1 }; n }, "previews make nothing in the world"

    # builders read definitions; editing them is the admins'
    defs = ok(http(:get, "/api/gear/defs"))
    refute defs["can_edit"]
    %w[advancement_schema advancement_resource advancement_service resonance_category].each { |t| assert defs["record_types"].key?(t), t }
    refused = http(:post, "/api/record/create", { "type" => "advancement_resource", "id" => "glow", "where" => "global", "data" => {} })
    refute refused[0].between?(200, 299), "a builder can't change global definitions"

    # an admin changes a track in the geography draft: the draft preview
    # differs from live; live changes when published, and back on rollback
    login("Owner")
    ok(http(:post, "/api/record/create", { "type" => "enhancement", "id" => "refinement", "where" => "global", "data" => {
              "kind" => "refinement", "applies" => %w[weapon armor shield], "max_level" => 3,
              "attributes" => [{ "path" => "weapon.damage", "op" => "percent", "value" => 50 }]
            } }))
    q = { "proto" => "armory:steel_sword", "track" => "refinement", "from" => 0, "to" => 1 }
    draft = ok(http(:post, "/api/gear/preview/advancement", q.merge("draft" => true)))
    live = ok(http(:post, "/api/gear/preview/advancement", q))
    assert_equal [3, 15], [draft["max"], live["max"]]
    assert_equal [6.0, 13.5], draft["after"]["weapon"]["slash"]["damage"], "+50% in the draft"
    assert_equal [4.16, 9.36], live["after"]["weapon"]["slash"]["damage"], "live untouched"
    bad = http(:post, "/api/record/create", { "type" => "advancement_resource", "id" => "goo", "where" => "global", "data" => { "overflow" => "sideways" } })
    assert_equal 422, bad[0], "a malformed record is refused"
    ok(http(:post, "/api/draft/publish", { "area" => "geography", "message" => "sharper" }))
    assert_equal 3, ok(http(:post, "/api/gear/preview/advancement", q))["max"], "published"
    revs = ok(http(:get, "/api/revisions?area=geography"))["revisions"]
    ok(http(:post, "/api/revision/rollback", { "area" => "geography", "n" => revs.first["n"] - 1 }))
    assert_equal 15, ok(http(:post, "/api/gear/preview/advancement", q))["max"], "rolled back"
  end

  # -- (1.0.0) equipment ranks ---------------------------------------------------------------

  def test_ranks_view_and_preview
    boot_studio(%w[appearance ranks])
    login("Bob")
    r = front([
                { "name" => "definitions", "code" => 'S.gearView = "definitions"; await viewEquipment();' },
                { "name" => "ranks", "wait" => 900, "code" => <<~JS }
                  S.gearView = "ranks";
                  S.rankRows = [["armory:steel_sword", "refinement=3", ""], ["armory:mail_hauberk", "refinement=3", "chest"]];
                  await viewEquipment();
                  findNode($("view"), (n) => n.tagName === "button" && n.textContent === "Calculate").click();
                JS
              ])
    assert_includes step(r, "definitions")["view"], "equipment rank (2)"
    assert_includes step(r, "definitions")["view"], "armor: Bronze 10 → Iron 25"
    v = step(r, "ranks")["view"]
    assert_includes v, "Bronze 10 → Iron 25 → Steel 45 → Gold 80 → Mythic 140"
    assert_includes v, "steel: steel_bearing"
    assert_match(/Armor rank: (Unranked|Bronze|Iron)/, v)
    assert_match(/Weapon rank: (Bronze|Iron)/, v)
    assert_includes v, "×1.5", "the chest's weight"

    # the API: per-item scores, nothing spawned, players' ranks for admins
    count = on_loop { n = 0; @engine.world.each_entity { n += 1 }; n }
    out = ok(http(:post, "/api/gear/preview/ranks", { "items" => [{ "proto" => "armory:mail_hauberk", "levels" => { "refinement" => 15, "ascension" => 2 }, "slots" => ["chest"] },
                                                                  { "proto" => "armory:steel_sword" }] }))
    armor = out["tracks"].find { |t| t["track"]["id"] == "armor" }
    weapon = out["tracks"].find { |t| t["track"]["id"] == "weapon" }
    assert_equal ["a mail hauberk"], armor["items"].map { |i| i["name"] }, "the sword is not armor"
    assert_equal 1.5, armor["items"][0]["weight"]
    it = armor["items"][0]
    assert_equal [true, 1], out.values_at("enabled", "precision")
    assert_equal (it["score"] * 1.5).round(1), it["adds"], "the game's rule: rounded score × weight, rounded"
    assert_equal it["adds"], armor["score"]
    assert_equal it["score"], it["score"].round(1)
    assert_equal ["a steel sword"], weapon["items"].map { |i| i["name"] }
    refute_nil weapon["items"][0]["rank"], "a weapon's own rank"
    assert_equal count, on_loop { n = 0; @engine.world.each_entity { n += 1 }; n }, "previews make nothing in the world"
    live_item = on_loop do
      i = @engine.world.spawn("armory:mail_hauberk", into: @engine.world.room("sanctum:hall"))
      @engine.gear.change_item(i) { |g| g["enh"] = { "refinement" => 15, "ascension" => 2 } }
      s = @engine.gear.item_ranks(i)["armor"]["score"]
      @engine.world.destroy(i)
      s
    end
    assert_equal live_item, it["score"], "the Studio's number is the game's"
    assert_equal 422, http(:post, "/api/gear/preview/ranks", { "items" => Array.new(30) { { "proto" => "armory:steel_sword" } } })[0]
    assert_equal 422, http(:post, "/api/gear/preview/ranks", { "items" => [{ "levels" => {} }] })[0]
    refute http(:post, "/api/gear/preview/ranks", { "id" => "Owner" })[0].between?(200, 299), "a player's ranks are the admins'"

    # an admin's draft changes the thresholds; live is untouched
    login("Owner")
    ok(http(:post, "/api/record/create", { "type" => "equipment_rank", "id" => "weapon", "where" => "global", "data" => {
              "name" => "Weapon rank", "measures" => "weapon", "factors" => { "base" => 50 }, "ranks" => [{ "id" => "huge", "min" => 40 }]
            } }))
    q = { "items" => [{ "proto" => "armory:steel_sword" }] }
    draft = ok(http(:post, "/api/gear/preview/ranks", q.merge("draft" => true))).then { |o| o["tracks"].find { |t| t["track"]["id"] == "weapon" } }
    live = ok(http(:post, "/api/gear/preview/ranks", q)).then { |o| o["tracks"].find { |t| t["track"]["id"] == "weapon" } }
    assert_equal [50.0, "huge"], draft.values_at("score", "rank")
    refute_equal "huge", live["rank"]
    bad = http(:post, "/api/record/create", { "type" => "equipment_rank", "id" => "odd", "where" => "global",
                                              "data" => { "ranks" => [{ "id" => "a", "min" => 5 }, { "id" => "b", "min" => 2 }] } })
    ok(bad)
    problems = ok(http(:get, "/api/gear/defs"))["draft"]["new_problems"]
    assert(problems.any? { |x| x.include?("odd") && x.include?("above the rank before") }, "thresholds must rise: #{problems.inspect}")
  end
end
