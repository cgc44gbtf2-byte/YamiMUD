# frozen_string_literal: true

require_relative "../test_helper"
require "ashen_dominion_support"

# Lines at the client's own width (1.0.30): a phone client that cuts long
# lines in the middle of a word gets whole words; a client whose width isn't
# known wraps for itself, as before.
class TestADLineWidth < Minitest::Test
  include AshenDominionSupport

  Proto = Struct.new(:width) do
    def utf8? = true
    def screen_reader? = false
  end

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(ROOT, "content"), @root)
    @t = 0
    ad_boot
    @c1 = ad_char("Reader")
    @world.place_character(@c1, @world.room("ad_kharn:muster_yard"))
  end

  def teardown
    @engine&.shutdown!
    super
  end

  def look(width)
    proto = Proto.new(width)
    @c1.session.define_singleton_method(:protocols) { proto }
    @c1.session.define_singleton_method(:connection) { nil }
    ANSI.strip(Commands::Views.room(@c1.room, @c1, engine: @engine))
  end

  def test_a_room_fits_a_client_that_says_how_wide_it_is
    text = @c1.room.description
    assert_operator text.size, :>, 80
    [40, 76].each do |w|
      out = look(w)
      assert_operator out.lines.map { |l| l.chomp.size }.max, :<=, w
      assert_includes out.gsub(/\s+/, " "), text.gsub(/\s+/, " "), "every word whole"
    end
    assert_includes look(nil), text, "one long line for the client to wrap"
  end

  def test_the_message_of_the_day_is_skipped_once_for_a_new_character
    s = Session.allocate
    refute s.take_motd_skip
    s.skip_motd!
    assert s.take_motd_skip
    refute s.take_motd_skip
  end

  # -- character creation (1.0.31) -----------------------------------------------------------------

  # A session on a screen this wide (nil: the client doesn't say).
  def screen(width)
    s = @c1.session
    proto = Proto.new(width)
    s.define_singleton_method(:protocols) { proto }
    s.define_singleton_method(:connection) { nil }
    e = @engine
    s.define_singleton_method(:engine) { e }
    s
  end

  STEPS = %w[ad_civilization ad_proficiencies ad_statistics ad_companion ad_heirloom ad_confirm].freeze

  # Every screen of the creation, answered as a player would.
  def creation(width)
    s = screen(width)
    char = Character.new(id: "c_new#{width}", name: "Newcomer", account_name: "newcomer")
    asker = Session::Handlers::CharacterCreation.new
    steps = STEPS.map { |id| @engine.content.get(:chargen_step, id) }
    asker.instance_variable_set(:@steps, steps)
    asker.instance_variable_set(:@char, char)
    asker.instance_variable_set(:@step, :steps)
    answers = ["1", "powered armor operation, tracking, desert survival, stealth", "auto", "1", "1", "yes"]
    steps.each_with_index.to_h do |d, i|
      asker.instance_variable_set(:@index, i)
      text = ANSI.strip(asker.prompt(s))
      assert_equal true, d.call(:handle, s, char, answers[i]), d.id.to_s
      [d.id.to_s, text]
    end
  end

  def test_every_creation_screen_fits_and_stays_in_shape
    [40, 50, 60, 76, 100].each do |w|
      creation(w).each do |step, text|
        lines = text.split("\n")
        long = lines.select { |l| l.size > w }
        assert_empty long, "#{step} at #{w}"
        assert_equal 1, lines.count { |l| l.match?(/\A\s*-+\z/) }, "#{step} at #{w}: one rule, in one piece"
        # (nothing at the margin goes on under an indent)
        lines.each_cons(2) do |a, b|
          refute(a.match?(/\A[A-Z]/) && b.match?(/\A  ?[a-z]/) && a.size > w - 12 && step != "ad_statistics", "#{step} at #{w}: #{a.inspect}, #{b.inspect}")
        end
      end
    end
  end

  def test_the_proficiency_menu_keeps_its_columns
    names = ->(t) { t.scan(/(\d+)\. ([A-Z][A-Za-z ]+?)\*?(?= {2,}| ?\n|\z)/).to_h }
    wide = creation(76)["ad_proficiencies"]
    narrow = creation(50)["ad_proficiencies"]
    assert_equal 58, names.(wide).size
    assert_equal names.(wide), names.(narrow)
    second = wide.lines.filter_map { |l| l.match?(/\A +\d+\. .*\d+\. /) && l.rindex(/[ \d]\d\. /) }
    assert_equal 1, second.uniq.size, "the second column lines up"
    refute(narrow.lines.any? { |l| l.scan(/\d+\. /).size > 1 }, "one to a line where two don't fit")
  end

  def test_a_value_stays_with_its_name
    [40, 50, 76].each do |w|
      text = creation(w).values_at("ad_statistics", "ad_confirm").join("\n")
      refute_match(/^\s*\d+,?\s*$/, text)
      refute_match(/(strength|speed|perception|intelligence|control|output)$\n\s*\d/, text)
    end
  end

  def test_without_a_width_the_screens_are_for_75_columns
    text = creation(nil)
    assert_includes text["ad_civilization"], "-" * 60
    %w[ad_proficiencies ad_statistics].each { |s| assert_operator text[s].lines.map { |l| l.chomp.size }.max, :<=, 75, s }
  end
end
