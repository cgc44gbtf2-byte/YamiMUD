# frozen_string_literal: true

require "test_helper"
require "vehicle_support"

# Universal Mount, Vehicle and Mechanical Entity System (0.15.0): the
# required properties, each against the example "vehicles" pack.
class TestVehicles < Minitest::Test
  include VehicleSupport

  # -- optional, with no overhead when disabled --------------------------------------------

  def test_dormant_without_a_pack
    boot
    v = @engine.vehicles
    refute v.enabled?
    assert_nil @world.vehicle_index
    assert_nil @world.view_extension
    assert_empty @engine.scheduler.tasks_for(:vehicles)
    refute @c.instance_variable_get(:@extensions).include?(v)
    assert_match(/no vehicles/, cmd(char, "vehicle"))
  end

  def test_enabled_with_the_pack
    vboot
    assert @v.enabled?
    assert_empty @v.defs.problems
    assert_equal @v, @world.vehicle_index
    %w[riding_animal motorcycle car tank mech starship starfighter drone].each { |c| assert @v.defs.category(c), c }
  end

  # -- independent entities and statistics ----------------------------------------------------

  def test_vehicle_is_an_independent_entity_never_an_item
    vboot
    m = vspawn("mech_frame", "mechbay")
    assert_kind_of Vehicle, m
    refute_kind_of Item, m
    assert_includes mp("mechbay").vehicles, m
    refute_includes mp("mechbay").items, m
    a = vchar("Aria", "mechbay")
    assert_raises(ValidationError) { @g.equip(a, m) } # never wearable
  end

  def test_vehicles_have_their_own_independent_statistics
    vboot
    m1 = vspawn("mech_frame", "mechbay")
    m2 = vspawn("mech_frame", "mechbay")
    assert_equal 80.0, val(m1, :actuator_strength)
    assert @rpg.block(m1).has_resource?("hull")
    refute @rpg.block(m1).has_resource?("stamina"), "a machine has no stamina"
    refute @rpg.block(m1).has?("strength"), "a machine has no Strength"
    a = vchar
    refute @rpg.block(a).has?("actuator_strength"), "a character never gets machine statistics"
    @rpg.set_base(m1, :actuator_strength, 120)
    assert_equal 120.0, val(m1, :actuator_strength)
    assert_equal 80.0, val(m2, :actuator_strength), "one machine's upgrade is its own"
  end

  def test_machines_are_upgraded_not_trained
    vboot
    m = vspawn("mech_frame", "mechbay")
    assert_raises(ValidationError) { @rpg.progress(m, :mobility, 5) }
    @rpg.progress(m, :mobility, 5, via: :upgrade)
    assert_equal 30.0, val(m, :mobility)
  end

  def test_pilot_attributes_never_modify_structural_attributes
    vboot
    a = vchar("Aria", "mechbay")
    m = vspawn("war_mech", "mechbay", owner: a)
    before = %w[actuator_strength mobility structural_durability max_speed].to_h { |s| [s, val(m, s)] }
    hull = @rpg.resource_max(m, :hull)
    %w[strength speed durability].each { |s| @rpg.set_base(a, s, 900) }
    @v.board(a, m, want: "control")
    assert_equal a, @v.controller(m)
    assert_equal m, @c.combatant_of(a)
    assert_equal before, %w[actuator_strength mobility structural_durability max_speed].to_h { |s| [s, val(m, s)] }
    assert_equal hull, @rpg.resource_max(m, :hull)
    # What combat reads as the mech's "strength" is its actuators, not the pilot.
    sys = @c
    assert_equal({ "actuator_strength" => 1.0 }, sys.stat_map(m)["strength"])
    w = Combat::Formulas.weighted(sys, m, { "strength" => 1.0 })
    assert_in_delta val(m, :actuator_strength), w, 0.01
    # Reflexes: the policy lets a quarter of the pilot's in, explicitly.
    @rpg.set_base(a, :reflexes, 100)
    r = Combat::Formulas.weighted(sys, m, { "reflexes" => 1.0 })
    assert_in_delta (val(m, :responsiveness) * 0.75) + (100 * 0.25), r, 0.01
  end

  def test_changing_pilots_does_not_reset_vehicle_attributes
    vboot
    a = vchar("Aria", "mechbay")
    b = vchar("Bram", "mechbay")
    m = vspawn("war_mech", "mechbay", owner: a)
    @v.share(m, a, b, "all")
    @rpg.progress(m, :mobility, 7, via: :upgrade)
    @rpg.consume(m, :hull, 50, reason: :test)
    snapshot = -> { [val(m, :mobility), val(m, :sensor_performance), res(m, :hull), @v.components(m).size] }
    before = snapshot.call
    @v.board(a, m, want: "control")
    @v.leave(a)
    @v.board(b, m, want: "control")
    assert_equal b, @v.controller(m)
    assert_equal before, snapshot.call
  end

  # -- components ----------------------------------------------------------------------------------

  def test_components_affect_their_host_independently
    vboot
    a = vchar("Aria", "mechbay")
    m1 = vspawn("mech_frame", "mechbay", owner: a)
    m2 = vspawn("mech_frame", "mechbay", owner: a)
    pod = @world.spawn("motorpool:sensor_pod", into: a)
    base = val(m1, :sensor_performance)
    err = assert_raises(ValidationError) { @v.install(a, m1, pod) }
    assert_match(/power/, err.message, "a bare frame has no reactor to feed the pod")
    @v.install(a, m1, @world.spawn("motorpool:fusion_core", into: a))
    @v.install(a, m2, @world.spawn("motorpool:fusion_core", into: a))
    @v.install(a, m1, pod)
    assert_equal base + 30, val(m1, :sensor_performance)
    assert_equal base, val(m2, :sensor_performance)
    refute @rpg.block(a).has?("sensor_performance"), "the installer gains nothing"
    e = @v.engineering(m1)
    assert_equal 2, e["components"]
    assert_operator e["mass"], :>, @v.engineering(m2)["mass"]
    @v.uninstall(a, m1, pod)
    assert_equal base, val(m1, :sensor_performance)
    assert_equal a, pod.location
  end

  def test_install_checks_slots_and_fit
    vboot
    a = vchar("Aria", "garage")
    jeep = vspawn("jeep", "garage", owner: a)
    turret = @world.spawn("motorpool:laser_turret", into: a)
    err = assert_raises(ValidationError) { @v.install(a, jeep, turret) }
    assert_match(/can't go/, err.message)
    mg = @world.spawn("motorpool:machine_gun", into: a)
    @v.install(a, jeep, mg)
    assert_equal ["vehicle_mount"], @v.installed(jeep)[mg]
  end

  def test_damaged_components_produce_restrictions
    vboot
    a = vchar("Aria", "mechbay")
    m = vspawn("war_mech", "mechbay", owner: a)
    cannon = @v.installed(m).keys.find { |i| i.proto_id == "motorpool:autocannon" }
    legs = @v.installed(m).keys.find { |i| i.proto_id == "motorpool:leg_actuators" }
    assert_includes @v.weapon_items(m), cannon
    @g.degrade(cannon, @g.view(cannon).max_durability * 0.8)
    @g.degrade(legs, @g.view(legs).max_durability * 0.6)
    @v.evaluate_damage(m)
    assert_includes Array(@v.vd(m)["dhp"]), "mech_right_arm"
    refute_includes @v.weapon_items(m), cannon
    assert_in_delta 0.5, @v.condition_mobility(m), 0.001
    @v.board(a, m, want: "control")
    @v.power_on(m, by: a)
    dummy = @world.spawn("arena:dummy", into: mp("mechbay"))
    err = assert_raises(ValidationError) { @v.gun(a, dummy, hardpoint: "mech_right_arm") }
    assert_match(/disabled|No such weapon/, err.message)
    # Legs below 10%: immobilized.
    @g.degrade(legs, @g.view(legs).durability.to_f - 1)
    @v.evaluate_damage(m)
    assert @v.state?(m, "immobilized")
    assert_raises(ValidationError) { @v.drive(m, "north", by: a) }
  end

  # -- resources -------------------------------------------------------------------------------------

  def test_resources_are_consumed_by_the_correct_entity
    vboot
    a = vchar("Aria", "yard")
    bike = vspawn("motorcycle", "yard", owner: a)
    @v.board(a, bike, want: "control")
    @v.power_on(bike, by: a)
    sta = sta(a)
    fuel = res(bike, :fuel)
    @v.drive(bike, "north", by: a)
    assert_operator res(bike, :fuel), :<, fuel, "paid at departure"
    tick(3)
    assert_equal "motorpool:road1", bike.room.id
    assert_equal sta, sta(a), "driving costs the bike's fuel, not the driver's stamina"
    # A mount pays with its own stamina.
    horse = vspawn("horse", "road1", owner: a)
    @v.leave(a)
    @v.board(a, horse, want: "control")
    hs = res(horse, :stamina)
    @v.drive(horse, "north", by: a)
    assert_operator res(horse, :stamina), :<, hs
    assert_equal sta, sta(a)
  end

  def test_machine_combat_costs_never_fall_on_the_pilot
    fixed_vboot
    a = vchar("Aria", "mechbay")
    m = vspawn("war_mech", "mechbay", owner: a)
    dummy = @world.spawn("arena:dummy", into: mp("mechbay"))
    @v.board(a, m, want: "control")
    @v.power_on(m, by: a)
    sta = sta(a)
    @v.gun(a, dummy)
    tick(6)
    assert_operator hp(dummy), :<, 60
    assert_equal sta, sta(a)
  end

  def test_running_out_of_fuel_stops_the_vehicle
    vboot
    a = vchar("Aria", "yard")
    bike = vspawn("motorcycle", "yard", owner: a)
    @v.board(a, bike, want: "control")
    @v.power_on(bike, by: a)
    @rpg.set_resource(bike, :fuel, 0.1, reason: :test)
    err = assert_raises(ValidationError) { @v.drive(bike, "north", by: a) }
    assert_match(/fuel/, err.message)
    @rpg.set_resource(bike, :fuel, 0, reason: :test)
    @v.power_off(bike, by: a)
    assert_raises(ValidationError) { @v.power_on(bike, by: a) }
    # Refuelling at the fuel stop (from a can here).
    can = @world.spawn("motorpool:fuel_can", into: a)
    r, got, = @v.refuel(a, bike, item: can)
    assert_equal "fuel", r
    assert_in_delta 40, got, 0.01
    refute can.world
  end

  # -- crew --------------------------------------------------------------------------------------------

  def test_crew_operate_separate_systems
    fixed_vboot
    a = vchar("Aria", "runway")
    b = vchar("Bram", "runway")
    c = vchar("Cato", "runway")
    ship = vspawn("corvette", "runway", owner: a)
    @v.share(ship, a, b, "all")
    @v.share(ship, a, c, "all")
    @v.board(a, ship, want: "control")
    @v.board(b, ship, position: "gunner")
    @v.board(c, ship, position: "gunner")
    assert_equal %w[pilot gunner gunner], [a, b, c].map { |x| @v.position_of(x) }
    @v.power_on(ship, by: a)
    t1 = @world.spawn("arena:dummy", into: mp("runway"))
    t2 = @world.spawn("arena:dummy", into: mp("runway"))
    act1 = @v.gun(b, t1)
    act2 = @v.gun(c, t2)
    refute_equal act1.channel, act2.channel, "each gunner works their own turret"
    assert_equal ship, act1.actor
    assert_equal b, act1.controller
    assert_equal c, act2.controller
    # The pilot can't take a gunner's turret.
    assert_raises(ValidationError) { @v.gun(a, t1, hardpoint: act1.channel) } unless @v.authorize?(a, ship, act1.channel)
    # A passenger can do neither.
    refute @v.can?(b, ship, "control")
    refute @v.can?(c, ship, "steer")
  end

  def test_projectiles_and_hits_keep_their_originating_combatant
    fixed_vboot
    a = vchar("Aria", "mechbay")
    m = vspawn("war_mech", "mechbay", owner: a)
    dummy = @world.spawn("arena:dummy", into: mp("mechbay"))
    @v.board(a, m, want: "control")
    @v.power_on(m, by: a)
    hits = []
    @engine.events.subscribe(:combat_damage_applied, owner: :test) { |e| hits << [e[:act]&.actor, e[:act]&.controller] if e[:target].equal?(dummy) }
    cannon = @v.installed(m).keys.find { |i| i.proto_id == "motorpool:autocannon" }
    @c.act(a, "shoot", target: dummy, as: m, item: cannon)
    tick(5)
    refute_empty hits
    hits.each do |attacker, controller|
      assert_equal m, attacker, "the mech made the shot"
      assert_equal a, controller, "the pilot controlled it"
    end
  end

  # -- occupants ------------------------------------------------------------------------------------------

  def test_occupants_are_damaged_only_through_explicit_policies
    fixed_vboot
    a = vchar("Aria", "mechbay")
    m = vspawn("war_mech", "mechbay", owner: a)
    @v.board(a, m, want: "control")
    h = hp(a)
    # A hit on the torso: the hull takes it, the pilot doesn't.
    fake = ->(part, amount) { Struct.new(:part).new(part).then { |o| @v.occupant_damage(m, amount, o, { act: nil, hit: rand(1_000_000) }) } }
    fake.call("torso", 40)
    assert_equal h, hp(a)
    # A cockpit hit: the policy's cockpit share, less the seat's protection.
    fake.call("cockpit", 100)
    expected = 100 * 0.3 * (1 - 0.8)
    assert_in_delta h - expected, hp(a), 0.11
  end

  def test_policy_without_occupant_damage_spares_the_crew
    pack("nocockpit", "configure_damage_policy :mech, occupants: { cockpit: 0, impact: 0, penetration: 0 }\n")
    fixed_vboot(%w[nocockpit])
    a = vchar("Aria", "mechbay")
    m = vspawn("war_mech", "mechbay", owner: a)
    @v.board(a, m, want: "control")
    h = hp(a)
    @v.occupant_damage(m, 400, Struct.new(:part).new("cockpit"), { act: nil, hit: 1 })
    assert_equal h, hp(a)
  end

  # A rider holding a weapon fights in person from the saddle (their
  # weapon, skills and stats); empty-handed they fight through the mount.
  # Fleeing still carries both; getting off releases the mount.
  def test_an_armed_rider_fights_from_the_saddle
    vboot
    a = vchar("Aria", "paddock")
    set_stat(a, :strength, 30)
    horse = vspawn("horse", "paddock", owner: a)
    @v.board(a, horse, want: "control")
    assert_equal horse, @c.combatant_of(a), "empty-handed, the horse fights"
    sword = @world.spawn("armory:steel_sword", into: a)
    @g.equip(a, sword, force: true)
    assert_equal a, @c.combatant_of(a), "armed, the rider fights"
    assert_equal horse, @c.controlled(a), "and still holds the reins"
    dummy = @world.spawn("arena:dummy", into: mp("paddock"))
    cmd(a, "attack dummy")
    tick(6)
    mine = @c.history(a, 30).select { |e| e["combatant"] == a.id && e["target"] == dummy.id }
    refute_empty mine, "the rider's own blows"
    assert(mine.all? { |e| e["weapon"] == sword.id }, "with the sword")
    assert(@c.history(horse, 30).none? { |e| e["combatant"] == horse.id && e["target"] == dummy.id }, "not the horse's bite")
    ex = mp("paddock").exits.values.find { |x| @c.exit_usable?(horse, x) }
    out = cmd(a, "flee #{ex.direction}")
    tick(4)
    assert_equal ex.to, horse.room.id, "the horse carried the fleeing rider (#{out})"
    assert_equal horse.room, a.room
    assert_equal horse, @v.vehicle_of(a), "still in the saddle"
    @v.leave(a)
    assert_nil @c.controlled(a), "getting off gives up the reins"
    assert_equal a, @c.combatant_of(a)
  end

  # A machine's guns are named by their profile's noun (the bundled
  # autocannon fires a "cannon burst"), for its pilot and for onlookers.
  def test_machine_weapons_are_told_by_their_nouns
    vboot
    a = vchar("Aria", "mechbay")
    w = vchar("Wren", "mechbay")
    m = vspawn("war_mech", "mechbay", owner: a)
    @v.board(a, m, want: "control")
    @v.power_on(m, by: a)
    dummy = @world.spawn("arena:dummy", into: mp("mechbay"))
    @c.engage(a, dummy)
    @c.act(a, "shoot", target: dummy)
    tick(4)
    blow = YamiMUD::Presentation::Narration.blow_words # (1.0.12: any narrated verb)
    assert_match(/Your cannon burst #{blow}|dodges your cannon burst/, a.heard.join("\n"))
    assert_match(/war mech's cannon burst #{blow}|dodges a war mech's cannon burst/, w.heard.join("\n"))
    refute_match(/\bshoot\b/, (a.heard + w.heard).join("\n"))
  end

  # (1.0.35) A machine keeps the rounds its pilot would: one action at a time.
  def test_machines_fight_in_rounds
    pack("inrounds", "combat_policy default_mode: \"rounds\"\n")
    vboot(%w[inrounds])
    a = vchar("Aria", "mechbay")
    m = vspawn("war_mech", "mechbay", owner: a)
    @v.board(a, m, want: "control")
    @v.power_on(m, by: a)
    dummy = @world.spawn("arena:dummy", into: mp("mechbay"))
    spans = []
    @engine.events.subscribe(:combat_action_completed) { |e| (x = e[:act]).actor.equal?(m) && !x.data[:reaction] && spans << [x.data[:begins], x.data[:done_at]] }
    @c.engage(a, dummy)
    assert @c.rounds?(@c.fighter(m).engagement), "the machine is who fights, in rounds"
    40.times { YamiMUD.best_effort("asked again") { @c.act(a, "shoot", target: dummy) }; tick(0.25); @rpg.set_resource(dummy, :health, 60) }
    assert_operator spans.size, :>=, 2
    spans.each_cons(2) { |(_, done), (begins, _)| assert_operator begins, :>=, done - 0.01 }
    assert_operator spans.size, :<=, 5, "ten seconds are five rounds, however often it is asked"
  end

  def test_a_game_can_keep_riders_fighting_through_their_mounts
    pack("nolance", "configure_control_policy :mount, rider_weapons: false\n")
    vboot(%w[nolance])
    a = vchar("Aria", "paddock")
    horse = vspawn("horse", "paddock", owner: a)
    @v.board(a, horse, want: "control")
    @g.equip(a, @world.spawn("armory:steel_sword", into: a), force: true)
    assert_equal horse, @c.combatant_of(a)
  end

  def test_machines_are_not_wounded_but_mounts_are
    vboot
    m = vspawn("war_mech", "mechbay")
    horse = vspawn("horse", "stable")
    assert_equal false, @v.injuries?(m)
    assert_nil @v.injuries?(horse)
  end

  def test_cargo_and_occupants_move_with_vehicles
    vboot
    a = vchar("Aria", "garage")
    b = vchar("Bram", "garage")
    jeep = vspawn("jeep", "garage", owner: a)
    @v.share(jeep, a, b, "board")
    @v.board(a, jeep, want: "control")
    @v.board(b, jeep)
    crate = @world.spawn("motorpool:apple", into: a)
    @v.cargo_put(a, jeep, crate)
    @v.power_on(jeep, by: a)
    go(jeep, "west", by: a)
    assert_equal mp("yard"), jeep.room
    assert_equal mp("yard"), a.room
    assert_equal mp("yard"), b.room
    assert_equal jeep, crate.location
    # A ship's interior goes with it by reference; those inside stay inside.
    ship = vspawn("corvette", "runway", owner: a)
    @v.leave(a)
    @v.leave(b)
    a.move_to(mp("runway"))
    @v.board(a, ship, want: "control")
    inside = vchar("Cato", "runway")
    @v.enter_interior(inside, ship) rescue @world.move_actor(inside, @v.hatch_room(ship), silent: true)
    corridor = @v.interior_room(ship, "corridor")
    @world.move_actor(inside, corridor, silent: true)
    @v.power_on(ship, by: a)
    @v.set_movement_mode(ship, "flight", by: a)
    go(ship, "up", by: a)
    assert_equal mp("sky"), ship.room
    assert_equal corridor, inside.room
    assert_equal @v.interior_room(ship, "bridge"), a.room
    assert_equal ship, @v.vehicle_of_room(inside.room)
    assert_equal mp("sky"), @v.exterior_room(ship)
  end

  def test_towing
    vboot
    a = vchar("Aria", "garage")
    jeep = vspawn("jeep", "garage", owner: a)
    bike = vspawn("motorcycle", "garage", owner: a)
    @v.board(a, jeep, want: "control")
    @v.power_on(jeep, by: a)
    @v.tow(a, jeep, bike)
    go(jeep, "west", by: a)
    assert_equal mp("yard"), bike.room
    @v.untow(jeep)
    go(jeep, "north", by: a)
    assert_equal mp("yard"), bike.room
  end

  # -- movement restrictions --------------------------------------------------------------------------------

  def test_terrain_and_exit_restrictions_are_respected
    vboot
    a = vchar("Aria", "yard")
    tank = vspawn("tank", "yard", owner: a)
    @v.board(a, tank, want: "control")
    @v.power_on(tank, by: a)
    err = assert_raises(ValidationError) { @v.drive(tank, "northwest", by: a) }
    assert_match(/too narrow|too small/, err.message)
    @v.leave(a)
    jeep = vspawn("jeep", "yard", owner: a)
    @v.board(a, jeep, want: "control")
    @v.power_on(jeep, by: a)
    go(jeep, "northwest", by: a) # a car fits the alley
    assert_equal mp("alley"), jeep.room
    go(jeep, "southeast", by: a)
    go(jeep, "north", by: a)
    go(jeep, "north", by: a)
    err = assert_raises(ValidationError) { @v.drive(jeep, "north", by: a) } # road driving: no fields
    assert_match(/impassable/, err.message)
    @v.set_movement_mode(jeep, "offroad", by: a)
    go(jeep, "north", by: a)
    assert_equal mp("field"), jeep.room
    err = assert_raises(ValidationError) { @v.drive(jeep, "east", by: a) } # into the river
    assert_match(/impassable/, err.message)
    # The mech is too big for the alley (room size).
    @v.leave(a)
    assert_match(/narrow|small/i, @v.fit_problem(vspawn("mech_frame", "yard"), mp("yard").get_exit("northwest"), mp("alley")).to_s)
  end

  def test_room_size_limits_big_vehicles
    vboot
    m = vspawn("mech_frame", "yard")
    ex = Exit.new(direction: "west", to: "motorpool:alley")
    assert_match(/too small/, @v.fit_problem(m, ex, mp("alley")))
  end

  def test_flight_and_weather
    vboot
    a = vchar("Aria", "paddock")
    g = vspawn("griffin", "paddock", owner: a)
    @v.board(a, g, want: "control")
    @v.set_movement_mode(g, "flight", by: a)
    err = assert_raises(ValidationError) { @v.drive(g, "north", by: a) } # into the stable (a building)
    assert_match(/impassable|indoors/, err.message)
  end

  def test_autopilot_follows_a_route
    vboot
    a = vchar("Aria", "garage")
    jeep = vspawn("jeep", "garage", owner: a)
    @v.board(a, jeep, want: "control")
    @v.power_on(jeep, by: a)
    @v.set_movement_mode(jeep, "offroad", by: a)
    route = @v.navigate(jeep, [mp("field")], by: a)
    assert_equal %w[west north north north], route
    tick(30)
    assert_equal mp("field"), jeep.room
    assert_nil @v.vd(jeep)["nav"]
    assert_equal mp("field"), a.room
  end

  # -- destruction and nesting ----------------------------------------------------------------------------------

  def test_destruction_resolves_occupants_and_cargo_safely
    vboot
    a = vchar("Aria", "mechbay")
    m = vspawn("war_mech", "mechbay", owner: a)
    crate = @world.spawn("motorpool:apple", into: a)
    @v.board(a, m, want: "control")
    @v.cargo_put(a, m, crate) rescue crate.move_to(m)
    @v.wreck!(m)
    assert @v.destroyed?(m)
    assert_nil @v.vehicle_of(a)
    assert a.world
    assert_equal mp("mechbay"), a.room
    assert_equal mp("mechbay"), crate.location
    assert_nil a.aboard
    # A ship: those inside are moved out before its interior goes.
    ship = vspawn("corvette", "runway", owner: a)
    b = vchar("Bram", "runway")
    @world.move_actor(b, @v.interior_room(ship, "cargo"), silent: true)
    key = @v.interior_key(ship)
    @v.wreck!(ship)
    assert_equal mp("runway"), b.room
    assert_nil @world.areas[key]
  end

  def test_destroying_a_vehicle_entity_frees_everyone
    vboot
    a = vchar("Aria", "garage")
    jeep = vspawn("jeep", "garage", owner: a)
    @v.board(a, jeep, want: "control")
    @world.destroy(jeep)
    assert_nil @v.vehicle_of(a)
    assert_equal mp("garage"), a.room
    assert_nil @v.vehicle(jeep.id)
  end

  def test_nested_vehicles_cannot_form_cycles
    vboot
    a = vchar("Aria", "runway")
    ship = vspawn("corvette", "runway", owner: a)
    f1 = vspawn("starfighter", "runway", owner: a)
    f2 = vspawn("starfighter", "runway", owner: a)
    @v.dock(f1, ship)
    assert_equal @v.interior_room(ship, "hangar"), f1.room
    assert_equal [ship], @v.carriers(f1)
    assert_raises(ValidationError) { @v.dock(ship, ship) }
    assert_raises(ValidationError) { @v.dock(ship, f1) } # ship into its own fighter
    # A second fighter fits (capacity 2); a third doesn't.
    @v.dock(f2, ship)
    f3 = vspawn("starfighter", "runway", owner: a)
    assert_raises(ValidationError) { @v.dock(f3, ship) }
    # Something too big for the bay.
    ship2 = vspawn("corvette", "runway", owner: a)
    assert_raises(ValidationError) { @v.dock(ship2, ship) }
    @v.undock(f1)
    assert_equal mp("runway"), f1.room
  end

  # -- ownership and control ------------------------------------------------------------------------------------

  def test_ownership_and_control_are_enforced
    vboot
    a = vchar("Aria", "garage")
    b = vchar("Bram", "garage")
    jeep = vspawn("jeep", "garage", owner: a)
    assert_raises(ValidationError) { @v.board(b, jeep, want: "control") }
    assert_raises(ValidationError) { @v.board(b, jeep) }
    mg = @world.spawn("motorpool:machine_gun", into: b)
    assert_raises(ValidationError) { @v.install(b, jeep, mg) }
    @v.share(jeep, a, b, "board")
    @v.board(b, jeep) # a passenger now
    assert_raises(ValidationError) { @v.change_position(b, jeep, "driver") }
    @v.leave(b)
    @v.share(jeep, a, b, %w[board drive])
    @v.board(b, jeep, want: "control")
    assert_equal b, @v.controller(jeep)
    @v.revoke(jeep, a, b)
    refute_equal b, @v.controller(jeep), "revoked: control goes"
    assert_raises(ValidationError) { @v.transfer(jeep, b, a) }
    @v.transfer(jeep, a, b)
    assert @v.owner?(b, jeep)
    refute @v.owner?(a, jeep)
  end

  def test_one_controller_at_a_time
    vboot
    a = vchar("Aria", "garage")
    b = vchar("Bram", "garage")
    jeep = vspawn("jeep", "garage", owner: a)
    @v.share(jeep, a, b, "all")
    @v.board(a, jeep, want: "control")
    err = assert_raises(ValidationError) { @v.board(b, jeep, want: "control") }
    assert_match(/no free place|already/, err.message)
  end

  # -- mounts, drones, economy, construction ----------------------------------------------------------------------

  def test_mounts_are_tamed_fed_and_keep_their_own_state
    vboot
    a = vchar("Aria", "stable")
    horse = vspawn("horse", "stable")
    err = assert_raises(ValidationError) { @v.board(a, horse, want: "control") }
    assert_match(/tamed/, err.message)
    assert @v.tame(a, horse)
    assert @v.owner?(a, horse)
    hay = @world.spawn("motorpool:hay", into: a)
    trust = @v.mount_state(horse)["trust"]
    @v.feed(a, horse, hay)
    assert_operator @v.mount_state(horse)["trust"], :>, trust
    refute hay.world
    @v.board(a, horse, want: "control")
    assert_equal "rider", @v.position_of(a)
    assert @v.held?(horse), "a ridden horse's own routines and AI pause"
    @v.leave(a)
    refute @v.held?(horse)
  end

  def test_drones_follow_orders_and_return_when_low
    vboot
    a = vchar("Aria", "yard")
    d = vspawn("drone", "yard", owner: a)
    @v.order(a, d, "follow", target: a)
    assert @v.thinks?(d)
    @world.move_actor(a, mp("road1"))
    tick(8)
    assert_equal mp("road1"), d.room
    @world.move_actor(a, mp("road2"))
    tick(8)
    assert_equal mp("road2"), d.room
    @rpg.set_resource(d, :battery, 10, reason: :test)
    tick(4)
    assert_equal "return", @v.orders(d)["o"], "low battery: it heads home"
    tick(30)
    assert_equal mp("yard"), d.room
    assert_equal "hold", @v.orders(d)["o"]
    # Remote control: operated from elsewhere, not aboard.
    @v.remote_control(a, d)
    assert_equal a, @v.controller(d)
    assert_nil @v.vehicle_of(a)
    @v.release_remote(a)
    refute_equal a, @v.controller(d)
  end

  # (1.0.6) A dealer as an area record (docs: "Dealers are shops whose
  # sells lists vehicle prototypes") passes area validation and sells.
  def test_a_dealer_record_selling_vehicle_prototypes_is_valid
    area = { "format" => 2, "key" => "dealers", "name" => "Dealers", "builders" => [], "reset_interval" => 0, "flags" => [],
             "props" => {}, "rooms" => [{ "kind" => "room", "id" => "dealers:lot", "name" => "A Lot", "description" => "A lot.",
                                           "keywords" => [], "flags" => [], "props" => {}, "exits" => [] }],
             "prototypes" => [{ "id" => "dealers:salesman", "kind" => "npc", "data" => { "name" => "a salesman", "keywords" => ["salesman"] } }],
             "resets" => [{ "id" => "s1", "type" => "npc", "proto" => "dealers:salesman", "room" => "dealers:lot", "limit" => 1 }],
             "records" => { "shop" => { "lot" => { "name" => "The Lot", "keeper" => "dealers:salesman", "room" => "dealers:lot",
                                                    "sells" => %w[motorpool:motorcycle] } } } }
    FileUtils.mkdir_p(File.join(@root, "content", "dealers", "world"))
    File.write(File.join(@root, "content", "dealers", "pack.rb"), "# a dealer\n")
    File.write(File.join(@root, "content", "dealers", "world", "dealers.json"), JSON.generate(area))
    vboot(%w[dealers])
    report = Building::Validator.new(@engine).validate(@world.areas["dealers"])
    assert_empty report.errors
    refute(report.warnings.any? { |w| w.include?("no value") }, "a vehicle's price is its value")
    a = vchar("Aria")
    @world.place_character(a, @world.room("dealers:lot"))
    @engine.economy.issue(to: a, cur: @v.currency, amount: 5000, source: "test", force: true)
    bike, cost, = @v.purchase(a, "motorcycle")
    assert_equal 800, cost
    assert @v.owner?(a, bike)
  end

  def test_buying_renting_and_parking
    pack("dealer", <<~RUBY)
      on(:world_ready) { |_e| }
    RUBY
    vboot
    a = vchar("Aria", "garage")
    skip "no commerce in this build" unless @engine.gameplay&.commerce
    a.adjust_balance(@v.currency, 5000)
    data = { "sells" => %w[motorpool:motorcycle motorpool:jeep], "buys" => %w[vehicles] }
    garage = mp("garage")
    shop = Struct.new(:key, :data) { def [](k) = data[k] }.new("dealer", data)
    @engine.gameplay.commerce.define_singleton_method(:shop_in) { |room| room.equal?(garage) ? [shop] : [] }
    offers = @v.dealer_offers(a)
    assert_equal 2, offers.size
    bike, cost, = @v.purchase(a, "motorcycle")
    assert_equal 800, cost
    assert @v.owner?(a, bike)
    assert own_reg = @v.own(bike)["reg"]
    assert_match(/\AV-/, own_reg)
    rented, = @v.purchase(a, "jeep", rent_days: 2)
    assert @v.renter?(a, rented)
    refute @v.owner?(a, rented)
    @v.park(a, bike)
    assert @v.parked?(bike)
    assert_raises(ValidationError) { @v.drive(bike, "west") }
    @v.unpark(a, bike)
    value = @v.sell(a, bike)
    assert_equal 400, value
    refute bike.world
  end

  def test_construction_from_a_blueprint
    vboot
    a = vchar("Aria", "mechbay")
    2.times { @world.spawn("armory:iron_ingot", into: a) }
    proj = @v.start_project(a, "scout_mech")
    assert_equal "working", proj["state"]
    ingots = a.items.select { |i| i.proto_id == "armory:iron_ingot" }
    assert ingots.all? { |i| Gear::ItemData.reserved(i) == proj["rsv"] }, "reserved, not spent, while the stage runs"
    tick(31)
    assert_empty a.items.select { |i| i.proto_id == "armory:iron_ingot" }, "consumed when the stage completes"
    assert_equal 1, proj["stage"]
    tick(31)
    assert_equal "done", proj["state"]
    m = @v.vehicle(proj["vehicle"])
    assert m
    assert @v.owner?(a, m)
    assert_equal %w[motorpool:autocannon motorpool:sensor_pod], @v.installed(m).keys.map(&:proto_id).sort
    assert_raises(ValidationError) { @v.start_project(a, "scout_mech") } # no materials left
  end

  INGOT = "armory:iron_ingot"

  def ingots(a) = a.items.select { |i| i.proto_id == INGOT }.sum { |i| Gear::ItemData.qty(i) }
  def free_ingots(a) = a.items.select { |i| i.proto_id == INGOT && !Gear::ItemData.reserved(i) }.sum { |i| Gear::ItemData.qty(i) }

  def test_construction_reserves_exactly_what_a_stage_needs_and_cancelling_gives_it_back
    vboot
    a = vchar("Aria", "mechbay")
    3.times { @world.spawn(INGOT, into: a) }
    proj = @v.start_project(a, "scout_mech")
    assert_equal 3, ingots(a)
    assert_equal 1, free_ingots(a), "two reserved, one still free"
    reserved = a.items.find { |i| Gear::ItemData.reserved(i) }
    err = assert_raises(ValidationError) { @world.transfer(reserved, a.room, actor: a, reason: :drop) }
    assert_match(/construction/, err.message)
    assert_raises(ValidationError) { @v.start_project(a, "scout_mech") } # one at a time
    out = cmd(a, "construct cancel")
    refute_match(/ERR/, out)
    assert_equal "cancelled", proj["state"]
    assert_equal 3, free_ingots(a), "everything comes back"
    tick(40)
    assert_equal 3, ingots(a), "and the cancelled stage never consumes it"
    assert_equal 0, @v.count
  end

  def test_a_reserved_material_taken_away_cancels_the_project
    vboot
    a = vchar("Aria", "mechbay")
    2.times { @world.spawn(INGOT, into: a) }
    proj = @v.start_project(a, "scout_mech")
    one = a.items.find { |i| i.proto_id == INGOT }
    @world.transfer(one, a.room, actor: nil, reason: :admin) # staff take it
    assert_equal "cancelled", proj["state"]
    assert_nil Gear::ItemData.reserved(one), "nothing stays reserved for a project that stopped"
    assert a.items.none? { |i| Gear::ItemData.reserved(i) }
    tick(40)
    assert_equal 0, @v.count, "no vehicle from missing materials"
  end

  def test_a_recipe_stage_follows_its_own_job_not_any_craft_of_that_recipe
    pack("bpr", <<~RUBY)
      vehicle_blueprint :forged_frame, name: "Forged frame", chassis: "motorpool:mech_frame" do
        stage "Steel", recipe: :steel_ingot
        stage "Fit", seconds: 1
      end
    RUBY
    vboot(%w[bpr])
    a = char("Aria", room_id: "armory:smithy")
    4.times { @world.spawn(INGOT, into: a) }
    @g.craft(a, "steel_ingot") # an ordinary craft of the same recipe, done at t+10
    tick(5)
    proj = @v.start_project(a, "forged_frame") # the project's own, done at t+15
    assert_equal "crafting", proj["state"]
    assert proj["job"]
    tick(6)
    assert_equal "crafting", proj["state"], "someone else's craft of the recipe doesn't advance the project"
    assert_equal 1, a.items.count { |i| i.proto_id == "armory:steel_ingot" }, "and its ingot is kept"
    tick(6)
    assert_operator proj["stage"].to_i, :>=, 1
    tick(2)
    assert_equal "done", proj["state"]
    assert_equal 1, a.items.count { |i| i.proto_id == "armory:steel_ingot" }, "the project's own steel went into the frame"
    assert @v.vehicle(proj["vehicle"])
  end

  def test_a_cancelled_recipe_job_puts_the_stage_back
    pack("bpr", <<~RUBY)
      vehicle_blueprint :forged_frame, name: "Forged frame", chassis: "motorpool:mech_frame" do
        stage "Steel", recipe: :steel_ingot
      end
    RUBY
    vboot(%w[bpr])
    a = char("Aria", room_id: "armory:smithy")
    2.times { @world.spawn(INGOT, into: a) }
    proj = @v.start_project(a, "forged_frame")
    @g.cancel_job(a, proj["job"], reason: "test")
    assert_equal "ready", proj["state"]
    assert_nil proj["job"]
    @v.cancel_project(a)
    assert_equal 2, free_ingots(a)
  end

  def test_components_that_cannot_fit_are_refused_before_anything_starts
    pack("bpbad", <<~RUBY)
      vehicle_blueprint :bad_mech, name: "Bad mech", chassis: "motorpool:mech_frame" do
        component :no_such_slot, "motorpool:autocannon"
        stage "Frame", seconds: 1, materials: { "armory:iron_ingot" => 1 }
      end
    RUBY
    vboot(%w[bpbad])
    a = vchar("Aria", "mechbay")
    @world.spawn(INGOT, into: a)
    err = assert_raises(ValidationError) { @v.start_project(a, "bad_mech") }
    assert_match(/can't be built as designed/, err.message)
    assert_equal 1, free_ingots(a), "nothing reserved"
    assert_nil @v.active_project(a)
  end

  def test_a_component_that_fails_to_install_goes_to_the_builder
    vboot
    a = vchar("Aria", "mechbay")
    2.times { @world.spawn(INGOT, into: a) }
    proj = @v.start_project(a, "scout_mech")
    # Something about the chassis changed meanwhile: the sensor pod no longer fits.
    @v.singleton_class.prepend(Module.new do
      def part_fit_problem(v, item, at: nil) = item.proto_id == "motorpool:sensor_pod" ? "the mount is bent" : super
    end)
    tick(62)
    assert_equal "done", proj["state"]
    m = @v.vehicle(proj["vehicle"])
    assert_equal %w[motorpool:autocannon], @v.installed(m).keys.map(&:proto_id)
    pod = a.items.find { |i| i.proto_id == "motorpool:sensor_pod" }
    assert pod, "the builder keeps the part"
    assert_equal [{ "item" => pod.id, "slot" => "mech_head" }], proj["uninstalled"]
  end

  def test_construction_survives_a_restart_without_losing_or_doubling_anything
    vboot
    a = vchar("Aria", "mechbay")
    3.times { @world.spawn(INGOT, into: a) }
    proj = @v.start_project(a, "scout_mech")
    tick(10)
    @engine.save_all!
    @engine.shutdown!
    vboot
    a = @engine.instance_variable_get(:@players).load("Aria")
    @world.place_character(a, @world.room(a.room_id.to_s))
    @engine.events.publish(:character_login, character: a, session: nil)
    p2 = @v.active_project(a)
    assert_equal proj["id"], p2["id"]
    assert_equal 1, free_ingots(a)
    tick(60)
    assert_equal "done", p2["state"]
    assert_equal 1, ingots(a)
    assert_equal 1, @v.count
  end

  def test_remote_control_waits_through_a_copyover_only_for_its_session
    vboot
    a = vchar("Aria", "yard")
    d = vspawn("drone", "yard", owner: a)
    @v.remote_control(a, d)
    @engine.save_all!
    @engine.shutdown!
    # The next boot is a copyover's, and Aria doesn't come back with it
    # (a secure connection that has to reconnect): the link lapses at boot.
    vboot { |e| e.define_singleton_method(:resuming_copyover?) { @state != :running } }
    d2 = @v.vehicle(d.id)
    assert_nil @v.vd(d2)["rem"], "nobody came back for it"
    assert_equal "autonomous", @v.vd(d2)["mode"]
  end

  def test_look_outside_from_an_interior
    vboot
    a = vchar("Aria", "runway")
    ship = vspawn("corvette", "runway", owner: a)
    @v.board(a, ship)
    out = cmd(a, "look outside")
    assert_match(/Outside/, out)
    assert_match(/#{Regexp.escape(mp("runway").name)}/, out)
    @v.leave(a)
    refute_match(/Outside/, cmd(a, "look outside"), "outside anything, it isn't a vehicle view")
  end

  # -- persistence ------------------------------------------------------------------------------------------------

  def test_saved_and_restored_without_duplicates
    vboot
    a = vchar("Aria", "runway")
    ship = vspawn("corvette", "runway", owner: a)
    f = vspawn("starfighter", "runway", owner: a)
    @v.dock(f, ship)
    jeep = vspawn("jeep", "garage", owner: a)
    npc = @world.spawn("arena:sparrer", into: mp("garage"))
    @v.share(jeep, a, npc, "all")
    @v.board(npc, jeep, want: "control")
    crate = @world.spawn("motorpool:apple", into: jeep)
    ids = [*@v.vehicles.map(&:id), *@v.vehicles.flat_map { |x| x.items.map(&:id) }].sort
    assert_includes ids, crate.id
    @engine.save_all!
    @engine.save_all! # twice: nothing doubles
    @engine.shutdown!
    vboot
    assert_equal 3, @v.count
    assert_equal ids, [*@v.vehicles.map(&:id), *@v.vehicles.flat_map { |x| x.items.map(&:id) }].sort
    s2 = @v.vehicle(ship.id)
    f2 = @v.vehicle(f.id)
    assert_equal @v.interior_room(s2, "hangar"), f2.room
    assert_equal 1, @world.areas.keys.count { |k| k.start_with?("vint") }
    j2 = @v.vehicle(jeep.id)
    n2 = @world.find(npc.id)
    assert_equal j2, @v.vehicle_of(n2)
    assert_equal n2, @v.controller(j2)
  end

  def test_a_vehicle_saved_in_two_places_is_restored_once
    vboot
    jeep = vspawn("jeep", "garage")
    id = jeep.id
    @engine.save_all!
    # Crash between saving the area it left and the one it reached: both
    # state files list it.
    state = @engine.store.read_json("world/state/motorpool.json")
    room_entry = state["rooms"]["motorpool:garage"]
    state["rooms"]["motorpool:yard"] = { "vehicles" => room_entry["vehicles"] }
    @engine.store.write_json("world/state/motorpool.json", state)
    @engine.shutdown!
    vboot
    assert_equal 1, @v.vehicles.count { |x| x.id == id }
  end

  def test_migration_to_schema_8
    assert_operator Migrator::CURRENT, :>=, 8 # (0.23.0: 9, equipment advancement)
    store = Store.new(tmpdir)
    store.write_json("meta.json", { "schema" => 7, "snapshot_seq" => 2 })
    state = { "format" => 2, "area" => "x", "snapshot" => 2, "rooms" => { "x:a" => { "items" => [], "npcs" => [] } } }
    store.write_json("world/state/x.json", state)
    m = Migrator.new(store)
    assert_equal (7...Migrator::CURRENT).to_a, m.migrate!
    assert_equal Migrator::CURRENT, m.schema
    assert_equal state, store.read_json("world/state/x.json"), "nothing rewritten"
    store.write_json("meta.json", { "schema" => Migrator::CURRENT + 1 })
    assert_raises(StandardError) { Migrator.new(store).migrate! } # newer data is refused
  end

  # -- definitions, records, DSL --------------------------------------------------------------------------------

  def test_builder_records_override_and_validate
    vboot
    problems = @v.check_records({ "vehicle_scale" => { "kaiju" => { "rank" => 99 } } })
    refute_empty problems
    assert_empty @v.check_records({ "vehicle_scale" => { "kaiju" => { "rank" => 9, "size" => 50 } } })
    assert_empty @v.check_records({ "vehicle_category" => { "mech" => { "enabled" => false } } })
    bad = @v.check_records({ "movement_profile" => { "x" => { "modes" => { "nope" => {} } } } })
    assert(bad.any? { |p| p.include?("unknown movement_mode") })
  end

  def test_the_dsl_examples_load_as_a_pack
    pack("examples", File.read(File.join(YamiMUD::ROOT, "examples", "vehicles_dsl.rb")))
    vboot(%w[examples])
    assert_empty @v.defs.problems
    assert_equal "Battle Frame", @v.defs.category("mech").name
    assert_nil @v.defs.category("summoned_steed")
    assert @v.defs.category("golem")
    assert_equal "supernatural", @v.defs.category("golem")["nature"]
  end

  def test_prototype_vehicle_data_is_validated
    assert_raises(ValidationError) { Vehicles.check_proto!({ "category" => "mech", "bogus" => 1 }) }
    assert_raises(ValidationError) { Vehicles.check_proto!({ "positions" => { "pilot" => { "seats" => 0 } } }) }
    assert_raises(ValidationError) { Vehicles.check_proto!({ "requires" => { "control" => ["rm -rf"] } }) }
    assert Vehicles.check_proto!({ "requires" => { "control" => ["stat:reflexes>=20"] } })
    assert_raises(ValidationError) { Vehicles.check_component!({ "mass" => -1 }) }
  end

  def test_requirements_are_classless
    pack("licensed", "configure_vehicle_category :mech, name: 'Mech'\n")
    vboot
    a = vchar("Aria", "mechbay")
    m = vspawn("mech_frame", "mechbay", owner: a)
    assert_nil @v.unmet(a, m, ["stat:reflexes>=5"])
    assert_match(/reflexes/i, @v.unmet(a, m, ["stat:reflexes>=500"]).to_s)
    assert @v.unmet(a, m, ["flag:licensed"])
    assert_nil @v.unmet(a, m, [])
  end

  # -- commands ------------------------------------------------------------------------------------------------------

  def test_player_commands
    vboot
    a = vchar("Aria", "yard")
    bike = vspawn("motorcycle", "yard", owner: a)
    assert_match(/Driver/, cmd(a, "pilot motorcycle").then { @v.position_name(bike, @v.position_of(a)) })
    assert_match(/powers up/, cmd(a, "start"))
    assert_match(/reg V-/, cmd(a, "vehicle"))
    assert_match(/Throttle 80%/, cmd(a, "accelerate 80"))
    assert_match(/Driver\s+Aria/, cmd(a, "crew"))
    assert_match(/no installed components/, cmd(a, "components"))
    cmd(a, "north")
    tick(3)
    assert_equal mp("road1"), bike.room
    assert_equal mp("road1"), a.room
    assert_match(/Autopilot engaged/, cmd(a, "navigate motorpool:road2"))
    tick(3)
    assert_equal mp("road2"), bike.room
    assert_match(/powered on/, cmd(a, "vehicle history"))
    cmd(a, "dismount")
    assert_nil @v.vehicle_of(a)
    assert_match(/Exits/, cmd(a, "exit"))
    assert_match(/aren't aboard/, cmd(a, "sensors"))
    assert_equal @engine.commands.find("shutdown").capability, "admin" if @engine.commands.find("shutdown").respond_to?(:capability)
  end

  def test_in_game_help_topics_and_search
    vboot
    a = vchar
    index = cmd(a, "help")
    # 1.0.0: the index lists help categories (commands: 'commands')
    assert_match(/\bMounts and Vehicles\b/, index)
    assert_match(/Mounts and Vehicles\n.*pilot/m, cmd(a, "commands"))
    refute_match(/vehicleadmin/, cmd(a, "help vehicles"), "players never see staff commands")
    refute_match(/vehicleadmin/, index, "players never see staff commands")
    assert_match(/Mounts and Vehicles \(\d+\)/, cmd(a, "help topics"))
    assert_match(/Vehicles\s+Piloting, driving/, cmd(a, "help topics vehicles"))
    both = cmd(a, "help statistics") # a topic and a command alias
    assert_match(/── Statistics/, both)
    assert_match(/stats <statistic>/, both, "(1.0.19) the topic's own commands table says how to use it")
    assert_match(/pilot <vehicle>/, cmd(a, "help pilot"))
    assert_match(/Related:.*refuel/, cmd(a, "help fuel"))
    assert_match(/No help found/, cmd(a, "help qwxz"))
  end

  def test_room_view_lists_vehicles_and_riders
    vboot
    a = vchar("Aria", "yard")
    b = vchar("Bram", "yard")
    jeep = vspawn("jeep", "yard", owner: a)
    horse = vspawn("horse", "yard", owner: a)
    @v.board(a, horse, want: "control")
    view = ANSI.strip(Commands::Views.room(mp("yard"), b))
    assert_includes view, "an olive jeep is here."
    assert_includes view, "Aria is here, riding a chestnut horse."
    refute_includes view, "Aria is here.\n"
    jeep
  end

  def test_gmcp_payload_is_sent_only_to_those_aboard
    vboot
    a = vchar("Aria", "garage")
    jeep = vspawn("jeep", "garage", owner: a)
    @v.board(a, jeep, want: "control")
    pl = @v.payload(jeep, a)
    assert_equal jeep.id, pl["id"]
    assert pl["controlling"]
    assert_equal({ "driver" => ["Aria"] }, pl["crew"])
    b = vchar("Bram", "garage")
    refute_includes @v.audience(jeep), b
    assert_includes @v.audience(jeep), a
  end

  private

  def fixed_vboot(extra = []) = vboot(extra)
end
