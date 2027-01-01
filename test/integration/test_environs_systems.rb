# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../environs_support"

# (1.1.5) What the other systems make of environments: companions, extraction,
# building, routes, services, equipment, and areas that are older than the
# environments.
class TestEnvironsSystems < Minitest::Test
  include EnvironsSupport

  def boot_all(**o)
    environs_boot("aquatic", "aviation", "space", **o)
    fair_weather!
  end

  # What docs/ENVIRONMENTS.md shows builders works as it stands there.
  def test_the_examples_of_the_document_load
    text = File.read(File.join(YamiMUD::ROOT, "docs/ENVIRONMENTS.md"), encoding: "UTF-8")
    ruby = text.scan(/^```ruby\n(.*?)^```/m).flatten.find { |x| x.include?("environment_type") }
    pack("example_coast", "depends_on \"worldkit\", \"environments\"\n#{ruby}")
    environs_boot(more: %w[example_coast])
    assert_empty @env.problems
    assert_equal "Sand swimming", @env.defs.capability("sand_swim").name
    assert_equal 30, @env.policy("oxygen_min")
    item = JSON.parse(text[/^```json\n(\{ "id": "coast:wetsuit".*?)^```/m, 1])
    assert YamiMUD::Environs::Schema.check_props!(item.dig("data", "gear", "props", "environment"), "item")
    assert JSON.parse(text[/^```json\n(\{ "type".*?)^```/m, 1])
  end

  # -- companions ---------------------------------------------------------------------------------------------

  def test_companions_have_limits_of_their_own
    boot_all
    a = walker("Aria", "saltmere:heron_beach")
    otter = @engine.companions.grant!(a, "river_otter", source: "test")
    wolf = @engine.companions.grant!(a, "wolf_pup", source: "test")
    @world.move_actor(otter, a.room, silent: true)
    @world.move_actor(wolf, a.room, silent: true)
    assert @env.subject?(wolf)
    refute @env.unsafe_for(otter, rm("saltmere:lagoon"))
    skill(a, "diving", 200)
    type(a, "east", wait: 8)
    type(a, "dive", wait: 12)
    pump(6, step: 0.5)
    assert_equal "saltmere:reef", a.room.id
    assert_equal "saltmere:reef", otter.room.id
    refute_equal "saltmere:reef", wolf.room.id, "it would drown there"
    assert_equal 100.0, health(wolf) / @rpg.resource_max(wolf, "health") * 100
    # their owner's suit is not theirs
    b = walker("Bram", "starport:outpost_lock")
    pup = @engine.companions.grant!(b, "wolf_pup", source: "test")
    drone = @engine.companions.grant!(b, "survey_drone", source: "test")
    [pup, drone].each { |c| @world.move_actor(c, b.room, silent: true) }
    @engine.gear.equip(b, @world.spawn("starport:space_suit", into: b))
    type(b, "open south")
    type(b, "south", wait: 5)
    pump(5, step: 0.5)
    assert_equal ["starport:moon_pad", "starport:outpost_lock", "starport:moon_pad"], [b, pup, drone].map { |x| x.room.id }
  end

  # -- extraction ---------------------------------------------------------------------------------------------------

  def test_pearls_are_taken_under_water_only
    boot_all
    a = walker("Aria", "saltmere:heron_beach")
    assert_match(/nothing here/i, type(a, "pearldive", wait: 1))
    skill(a, "diving", 400)
    @engine.gear.equip(a, @world.spawn("saltmere:tank", into: a))
    @world.move_actor(a, rm("saltmere:reef_wall"), silent: true)
    out = type(a, "pearldive pearls", wait: 1)
    pump(120, step: 1)
    assert(a.items.any? { |i| i.proto_id == "saltmere:pearl" }, "#{out}\n#{said(a)[-500..]}")
  end

  def test_a_wreck_in_space_gives_parts
    boot_all
    a = walker("Aria", "starport:derelict_lock")
    @engine.gear.equip(a, @world.spawn("starport:space_suit", into: a))
    @world.move_actor(a, rm("starport:derelict_engine"), silent: true)
    out = type(a, "spacesalvage", wait: 1)
    pump(120, step: 1)
    assert(a.items.any? { |i| i.proto_id == "starport:ship_parts" }, "#{out}\n#{said(a)[-500..]}")
  end

  # -- building ---------------------------------------------------------------------------------------------------------

  def test_a_moon_habitat_has_air_and_can_only_stand_on_a_moon
    boot_all
    a = walker("Aria", "starport:moon_pad")
    @engine.gear.equip(a, @world.spawn("starport:space_suit", into: a))
    bp = @engine.construction.defs.blueprint("moon_habitat")
    ok, why = YamiMUD::Gear::Conditions.check(@engine, a, bp.dig("site", "requires"), room: rm("starport:moon_pad"))
    assert ok, why.inspect
    ok, why = YamiMUD::Gear::Conditions.check(@engine, a, bp.dig("site", "requires"), room: rm("saltmere:heron_beach"))
    refute ok
    assert_match(/gravity|pressure/, why.to_s)
    12.times { @world.spawn("starport:hull_plate", into: a) }
    cs = @engine.construction
    cs.clock = -> { 1_800_000_000.0 + @t }
    p = cs.plan!(a, bp, a.room, dir: "west")
    cs.start!(a, p) if p["status"] == "planned"
    40.times do
      break unless p["status"] == "active"

      stage = cs.current_stage(p)
      cs.contribute!(a, p) unless cs.stage_supplied?(stage)
      cs.work!(a, p) unless cs.stage_worked?(stage)
      pump(20, step: 1)
    end
    home = cs.structure(p["result"]) or flunk("not built: #{p.inspect[0, 600]}")
    lock = @world.room(home["rooms"].first)
    assert_equal "small_moon", @world.room_space(lock)
    assert_equal [100, 1, "ground"], [@env.at(lock)["oxygen"], @env.at(lock)["pressure"], @env.at(lock).medium]
    e = assert_raises(YamiMUD::ValidationError) { cs.plan!(walker("Bram", "saltmere:boatyard"), bp, rm("saltmere:boatyard"), dir: "east") }
    assert_match(/can't be built here: .*(gravity|pressure)/i, e.message)
  end

  # -- routes ---------------------------------------------------------------------------------------------------------------

  def test_a_place_on_the_map_is_not_a_place_one_can_reach
    boot_all
    a = walker("Aria", "saltmere:quay")
    know(a, "saltmere:*")
    assert_equal "saltmere:bay", route(a, "saltmere:bay").rooms.last.id, "by swimming"
    e = no_route(a, "saltmere:trench")
    assert_match(/environment|cannot|survive|live/i, e)
    skill(a, "diving", 1000)
    assert_nil @env.route_problem(a, rm("saltmere:wreck_hold"))
    s = no_route(a, "starport:high_orbit")
    refute_nil s
  end

  def test_services_take_people_where_they_cannot_go_themselves
    boot_all
    a = walker("Aria", "starport:concourse")
    @eco.issue(to: a, cur: "crowns", amount: 100, source: "test")
    know(a, "starport:*")
    assert_equal %w[shuttle east], route(a, "starport:station_lounge", pay: true).directions
  end

  # -- areas from before --------------------------------------------------------------------------------------------------------

  def test_an_older_world_keeps_its_areas_as_they_were
    boot
    make("vale:cellar", [0, 0, 0])
    make("vale:flooded", [1, 0, 0], attrs: { "map_layer" => "underwater", "water_depth" => 30, "oxygen" => 0 })
    join("vale:cellar", "east", "vale:flooded")
    area("vale").flags.to_a
    @world.areas["vale"].save! if @world.areas["vale"].respond_to?(:save!)
    @engine.save_world! if @engine.respond_to?(:save_world!)
    @engine.shutdown!
    environs_boot("aquatic")
    assert @env.active?
    assert_includes @env.ordinary_areas.keys, "vale"
    refute_includes @env.ordinary_areas.keys, "saltmere"
    a = walker("Aria", "vale:cellar")
    type(a, "east", wait: 4)
    assert_equal "vale:flooded", a.room.id
    pump(120, step: 1)
    assert_equal 100.0, health(a), "as it was before"
    refute_match(/breath/, said(a))
    # staff decide when that changes
    @env.set_environments(@world.areas["vale"], true)
    pump(60, step: 1)
    assert_operator health(a), :<, 100
    @engine.shutdown!
    environs_boot("aquatic")
    refute_includes @env.ordinary_areas.keys, "vale", "and it is remembered"
    refute_empty @env.ordinary_areas
  end

  def test_only_staff_see_and_change_that_list
    boot
    @engine.shutdown!
    environs_boot("aquatic")
    a = walker("Aria", "saltmere:quay")
    assert_match(/Aboard|On the|Open land|Indoors/, type(a, "environment areas"), "a player just looks around")
    a.session.define_singleton_method(:account) { Struct.new(:role, :name).new("admin", "aria") }
    assert_match(/older than the environments.*motorpool/m, type(a, "environment areas"))
    assert_match(/apply in motorpool/, type(a, "environment areas on motorpool"))
    refute @env.ordinary_areas.key?("motorpool")
    assert_match(/no area nowhere/, type(a, "environment areas on nowhere"))
  end
end
