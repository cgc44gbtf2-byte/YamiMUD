# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../companion_support"

# Room flags the systems read (0.29.0). Combat reads pvp and arena, the
# economy premises, companions their crafting stations. They weren't in the
# list of known flags, so the room editor refused them and validation
# warned (found by the content checker on the shipped packs).
class TestRoomFlags < Minitest::Test
  include CompanionSupport

  def test_the_systems_flags_are_known_and_a_builder_may_set_them
    cboot
    known = YamiMUD::Building::Validator.room_flags(@engine.content, @engine)
    %w[pvp arena safe premises workshop].each { |f| assert_includes known, f }
    field = YamiMUD::Building::Forms.room.find { |f| f.name == "flags" }
    ctx = Struct.new(:engine).new(@engine)
    room = croom("stable")
    field.set.(room, "+pvp +premises +workshop", ctx)
    assert(%w[pvp premises workshop].all? { |f| room.flag?(f) })
    assert_raises(YamiMUD::ValidationError) { field.set.(room, "+sparkly", ctx) }
  end
end
