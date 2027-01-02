# frozen_string_literal: true

require "test_helper"
require "bundled_support"

# (1.0.19) The character score sheet: what it shows comes from the systems
# that keep it; modes, sections and customization; packs' sections; any
# width; nothing changed by looking.
class TestScore < Minitest::Test
  include YamiMUD
  include BundledSupport

  P = YamiMUD::Presentation

  def setup
    super
    full_setup
  end

  def section(text, title)
    text[/^#{Regexp.escape(title)}\n(.*?)(?=\n\n|\z)/m, 1].to_s
  end

  def fmt_at(width, sr: false)
    P::Format.new(P::Style.new(theme: P::Theme::DEFAULT, width: width, unicode: true, screen_reader: sr, detail: "standard", page: 0))
  end

  def kael
    full_boot
    c = prepare!(full_char("Kael"))
    @rpg.learn_skill(c, "swordsmanship", force: true)
    @rpg.learn_technique(c, "quick_slash", force: true)
    c
  end

  def test_the_overview_is_read_from_the_systems_that_keep_it
    c = kael
    out = type(c, "score")
    assert_match(/\A── Character overview/, out)
    assert_match(/^Kael\n\nIdentity\n  Location/, out)
    stats = section(out, "Statistics")
    sheet = @rpg.sheet(c)
    assert_equal 8, sheet.size
    sheet.each { |r| assert_match(/#{Regexp.escape(r['name'])}\s+#{r['effective'].to_f.round}\b/, stats, r["name"]) }
    vit = section(out, "Vitals")
    @rpg.resource_sheet(c).each do |r|
      name = @rpg.defs.resource(r["id"]).name
      assert_match(%r{#{Regexp.escape(name)}\s+\S+ #{r['value'].round}/#{r['max'].round}}, vit, name)
    end
    assert_match(/Swordsmanship\s+Novice/, section(out, "Progression"))
    assert_match(/Techniques\s+\d+ known/, section(out, "Progression"))
    assert_match(/'score full' for everything/, out)
  end

  def test_modes_and_one_section
    c = kael
    compact = type(c, "score compact")
    assert_operator compact.lines.size, :<, type(c, "score").lines.size
    assert_match(/STR \d+ +SPD \d+/, compact)
    st = type(c, "score stats")
    assert_match(/\A── Statistics/, st)
    assert_match(/More: stats/, st)
    assert_match(/no score section called nonsense/, type(c, "score nonsense"))
    assert_match(/\A── Vitals/, type(c, "score vit"), "the start of a name is enough")
    # (1.0.20) one that fits two is named back, never guessed
    assert_match(/could be combat or companion/, type(c, "score com"))
    assert_match(/could be combat or companion/, type(c, "score customize hide com"))
    assert_empty @engine.presentation.score.prefs(c)["hidden"], "nothing hidden by an ambiguous name"
  end

  def test_customizing_and_keeping_it
    c = kael
    assert_match(/Progression is hidden/, type(c, "score customize hide progression"))
    refute_match(/^Progression$/, type(c, "score"))
    assert_match(/Statistics is now 1st/, type(c, "score customize move stats 1"))
    n = @engine.presentation.score.sections.size
    %W[0 -1 #{n + 1} 99].each do |bad|
      assert_match(/The place must be from 1 to #{n}\./, type(c, "score customize move stats #{bad}"), bad)
    end
    assert_equal "stats", @engine.presentation.score.prefs(c)["order"].first, "unchanged by the refusals"
    type(c, "score customize compact")
    assert_match(/STR \d+/, type(c, "score"))
    # kept with the character: through a save and load (a restart or copyover)
    p = @engine.presentation.score.prefs(Character.from_h(JSON.parse(JSON.generate(c.to_h))))
    assert_equal ["progression"], p["hidden"]
    assert_equal "stats", p["order"].first
    assert_equal "compact", p["mode"]
    assert_match(/back to its defaults/, type(c, "score reset"))
    assert_match(/^Progression$/, type(c, "score"))
  end

  def test_looking_changes_nothing
    c = kael
    before = JSON.generate(c.to_h)
    ["score", "score full", "score compact", "score detailed", "score stats", "score progression", "score equipment", "score economy"].each { |q| type(c, q) }
    assert_equal before, JSON.generate(c.to_h), "the character is as it was"
    assert_match(/Statistics of Kael/, type(c, "stats"))
  end

  def test_every_width_and_a_screen_reader
    c = kael
    sc = @engine.presentation.score
    [40, 60, 80, 120].each do |w|
      [:default, :full].each do |which|
        out = sc.sheet(c, fmt_at(w), which: which, api: @engine.api)
        out.lines.each { |l| assert_equal l.scan("{send:").size, l.scan("{/send}").size, "#{w}: #{l}" }
        long = ANSI.strip(out).lines.map(&:chomp).max_by(&:length)
        assert_operator long.length, :<=, w, "#{w}/#{which}: #{long}"
      end
    end
    sr = ANSI.strip(sc.sheet(c, fmt_at(80, sr: true), api: @engine.api))
    refute_match(/[─█░]/, sr, "no frames or bars for a screen reader")
    assert_match(/^Location: /, sr)
  end

  # A pack adds a section, adds rows to another, configures one, removes
  # one; a section that fails is left out, never the sheet.
  def test_packs_register_sections
    pack_dir = File.join(@root, "content", "scoretest")
    FileUtils.mkdir_p(pack_dir)
    File.write(File.join(pack_dir, "pack.rb"), <<~RUBY)
      score_section :deeds, title: "Deeds", priority: 15 do
        visible { |char, _api, _view| true }
        standard { |char, _api, _view| [["Dragons", "3"], ["Oath", char.name + "'s"]] }
        compact { |_c, _a, _v| ["3 dragons"] }
        detailed { |_c, _a, view| [["Dragons", "3 (the last at dawn)"], ["Mode", view.mode]] }
      end
      score_section :more_progress, extends: "progression" do
        standard { |_c, _a, _v| [["Feats", "7"]] }
      end
      score_section :broken, title: "Broken", priority: 16 do
        standard { |_c, _a, _v| raise "boom" }
      end
      score_section :hidden_one, title: "Hidden one", default: false do
        standard { |_c, _a, _v| [["Secret", "yes"]] }
      end
      score_section :progression, title: "Growth", priority: 3
      remove_score_section :stats
    RUBY
    full_boot(%w[scoretest])
    c = full_char("Kael")
    out = type(c, "score")
    assert_match(/^Deeds\n  Dragons\s+3\n  Oath\s+Kael's/, out)
    assert_match(/Feats\s+7/, section(out, "Growth"), "rows added to the engine's section")
    refute_match(/Broken/, out, "a failing section is left out")
    refute_match(/Hidden one/, out, "not shown unless chosen")
    assert_match(/Secret\s+yes/, type(c, "score full"))
    assert_operator out.index("Growth"), :<, out.index("Vitals"), "a pack renames and moves an engine section"
    refute_match(/^Statistics$/, type(c, "score full"), "and removes one")
    assert_match(/3 \(the last at dawn\)/, type(c, "score deeds"))
    assert_match(/3 dragons/, type(c, "score compact"))
  end

  # Systems that are off or missing leave their sections out.
  def test_a_game_without_most_systems
    root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), root)
    cfg = Config.deep_merge({ "game" => { "content_packs" => %w[example], "start_room" => "sanctum:hall" } }, {})
    @engine = Engine.new(build_config(root, cfg)).boot!
    c = Character.new(id: "c-wren", name: "Wren", account_name: "wren")
    @engine.world.place_character(c, @engine.world.room("sanctum:hall"))
    out = type(c, "score")
    assert_match(/\A── Character overview/, out)
    assert_match(/^Wren$/, out)
    assert_match(/Location\s+\S/, out)
    refute_match(/^(Vitals|Statistics|Progression)$/, out, "no such systems: no such sections")
    assert_match(/Nothing to show|Combat|Identity/, type(c, "score stats"))
  end
end
