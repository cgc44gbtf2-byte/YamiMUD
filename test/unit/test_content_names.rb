# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../bundled_support"

# (1.0.11) Names several content packs define (Content::Names): each
# pack's own in its areas, choices elsewhere, explicit namespaced ids,
# never a silent pick across packs; validation and the Studio list them.
# The defect: "build plan watch tower" planned the
# bundled construction pack's timber tower instead of the game's own.
class TestContentNames < Minitest::Test
  include BundledSupport

  N = YamiMUD::Content::Names

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
  end

  def bp = @engine.construction.defs

  def test_the_resolver_by_itself
    defs = { "watch_tower" => { "id" => "watch_tower", "name" => "Watch Tower" },
             "my_watch_tower" => { "id" => "my_watch_tower", "name" => "Watch Tower" },
             "wall" => { "id" => "wall", "name" => "Wall" }, "wallow" => { "id" => "wallow", "name" => "Wallow" } }
    origins = { "watch_tower" => "construction", "my_watch_tower" => "mygame", "wall" => "construction", "wallow" => "construction" }
    pick = ->(w) { N.pick(defs, w, origins: origins)&.fetch("id") }
    assert_equal "my_watch_tower", pick.("my_watch_tower"), "an exact id"
    assert_equal "watch_tower", pick.("construction:watch tower"), "a namespaced name"
    assert_equal "my_watch_tower", pick.("mygame:watch_tower"), "a namespaced id"
    err = assert_raises(N::Ambiguous) { pick.("watch tower") }
    assert_match(/could be Watch Tower \(construction:watch_tower\) or Watch Tower \(mygame:my_watch_tower\)/, err.message)
    assert_equal 2, err.choices.size
    assert_equal "my_watch_tower", N.with_context("mygame") { pick.("watch tower") }, "the pack of the place"
    assert_equal "watch_tower", N.with_context("construction") { pick.("watch") }
    assert_raises(N::Ambiguous) { N.with_context("example") { pick.("watch tower") } }
    assert_equal "wall", pick.("wall"), "one pack: as before"
    assert_equal "wall", pick.("wal"), "one pack's prefixes: as before (its first)"
    assert_nil pick.("moat")
    assert_nil N.context, "the context is per call"
  end

  # A game of the test's own with a tower and a technique named as bundled ones are.
  def boot_mygame
    own_pack!
    src = File.read(File.join(YamiMUD::ROOT, "content", "construction", "pack.rb"))
    tower = src[/^construction_blueprint :watch_tower,.*?(?=^construction_blueprint|^\S*#)/m]
    steady = File.read(File.join(YamiMUD::ROOT, "content", "skills", "pack.rb"))[/^skill_technique :steady_hands,.*?(?=^\S)/m]
    pack("mygame", tower.sub(":watch_tower", ":my_watch_tower") + steady.sub(":steady_hands", ":my_steady_hands"))
    area = { "format" => 2, "key" => "mygame", "name" => "My game", "builders" => [], "reset_interval" => 0, "flags" => [], "props" => {},
             "rooms" => [{ "id" => "mygame:hill", "name" => "A Hill", "description" => "A bare hill." }], "prototypes" => [], "resets" => [] }
    FileUtils.mkdir_p(File.join(@root, "content", "mygame", "world"))
    File.write(File.join(@root, "content", "mygame", "world", "mygame.json"), JSON.generate(area))
    full_boot(%w[mygame])
  end

  def test_players_get_the_definition_of_the_place
    boot_mygame
    c = full_char("Builder", "sanctum:hall")
    # (the example sanctum defines neither: the player is asked)
    assert_match(/could be Watch Tower \(construction:watch_tower\) or Watch Tower \(mygame:my_watch_tower\)/,
                 act(c, "build plan watch tower north"))
    @world.place_character(c, @world.room("mygame:hill"))
    refute_match(/could be Watch Tower/, act(c, "build plan watch tower north"), "the place says which")
    assert_equal "my_steady_hands", N.with_context("mygame") { @rpg.defs.find_technique("steady hands").id }
    assert_equal "steady_hands", N.with_context("skills") { @rpg.defs.find_technique("steady hands").id }
    assert_raises(N::Ambiguous) { @rpg.defs.find_technique("steady hands") }
    assert_equal "steady_hands", @rpg.defs.find_technique("skills:steady hands").id
  end

  def test_validation_and_the_studio_list_every_shared_name
    boot_mygame
    list = N.ambiguities(@engine)
    tower = list.find { |c| c[:name] == "watch tower" }
    assert tower
    assert tower[:contextual], "both packs own areas: each place picks its own"
    assert_equal [%w[construction watch_tower], %w[mygame my_watch_tower]].sort, tower[:entries].sort
    refute(list.any? { |c| !c[:contextual] }, "no name the places can't tell apart: #{list.reject { |c| c[:contextual] }}")
    # a name only an area-less pack shares is a warning
    kinds = { "x.blueprint" => [{ "a" => { "id" => "a", "name" => "Hut" }, "b" => { "id" => "b", "name" => "Hut" } }, { "a" => "one", "b" => "two" }] }
    c = N.collisions(kinds, { "area1" => "one" }).first
    refute c[:contextual]
    assert_match(/no place tells them apart/, N.describe(c))
  end
end
