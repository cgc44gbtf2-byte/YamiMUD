# frozen_string_literal: true

require "test_helper"
require "bundled_support"

# (1.0.19) The help itself: every command a topic names (in its commands
# table or its examples) exists, as a command or a technique shortcut; every
# topic reads cleanly at any width; the topic pages have their parts.
class TestHelpContent < Minitest::Test
  include YamiMUD
  include BundledSupport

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
    full_boot
    bad = []
    help.entries.each_value do |e|
      next if e.command?

      help.command_rows(e).each { |c, _| bad << "#{e.id} (commands): #{c}" unless typeable?(c) }
      help.example_rows(e).each { |c, _| bad << "#{e.id} (examples): #{c}" unless typeable?(c) }
    end
    assert_empty bad, "help names commands that don't exist"
  end

  def test_every_topic_reads_cleanly_at_any_width
    full_boot
    topics = help.entries.values.reject(&:command?)
    assert_operator topics.size, :>, 40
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

  def fmt_at(width)
    P::Format.new(P::Style.new(theme: P::Theme::DEFAULT, width: width, unicode: true, screen_reader: false, detail: "standard", page: 0))
  end

  P = YamiMUD::Presentation

  # (1.0.19) skills and techniques: one table each, the parts a player
  # needs, a card for one technique.
  def test_skills_and_techniques_screens
    full_boot
    c = prepare!(full_char("Reader"))
    @rpg.learn_skill(c, "swordsmanship", force: true)
    @rpg.learn_technique(c, "quick_slash", force: true)
    sk = type(c, "skills")
    assert_match(/Skills.*\d+ known/, sk)
    assert_equal 1, sk.scan(/Skill +Rank +Progress/).size, "the column header once"
    assert_match(/^  Swordsmanship +Novice/, sk)
    t = type(c, "techniques")
    assert_equal 1, t.scan(/Name +Key +Cost +Cooldown +Now/).size
    assert_match(/^  Quick Slash .*ready/, t)
    card = type(c, "techniques quick slash")
    assert_match(/── Quick Slash/, card)
    # (1.0.36: the help page of that name)
    assert_match(/You know it\./, card)
    assert_match(/autotech add quick slash makes your character use it automatically/, card)
    assert_match(/no technique called/, type(c, "techniques qqqq"))
  end
end
