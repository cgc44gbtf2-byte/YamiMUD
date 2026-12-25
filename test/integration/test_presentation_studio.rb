# frozen_string_literal: true

require_relative "support"
require "net/http"
require "open3"

# The Studio's Presentation tab (1.0.0), end to end: the real
# public/studio/studio.js under Node against a real Studio server. Help
# files, categories, themes, messages, the prompt designer and the output
# preview, each rendered by the server and built as nodes (never as HTML).
class TestPresentationStudio < Minitest::Test
  include IntegrationHelpers

  NODE = ENV["NODE"] || %w[node nodejs].find { |n| system("command -v #{n} > /dev/null 2>&1") }

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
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

  def config
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[example rpg resources equipment combat], "start_room" => "sanctum:hall",
                                             "strict_content" => true },
                                 "studio" => { "enabled" => true, "port" => 0 } }, {})
  end

  def test_presentation_tab_in_the_real_front_end
    boot_studio
    login("Bob")
    r = front([
                { "name" => "help", "wait" => 900, "code" => "S.presView = 'help'; S.presHelpQuery = 'combat'; await viewPresentation();" },
                { "name" => "themes", "wait" => 900, "code" => "S.presView = 'themes'; S.presTheme = 'high_contrast'; await viewPresentation();" },
                { "name" => "messages", "wait" => 900, "code" => "S.presView = 'messages'; await viewPresentation();" },
                { "name" => "prompt", "wait" => 900, "code" => "S.presView = 'prompt'; S.presPrompt = '%{resources} %{?combat}[%{target}]%{/}>'; await viewPresentation();" },
                { "name" => "output", "wait" => 900, "code" => "S.presView = 'preview'; S.presOutputKind = 'command'; S.presOutputText = 'help newplayer'; S.presOpt = { width: 50, charset: 'ascii', screenreader: false, detail: 'standard', theme: 'plain' }; await viewPresentation();" },
                # (1.0.0) the game's screens with sample values, and a theme's layout tried on one
                { "name" => "sample", "wait" => 900, "code" => "S.presView = 'preview'; S.presOutputKind = 'sample'; S.presSample = 'character'; S.presOpt = { width: 80, charset: 'unicode', screenreader: false, detail: 'standard', theme: 'modern_dark' }; await viewPresentation();" },
                { "name" => "layout", "wait" => 900, "code" => "S.presView = 'themes'; S.presTheme = 'minimal'; S.presThemeScreen = 'item'; await viewPresentation();" },
                # (1.0.12) combat presentation: the feed in every mode, templates, settings, filters
                { "name" => "combat", "wait" => 900, "code" => "S.presView = 'combat'; S.presOpt = { width: 80, charset: 'unicode', screenreader: false, detail: 'standard', theme: 'colorblind' }; await viewPresentation();" }
              ])
    assert_includes r["tabs"], "Presentation"
    h = step(r, "help")["view"]
    assert_match(/── +Combat +─+ +\d+ entries/, h, "the server's page, in the tab")
    assert_includes h, "Read-only", "builders read; admins edit"
    assert_includes h, "look"
    t = step(r, "themes")["view"]
    assert_includes t, "Sample screen"
    assert_includes t, "you_hit"
    assert(step(r, "themes")["requests"].any? { |q| q["path"] == "/api/presentation/preview" && q["body"]["kind"] == "theme" && q["body"]["theme"] == "high_contrast" })
    assert_includes step(r, "messages")["view"], "combat.hit.you"
    assert_match(/\d+\/\d+.*wounded/, step(r, "prompt")["view"], "sample values fill the template")
    o = step(r, "output")
    assert_match(/-- +Getting started +-+/, o["view"], "the chosen width and characters (1.0.19: the title as written)")
    req = o["requests"].find { |q| q["path"] == "/api/presentation/preview" }
    assert_equal({ "kind" => "command", "command" => "help newplayer", "width" => 50, "charset" => "ascii" }, req["body"].slice("kind", "command", "width", "charset"))
    sm = step(r, "sample")
    assert_match(/Statistics of Marla/, sm["view"])
    assert(sm["requests"].any? { |q| (b = q["body"] || {})["kind"] == "sample" && b["screen"] == "character" && b["theme"] == "modern_dark" })
    ly = step(r, "layout")
    assert_includes ly["view"], "a steel sword", "the theme tried on the item screen"
    assert_includes ly["view"], "layout"
    %w[header border bars spacing notices].each { |k| assert_includes ly["view"], k, "a control for #{k}" }
    assert(ly["requests"].any? { |q| (b = q["body"] || {})["kind"] == "sample" && b["screen"] == "item" && b["theme"] == "minimal" })
    cb = step(r, "combat")
    assert_includes cb["view"], "Narration templates"
    assert_includes cb["view"], "WORLD BOSS: THE SAND WYRM", "the feed previewed"
    assert_match(/↳ +27 slashing damage/, cb["view"])
    %w[allies companions misses ticks cooldowns].each { |k| assert_includes cb["view"], k, "the #{k} filter" }
    assert(cb["requests"].any? { |q| (b = q["body"] || {})["kind"] == "sample" && b["screen"] == "combat" && b["theme"] == "colorblind" })
  end

  def test_admins_edit_presentation_records_through_drafts
    boot_studio
    login("Owner")
    d = ok(http(:get, "/api/presentation/defs"))
    assert d["can_edit"]
    ok(http(:post, "/api/record/create", { "type" => "help_topic", "id" => "fishing", "where" => "global" }))
    assert_equal 422, http(:post, "/api/record/set", { "type" => "help_topic", "id" => "fishing", "where" => "global", "field" => "permission", "value" => "god" })[0]
    login("Bob")
    assert_equal 403, http(:post, "/api/record/create", { "type" => "message_template", "id" => "combat_critical", "where" => "global" })[0], "global records are for admins"
    login("Owner")
    ok(http(:post, "/api/record/create", { "type" => "message_template", "id" => "combat_critical", "where" => "global" }))
    ok(http(:post, "/api/record/set", { "type" => "message_template", "id" => "combat_critical", "where" => "global", "field" => "text", "value" => "{@critical}A telling blow!{x}" }))
    assert_equal 422, http(:post, "/api/record/set", { "type" => "message_template", "id" => "combat_critical", "where" => "global", "field" => "text", "value" => "{@nope}" })[0]
    assert_equal 422, http(:post, "/api/draft/publish", { "area" => YamiMUD::World::GEO_KEY })[0], "an empty help file is refused at publishing"
    ok(http(:post, "/api/record/set", { "type" => "help_topic", "id" => "fishing", "where" => "global", "field" => "text", "value" => "Cast from any room by water." }))
    ok(http(:post, "/api/record/set", { "type" => "help_topic", "id" => "fishing", "where" => "global", "field" => "category", "value" => "exploration" }))
    ok(http(:post, "/api/draft/publish", { "area" => YamiMUD::World::GEO_KEY }))
    sleep 0.5
    d = ok(http(:get, "/api/presentation/defs"))
    assert_equal ["{@critical}A telling blow!{x}", "studio", "combat_critical"], d["messages"]["combat.critical"].values_at("text", "source", "record"),
                 "published: the Studio's wording is in force"
    assert(d["help"].any? { |e| e["id"] == "fishing" && e["source"] == "studio" && e["category"] == "exploration" }, "and its help file")
  end
end
