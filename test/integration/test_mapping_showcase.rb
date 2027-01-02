# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../mapping_support"

# (1.1.4) The mapping demonstration of the showcase: Tidegate Harbor, the
# Undertide and Lantern Isle, with every pack and with none.
class TestMappingShowcase < Minitest::Test
  include MappingSupport

  AREAS = %w[tidegate undertide tidegate_isle].freeze

  def crossing(c)
    pump(0.05) until (@m.clock % 40) < 0.06
    type(c, "ferry")
    pump(7)
  end

  def test_one_can_get_from_everywhere_to_everywhere
    boot(%w[showcase])
    rooms = AREAS.flat_map { |k| @world.areas[k].rooms.values }
    assert_operator rooms.size, :>, 30
    from = lambda do |start|
      seen = { start.id => true }
      q = [start]
      while (r = q.shift)
        r.exits.each_value { |ex| (t = @world.room(ex.to)) && !seen.key?(t.id) && (seen[t.id] = true) && q << t }
      end
      seen
    end
    rooms.each { |r| assert_empty rooms.map(&:id) - from.call(r).keys, "from #{r.id}" }
  end

  def test_the_whole_tour
    boot(%w[showcase])
    a = walker("Aria", "tidegate:road")
    @eco.issue(to: a, cur: "crowns", amount: 20, source: "test", op: "tour")
    ["west", "west", "north", "open east", "east", "map", "up", "map floor 0", "down", "down"].each { |l| type(a, l, wait: 0.3) }
    assert_equal "tidegate:cellar", a.room.id
    refute_includes @m.row(a, a.room)["e"].keys, "east", "a secret way"
    assert_equal "tidelands", @world.room_space(a.room)
    a.discover!("tidegate:cellar", "east") # (what 'search' does, sooner or later)
    type(a, "east", wait: 0.3)
    assert_equal ["undertide:drain", "undertide", "subterranean"], [a.room.id, @world.room_space(a.room), @m.layer_id(a.room)]
    %w[east north east east].each { |d| type(a, d, wait: 0.3) } # three turns that do not add up
    assert_equal "undertide:turn_three", a.room.id
    assert_equal @m.known_in(a, area("undertide")).size, @m.layout_of(a, area("undertide")).pos.slice(*@m.known_in(a, area("undertide")).map(&:id)).values.uniq.size
    type(a, "travel The Smugglers' Hall", wait: 4)
    assert_equal "undertide:hall", a.room.id
    type(a, "south", wait: 0.3)
    type(a, "chute", wait: 0.5)
    assert_equal "tidegate:beach", a.room.id
    assert_match(/know no way/, no_route(a, "undertide:hall"), "not up the chute, and they have not found another")
    ["north", "east", "south"].each { |d| type(a, d, wait: 0.5) }
    assert_equal "tidegate:pier", a.room.id
    crossing(a)
    assert_equal "tidegate_isle:landing", a.room.id
    assert_equal 18, @eco.carried(a, "crowns")
    %w[west north shimmer].each { |d| type(a, d, wait: 0.6) }
    assert_equal %w[tidegate_isle:between between_stones interdimensional], [a.room.id, @world.room_space(a.room), @m.layer_id(a.room)]
    type(a, "light", wait: 0.5)
    assert_equal "tidegate:square", a.room.id
    world = YamiMUD::ANSI.strip(type(a, "map world"))
    ["The Tidelands", "The Sunset Coast", "Tidegate Bay", "Tidegate Harbor", "The Undertide", "Lantern Isle"].each { |n| assert_includes world, n }
    # the lighthouse is known from the start, the cottage is not theirs
    assert_equal "learned", @m.state(walker("Bram", "tidegate:road"), rm("tidegate:lighthouse"))
    assert_match(/not|private|allowed|belong/i, type(a, "south") + type(a, "open south") + type(a, "south"))
    assert_equal "tidegate:lane", a.room.id
    refute @m.known?(know(a, "tidegate:cottage"), rm("tidegate:cottage"))
  end

  def test_it_needs_no_other_pack
    @engine = YamiMUD::Engine.new(build_config(@root, { "game" => { "content_packs" => %w[showcase], "start_room" => "tidegate:road", "strict_content" => true } }))
    @engine.boot!
    @world = @engine.world
    @m = @engine.mapping
    AREAS.each { |k| assert @world.areas[k], k }
    c = YamiMUD::Character.new(id: "c-solo", name: "Solo", account_name: "solo")
    @world.place_character(c, @world.room("tidegate:pier"))
    listen!(c)
    c.explore!("tidegate_isle:landing")
    r = @m.find_route(c, @world.room("tidegate_isle:landing"), @m.route_options)
    assert_equal %w[ferry], r.directions
    assert_empty r.tolls, "no money in this world: the ferry is free"
  end

  def test_the_checks_find_nothing_to_complain_about
    boot(%w[showcase])
    v = YamiMUD::Building::Validator.new(@engine)
    AREAS.each do |k|
      r = v.validate(@world.areas[k])
      assert_empty r.errors, k
      assert_empty r.warnings, k
    end
    assert_empty YamiMUD::Mapping::Checks.new(@world, @m.defs).definitions.reject { |s, _| s == "note" }
  end
end
