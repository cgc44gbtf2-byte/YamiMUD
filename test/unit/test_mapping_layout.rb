# frozen_string_literal: true

require_relative "../test_helper"

# (1.1.4) Where rooms go on a map: Mapping::Layout. Coordinates win, nobody is
# left out, nothing is drawn over anything, and what is found later fits in.
class TestMappingLayout < Minitest::Test
  include YamiMUD

  Cell = Struct.new(:id, :coords, :space, :ways)

  # {a: [coords or nil, {"east" => :b}, space]}
  def layout(spec, start: [], limit: nil)
    rooms = spec.to_h { |id, (coords, ways, space)| [id.to_s, Cell.new(id.to_s, coords, space, (ways || {}).map { |d, t| [d.to_s, t.to_s] })] }
    Mapping::Layout.new(rooms, exits_of: ->(r) { r.ways }, space: ->(r) { r.space }, limit: limit).build(start: start.map(&:to_s))
  end

  def assert_nothing_lost(l, spec)
    assert_equal spec.keys.map(&:to_s).sort, l.pos.keys.sort, "every room is on the map"
    cells = l.pos.map { |id, c| [l.space_of(id), c] }
    assert_equal cells.size, cells.uniq.size, "no two on one place"
  end

  def test_by_exits
    s = { a: [nil, { east: :b, north: :c, up: :d, northwest: :e }], b: [nil, {}], c: [nil, {}], d: [nil, {}], e: [nil, {}] }
    l = layout(s, start: [:a])
    assert_equal({ "a" => [0, 0, 0], "b" => [1, 0, 0], "c" => [0, 1, 0], "d" => [0, 0, 1], "e" => [-1, 1, 0] }, l.pos)
    assert_empty l.moved
  end

  def test_coordinates_win_over_exits
    s = { a: [[5, 5, 0], { east: :b }], b: [[9, 5, 0], { east: :c }], c: [nil, {}] }
    l = layout(s, start: [:c])
    assert_equal [[5, 5, 0], [9, 5, 0], [10, 5, 0]], %w[a b c].map { |k| l[k] }
  end

  def test_a_taken_place_moves_the_newcomer_and_says_so
    # four turns right that do not come back to where they began
    s = { a: [nil, { east: :b }], b: [nil, { south: :c }], c: [nil, { west: :d }], d: [nil, { north: :e }], e: [nil, { east: :f }], f: [nil, {}] }
    l = layout(s, start: [:a])
    assert_nothing_lost l, s
    assert_equal %w[e], l.moved.keys & %w[e]
    assert_equal [0, 0, 0], l.moved["e"], "where it would have been"
  end

  def test_two_rooms_with_one_position
    s = { a: [[0, 0, 0], {}], b: [[0, 0, 0], {}], c: [[0, 0, 0], {}] }
    l = layout(s)
    assert_nothing_lost l, s
    assert_equal [0, 0, 0], l["a"]
    assert_equal %w[b c], l.moved.keys.sort
  end

  def test_not_behind_the_room_that_took_the_place
    s = { a: [[0, 0, 0], { east: :b }], b: [[1, 0, 0], {}], c: [[0, 1, 0], { south: :a, east: :d }], d: [nil, { south: :x }], x: [nil, {}] }
    l = layout(s)
    assert_nothing_lost l, s
    refute_equal [1, -1, 0], l["x"], "south of d, but not straight on behind b"
  end

  def test_the_same_numbers_in_two_spaces_are_two_places
    s = { town: [[0, 0, 0], { down: :tunnel }, "town"], tunnel: [[0, 0, 0], { north: :deep }, "under"], deep: [nil, {}, "under"], hut: [[0, 1, 0], {}, "town"] }
    l = layout(s)
    assert_empty l.moved
    assert_equal [0, 0, 0], l["town"]
    assert_equal [0, 0, 0], l["tunnel"]
    assert_equal [0, 1, 0], l["deep"]
    assert_equal({ "town" => { 0 => %w[town hut] }, "under" => { 0 => %w[tunnel deep] } }, l.floors.transform_values { |f| f.transform_values { |x| x.sort.reverse.sort_by { |i| i == "town" || i == "tunnel" ? 0 : 1 } } })
  end

  def test_portals_go_beside_and_separate_parts_apart
    s = { a: [nil, { portal: :b, east: :c }], b: [nil, {}], c: [nil, {}], lone: [nil, { east: :lone2 }], lone2: [nil, {}] }
    l = layout(s, start: [:a])
    assert_nothing_lost l, s
    assert_operator (l["b"][0] - l["a"][0]).abs + (l["b"][1] - l["a"][1]).abs, :<=, 4
    assert_operator l["lone"][0], :>, [l["a"], l["b"], l["c"]].map(&:first).max
    assert_equal l["lone"][0] + 1, l["lone2"][0]
  end

  def test_it_grows_without_moving_what_is_there
    rooms = {}
    ways = Hash.new { |h, k| h[k] = [] }
    add = lambda do |id, dir = nil, from = nil|
      rooms[id] = Cell.new(id, nil)
      if from
        ways[from] << [dir, id]
        ways[id] << [{ "east" => "west", "north" => "south", "west" => "east", "south" => "north" }[dir], from]
      end
    end
    add.call("r0")
    l = Mapping::Layout.new(rooms, exits_of: ->(r) { ways[r.id].select { |_, t| rooms.key?(t) } }).build(start: ["r0"])
    rng = Random.new(11)
    300.times do |i|
      from = rooms.keys.sample(random: rng)
      dir = (%w[east north west south] - ways[from].map(&:first)).sample(random: rng) or next
      id = "r#{i + 1}"
      add.call(id, dir, from)
      before = l.pos.dup
      l.grow([id, from])
      assert_equal before, l.pos.slice(*before.keys), "nobody moves when #{id} is found"
    end
    assert_nothing_lost l, rooms
  end

  def test_irregular_and_large
    rng = Random.new(5)
    dirs = Mapping::DELTA.keys + %w[door climb]
    s = (0...1500).to_h { |i| [:"n#{i}", [rng.rand < 0.1 ? [rng.rand(20), rng.rand(20), 0] : nil, Array.new(3) { [dirs.sample(random: rng), :"n#{rng.rand(1500)}"] }.to_h, rng.rand < 0.2 ? "b" : "a"]] }
    l = layout(s, start: [:n0])
    assert_nothing_lost l, s
    again = layout(s, start: [:n0])
    assert_equal l.pos, again.pos, "the same every time"
  end

  def test_a_limit
    s = (0...50).to_h { |i| [:"n#{i}", [nil, { east: :"n#{i + 1}" }]] }
    assert_equal 10, layout(s, start: [:n0], limit: 10).size
  end
end
