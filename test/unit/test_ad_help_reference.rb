# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../ashen_dominion_support"

# (1.0.36) Help for every statistic, resource, skill, technique, state and
# passive: made from the definitions, for whoever reads it.
class TestADHelpReference < Minitest::Test
  include AshenDominionSupport

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(ROOT, "content"), @root)
    @t = 0
    ad_boot
    @me = prepare!(ad_char("Yami", profs: %w[swordsmanship heavy_weapons]))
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
    assert_operator @ref.all("passive").size, :>=, 40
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

  def test_every_skill_and_state_is_described
    empty = @rpg.defs.skills.values.select { |s| s.description.to_s.strip.empty? }.map(&:id)
    assert_empty empty
    assert_empty @c.defs.all(:state).values.select { |s| s["description"].to_s.strip.empty? }.map(&:id)
    assert_empty @rpg.defs.techniques.values.select { |t| t.description.to_s.strip.empty? }.map(&:id)
  end

  def test_a_technique_in_full
    page = help("help riving cut")
    ["Swordsmanship Novice", "A committed overhead cut", "Use: rc [target]", "wait 5 seconds before you use it again", "4 stamina", "a round to recover",
     "a sword in hand", "Strength adds to the damage", "What each rank adds", "APPRENTICE (200)", "You know it."].each { |x| assert_includes page, x }
    assert_match(/Hits for about \d+ to \d+ slashing damage/, page)
    assert_equal page, help("help rc"), "by its shortcut"
    assert_equal page, help("techniques riving cut")
    assert_match(/bleeding for 8 seconds/, help("help bleeding line"), "what scripts do for it")
    help("alias zap riving cut")
    assert_includes help("help zap"), "Riving Cut"
  end

  # The damage a page promises is what the fight's own rules give.
  def test_the_numbers_are_the_fights_own
    act = @ref.sample(@c.action_def("ad_riving_cut"), @me)
    said = @ref.damage_of(act).sum { |x| x[:hi] }
    @world.place_character(@me, @world.room("ad_wastes:old_highway"))
    foe = @world.spawn("ad_catalog:ashmaw", into: @me.room)
    top = 0.0
    @engine.events.subscribe(:combat_damage_calculated) { |e| (o = e[:outcome]) && o.act.defn.id == "ad_riving_cut" && !o.crit && top = [top, Array(o.components).sum { |c| c["raw"].to_f }].max }
    help("kill ashmaw")
    240.times do
      help("riving cut")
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
    assert_match(/how many basic attacks you make each round/, help("help speed"))
    assert_match(/Yours:\s+\d+ \(rank/, help("help strength"))
    assert_match(/Comes back:.*a minute/, help("help health"))
    page = help("help swordsmanship")
    assert_match(/This skill increases when you hit an opponent with a sword/, page)
    assert_match(/Grandmaster \(1000\)\s+Last Cut of Kharn/, page)
    assert_match(/heavy/, help("help staggered"))
    assert_match(/\+2 Durability/, help("help thick hide"))
    assert_match(/Healing/, help("help proficiency healing"))
  end

  def test_a_topic_or_command_of_the_name_comes_first_and_says_so
    assert_match(/Also: help/, help("help parrying")) if @engine.presentation.help.find("parrying", "player")
    assert_match(/Riving Cut \(technique\)/, help("help search riving"))
    assert_match(/No help found/, help("help flibbertigibbet"))
  end
end
