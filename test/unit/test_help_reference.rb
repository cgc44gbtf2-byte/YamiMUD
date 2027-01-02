# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../bundled_support"

# (1.0.36) Help for every statistic, resource, skill, technique, state and
# passive: made from the definitions, for whoever reads it.
class TestHelpReference < Minitest::Test
  include BundledSupport

  def setup
    full_setup
    own_pack!(TEST_PACK + %(help_topic :thick_hide, "Hard to hurt. (+2 Durability)", title: "Thick Hide", reference: "passive"\n))
    full_boot(%w[bundledtest], { "combat" => { "mode" => "rounds", "basic_attacks" => true } })
    @me = prepare!(full_char("Yami"))
    @rpg.learn_skill(@me, "swordsmanship", force: true)
    @rpg.learn_technique(@me, "quick_slash", force: true)
    @ref = @engine.presentation.help.reference
  end

  def help(words, who: @me)
    s = FakeSession.new(who, "player")
    @engine.dispatcher.dispatch(s, words)
    ANSI.strip(s.lines.join("\n"))
  end

  def test_everything_has_a_page_with_no_internal_name_on_it
    f = Presentation::Format.plain(width: 60)
    d = @rpg.defs
    assert_equal d.techniques.size, @ref.all("technique").size
    # (1.0.37: but the bundled skills this game leaves out of play)
    assert_equal d.skills.keys.count { |id| d.skill_in_play?(id) }, @ref.all("skill").size
    assert_operator @ref.all("skill").size, :>=, 60
    assert_equal d.stats.values.count { |s| !s.skill? }, @ref.all("statistic").size
    assert_equal d.resources.size, @ref.all("resource").size
    assert_equal 1, @ref.all("passive").size, "a pack's own kind"
    @ref.kinds.each do |k|
      @ref.all(k).each do |h|
        page = ANSI.strip(@ref.page(f, h, @me))
        refute_match(/\b[a-z]+_[a-z_]+\b|\bad_|#<|\{@/, page, "#{k} #{h.name}")
        assert_operator page.strip.lines.size, :>=, 2, "#{k} #{h.name}"
        assert_includes page.downcase, h.name.downcase
        assert_same h.def, @ref.find("#{k} #{h.name}").find { |x| x.id == h.id }&.def, "found by its name: #{k} #{h.name}"
      end
    end
  end

  def test_every_technique_is_described
    assert_empty @rpg.defs.techniques.values.select { |t| t.description.to_s.strip.empty? }.map(&:id)
    assert_empty @rpg.defs.skills.map { |s| s.is_a?(Array) ? s.last : s }.select { |s| s.description.to_s.strip.empty? }.map(&:id)
  end

  def test_a_technique_in_full
    page = help("help quick slash")
    ["Swordsmanship", "Use: ", "2 stamina", "What it does", "Which statistics help", "You know it."].each { |x| assert_includes page, x }
    assert_match(/Hits for about \d+ to \d+ slashing damage/, page)
    assert_equal page, help("techniques quick slash")
    help("alias zap quick slash")
    assert_includes help("help zap"), "Quick Slash", "by their own word for it"
  end

  # The damage a page promises is what the fight's own rules give.
  def test_the_numbers_are_the_fights_own
    act = @ref.sample(@c.action_def("quick_slash"), @me)
    said = @ref.damage_of(act).sum { |x| x[:hi] }
    @world.place_character(@me, @world.room("arena:yard"))
    foe = @world.spawn("bundledtest:grimjaw", into: @me.room)
    top = 0.0
    @engine.events.subscribe(:combat_damage_calculated) { |e| (o = e[:outcome]) && o.act.defn.id == "quick_slash" && !o.crit && top = [top, Array(o.components).sum { |c| c["raw"].to_f }].max }
    help("kill grimjaw")
    240.times do
      help("quick slash")
      advance(0.5)
      @c.run_timeline
      [@me, foe].each { |x| @rpg.set_resource(x, :health, @rpg.resource_max(x, :health)) if x.world && @c.alive?(x) }
      @rpg.set_resource(@me, :stamina, 100)
    end
    assert_operator top, :>, 0, "it landed"
    assert_operator top, :<=, said * 1.1
    assert_operator top, :>=, said * 0.4
  end

  def test_statistics_skills_and_the_rest
    assert_match(/Yours:\s+\d+ \(rank/, help("help strength"))
    assert_match(/Comes back:.*a minute/, help("help health"))
    assert_match(/how many basic attacks you make each round/, help("help speed"), "the mode the configuration chose")
    page = help("help swordsmanship")
    assert_match(/This skill increases when you hit an opponent with a sword\./, page)
    assert_match(/Adept \(400\)\n    Sword parrying \(\+2 Reflexes\)\n(    .*\n)*    Crescent Strike/, page)
    assert_match(/can't: use heavy techniques/, help("help staggered"))
    assert_match(/\+2 Durability/, help("help thick hide"))
    assert_match(/Parrying/, help("help skill parrying"))
  end

  def test_a_topic_or_command_of_the_name_comes_first_and_says_so
    assert_match(/Also: help/, help("help parrying")) if @engine.presentation.help.find("parrying", "player")
    assert_match(/Quick Slash \(technique\)/, help("help search quick slash"))
    assert_match(/No help found/, help("help flibbertigibbet"))
  end
end
