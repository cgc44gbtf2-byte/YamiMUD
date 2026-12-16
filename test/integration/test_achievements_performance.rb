# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../achievements_support"

# Achievements at scale (1.0.0): thousands of characters on record, a
# record that moves on every blow, leaderboards read from their cache,
# and everything back after a restart. (bin/bench-achievements measures
# larger worlds.)
class TestAchievementsPerformance < Minitest::Test
  include AchievementsSupport

  def ms = (t = Process.clock_gettime(Process::CLOCK_MONOTONIC)).then { yield; ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) * 1000) }

  def test_thousands_on_record_stay_cheap_to_move_read_and_restart
    aboot
    online = Array.new(20) { |i| player("On#{('a'.ord + i).chr}") }
    # 3,000 characters who are away, each with records
    3000.times do |i|
      d = @as.subject!("c:away#{i}", name: "Away#{i}")
      d["account"] = "acct#{i % 1500}"
      @as.record!("away#{i}", "foes_defeated", 1 + (i * 7) % 997, trusted: true)
      @as.record!("away#{i}", "places_found", 10 + i % 300, trusted: true)
    end
    assert_operator @as.subjects.size, :>=, 4500
    # a record that moves on every blow: 20,000 changes
    o = Struct.new(:attacker, :controller)
    dummy = foe
    t = ms { 20_000.times { |i| @engine.events.publish(:combat_damage_applied, outcome: o.new(online[i % 20], nil), target: dummy, amount: 7, occupants: [], act: nil, hit: 0) } }
    assert_operator t, :<, 4000, "20,000 damage events (#{t.round} ms)"
    assert_equal 7000, rec(online.first, :damage_dealt)
    t = ms { 5000.times { |i| @as.record!(online[i % 20], "foes_defeated", 1, trusted: true) } }
    assert_operator t, :<, 2500, "5,000 victories, their boards and achievements (#{t.round} ms)"
    # requests read the cache: 2,000 pages, one rebuild
    @t += 31
    b = @as.defs.leaderboard("victors")
    @as.ranking(b)
    n = @as.stats_h["board_rebuilds"]
    t = ms { 2000.times { |i| @as.board_page(b, page: 1 + i % 10, viewer: online[i % 20]) } }
    assert_operator t, :<, 1500, "2,000 leaderboard pages (#{t.round} ms)"
    assert_equal n, @as.stats_h["board_rebuilds"]
    assert_equal 100, @as.ranking(b)[:list].size, "a board shows its best hundred of three thousand"
    t = ms { 200.times { |i| act(online[i % 20], "leaderboards") } }
    assert_operator t, :<, 4000, "200 times every board (#{t.round} ms)"
    # the tick looks at a few characters, never at everyone
    times = Array.new(20) { @t += 30; ms { @as.tick! } }
    assert_operator times.sort[10], :<, 100, "a tick with 4,500 subjects on record (median #{times.sort[10].round(1)} ms)"
    # and all of it is there after a restart
    top = names("victors").first(5)
    t = ms { arestart }
    assert_operator t, :<, 20_000, "a restart (#{t.round} ms)"
    assert_operator @as.subjects.size, :>=, 4500
    @t += 31
    assert_equal top, names("victors").first(5)
    assert_equal 250, @as.record_value("c:#{online.first.id}", "foes_defeated")
  end

  def test_a_dormant_system_costs_nothing
    cboot
    as = @engine.achievements
    refute as.active?
    a = player("Alice")
    @engine.events.publish(:combat_character_defeated, entity: foe, by: a, controller: a, outcome: "death", defeat: "d1")
    walk!(a, "sanctum:hall")
    assert_empty as.subjects, "nothing is heard, nothing is kept"
    assert_equal 0, @engine.events.instance_variable_get(:@subs).values.flatten.count { |s| s.owner == :achievements }
  end
end
