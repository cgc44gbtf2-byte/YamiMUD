# frozen_string_literal: true

require_relative "support"
require "net/http"
require "open3"

# The Studio and entity appearance effects (0.25.0), end to end: the real
# public/studio/studio.js under Node against a real Studio server. The
# Scene view and its API (characters, companions, mounts with and without
# riders, vehicles and mechs together; states, props, light, observers;
# live and draft definitions), permissions and validation.
class TestEntityEffectsStudio < Minitest::Test
  include IntegrationHelpers

  NODE = ENV["NODE"] || %w[node nodejs].find { |n| system("command -v #{n} > /dev/null 2>&1") }

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def config
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[example worldkit rpg resources equipment combat appearance vehicles economy advancement effects],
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

  def test_scene_view_in_the_real_front_end
    boot_studio
    login("Bob")
    r = front([
                { "name" => "scene", "wait" => 1200, "code" => <<~JS }
                  S.appView = "scene"; S.sceneAuto = true;
                  S.sceneRows = [
                    { who: "character", name: "Aria", props: "", flags: "", tfs: "vampire", states: "", rides: "1", kit: "", effects: "", powered: false },
                    { who: "motorpool:horse", name: "", props: "evolution=6", flags: "", tfs: "", states: "moving galloping running", rides: "", kit: "", effects: "", powered: false },
                    { who: "effects:shadow_wolf", name: "", props: "bond=95", flags: "", tfs: "", states: "moving", rides: "", kit: "", effects: "", powered: false },
                    { who: "motorpool:war_mech", name: "", props: "", flags: "", tfs: "", states: "", rides: "", kit: "", effects: "", powered: true }
                  ];
                  await viewAppearance();
                JS
              ])
    v = step(r, "scene")["view"]
    assert_includes v, "In the room (full)"
    # (1.0.12) the room line carries what is seen at a glance: the rider's eyes, the mech's vents
    assert_includes v, "Aria is here, riding a chestnut horse, their eyes burning crimson."
    assert_includes v, "A war mech is here, its vents glowing azure."
    assert_includes v, "A dull crimson light burns in their eyes", "the rider's own, in her description"
    assert_includes v, "fire streams from their feet at every stride", "the galloping mount's own"
    assert_includes v, "Thick violet shadow pours from it", "the companion at its strongest stage"
    assert_includes v, "energy pulses through the conduits around its reactor", "the powered mech's"
    assert_includes v, "Moving: A shadow wolf arrives from the north, trailing wisps of violet shadow."
    assert_includes v, "Flaming hooves"
    req = step(r, "scene")["requests"].find { |x| x["path"] == "/api/appearance/scene_preview" }
    assert_equal 4, req["body"]["entities"].size
    assert_equal 1, req["body"]["entities"][0]["rides"]
  end

  def test_scene_api_observers_light_drafts_permissions_and_validation
    boot_studio
    @cookie = @csrf = nil
    assert_equal 401, http(:post, "/api/appearance/scene_preview", { "entities" => [{ "character" => true }] })[0]
    login("Bob")
    count = on_loop { n = 0; @engine.world.each_entity { n += 1 }; n }
    base = { "entities" => [{ "character" => true, "name" => "Aria", "flags" => %w[bound_spirit] }] }
    plain_view = ok(http(:post, "/api/appearance/scene_preview", base))
    refute_match(/thread of pale light/, plain_view["entities"][0]["look"], "only for those who see spirits")
    seer = ok(http(:post, "/api/appearance/scene_preview", base.merge("observer" => { "flags" => %w[spirit_sight] })))
    assert_match(/thread of pale light ties them/, seer["entities"][0]["look"])
    dark = ok(http(:post, "/api/appearance/scene_preview", { "entities" => [{ "prototype" => "motorpool:war_mech", "powered" => true, "equipped" => true }], "light" => "dark" }))
    assert_equal ["(too dark to see anyone)"], dark["listing"]
    assert_equal [{ "category" => "hum", "perceived" => "sound", "text" => "A low hum comes from it." }], dark["entities"][0]["gmcp"], "heard, not seen"
    lit = ok(http(:post, "/api/appearance/scene_preview", { "entities" => [{ "prototype" => "motorpool:war_mech", "powered" => true, "equipped" => true }] }))
    conduits = lit["entities"][0]["own"].find { |x| x["id"] == "reactor_conduits" }
    assert_equal "reactor", conduits["part"]
    off = ok(http(:post, "/api/appearance/scene_preview", { "entities" => [{ "prototype" => "motorpool:war_mech" }] }))
    assert_nil off["entities"][0]["own"].find { |x| x["id"] == "reactor_conduits" }, "unpowered"
    text = ok(http(:post, "/api/appearance/scene_preview", { "entities" => [{ "prototype" => "effects:shadow_wolf" }], "observer" => { "mode" => "text" } }))
    refute_match(/\{/, text["entities"][0]["look"])
    assert_equal 422, http(:post, "/api/appearance/scene_preview", { "entities" => Array.new(13) { { "character" => true } } })[0]
    assert_equal 422, http(:post, "/api/appearance/scene_preview", { "entities" => [{ "prototype" => "armory:steel_sword" }] })[0]
    assert_equal 422, http(:post, "/api/appearance/scene_preview", base.merge("light" => "noon"))[0]
    assert_equal 404, http(:post, "/api/appearance/scene_preview", { "entities" => [{ "prototype" => "nowhere:thing" }] })[0]
    assert_equal count, on_loop { n = 0; @engine.world.each_entity { n += 1 }; n }, "previews make nothing in the world"

    login("Owner")
    ok(http(:post, "/api/record/create", { "type" => "appearance_effect", "id" => "ember_mane", "where" => "global", "data" => {
              "category" => "flame", "scope" => "entity", "auto" => true, "entities" => %w[mount], "text" => "Embers smoulder along {his} {part}.",
              "attach" => %w[neck head], "when" => { "entity_prop" => { "key" => "evolution", "min" => 1 } } } }))
    q = { "entities" => [{ "prototype" => "motorpool:horse", "props" => { "evolution" => 1 } }] }
    draft = ok(http(:post, "/api/appearance/scene_preview", q.merge("draft" => true)))
    live = ok(http(:post, "/api/appearance/scene_preview", q))
    assert_match(/Embers smoulder along their neck/, draft["entities"][0]["look"])
    refute_match(/Embers/, live["entities"][0]["look"], "live untouched until published")
    bad = http(:post, "/api/record/create", { "type" => "appearance_effect", "id" => "bad", "where" => "global",
                                              "data" => { "intensity_from" => { "from" => "moon", "steps" => [1] } } })
    assert_equal 422, bad[0]
  end
end
