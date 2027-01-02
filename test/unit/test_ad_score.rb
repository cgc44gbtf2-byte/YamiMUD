# frozen_string_literal: true

require "test_helper"
require "ashen_dominion_support"

# (1.0.19) The character score sheet: what it shows comes from the systems
# that keep it; modes, sections and customization; packs' sections; any
# width; nothing changed by looking. (1.0.21) Ashen Dominion's sheet is the
# character alone, in seven sections.
class TestADScore < Minitest::Test
  include YamiMUD
  include AshenDominionSupport

  P = YamiMUD::Presentation

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
  end

  def teardown
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    super
  end

  def type(c, line)
    sess = FakeSession.new(c, "player")
    @engine.dispatcher.dispatch(sess, line)
    ANSI.strip(sess.lines.join("\n"))
  end

  def section(text, title)
    text[/^#{Regexp.escape(title)}\n(.*?)(?=\n\n|\z)/m, 1].to_s
  end

  def fmt_at(width, sr: false)
    P::Format.new(P::Style.new(theme: P::Theme::DEFAULT, width: width, unicode: true, screen_reader: sr, detail: "standard", page: 0))
  end

  # Ashen Dominion's own modules live in its pack's scope
  def ad(name) = @engine.combat.defs.hooks.dig(:formulas, :damage).first.binding.eval(name)

  def kael
    ad_boot
    ad_char("Kael", profs: %w[swordsmanship healing])
  end

  def test_the_overview_is_read_from_the_systems_that_keep_it
    c = kael
    out = type(c, "score")
    assert_match(/\A── Character overview/, out)
    assert_match(/^Kael\n\nIdentity\n  Civilization\s+Iron Dominion\n  Reputation\s+Citizen \(150\)/, out,
                 "the name, then the civilization and the character's standing with it")
    assert_match(/Form\s+/, section(out, "Identity"))

    # the eight statistics, as 'stats' has them
    stats = section(out, "Statistics")
    sheet = @engine.rpg.sheet(c)
    assert_equal 8, sheet.size
    sheet.each do |r|
      v = r["effective"].to_f == r["effective"].to_f.round ? r["effective"].to_f.round.to_s : r["effective"].to_s
      assert_match(/#{Regexp.escape(r['name'])}\s+#{v}\b/, stats, r["name"])
    end
    # (1.0.21) natural value and the modifiers when they differ
    assert_match(/Strength\s+17 \S+ \(15 \+2\)/, stats)
    assert_match(/Speed\s+10 \S+(?! \()/, stats)
    refute_match(/Luck/i, out)

    # resources, as 'resources' has them (water and aether only under Survival)
    vit = section(out, "Vitals")
    @engine.rpg.resource_sheet(c).each do |r|
      name = @engine.rpg.defs.resource(r["id"]).name
      if %w[hydration aether_exposure].include?(r["id"].to_s)
        refute_match(/^  #{Regexp.escape(name)}\b/, vit, "#{name}: told once, by Survival")
      else
        assert_match(%r{#{Regexp.escape(name)}\s+\S+ #{r['value'].round}/#{r['max'].round}}, vit, name)
      end
    end

    # survival, as 'survival' works it out
    sv = section(out, "Survival")
    rep = ad("ADSurvival").report(c, @engine.api)
    assert_match(/Temperature\s+#{Regexp.escape(rep['temperature'].to_s)}°/, sv)
    assert_match(/Protection\s+heat #{rep['protection']['heat']}%\s+sand #{rep['protection']['sand']}%/, sv)
    assert_match(format("-%.1f/h", rep["hydration_decay"] * 3600), sv)

    # progression: skills by value, techniques, gifts, Legacy
    pr = section(out, "Progression")
    assert_match(/Swordsmanship\s+Novice/, pr)
    assert_match(/Techniques\s+\d+ known/, pr)
    assert_match(/Passives\s+\S/, pr)
    assert_match(/Legacy\s+\d+/, pr)

    # condition: combat status, injuries, encumbrance
    cond = section(out, "Character condition")
    assert_match(/Combat\s+not fighting/, cond)
    assert_match(/Injuries\s+none/, cond)
    assert_match(%r{Encumbrance\s+[\d.]+ / \d+}, cond)

    # equipment summary: ranks, set, heirloom; condition and load are elsewhere
    eq = section(out, "Equipment summary")
    heir = ad("ADShow").heirloom(c, @engine.api)
    assert_match(/Heirloom\s+#{Regexp.escape(ANSI.strip(heir.name).sub(/\A./, &:upcase))} \(lineage not yet begun\)/, eq)
    assert_match(/Armor rank\s+\S/, eq)
    assert_match(/Weapon rank\s+\S/, eq)
    assert_match(/Sets\s+Bastion Warplate/, eq)
    refute_match(/^  (Condition|Load|Weapons)\b/, eq, "left out by the section's options")
    assert_match(/'score full' for everything/, out)
  end

  SEVEN = ["Identity", "Vitals", "Statistics", "Survival", "Character condition", "Progression", "Equipment summary"].freeze

  # (1.0.21) the character alone: seven sections, in the full sheet too
  def test_the_sheet_is_the_character_alone
    c = kael
    %w[score score\ full score\ detailed score\ compact].each do |q|
      heads = type(c, q).scan(/^([A-Z][a-z]+(?: [a-z]+)?)$/).flatten - ["Kael"]
      assert_equal SEVEN, heads, q
    end
    full = type(c, "score full")
    ["Companions, mounts and vehicles", "Combat", "Reputation", "Money", "Property", "Homestead", "Heirloom", "Civilization"].each do |t|
      refute_match(/^#{t}$/, full, "#{t}: not on the sheet")
    end
    refute_match(/bulwark hound|drams|Homestead/i, full, "no companion, money or homestead")
    # a removed section says where it went; its own command still answers
    { "companion" => "companions", "economy" => "wallet", "reputation" => "reputation", "property" => "property" }.each do |id, cmd|
      assert_match(/is not on the score sheet in this game: see '#{cmd}'\./, type(c, "score #{id}"), id)
      assert_match(/is not on the score sheet in this game/, type(c, "score customize show #{id}"), id)
    end
    assert_match(/no score section called homestead/, type(c, "score homestead"))
    # in detail too: no standing with other civilizations, no worn items or their condition
    %w[score\ detailed score\ identity score\ equipment score\ full].each do |q|
      out = type(c, q)
      refute_match(/Veiled Covenant|Meridian Collective|Dune Reavers/, out, "#{q}: standing with others is 'reputation'")
      refute_match(/dustcloak|\d+%$/, section(out, "Equipment summary").then { |e| e.empty? ? out[/── Equipment summary.*?(?=More:|\z)/m].to_s : e },
                   "#{q}: each item and its condition is 'equipment'")
    end
    assert_match(/dustcloak/, type(c, "equipment"), "still in its own command")
    assert_match(/bulwark hound/, type(c, "companions"))
    assert_match(/You have \d+ drams/, type(c, "wallet"))
    assert_match(/Iron Dominion\s+150\s+Citizen/, type(c, "reputation"))
    assert_match(/Lineage\s+not yet begun/, type(c, "heirloom"))
    assert_match(/Chapter 15: Directions to Your Settlement/, type(c, "handbook 15"))
    assert_match(/Kael of the Iron Dominion/, type(c, "origin"))
    assert_match(/Survival\n  Air/, type(c, "survival"))
    list = type(c, "score customize")
    assert_equal 7, list.scan(/^\s+\d+\.\s/).size
    refute_match(/companion|economy|homestead/, list)
  end

  # (1.0.21) choices saved before 1.0.21 that name sections now gone
  def test_old_choices_naming_removed_sections
    c = kael
    sc = @engine.presentation.score
    old = { "hidden" => %w[companion survival], "shown" => %w[economy homestead heirloom civilization],
            "order" => %w[companion identity homestead vitals stats combat survival progression equipment reputation], "mode" => "standard" }
    c.set_setting(P::Score::SETTING, old)
    out = type(c, "score")
    assert_equal SEVEN - ["Survival"], out.scan(/^([A-Z][a-z]+(?: [a-z]+)?)$/).flatten - ["Kael"], "unknown names are passed over"
    assert_equal SEVEN, type(c, "score full").scan(/^([A-Z][a-z]+(?: [a-z]+)?)$/).flatten - ["Kael"], "the full sheet shows a hidden one too"
    assert_equal old, c.setting(P::Score::SETTING), "looking writes nothing"
    assert_match(/Survival is shown/, type(c, "score customize show survival"))
    p = sc.prefs(c)
    assert_empty p["hidden"], "tidied when next changed"
    assert_empty p["shown"]
    refute_includes p["order"], "companion"
    refute_includes p["order"], "homestead"
    assert_match(/Statistics is now 1st/, type(c, "score customize move stats 1"))
    assert_equal "stats", sc.ordered(sc.prefs(c)).first.id
    assert_match(/back to its defaults/, type(c, "score reset"))
    assert_equal SEVEN, type(c, "score").scan(/^([A-Z][a-z]+(?: [a-z]+)?)$/).flatten - ["Kael"]
  end

  def test_modes_full_and_one_section
    c = kael
    compact = type(c, "score compact")
    assert_operator compact.lines.size, :<, type(c, "score").lines.size
    assert_match(/STR \d+ +SPD \d+/, compact)
    st = type(c, "score stats")
    assert_match(/\A── Statistics/, st)
    assert_match(/Strength\s+\d+ .*\(natural \d+, \+2\)\n\s+\+2 from the Kharn Greatblade/, st, "where a change comes from")
    assert_match(/More: stats/, st)
    sv = type(c, "score survival")
    # (the weather is the world's own: whatever it is, the sheet agrees with 'survival')
    blind = ad("ADSurvival").report(c, @engine.api)["sandblind"]
    assert_match(blind ? /Visibility\s+you can barely see/ : /Visibility\s+clear/, sv, "the detailed view says more")
    assert_match(/no score section called nonsense/, type(c, "score nonsense"))
    assert_match(/\A── Character condition/, type(c, "score cond"), "the start of a name is enough")
    assert_match(/More: affects/, type(c, "score condition"))
    # (1.0.20) one that fits two is named back, never guessed
    assert_match(/'s' could be stats or survival: give more of the name/, type(c, "score s"))
    assert_match(/could be stats or survival/, type(c, "score customize hide s"))
    assert_empty @engine.presentation.score.prefs(c)["hidden"], "nothing hidden by an ambiguous name"
  end

  def test_customizing_and_keeping_it
    c = kael
    assert_match(/Survival is hidden/, type(c, "score customize hide survival"))
    refute_match(/^Survival$/, type(c, "score"))
    assert_match(/Character condition is now 2nd/, type(c, "score customize move condition 2"))
    # (1.0.20) a place outside the sheet is refused, and nothing moves
    n = @engine.presentation.score.sections.size
    %W[0 -1 #{n + 1} 99].each do |bad|
      assert_match(/The place must be from 1 to #{n}\./, type(c, "score customize move condition #{bad}"), bad)
    end
    assert_equal 7, n
    assert_equal "condition", @engine.presentation.score.prefs(c)["order"][1], "unchanged by the refusals"
    assert_match(/Vitals is now #{n}(st|nd|rd|th) /, type(c, "score customize move vitals #{n}"), "the last place, as reported")
    type(c, "score customize move vitals 3")
    order = type(c, "score").scan(/^(Identity|Character condition|Vitals)$/).flatten
    assert_equal ["Identity", "Character condition", "Vitals"], order
    assert_match(/'score' now shows the compact sheet/, type(c, "score customize compact"))
    assert_match(/STR \d+/, type(c, "score"))
    list = type(c, "score customize")
    assert_match(/compact mode/, list)
    assert_match(/survival\s+Survival\s+hidden/, list)

    # kept with the character: through a save and load (a restart or copyover)
    back = Character.from_h(JSON.parse(JSON.generate(c.to_h)))
    p = @engine.presentation.score.prefs(back)
    assert_equal ["survival"], p["hidden"]
    assert_equal "condition", p["order"][1]
    assert_equal "compact", p["mode"]

    assert_match(/back to its defaults/, type(c, "score reset"))
    assert_match(/^Survival$/, type(c, "score"))
    assert_equal SEVEN, type(c, "score").scan(/^([A-Z][a-z]+(?: [a-z]+)?)$/).flatten - ["Kael"]
  end

  def test_looking_changes_nothing
    c = kael
    # (1.0.26) a character made before: a newcomer's guide ticks off "look
    # over your statistics", and a hint heard is noted
    c["ad_guide"] = c["ad_assist"] = nil
    before = JSON.generate(c.to_h)
    res = @engine.rpg.resource_sheet(c).map { |r| [r["id"], r["value"]] }
    %w[score score\ full score\ compact score\ stats score\ survival score\ condition score\ progression score\ equipment
       score\ detailed score\ identity score\ companion score\ reputation score\ economy score\ property score\ homestead score\ heirloom].each { |q| type(c, q) }
    assert_equal before, JSON.generate(c.to_h), "the character is as it was"
    assert_equal res, @engine.rpg.resource_sheet(c).map { |r| [r["id"], r["value"]] }
    # the other commands still answer as before
    assert_match(/Statistics of Kael/, type(c, "stats"))
    assert_match(/Survival\n  Air/, type(c, "survival"))
    assert_match(/Kael of the Iron Dominion/, type(c, "origin"))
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
    assert_match(/^Civilization: Iron Dominion/, sr)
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
    ad_boot({ "game" => { "content_packs" => AD_PACKS + %w[scoretest] } })
    c = ad_char("Kael", profs: %w[swordsmanship healing])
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
