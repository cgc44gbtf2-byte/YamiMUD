# frozen_string_literal: true

require "test_helper"
require_relative "../appearance_support"

# 0.22.2: vehicles, sensors and combat follow perception as people do.
# Vehicles in the dark or hidden are neither listed nor targeted; a shape
# shows no detail (not a vehicle's name, not a fighter's wounds); sensors
# find contacts without learning who people are.
class TestAppearanceVisibilityVehicles < Minitest::Test
  include AppearanceSupport

  def room = @world.room("wardrobe:dressing")
  def vboot = aboot(APACKS[0..-2] + %w[vehicles economy appearance], policy: "recognition: :introductions")
  def cy = @cy ||= person("Cy", attrs: { "presentation" => "woman", "hair_color" => "red", "height" => 210 })
  def bram = @bram ||= person("Bram", attrs: { "presentation" => "man" })
  def vs = @engine.vehicles

  def dim(&blk)
    @a.instance_variable_set(:@light_memo, {})
    @engine.environment.stub(:light, 30, &blk)
  ensure
    @a.instance_variable_set(:@light_memo, {})
  end

  def find_as(viewer, spec, list = room.contents) = Targeting.as(viewer) { Targeting.find(list, spec) }
  def all_as(viewer, list = room.contents) = Targeting.as(viewer) { Targeting.find_all(list, "all") }

  def fight(a, b)
    %w[wardrobe:dressing wardrobe:barbershop].each { |r| @world.room(r).set_flag("pvp") }
    @c.engage(a, b)
  end

  def crewed_tank
    tank = @world.spawn("motorpool:tank", into: room)
    vs.board(bram, tank)
    vs.power_on(tank, by: bram)
    tank
  end

  # -- vehicles ------------------------------------------------------------------------------------

  def test_vehicles_in_the_dark_are_neither_listed_nor_targeted
    vboot
    jeep = @world.spawn("motorpool:jeep", into: room)
    bram
    room.set_flag("dark")
    @a.instance_variable_set(:@light_memo, {})
    assert_equal :none, @a.perception(bram, jeep)
    refute_includes act(bram, "look"), "jeep"
    assert_nil find_as(bram, "jeep"), "no targeting what can't be seen"
    refute_includes all_as(bram), jeep, "'all' is what you can see"
  end

  def test_hidden_vehicles_are_neither_listed_nor_targeted
    vboot
    jeep = @world.spawn("motorpool:jeep", into: room)
    jeep.set_flag("hidden")
    refute_match(/jeep/i, act(bram, "look"), "a hidden vehicle isn't listed")
    assert_nil find_as(bram, "jeep")
    refute_includes all_as(bram), jeep
    bram.set_flag("see_hidden")
    assert_match(/olive jeep/, act(bram, "look"))
    assert_equal jeep, find_as(bram, "jeep")
  end

  def test_a_vehicle_in_dim_light_is_a_shape
    vboot
    jeep = @world.spawn("motorpool:jeep", into: room)
    bram
    dim do
      out = act(bram, "look")
      refute_match(/olive|jeep/, out, "its make and colour don't show")
      assert_match(/A vehicle is here\./, out)
      assert_nil find_as(bram, "jeep"), "not targeted by what doesn't show"
      assert_nil find_as(bram, "olive")
      assert_equal jeep, find_as(bram, "vehicle")
    end
    assert_equal jeep, find_as(bram, "jeep"), "in the light, by name"
  end

  def test_aboard_you_see_your_own_vehicle
    vboot
    jeep = @world.spawn("motorpool:jeep", into: room)
    vs.board(bram, jeep)
    room.set_flag("dark")
    @a.instance_variable_set(:@light_memo, {})
    assert_equal :full, @a.perception(bram, jeep)
  end

  # -- sensors -------------------------------------------------------------------------------------

  def test_sensors_find_people_without_learning_who_they_are
    vboot
    cy
    crewed_tank
    out = act(bram, "sensors")
    refute_includes out, "Cy", "a stranger's name doesn't show on the screen"
    assert_match(/a very tall, red-haired woman/, out)
    assert_match(/don't show cy/i, act(bram, "lockon cy"), "no locking on by a name he never learned")
    act(bram, "lockon red-haired")
    assert_equal cy.id, vs.vd(room.vehicles.first)["lk"]["t"], "by what shows"
  end

  def test_sensors_still_find_and_lock_in_the_dark
    vboot
    cy
    tank = crewed_tank
    jeep = @world.spawn("motorpool:jeep", into: room)
    room.set_flag("dark")
    @a.instance_variable_set(:@light_memo, {})
    out = act(bram, "sensors")
    assert_match(/olive jeep/, out, "sensors are a sense: vehicles show by type")
    refute_includes out, "Cy"
    refute_match(/red-haired/, out, "a thermal contact isn't a face")
    assert_match(/a life sign/, out)
    act(bram, "lockon jeep")
    assert_equal jeep.id, vs.vd(tank)["lk"]["t"]
    locked = (1..4).filter_map do |n| # (Varek the mercenary is a life sign here too)
      act(bram, "lockon #{n}.life")
      vs.vd(tank)["lk"]["t"]
    end.uniq
    assert_includes locked, cy.id, "a life sign can be locked on to as one, by number"
    refute_includes locked, jeep.id
    assert_match(/don't show cy/i, act(bram, "lockon cy"))
  end

  def test_vehicle_gmcp_and_crew_list_name_people_as_seen
    vboot
    tank = crewed_tank
    vs.board(cy, tank)
    vs.vd(tank)["lk"] = { "t" => cy.id, "ready" => 0, "s" => "visual" }
    lock = @a.resolve_data(vs.payload(tank, bram), bram)["lock"]
    refute_equal "Cy", lock
    assert_match(/red-haired woman/, lock)
    refute_includes act(bram, "vehicle"), "Cy", "the crew list doesn't teach her name"
    @a.introduce(cy, [bram])
    assert_includes act(bram, "vehicle"), "Cy"
  end

  # -- combat --------------------------------------------------------------------------------------

  def test_a_combat_target_seen_only_as_a_shape_shows_no_condition
    vboot
    cy
    fight(bram, cy)
    full = @a.resolve_data(@c.combat_payload(bram), bram)["target"]
    assert full["condition"], "seen clearly: how they look"
    dim do
      t = @a.resolve_data(@c.combat_payload(bram), bram)["target"]
      assert_equal "a very tall figure", t["name"]
      refute t.key?("condition"), "a shape shows no wounds"
      assert t.key?("distance") || t.key?("rooms"), "but where it is"
      out = act(bram, "combat")
      refute_match(/#{Regexp.escape(full['condition'])}/, out.lines.grep(/figure/).join)
      cons = act(bram, "consider figure")
      refute_match(/looks #{Regexp.escape(full['condition'])}/, cons)
      assert_match(/too indistinct/, cons)
    end
    cy.set_flag("invisible")
    t = @a.resolve_data(@c.combat_payload(bram), bram)["target"]
    assert_equal({ "name" => "someone" }, t)
    refute_match(/someone: \w/, act(bram, "combat"), "no condition for someone unseen")
  end

  def test_a_target_a_room_away_is_judged_at_that_distance
    vboot
    cy
    fight(bram, cy)
    @world.move_actor(cy, @world.room("wardrobe:barbershop"))
    t = @a.resolve_data(@c.combat_payload(bram), bram)["target"]
    refute t.key?("condition"), "a room away: a shape at best"
    refute_includes t["name"], "red", "no detail at range"
  end

  def test_combat_history_names_people_as_seen
    vboot
    cy
    @c.instance_variable_get(:@recent) << { "combatant" => cy.id, "target" => bram.id, "action" => "punch", "contact" => "hit", "final" => 2.0 }
    out = act(bram, "combat history")
    refute_includes out, "Cy"
    assert_match(/a very tall, red-haired woman -> you: punch hit/i, out)
  end
end
