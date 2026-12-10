# frozen_string_literal: true

require_relative "support"
require "net/http"
require "open3"

# The Studio's Appearance tab, end to end: the real public/studio/studio.js
# run under Node (test/studio_harness.js, a small fake DOM) against a real
# Studio server: the designer, prototype appearances, the preview from every
# perspective, drafts and publishing, permissions and validation.
class TestAppearanceStudio < Minitest::Test
  include IntegrationHelpers

  NODE = ENV["NODE"] || %w[node nodejs].find { |n| system("command -v #{n} > /dev/null 2>&1") }

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def config
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[example worldkit rpg resources equipment combat appearance],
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

  # Runs steps in the real front end (logged in as whoever logged in last).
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

  def test_the_appearance_tab_in_the_real_front_end
    boot_studio
    login("Bob")
    r = front([
                { "name" => "designer", "code" => 'S.appView = "definitions"; await viewAppearance();' },
                { "name" => "prototypes", "code" => 'S.appView = "prototypes"; await viewAppearance();' },
                { "name" => "preview", "wait" => 900, "code" => <<~JS },
                  S.appView = "preview"; S.appPreviewProto = "wardrobe:mercenary";
                  S.appWearing = ["wardrobe:black_coat", "wardrobe:leather_vest"]; S.appLight = "lit"; await viewAppearance();
                JS
                { "name" => "disguised_dim", "wait" => 900, "code" => <<~JS },
                  S.appView = "preview"; S.appDisguises = ["mask"]; S.appLight = "dim"; await viewAppearance();
                JS
                { "name" => "unsaved", "wait" => 900, "code" => <<~JS },
                  S.appView = "preview"; S.appDisguises = []; S.appLight = "lit"; S.appUnsaved = '{"attributes": {"hair_color": "red"}}'; await viewAppearance();
                JS
                { "name" => "invalid", "wait" => 900, "code" => <<~JS },
                  S.appView = "preview"; S.appUnsaved = '{"colour": 1}'; await viewAppearance();
                JS
                { "name" => "edit_refused", "code" => <<~JS },
                  S.appUnsaved = "";
                  try { await appEditProto(S.appDefs.prototypes.find((x) => x.id === "wardrobe:barber"), "npc"); }
                  catch (e) { $("view").textContent = `refused: ${e.message}`; }
                JS
                { "name" => "economy", "code" => 'await showTab("economy");' }
              ])
    tabs = JSON.parse(r["tabs"]).map(&:first)
    assert_equal tabs.uniq, tabs, "no tab twice"
    assert_equal 1, tabs.count("economy")
    assert_includes tabs, "appearance"
    assert_equal tabs.sort, JSON.parse(r["views"]).sort, "every tab has exactly one view"

    d = step(r, "designer")["view"]
    %w[Recognition Templates Attributes Disguises Transformations Modifications humanoid mask werewolf].each { |w| assert_includes d, w }
    refute_includes d, "Edit policy", "builders read definitions; admins edit them"
    assert_includes d, "Templates as resolved"

    pr = step(r, "prototypes")["view"]
    assert_includes pr, "wardrobe:mercenary"
    assert_includes pr, "Equipment: coverage and cosmetics"
    assert_includes pr, "wardrobe:black_coat"

    pv = step(r, "preview")
    assert_includes pv["view"], "He wears a weathered black coat over a reinforced leather vest."
    assert_includes pv["view"], "a stranger"
    assert_includes pv["view"], "Layers"
    req = pv["requests"].find { |x| x["path"] == "/api/appearance/preview" }
    assert_equal %w[wardrobe:black_coat wardrobe:leather_vest], req["body"]["wearing"]

    dd = step(r, "disguised_dim")["view"]
    assert_includes dd, "(disguised)"
    assert_includes dd, "dim light"
    assert_includes dd, "You can make out only"
    refute_includes dd.split("Layers").first, "silver hair", "a shape shows no detail"

    assert_includes step(r, "unsaved")["view"], "red hair", "unsaved changes previewed"
    assert_match(/unknown keys colour/, step(r, "invalid")["view"], "and checked")

    assert_match(/refused: not permitted \(area wardrobe\)/, step(r, "edit_refused")["view"], "a builder edits only the areas he builds")

    eco = step(r, "economy")["view"]
    assert_includes eco, "Shops", "the shop manager is a view of the one Economy tab"
  end

  def test_admins_edit_definitions_and_previews_use_the_draft
    boot_studio
    login("Owner")
    r = front([{ "name" => "designer", "code" => 'S.appView = "definitions"; await viewAppearance();' },
               { "name" => "edit", "wait" => 900, "code" => <<~JS }])
                 const p = S.appDefs.prototypes.find((x) => x.id === "wardrobe:barber");
                 await appEditProto(p, "npc");
                 const ta = findNode($("inspector"), (n) => n.tagName === "textarea");
                 const look = JSON.parse(ta.value); look.attributes.hair_color = "silver"; ta.value = JSON.stringify(look);
                 findNode($("inspector"), (n) => n.tagName === "button" && n.textContent === "Save").click();
               JS
    assert_includes step(r, "designer")["view"], "Edit policy"
    assert(step(r, "edit")["requests"].any? { |x| x["path"] == "/api/proto/set" && x["body"]["field"] == "appearance" })
    info = ok(http(:get, "/api/proto?id=wardrobe:barber"))
    assert_equal "silver", info["data"]["appearance"]["attributes"]["hair_color"], "saved to the area draft"
    assert_equal "copper", on_loop { @engine.world.prototype("wardrobe:barber").data["appearance"]["attributes"]["hair_color"] }, "live untouched until published"
    pv = ok(http(:post, "/api/appearance/preview", { "prototype" => "wardrobe:barber", "appearance" => info["data"]["appearance"] }))
    assert_match(/silver/, pv["look"], "the draft's look previewed as unsaved data")
    ok(http(:post, "/api/record/create", { "type" => "appearance_attribute", "id" => "hair_color", "where" => "global",
                                           "data" => { "short" => "{value}-maned" } }))
    live = ok(http(:post, "/api/appearance/preview", { "prototype" => "wardrobe:mercenary" }))
    draft = ok(http(:post, "/api/appearance/preview", { "prototype" => "wardrobe:mercenary", "draft" => true }))
    assert_equal "a tall, silver-haired man", live["short"]
    assert_equal "a tall, silver-maned man", draft["short"], "the draft's definitions"
    assert_equal "silver-haired", on_loop { @engine.appearance.short(@engine.world.spawn("wardrobe:mercenary", into: @engine.world.room("wardrobe:dressing"))) }[/silver-\w+/]
    ok(http(:post, "/api/draft/publish", { "area" => "geography", "message" => "manes" }))
    assert_equal "a tall, silver-maned man", ok(http(:post, "/api/appearance/preview", { "prototype" => "wardrobe:mercenary" }))["short"]
    revs = ok(http(:get, "/api/revisions?area=geography"))["revisions"]
    ok(http(:post, "/api/revision/rollback", { "area" => "geography", "n" => revs.first["n"] - 1 }))
    assert_equal "a tall, silver-haired man", ok(http(:post, "/api/appearance/preview", { "prototype" => "wardrobe:mercenary" }))["short"], "rolled back"
  end

  def test_permissions_and_preview_validation
    boot_studio
    @cookie = @csrf = nil
    assert_equal 403, http(:post, "/api/login", { "account" => "Pat", "password" => "secret123" })[0], "players can't use the Studio"
    assert_equal 401, http(:get, "/api/appearance/defs")[0], "nor its API"
    login("Bob")
    d = ok(http(:get, "/api/appearance/defs"))
    refute d["can_edit"], "definitions are global records: admins"
    assert d["can_edit_prototypes"]
    count = on_loop { n = 0; @engine.world.each_entity { n += 1 }; n }
    assert_equal 422, http(:post, "/api/appearance/preview", { "prototype" => "wardrobe:mercenary", "light" => "bright" })[0]
    assert_equal 422, http(:post, "/api/appearance/preview", { "prototype" => "wardrobe:mercenary", "appearance" => { "colour" => 1 } })[0]
    assert_equal 422, http(:post, "/api/appearance/preview", { "prototype" => "wardrobe:mercenary", "disguises" => ["nope"] })[0]
    assert_equal 404, http(:post, "/api/appearance/preview", { "prototype" => "wardrobe:nobody" })[0]
    bad = ok(http(:post, "/api/appearance/preview", { "prototype" => "wardrobe:mercenary", "appearance" => { "attributes" => { "height" => 900 } } }))
    assert(bad["problems"].any? { |x| x.match?(/height/i) }, "attribute problems reported, not hidden")
    dark = ok(http(:post, "/api/appearance/preview", { "prototype" => "wardrobe:mercenary", "light" => "dark" }))
    assert_equal "(nothing can be seen)", dark["look"]
    assert_equal "(too dark to see anyone)", dark["room"]["stranger"]
    dis = ok(http(:post, "/api/appearance/preview", { "prototype" => "wardrobe:mercenary", "disguises" => ["mask"], "known_as" => "Varek" }))
    assert dis["disguised"]
    refute_includes dis["room"]["acquaintance"], "Varek", "the disguise fools an acquaintance"
    assert_equal "Varek is here.", dis["room"]["discerning"], "one who sees through it knows him"
    assert_equal count, on_loop { n = 0; @engine.world.each_entity { n += 1 }; n }, "previews never spawn anything"
    login("Owner")
    assert_equal 422, http(:post, "/api/proto/set", { "id" => "wardrobe:barber", "field" => "appearance", "value" => '{"colour": 1}' })[0],
                 "a prototype's appearance is checked when saved"
  end
end
