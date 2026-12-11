# frozen_string_literal: true

require_relative "support"
require "net/http"
require "open3"

# The Studio and equipment appearance effects (0.24.0), end to end: the
# real public/studio/studio.js under Node against a real Studio server.
# The Effects view, effect and fully equipped previews (items, mounts,
# vehicles and mechs, light), the record types, drafts, publishing,
# rollback, permissions and validation.
class TestEffectsStudio < Minitest::Test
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

  def test_effects_view_in_the_real_front_end
    boot_studio
    login("Bob")
    r = front([
                { "name" => "effects", "wait" => 900, "code" => <<~JS },
                  S.appView = "effects"; S.fxEffect = "ascendant_flame"; S.fxItem = "armory:steel_sword"; S.fxColors = "azure";
                  S.fxWho = "motorpool:war_mech"; S.fxKit = "";
                  await viewAppearance();
                JS
                { "name" => "equipped", "wait" => 900, "code" => <<~JS }
                  S.appView = "effects"; S.fxWho = "wardrobe:mercenary"; S.fxKit = "armory:steel_sword refinement=15 ascension=1\\narmory:mail_hauberk refinement=15";
                  await viewAppearance();
                JS
              ])
    v = step(r, "effects")["view"]
    %w[Categories Effects Appearance\ scores].each { |w| assert_includes v, w.delete("\\") }
    assert_includes v, "Ascendant flame"
    assert_includes v, "automatic"
    assert_includes v, "Azure flames run along their steel sword", "the effect previewed with a player's colour"
    assert_includes v, "Not showing on this item", "a plain sword: explained"
    req = step(r, "effects")["requests"].find { |x| x["path"] == "/api/appearance/effect_preview" }
    assert_equal({ "effect" => "ascendant_flame", "item" => "armory:steel_sword", "colors" => ["azure"] }, req["body"].slice("effect", "item", "colors"))
    e = step(r, "equipped")["view"]
    assert_includes e, "Ascendant flame (auto)"
    assert_includes e, "Around the wearer: Resonant aura", "the combined effect of the outfit"
    assert_includes e, "A faint gold aura hangs about him", "in the description as well"
    assert_includes e, "crimson flames run along his steel sword"
    assert_includes e, "simple He is wreathed in gold light, while his steel sword is wreathed in crimson flame"
    assert_includes e, "wreathed in a faint gold aura"
    assert_includes e, "splendour"
  end

  def test_effect_previews_api_drafts_permissions_and_validation
    boot_studio
    @cookie = @csrf = nil
    assert_equal 401, http(:post, "/api/appearance/effect_preview", { "effect" => "inner_glow" })[0]
    login("Bob")
    one = ok(http(:post, "/api/appearance/effect_preview", { "effect" => "ascendant_flame", "style" => "cold", "colors" => %w[violet] }))
    assert_equal "Cold violet fire creeps along their .", one["texts"]["text"]["text"].sub(/\s+\./, " ."), "no item: the item word left out"
    refute_match(/\{/, one["texts"]["text"].values.join, "text mode: no colour codes")
    assert_match(/\{bmagenta\}/, one["texts"]["full"]["text"])
    assert_equal 404, http(:post, "/api/appearance/effect_preview", { "effect" => "nope" })[0]
    assert_equal 422, http(:post, "/api/appearance/effect_preview", { "effect" => "ascendant_flame", "text" => "x" * 500 })[0]
    count = on_loop { n = 0; @engine.world.each_entity { n += 1 }; n }
    full = ok(http(:post, "/api/appearance/preview", { "prototype" => "motorpool:war_mech", "equipped" => true, "light" => "lit" }))
    assert_equal %w[reactor_glow reactor_hum], full["effects"]["items"].flat_map { |i| i["effects"].map { |x| x["id"] } }.sort
    assert_match(/vents glowing azure/, full["effects"]["room"])
    dark = ok(http(:post, "/api/appearance/preview", { "prototype" => "motorpool:war_mech", "equipped" => true, "light" => "dark" }))
    assert_equal [{ "category" => "hum", "perceived" => "sound", "text" => "A low hum comes from it." }], dark["effects"]["seen"], "in the dark: only the hum"
    kit = ok(http(:post, "/api/appearance/preview", { "prototype" => "wardrobe:mercenary",
                                                      "wearing" => [{ "proto" => "armory:steel_sword", "enh" => { "refinement" => 15, "ascension" => 1 },
                                                                      "custom" => { "ascendant_flame" => { "colors" => %w[emerald], "text" => "{send:x}Green fire" } } }] }))
    row = kit["effects"]["items"].first["effects"].find { |x| x["id"] == "ascendant_flame" }
    assert_equal %w[emerald], row["colors"]
    assert_equal "Green fire", row["text"], "custom text cleaned"
    assert_equal count, on_loop { n = 0; @engine.world.each_entity { n += 1 }; n }, "previews make nothing in the world"

    defs = ok(http(:get, "/api/appearance/defs"))
    %w[effect_category appearance_effect appearance_score].each { |t| assert defs["record_types"].key?(t), t }
    refute http(:post, "/api/record/create", { "type" => "appearance_effect", "id" => "glint", "where" => "global", "data" => {} })[0].between?(200, 299),
           "a builder can't change global definitions"

    login("Owner")
    bad = http(:post, "/api/record/create", { "type" => "appearance_effect", "id" => "bad", "where" => "global", "data" => { "text" => "{send:quit}" } })
    assert_equal 422, bad[0], "injection refused"
    bad = http(:post, "/api/record/create", { "type" => "appearance_effect", "id" => "bad", "where" => "global", "data" => { "visibility" => "sideways" } })
    assert_equal 422, bad[0]
    ok(http(:post, "/api/record/create", { "type" => "appearance_effect", "id" => "ascendant_flame", "where" => "global", "data" => {
              "category" => "flame", "auto" => true, "applies" => %w[weapon], "text" => "Pale {color} fire licks {his} {item}.",
              "colors" => %w[silver], "when" => { "track" => { "id" => "refinement", "min" => 1 } } } }))
    q = { "effect" => "ascendant_flame", "item" => { "proto" => "armory:steel_sword", "enh" => { "refinement" => 2 } } }
    draft = ok(http(:post, "/api/appearance/effect_preview", q.merge("draft" => true)))
    live = ok(http(:post, "/api/appearance/effect_preview", q))
    assert_equal "Pale silver fire licks their steel sword.", draft["texts"]["text"]["text"]
    assert draft["on_item"]["active"]
    refute live["on_item"]["active"], "live untouched"
    ok(http(:post, "/api/draft/publish", { "area" => "geography", "message" => "pale fire" }))
    assert ok(http(:post, "/api/appearance/effect_preview", q))["on_item"]["active"], "published"
    n = on_loop do
      c = @engine.world.players.first
      c
    end
    _ = n
    revs = ok(http(:get, "/api/revisions?area=geography"))["revisions"]
    ok(http(:post, "/api/revision/rollback", { "area" => "geography", "n" => revs.first["n"] - 1 }))
    refute ok(http(:post, "/api/appearance/effect_preview", q))["on_item"]["active"], "rolled back"
  end
end
