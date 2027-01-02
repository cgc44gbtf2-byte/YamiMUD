# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../bundled_support"

# (1.1.2) Every page of help describes its subject in three lines or more on
# an ordinary screen (80 columns): commands, topics, statistics, resources,
# skills, techniques and combat states, the showcase's too.
class TestHelpDescriptions < Minitest::Test
  include BundledSupport

  WIDTH = 80

  def setup
    super
    full_setup
    own_pack!
    full_boot(%w[bundledtest showcase])
    @help = @engine.presentation.help
  end

  def lines(*texts)
    words = texts.map { |t| ANSI.strip(t.to_s) }.join(" ").split
    n = words.empty? ? 0 : 1
    at = 0
    words.each do |w|
      if at.positive? && at + 1 + w.length > WIDTH
        n += 1
        at = 0
      end
      at += w.length + (at.positive? ? 1 : 0)
    end
    n
  end

  def test_commands_and_topics
    short = @help.entries.values.reject do |e|
      lead = e.text.to_s.strip.start_with?(e.summary.to_s.strip) ? "" : e.summary
      lines(lead, e.details, e.text) >= 3
    end
    assert_empty short.map { |e| "#{e.kind} #{e.id}: #{lines(e.summary, e.details)}" }
  end

  def test_everything_a_character_is_made_of
    ref = @help.reference
    short = %w[statistic resource skill technique state].flat_map do |kind|
      ref.all(kind).reject do |h|
        text = h.def.respond_to?(:description) ? h.def.description : h.def["description"]
        lines(text, @help.details(kind, h.id)) >= 3
      end.map { |h| "#{kind} #{h.id}" }
    end
    assert_empty short
  end

  def test_the_page_shows_it
    me = full_char("Yami")
    prepare!(me)
    { "help buy" => /bought at once/, "help north" => /'exits' lists the ways/, "help skill parrying" => /You cannot parry arrows/,
      "help crescent strike" => /takes longer to prepare/, "help stunned" => /few seconds/, "help menu" => /only for you/,
      "help mine" => /better pick/, "help strength" => /heavy weapons need it/ }.each do |line, re|
      assert_match(re, type(me, line).gsub(/\s+/, " "), line)
    end
  end

  def test_the_words_are_found
    assert_includes @help.search("footprints", "player").map(&:id) + @help.reference.search("tracking").map(&:id), "tracking"
    assert_includes @help.search("tolls fee deposit", "player").map(&:id) + @help.search("freight", "player").map(&:id), "freight"
  end

  # No text left behind for a command that is no longer there.
  def test_no_text_without_its_page
    names = @engine.commands.all.map(&:name)
    assert_empty YamiMUD::Presentation::HelpDetails::COMMANDS.keys - names
  end
end
