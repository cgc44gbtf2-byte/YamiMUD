# frozen_string_literal: true

require_relative "../test_helper"

# (1.2.0) What a later pack may say of an earlier one's world, skills and
# pages: map_sketch (where rooms are drawn, and no more), help_details in its
# own words, prerequisites taken away.
class TestMapSketch < Minitest::Test
  PACK = <<~'RUBY'
    map_sketch :sanctum, hall: [0, 0], library: [4, 0], garden: [0, -2]
    help_details :command, look: "A look in this game's words."
    help_details :skill, parrying: "Parrying in this game's words."
    configure_rpg_skill(:swordsmanship) { prereq :weapon_mastery, nil }
  RUBY

  def boot(pack = PACK)
    root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), root)
    FileUtils.mkdir_p(File.join(root, "content", "later"))
    File.write(File.join(root, "content", "later", "pack.rb"), pack)
    @engine = YamiMUD::Engine.new(build_config(root, "game" => { "content_packs" => %w[example rpg resources equipment combat skills skill_combat later], "start_room" => "sanctum:hall" }))
    @engine.boot!
  end

  def teardown
    @engine&.shutdown!
    super
  end

  def test_a_sketch_is_for_maps_only
    boot
    world = @engine.world
    hall, library = %w[sanctum:hall sanctum:library].map { |id| world.room(id) }
    maps = @engine.mapping
    had = hall.coords
    assert_equal had || [0, 0, 0], maps.place_of(hall)
    hall.load_coords(nil)
    library.load_coords(nil)
    assert_equal [[0, 0, 0], [4, 0, 0]], [maps.place_of(hall), maps.place_of(library)]
    assert_nil hall.coords, "the world has no coordinates from it"
    refute hall.to_h.key?("coords"), "nor what is saved"
    library.load_coords([9, 9, 1])
    assert_equal [9, 9, 1], maps.place_of(library), "a room's own coordinates come first"
  end

  def test_a_wrong_sketch_is_refused_in_words
    ctx = YamiMUD::Content::PackContext.new("later", tmpdir, [])
    { { hall: [0, 0], library: [0, 0] } => /two rooms on 0, 0/, { hall: nil } => /no place for hall/, { hall: [1] } => /whole numbers/, {} => /needs/, 5 => /needs/ }.each do |rooms, why|
      e = assert_raises(YamiMUD::ContentError) { ctx.map_sketch(:sanctum, rooms) }
      assert_match(/map_sketch sanctum/, e.message)
      assert_match(why, e.message)
    end
  end

  def test_the_last_packs_words_and_requirements_count
    boot
    help = @engine.presentation.help
    assert_equal "Parrying in this game's words.", help.details(:skill, "parrying")
    assert_match(/this game's words/, help.entries["look"].details, "over the engine's own text too")
    refute_match(/this game/, help.details(:skill, "riding").to_s, "what it doesn't name stays")
    assert_empty Hash(@engine.rpg.defs.skill("swordsmanship").skill["prereqs"])
    assert @engine.rpg.defs.skill("swordsmanship").skill["practice"], "the rest of the skill stays"
  end
end
