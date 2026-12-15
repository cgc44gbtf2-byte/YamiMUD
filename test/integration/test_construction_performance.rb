# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../construction_support"

# Construction at scale (1.0.0): hundreds of structures and projects stay
# cheap to tick, look up and walk into, and everything about them survives
# a restart. (bin/bench-construction measures larger worlds.)
class TestConstructionPerformance < Minitest::Test
  include ConstructionSupport

  LAND = <<~RUBY
    construction_policy max_structures_per_owner: 100_000, max_projects_per_character: 1000, max_rooms_per_area: 0, max_rooms_total: 0
    configure_construction_blueprint :water_wheel, ownership: {}
    construction_zone :open_land, name: "Open Land", areas: %w[reach], wilderness: true, order: 99
  RUBY

  def ms = (t = Process.clock_gettime(Process::CLOCK_MONOTONIC)).then { yield; ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) * 1000) }

  def settle!(n, owners)
    area = @world.areas["reach"]
    kinds = %w[shelter workshop water_wheel kitchen_garden storehouse]
    n.times do |i|
      r = @world.create_room(area, "plot_#{i}", "Plot #{i}")
      r.coords = [100 + (i * 2), 100, 0]
      c = owners[(i / kinds.size) % owners.size] # (each owner has one of each kind, again and again)
      @world.move_actor(c, r, silent: true)
      b = bp(kinds[i % kinds.size])
      @cs.admin_complete!("test", @cs.plan!(c, b, r, dir: b["kind"] == "building" ? "north" : nil))
      next unless i % 10 == 0

      p = @cs.plan!(c, bp("cottage"), r, dir: "east")
      @cs.start!(c, p)
    end
  end

  def test_hundreds_of_structures_tick_look_up_and_restart_quickly
    cboot
    pack("land", LAND)
    crestart(CPACKS + ["land"])
    owners = Array.new(20) { |i| player("Owner#{('a'.ord + i).chr}", "reach:landing") }
    settle!(400, owners)
    assert_equal [400, 240, 40], [@cs.structures.size, @cs.made_rooms_total, @cs.live_projects.size]
    assert_empty @cs.validate.select { |v| v["level"] == "error" }
    # ticks: functions, utilities, upkeep, wear, projects
    times = Array.new(30) { @t += 10; ms { @cs.tick! } }
    assert_operator times.sort[times.size / 2], :<, 150, "a tick over 400 structures and 40 projects (median #{times.sort[times.size / 2].round(1)} ms)"
    # workshops with their owner's wheel in the same area have power; the tick found them all
    shops = @cs.structures.select { |s| s["blueprint"] == "workshop" }
    assert_equal 80, shops.size
    assert(shops.all? { |s| Array(s["unpowered"]).empty? && s["functions_on"] })
    # lookups are indexed
    ids = @world.rooms.map(&:id)
    t = ms { 50_000.times { |i| @cs.structure_at(ids[i % ids.size]) } }
    assert_operator t, :<, 500, "50,000 room lookups (#{t.round(1)} ms)"
    # walking into structures: checked each time
    inside = @cs.structures.select { |s| s["work"] == "building" }
    c = owners.first
    t = ms do
      inside.each do |s|
        site = room(s["site"])
        @world.move_actor(c, site, silent: true)
        ev = @engine.events.publish(:before_move, actor: c, from: site, to: room(s["rooms"].first), exit: site.exits[s["dir"]])
        @world.move_actor(c, room(s["rooms"].first), silent: true) unless ev.cancelled?
      end
    end
    assert_operator t / inside.size, :<, 5, "a move into a structure (#{(t / inside.size).round(2)} ms)"
    assert_equal 12, inside.count { |s| s["owner"] == "c:#{c.id}" }
    refute_equal inside.last["rooms"].first, c.room.id, "someone else's is still private"
    # all of it comes back
    before = [@cs.structures.map { |s| [s["id"], s["rooms"], s["durability"]] }.sort, @cs.live_projects.map { |p| p["id"] }.sort]
    t = ms { crestart(CPACKS + ["land"]) }
    assert_equal before, [@cs.structures.map { |s| [s["id"], s["rooms"], s["durability"]] }.sort, @cs.live_projects.map { |p| p["id"] }.sort]
    assert_equal 240, @cs.made_rooms_total
    assert_operator t, :<, 20_000, "a restart (#{t.round} ms)"
    assert_empty @cs.validate.select { |v| v["level"] == "error" }
  end

  def test_planning_stays_cheap_as_the_world_fills
    cboot
    pack("land", LAND)
    crestart(CPACKS + ["land"])
    owners = Array.new(5) { |i| player("Owner#{('a'.ord + i).chr}", "reach:landing") }
    settle!(300, owners)
    c = owners.first
    r = @world.create_room(@world.areas["reach"], "last_plot", "The Last Plot")
    r.coords = [50, 50, 0]
    @world.move_actor(c, r, silent: true)
    t = ms { 20.times { |i| @cs.cancel!(c, @cs.plan!(c, bp("shelter"), r, dir: "north")) && i } }
    assert_operator t / 20, :<, 60, "planning and cancelling with 300 structures standing (#{(t / 20).round(2)} ms)"
    t = ms { 200.times { @cs.plan_refusal(c, bp("cottage")) } }
    assert_operator t / 200, :<, 20, "asking whether a blueprint could be planned (#{(t / 200).round(2)} ms)"
  end
end
