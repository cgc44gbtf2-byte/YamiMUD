# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../environs_support"

# (1.1.5) The air: falling, gliding, flying, parachutes; aircraft and their
# runways, ceilings, wind, stalls and landings.
class TestEnvironsFlight < Minitest::Test
  include EnvironsSupport

  def boot_air(**o)
    environs_boot("aviation", **o)
    fair_weather!
  end


  def drive(v, dir, by) = @vs.drive(v, dir, by: by)
  def fail_of(&blk) = assert_raises(YamiMUD::ValidationError, &blk).message

  def test_nobody_walks_into_the_sky
    boot_air
    a = walker("Aria", "skyfield:runway")
    assert_match(/nothing under your feet|would have to fly/i, type(a, "up", wait: 3))
    assert_equal "skyfield:runway", a.room.id
    wings = @world.spawn("skyfield:wings", into: a)
    @engine.gear.equip(a, wings)
    type(a, "up", wait: 6)
    assert_equal "skyfield:low", a.room.id
    pump(10, step: 0.5)
    assert_equal "skyfield:low", a.room.id, "wings hold one up"
    @engine.gear.unequip(a, wings)
    pump(6, step: 0.5)
    assert_equal "skyfield:runway", a.room.id
    assert_match(/You fall!.*hit the ground hard/m, said(a))
    assert_operator health(a), :<, 100
  end

  def test_two_rooms_hurt_more_than_one_and_a_parachute_not_at_all
    boot_air
    falls = { "skyfield:low" => nil, "skyfield:high" => nil }.keys.map do |id|
      c = walker(id == "skyfield:low" ? "Bram" : "Cora", id)
      pump(12, step: 0.5)
      assert_equal "skyfield:runway", c.room.id
      100 - health(c)
    end
    assert_operator falls[1], :>, falls[0]
    d = walker("Dana", "skyfield:runway")
    @engine.gear.equip(d, @world.spawn("skyfield:parachute", into: d))
    @world.move_actor(d, rm("skyfield:high"), silent: true)
    pump(12, step: 0.5)
    assert_equal ["skyfield:runway", 100.0], [d.room.id, health(d)]
    assert_match(/parachute/i, said(d))
  end

  def test_gliding_goes_down_slowly_and_unhurt
    boot_air
    a = walker("Aria", "skyfield:runway")
    @engine.gear.equip(a, @world.spawn("skyfield:hang_glider", into: a))
    @world.move_actor(a, rm("skyfield:high"), silent: true)
    pump(3, step: 0.5)
    assert_equal "skyfield:high", a.room.id
    type(a, "north", wait: 3)
    assert_includes %w[skyfield:high_north skyfield:low_north], a.room.id, "one steers while one glides"
    pump(30, step: 0.5)
    assert_equal "skyfield:foothills", a.room.id
    assert_equal 100.0, health(a)
  end

  def test_a_wing_ability_and_a_flag_do_the_same_as_equipment
    boot_air
    a = walker("Aria", "skyfield:runway")
    a.set_flag("flying")
    @env.changed(a)
    type(a, "up", wait: 5)
    assert_equal "skyfield:low", a.room.id
    a.clear_flag("flying")
    @env.changed(a)
    @env.grant(a, "fly", seconds: 5)
    pump(3, step: 0.5)
    assert_equal "skyfield:low", a.room.id
    pump(8, step: 0.5)
    assert_equal "skyfield:runway", a.room.id, "the spell has ended"
  end

  def test_an_airplane_needs_a_runway_and_speed
    boot_air
    a = walker("Aria", "skyfield:runway")
    v = vessel("skyfield:trainer", "skyfield:runway", a, at_pos: "front")
    @vs.power_on(v, by: a)
    type(a, "accelerate 90")
    type(a, "up")
    pump(8, step: 0.5)
    assert_equal "skyfield:low", v.room.id, said(a)[-500..]
    assert_same v.room, a.room
    assert_equal 100.0, health(a)
    type(a, "north")
    pump(8, step: 0.5)
    assert_equal "skyfield:low_north", v.room.id
    pump(40, step: 1)
    assert_equal "skyfield:low_north", v.room.id
    # too slow: it stalls and comes down
    type(a, "south")
    pump(8, step: 0.5)
    type(a, "accelerate 10")
    pump(60, step: 1)
    assert_equal "skyfield:runway", v.room.id, "it glided down"
    assert_match(/glides down/, said(a))
    assert_equal 160.0, @rpg.resource_value(v, "hull").to_f, "on a runway"
  end

  def test_where_aircraft_may_land_and_how_high_they_go
    boot_air
    mode = @vs.defs.mode("powered_flight")
    v = vessel("skyfield:trainer", "skyfield:ridge")
    assert_match(/runway/, @env.hull_problem(v, mode, rm("skyfield:platform")))
    h = vessel("skyfield:helicopter", "skyfield:ridge")
    assert_nil @env.hull_problem(h, @vs.defs.mode("rotor_flight"), rm("skyfield:platform"))
    hi = vessel("skyfield:trainer", "skyfield:high")
    assert_match(/9000 m high.*up to 4500 m/, @env.hull_problem(hi, mode, rm("skyfield:upper")))
    c = vessel("skyfield:courier", "skyfield:high")
    assert_nil @env.hull_problem(c, mode, rm("skyfield:upper"))
    up = vessel("skyfield:trainer", "skyfield:apron")
    assert_match(/runway|not made|no way/, @env.hull_problem(up, mode, rm("skyfield:low")))
    rm("skyfield:ridge").set_attr("wind", "south 95")
    geo!
    assert_match(/wind is too strong/, @env.hull_problem(hi, mode, rm("skyfield:ridge")))
  end

  def test_wind_helps_and_hinders
    boot_air
    v = vessel("skyfield:airship", "skyfield:low")
    with, = @env.step_factors(v, v.room, "north", rm("skyfield:low_north"))
    rm("skyfield:low_north").set_attr("wind", "south 25")
    geo!
    against, cost = @env.step_factors(v, v.room, "north", rm("skyfield:low_north"))
    assert_operator with, :<, 1
    assert_operator against, :>, 1
    assert_operator cost, :>, 1
  end

  def test_a_helicopter_without_power_falls_hard
    boot_air
    a = walker("Aria", "skyfield:runway")
    v = vessel("skyfield:helicopter", "skyfield:runway", a)
    @vs.power_on(v, by: a)
    type(a, "up")
    pump(10, step: 0.5)
    assert_equal "skyfield:low", v.room.id, said(a)[-400..]
    pump(20, step: 1)
    assert_equal "skyfield:low", v.room.id, "it hovers"
    before = @rpg.resource_value(v, "hull").to_f
    @vs.power_off(v, by: a)
    pump(20, step: 0.5)
    assert_equal "skyfield:runway", v.room.id
    assert_match(/is falling!/, said(a))
    assert_operator @rpg.resource_value(v, "hull").to_f, :<, before
  end

  def test_thin_air_and_a_pressurized_cabin
    boot_air
    a = walker("Aria", "skyfield:runway")
    v = vessel("skyfield:courier", "skyfield:upper", a) rescue nil
    v ||= vessel("skyfield:courier", "skyfield:upper")
    @world.move_actor(a, rm("skyfield:upper"), silent: true)
    @vs.board(a, v, position: "pilot") unless @vs.vehicle_of(a)
    @vs.power_on(v, by: a)
    @vs.vd(v)["thr"] = 80
    pump(120, step: 1)
    assert_equal 100.0, health(a), said(a)[-500..]
    assert_equal :natural, @env.breathing(a, @env.place_of(a))[0]
    # outside there is not enough of it, and it is very cold
    b = walker("Bram", "skyfield:runway")
    b.set_flag("flying")
    assert_match(/high|cannot|fly/i, @env.refusal(b, @env.at(rm("skyfield:upper")), @env.needs_of(@env.at(rm("skyfield:upper")))), "9000 m are too high for wings")
  end
end
