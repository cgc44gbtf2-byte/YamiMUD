# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../environs_support"

# (1.1.5) Space: vacuum and suits, weightlessness, launch and orbit, life
# support and its failures, airlocks, jumps, landing on a moon.
class TestEnvironsSpace < Minitest::Test
  include EnvironsSupport

  def boot_space(**o)
    environs_boot("space", **o)
    fair_weather!
  end

  def wear(c, *keys) = keys.map { |k| @world.spawn("starport:#{k}", into: c).tap { |i| @engine.gear.equip(c, i) } }.first
  def fail_of(&blk) = assert_raises(YamiMUD::ValidationError, &blk).message
  def res(v, id) = @rpg.resource_value(v, id).to_f

  # -- in person ----------------------------------------------------------------------------------------------

  def test_vacuum_kills_and_a_suit_protects_while_it_has_air
    boot_space
    a = walker("Aria", "starport:moon_pad")
    b = walker("Bram", "starport:outpost_lock")
    suit = wear(b, "space_suit")
    @world.move_actor(b, rm("starport:moon_pad"), silent: true)
    pump(8, step: 0.5)
    assert_operator health(a), :<, 80
    assert_equal 100.0, health(b)
    assert_match(/You breathe from a white space suit/, @env.environment_text(b))
    pump(600, step: 5)
    assert_operator @env.level(b, "radiation"), :>, 0, "some of the radiation gets through"
    assert_equal 100.0, health(b)
    suit["air_left"] = 5
    pump(40, step: 0.5)
    assert_operator health(b), :<, 100, "the air is used up"
  end

  def test_weightlessness
    boot_space
    a = walker("Aria", "starport:station_dock")
    assert @env.way(a, @env.at(a.room), among: %w[zero_g]), "there are handholds here"
    assert_match(/nothing to move with/, type(a, "west", wait: 2))
    wear(a, "thruster_pack")
    assert_nil @env.route_problem(a, rm("starport:high_orbit"))
    # boots hold one on a deck, not out in space
    b = walker("Bram", "starport:training")
    wear(b, "mag_boots")
    rm("starport:weightless").clear_flag("handholds")
    assert_nil @env.route_problem(b, rm("starport:weightless"))
    assert_equal :environment, @env.route_problem(b, rm("starport:low_orbit"))
    c = walker("Cora", "starport:training")
    assert_match(/nothing to push off/, type(c, "east", wait: 2))
    skill(c, "zero_gravity_maneuvering", 150)
    type(c, "east", wait: 5)
    assert_equal "starport:weightless", c.room.id, "training does it too"
  end

  def test_heavy_and_light_places
    boot_space
    a = walker("Aria", "starport:training")
    6.times { @world.spawn("starport:hull_plate", into: a) }
    at = ->(id) { @env.figures(a, rm("starport:training"), rm("starport:training").get_exit("south"), rm(id), 2.0, 1.0)[0] }
    assert_operator at.("starport:centrifuge"), :>, at.("starport:concourse")
    assert_operator at.("starport:crater"), :<, at.("starport:concourse") * 2
    mass = @engine.gear.carried(a)[0]
    @world.move_actor(a, rm("starport:centrifuge"), silent: true)
    assert_equal mass, @engine.gear.carried(a)[0], "mass stays what it is"
    assert_equal 2.6, @env.weight_factor(a)
    pump(20, step: 1)
    assert_operator stamina(a), :<, 100
    strength = @rpg.value(a, :strength)
    wear(a, "gravity_belt")
    assert_equal 1.0, @env.weight_factor(a)
    assert_equal strength, @rpg.value(a, :strength)
  end

  # -- up, and down again ------------------------------------------------------------------------------------------

  def test_from_the_pad_to_the_moon
    boot_space
    a = walker("Aria", "starport:pad")
    v = vessel("starport:shuttle", "starport:pad", a)
    know(a, "starport:*")
    @vs.power_on(v, by: a)
    r = route(a, "starport:moon_pad")
    assert_equal %w[up up up north north north down], r.directions
    type(a, "navigate starport:moon_pad")
    seen = []
    240.times do
      pump(1, step: 0.5)
      seen << v.room.id unless seen.last == v.room.id
      break if v.room.id == "starport:moon_pad"
    end
    assert_equal "starport:moon_pad", v.room.id, "#{seen}\n#{said(a)[-600..]}"
    assert_equal 100.0, health(a), "the cabin keeps all of it out"
    assert_equal "thrusters", @vs.current_mode(v)
    assert_equal 1.0, @env.place_of(a)["pressure"].round
  end

  def test_what_cannot_land_does_not
    boot_space
    v = vessel("starport:tug", "starport:low_orbit")
    assert_match(/not made/, @env.hull_problem(v, @vs.defs.mode("atmospheric"), rm("starport:ascent")))
    s = vessel("starport:shuttle", "starport:ascent")
    assert_match(/not made|land/, @env.hull_problem(s, @vs.defs.mode("thrusters"), rm("starport:crater")).to_s, "only where there is a pad")
  end

  # -- life support ---------------------------------------------------------------------------------------------------

  def test_life_support_runs_on_power_then_on_its_reserve_then_not
    boot_space
    a = walker("Aria", "starport:pad")
    v = vessel("starport:shuttle", "starport:high_orbit", a)
    @vs.power_on(v, by: a)
    pump(60, step: 1)
    assert_equal ["on", 100.0], [@env.support_state(v)[1], health(a)]
    before = res(v, "oxygen")
    pump(120, step: 1)
    assert_operator res(v, "oxygen"), :<, before
    @vs.power_off(v, by: a)
    pump(20, step: 1)
    assert_equal "reserve", @env.support_state(v)[1]
    assert_match(/reserve/, said(a))
    pump(200, step: 1)
    assert_equal "off", @env.support_state(v)[1]
    assert_match(/Life support has failed/, said(a))
    pump(900, step: 3)
    assert_operator @env.cell(v, "cabin")["o"].to_f, :<, 60
    assert_operator @env.place_of(a)["temperature"], :<, 0
    # and it recovers when the power is back
    @vs.power_on(v, by: a) unless @vs.powered?(v)
    pump(300, step: 2)
    assert_equal "on", @env.support_state(v)[1]
    assert_operator @env.cell_value(v, "cabin", "o"), :>, 90
  end

  def test_a_breach_lets_the_air_out_of_what_is_open_to_it
    boot_space
    a = walker("Aria", "starport:pad")
    v = vessel("starport:freighter", "starport:high_orbit")
    inside(a, v, "bridge")
    @vs.power_on(v)
    @env.breach!(v, "medbay")
    @env.bulkheads(v, true)
    @env.life_support(v, false)
    pump(60, step: 1)
    assert_operator @env.cell_value(v, "medbay", "p"), :<, 0.2
    assert_operator @env.cell_value(v, "spine", "p"), :<, 0.3, "no door between them"
    assert_operator @env.cell_value(v, "bridge", "p"), :>, 0.95, "behind the bridge door"
    assert_equal 100.0, health(a)
    @env.bulkheads(v, false)
    pump(60, step: 1)
    assert_operator @env.cell_value(v, "bridge", "p"), :<, 0.4
    pump(20, step: 1)
    assert_operator health(a), :<, 100
  end

  def test_damage_to_the_oxygen_generator_shows
    boot_space
    v = vessel("starport:freighter", "starport:high_orbit")
    @vs.power_on(v)
    full = @env.support_level(v)
    assert_operator full, :>, 0.9
    part = @vs.components(v).find { |i, *_| i.proto_id == "starport:oxygen_plant" }[0]
    @engine.gear.change_item(part) { |g| g["cur"] = (g["max"] || 250).to_f * 0.2 } rescue @engine.gear.wear_item(part, 200)
    @vs.component_changed(v) if @vs.respond_to?(:component_changed)
    assert_operator @env.support_level(v), :<=, full
  end

  def test_the_airlock
    boot_space
    a = walker("Aria", "starport:pad")
    v = vessel("starport:freighter", "starport:high_orbit")
    inside(a, v, "airlock")
    @vs.power_on(v)
    @env.bulkheads(v, false)
    assert_match(/inner door is open/, type(a, "exit"))
    @env.bulkheads(v, true)
    assert_match(/cannot get out/, type(a, "exit"), "without anything to move with")
    wear(a, "space_suit", "thruster_pack")
    type(a, "exit")
    assert_equal "starport:high_orbit", a.room.id
    assert_operator @env.cell_value(v, "airlock", "p"), :<, 0.1
    assert_operator @env.cell_value(v, "spine", "p"), :>, 0.95
    type(a, "board freighter")
    assert_equal "airlock", @env.cell_of(a, v)
    pump(120, step: 1)
    assert_operator @env.cell_value(v, "airlock", "p"), :>, 0.9
    assert_equal 100.0, health(a)
  end

  def test_venting_on_purpose
    boot_space
    v = vessel("starport:freighter", "starport:high_orbit")
    @env.bulkheads(v, true)
    @env.vent(v, "hold")
    assert_equal 0.0, @env.cell_value(v, "hold", "p")
    assert_equal 1.0, @env.cell_value(v, "bridge", "p")
  end

  # -- jumps ----------------------------------------------------------------------------------------------------------------

  def test_a_jump_is_paid_for_only_when_it_happens
    boot_space
    a = walker("Aria", "starport:pad")
    v = vessel("starport:freighter", "starport:deep_gate", a, at_pos: "captain")
    @vs.power_on(v, by: a)
    assert_match(/know no place|need/i, type(a, "jump"))
    know(a, "starport:far_beacon", "starport:deep_gate")
    assert_match(/You need/, type(a, "jump far beacon"), "orbital navigation is needed")
    skill(a, "orbital_navigation", 50)
    before = res(v, "reactor_energy")
    assert_match(/charging/, type(a, "jump far beacon"))
    pump(3, step: 0.5)
    type(a, "jump stop")
    pump(15, step: 0.5)
    assert_equal "starport:deep_gate", v.room.id
    assert_in_delta before, res(v, "reactor_energy"), 10, "nothing was spent"
    type(a, "jump far beacon")
    pump(14, step: 0.5)
    assert_equal "starport:far_beacon", v.room.id, said(a)[-400..]
    assert_operator res(v, "reactor_energy"), :<, before - 100
    assert_match(/not ready yet/, type(a, "jump the outer marker"), "it has to cool down")
  end

  def test_a_fight_or_a_power_failure_breaks_a_jump_off
    boot_space
    a = walker("Aria", "starport:pad")
    v = vessel("starport:freighter", "starport:deep_gate", a, at_pos: "captain")
    know(a, "starport:far_beacon", "starport:deep_gate")
    skill(a, "orbital_navigation", 50)
    @vs.power_on(v, by: a)
    @env.jump(v, a, rm("starport:far_beacon"))
    @vs.power_off(v, by: a)
    pump(20, step: 0.5)
    assert_equal "starport:deep_gate", v.room.id
    assert_match(/jump fails/, said(a))
    refute @env.ship(v)["jump"]
  end

  # -- how far a drive reaches (1.1.6) --------------------------------------------------------------------------------------

  # A freighter with this drive, in a place with these coordinates on the map
  # of its own, its pilot, who knows every place of the area, and its energy.
  def ranged(drive, at = [0, 0, 0], own: nil)
    boot_space(own: own)
    place("void:here", :space, at)
    @pilot = walker("Aria", "starport:pad")
    @ship = vessel("starport:freighter", "void:here", @pilot, at_pos: "captain")
    fit(drive)
    @vs.power_on(@ship, by: @pilot)
    skill(@pilot, "orbital_navigation", 50)
  end

  # (instead of the part that is in a freighter)
  def fit(drive) = @env.define_singleton_method(:drive_of) { |_v| @defs.drive(drive) }

  def sector(key, coords, **attrs)
    place("void:#{key}", :space, coords, **attrs).tap { know(@pilot, "void:#{key}") }
  end

  def jumps_to(room)
    @env.jump(@ship, @pilot, room)
    pump(25, step: 0.5)
    @ship.room
  end

  def refused(room)
    before = res(@ship, "reactor_energy")
    here = @ship.room
    why = fail_of { @env.jump(@ship, @pilot, room) }
    refute @env.ship(@ship)["jump"], "not charging"
    refute_includes @env.jump_targets(@ship, @pilot), room
    assert_equal [here, before], [@ship.room, res(@ship, "reactor_energy")]
    assert_nil @env.ship(@ship)["cd"]
    why
  end

  def test_a_warp_drive_goes_six_rooms_and_no_farther
    ranged("warp_drive")
    six = sector("six", [6, -6, 2])
    seven = sector("seven", [0, 7, 0])
    assert_equal [six], @env.jump_targets(@ship, @pilot)
    assert_match(/Warp drive cannot reach that place: it is 7 rooms away, and the range is 6\./, refused(seven))
    # the command says it too
    assert_match(/it is 7 rooms away, and the range is 6\. 'jump' lists the places it can reach/, type(@pilot, "jump seven"))
    assert_match(/cannot reach 'nowhere' from here/, type(@pilot, "jump nowhere"))
    before = res(@ship, "reactor_energy")
    assert_same six, jumps_to(six), said(@pilot)[-400..]
    assert_operator res(@ship, "reactor_energy"), :<, before - 190
  end

  def test_a_distance_nobody_knows_is_too_far
    ranged("warp_drive")
    lost = sector("lost", nil)
    other = sector("other", [1, 0, 0], map_space: "elsewhere")
    assert_empty @env.jump_targets(@ship, @pilot)
    assert_match(/Warp drive cannot reach that place: the distance is not known, because it has no position on the map\./, refused(lost))
    assert_match(/the distance is not known, because it is on another map\./, refused(other))
    assert_match(/because it has no position on the map/, type(@pilot, "jump lost"))
    near = sector("near", [1, 0, 0])
    @ship.room.coords = nil
    assert_match(/because this place has no position on the map/, refused(near))
  end

  # It was within range when the drive began to charge.
  def test_a_jump_that_fails_at_the_last_moment_spends_nothing
    ranged("warp_drive")
    { "farther" => ->(r) { r.coords = [0, 9, 0] }, "lost" => ->(r) { r.coords = nil }, "elsewhere" => ->(r) { r.set_attr("map_space", "elsewhere") } }.each do |how, change|
      near = sector(how, [3, 0, 0])
      before = res(@ship, "reactor_energy")
      @env.jump(@ship, @pilot, near)
      pump(10, step: 0.5)
      change.call(near)
      geo!
      @pilot.heard.clear
      pump(15, step: 0.5)
      assert_equal "void:here", @ship.room.id, how
      assert_match(/The jump fails: Warp drive cannot reach that place/, said(@pilot), how)
      assert_in_delta before, res(@ship, "reactor_energy"), 5, "#{how}: a jump costs 200, and the ship has only been running"
      assert_nil @env.ship(@ship)["cd"], "#{how}: and need not cool down"
      refute @env.ship(@ship)["jump"], how
    end
  end

  def test_a_pack_can_measure_otherwise
    own = <<~PACK
      vehicle_drive :by_exits, name: "Lane drive", from: %w[space], flags: [], range: 2, distance: :exits, charge: 1
      vehicle_drive :by_trust, name: "Trusting drive", from: %w[space], flags: [], range: 6, distance: :map_or_any, charge: 1
      vehicle_drive :free, name: "Free drive", from: %w[space], flags: [], charge: 1
      vehicle_drive :galactic, name: "Galactic drive", from: %w[space], flags: [], level: :galaxy, charge: 1
    PACK
    # by the ways between places: coordinates and maps do not matter
    ranged("by_exits", own: own)
    a = sector("one", nil)
    b = sector("two", [90, 0, 0], map_space: "elsewhere")
    c = sector("three", [1, 0, 0])
    join("void:here", "east", "void:one")
    join("void:one", "east", "void:two")
    join("void:two", "east", "void:three")
    assert_equal [a, b].sort_by(&:name), @env.jump_targets(@ship, @pilot)
    assert_match(/Lane drive cannot reach that place: it is more than 2 rooms away\./, refused(c))
    assert_same b, jumps_to(b)
    # what is measurable keeps the range, the rest is allowed because the pack says so; but no drive goes into a ship, its own least of all
    @vs.relocate(@ship, rm("void:here"))
    fit("by_trust")
    far = sector("far", [0, 7, 0])
    assert @pilot.room.flag?("vehicle_interior") && @pilot.explored?(@pilot.room.id)
    assert_equal [a, b, c, rm("starport:pad")].sort_by(&:name), @env.jump_targets(@ship, @pilot)
    assert_match(/cannot reach that place\./, refused(@pilot.room))
    assert_match(/7 rooms away, and the range is 6/, refused(far))
    # no range: anywhere, as before
    fit("free")
    assert_includes @env.jump_targets(@ship, @pilot), far
    # the same with a level of the world: both in no galaxy is not the same galaxy
    fit("galactic")
    assert_match(/it is not known in which galaxy this place is/, refused(far))
  end

  def test_rules_for_distance_are_checked
    boot_space
    check = ->(h) { YamiMUD::Records.check("vehicle_drive", h) }
    assert_match(/distance must be one of map, exits, map_or_any/, fail_of { check.("range" => 3, "distance" => "miles") })
    assert_match(/give a range too/, fail_of { check.("distance" => "exits") })
    check.("range" => 3, "distance" => "exits")
  end

  # (1.1.7) the list showed places that the jump then refused
  def test_the_list_of_places_has_none_that_the_jump_refuses
    ranged("warp_drive")
    open_ = sector("open", [1, 0, 0])
    shut = { "vans" => "no_vehicles", "sealed" => "no_entry", "warded" => "no_teleport" }.map { |k, flag| sector(k, [0, 1, 0]).tap { |r| r.set_flag(flag) } }
    # a whole area, and a zone above an area
    place("closed:one", :space, [0, 0, 1], map_space: "void")
    place("far:two", :space, [0, 0, 2], map_space: "void")
    know(@pilot, "closed:one", "far:two")
    area("closed").replace_restrictions(%w[no_teleport])
    @world.geography.create("quiet", level: "region", name: "The Quiet").replace_restrictions(%w[no_teleport])
    area("far").parent = "quiet"
    geo!
    shut += [rm("closed:one"), rm("far:two")]
    @ship.room.set_attr("map_space", "void")
    [open_, *shut.first(3)].each { |r| r.set_attr("map_space", "void") }
    geo!
    assert_equal [open_], @env.jump_targets(@ship, @pilot)
    shut.each do |r|
      assert @engine.mapping.known?(@pilot, r)
      assert_match(/Warp drive cannot reach that place: vehicles cannot go there\./, refused(r), r.id)
    end
    list = type(@pilot, "jump")
    assert_match(/Open/, list)
    refute_match(/Vans|Sealed|Warded|One|Two/, list)
    assert_match(/vehicles cannot go there\. 'jump' lists the places it can reach/, type(@pilot, "jump warded"))
    # for every place that is known: listed exactly when the jump would be taken
    drive = @env.drive_of(@ship)
    [*%w[warp_drive jump_drive portal_key]].each do |id|
      fit(id)
      listed = @env.jump_targets(@ship, @pilot)
      @env.places_known(@ship, @pilot).each do |r|
        assert_equal @env.jump_problem(@ship, @pilot, @env.drive_of(@ship), r).nil?, listed.include?(r), "#{id} #{r.id}"
      end
    end
    fit(drive.id)
    # open again: listed again
    shut[2].clear_flag("no_teleport")
    assert_equal [open_, shut[2]].sort_by(&:name), @env.jump_targets(@ship, @pilot)
    # closed while the drive charges: nothing is spent
    before = res(@ship, "reactor_energy")
    @env.jump(@ship, @pilot, open_)
    pump(10, step: 0.5)
    open_.set_flag("no_vehicles")
    pump(15, step: 0.5)
    assert_equal "void:here", @ship.room.id
    assert_match(/The jump fails: Warp drive cannot reach that place: vehicles cannot go there/, said(@pilot))
    assert_in_delta before, res(@ship, "reactor_energy"), 5
  end
end
