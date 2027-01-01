# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../mapping_support"

# (1.1.4) Automatic travel: ordinary moves, one at a time; what stops it and
# what it asks before; what is kept over a restart; services with timetables.
class TestMappingTravel < Minitest::Test
  include MappingSupport

  PACK = <<~RUBY
    terrain(:mire) { name "Mire"; symbol "%"; color "green"; travel_time 2; movement_cost 5 }
    toll :bridge, name: "The bridge toll", exits: %w[vale:s2:east], amount: 3, currency: :crowns
  RUBY
  FERRY = <<~RUBY
    transport_service :boat, name: "The Little Boat", kind: :ferry, stops: %w[vale:s4 isle:s1], every: 20, boarding: 5, duration: 3, capacity: 1, fare: 2, currency: :crowns
  RUBY

  def town(n = 5, pack: nil, config: {})
    pack("ways", pack || "terrain(:mire) { name \"Mire\"; symbol \"%\"; color \"green\"; travel_time 2; movement_cost 5 }") if pack != false
    boot(pack == false ? [] : ["ways"], config)
    street(n)
    know(walker("Aria", "vale:s1"), "vale:*")
  end

  def rich(c, n = 20) = @eco.issue(to: c, cur: "crowns", amount: n, source: "test", op: "test:#{c.name}:#{@t}")
  def purse(c) = @eco.carried(c, "crowns")
  def state(c) = @m.journey(c)&.state

  # ------------------------------------------------------------------------------------------------

  def test_it_walks_there_one_ordinary_move_at_a_time
    a = town
    b = walker("Bram", "vale:s3") # a witness
    moves = []
    @engine.events.subscribe(:before_move, owner: self) { |e| moves << [@t.round(2), e[:from].id, e[:to].id] if e[:actor].equal?(a) }
    tired = []
    @engine.events.subscribe(:actor_entered, owner: self, priority: -200) { |e| tired << @rpg.resource_value(a, :stamina) if e[:actor].equal?(a) }
    out = type(a, "travel S5")
    assert_match(/You set off for S5: 4 rooms/, out)
    pump(6)
    assert_equal "vale:s5", a.room.id
    assert_equal [%w[vale:s1 vale:s2], %w[vale:s2 vale:s3], %w[vale:s3 vale:s4], %w[vale:s4 vale:s5]], moves.map { |_, f, t| [f, t] }, "every step once, in order"
    assert(moves.each_cons(2).all? { |x, y| y[0] - x[0] >= 0.45 }, "not faster than its pace: #{moves.inspect}")
    assert_operator tired.min, :<, @rpg.resource_max(a, :stamina), "it tires like walking"
    assert_match(/Aria.*(arrives|leaves|walks)/i, b.heard.join("\n"), "others see them pass")
    assert_match(/You have arrived at S5/, a.heard.join("\n"))
    assert_nil @m.journey(a)
    assert_nil (a["map_data"] || {})["journey"]
    assert_match(/not traveling/, type(a, "travel status"))
  end

  def test_doors_are_opened_and_locked_ones_need_the_key
    a = town
    @world.unlink(rm("vale:s2"), "east")
    @world.unlink(rm("vale:s3"), "west")
    join("vale:s2", "east", "vale:s3", flags: %w[door closed])
    type(a, "travel S4")
    pump(5)
    assert_equal "vale:s4", a.room.id
    refute rm("vale:s2").get_exit("east").closed?, "opened, as by hand"
    # someone locks it while they are on the way back
    type(a, "travel S1")
    ex = rm("vale:s3").get_exit("west")
    ex.set_flag("closed")
    ex.set_flag("locked")
    pump(5)
    assert_equal "vale:s3", a.room.id
    assert_equal :paused, state(a)
  end

  def test_a_move_by_hand_takes_over
    a = town(8)
    type(a, "travel S8")
    pump(1)
    type(a, "say hello")
    type(a, "look")
    assert_equal :walking, state(a), "talking and looking do not stop it"
    here = a.room.id
    type(a, "west")
    assert_equal :paused, state(a)
    at = a.room.id
    refute_equal here, at
    pump(5)
    assert_equal at, a.room.id, "it does not go on by itself"
    assert_match(/paused: you took over/, type(a, "travel status"))
    type(a, "travel resume")
    pump(6)
    assert_equal "vale:s8", a.room.id
  end

  def test_pause_and_stop
    a = town(8)
    type(a, "travel S8")
    pump(1)
    type(a, "travel pause")
    at = a.room.id
    pump(3)
    assert_equal at, a.room.id
    assert_match(/give up/, type(a, "travel stop"))
    pump(3)
    assert_equal at, a.room.id
    assert_match(/not traveling/, type(a, "travel stop"))
    assert_match(/no journey/, type(a, "travel resume"))
  end

  def test_a_fight_stops_it
    a = town(8)
    prepare!(a)
    wolf = @world.spawn("arena:wolf", into: rm("vale:s4"))
    @engine.events.subscribe(:actor_entered, owner: self) { |e| @c.engage(wolf, a) if e[:actor].equal?(a) && e[:room].id == "vale:s4" }
    type(a, "travel S8")
    pump(3)
    assert @c.engaged?(a)
    assert_equal "vale:s4", a.room.id
    assert_equal :paused, state(a)
    assert_match(/You stop on the way to S8: you are in a fight/, a.heard.join("\n"))
    assert_match(/cannot travel during a fight/, type(a, "travel S8"))
    pump(3)
    assert_equal "vale:s4", a.room.id
  end

  def test_a_veto_is_a_stop_not_a_loop
    a = town
    asked = 0
    @engine.events.subscribe(:before_move, owner: self) do |e|
      next unless e[:actor].equal?(a) && e[:to].id == "vale:s3"

      asked += 1
      e.cancel!("A guard shakes his head.")
    end
    type(a, "travel S5")
    pump(10)
    assert_equal 1, asked, "asked once"
    assert_equal "vale:s2", a.room.id
    assert_equal :paused, state(a)
    assert_match(/A guard shakes his head/, a.session.text)
  end

  def test_a_way_that_changes_is_replaced
    a = town(6)
    street(6, y: 1, prefix: "n")
    (1..6).each { |i| join("vale:s#{i}", "north", "vale:n#{i}") }
    know(a, "vale:*")
    type(a, "travel S6")
    pump(0.6)
    @world.unlink(rm("vale:s4"), "east")
    pump(8)
    assert_equal "vale:s6", a.room.id
    assert_match(/The way has changed/, a.heard.join("\n"))
    # and when nothing else is left, it says so
    a2 = know(walker("Bram", "vale:s1"), "vale:*")
    type(a2, "travel S6")
    pump(0.6)
    %w[s5 n5 s4 n4].each { |k| @world.unlink(rm("vale:#{k}"), "east") }
    pump(8)
    assert_equal :paused, state(a2)
    refute_equal "vale:s6", a2.room.id
  end

  def test_moved_by_something_else
    a = town(8)
    type(a, "travel S8")
    pump(1)
    @world.move_actor(a, rm("vale:s7")) # (a trap, a spell, a friend)
    at = @t
    pump(4)
    assert_operator @t, :>, at
    assert_equal :paused, state(a)
    assert_equal "vale:s7", a.room.id, "no step from a room it did not expect"
  end

  # -- money ----------------------------------------------------------------------------------------------

  def test_tolls_only_with_leave_and_never_more_than_said
    a = town(5, pack: PACK)
    rich(a, 10)
    assert_match(/costs a toll.*'pay'/, type(a, "travel S5"))
    assert_nil @m.journey(a)
    assert_equal 10, purse(a)
    out = type(a, "travel S5 pay")
    assert_match(/Tolls: .*3/, out)
    pump(4)
    assert_equal "vale:s5", a.room.id
    assert_equal 7, purse(a), "once"
    # the price goes up while they are on their way
    type(a, "travel S1")
    pump(4)
    assert_equal 7, purse(a), "nothing on the way back"
    type(a, "travel S5 pay")
    pump(4)
    assert_equal 4, purse(a)
  end

  def test_a_dearer_toll_than_agreed_stops_it
    a = town(5, pack: PACK)
    rich(a, 50)
    dearer = 0
    @eco.tolls.register_toll_source(:test) do |_actor, from, to, _how|
      dearer.positive? && from.id == "vale:s3" && to&.id == "vale:s4" ? [Struct.new(:name, :amount) { def [](k) = { "amount" => amount, "currency" => "crowns" }[k.to_s]; def id = "extra" }.new("The new gate", dearer)] : []
    end
    type(a, "travel S5 pay")
    dearer = 5
    pump(5)
    assert_equal "vale:s3", a.room.id
    assert_equal :paused, state(a)
    assert_match(/The new gate costs more than you allowed/, a.heard.join("\n"))
    assert_equal 47, purse(a)
  end

  # -- what is kept -----------------------------------------------------------------------------------------

  def test_after_a_restart_nothing_walks_by_itself
    a = town(8)
    a.session.define_singleton_method(:idle_seconds) { 0 }
    type(a, "travel S8 safe")
    pump(1)
    at = a.room.id
    saved = JSON.parse(JSON.generate(a.to_h))
    assert_equal({ "to" => ["vale:s8"], "name" => "S8", "mode" => "safe" }, saved["props"]["map_data"]["journey"], "where to, and not one step")
    @engine.save_all!
    @engine.shutdown!
    boot(["ways"])
    b = YamiMUD::Character.from_h(saved)
    @world.place_character(b, rm(at))
    listen!(b)
    @engine.events.publish(:character_login, character: b)
    pump(5)
    assert_equal at, b.room.id
    assert_match(/You were on your way to S8/, b.heard.join("\n"))
    assert_equal "paused", @m.travel_payload(b)["state"]
    type(b, "travel resume")
    pump(6)
    assert_equal "vale:s8", b.room.id
  end

  def test_a_lost_connection_pauses_it
    a = town(8)
    seen = steps_of(a)
    type(a, "travel S8")
    pump(1)
    s = a.session
    a.session = nil
    @engine.events.publish(:character_linkdead, character: a)
    at = a.room.id
    pump(5)
    assert_equal at, a.room.id
    a.session = s
    @engine.events.publish(:character_reconnect, character: a)
    pump(5)
    assert_equal at, a.room.id, "nothing is replayed"
    type(a, "travel resume")
    pump(6)
    assert_equal (1..8).map { |i| "vale:s#{i}" }, seen, "every room once"
  end

  def test_leaving_the_game_leaves_nothing_behind
    a = town(8)
    ["map", "map area", "map find s", "route S3"].each { |l| type(a, l) }
    gmcp(a, "Yami.Map.Get", "what" => "others")
    gmcp(a, "Yami.Map.Get", "what" => "area", "area" => "vale")
    type(a, "travel S8")
    pump(1)
    @engine.events.publish(:character_logout, character: a)
    %i[@journeys @searches @watchers @learned @impassable @names @own_vehicles @layouts @sending].each { |v| assert_empty @m.instance_variable_get(v) || {}, v.to_s }
    at = a.room.id
    pump(3)
    assert_equal at, a.room.id
  end

  def test_saved_routes_go_through_their_stops
    a = town(6)
    type(a, "route save home S1")
    @world.move_actor(a, rm("vale:s6"))
    out = type(a, "travel home")
    assert_match(/You set off for home/i, out)
    pump(6)
    assert_equal "vale:s1", a.room.id
    assert_match(/home/i, type(a, "route list"))
    assert_match(/forget/, type(a, "route forget home"))
    assert_match(/do not know a place/, type(a, "travel home"))
  end

  def test_it_can_be_switched_off
    a = town(4, config: { "mapping" => { "travel" => false } })
    assert_match(/switched off/, type(a, "travel S4"))
    assert_match(/3 east/, type(a, "route S4"))
  end

  # -- services ----------------------------------------------------------------------------------------------

  def harbor
    a = town(4, pack: FERRY)
    street(2, "isle")
    join("vale:s4", "ferry", "isle:s1", back: "ferry")
    @m.definitions_changed!
    know(a, "isle:*")
  end

  def at_departure(offset = 0)
    # (a departure every 20 seconds of the clock)
    pump(0.05) until ((@m.clock - offset) % 20) < 0.06
  end

  def test_a_ferry_has_times_places_and_a_fare
    a = harbor
    rich(a, 20)
    b = know(walker("Bram", "vale:s4"), "vale:*", "isle:*")
    rich(b, 20)
    assert_empty YamiMUD::Mapping::Checks.new(@world, @m.defs).definitions.select { |s, _| s == "error" }
    @world.move_actor(a, rm("vale:s4"))
    at_departure(7)
    assert_match(/not here\. The next one leaves in/, type(a, "ferry"))
    assert_equal 20, purse(a), "nothing is paid for waiting"
    at_departure
    type(a, "ferry")
    assert_match(/full/, type(b, "ferry"))
    assert_equal [18, 20], [purse(a), purse(b)]
    assert_equal "vale:s4", a.room.id, "it takes a while"
    pump(4)
    assert_equal "isle:s1", a.room.id
    assert_equal 18, purse(a)
    assert_match(/The Little Boat/, type(a, "map transport"))
  end

  def test_travel_waits_for_it_and_pays_with_leave
    a = harbor
    rich(a, 20)
    assert_match(/costs a toll or a fare/, type(a, "travel S2 pay") + type(a, "route ##{num('isle:s2')}"))
    type(a, "travel stop")
    at_departure(6)
    type(a, "travel ##{num('isle:s2')} pay")
    pump(40)
    assert_equal "isle:s2", a.room.id
    assert_equal 18, purse(a)
    assert_match(/You wait for The Little Boat/, a.heard.join("\n"))
  end

  def test_vehicles_and_mounts_on_a_ferry
    a = town(4, pack: FERRY.sub("fare: 2", "movement: %w[foot road], fare: 2") + FERRY.sub(":boat", ":raft").sub("Little Boat", "Raft").sub("kind: :ferry", "kind: :boat").sub("isle:s1", "isle:s2"))
    street(2, "isle")
    @world.unlink(rm("isle:s1"), "east")
    @world.unlink(rm("isle:s2"), "west")
    join("vale:s4", "ferry", "isle:s1", back: "ferry")
    join("vale:s4", "boat", "isle:s2", back: "boat")
    @world.areas.values_at("vale", "isle").each { |x| x.rooms.each_value { |r| r.set_attr("terrain", "road") } }
    @world.geo_changed!
    @m.definitions_changed!
    know(a, "vale:*", "isle:*")
    rich(a, 20)
    vs = @engine.vehicles
    jeep = @world.spawn("motorpool:jeep", into: rm("vale:s4"))
    vs.set_owner(jeep, a)
    @world.move_actor(a, rm("vale:s4"))
    type(a, "board jeep")
    type(a, "pilot", wait: 0.5)
    vs.power_on(jeep)
    pump(5, step: 0.5)
    at_departure(7)
    assert_match(/not here\. The next one leaves in/, type(a, "go ferry"))
    at_departure(1)
    assert_match(/does not take you in or on that/, type(a, "go boat"))
    assert_match(/The Raft does not take you in or on that/, no_route(a, "isle:s2", pay: true))
    assert_equal [%w[ferry], { "crowns" => 2 }], [dirs(a, "isle:s1", pay: true), route(a, "isle:s1", pay: true).tolls]
    # the autopilot waits for it, pays once, and crosses in the ferry's time
    at_departure(7)
    type(a, "travel ##{num('isle:s1')} pay")
    pump(1)
    assert_match(/You wait for The Little Boat/, a.heard.join("\n"))
    assert_equal "vale:s4", jeep.room.id
    pump(30, step: 0.1)
    assert_equal "isle:s1", jeep.room.id, a.heard.last(4).join("\n")
    assert_equal 18, purse(a)
    assert_nil @m.journey(a)
  end

  # (1.1.5) What a service asks can change while they are on their way: it is
  # asked again at the stop, before anything is waited for or paid.
  def test_a_service_that_no_longer_takes_them
    a = town(4, pack: FERRY.sub("fare: 2", 'requires: ["flag:member"], fare: 2'))
    street(2, "isle")
    join("vale:s4", "ferry", "isle:s1", back: "ferry")
    @m.definitions_changed!
    know(a, "isle:*")
    rich(a, 20)
    assert_match(/does not take you: you do not meet its conditions/, type(a, "travel ##{num('isle:s2')} pay"))
    a.set_flag("member")
    type(a, "travel ##{num('isle:s2')} pay")
    pump(0.6)
    a.clear_flag("member")
    pump(60)
    assert_equal "vale:s4", a.room.id
    assert_equal 20, purse(a)
    refute_match(/You wait for/, a.heard.join("\n"), "it does not wait for what would refuse it")
    assert_equal :paused, state(a)
    a.set_flag("member")
    type(a, "travel resume")
    pump(40)
    assert_equal ["isle:s2", 18], [a.room.id, purse(a)]
  end

  def test_a_full_ferry_is_waited_for
    a = harbor
    rich(a, 20)
    b = know(walker("Bram", "vale:s4"), "vale:*", "isle:*")
    rich(b, 20)
    @world.move_actor(a, rm("vale:s4"))
    at_departure
    type(b, "ferry") # (it takes one)
    type(a, "travel ##{num('isle:s1')} pay")
    pump(2)
    assert_match(/You wait for The Little Boat/, a.heard.join("\n"))
    assert_equal :walking, state(a)
    pump(26)
    assert_equal ["isle:s1", 18], [a.room.id, purse(a)]
  end

  def test_a_crossing_that_a_restart_interrupts
    a = harbor
    rich(a, 20)
    @world.move_actor(a, rm("vale:s4"))
    at_departure
    type(a, "ferry")
    assert_equal 18, purse(a)
    assert_equal "vale:s4", a.room.id, "under way"
    saved = JSON.parse(JSON.generate(a.to_h))
    @engine.save_all!
    @engine.shutdown!
    pack("ways", FERRY)
    boot(["ways"])
    @m.definitions_changed!
    b = YamiMUD::Character.from_h(saved)
    @world.place_character(b, rm("vale:s4"))
    listen!(b)
    had = purse(b)
    assert_empty route(b, "isle:s1").tolls, "paid already"
    at_departure
    type(b, "ferry")
    pump(4)
    assert_equal "isle:s1", b.room.id
    assert_equal had, purse(b), "not twice"
    at_departure
    type(b, "ferry")
    assert_equal had - 2, purse(b), "but the way back costs"
  end
end
