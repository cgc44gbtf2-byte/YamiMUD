# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../combat_support"

# Properties that must hold for any fight (random builds, seeds and
# equipment), faults injected into combat (hooks that raise, entities that
# vanish mid-action, a disk that fails while a fight goes on), a stress run
# of many simultaneous engagements, and the deterministic simulator.
class TestCombatProperties < Minitest::Test
  include CombatSupport

  STATS = %i[strength speed durability reflexes perception].freeze

  def random_fighter(rng, room_id = "arena:yard")
    n = npc("arena:sparrer", room_id: room_id)
    STATS.each { |s| set_stat(n, s, rng.rand(1..80)) }
    case rng.rand(4)
    when 0 then wield(n, "armory:steel_sword")
    when 1 then wield(n, "armory:iron_dagger")
    when 2 then @g.equip(n, @world.spawn("arena:buckler", into: n), force: true)
    end
    n
  end

  def entries = @c.engagements.flat_map(&:log)

  # -- properties ------------------------------------------------------------------

  def test_invariants_hold_for_random_fights
    boot
    rng = Random.new(20_260_101)
    logs = []
    @engine.events.subscribe(:combat_ended) { |e| logs.concat(e[:engagement].log) }
    12.times do
      a = random_fighter(rng)
      b = random_fighter(rng)
      @c.engage(a, b)
      run_for(rng.rand(5.0..25.0))
      [a, b].each do |f|
        next unless f.world

        v = hp(f)
        assert v.finite? && v >= 0 && v <= @rpg.resource_max(f, :health), "health stays within 0..max (#{v})"
        assert sta(f) >= 0, "stamina never negative"
        Array(f.combat_data["inj"]).each { |i| assert @c.defs.injury(i["type"]), "only defined injuries" }
      end
      logs.concat(entries)
      @c.engagements.each { |e| @c.end_engagement(e, :test) }
    end
    refute_empty logs
    logs.each do |e|
      assert(e["chances"].values.grep(Numeric).all? { |x| x.finite? && x.between?(0, 1) }, "chances are probabilities")
      next unless e["final"]

      assert_operator e["final"].to_f, :>=, 0
      assert_operator e["final"].to_f, :<=, e["raw"].to_f.ceil + 1, "mitigation never adds damage"
      assert_operator e["final"].to_f, :<=, @c.policy("max_damage").to_f
      assert_equal e["controller"], e["combatant"], "personal combat: controller and combatant are one"
    end
    defended = logs.count { |e| %w[dodged blocked parried].include?(e["contact"]) }
    landed = logs.count { |e| e["final"].to_f.positive? }
    assert defended.positive? && landed.positive?, "neither side always wins an exchange"
  end

  def test_ammunition_is_conserved
    boot
    rng = Random.new(7)
    6.times do |i|
      archer = npc("arena:archer", room_id: "arena:lane1")
      STATS.each { |s| set_stat(archer, s, rng.rand(10..60)) }
      target = npc("arena:dummy", room_id: "arena:lane#{2 + (i % 2)}")
      q = @world.spawn("arena:arrow", into: archer)
      @g.change_item(q) { |g| g["n"] = 12 }
      start = archer.items.select { |x| x.proto_id == "arena:arrow" }.sum { |x| Gear::ItemData.qty(x) }
      @c.engage(archer, target)
      run_for(30)
      @c.engagements.each { |e| @c.end_engagement(e, :test) }
      run_for(5)
      left = archer.items.select { |x| x.proto_id == "arena:arrow" }.sum { |x| Gear::ItemData.qty(x) }
      lying = @world.rooms.flat_map(&:contents).select { |x| x.is_a?(Item) && x.proto_id == "arena:arrow" }
                    .sum { |x| Gear::ItemData.qty(x) }
      shot = @c.summary["stats"][:projectiles].to_i
      assert_operator left + lying, :<=, start, "no arrow is ever created by shooting (#{left}+#{lying} > #{start})"
      assert_operator start - left, :<=, shot, "and none vanishes without being shot"
      lying.positive? && @world.rooms.each { |r| r.contents.select { |x| x.is_a?(Item) && x.proto_id == "arena:arrow" }.each { |x| @world.destroy(x) } }
      @world.destroy(archer)
      @world.destroy(target)
    end
  end

  def test_the_simulator_is_deterministic_and_isolated
    r1 = Combat::Simulation::Runner.new(nil)
    r2 = Combat::Simulation::Runner.new(nil)
    a = r1.run("equal_duel", battles: 25, seed: 99)
    b = r2.run("equal_duel", battles: 25, seed: 99)
    assert_equal a.except("seconds", "definitions"), b.except("seconds", "definitions"), "same seed, same report, in two sandboxes"
    c = r1.run("equal_duel", battles: 25, seed: 100)
    refute_equal a["sides"], c["sides"], "another seed, another sample"
    one = r1.replay("equal_duel", seed: 99, index: 3)
    assert one == r1.replay("equal_duel", seed: 99, index: 3), "a replay is exact"
    other = r2.replay("equal_duel", seed: 99, index: 3)
    shape = ->(b) { [b.slice("winner", "duration", "health"), b["entries"].map { |e| e.slice("t", "action", "contact", "final", "part") }] }
    assert shape.(one) == shape.(other), "and the same in another sandbox (entity ids aside)"
    refute_equal r1.engine.config.root, r2.engine.config.root, "each sandbox has its own directory"
  ensure
    r1&.close
    r2&.close
  end

  # -- faults ------------------------------------------------------------------------

  def test_a_hook_that_raises_does_not_stop_the_fight
    pack("broken", <<~RUBY)
      combat_formula(:damage) { |_v, _ctx, _api| raise "boom" }
      on_combat_event(:combat_damage_applied) { |_e, _api| raise "bang" }
    RUBY
    boot(PACKS + %w[broken])
    a = npc
    d = npc("arena:dummy")
    h0 = hp(d)
    @c.engage(a, d)
    run_for(10)
    assert_operator hp(d), :<, h0, "blows still land (the hook's failure is logged and skipped)"
  end

  def test_targets_and_attackers_vanishing_mid_action
    fixed
    a = npc
    d = npc("arena:dummy")
    @c.engage(a, d)
    act = a.fighter.current || @c.act(a, "attack", target: d)
    @world.destroy(d)
    run_for(3)
    assert_includes %w[cancelled done complete completed], act.phase.to_s, "the action ended"
    refute @c.engaged?(a), "a fight with nobody ends"
    # The attacker vanishing while its arrow flies.
    archer = npc("arena:archer", room_id: "arena:lane1")
    t = npc("arena:dummy", room_id: "arena:lane3")
    @c.engage(archer, t)
    run_for(1.5)
    @world.destroy(archer)
    run_for(10)
    assert_empty @c.instance_variable_get(:@projectiles), "nothing left in flight"
    assert_equal 0, @c.summary["engagements"]
  end

  def test_a_failing_disk_does_not_corrupt_combat
    fixed
    c = char("Aria")
    d = npc("arena:dummy")
    Faults.inject(:journal_append) { raise Errno::ENOSPC }
    Faults.inject(:atomic_write) { raise Errno::ENOSPC }
    @c.engage(c, d)
    run_for(5)
    @c.apply_injury(c, @c.defs.injury("cut"), part: "arms")
    refute_nil snap, "the save fails"
    assert @c.engaged?(c), "the fight goes on regardless"
    Faults.clear!
    @c.engagements.each { |e| @c.end_engagement(e, :test) }
    assert_nil snap
    saved = @engine.store.read_json("players/aria.json")
    assert_equal ["cut"], Array(saved.dig("combat", "inj")).map { |i| i["type"] }, "saved once the disk is back"
  ensure
    Faults.clear!
  end

  def snap
    result = :unset
    @engine.snapshot(reason: "test", full: true) { |e| result = e }
    @engine.store.writer&.flush
    @engine.completions.drain
    refute_equal :unset, result, "the save finished"
    result
  end

  # -- stress ------------------------------------------------------------------------

  def test_many_simultaneous_engagements
    boot
    rng = Random.new(3)
    rooms = %w[arena:yard arena:ring arena:armoury arena:lane1 arena:lane2 arena:lane3]
    pairs = Array.new(150) do |i|
      r = rooms[i % rooms.size]
      a = random_fighter(rng, r)
      b = random_fighter(rng, r)
      @c.engage(a, b)
      [a, b]
    end
    assert_equal 150, @c.engagements.size
    t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    run_for(20)
    wall = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
    s = @c.summary
    assert_operator s["stats"][:strikes].to_i, :>, 1000, "they all fight"
    assert_operator wall, :<, 60, "20 s of 150 fights computed in #{wall.round(2)} s"
    pairs.flatten.each { |f| assert(!f.world || hp(f).between?(0, @rpg.resource_max(f, :health))) }
    @c.engagements.each { |e| @c.end_engagement(e, :test) }
    assert_equal 0, @c.summary["fighters"], "nobody left fighting"
  end
end
