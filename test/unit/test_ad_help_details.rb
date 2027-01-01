# frozen_string_literal: true

require_relative "../test_helper"
require "ashen_dominion_support"

# (1.2.0) The game's help pages say what the engine's do: what the subject is
# in three lines or more, in this world's words (data/help_details.yml), and
# nothing of the engine's example areas.
class TestADHelpDetails < Minitest::Test
  include AshenDominionSupport

  def setup
    super
    ad_boot
    @help = @engine.presentation.help
    @texts = ad_data("help_details")
  end

  def mod(name) = @engine.combat.defs.hooks.dig(:formulas, :damage).first.binding.eval(name)

  def lines(*texts)
    words = texts.map { |t| ANSI.strip(t.to_s) }.join(" ").split
    words.each_with_object([0]) { |w, l| l[-1] + w.length + 1 > 81 ? l << (w.length + 1) : l[-1] += w.length + 1 }.size
  end

  def test_every_page_describes_its_subject
    short = @help.entries.values.reject { |e| lines(e.text.to_s.strip.start_with?(e.summary.to_s.strip) ? "" : e.summary, e.details, e.text) >= 3 }
    assert_empty short.map { |e| "#{e.kind} #{e.id}" }
    short = %w[statistic resource skill state].flat_map do |kind|
      @help.reference.all(kind).reject { |h| lines(h.def.respond_to?(:description) ? h.def.description : h.def["description"], @help.details(kind, h.id)) >= 3 }.map { |h| "#{kind} #{h.id}" }
    end
    assert_empty short
  end

  def test_each_text_has_a_page_and_is_the_one_shown
    @texts.each do |kind, pages|
      pages.each do |id, text|
        known = kind == "command" ? @engine.commands.lookup_exact(id, "admin") : @help.reference.all(kind).find { |h| h.id == id }
        assert known, "#{kind} #{id} is nothing in this game"
        assert_equal text, @help.details(kind, id), "the game's words come before an engine pack's"
      end
    end
    profs = mod("ADLib::PROFS").keys.map { |p| mod("ADLib").skill_of(p).to_s }
    assert_empty profs - @texts["skill"].keys, "every proficiency in this game's words"
  end

  # Names of the engine's example world, where nobody here can go, and of its skills.
  ELSEWHERE = /hermit|Mountain Path|Village swordsman|Guard captain|Travelling swordsman|physician|Study of the Training|Elemental Magic|Fire Manipulation|Lightning Manipulation/i
  def test_nothing_sends_players_to_another_world
    f = Presentation::Format.plain(width: 80)
    me = ad_char("Reader")
    %w[skill technique resource state].each do |kind|
      @help.reference.all(kind).each { |h| refute_match(ELSEWHERE, ANSI.strip(@help.reference.page(f, h, me)), "#{kind} #{h.name}") }
    end
  end

  # What the texts quote can be typed.
  def test_commands_in_the_texts_exist
    @texts.values.flat_map(&:values).join(" ").scan(/'([a-z]+)[^']*'/).flatten.uniq.each do |w|
      assert @engine.commands.lookup_exact(w, "admin") || @help.reference.find(w).any?, "'#{w}'"
    end
  end

  # Fire, ice, lightning and stone could be had at creation only: they asked
  # for a skill nobody here teaches.
  def test_every_proficiency_can_be_learned_from_somebody_here
    d = @rpg.defs
    here = d.trainers.values
    assert(here.all? { |t| t.npcs.all? { |n| n.start_with?("ad_") } }, "the engine's example trainers are not in this world")
    taught = here.flat_map { |t| t.skills.keys }.uniq
    mod("ADLib::PROFS").each_key do |p|
      s = d.skill(mod("ADLib").skill_of(p))
      assert_includes taught, s.id
      assert_empty Hash(s.skill["prereqs"]).keys - taught, "#{s.name} asks for what nobody teaches"
    end
    c = ad_char("Latecomer", civ: "veiled_covenant", profs: %w[stealth swordsmanship])
    ADVANCED_STATS.each { |x| @rpg.set_base(c, x.to_sym, 22) }
    @engine.economy.issue(to: c, cur: "drams", amount: 500, source: "test", op: "t:1")
    @world.place_character(c, @world.room("ad_hollowmere:archive_of_embers"))
    %w[pyrokinesis cryokinesis electrokinesis geokinesis].each do |w|
      s = FakeSession.new(c, "player")
      @engine.dispatcher.dispatch(s, "train #{w}")
      assert_match(/is now/, ANSI.strip(s.lines.join("\n")), w)
    end
  end
end
