# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../mapping_support"

# (1.1.5) A vehicle that drives by itself goes only where it was sent: before
# every step the exit is looked at again, where it leads and whether that room
# is still on its driver's map.
class TestMappingAutopilot < Minitest::Test
  include MappingSupport

  PACK = <<~RUBY
    toll :bridge, name: "The bridge toll", exits: %w[vale:s2:east], amount: 3, currency: :crowns, per: :both
  RUBY

  # A road s1 ... s8, a second one n1 ... n8 beside it, and a jeep on s1.
  def road(pack: nil, name: "Aria", owner: nil)
    pack("ways", pack) if pack
    boot(pack ? ["ways"] : [])
    @vs = @engine.vehicles
    street(8)
    street(8, y: 1, prefix: "n")
    [1, 8].each { |i| join("vale:s#{i}", "north", "vale:n#{i}") }
    pave
    a = know(walker(name, "vale:s1"), "vale:*")
    @jeep = @world.spawn("motorpool:jeep", into: rm("vale:s1"))
    @vs.set_owner(@jeep, owner ? (o = owner.call) : a)
    @vs.share(@jeep, o, a, ["all"]) if o
    type(a, "board jeep")
    type(a, "pilot", wait: 0.5)
    assert_equal @jeep, @vs.operated_by(a, "steer"), a.session.text
    @vs.power_on(@jeep)
    pump(5, step: 0.5)
    @seen = [@jeep.room.id]
    @engine.events.subscribe(:vehicle_moved, owner: self) { |e| @seen << e[:to].id if e[:vehicle].equal?(@jeep) }
    a
  end

  def pave
    area("vale").rooms.each_value { |r| r.set_attr("terrain", "road") }
    @world.geo_changed!
  end

  def turn(from, dir, to)
    @world.unlink(rm(from), dir)
    @world.link(rm(from), dir, rm(to))
    @world.geo_changed!
  end

  def until_at(id, max = 240)
    max.times { break if @jeep.room.id == id; pump(0.5, step: 0.25) }
    @jeep.room.id
  end

  def state(c) = @m.journey(c)&.state
  def said(c) = c.heard.join("\n")

  # ------------------------------------------------------------------------------------------------

  def test_an_exit_turned_to_a_place_they_do_not_know
    a = road
    make("vale:lair", [3, -1, 0], name: "The Echidna Lair")
    pave
    type(a, "travel S8")
    assert_equal :driving, state(a)
    until_at("vale:s2")
    turn("vale:s3", "east", "vale:lair")
    until_at("vale:s8")
    assert_equal "vale:s8", @jeep.room.id
    refute_includes @seen, "vale:lair", "it does not follow the exit"
    assert_equal %w[vale:s1 vale:s2 vale:s3 vale:s2 vale:s1 vale:n1], @seen.first(6), "back, and by the other road"
    refute a.explored?("vale:lair")
    refute_match(/echidna/i, said(a))
    assert_match(/The way has changed/, said(a))
    refute_match(/gives up/, said(a))
    assert_match(/arrived/, said(a))
  end

  def test_an_exit_turned_to_another_place_they_know
    a = road
    type(a, "travel S8")
    until_at("vale:s2")
    turn("vale:s3", "east", "vale:n2") # (known, and not where the way was to go)
    until_at("vale:s8")
    assert_equal "vale:s8", @jeep.room.id
    i = @seen.index("vale:s3")
    refute_nil i
    assert_nil @m.journey(a)
    # (whatever way it took then was worked out anew, not driven into by chance)
    assert_match(/The way has changed/, said(a))
  end

  def test_an_exit_turned_while_it_is_driving_through_it
    a = road
    make("vale:lair", [3, -1, 0], name: "The Echidna Lair")
    pave
    type(a, "travel S8")
    until_at("vale:s2")
    pump(0.25)
    assert @vs.moving?(@jeep), "under way to s3"
    turn("vale:s2", "east", "vale:lair")
    until_at("vale:s8")
    assert_equal "vale:s8", @jeep.room.id
    refute_includes @seen, "vale:lair"
    assert_equal %w[vale:s1 vale:s2 vale:s1 vale:n1], @seen.first(4)
  end

  def test_nothing_else_leads_there
    a = road
    type(a, "travel S8")
    until_at("vale:s2")
    @world.unlink(rm("vale:s5"), "east")
    @world.unlink(rm("vale:n5"), "east")
    @world.geo_changed!
    pump(90, step: 0.5)
    assert_equal :paused, state(a)
    refute @vs.navigating?(@jeep)
    at = @jeep.room.id
    pump(20, step: 0.5)
    assert_equal at, @jeep.room.id, "it stays there"
    assert_match(/know no way there/, said(a))
  end

  def test_a_room_that_leaves_their_map
    a = road
    type(a, "travel S8")
    until_at("vale:s2")
    rm("vale:s5").set_flag("no_map")
    @world.geo_changed!
    until_at("vale:s8")
    assert_equal "vale:s8", @jeep.room.id
    refute_includes @seen, "vale:s5", "not through a room that is on their map no longer"
  end

  def test_what_they_avoid_and_what_the_vehicle_can_do
    a = road
    type(a, "travel S8 avoid forest")
    until_at("vale:s2")
    rm("vale:s5").set_flag("no_vehicles")
    rm("vale:s6").set_attr("terrain", "forest")
    @world.geo_changed!
    until_at("vale:s8")
    assert_equal "vale:s8", @jeep.room.id
    assert_empty @seen & %w[vale:s5 vale:s6]
  end

  def test_taken_somewhere_else_it_does_not_drive_on
    a = road
    type(a, "travel S8")
    until_at("vale:s3")
    @vs.relocate(@jeep, rm("vale:n6"))
    pump(30, step: 0.5)
    assert_equal "vale:n6", @jeep.room.id, "none of the old directions is followed from there"
    assert_equal :paused, state(a)
    refute @vs.navigating?(@jeep)
    assert_match(/no longer on the way/, said(a))
    type(a, "travel resume")
    until_at("vale:s8")
    assert_equal %w[vale:n7 vale:n8 vale:s8], @seen.last(3)
    # sent with "navigate", it looks for another way from there, once
    @vs.navigate(@jeep, [rm("vale:s4")], by: a)
    until_at("vale:s7")
    @vs.relocate(@jeep, rm("vale:n3"))
    until_at("vale:s4")
    assert_equal "vale:s4", @jeep.room.id
  end

  # Sent with "navigate": the same check, and a detour only over what the
  # driver knows.
  def test_navigate
    a = road
    make("vale:lair", [3, -1, 0], name: "The Echidna Lair")
    make("vale:short", [4, -1, 0], name: "The Echidna Tunnel")
    join("vale:s3", "south", "vale:lair")
    join("vale:lair", "east", "vale:short")
    join("vale:short", "north", "vale:s4")
    pave
    @vs.navigate(@jeep, [rm("vale:s8")], by: a)
    until_at("vale:s2")
    turn("vale:s3", "east", "vale:n7")
    until_at("vale:s8")
    assert_equal "vale:s8", @jeep.room.id
    refute_includes @seen, "vale:lair", "the short cut is not on their map"
    refute_match(/echidna/i, said(a))
    # sent by nobody (its own mind, a script), it takes any way there is
    @vs.relocate(@jeep, rm("vale:s1"))
    @seen.clear
    turn("vale:s3", "east", "vale:s4")
    @vs.navigate(@jeep, [rm("vale:s8")])
    until_at("vale:s2")
    turn("vale:s3", "east", "vale:n1")
    until_at("vale:s8")
    assert_includes @seen, "vale:lair"
  end

  # A house on the way that is closed to them meanwhile, and one that they had
  # not seen when they set off.
  def test_navigate_and_a_room_that_leaves_their_map
    a = road
    @vs.navigate(@jeep, [rm("vale:s8")], by: a)
    until_at("vale:s2")
    rm("vale:s4").set_flag("no_map")
    until_at("vale:s8")
    assert_equal "vale:s8", @jeep.room.id
    refute_includes @seen, "vale:s4"
    make("vale:new", [9, 0, 0])
    join("vale:s8", "east", "vale:new")
    pave
    @vs.navigate(@jeep, [rm("vale:new")], by: a)
    until_at("vale:new")
    assert_equal "vale:new", @jeep.room.id, "a room given by its id is driven to, known or not"
    pump(1)
    assert_nil @vs.vd(@jeep)["nav"]
  end

  def test_navigate_gives_up_when_there_is_no_other_way
    a = road
    @vs.navigate(@jeep, [rm("vale:s8")], by: a)
    until_at("vale:s2")
    turn("vale:s3", "east", "vale:n1")
    @world.unlink(rm("vale:n4"), "east")
    @world.geo_changed!
    pump(60, step: 0.5)
    assert_equal "vale:s3", @jeep.room.id
    refute @vs.navigating?(@jeep)
    assert_match(/autopilot gives up: The way has changed/, said(a))
  end

  # A route saved by an earlier version says only the directions.
  def test_a_route_without_its_rooms_does_not_claim_to_have_arrived
    a = road
    nav = -> { @vs.vd(@jeep)["nav"] }
    @vs.navigate(@jeep, [rm("vale:s4")], by: a)
    nav.().delete("rooms")
    nav.().delete("unknown")
    until_at("vale:s2")
    assert_equal %w[vale:s3 vale:s4], nav.()["rooms"], "worked out while they still lead there"
    # (as if a server of 1.1.4 had driven it a step)
    nav.()["rooms"].unshift("vale:s2")
    until_at("vale:s4")
    pump(2)
    assert_nil nav.()
    # directions that lead somewhere else by now
    @vs.navigate(@jeep, [rm("vale:s1")], by: a)
    nav.().delete("rooms")
    make("vale:lair", [3, -1, 0], name: "The Echidna Lair")
    pave
    turn("vale:s2", "west", "vale:lair")
    @seen.clear
    until_at("vale:s1")
    refute_includes @seen, "vale:lair", "not blindly by the old directions"
    assert_equal "vale:s1", @jeep.room.id
    pump(1)
    assert_equal 2, said(a).scan("has arrived").size
  end

  # The ways change all the time: whatever happens, it never enters a room
  # that is not on their map at that moment, and it always comes to an end.
  def test_ways_that_change_at_random
    a = road
    lairs = Array.new(3) { |i| make("vale:lair#{i}", [i, 9, 0], name: "The Echidna Lair #{i}") }
    (2..7).each { |i| join("vale:s#{i}", "north", "vale:n#{i}") }
    pave
    towns = @world.areas["vale"].rooms.values - lairs
    wrong = []
    @engine.events.subscribe(:vehicle_moved, owner: self) { |e| wrong << e[:to].id unless @m.known?(a, e[:to]) }
    seed = Integer(ENV.fetch("SEED", 1150))
    r = Random.new(seed)
    moved = 0
    12.times do |round|
      goal = (towns - [@jeep.room]).sample(random: r)
      before = @seen.size
      if round.odd?
        type(a, "travel ##{num(goal.id)}")
      else
        begin
          @vs.navigate(@jeep, [goal], by: a)
        rescue YamiMUD::ValidationError
          next
        end
      end
      24.times do
        from = towns.sample(random: r)
        dir = %w[north east south west].sample(random: r)
        case r.rand(5)
        when 0 then @world.unlink(from, dir) if from.get_exit(dir)
        when 1 then from.set_flag("no_map") unless from.equal?(@jeep.room)
        when 2 then towns.each { |x| x.clear_flag("no_map") }
        else turn(from.id, dir, (r.rand(3).zero? ? lairs : towns).sample(random: r).id)
        end
        pump(0.5, step: 0.25)
      end
      towns.each { |x| x.clear_flag("no_map") }
      pump(120, step: 0.5) if @vs.navigating?(@jeep)
      refute @vs.navigating?(@jeep), "seed #{seed}, round #{round}: it comes to an end"
      refute_equal :driving, state(a), "seed #{seed}, round #{round}"
      type(a, "travel stop") if @m.journey(a)
      moved += @seen.size - before
    end
    assert_empty wrong & lairs.map(&:id), "seed #{seed}"
    assert_empty wrong, "seed #{seed}"
    refute_match(/echidna/i, said(a))
    assert_operator moved, :>, 10
  end

  FERRY = <<~RUBY
    transport_service :boat, name: "The Little Boat", kind: :ferry, stops: %w[vale:s4 isle:s1], movement: %w[foot road], requires: ["flag:member"], every: 20, boarding: 5, duration: 3, fare: 2, currency: :crowns
  RUBY

  def crossing(**o)
    a = road(pack: FERRY, **o)
    street(2, "isle")
    join("vale:s4", "ferry", "isle:s1", back: "ferry")
    @world.areas["isle"].rooms.each_value { |r| r.set_attr("terrain", "road") }
    @world.geo_changed!
    @m.definitions_changed!
    know(a, "isle:*")
    @eco.issue(to: a, cur: "crowns", amount: 20, source: "test", op: "ferry")
    a
  end

  # A service's conditions are the traveler's to meet, not the vehicle's.
  def test_a_service_and_its_conditions
    a = crossing
    to = num("isle:s2")
    assert_match(/The Little Boat does not take you: you do not meet its conditions/, no_route(a, "isle:s2", pay: true))
    a.set_flag("member")
    assert_equal %w[east east east ferry east], dirs(a, "isle:s2", pay: true)
    type(a, "travel ##{to} pay")
    until_at("vale:s4")
    a.clear_flag("member")
    pump(60, step: 0.5)
    assert_equal "vale:s4", @jeep.room.id
    assert_equal :paused, state(a)
    refute @vs.navigating?(@jeep)
    assert_equal 20, @eco.carried(a, "crowns"), "nothing was paid"
    assert_match(/Little Boat does not take you/, said(a))
    a.set_flag("member")
    type(a, "travel resume")
    until_at("isle:s2")
    assert_equal ["isle:s2", 18], [@jeep.room.id, @eco.carried(a, "crowns")]
  end

  def test_navigate_by_a_service_with_conditions
    a = crossing
    @vs.navigate(@jeep, [rm("isle:s1")], by: a)
    pump(60, step: 0.5)
    assert_equal "vale:s4", @jeep.room.id
    assert_match(/does not take you: you do not meet its conditions/, said(a))
    a.set_flag("member")
    pump(0.05) until (@m.clock % 20) < 0.06
    @vs.navigate(@jeep, [rm("isle:s1")], by: a)
    until_at("isle:s1")
    assert_equal "isle:s1", @jeep.room.id, said(a)
  end

  # What it tows has to fit through as well.
  def test_a_trailer
    a = road
    mule = @world.spawn("motorpool:war_mech", into: rm("vale:s1"))
    ex = rm("vale:s3").get_exit("east")
    ex.vehicle = { "max_mass" => @vs.engineering(@jeep)["mass"] + 1 }
    assert_equal %w[east] * 7, dirs(a, "vale:s8")
    @vs.vd(@jeep)["tow"] = mule.id
    @vs.vd(mule)["towed_by"] = @jeep.id
    assert_equal mule, @vs.towed(@jeep)
    assert_equal %w[n1 n2 n3], path(a, "vale:s8").first(3)
  end

  def test_whoever_travels_pays_not_the_owner
    lender = nil
    a = road(pack: PACK, owner: -> { lender = walker("Olga", "vale:s1") })
    [[a, 10], [lender, 10]].each { |c, n| @eco.issue(to: c, cur: "crowns", amount: n, source: "test", op: "t#{c.name}") }
    type(a, "travel S4 pay")
    until_at("vale:s4")
    assert_equal ["vale:s4", 7, 10], [@jeep.room.id, @eco.carried(a, "crowns"), @eco.carried(lender, "crowns")]
  end
end
