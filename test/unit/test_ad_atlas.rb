# frozen_string_literal: true

require_relative "../test_helper"
require "ashen_dominion_support"

# (1.2.0) Ashen Dominion on the engine's maps (lib/atlas.rb, data/atlas.yml):
# every room in its true place, marks that say what is there, the capital's
# map for newcomers, and builders' own maps left alone.
class TestADAtlas < Minitest::Test
  include AshenDominionSupport

  DELTA = { "north" => [0, 1, 0], "south" => [0, -1, 0], "east" => [1, 0, 0], "west" => [-1, 0, 0], "northeast" => [1, 1, 0],
            "northwest" => [-1, 1, 0], "southeast" => [1, -1, 0], "southwest" => [-1, -1, 0], "up" => [0, 0, 1], "down" => [0, 0, -1] }.freeze

  def setup
    super
    ad_boot
    @maps = @engine.mapping
    @places = ad_data("atlas")["rooms"]
  end

  def mod(name) = @engine.combat.defs.hooks.dig(:formulas, :damage).first.binding.eval(name)

  def type(c, line)
    s = FakeSession.new(c, "player")
    @engine.dispatcher.dispatch(s, line)
    # (a route is looked for in slices, beside the game)
    20.times { advance(0.05) }
    ANSI.strip(s.lines.join("\n"))
  end

  # The rooms of the game's own areas as they are built, without what the
  # settlements add while the game runs.
  def rooms = @places.flat_map { |key, list| list.keys.map { |r| @world.room("#{key}:#{r}") } }

  def test_every_room_of_the_world_has_its_place
    seeds = Dir[File.join(AD_DATA, "..", "world", "*.json")].map { |f| JSON.parse(File.read(f)) }
    built = seeds.flat_map { |h| Array(h["rooms"]).map { |r| (r.is_a?(Array) ? r[0] : r["id"] || r["key"]).to_s.then { |id| id.include?(":") ? id : "#{h['key']}:#{id}" } } }.sort
    assert_equal built, @places.flat_map { |k, l| l.keys.map { |r| "#{k}:#{r}" } }.sort
    rooms.each { |r| assert_equal @places.dig(*r.id.split(":")), @maps.place_of(r), r.id }
  end

  # Every way is drawn straight in the direction it is named, nothing stands
  # on it, and no two rooms share a place: so no map says "not in their true
  # place".
  def test_ways_are_straight_and_free
    rooms.group_by(&:area).each do |area, list|
      place = list.to_h { |r| [r, @maps.place_of(r)] }
      at = place.invert
      assert_equal list.size, at.size, "#{area.name}: two rooms on one place"
      list.each do |r|
        r.exits.each_value do |ex|
          to = @world.room(ex.to)
          next unless to&.area.equal?(area) && list.include?(to)

          d = DELTA.fetch(ex.direction)
          diff = place[to].zip(place[r]).map { |a, b| a - b }
          n = diff.map(&:abs).max
          assert_equal d.map { |x| x * n }, diff, "#{r.id} #{ex.direction}"
          assert_operator n, :<=, 8, "#{r.id} #{ex.direction} is drawn"
          assert_equal 1, n, "one floor at a time" if d[2] != 0
          (1...n).each { |i| refute at.key?(place[r].zip(d).map { |a, b| a + (b * i) }), "#{r.id} #{ex.direction} runs through a room" }
        end
      end
    end
  end

  def test_maps_are_whole
    c = ad_char("Cartographer")
    rooms.each { |r| c.explore!(r.id) }
    @places.each_key do |key|
      @world.place_character(c, rooms.find { |r| r.area.key == key && @maps.floor(r).zero? })
      text = type(c, "map area")
      refute_match(/Not in their true place|Other ways/, text, key)
    end
    # the rooms around one, too: of the next area as much as fits beside this one
    rooms.each_slice(7).map(&:first).each do |r|
      @world.place_character(c, r)
      ["map", "map expanded"].each { |cmd| refute_match(/Not in their true place|Other ways/, type(c, cmd), "#{cmd} at #{r.id}") }
    end
    @world.place_character(c, @world.room("ad_kharn:gate"))
    assert_match(/║|:/, type(c, "map compact"), "the way out into the waste is on it")
    @world.place_character(c, @world.room("ad_kharn:muster_yard"))
    assert_match(/S[─-]{5}@/, type(c, "map area"), "a long way goes on through the empty places")
  end

  # They are for drawing: the world's rooms have no coordinates from it, so
  # building, lines of fire and what is saved are as they were, and a room a
  # builder places is drawn where the builder has it.
  def test_the_world_itself_is_not_changed
    assert_empty rooms.select(&:coords).map(&:id)
    # (two homesteads on one street, and a dug-out below: nothing is in the way)
    3.times { |i| refute_nil mod("ADSettlement").of(ad_char("Settler#{%w[a b c][i]}"), @engine.api) }
    forge = @world.room("ad_kharn:forge_ward")
    forge.load_coords([40, 40, 0])
    assert_equal [40, 40, 0], @maps.place_of(forge)
    assert_equal @places.dig("ad_kharn", "gate"), @maps.place_of(@world.room("ad_kharn:gate"))
  end

  def test_clients_are_sent_the_places
    c = ad_char("Mapper")
    gate = @world.room("ad_kharn:gate")
    @world.place_character(c, gate)
    assert_equal @places.dig("ad_kharn", "gate"), @maps.here_payload(c)["rooms"].first["c"]
  end

  def test_marks_say_what_is_there
    routes = mod("ADRoutes")
    real = { "water" => "water", "medical" => "medical", "storage" => "storage", "practice" => "ground" }
    marks = ad_data("atlas")["marks"]
    assert_equal real.keys.sort, marks.keys.sort
    marks.each do |kind, list|
      assert_equal rooms.select { |r| routes.kind?(real[kind], r, @engine.api) }.map(&:id).sort, list.keys.sort, kind
      list.each { |id, name| assert_equal ANSI.strip(@world.room(id).name), name }
    end
    c = ad_char("Thirsty")
    oasis = @world.room("ad_wastes:mirage_oasis")
    refute_match(/Mirage Oasis/, type(c, "map find water"), "nobody is told of what they have not found")
    c.explore!(oasis.id)
    assert_match(/Mirage Oasis +The Ashen Waste +Water/, type(c, "map find water"))
  end

  def test_newcomers_have_their_capitals_map_and_nothing_else
    { "iron_dominion" => "ad_kharn", "veiled_covenant" => "ad_hollowmere", "meridian_collective" => "ad_meridian" }.each do |civ, key|
      c = ad_char("New#{key[3..].capitalize}", civ: civ)
      known = @maps.known_rooms(c).map(&:id)
      assert_empty @places[key].keys.map { |r| "#{key}:#{r}" } - known, civ
      assert_empty known.reject { |id| id.start_with?("#{key}:") || c.explored?(id) }, "#{civ}: only their own city"
      refute_includes known, "ad_wastes:crossroads"
      assert_operator c.explored.size, :<, 10, "being told of a place is not having been there"
      n = @maps.learned(c).size
      @engine.events.publish(:character_login, character: c, session: c.session)
      assert_equal n, @maps.learned(c).size, "once"
      # who was in the game while the server was brought up to date has it too
      c[YamiMUD::Mapping::PERSONAL_KEY] = nil
      refute @maps.known?(c, @world.areas[key].rooms.values.find { |r| !c.explored?(r.id) })
      @engine.events.publish(:character_restored, character: c, session: c.session)
      assert_equal n, @maps.learned(c).size, "after a hot reboot"
    end
  end

  def test_directions_offer_the_walk
    c = ad_char("Walker")
    @world.place_character(c, @world.room("ad_kharn:muster_yard"))
    text = type(c, "guide route bank")
    assert_match(/Way: +north, east/, text)
    assert_match(/travel the ironbank vault walks you there/, text)
    way = @maps.find_route(c, [@world.room("ad_kharn:ironbank_vault")], @maps.route_options)
    assert_equal %w[north east], way.steps.map(&:dir), "the engine finds the same way"
    # a way through places they have never seen: directions only
    refute_match(/walks you there/, type(c, "guide route homestead"))
  end

  # Lists are numbered from 1; no room's own number is shown.
  def test_lists_of_places_are_numbered
    c = ad_char("Chooser")
    @world.place_character(c, @world.room("ad_kharn:muster_yard"))
    text = type(c, "travel the")
    assert_match(/Which one: #1 /, text)
    refute_match(/#\d{4,}/, text + type(c, "map find the"))
    second = type(c, "map find quests")[/^ +#2 +(.+?)  /, 1]
    assert second
    assert_match(/#{Regexp.escape(second)}|already|no way/i, type(c, "route #2") + type(c, "map find quests"))
  end
end
