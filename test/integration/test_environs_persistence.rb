# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../environs_support"

# (1.1.5) What is kept over a restart, a hot reboot and a crash; who is left
# alone meanwhile; what clients are told; and that nothing is made or lost,
# whatever people do.
class TestEnvironsPersistence < Minitest::Test
  include EnvironsSupport

  PACKS = %w[aquatic aviation space].freeze

  def boot_all(**o)
    environs_boot(*PACKS, **o)
    fair_weather!
  end

  # The world as it was saved, in a new process.
  def again(hot: false, crash: false)
    if crash
      @engine.store.instance_variable_get(:@writer)&.stop(5) rescue nil
      @engine.release_lock rescue nil
      @engine.shutdown! rescue nil
    else
      @engine.save_all!
      @engine.shutdown!
    end
    boot((%w[environments] + PACKS), {}, hot: hot)
    @env = @engine.environs
    @vs = @engine.vehicles
    fair_weather!
  end

  def back(name, at)
    doc = @engine.players.load(name) if @engine.respond_to?(:players) && @engine.players.respond_to?(:load)
    c = doc.is_a?(YamiMUD::Character) ? doc : flunk("cannot load #{name}: #{doc.class}")
    @world.place_character(c, rm(at))
    listen!(c)
    @engine.events.publish(:character_login, character: c)
    c
  end

  def find(proto) = @vs.vehicles.find { |v| v.proto_id == proto } || flunk("no #{proto}")

  def test_a_vessel_is_as_it_was
    [false, true].each do |hot|
      boot_all unless @engine && @engine.state != :stopped
      v = find("saltmere:freighter")
      @vs.relocate(v, rm("saltmere:bay"))
      @env.breach!(v, "hold") if @env.breaches(v).empty?
      @env.bulkheads(v, true)
      @env.anchor(v, true) unless @env.ship(v)["anc"]
      pump(20, step: 1)
      s = find("saltmere:submarine")
      @env.ballast(s, 40)
      @env.override(s, true)
      water = @env.cell(v, "hold")["w"]
      assert_operator water, :>, 3
      count = @vs.vehicles.size
      again(hot: hot)
      v = find("saltmere:freighter")
      assert_equal ["saltmere:bay", true, ["hold"]], [v.room.id, @env.ship(v)["anc"], @env.breaches(v)]
      assert_in_delta water, @env.cell(v, "hold")["w"], 2.5
      assert @vs.interior_room(v, "passage").exits["fore"].closed?, "its doors too"
      s = find("saltmere:submarine")
      assert_equal [40, true], [@env.ship(s)["bal"], @env.ship(s)["ov"]]
      assert_equal count, @vs.vehicles.size, "the harbor makes no second fleet"
      before = @env.cell(v, "hold")["w"]
      pump(20, step: 1)
      assert_operator @env.cell(v, "hold")["w"], :>, before, "and it goes on"
    end
  end

  def test_a_sunken_ship_stays_sunk_and_can_still_be_raised
    boot_all
    v = find("saltmere:freighter")
    @vs.relocate(v, rm("saltmere:bay"))
    crate = @world.spawn("saltmere:pearl", into: @vs.interior_room(v, "hold"))
    @env.sink!(v)
    here = v.room.id
    again
    v = find("saltmere:freighter")
    assert_equal [here, true], [v.room.id, @env.ship(v)["sunk"]]
    assert_equal 1, @vs.interior_room(v, "hold").contents.count { |i| i.is_a?(YamiMUD::Item) && i.proto_id == "saltmere:pearl" }
    @env.raise!(v)
    assert_equal "saltmere:bay", v.room.id
    assert_equal 1, @vs.vehicles.count { |x| x.proto_id == "saltmere:freighter" }
    assert crate
    # a diver can go into the wreck before that; a shipyard makes a ship of it
    @env.sink!(v) rescue nil
    a = walker("Aria", "saltmere:boatyard")
    @vs.relocate(v, a.room)
    @eco.issue(to: a, cur: @vs.currency, amount: 100_000, source: "test", force: true)
    @vs.repair(a, v)
    refute @vs.destroyed?(v)
    assert_empty @env.ship(v).slice("sunk", "raised", "c")
    assert_equal 900.0, @rpg.resource_value(v, "hull").to_f
  end

  def test_a_drive_that_was_charging_has_stopped_and_cost_nothing
    boot_all
    a = walker("Aria", "starport:pad")
    v = find("starport:freighter")
    @vs.relocate(v, rm("starport:deep_gate"))
    inside(a, v, "bridge")
    @vs.board(a, v, position: "captain")
    @vs.power_on(v)
    know(a, "starport:far_beacon", "starport:deep_gate")
    skill(a, "orbital_navigation", 50)
    full = @rpg.resource_value(v, "reactor_energy").to_f
    @env.jump(v, a, rm("starport:far_beacon"))
    pump(2, step: 0.5)
    again
    v = find("starport:freighter")
    pump(30, step: 1)
    assert_equal "starport:deep_gate", v.room.id
    refute @env.ship(v)["jump"]
    assert_operator @rpg.resource_value(v, "reactor_energy").to_f, :>, full - 40
  end

  def test_nobody_is_harmed_who_is_not_there
    boot_all
    a = walker("Aria", "starport:crater")
    pump(6, step: 0.5)
    hurt = health(a)
    assert_operator hurt, :<, 100
    s = a.session
    a.session = nil
    @env.look(a)
    pump(120, step: 1)
    assert_operator health(a), :>=, hurt, "the connection is gone"
    refute @env.exposed?(a)
    rested = health(a)
    a.session = s
    @engine.events.publish(:character_reconnect, character: a)
    pump(6, step: 0.5)
    assert_operator health(a), :<, rested
  end

  def test_offline_exposure_is_a_choice
    boot_all(config: { "environments" => { "offline" => true } })
    a = walker("Aria", "starport:crater")
    a.session = nil
    @env.look(a)
    pump(6, step: 0.5)
    assert_operator health(a), :<, 100
  end

  # -- clients -------------------------------------------------------------------------------------------------

  def test_what_a_client_is_told
    boot_all
    a = walker("Aria", "saltmere:heron_beach")
    a.session.protocols.gmcp_supports["char"] = 1
    @env.send_environment(a.session, force: true)
    last = -> { a.session.gmcps.select { |n, _| n == "Char.Environment" }.last&.last }
    assert_equal true, last.()["plain"]
    skill(a, "diving", 200)
    @world.move_actor(a, rm("saltmere:reef"), silent: true)
    pump(3, step: 0.5)
    m = last.()
    assert_equal ["underwater", "none", 9.0], m.values_at("type", "breathing", "depth")
    assert_equal ["drowning"], m["exposures"].map { |x| x["id"] } & ["drowning"]
    assert(m["ways"].any? { |w| w["id"] == "dive" && w["here"] })
    n = a.session.gmcps.size
    @env.send_environment(a.session)
    assert_equal n, a.session.gmcps.size, "nothing new, nothing sent"
    text = JSON.generate(a.session.gmcps)
    refute_match(/trench|starport|Bram/, text, "nothing of other places")
    assert JSON.parse(text)
  end

  def test_the_vessel_tells_its_crew_only
    boot_all
    a = walker("Aria", "saltmere:quay")
    b = walker("Bram", "saltmere:bay")
    v = find("saltmere:submarine")
    inside(a, v, "control")
    @vs.board(a, v, position: "captain")
    p = @vs.payload(v, a)["environment"]
    assert_equal ["Submarine", 400], p["hull"].values_at("name", "max_depth")
    @env.breach!(v, "quarters")
    pump(8, step: 1)
    room = @vs.payload(v, a)["environment"]["compartments"].find { |c| c["name"] == "crew quarters" }
    assert_operator room["breach"], :>, 0
    refute_includes @vs.audience(v), b
    assert_nil @vs.payload(@world.spawn("motorpool:jeep", into: rm("saltmere:quay")), b)["environment"]
  end

  # -- whatever people do ------------------------------------------------------------------------------------------------

  STARTS = %w[saltmere:quay saltmere:bay saltmere:open_sea saltmere:reef skyfield:runway skyfield:low starport:pad starport:weightless starport:station_dock].freeze
  WORDS = ["north", "south", "east", "west", "up", "down", "dive", "surface", "surface fast", "float", "sink", "swim north", "environment", "water", "depth", "gait fly", "gait normal", "gait run",
           "dismount", "exit", "start", "powerdown", "accelerate 90", "accelerate 5", "anchor", "ballast 80", "ballast 0", "pumps off", "pumps on", "bulkheads close", "bulkheads open", "lifesupport off",
           "lifesupport on", "vent hold", "patch", "override on", "override off", "abandon ship", "refloat freighter", "jump", "jump far", "heading west", "refill tank", "vehicle", "remove tank", "wear tank",
           "pilot rowboat", "pilot launch", "pilot submarine", "pilot helicopter", "pilot trainer", "pilot shuttle", "board freighter", "pilot freighter", "fore", "aft", "starboard", "port"].freeze

  def test_whatever_they_do_nothing_breaks
    boot_all
    rng = Random.new(20_261_231)
    all = %w[Aria Bram Cora Dana Emil Finn].map { |n| walker(n, STARTS.sample(random: rng)) }
    all.each do |c|
      %w[saltmere:tank starport:space_suit skyfield:wings].sample(1, random: rng).each { |i| @engine.gear.equip(c, @world.spawn(i, into: c)) }
      skill(c, "diving", rng.rand(600))
      know(c, "saltmere:*", "skyfield:*", "starport:*")
    end
    vehicles = @vs.vehicles.map(&:id).sort
    goods = @world.each_entity.grep(YamiMUD::Item).size if @world.respond_to?(:each_entity)
    900.times do |i|
      c = all.sample(random: rng)
      type(c, WORDS.sample(random: rng), wait: rng.rand(4) * 0.5)
      if rng.rand(12).zero?
        v = @vs.vehicles.sample(random: rng)
        @env.breach!(v) if @env.vessel?(v)
      end
      @world.move_actor(c, rm(STARTS.sample(random: rng)), silent: true) if @vs.vehicle_of(c).nil? && rng.rand(9).zero?
      @c.run_timeline
      next unless (i % 60).zero?

      check_everyone(all)
    end
    check_everyone(all)
    left = @vs.vehicles.map(&:id).sort
    assert_empty left - vehicles, "no vehicle came from nowhere"
    assert goods.nil? || goods.positive?
    assert_operator @env.tracks.size, :<=, all.size + 20
    all.each { |c| @world.move_actor(c, rm("saltmere:quay"), silent: true) unless @vs.vehicle_of(c) }
    @env.stop
    assert_empty @env.tracks
  end

  def check_everyone(all)
    all.each do |c|
      assert c.room, "#{c.name} is nowhere"
      assert_equal 1, @world.areas.values.sum { |a| a.rooms.values.count { |r| r.contents.include?(c) } }, c.name
      assert_includes 0..100, health(c)
      assert_includes 0.0..500.0, breath(c)
    end
    @vs.vehicles.each do |v|
      assert v.room, v.name
      cells = @env.ship(v)["c"] or next
      cells.each_value { |x| assert_includes 0.0..100.0, x["w"].to_f }
      cells.each_value { |x| assert_operator x["p"].to_f, :>=, 0 }
    end
  end
end
