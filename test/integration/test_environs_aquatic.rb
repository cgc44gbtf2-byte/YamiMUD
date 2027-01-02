# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../environs_support"

# (1.1.5) Water: swimming, diving, currents, buoyancy; boats, their hulls,
# breaches, flooding, pumps, sinking and raising; submarines and airlocks.
class TestEnvironsAquatic < Minitest::Test
  include EnvironsSupport

  def boot_water(phase: ENV["TEST_PHASE"] || "day", **o) = environs_boot("aquatic", **o).tap { fair_weather!(phase: phase) }


  def at!(c, id) = @world.move_actor(c, rm(id), silent: true)
  def drive(v, dir, by) = @vs.drive(v, dir, by: by)
  def hull(v) = @rpg.resource_value(v, "hull").to_f

  # -- swimming --------------------------------------------------------------------------------------------

  def test_swimming_costs_stamina_and_gets_easier_with_fins
    boot_water
    a = walker("Aria", "saltmere:quay")
    assert_match(/swim|water/i, type(a, "north", wait: 8))
    assert_equal "saltmere:basin", a.room.id
    assert_equal "swim", @env.way(a, @env.at(a.room)).id
    assert_operator stamina(a), :<, 100
    _, slow = @env.figures(a, rm("saltmere:basin"), rm("saltmere:basin").get_exit("north"), rm("saltmere:mouth"), 2.0, 1.0)
    fins = @world.spawn("saltmere:fins", into: a)
    @engine.gear.equip(a, fins)
    _, fast = @env.figures(a, rm("saltmere:basin"), rm("saltmere:basin").get_exit("north"), rm("saltmere:mouth"), 2.0, 1.0)
    assert_operator fast, :<, slow
  end

  def test_diving_needs_depth_and_skill
    boot_water
    a = walker("Aria", "saltmere:basin")
    type(a, "dive", wait: 8)
    assert_equal "saltmere:basin_floor", a.room.id
    assert_match(/hold your breath|breath/i, said(a))
    type(a, "surface", wait: 8)
    assert_equal "saltmere:basin", a.room.id
    at!(a, "saltmere:open_sea")
    assert_match(/deep/, type(a, "dive", wait: 3), "150 meters are too much for anyone without training")
    assert_equal "saltmere:open_sea", a.room.id
  end

  def test_a_strong_current_carries_off_who_lies_still
    boot_water
    a = walker("Aria", "saltmere:strait")
    type(a, "float")
    pump(40, step: 0.5)
    assert_equal "saltmere:open_sea", a.room.id
    assert_match(/current/i, said(a))
  end

  def test_what_one_carries_decides_whether_one_floats
    boot_water
    a = walker("Aria", "saltmere:bay")
    assert_operator @env.buoyancy(a), :>, 0
    vest = @world.spawn("saltmere:life_vest", into: a)
    @engine.gear.equip(a, vest)
    light = @env.buoyancy(a)
    assert_operator light, :>, 15
    4.times { @world.spawn("saltmere:plate", into: a) }
    assert_operator @env.buoyancy(a), :<, light
    @engine.gear.unequip(a, vest)
    8.times { @world.spawn("saltmere:plate", into: a) }
    assert_operator @env.buoyancy(a), :<, 0
    assert_match(/too heavy/, type(a, "float"))
    type(a, "sink")
    pump(12, step: 0.5)
    assert_equal "saltmere:bay_floor", a.room.id
  end

  # -- boats ---------------------------------------------------------------------------------------------------

  def test_a_rowboat_goes_where_there_is_water_and_calm
    boot_water
    a = walker("Aria", "saltmere:basin")
    v = vessel("saltmere:rowboat", "saltmere:basin", a, at_pos: "oars")
    assert_equal "rowboat", @env.hull_of(v).id
    assert @vs.powered?(v), "oars need no starting"
    drive(v, "north", a)
    pump(20, step: 0.5)
    assert_equal "saltmere:mouth", v.room.id
    e = assert_raises(YamiMUD::ValidationError) { @vs.mode_problem(v, @vs.defs.mode("rowing"), rm("saltmere:gate")).then { |w| raise YamiMUD::ValidationError, w } }
    assert_match(/no water/, e.message)
    assert_match(/too rough/, @vs.mode_problem(v, @vs.defs.mode("rowing"), rm("saltmere:open_sea")))
    assert_nil @vs.mode_problem(v, @vs.defs.mode("rowing"), rm("saltmere:quay")), "at a dock it may lie on land"
  end

  def test_draft_and_shallow_water
    boot_water
    v = vessel("saltmere:freighter", "saltmere:basin")
    assert_match(/too shallow/, @env.hull_problem(v, @vs.defs.mode("cruising"), rm("saltmere:marsh")))
    assert_nil @env.hull_problem(v, @vs.defs.mode("cruising"), rm("saltmere:mouth"))
  end

  def test_sails_need_wind
    boot_water
    v = vessel("saltmere:sloop", "saltmere:bay")
    rm("saltmere:mouth").set_attr("wind", "south 30")
    geo!
    fair, = @env.step_factors(v, v.room, "south", rm("saltmere:mouth"))
    rm("saltmere:mouth").set_attr("wind", "north 30")
    geo!
    foul, = @env.step_factors(v, v.room, "south", rm("saltmere:mouth"))
    rm("saltmere:mouth").set_attr("wind", nil)
    geo!
    still, = @env.step_factors(v, v.room, "south", rm("saltmere:mouth"))
    assert_operator fair, :<, foul
    assert_operator foul, :<, still
  end

  def test_the_anchor_holds
    boot_water
    a = walker("Aria", "saltmere:strait")
    v = vessel("saltmere:launch", "saltmere:strait", a)
    type(a, "anchor down")
    pump(40, step: 0.5)
    assert_equal "saltmere:strait", v.room.id
    @vs.power_on(v, by: a)
    assert_match(/anchor/, assert_raises(YamiMUD::ValidationError) { drive(v, "west", a) }.message)
    @vs.power_off(v, by: a)
    type(a, "anchor up")
    pump(40, step: 0.5)
    assert_equal "saltmere:open_sea", v.room.id, "the engine is off: the current takes it"
    assert_same v.room, a.room
  end

  # -- holes -------------------------------------------------------------------------------------------------------

  def test_a_breach_lets_water_in_and_pumps_keep_it_out
    boot_water
    a = walker("Aria", "saltmere:bay")
    v = vessel("saltmere:freighter", "saltmere:bay", a, at_pos: "captain")
    @env.breach!(v, "hold")
    @env.bulkheads(v, true)
    pump(60, step: 1)
    assert_operator @env.cell(v, "hold")["w"].to_f, :>, 20
    assert_equal 0.0, @env.cell(v, "engine_room")["w"].to_f, "a watertight door is one"
    assert_operator @env.listing(v), :>, 0
    refute @env.ship(v)["sunk"]
    @vs.power_on(v, by: a)
    dry = @env.cell(v, "hold")["w"].to_f
    @env.seal_breach(v, "hold")
    pump(120, step: 1)
    assert_operator @env.cell(v, "hold")["w"].to_f, :<, dry
  end

  # (1.1.6) no power at all for the pumps was as good as what they are made for
  def test_pumps_do_as_much_as_they_get_power_for
    boot_water
    a = walker("Aria", "saltmere:bay")
    v = vessel("saltmere:freighter", "saltmere:bay", a, at_pos: "captain")
    @vs.power_on(v, by: a)
    @env.bulkheads(v, true)
    @vs.allocate(a, v, "propulsion", 20)
    drained = lambda do |share|
      @vs.allocate(a, v, "life_support", share) if share
      @env.set_cell(v, "hold", w: 90)
      @env.touch_ship(v)
      pump(2, step: 1)
      before = @env.cell(v, "hold")["w"].to_f
      pump(20, step: 1)
      (before - @env.cell(v, "hold")["w"].to_f).round(3)
    end
    normal = drained.(20)
    assert_operator normal, :>, 5
    assert_in_delta normal / 4, drained.(5), normal * 0.15, "a quarter of the power, a quarter of the water"
    assert_equal 0.0, drained.(0), "no power, no water out"
    assert_equal 0.0, @env.pump_rate(v)
    assert_operator drained.(0.5), :>, 0
    assert_operator drained.(40), :>, normal
    # what one is told
    @vs.allocate(a, v, "life_support", 0)
    assert_match(/The pumps get no power from life support/, @env.vessel_text(v).join("\n"))
    assert_match(/pumps are on, but life support has no power for them/, type(a, "pumps on"))
    # power again: they work without anything else being done
    pump(60, step: 1)
    assert_match(/life.support/i, type(a, "power life_support 20"))
    before = @env.cell(v, "hold")["w"].to_f
    pump(20, step: 1)
    assert_operator @env.cell(v, "hold")["w"].to_f, :<, before - 5
    assert_match(/^The pumps are on\.$/, type(a, "pumps on"))
    refute_match(/pumps/, @env.vessel_text(v).join("\n"))
    # switched off, and without an engine
    type(a, "pumps off")
    assert_equal 0.0, drained.(nil)
    type(a, "pumps on")
    @vs.power_off(v, by: a)
    assert_equal 0.0, drained.(nil)
    assert_match(/They work when .* has power/, type(a, "pumps on"))
  end

  # A design that gives the channel nothing of its own accord.
  def test_a_share_of_nothing_is_nothing
    boot_water(own: <<~PACK)
      power_system :mean_engine, name: "Mean engine", channels: %w[propulsion life_support], base: 50, default: { propulsion: 100, life_support: 0 }
    PACK
    a = walker("Aria", "saltmere:bay")
    v = vessel("saltmere:freighter", "saltmere:bay", a, at_pos: "captain")
    mean = @vs.defs.power("mean_engine")
    @vs.define_singleton_method(:power_def) { |_v| mean }
    @vs.power_on(v, by: a)
    assert_equal 0.0, @env.pump_rate(v)
    @vs.allocate(a, v, "propulsion", 50)
    @vs.allocate(a, v, "life_support", 50)
    assert_operator @env.pump_rate(v), :>, 0
  end

  def test_a_hole_is_patched_by_hand
    boot_water
    a = walker("Aria", "saltmere:bay")
    v = vessel("saltmere:freighter", "saltmere:bay")
    @env.breach!(v, "hold")
    @world.move_actor(a, @vs.interior_room(v, "hold"), silent: true)
    assert_match(/start to patch/, type(a, "patch"))
    pump(10, step: 0.5)
    assert_empty @env.breaches(v)
  end

  def test_a_ship_full_of_water_sinks_and_nobody_goes_with_it
    boot_water
    a = walker("Aria", "saltmere:bay")
    b = walker("Bram", "saltmere:bay")
    v = vessel("saltmere:freighter", "saltmere:bay", a, at_pos: "captain")
    @world.move_actor(b, @vs.interior_room(v, "hold"), silent: true)
    crate = @world.spawn("saltmere:manganese", into: @vs.interior_room(v, "hold"))
    sunk = []
    @engine.events.subscribe(:vessel_sunk, owner: self) { |e| sunk << e[:vehicle] }
    @env.bulkheads(v, false)
    3.times { @env.breach!(v, "hold", size: 5) }
    pump(300, step: 1)
    assert @env.ship(v)["sunk"], "water: #{@env.flooding(v)}"
    assert_equal [v], sunk, "once"
    assert_equal "saltmere:bay_floor", v.room.id
    [a, b].each { |c| assert_equal "saltmere:bay", c.room.id }
    assert @vs.destroyed?(v)
    assert crate.world, "what was in it is still in it"
    # its rooms are full of water, and a diver can look round in them
    d = walker("Dana", "saltmere:bay_floor")
    skill(d, "diving", 300)
    lamp(d)
    type(d, "board freighter")
    assert_equal "deck", @env.cell_of(d, v), d.session.text
    assert_equal ["underwater", 100.0], [@env.place_of(d).medium, @env.cell(v, "hold")["w"]]
    assert_match(/Nothing works here/, type(d, "pilot freighter"))
    type(d, "exit")
    assert_equal "saltmere:bay_floor", d.room.id
    # brought up again: the same ship, once
    tug = vessel("saltmere:launch", "saltmere:bay", a, at_pos: "helm")
    raised = @env.refloat(a, "freighter")
    assert_same v, raised
    assert_equal "saltmere:bay", v.room.id
    assert_equal 1, @vs.vehicles.count { |x| x.proto_id == "saltmere:freighter" && x.room&.id == "saltmere:bay" }
    refute @env.ship(v)["sunk"]
    assert tug.world
  end

  def test_other_ways_to_sink
    boot_water
    raft = vessel("saltmere:raft", "saltmere:bay")
    @env.sink!(raft)
    assert_equal "saltmere:bay", raft.room.id, "stranded, not gone"
    @engine.events.subscribe(:vessel_sinking, owner: self) { |e| e.cancel!("Not today.") if e[:vehicle].proto_id == "saltmere:sloop" }
    sloop = vessel("saltmere:sloop", "saltmere:bay")
    @env.sink!(sloop)
    refute @env.ship(sloop)["sunk"], "a game's own rule may stop it"
  end

  # -- under water ----------------------------------------------------------------------------------------------------

  def test_a_submarine_dives_to_its_limit_and_no_further
    boot_water
    a = walker("Aria", "saltmere:open_sea")
    v = vessel("saltmere:submarine", "saltmere:open_sea", a, at_pos: "captain")
    @vs.power_on(v, by: a)
    pump(5, step: 0.5)
    type(a, "dive")
    pump(40, step: 0.5)
    assert_equal "saltmere:deep", v.room.id, said(a)[-600..]
    type(a, "dive")
    pump(40, step: 0.5)
    assert_equal "saltmere:sea_floor", v.room.id
    assert_equal 1.0, @env.place_of(a)["pressure"]
    refute_equal "saltmere:trench", v.room.id
    e = assert_raises(YamiMUD::ValidationError) { drive(v, "north", a) }
    assert_match(/700 m deep.*stands 400 m/, e.message)
    before = hull(v)
    @env.override(v, true, by: a)
    assert_match(/700/, assert_raises(YamiMUD::ValidationError) { drive(v, "north", a) }.message, "half as deep again, and no more")
    @env.config("x")
    @vs.relocate(v, rm("saltmere:trench"), direction: "north")
    pump(8, step: 0.5)
    assert_operator hull(v), :<, before, "the pressure crushes it"
  end

  def test_out_through_the_airlock_and_back
    boot_water
    a = walker("Aria", "saltmere:bay_floor")
    v = vessel("saltmere:submarine", "saltmere:bay_floor")
    @world.move_actor(a, @vs.interior_room(v, "airlock"), silent: true)
    @vs.power_on(v)
    @env.bulkheads(v, false)
    assert_raises(YamiMUD::ValidationError) { @env.check_hatch!(a, v, :out) }
    @env.bulkheads(v, true)
    tank = @world.spawn("saltmere:tank", into: a)
    @engine.gear.equip(a, tank)
    skill(a, "diving", 300)
    lamp(a)
    type(a, "exit")
    assert_equal "saltmere:bay_floor", a.room.id, said(a)[-400..]
    assert_operator @env.cell(v, "airlock")["w"].to_f, :>, 90, "the lock is full of water"
    assert_equal 0.0, @env.cell(v, "control")["w"].to_f
    type(a, "board submarine")
    assert_equal "airlock", @env.cell_of(a, v)
    pump(120, step: 1)
    assert_operator @env.cell(v, "airlock")["w"].to_f, :<, 5, "the pumps empty it"
  end
end
