# frozen_string_literal: true

require_relative "../test_helper"

# What a content pack may say about the web client: plain, checked data.
class TestWebUITheme < Minitest::Test
  T = YamiMUD::WebUI::Theme

  def test_a_theme_is_colours_and_names
    t = T.check_theme!(:nebula, { name: "Nebula", base: :science_fiction, colors: { accent: "#66CCFF" }, combat: { you_hit: "#7fd88f" },
                                  rarity: %w[#aaaaaa #bbbbbb], resources: { mana: "#4a7dff" }, font: :sans, default: true })
    assert_equal "#66ccff", t[:colors]["accent"]
    assert_equal ["science_fiction", "sans", true], t.values_at(:base, :font, :default)
    assert_equal "Deep Sea", T.check_theme!(:deep_sea, {})[:name]
  end

  # The plain colours of the game's text ({cyan}...) are a theme's to say.
  def test_a_theme_says_what_plain_colours_look_like
    assert_equal({ "cyan" => "#66ccff" }, T.check_theme!(:nebula, { text: { cyan: "#66CCFF" } })[:text])
    [{ text: { teal: "#66ccff" } }, { text: { cyan: "teal" } }, { text: "x" }].each { |a| assert_raises(YamiMUD::ContentError, a.inspect) { T.check_theme!(:x, a) } }
    # the client's yamimud theme and the game's are one palette
    js = File.read(File.join(YamiMUD::ROOT, "public/client/js/settings.js"), encoding: "UTF-8")
    names = js[/const HUES = (\[.*?\])/m, 1].then { |x| JSON.parse(x) }
    inks = js[/^  yamimud: (\["#.*?\])/, 1].then { |x| JSON.parse(x) }
    assert_equal YamiMUD::Presentation::Theme::YAMIMUD_PALETTE.except(:basic), names.zip(inks).to_h
  end

  def test_nothing_but_data_gets_in
    bad = [{ colors: { accent: "red" } }, { colors: { accent: "#fff" } }, { colors: { accent: "url(http://x)" } }, { colors: { accent: "#ffffff;} body{" } }, { colors: { "x;y" => "#ffffff" } },
           { base: "../x" }, { font: "Comic Sans" }, { css: "body{}" }, { script: "alert(1)" }, { rarity: "#ffffff" }, { rarity: ["#ffffff"] * 13 }, { resources: { "A b" => "#ffffff" } }, { name: "x" * 60 }]
    bad.each { |a| assert_raises(YamiMUD::ContentError, a.inspect) { T.check_theme!(:x, a) } }
    [{ terms: { nothing: "x" } }, { terms: { inventory: "" } }, { terms: "x" }, { channels: { chat: :nowhere } }, { channels: { "x y" => :trade } }, { emblem: "LONG" }, { logo: "http://x/y.png" }]
      .each { |a| assert_raises(YamiMUD::ContentError, a.inspect) { T.check_client!(a) } }
    assert_equal "Pack & Co", T.check_client!({ terms: { inventory: "{red}Pack{x} &\n Co" } })[:terms]["inventory"], "plain words"
  end

  def test_packs_and_configuration_reach_the_client
    root = tmpdir
    dir = File.join(root, "content", "stars")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "pack.rb"), <<~RUBY)
      channel "bazaar", description: "Buying and selling"
      web_theme :nebula, name: "Nebula", base: :science_fiction, colors: { accent: "#66ccff" }, default: true
      web_client title: "Stars of Kell", tagline: "Far from home", emblem: "SK", terms: { inventory: "Hold", party: "Crew" }, channels: { bazaar: :trade }
    RUBY
    cfg = build_config(root, "game" => { "content_packs" => ["stars"] }, "webclient" => { "terms" => { "map" => "Chart" }, "tagline" => "From the configuration" })
    e = YamiMUD::Engine.new(cfg)
    e.boot!
    w = e.webui.views.welcome
    assert_equal ["Stars of Kell", "stars-of-kell", "From the configuration", "SK", "nebula"], w.values_at("game", "key", "tagline", "emblem", "theme")
    assert_equal({ "inventory" => "Hold", "party" => "Crew", "map" => "Chart" }, w["terms"])
    assert_equal "trade", w["tabs"]["bazaar"]
    assert_equal ["system", "tells"], w["tabs"].values_at("adminnet", "tell")
    assert_equal [{ "accent" => "#66ccff" }], w["themes"].map { |t| t["colors"] }
    assert_nil w["logo"]
    refute_match(/password|token|secret|path/i, JSON.generate(w))
  ensure
    e&.request_shutdown("test", delay: 0)
    e&.shutdown! if e.respond_to?(:shutdown!)
  end

  def test_the_logo_goes_with_the_engines_name_only
    view = lambda do |title, emblem = nil|
      config = { "webclient.title" => title, "webclient.emblem" => emblem, "server.name" => "YamiMUD" }
      YamiMUD::WebUI::StateView.new(Struct.new(:config, :content).new(config, Class.new { def all(_) = [] }.new)).logo
    end
    assert_equal "full", view.(nil)
    assert_equal "mark", view.("YamiMUD II")
    assert_nil view.("Yamimudland")
    assert_nil view.("Stars of Kell")
    assert_nil view.("YamiMUD", "SK")
  end

  def test_the_bundled_presentation_is_neutral
    files = Dir[File.join(YamiMUD::ROOT, "public/client/**/*"), File.join(YamiMUD::ROOT, "lib/yamimud/webui/*.rb")].select { |f| File.file?(f) && !f.end_with?(".woff") }
    files.each { |f| refute_match(/ashen|dominion/i, File.read(f, encoding: "UTF-8"), f) }
  end
end
