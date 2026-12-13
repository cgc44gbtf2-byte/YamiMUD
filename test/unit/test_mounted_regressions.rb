# frozen_string_literal: true

require "test_helper"
require_relative "../vehicle_support"

# Mounted combat regressions (1.0.0):
# - directional and multi-target requests are checked whole, and their
#   arguments come through untouched;
# - queued and held actions keep turn order after a hand-over;
# - refused hand-overs in rider and mount modes keep the combatant that
#   was fighting;
# - a cooldown that starts after a hand-over, while the old combatant is
#   still finishing, holds for the new one.
# The bundled paddock horse, arena dummies, steel sword, firebolt, bite and
# turn-based mode, and a small pack for a shared war cry.
class TestMountedRegressions < Minitest::Test
  include VehicleSupport

  def saddle(name = "Aria")
    a = vchar(name, "paddock")
    { strength: 30, ability_output: 30, energy_control: 30 }.each { |k, v| set_stat(a, k, v) }
    h = vspawn("horse", "paddock", owner: a)
    @v.board(a, h, want: "control")
    [a, h]
  end

  def dummy(room = "paddock") = @world.spawn("arena:dummy", into: mp(room))
  def orders(e) = (f = e.fighter) ? [f.current, *f.queue].compact : []

  def snapshot(a, h)
    { combatant: @c.combatant_of(a), mode: a["mounted_combat"], latch: @v.mounted_latches[a]&.slice(:side),
      a_orders: orders(a).map(&:id), h_orders: orders(h).map(&:id), a_target: a.fighter&.target, h_target: h.fighter&.target,
      a_engaged: @c.engaged?(a), h_engaged: @c.engaged?(h) }
  end

  def horse_fighting(a, h)
    d = dummy
    cmd(a, "attack dummy")
    tick(1)
    assert_equal h, @c.combatant_of(a)
    d
  end

  # -- 1. directional and multi-target requests --------------------------------------------------

  def test_a_directional_spell_is_checked_as_directional
    vboot
    a, h = saddle
    # out of any fight, with no one to aim at: a firebolt loosed east is
    # still a firebolt the rider can cast
    out = cmd(a, "perform firebolt east")
    refute_match(/ERR/, out, "checked with its direction, not as 'Attack whom?'")
    act = orders(a).find { |x| x.defn.id == "firebolt" }
    assert act, "the rider casts it"
    assert_equal "east", act.dir
    assert_empty act.targets
    refute orders(h).any? { |x| x.defn.id == "firebolt" }
    tick(4)
    # mid-fight, with the horse at the dummy: still the direction asked for
    @c.end_engagement(@c.engagement_of(a)) if @c.engaged?(a)
    a.combat_data.delete("cd")
    cmd(a, "mounted auto")
    horse_fighting(a, h)
    cmd(a, "perform firebolt east")
    act = orders(a).find { |x| x.defn.id == "firebolt" }
    assert act
    assert_equal "east", act.dir
    assert_empty act.targets, "not turned on the horse's target"
  end

  def test_every_target_is_checked_and_the_arguments_come_through_untouched
    vboot
    a, h = saddle
    b = vchar("Bram", "paddock")
    d = horse_fighting(a, h)
    d2 = dummy
    # a player among the targets, where PvP isn't allowed: refused whole
    before = snapshot(a, h)
    err = assert_raises(ValidationError) { @c.act(a, "firebolt", targets: [d2, b]) }
    assert_match(/player|PvP|not allowed|can't attack/i, err.message)
    assert_equal before, snapshot(a, h), "nothing switched, nothing cancelled"
    # two good targets and a body part: declared exactly as asked
    targets = [d2, d].freeze
    data = { part: "torso" }
    act = @c.act(a, "firebolt", targets: targets, data: data)
    assert_equal a, act.actor
    assert_equal [d2, d], act.targets, "both targets, in order"
    assert_equal "torso", act.data[:part]
    refute act.data.key?(:preflight), "the check left no mark"
    assert_equal({ part: "torso", by: nil }, data.slice(:part, :by).merge(by: nil), "the caller's hash keeps its part")
    refute data.key?(:preflight)
  end

  # -- 2. turn order after a hand-over ----------------------------------------------------------------

  def test_queued_and_held_actions_wait_for_their_own_turn
    vboot
    a, h = saddle
    d = dummy
    eng = @c.engage(a, d)
    @c.set_mode(eng, "turn_based")
    4.times { break if @c.current_turn(eng).equal?(h); @c.next_turn(eng) }
    assert_equal h, @c.current_turn(eng)
    round = eng.turn[:round]
    started = []
    @engine.events.subscribe(:combat_action_started, owner: :t) do |e|
      started << [e[:act].defn.id, @c.my_turn?(e[:actor]), eng.turn&.[](:round)] if e[:actor].equal?(a)
    end
    refute_match(/ERR/, cmd(a, "perform firebolt dummy"))
    @c.act(a, "kick", target: d)
    ready = @c.fighter(a).ready_at
    assert_operator ready, :>, @t, "held by the switch"
    assert_equal 2, @c.fighter(a).queue.size
    refute @c.my_turn?(a), "the switch used the horse's turn"
    # the hold ending off the rider's turn (what its wake-up does): nothing begins
    @c.fighter(a).ready_at = @t
    @c.next_action(a)
    assert_nil @c.fighter(a).current, "woken off its turn: nothing begins"
    assert_equal 2, @c.fighter(a).queue.size
    80.times do
      break if started.size >= 2

      tick(0.5)
    end
    assert_equal %w[firebolt kick], started.map(&:first), "in the order asked"
    assert(started.all? { |_, mine, _| mine }, "each began on the rider's own turn")
    assert_equal 2, started.map(&:last).uniq.size, "one action per turn: two turns"
    assert(started.all? { |_, _, r| r > round }, "none in the horse's round")
  end

  # -- 3. explicit modes refused ---------------------------------------------------------------------

  def test_rider_mode_mounting_a_grappling_horse_keeps_the_horse_fighting_until_it_can_switch
    vboot
    a, h = saddle
    cmd(a, "mounted rider")
    @v.leave(a)
    d = dummy
    @c.engage(h, d)
    h.fighter.grapple = { role: "holder", other: d }
    @v.board(a, h, want: "control")
    assert_equal h, @c.combatant_of(a), "the switch to the rider was refused: the horse goes on"
    refute @c.engaged?(a)
    assert @c.passive?(a)
    refute @c.passive?(h)
    assert_equal "rider", a["mounted_combat"], "the mode is still the rider's"
    # a bite is fine meanwhile: the horse is the one fighting
    refute_match(/ERR/, cmd(a, "perform bite dummy"))
    # once free, the next order makes the switch the mode asks for
    h.fighter.grapple = nil
    cmd(a, "attack dummy")
    assert_equal a, @c.combatant_of(a)
    assert @c.hostile?(a, d)
  end

  def test_mount_mode_mounting_while_grappling_keeps_the_rider_fighting
    vboot
    a, h = saddle
    cmd(a, "mounted mount")
    @v.leave(a)
    d = dummy
    cmd(a, "attack dummy")
    tick(1)
    a.fighter.grapple = { role: "holder", other: d }
    @v.board(a, h, want: "control")
    assert_equal a, @c.combatant_of(a), "refused: the rider goes on fighting"
    refute @c.engaged?(h)
    assert @c.passive?(h)
    a.fighter.grapple = nil
  end

  def test_explicit_mode_changes_refused_mid_fight_keep_everything
    vboot
    a, h = saddle
    cmd(a, "mounted rider")
    d = dummy
    cmd(a, "attack dummy")
    tick(1)
    a.fighter.grapple = { role: "holder", other: d }
    before = snapshot(a, h)
    assert_match(/ERR Not while you are grappling/, cmd(a, "mounted mount"))
    assert_equal before, snapshot(a, h)
    assert_match(/ERR Only .*horse/, cmd(a, "perform bite dummy"))
    assert_equal before, snapshot(a, h)
    a.fighter.grapple = nil
    @c.end_engagement(@c.engagement_of(a))

    cmd(a, "mounted mount")
    horse_fighting(a, h)
    h.fighter.grapple = { role: "holder", other: d }
    before = snapshot(a, h)
    assert_match(/ERR Not while a chestnut horse is grappling/, cmd(a, "mounted rider"))
    assert_equal before, snapshot(a, h)
    assert_match(/ERR You are leaving the fighting/, cmd(a, "perform firebolt dummy"))
    assert_equal before, snapshot(a, h)
    h.fighter.grapple = nil
  end

  # -- 4. a cooldown that starts after the hand-over ------------------------------------------

  def test_a_cooldown_that_starts_while_the_old_combatant_finishes_holds_for_the_new_one
    pack("warcry", "combat_action :war_cry, name: \"War cry\", category: :special, kind: :utility, mounted: :active, " \
                   "prep: 0.2, recovery: 1.5, cooldown: 30, order: 96\n")
    vboot(%w[warcry])
    a, h = saddle
    cry = @c.action_def("war_cry")
    cmd(a, "mounted rider")
    d = dummy
    cmd(a, "attack dummy")
    tick(1.5)
    tick(0.05) while @c.fighter(a).busy?
    @c.act(a, "war_cry")
    tick(0.05) until (cur = @c.fighter(a).current) && cur.defn.id == "war_cry" && cur.phase != "preparing"
    assert_equal 0.0, @c.cooldown_left(a, cry), "(its cooldown starts when it completes)"
    cmd(a, "mounted mount")
    assert_equal h, @c.combatant_of(a)
    assert_equal 0.0, @c.cooldown_left(h, cry), "nothing to inherit yet"
    tick(2.5)
    assert_operator @c.cooldown_left(a, cry), :>, 25, "the rider's war cry completed"
    assert_operator @c.cooldown_left(h, cry), :>, 25, "and its cooldown holds for the horse too"
    refute h.combat_data.dig("cd", "war_cry"), "the horse's own record is untouched"
    err = assert_raises(ValidationError) { @c.act(a, "war_cry") }
    assert_match(/isn't ready yet/, err.message)
    @c.end_engagement(@c.engagement_of(h))
    assert_equal 0.0, @c.cooldown_left(h, cry), "after the fight, the horse's own slate"
    assert_operator @c.cooldown_left(a, cry), :>, 20, "and the rider's own cooldown stays the rider's"
    assert d
  end
end
