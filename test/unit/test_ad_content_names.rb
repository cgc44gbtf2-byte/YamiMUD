# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../ashen_dominion_support"

# (1.0.11) Names several content packs define (Content::Names): each
# pack's own in its areas, choices elsewhere, explicit namespaced ids,
# never a silent pick across packs; validation and the Studio list them.
# The defect: in the Ashen Dominion "build plan watch tower" planned the
# bundled construction pack's timber tower instead of the game's own.
class TestADContentNames < Minitest::Test
  include AshenDominionSupport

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
             "ad_watch_tower" => { "id" => "ad_watch_tower", "name" => "Watch Tower" },
             "wall" => { "id" => "wall", "name" => "Wall" }, "wallow" => { "id" => "wallow", "name" => "Wallow" } }
    origins = { "watch_tower" => "construction", "ad_watch_tower" => "ashen_dominion", "wall" => "construction", "wallow" => "construction" }
    pick = ->(w) { N.pick(defs, w, origins: origins)&.fetch("id") }
    assert_equal "ad_watch_tower", pick.("ad_watch_tower"), "an exact id"
    assert_equal "watch_tower", pick.("construction:watch tower"), "a namespaced name"
    assert_equal "ad_watch_tower", pick.("ashen_dominion:watch_tower"), "a namespaced id"
    err = assert_raises(N::Ambiguous) { pick.("watch tower") }
    assert_match(/could be Watch Tower \(construction:watch_tower\) or Watch Tower \(ashen_dominion:ad_watch_tower\)/, err.message)
    assert_equal 2, err.choices.size
    assert_equal "ad_watch_tower", N.with_context("ashen_dominion") { pick.("watch tower") }, "the pack of the place"
    assert_equal "watch_tower", N.with_context("construction") { pick.("watch") }
    assert_raises(N::Ambiguous) { N.with_context("example") { pick.("watch tower") } }
    assert_equal "wall", pick.("wall"), "one pack: as before"
    assert_equal "wall", pick.("wal"), "one pack's prefixes: as before (its first)"
    assert_nil pick.("moat")
    assert_nil N.context, "the context is per call"
  end

  def test_players_get_the_definition_of_the_place
    ad_boot
    c = ad_char("Builder")
    { "ashsteel_ingot" => 4, "alloy_scrap" => 6 }.each { |p, n| n.times { @world.spawn("ad_catalog:#{p}", into: c) } }
    @world.spawn("ad_catalog:multitool", into: c)
    @g.inventory_changed(c)
    @world.place_character(c, @world.room("ad_contested:cinder_pass"))
    out = act(c, "build plan watch tower north")
    assert_match(/You plan Watch Tower \(project (p\d+)/, out)
    pid = out[/project (p\d+)/, 1]
    assert_equal "ad_watch_tower", @engine.construction.project(pid)["blueprint"], "the Ashen Dominion's own"
    # elsewhere (the example sanctum, which defines neither) the player is asked
    @world.place_character(c, @world.room("sanctum:hall"))
    assert_match(/could be Watch Tower \(construction:watch_tower\) or Watch Tower \(ashen_dominion:ad_watch_tower\)/,
                 act(c, "build plan watch tower north"))
    # skills and techniques the same way. (1.0.37: the game renamed the bundled
    # Steady Hands, so no two of its techniques share a name now; here it has
    # its own name back.)
    techs = @rpg.defs.techniques
    assert_equal [], techs.values.group_by { |d| d.name.downcase }.select { |_, l| l.size > 1 }.keys
    bundled = techs["steady_hands"].dup
    bundled.define_singleton_method(:name) { "Steady Hands" }
    defs = @rpg.defs.dup
    defs.instance_variable_set(:@techniques, techs.merge("steady_hands" => bundled))
    @world.place_character(c, @world.room("ad_kharn:gate"))
    assert_equal "ad_steady_hands", N.with_context("ashen_dominion") { defs.find_technique("steady hands").id }
    assert_equal "steady_hands", N.with_context("skills") { defs.find_technique("steady hands").id }
    assert_raises(N::Ambiguous) { defs.find_technique("steady hands") }
    assert_equal "steady_hands", defs.find_technique("skills:steady hands").id
  end

  def test_validation_and_the_studio_list_every_shared_name
    ad_boot
    list = N.ambiguities(@engine)
    tower = list.find { |c| c[:name] == "watch tower" }
    assert tower
    assert tower[:contextual], "both packs own areas: each place picks its own"
    assert_equal [%w[construction watch_tower], %w[ashen_dominion ad_watch_tower]].sort, tower[:entries].sort
    refute(list.any? { |c| !c[:contextual] }, "no name the places can't tell apart: #{list.reject { |c| c[:contextual] }}")
    # a name only an area-less pack shares is a warning
    kinds = { "x.blueprint" => [{ "a" => { "id" => "a", "name" => "Hut" }, "b" => { "id" => "b", "name" => "Hut" } }, { "a" => "one", "b" => "two" }] }
    c = N.collisions(kinds, { "area1" => "one" }).first
    refute c[:contextual]
    assert_match(/no place tells them apart/, N.describe(c))
  end
end
