# frozen_string_literal: true

require_relative "../test_helper"
require "ashen_dominion_support"

# Lines at the client's own width (1.0.30): a phone client that cuts long
# lines in the middle of a word gets whole words; a client whose width isn't
# known wraps for itself, as before.
class TestLineWidth < Minitest::Test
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
end
