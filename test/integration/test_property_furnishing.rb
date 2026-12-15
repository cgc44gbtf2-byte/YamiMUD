# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../property_support"

# Furnishing, storage, remodelling and tiers (docs/PROPERTY.md#furnishing,
# #remodelling): furniture is the same item moved, never copied, within
# capacities, giving rooms their flags; storage limits and permissions;
# remodelling jobs completed by the sweep, extensions added and taken away
# without losing anything or cutting rooms off; tiers and their bonuses.
class TestPropertyFurnishing < Minitest::Test
  include PropertySupport

  def home
    @s = owner("Sam", money: 5000)
    to(@s, "estates:cottage")
    @s
  end

  def items_here(room_id, proto) = room(room_id).contents.select { |i| i.is_a?(YamiMUD::Item) && i.proto_id == proto }

  # -- furniture ------------------------------------------------------------------------------------

  def test_furniture_is_moved_never_copied
    pboot
    s = home
    bed = give(s, "estates:bed")
    assert_match(/You place a wooden bed here/, act(s, "property furnish bed"))
    assert_equal [bed], items_here("estates:cottage", "estates:bed")
    assert room("estates:cottage").flag?("bed"), "the category gives the room its flag"
    assert_match(/isn't something|aren't carrying|don't see/, act(s, "property furnish bed"), "placed once")
    assert_match(/can't take/, act(s, "get bed"), "furniture is not picked up")
    5.times do
      act(s, "property unfurnish bed")
      act(s, "property furnish bed")
    end
    assert_equal 1, items_here("estates:cottage", "estates:bed").size + count_of(s, "estates:bed")
    assert_equal [bed.id], rose.st["furniture"].keys
    act(s, "property unfurnish bed")
    assert_equal 1, count_of(s, "estates:bed")
    refute room("estates:cottage").flag?("bed"), "its flag goes with it"
    assert_empty rose.st["furniture"]
  end

  def test_furnishing_capacity_and_category_limits
    pboot("configure_property_type :house, furnishing: 3\n")
    s = home
    give(s, "estates:workbench")
    give(s, "estates:lamp")
    assert_match(/You place a workbench/, act(s, "property furnish workbench"))
    assert room("estates:cottage").flag?("workshop")
    assert_match(/no room for more furnishings \(3 of 3\)/, act(s, "property furnish lamp"))
    give(s, "estates:plank")
    assert_match(/isn't something Rose Cottage can be furnished with/, act(s, "property furnish plank"))
  end

  def test_a_builders_own_flag_is_never_taken_away
    pboot
    s = home
    room("estates:cottage").set_flag("bed")
    give(s, "estates:bed")
    act(s, "property furnish bed")
    act(s, "property unfurnish bed")
    assert room("estates:cottage").flag?("bed")
  end

  def test_furnishing_needs_its_permission
    pboot
    home
    b = player("Bob", "estates:cottage")
    give(b, "estates:lamp")
    assert_match(/You can't furnish Rose Cottage/, act(b, "property furnish lamp"))
  end

  def test_destroyed_furniture_is_forgotten
    pboot
    s = home
    bed = give(s, "estates:bed")
    act(s, "property furnish bed")
    @world.destroy(bed)
    assert_empty rose.st["furniture"]
  end

  # -- storage ----------------------------------------------------------------------------------------

  def test_storage_capacity_and_permissions
    pboot("configure_property_type :house, storage: 3\n")
    s = home
    give(s, "estates:table", 4)
    3.times { act(s, "drop table") }
    assert_match(/no room for more \(3 things\)/, act(s, "drop table"))
    b = player("Bob", "estates:cottage")
    act(s, "property invite bob to rose")
    assert_match(/can't take things from Rose Cottage/, act(b, "get table"), "a guest may look, not take")
    act(s, "property role rose bob employee")
    assert_match(/can't take things/, act(b, "get table"), "an employee deposits but doesn't withdraw")
    give(b, "estates:lamp")
    act(s, "get table")
    assert_match(/You drop a brass lamp/, act(b, "drop lamp"))
  end

  # -- remodelling ---------------------------------------------------------------------------------------

  def test_renaming_describing_and_lighting
    pboot
    s = home
    act(s, "property remodel rename_room The Parlour")
    assert_equal "The Parlour", room("estates:cottage").name
    act(s, "property remodel describe_room A warm parlour with a crackling fire and two chairs.")
    assert_match(/crackling fire/, room("estates:cottage").description)
    act(s, "property remodel brighten")
    assert_equal 80, room("estates:cottage").attrs["lighting"]
  end

  def test_an_extension_is_built_by_the_sweep_and_survives_a_restart
    pboot
    s = home
    give(s, "estates:plank", 10)
    before = crowns(s)
    assert_match(/Work begins on a new room \(30 minutes\)/, act(s, "property expand east Pantry"))
    assert_equal before - 150, crowns(s)
    assert_equal 0, count_of(s, "estates:plank"), "materials used when ordered"
    assert_nil room("estates:cottage").exits["east"]
    seen = watch(:property_remodeled, :property_expanded)
    hours(1)
    ext = room("estates:cottage").exits["east"]
    assert ext
    new_room = room(ext.to)
    assert_equal "Pantry", new_room.name
    assert_equal "estates:cottage", new_room.exits["west"].to
    assert_equal rose, @ps.at(new_room)
    assert_equal 1, seen[:property_expanded].size
    prestart
    assert room(ext.to), "the room is saved with its area"
    assert_equal "rose_cottage", @ps.at(room(ext.to)).id
  end

  def test_extensions_keep_to_the_room_limit
    pboot("configure_property_type :house, max_rooms: 2\n")
    s = home
    give(s, "estates:plank", 10)
    assert_match(/as many rooms as it may \(2\)/, act(s, "property expand east Pantry"))
    assert_equal 5000, crowns(s), "nothing paid"
    assert_equal 10, count_of(s, "estates:plank"), "nothing used"
  end

  def test_taking_an_extension_away_keeps_its_contents_and_every_room_reachable
    pboot("configure_remodel_template :extension, seconds: 0\nconfigure_remodel_template :demolish, seconds: 0\n")
    s = home
    give(s, "estates:plank", 20)
    act(s, "property expand east Pantry")
    pantry = room(room("estates:cottage").exits["east"].to)
    to(s, pantry.id)
    act(s, "property expand north Larder")
    larder = room(pantry.exits["north"].to)
    give(s, "estates:table")
    act(s, "drop table")
    assert_match(/cut off other rooms/, act(s, "property remodel demolish"), "the larder is only reached through the pantry")
    to(s, larder.id)
    give(s, "estates:chest")
    act(s, "drop chest")
    act(s, "property remodel demolish")
    assert_nil @world.room(larder.id)
    assert_nil pantry.exits["north"], "no exit left leading nowhere"
    assert_equal 1, items_here(pantry.id, "estates:chest").size, "its contents moved to the room it joined"
    assert_equal pantry, s.room, "and so was its owner"
    to(s, pantry.id)
    act(s, "property remodel demolish")
    assert_equal 1, items_here("estates:cottage", "estates:chest").size
    assert_equal 1, items_here("estates:cottage", "estates:table").size
    assert_equal %w[estates:cottage estates:cottage_loft], rose.rooms
  end

  def test_connecting_rooms_and_hanging_doors
    pboot("configure_remodel_template :extension, seconds: 0\nconfigure_property_type :land, remodels: %w[add_door]\n")
    s = home
    give(s, "estates:plank", 20)
    act(s, "property expand east Pantry")
    pantry = room("estates:cottage").exits["east"].to
    to(s, "estates:cottage_loft")
    assert_match(/Pantry already has a way west/, act(s, "property remodel connect_rooms east #{pantry}"), "no clashing ways")
    act(s, "property remodel connect_rooms north #{pantry}")
    assert_equal pantry, room("estates:cottage_loft").exits["north"].to
    assert_equal "estates:cottage_loft", room(pantry).exits["south"].to
    act(s, "property remodel add_door north")
    assert room("estates:cottage_loft").exits["north"].door?
    assert room(pantry).exits["south"].door?
    @ps.grant!(nil, pr("empty_plot"), ["c:c-sam"])
    to(s, "estates:plot")
    assert_match(/its entrances are the builders'/, act(s, "property remodel add_door southwest"), "but not to the lane: entrances are the builders'")
  end

  def test_remodelling_needs_its_permission_and_the_room_to_be_the_propertys
    pboot
    home
    b = player("Bob", "estates:cottage")
    assert_match(/You can't remodel Rose Cottage/, act(b, "property remodel rename_room Bobs"))
    to(b, "estates:lane")
    assert_match(/isn't part of any property/, act(b, "property remodel rename_room Bobs"))
  end

  def test_work_that_can_no_longer_be_done_fails_without_changing_anything
    pboot
    s = home
    give(s, "estates:plank", 10)
    act(s, "property expand east Pantry")
    room("estates:cottage").add_exit(YamiMUD::Exit.new(direction: "east", to: "estates:lane")) # (meanwhile, a builder used that way)
    seen = watch(:property_remodel_failed)
    hours(1)
    assert_equal 1, seen[:property_remodel_failed].size
    assert_equal "estates:lane", room("estates:cottage").exits["east"].to
    assert_equal %w[estates:cottage estates:cottage_loft], rose.rooms
  end

  # -- tiers ------------------------------------------------------------------------------------------

  def test_upgrading_adds_the_tiers_bonuses
    pboot
    s = home
    give(s, "estates:plank", 5)
    base = [@ps.capacity(rose, "storage"), @ps.capacity(rose, "furnishing"), @ps.max_rooms(rose), @ps.appraisal(rose)]
    assert_match(/Work begins on Rose Cottage/, act(s, "property upgrade rose"))
    assert_match(/being worked on/, act(s, "property upgrade rose"))
    hours(2)
    assert_equal "improved", rose.tier_id
    assert_equal [base[0] + 40, base[1] + 4, base[2] + 1, (base[3] * 1.3).round],
                 [@ps.capacity(rose, "storage"), @ps.capacity(rose, "furnishing"), @ps.max_rooms(rose), @ps.appraisal(rose)]
    b = player("Bob", "estates:cottage")
    assert_match(/Only its owners improve/, act(b, "property upgrade rose"))
  end
end
