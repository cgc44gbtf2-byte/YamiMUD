# frozen_string_literal: true

require_relative "../test_helper"

# 0.7.0 world building: hierarchy, inheritance, terrain, exits, movement
# rules, mapping, calendars, generation and persistence, without a server.
class TestWorldBuilding < Minitest::Test
  include YamiMUD

  FakeContent = Struct.new(:defs) do
    def get(kind, id) = defs[[kind.to_sym, id.to_s]]
    def ids(kind) = defs.keys.select { |k, _| k == kind.to_sym }.map { |_, i| i.to_sym }
    def all(kind) = defs.select { |(k, _), _| k == kind.to_sym }.values
  end

  def defn(kind, id, attrs = {}, hooks = {})
    d = Content::Definition.new(kind: kind, id: id, pack: "test")
    attrs.each { |k, v| d.attributes[k.to_sym] = v }
    hooks.each { |k, v| d.hooks[k.to_sym] = v }
    d
  end

  def setup
    @dir = tmpdir
    @store = Store.new(@dir, fsync: false)
    @scheduler = Scheduler.new
    @world = World.new(store: @store, events: EventBus.new, scheduler: @scheduler)
    @content = FakeContent.new({
                                 [:terrain, "forest"] => defn(:terrain, :forest, symbol: "f", movement_cost: 2, lighting: -25, cover: 40, hazards: %w[thorns]),
                                 [:terrain, "water"] => defn(:terrain, :water, symbol: "~", requires: %w[swim]),
                                 [:terrain, "bog"] => defn(:terrain, :bog, symbol: "&", travel_time: 2, movement_cost: 3)
                               })
    @world.content = @content
    @world.geo_changed!
  end

  def make_world
    g = @world.geography
    g.create("multi", level: "universe", name: "Multiverse")
    g.create("terra", level: "world", name: "Terra", parent: "multi")
    g.create("north", level: "continent", name: "North", parent: "terra")
    g.create("vale", level: "region", name: "Vale", parent: "north")
    g["terra"].replace_env("climate" => "temperate", "hazards" => %w[radiation], "temperature" => 20)
    g["north"].replace_env("temperature" => -5)
    g["terra"].replace_rules("pvp" => true, "magic" => "low")
    g["north"].replace_rules("pvp" => false)
    g["terra"].replace_restrictions(%w[no_teleport])
    g["vale"].replace_restrictions(%w[no_recall])
    area = @world.create_area("glen", "Glen")
    area.parent = "vale"
    area.replace_env("terrain" => "forest")
    @a = @world.create_room(area, "a", "Room A")
    @b = @world.create_room(area, "b", "Room B")
    @world.link(@a, "east", @b)
    @world.link(@b, "west", @a)
    @world.geo_changed!
    area
  end

  # -- hierarchy and inheritance --------------------------------------------------

  def test_hierarchy_levels_and_cycles
    make_world
    g = @world.geography
    assert_equal %w[vale north terra multi], g.ancestors("vale").map(&:key)
    e = assert_raises(ValidationError) { g.create("bad", level: "world", name: "x", parent: "vale") }
    assert_match(/cannot be inside a region/, e.message)
    assert_raises(ValidationError) { g.create("x", level: "galaxy", name: "x") }
    assert_raises(ValidationError) { g.reparent(g["terra"], "north") } # level order (and a cycle)
    assert_raises(ValidationError) { g.remove("north") } # has children
    assert_equal "terra", @world.zone_of(@a, "world").key
    assert_equal "terra", @world.map_space(@a.area)
    custom = Geography.new(levels: %w[galaxy system planet])
    custom.create("milky", level: "galaxy", name: "Milky")
    custom.create("sol", level: "system", name: "Sol", parent: "milky")
    assert_equal %w[sol milky], custom.ancestors("sol").map(&:key)
  end

  def test_inheritance_order_lists_rules_restrictions
    make_world
    @a.set_attr("hazards", "mire")
    @a.set_attr("capacity", 3)
    env = @world.env(@a)
    assert_equal(-5, env["temperature"], "continent overrides world")
    assert_equal "temperate", env["climate"], "inherited from world"
    assert_equal "forest", env["terrain"], "area sets terrain"
    assert_equal 40, env["cover"], "terrain default"
    assert_equal(-25, env["light_modifier"], "terrain lighting is a modifier")
    assert_equal %w[mire radiation thorns], env["hazards"], "lists accumulate"
    assert_equal 3, env["capacity"]
    assert_nil @world.env(@b)["capacity"], "capacity is not inherited"
    assert_equal({ "pvp" => false, "magic" => "low" }, @world.rules(@a))
    assert_equal %w[no_recall no_teleport].sort, @world.restrictions(@a).sort
    assert @world.restricted?(@a, "no_teleport")
    @a.set_attr("cover", 5)
    assert_equal 5, @world.env(@a)["cover"], "room attribute overrides terrain default (cache invalidated)"
    @world.geography["north"].replace_env({})
    @world.geo_changed!
    assert_equal 20, @world.env(@a)["temperature"], "zone change visible after invalidation"
  end

  def test_attribute_validation
    assert_raises(ValidationError) { Attributes.check("lighting", 500) }
    assert_raises(ValidationError) { Attributes.check("size", "colossal") }
    assert_raises(ValidationError) { Attributes.check("nonsense", 1) }
    assert_raises(ValidationError) { Attributes.check_hash({ "capacity" => 3 }, inheritable_only: true) }
    assert_equal true, Attributes.check("indoors", "yes")
    assert_equal({ "ore" => 3, "wood" => 2 }, Attributes.check("resources", "ore=3 wood=2"))
    assert_equal [1, 2, 0], Room.check_coords("1 2")
    assert_raises(ValidationError) { Room.check_coords("1") }
  end

  def test_persistence_round_trip_of_world_data
    area = make_world
    @a.set_attr("lighting", 70)
    @a.coords = [5, 6, 1]
    ex = @a.get_exit("east")
    ex.requires = %w[time:night item:glen:key]
    ex.cost = 2
    ex.duration = 1.5
    ex.durability = 10
    ex.targets = %w[glen:a]
    ex.mode = "hourly"
    ex.leave_msg = "$n slips away."
    area.records["shop"] = { "bakery" => Records.check("shop", { "name" => "Bakery", "markup" => 1.2 }) }
    @world.geography.terrains["lava"] = Terrain.check_data("lava", { "symbol" => "%", "movement_cost" => 9 })
    @world.geography.dirty = true
    @store.transaction { |tx| @world.write_snapshot(tx, full: true, all_definitions: true) }

    w2 = World.new(store: Store.new(@dir, fsync: false), events: EventBus.new, scheduler: Scheduler.new)
    w2.content = @content
    w2.load!
    assert_equal @world.geography.to_h, w2.geography.to_h
    assert_equal area.to_h, w2.areas["glen"].to_h
    r = w2.room("glen:a")
    assert_equal [5, 6, 1], r.coords
    assert_equal r, w2.room_at("terra", [5, 6, 1]), "coordinate index rebuilt on load"
    assert_equal @world.env(@a), w2.env(r)
    assert_equal "$n slips away.", r.get_exit("east").leave_msg
  end

  # -- exits and movement ---------------------------------------------------------

  class FakeEnv
    attr_accessor :phase_now, :weather_now, :light_now

    def time_matches?(_room, spec) = spec == phase_now
    def season(_room) = "winter"
    def weather(_room) = weather_now
    def light(_room) = light_now || 50
    def condition?(_room, name) = name == "flooded"
    def clock_for(_room) = Struct.new(:total_hours, :total_days).new(5, 2)
  end

  def actor(name = "Tess", flags: [])
    c = Character.new(id: "c-#{name}", name: name, account_name: name.downcase, flags: flags)
    @world.place_character(c, @a)
    c
  end

  def test_exit_round_trip_and_validation
    ex = Exit.new(direction: "north", to: "a:b", flags: %w[door closed secret one_way])
    ex.requires = "time:night season:!winter state:flooded"
    assert_equal %w[time:night season:!winter state:flooded], ex.requires
    assert_raises(ValidationError) { ex.requires = "bogus:thing" }
    assert_raises(ValidationError) { ex.targets = "not a ref" }
    assert_raises(ValidationError) { Exit.check_mode("sometimes") }
    ex.expires_at = Time.now.to_f + 60
    back = Exit.from_h(ex.to_h)
    assert_equal ex.to_h, back.to_h
    assert back.secret? && back.concealed? && back.temporary? && !back.expired?
  end

  def test_secret_exits_need_discovery
    make_world
    c = actor
    ex = @a.get_exit("east")
    ex.set_flag("secret")
    refute @world.exit_visible?(@a, ex, c)
    e = assert_raises(ValidationError) { @world.plan_move(c, @a, ex) }
    assert_match(/can't go/, e.message)
    c.discover!(@a.id, "east")
    assert @world.exit_visible?(@a, ex, c)
    assert_equal @b, @world.plan_move(c, @a, ex).to
    assert_includes Character.from_h(c.to_h).discovered, "glen:a>east", "discoveries persist"
  end

  # (0.29.0) no_entry was documented as a built-in flag but did nothing:
  # nobody walks in now; the engine's own moves (and staff goto) still can.
  def test_nobody_walks_into_a_no_entry_room
    make_world
    c = actor
    ex = @a.get_exit("east")
    assert @world.plan_move(c, @a, ex)
    @b.set_flag("no_entry")
    err = assert_raises(ValidationError) { @world.plan_move(c, @a, ex) }
    assert_match(/may not go there/, err.message)
    npc = Mobile.new(id: "n-ne", name: "a wanderer")
    @world.register(npc)
    npc.move_to(@a)
    assert_raises(ValidationError) { @world.plan_move(npc, @a, ex) }
    @world.move_actor(c, @b, silent: true) # (what goto and the systems use)
    assert_equal @b, c.room
  end

  def test_conditions_capacity_and_terrain_requirements
    make_world
    env = FakeEnv.new
    @world.environment = env
    @world.role_of = ->(ch) { ch.name == "Boss" ? "admin" : "player" }
    c = actor
    ex = @a.get_exit("east")
    ex.requires = %w[time:night]
    env.phase_now = "day"
    assert_raises(ValidationError) { @world.plan_move(c, @a, ex) }
    env.phase_now = "night"
    assert @world.plan_move(c, @a, ex)
    ex.requires = %w[season:!winter]
    assert_raises(ValidationError) { @world.plan_move(c, @a, ex) }
    ex.requires = %w[state:flooded light:>=40 role:builder]
    assert_raises(ValidationError) { @world.plan_move(c, @a, ex) }
    boss = actor("Boss")
    assert @world.plan_move(boss, @a, ex)
    ex.requires = %w[flag:flying]
    assert_raises(ValidationError) { @world.plan_move(c, @a, ex) }
    c.set_flag("flying")
    assert @world.plan_move(c, @a, ex)
    ex.requires = []

    @b.set_attr("capacity", 1)
    npc = Mobile.new(id: "n-1", name: "a guard")
    @world.register(npc)
    npc.move_to(@b)
    e = assert_raises(ValidationError) { @world.plan_move(c, @a, ex) }
    assert_match(/no room/, e.message)
    @b.set_attr("capacity", nil)

    @b.set_attr("terrain", "water")
    e = assert_raises(ValidationError) { @world.plan_move(c, @a, ex) }
    assert_match(/swim/, e.message)
    c.set_flag("swim")
    assert @world.plan_move(c, @a, ex)

    @b.set_attr("terrain", "bog")
    ex.cost = 1
    ex.duration = 0.5
    plan = @world.plan_move(c, @a, ex)
    assert_equal 4.0, plan.cost, "exit cost + terrain movement cost"
    assert_equal 2.5, plan.duration, "exit duration + terrain travel time"
  end

  def test_dynamic_temporary_and_destructible_exits
    make_world
    @world.environment = FakeEnv.new
    c = actor
    dyn = @world.link(@a, "portal", @a)
    dyn.targets = [@b.id]
    dyn.mode = "hourly" # total_hours 5 -> index 5 % 2 = 1 -> second destination
    assert_equal @b, @world.destination(@a, dyn, c)

    tmp = @world.link_temporary(@b, "north", @a, seconds: 0.05)
    assert @b.get_exit("north")
    sleep 0.08
    @scheduler.run_due
    assert_nil @b.get_exit("north"), "temporary exit removed by the scheduler"

    door = @a.get_exit("east")
    back = @b.get_exit("west")
    [door, back].each do |e|
      %w[door closed locked].each { |f| e.set_flag(f) }
      e.durability = 10
    end
    refute @world.damage_exit(@a, door, 6)
    assert_raises(ValidationError) { @world.plan_move(c, @a, door) }
    assert @world.damage_exit(@a, door, 6)
    assert door.destroyed? && back.destroyed?, "both sides break"
    refute door.closed?, "a destroyed door no longer blocks"
    assert @world.plan_move(c, @a, door)
    @world.repair_exit(@a, door)
    assert door.closed? && back.closed?
    assert_nil tmp.to_h["damage"]
  end

  # -- mapping ----------------------------------------------------------------------

  def test_map_layout_from_exits_coords_and_exploration
    area = make_world
    c = @world.create_room(area, "c", "Room C")
    up = @world.create_room(area, "up", "Loft")
    @world.link(@b, "north", c)
    @world.link(c, "south", @b)
    @world.link(@a, "up", up)
    @world.link(up, "down", @a)
    r = Mapping::Renderer.new(@world)
    pos = r.layout(@a, radius: 5)
    assert_equal [0, 0, 0], pos[@a.id]
    assert_equal [1, 0, 0], pos[@b.id]
    assert_equal [1, 1, 0], pos[c.id]
    assert_equal [0, 0, 1], pos[up.id]
    @a.coords = [10, 10, 0]
    c.coords = [14, 14, 0] # coordinates win over exit-derived positions
    assert_equal [4, 4, 0], r.layout(@a, radius: 5)[c.id]

    player = actor
    map = ANSI.strip(r.local_map(@a, viewer: player))
    assert_includes map, "@"
    assert_includes map, "?", "unexplored neighbour shown as ?"
    player.explore!(@b.id)
    assert_includes ANSI.strip(r.local_map(@a, viewer: player)), "f", "explored forest room shows its terrain symbol"
    loft = ANSI.strip(r.local_map(@a, viewer: player, floor: 1, builder: true))
    assert_includes loft, "floor +1"
    assert_includes ANSI.strip(r.area_map(area)), "Glen"
  end

  # -- calendar -----------------------------------------------------------------------

  def test_calendar_clock
    cal = Calendar.new("t", hours_per_day: 24, minutes_per_hour: 60, days_per_month: 30, epoch_year: 100)
    c = cal.clock(0)
    assert_equal [100, 1, 1, 0, 0, "winter", "night"], [c.year, c.month, c.day, c.hour, c.minute, c.season, c.phase]
    c = cal.clock((cal.seconds_per_month * 5) + (cal.seconds_per_day * 2) + (7 * 3600) + 1800)
    assert_equal [6, 3, 7, 30, "summer", "day"], [c.month, c.day, c.hour, c.minute, c.season, c.phase]
    assert_equal "dusk", cal.phase_of(19)
    assert_equal "night", cal.phase_of(2), "night wraps past midnight"
  end

  # -- generation ----------------------------------------------------------------------

  def test_generators_are_deterministic_and_valid
    Generation::TYPES.each do |type|
      a = Generation.generate(type, key: "gen", seed: 11)
      b = Generation.generate(type, key: "gen", seed: 11)
      c = Generation.generate(type, key: "gen", seed: 12)
      assert_equal a.to_h, b.to_h, "#{type}: same seed, same area"
      refute_equal a.to_h, c.to_h, "#{type}: different seed, different area"
      a.rooms.each_value do |room|
        room.exits.each_value { |ex| assert a.rooms.key?(ex.to), "#{type}: exit to #{ex.to} stays inside" }
        assert room.coords, "#{type}: rooms have coordinates"
      end
      assert_equal a.to_h, World::Publishing.detached_area(JSON.parse(JSON.generate(a.to_h))).to_h, "#{type}: round trip"
    end
    assert_raises(ValidationError) { Generation.generate("forest", key: "x", params: { width: 999 }) }
    assert_raises(ValidationError) { Generation.generate("volcano", key: "x") }
    big = Generation.generate("dungeon", key: "d", seed: 3, params: { rooms: 60, floors: 3 })
    assert_equal 3, big.rooms.values.map { |r| r.coords[2] }.uniq.size, "dungeon floors"
    assert(big.rooms.values.any? { |r| r.exits.key?("down") })
  end

  # -- records, routines, events, diff ----------------------------------------------------

  def test_records_routines_and_schedules
    assert_equal({ "name" => "Bakery", "sells" => %w[town:bread], "markup" => 1.5 },
                 Records.check("shop", { "name" => "Bakery", "sells" => "town:bread", "markup" => "1.5" }))
    assert_raises(ValidationError) { Records.check("shop", { "price_of_tea" => 1 }) }
    assert_raises(ValidationError) { Records.check("nonsense", {}) }
    Records.custom = { "bounty" => { "reward" => :int } }
    assert_equal({ "reward" => 5 }, Records.check("bounty", { "reward" => "5" }))
    Records.custom = {}

    steps = RoutineRunner.check_data("routine", [{ "at" => "06:30", "goto" => "town:market", "say" => "Bread!" }])
    assert_equal 6, steps.first["at"]
    assert_raises(ValidationError) { RoutineRunner.check_data("routine", [{ "at" => "noon" }]) }
    assert_raises(ValidationError) { RoutineRunner.check_data("route", { "rooms" => ["only:one"] }) }
    assert_raises(ValidationError) { RoutineRunner.check_data("reactions", { "mood" => {} }) }

    assert_equal [:every, 1800], WorldEvents.parse_schedule("every 30m")
    assert_equal [:daily, 6], WorldEvents.parse_schedule("daily 06:00")
    assert_equal [:phase, "dusk"], WorldEvents.parse_schedule("phase dusk")
    assert_raises(ValidationError) { WorldEvents.parse_schedule("every 2s") }
    assert_raises(ValidationError) { WorldEvents.parse_schedule("sometimes") }

    old = { "name" => "A", "rooms" => [{ "id" => "x:a", "name" => "A" }, { "id" => "x:b", "name" => "B" }] }
    new = { "name" => "B", "rooms" => [{ "id" => "x:a", "name" => "A2" }, { "id" => "x:c", "name" => "C" }] }
    diff = Building::Workspace.diff(old, new)
    assert_includes diff, "+ room x:c (C)"
    assert_includes diff, "- room x:b"
    assert_includes diff, "~ room x:a: name"
    assert(diff.any? { |l| l.start_with?("~ area name") })
  end

  def test_publishing_keeps_contents_and_evacuates_removed_rooms
    area = make_world
    c = actor
    item = Item.new(id: "i-1", name: "a cup")
    @world.register(item)
    item.move_to(@b)
    draft = World::Publishing.detached_area(JSON.parse(JSON.generate(area.to_h)))
    draft.rooms["glen:a"].name = "Renamed A"
    draft.rooms.delete("glen:b")
    draft.rooms["glen:a"].exits.clear
    n = Room.new(id: "glen:n", name: "New", area: draft)
    draft.rooms[n.id] = n
    @world.apply_area(draft)
    assert_equal "Renamed A", @world.room("glen:a").name
    assert_same @a, @world.room("glen:a"), "live room object kept"
    assert_equal @a, c.room, "player stays where they were"
    assert_nil @world.room("glen:b")
    assert_equal @a, item.room, "contents of removed rooms are moved, not lost"
    assert @world.room("glen:n")
    assert_empty @world.integrity_report
  end
end
