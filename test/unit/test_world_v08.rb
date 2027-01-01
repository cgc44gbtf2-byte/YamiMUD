# frozen_string_literal: true

require_relative "../test_helper"

# 0.8.0 internals: exact shortest paths, NPC pace, definition JSON caching
# and versions, sliced jobs, geography validation and gameplay rules.
class TestWorldV08Unit < Minitest::Test
  include YamiMUD

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def teardown
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    super
  end

  def boot(extra = {})
    cfg = build_config(@root, YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[worldkit], "start_room" => "t:a" } }, extra))
    @engine = Engine.new(cfg).boot!
    @world = @engine.world
  end

  def bare_world
    World.new(store: Store.new(tmpdir, fsync: false), events: EventBus.new, scheduler: Scheduler.new)
  end

  # -- paths ---------------------------------------------------------------------

  def grid(w, n, density: 0.6, portals: 0, seed: 1)
    rng = Random.new(seed)
    area = w.create_area("g", "G")
    rooms = {}
    n.times do |x|
      n.times do |y|
        r = w.create_room(area, "r#{x}_#{y}", "R")
        r.coords = [x, y, 0]
        w.index_coords(r)
        rooms[[x, y]] = r
      end
    end
    dirs = { [1, 0] => "east", [-1, 0] => "west", [0, 1] => "north", [0, -1] => "south",
             [1, 1] => "northeast", [-1, -1] => "southwest", [1, -1] => "southeast", [-1, 1] => "northwest" }
    rooms.each do |(x, y), r|
      dirs.each { |(dx, dy), d| (t = rooms[[x + dx, y + dy]]) && rng.rand < density && w.link(r, d, t) }
    end
    portals.times { |i| w.link(rooms.values.sample(random: rng), "portal#{i}", rooms.values.sample(random: rng)) }
    w.geo_changed!
    [area, rooms.values]
  end

  def bfs_length(w, a, b)
    prev = w.send(:bfs, a, b, 1_000_000)
    prev && w.send(:unwind, prev, b).size
  end

  def test_coordinate_paths_are_shortest
    [[0, 1], [6, 2], [0, 3]].each do |portals, seed|
      w = bare_world
      area, rooms = grid(w, 24, portals: portals, seed: seed)
      rng = Random.new(seed)
      refute_nil w.space_span(w.map_space(area)), "a closed coordinate space uses A*"
      150.times do
        a = rooms.sample(random: rng)
        b = rooms.sample(random: rng)
        expected = bfs_length(w, a, b)
        if expected.nil?
          assert_nil w.path(a, b), "#{a.id} -> #{b.id} is unreachable"
        else
          assert_equal expected, w.path(a, b)&.size, "#{a.id} -> #{b.id}"
        end
      end
    end
  end

  # 0.10.0: exits that leave the area defeat the space-wide bound; paths
  # inside the area then use A* bounded by the area's own span, and are
  # still shortest.
  def test_areas_with_exits_out_use_astar_inside
    w = bare_world
    area, rooms = grid(w, 24, seed: 4)
    other = w.create_area("o", "Other")
    far = w.create_room(other, "far", "Far away")
    far.coords = [500, 500, 0]
    w.index_coords(far)
    w.link(rooms.first, "gate", far)
    w.link(far, "back", rooms.first)
    w.geo_changed!
    assert_nil w.space_span(w.map_space(area))
    refute_nil w.area_span(area)
    rng = Random.new(4)
    150.times do
      a = rooms.sample(random: rng)
      b = rooms.sample(random: rng)
      next if a.equal?(b)

      expected = bfs_length(w, a, b)
      expected.nil? ? assert_nil(w.path(a, b)) : assert_equal(expected, w.path(a, b)&.size, "#{a.id} -> #{b.id}")
    end
  end

  def test_open_spaces_fall_back_to_breadth_first
    w = bare_world
    area, rooms = grid(w, 6)
    loose = w.create_room(area, "loose", "No coordinates")
    w.link(rooms.first, "in", loose)
    w.link(loose, "out", rooms.last)
    w.geo_changed!
    assert_nil w.space_span(w.map_space(area))
    assert_equal 2, w.path(rooms.first, rooms.last).size # through the room without coordinates
  end

  # -- NPC pace -------------------------------------------------------------------

  def test_npc_speed_and_terrain_travel_time
    boot
    area = @world.areas["t"] || @world.create_area("t", "T")
    a = @world.room("t:a")
    b = @world.create_room(area, "b", "B")
    c = @world.create_room(area, "c", "C")
    @world.link(a, "east", b)
    @world.link(b, "east", c)
    
    proto = @world.create_prototype(area, "walker", "npc", "name" => "a walker")
    proto["speed"] = 7
    npc = @world.spawn("t:walker", into: a)
    r = @engine.routines
    r.send(:walk_to, npc, "t:c")
    task = r.instance_variable_get(:@walk_tasks)[npc]
    assert_operator task.at - @engine.scheduler.now, :<=, 7.5
    r.send(:step, npc) # a -> b: no travel time on plain ground
    assert_equal b, npc.room
    task = r.instance_variable_get(:@walk_tasks)[npc]
    assert_in_delta 7.0, task.at - @engine.scheduler.now, 0.1
    assert_equal 7.0, r.send(:pace, npc)
    # Slow ground: crossing into it takes its travel time first.
    swamp = @world.terrain("peak")
    if swamp && swamp.travel_time.to_f >= 0.5
      c.set_attr("terrain", "peak")
      r.send(:step, npc)
      assert_equal b, npc.room, "still crossing"
      task = r.instance_variable_get(:@walk_tasks)[npc]
      assert_in_delta swamp.travel_time.to_f, task.at - @engine.scheduler.now, 0.1
      r.send(:step, npc, travelled: true)
      assert_equal c, npc.room
    end
    proto["speed"] = nil
    assert_equal 3.0, r.send(:pace, npc) # world.npc_step_seconds
    assert_raises(ValidationError) { proto["speed"] = 0.1 }
    assert_raises(ValidationError) { @world.create_prototype(area, "rock", "item")["speed"] = 2 }
  end

  # -- definition JSON and versions ----------------------------------------------------

  def test_cached_definition_json_matches_full_serialisation
    w = bare_world
    area = w.create_area("c", "C")
    rooms = Array.new(20) { |i| w.create_room(area, "r#{i}", "Room #{i}") }
    check = -> { assert_equal JSON.generate(area.to_h), area.definition_json }
    check.()
    v = area.def_version
    w.link(rooms[0], "east", rooms[1])
    check.()
    rooms[2].name = "Renamed"
    check.()
    rooms[3].set_flag("sacred")
    check.()
    rooms[4]["note"] = "hi"
    check.()
    rooms[5].set_attr("terrain", "forest")
    check.()
    w.unlink(rooms[0], "east")
    check.()
    w.create_prototype(area, "thing", "item", "value" => 3)
    check.()
    w.add_reset(area, type: "item", proto: "c:thing", room: "c:r1")
    check.()
    area.name = "Changed"
    area.meta_changed!
    check.()
    assert_operator area.def_version, :>, v
    # A detached copy shares room JSON and yields the same document.
    copy, version = Building::Workspace.detached_copy(area)
    assert_equal area.def_version, version
    assert_equal JSON.parse(area.definition_json).except("version"), JSON.parse(copy.definition_json).except("version")
  end

  def test_publish_skips_unchanged_rooms_and_keeps_identity
    w = bare_world
    area = w.create_area("p", "P")
    rooms = Array.new(50) { |i| w.create_room(area, "r#{i}", "Room #{i}") }
    area.definition_json
    copy, = Building::Workspace.detached_copy(area)
    copy.rooms["p:r7"].name = "Seven"
    copy.room_changed(copy.rooms["p:r7"])
    copy.warm_json!
    calls = 0
    w.define_singleton_method(:copy_room) do |*args|
      calls += 1
      super(*args)
    end
    w.apply_area(copy)
    assert_equal 1, calls
    assert_same rooms[7], w.room("p:r7")
    assert_equal "Seven", w.room("p:r7").name
    assert_equal JSON.generate(area.to_h), area.definition_json
  end

  # -- sliced jobs ---------------------------------------------------------------------

  def test_jobs_run_in_slices_and_report_results
    jobs = Jobs.new(slice_ms: 1)
    log = []
    jobs.start("count", work: lambda {
      200.times do |i|
        t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        nil while Process.clock_gettime(Process::CLOCK_MONOTONIC) - t < 0.0002
        Jobs.checkpoint
        log << i
      end
      :ok
    }, done: ->(r, e) { log << [r, e] })
    runs = 0
    while jobs.pending? && runs < 10_000
      jobs.run
      runs += 1
    end
    assert_operator runs, :>, 5, "the work was spread over several slices"
    assert_equal [:ok, nil], log.last
    jobs.start("fail", work: -> { raise ValidationError, "nope" }, done: ->(r, e) { log << [r, e&.message] })
    jobs.drain!
    assert_equal [nil, "nope"], log.last
    Jobs.checkpoint # outside a job: nothing happens
  end

  # (1.1.4) Many jobs share the slice: the loop is not held longer because
  # there are more of them, and each gets its turn.
  def test_many_jobs_take_turns_within_one_slice
    jobs = Jobs.new(slice_ms: 2)
    spin = lambda do |ms|
      t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      nil while (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) * 1000 < ms
    end
    ran = Hash.new(0)
    30.times { |i| jobs.start("j#{i}", work: lambda {
      40.times do
        spin.call(1)
        ran[i] += 1
        Jobs.checkpoint
      end
    }, done: ->(_, _) {}) }
    held = Array.new(45) do
      t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      jobs.run
      (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) * 1000
    end
    assert_operator held.sort[22], :<, 10, "about a slice, not a turn for each of thirty"
    assert_equal 30, ran.size, "all of them have had a turn"
    assert_operator ran.values.max - ran.values.min, :<=, 8, "and none much more than another: #{ran}"
    done = 0
    while jobs.pending? && done < 100_000
      jobs.run
      done += 1
    end
    assert_equal [40], ran.values.uniq
  end

  # -- geography ------------------------------------------------------------------------

  def test_geography_validation
    boot
    geo = @world.geography.copy
    geo.create("u", level: "universe", name: "U")
    geo.create("w", level: "world", name: "W", parent: "u")
    report = @engine.workspace.validate_geo(geo)
    assert report.ok?, report.lines.inspect
    geo["u"].parent = "w" # a loop
    geo.terrains["bad"] = { "symbol" => "too long" }
    report = @engine.workspace.validate_geo(geo)
    assert(report.errors.any? { |e| e.include?("loop") || e.include?("cannot be inside") })
    assert(report.errors.any? { |e| e.include?("terrain bad") })
    copy = Geography.detached(@world.geography.to_h, levels: @world.geography.levels)
    assert_equal @world.geography.to_h, copy.to_h
  end

  # -- gameplay rules ---------------------------------------------------------------------

  def test_objective_requirement_and_reward_parsing
    o = Gameplay::Rules.objective("collect:town:apple:3")
    assert_equal ["collect", "town:apple", 3], [o.kind, o.ref, o.count]
    o = Gameplay::Rules.objective("deliver:town:apple")
    assert_equal ["town:apple", 1], [o.ref, o.count]
    assert_equal "town:square", Gameplay::Rules.objective("visit:town:square").ref
    assert_raises(ValidationError) { Gameplay::Rules.objective("visit:nowhere") }
    assert_raises(ValidationError) { Gameplay::Rules.objective("collect:town:apple:0") }
    r = Gameplay::Rules.requirement("faction:guild>=50")
    assert_equal ["guild", ">=", 50], [r.ref, r.op, r.value]
    assert_raises(ValidationError) { Gameplay::Rules.requirement("faction:guild") }
    assert_equal [["Outcast", -500], ["Friend", 200]], Gameplay::Rules.ranks(%w[Friend:200 Outcast:-500])
    Gameplay::Rules.check_rewards("coins" => 5, "items" => ["a:b"], "reputation" => { "g" => -10 }, "flags" => ["x"])
    assert_raises(ValidationError) { Gameplay::Rules.check_rewards("items" => "a:b") }
    assert_raises(ValidationError) { Records.check("quest", "objectives" => ["dance:a:b"]) }
    assert_raises(ValidationError) { Records.check("shop", "markup" => 500) }
  end

  def test_wallet_and_reputation_persist_in_character_documents
    c = Character.new(id: "c1", name: "Ann", account_name: "ann")
    c.adjust_balance("coins", 25)
    assert_raises(ValidationError) { c.adjust_balance("coins", -26) }
    c.adjust_reputation("guild", 5000)
    c.quest_log["completed"]["q"] = 2
    back = Character.from_h(JSON.parse(JSON.generate(c.to_h)))
    assert_equal 25, back.balance("coins")
    assert_equal 1000, back.standing("guild")
    assert_equal 2, back.quest_log["completed"]["q"]
  end
end
