# frozen_string_literal: true

require "test_helper"
require "ashen_dominion_support"

# (1.0.27) The whole game in one go, for a server about to install this
# release (test/deployment_tests.txt): every pack of the bundled universe
# loads, a character is made, plays, is saved, and is the same after a
# copyover.
class TestADReleaseSmoke < Minitest::Test
  include YamiMUD
  include AshenDominionSupport

  def test_the_bundled_universe_boots_plays_saves_and_restarts
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    ad_boot
    assert_operator @world.rooms.size, :>, 100
    c = ad_char("Kael")
    s = FakeSession.new(c, "player")
    %w[look score inventory equipment].each { |l| @engine.dispatcher.dispatch(s, l) }
    refute_match(/went wrong/i, s.lines.join("\n"))
    n = c.contents.size
    room = c.room.id
    ad_restart(hot: true)
    c = ad_load("Kael")
    assert_equal n, c.contents.size
    assert_equal room, c.room.id
  end
end
