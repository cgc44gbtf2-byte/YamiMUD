# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../territory_support"

# Territory and vehicles (docs/TERRITORY.md#policies): combat by and
# against those in or on real vehicles is checked in the territory the
# vehicle stands in. Vehicles are found through the vehicle system
# (occupancy for those seated aboard, interiors for those inside), never
# from an actor's stored aboard data (a Hash of seat and position).
class TestTerritoryVehicles < Minitest::Test
  include TerritorySupport

  PACKS = %w[example worldkit rpg resources equipment combat vehicles economy territory].freeze

  HAVEN = <<~RUBY
    combat_policy random: 0, crit: { enabled: false }
    territory_type :haven, name: "Haven", level: 1, claimable: false,
                           policies: { combat: :none, pvp: :none, hunting: :none, abilities: :none }
    territory :runway_haven, type: :haven, name: "The Runway Haven", rooms: %w[motorpool:runway], protected: true
  RUBY

  def vboot
    pack("tveh", HAVEN)
    tboot(PACKS + %w[tveh])
    @v = @engine.vehicles
    skip "vehicles aren't enabled" unless @v.enabled?
    skip "combat isn't enabled" unless @engine.combat.enabled?
  end

  def mp(key) = room("motorpool:#{key}")

  def ship_on_runway(owner)
    ship = @world.spawn("motorpool:corvette", into: mp("runway"))
    @v.prepare(ship) if @v.controllable?(ship)
    @v.set_owner(ship, owner)
    ship
  end

  def link = @ts.instance_variable_get(:@combat_link)

  def haven?(why) = why.to_s.match?(/Runway Haven does not allow/)

  def test_a_pilot_on_the_bridge_is_bound_by_the_land_outside
    vboot
    a = player("Aria", "motorpool:runway")
    ship = ship_on_runway(a)
    @v.board(a, ship, want: "control")
    assert_equal @v.interior_room(ship, "bridge"), a.room, "the pilot sits inside, on the bridge"
    assert_kind_of Hash, a.aboard, "aboard is the seat's data, not the vehicle"
    dummy = @world.spawn("arena:dummy", into: mp("garage"))
    assert haven?(link.attack_restriction(a, dummy, ship, dummy)), "the ship fires from the haven"
    assert haven?(link.attack_restriction(a, dummy, a, dummy)), "the pilot, seated, is where the ship is"
    ship.move_to(mp("sky"))
    assert_nil link.attack_restriction(a, dummy, ship, dummy), "out of the haven"
    assert_nil link.attack_restriction(a, dummy, a, dummy)
  end

  def test_passengers_inside_an_interior_and_targets_inside_one
    vboot
    a = player("Aria", "motorpool:runway")
    ship = ship_on_runway(a)
    corridor = @v.interior_room(ship, "corridor")
    passenger = player("Cato", "motorpool:runway")
    @world.move_actor(passenger, corridor, silent: true)
    refute @v.aboard?(passenger), "walking about inside, not seated"
    assert_equal ship, @v.vehicle_of_room(passenger.room)
    dummy = @world.spawn("arena:dummy", into: mp("garage"))
    assert haven?(link.attack_restriction(passenger, dummy, passenger, dummy)), "shooting out of a ship in the haven"
    b = player("Bram", "motorpool:garage")
    assert haven?(link.attack_restriction(b, passenger, b, passenger)), "shooting at someone inside a ship in the haven"
    assert_equal [corridor, mp("runway")], @ts.exterior_rooms(passenger)
    ship.move_to(mp("garage"))
    assert_nil link.attack_restriction(b, dummy, b, dummy)
    assert_equal [corridor, mp("garage")], @ts.exterior_rooms(passenger), "the interior goes with the ship"
  end

  def test_abilities_from_inside_a_vehicle
    vboot
    a = player("Aria", "motorpool:runway")
    ship = ship_on_runway(a)
    @v.board(a, ship, want: "control")
    spell = { "kind" => "utility", "category" => "spell" }
    target = @world.spawn("arena:dummy", into: mp("garage"))
    act_ = Struct.new(:targets, :controller).new([target], a)
    assert haven?(link.action_restriction(a, spell, act_)), "an ability used on the bridge, in the haven"
    assert haven?(link.action_restriction(ship, spell, act_)), "used by the ship itself"
  end

  def test_the_combat_system_refuses_a_gunner_in_the_haven
    vboot
    a = player("Aria", "motorpool:runway")
    g = player("Gale", "motorpool:runway")
    ship = ship_on_runway(a)
    @v.share(ship, a, g, "all")
    @v.board(a, ship, want: "control")
    @v.board(g, ship, position: "gunner")
    @v.power_on(ship, by: a)
    dummy = @world.spawn("arena:dummy", into: mp("runway"))
    e = assert_raises(YamiMUD::ValidationError) { @v.gun(g, dummy) }
    assert haven?(e.message), e.message
    assert haven?(@engine.combat.restriction(g, dummy, combatant: ship, impact: true)), "and on impact"
  end

  def test_vehicle_lookups_never_use_stored_aboard_data
    vboot
    a = player("Aria", "motorpool:runway")
    ship = ship_on_runway(a)
    @v.board(a, ship, want: "control")
    a.define_singleton_method(:aboard) { raise "aboard read" } # (the territory system must not need it)
    assert_equal [@v.interior_room(ship, "bridge"), mp("runway")], @ts.exterior_rooms(a)
  end
end
