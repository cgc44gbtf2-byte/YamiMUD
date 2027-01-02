# frozen_string_literal: true

require "test_helper"
require "ashen_dominion_support"

# (1.0.19) The help itself: every command a topic names (in its commands
# table or its examples) exists, as a command or a technique shortcut; every
# topic reads cleanly at any width; the topic pages have their parts.
class TestADHelpContent < Minitest::Test
  include YamiMUD
  include AshenDominionSupport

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

  def help = @engine.presentation.help

  # The words a reader would type first: a command, its alias or
  # abbreviation, or a technique shortcut. Placeholders (<shortcut>) stand
  # for any.
  def typeable?(line)
    w = line.to_s.strip.split.first.to_s.downcase
    return true if w.empty? || w.start_with?("<") || !w.match?(/\A[a-z]/) # a placeholder, or an emote or say shorthand (':nods')

    @engine.commands.lookup(w, "owner") || @engine.shortcuts.table.key?(w)
  end

  def test_every_command_a_topic_names_exists
    ad_boot
    bad = []
    help.entries.each_value do |e|
      next if e.command?

      help.command_rows(e).each { |c, _| bad << "#{e.id} (commands): #{c}" unless typeable?(c) }
      help.example_rows(e).each { |c, _| bad << "#{e.id} (examples): #{c}" unless typeable?(c) }
    end
    assert_empty bad, "help names commands that don't exist"
  end

  def test_every_topic_reads_cleanly_at_any_width
    ad_boot
    topics = help.entries.values.reject(&:command?)
    assert_operator topics.size, :>, 60
    [40, 80, 120].each do |w|
      f = fmt_at(w)
      topics.each do |e|
        out = help.page(f, e.id, "owner")
        plain = ANSI.strip(out)
        long = plain.lines.map(&:chomp).max_by(&:length).to_s
        assert_operator long.length, :<=, w, "#{e.id} at #{w}: #{long}"
        out.lines.each { |l| assert_equal l.scan("{send:").size, l.scan("{/send}").size, "#{e.id} at #{w}" }
        refute_match(/^Aliases:/, plain, "#{e.id}: no alias line on a topic")
      end
    end
  end

  # Ashen Dominion's topics: each has a summary, commands and examples
  # that say what they do.
  def test_ashen_dominion_topics_have_their_parts
    ad_boot
    ad = help.entries.values.select { |e| e.category.to_s == "ashen_dominion" && !e.command? }
    assert_operator ad.size, :>=, 19
    ad.each do |e|
      refute_empty e.summary.to_s, e.id
      assert_operator help.command_rows(e).size, :>=, 1, "#{e.id}: a commands table"
      ex = help.example_rows(e)
      assert_operator ex.size, :>=, 1, "#{e.id}: examples"
      ex.each { |c, n| refute_empty n, "#{e.id}: '#{c}' says what it does" }
    end
    page = ANSI.strip(help.page(fmt_at(80), "autotech", "player"))
    assert_match(/\A── Automatic techniques/, page, "the title as written, not in capitals")
    assert_match(/^Commands\n  autotech +your list/, page)
    assert_match(/^Examples\n  > autotech add riving cut +Riving Cut first/, page)
    refute_match(/Usage: autotech/, page, "the command's usage isn't repeated under its own table")
  end

  def fmt_at(width)
    P::Format.new(P::Style.new(theme: P::Theme::DEFAULT, width: width, unicode: true, screen_reader: false, detail: "standard", page: 0))
  end

  P = YamiMUD::Presentation

  def type(c, line)
    sess = FakeSession.new(c, "player")
    @engine.dispatcher.dispatch(sess, line)
    ANSI.strip(sess.lines.join("\n"))
  end

  # (1.0.19) skills and techniques: one table each, the parts a player
  # needs, a card for one technique.
  def test_skills_and_techniques_screens
    ad_boot
    c = ad_char("Reader", profs: %w[swordsmanship healing])
    sk = type(c, "skills")
    assert_match(/Skills.*\d+ known/, sk)
    assert_equal 1, sk.scan(/Skill +Rank +Progress/).size, "the column header once"
    assert_match(/^  Swordsmanship +Novice +\S+ 120\/1000/, sk)

    t = type(c, "techniques")
    assert_equal 1, t.scan(/Name +Key +Cost +Cooldown +Now/).size
    assert_match(/^  Riving Cut +rc +4 stamina +5s +ready/, t, "shortcut, cost, cooldown, ready")
    assert_match(/^Can learn now\n  Soothing Light +Healing +from a trainer/, t)
    refute_match(/only as the game gives it/, t, "what can't be learned isn't offered")
    assert_match(/'techniques all' for \d+ more/, t)
    assert_match(/Given by the game/, type(c, "techniques all"))

    card = type(c, "techniques riving cut")
    assert_match(/── Riving Cut/, card)
    # (1.0.36: the help page of that name)
    assert_match(/Use: rc \[target\]  \(wait 5 seconds before you use it again\)/, card)
    assert_match(/Costs: +4 stamina/, card)
    assert_match(/You know it\./, card)
    assert_match(/autotech add riving cut makes your character use it automatically in fights/, card)
    learn = type(c, "techniques edge discipline")
    assert_match(/You can learn it now: from a trainer/, learn)
    assert_match(/train edge discipline/, learn)
    assert_match(/could be/, type(c, "techniques s"), "a name that fits several: named back")
    assert_match(/no technique called/, type(c, "techniques qqqq"))
    assert_match(/Healing/, type(c, "abilities"))
  end
end

