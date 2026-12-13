# frozen_string_literal: true

require "test_helper"
require_relative "../vehicle_support"

# Mounted combat, hardened (1.0.0): a change of who fights never buys a
# controller time, a fresh cooldown, free costs or an extra turn; a
# request that would fail changes nothing; a hand-over happens whole or
# not at all. The bundled content: the paddock horse, the arena's training
# dummies, the combat pack's firebolt, bite and turn-based mode.
class TestMountedHardening < Minitest::Test
  include VehicleSupport

  def saddle(name = "Aria", room = "paddock")
    a = vchar(name, room)
    { strength: 30, ability_output: 30, energy_control: 30 }.each { |k, v| set_stat(a, k, v) }
    h = vspawn("horse", room, owner: a)
    @v.board(a, h, want: "control")
    [a, h]
  end

  def dummy = @world.spawn("arena:dummy", into: mp("paddock"))
  def firebolt = @c.action_def("firebolt")
  def pending(e) = (f = e.fighter) ? f.queue.size + (f.current&.phase == "preparing" ? 1 : 0) : 0

  # The state a refused request must leave untouched.
  def snapshot(a, h)
    { combatant: @c.combatant_of(a), mode: a["mounted_combat"], latch: @v.mounted_latches[a]&.dup,
      h_queue: h.fighter&.queue&.map(&:id), h_current: h.fighter&.current&.id, h_target: h.fighter&.target,
      a_engaged: @c.engaged?(a), h_engaged: @c.engaged?(h), a_target: a.fighter&.target,
      hostile: @c.engagement_of(h)&.hostile&.transform_values(&:keys)&.transform_keys(&:id) }
  end

  # The horse is fighting the dummy, with two bites queued.
  def horse_fighting(a, h)
    d = dummy
    cmd(a, "attack dummy")
    tick(1)
    assert_equal h, @c.combatant_of(a)
    2.times { @c.act(a, "bite", target: d) }
    d
  end

  # -- 1. nothing is bypassed ---------------------------------------------------------------------

  def test_the_new_combatant_waits_out_the_old_ones_recovery
    pack("quickswap", "configure_control_policy :mount, mounted_switch_delay: 0\n") # (only the recovery counts here)
    vboot(%w[quickswap])
    a, h = saddle
    d = horse_fighting(a, h)
    tick(0.05) until h.fighter.current && %w[executing recovering].include?(h.fighter.current.phase)
    ends = h.fighter.current.recover_end
    now = @t
    assert_operator ends, :>, now + 0.1, "(the horse's blow isn't over yet)"
    refute_match(/ERR/, cmd(a, "perform firebolt dummy"))
    ready = @c.fighter(a).ready_at
    assert_operator ready, :>=, ends - 1e-6, "not before the horse's recovery would have ended"
    refute @c.fighter(a).busy?, "the firebolt waits in the queue"
    tick(ready - @t - 0.05)
    assert_empty @c.history(a, 20).select { |e| e["action"] == "firebolt" }
    tick(4)
    cast = @c.history(a, 20).find { |e| e["action"] == "firebolt" }
    assert cast, "then it is cast"
    assert_operator cast["t"], :>=, ready - 1e-6
    assert d
  end

  def test_the_switch_itself_takes_a_moment_set_by_the_mount
    vboot
    a, h = saddle
    horse_fighting(a, h)
    now = @t
    cmd(a, "perform firebolt dummy")
    assert_operator @c.fighter(a).ready_at, :>=, now + Combat::Context::SWITCH_DELAY - 1e-6, "the default"
    @engine.shutdown!
    pack("slowswap", "configure_control_policy :mount, mounted_switch_delay: 2.5\n")
    vboot(%w[slowswap])
    a, h = saddle
    horse_fighting(a, h)
    now = @t
    cmd(a, "perform firebolt dummy")
    assert_operator @c.fighter(a).ready_at, :>=, now + 2.5 - 1e-6
    pack("badswap", "configure_control_policy :mount, mounted_switch_delay: -1\n")
    assert_raises(StandardError) { vboot(%w[badswap]) }
  end

  # A cooldown running on the body the controller fought with holds for the
  # other one too, for the rest of the engagement; each keeps its own
  # record, and switching back never resets one.
  def test_cooldowns_follow_the_controller_across_a_switch_but_stay_each_ones_own
    pack("warcry", "combat_action :war_cry, name: \"War cry\", category: :special, kind: :utility, mounted: :active, " \
                   "prep: 0.2, recovery: 0.2, cooldown: 30, order: 96\n")
    vboot(%w[warcry])
    a, h = saddle
    cmd(a, "mounted rider")
    d = dummy
    cmd(a, "attack dummy")
    tick(1)
    @c.act(a, "war_cry")
    tick(2)
    cry = @c.action_def("war_cry")
    assert_operator @c.cooldown_left(a, cry), :>, 20
    refute h.combat_data.dig("cd", "war_cry"), "the horse's own record is untouched"
    cmd(a, "mounted mount")
    assert_equal h, @c.combatant_of(a)
    err = assert_raises(ValidationError) { @c.act(a, "war_cry") }
    assert_match(/isn't ready yet/, err.message, "switching bodies doesn't dodge the cooldown")
    refute h.combat_data.dig("cd", "war_cry")
    left = @c.cooldown_left(a, cry)
    cmd(a, "mounted rider")
    assert_in_delta left, @c.cooldown_left(a, cry), 0.5, "and switching back doesn't reset the rider's"
    @c.end_engagement(@c.engagement_of(a))
    assert_equal 0.0, @c.cooldown_left(h, cry), "after the fight the horse's slate is its own again"
    assert d
  end

  # -- 2. a request that would fail changes nothing ----------------------------------------

  def test_a_spell_that_would_fail_neither_switches_nor_cancels
    vboot
    a, h = saddle
    horse_fighting(a, h)
    # no energy for it
    @rpg.consume(a, :energy, @rpg.resource_value(a, :energy))
    before = snapshot(a, h)
    assert_match(/ERR You don't have enough energy/, cmd(a, "perform firebolt dummy"))
    assert_equal before, snapshot(a, h)
    @rpg.restore(a, :energy, 1_000)
    # still cooling down
    a.combat_data["cd"] = { "firebolt" => @rpg.now + 30 }
    before = snapshot(a, h)
    assert_match(/ERR Firebolt isn't ready yet/, cmd(a, "perform firebolt dummy"))
    assert_equal before, snapshot(a, h)
    # nobody to throw it at
    @c.end_engagement(@c.engagement_of(h))
    a.combat_data.delete("cd")
    before = snapshot(a, h)
    refute_match(/\A\z/, cmd(a, "perform firebolt"))
    assert_equal before, snapshot(a, h)
  end

  # -- 3. all or nothing -----------------------------------------------------------------------------

  def test_a_refused_hand_over_leaves_everything_as_it_was
    vboot
    a, h = saddle
    d = horse_fighting(a, h)
    # grappling (the horse holds the dummy)
    h.fighter.grapple = { role: "holder", other: d }
    before = snapshot(a, h)
    assert_match(/ERR Not while a chestnut horse is grappling/, cmd(a, "perform firebolt dummy"))
    assert_equal before, snapshot(a, h)
    assert_match(/ERR Not while/, cmd(a, "mounted rider"))
    assert_equal before, snapshot(a, h), "the mode is kept too"
    h.fighter.grapple = nil
    # the rider in no state to fight
    @c.set_state(a, "unconscious", source: "test")
    assert @c.helpless?(a)
    before = snapshot(a, h)
    assert_match(/ERR You are in no state to fight|ERR .*unconscious/, cmd(a, "mounted rider"))
    assert_equal before, snapshot(a, h)
  end

  # PvP rules are the controller's, whichever body fights: when they
  # forbid going on against a player, no switch carries the fight over.
  def test_pvp_restrictions_hold_through_a_switch
    vboot
    a, h = saddle
    b = vchar("Bram", "paddock")
    mp("paddock").set_flag("pvp")
    d = dummy
    cmd(a, "attack dummy")
    cmd(a, "attack bram")
    tick(1)
    assert @c.hostile?(h, b), "a duel where PvP is allowed"
    assert @c.hostile?(h, d), "and a dummy"
    mp("paddock").clear_flag("pvp")
    before = snapshot(a, h)
    out = cmd(a, "mounted rider")
    assert_match(/ERR/, out, "the rider may not take up a fight with a player here")
    assert_equal before, snapshot(a, h)
    refute @c.hostile?(a, b)
    refute @c.hostile?(a, d), "not even half of it: the dummy isn't taken up either"
    out = cmd(a, "perform firebolt bram")
    assert_match(/ERR/, out)
    assert_equal before, snapshot(a, h)
  end

  # -- 4. turns ---------------------------------------------------------------------------------------

  def test_in_turn_based_fights_a_switch_takes_the_turn_and_gives_no_extra_one
    vboot
    a, h = saddle
    d = dummy
    eng = @c.engage(a, d)
    @c.set_mode(eng, "turn_based")
    assert_equal [h, d].map(&:id).sort, eng.turn[:order].map(&:id).sort, "the horse fights; the rider isn't in the order"
    4.times { break if @c.current_turn(eng).equal?(d); @c.next_turn(eng) }
    before = snapshot(a, h)
    assert_match(/ERR Wait for your turn/, cmd(a, "perform firebolt dummy"), "not on the dummy's turn")
    assert_equal before, snapshot(a, h)
    assert_match(/ERR Wait for your turn/, cmd(a, "mounted rider"))
    assert_equal before, snapshot(a, h)
    4.times { break if @c.current_turn(eng).equal?(h); @c.next_turn(eng) }
    assert_equal h, @c.current_turn(eng)
    round = eng.turn[:round]
    refute_match(/ERR/, cmd(a, "perform firebolt dummy"))
    refute @c.current_turn(eng).equal?(h), "the switch used the horse's turn"
    assert_equal a, @c.combatant_of(a)
    act = @c.fighter(a).queue.first || @c.fighter(a).current
    assert act, "the firebolt waits for the rider's own turn"
    assert_equal "queued", act.phase if @c.fighter(a).queue.first
    # the rider joined mid-round: its turn comes next round, so the pair
    # acts once this round at most
    acted = ->(r) { @c.history(a, 50).count { |e| e["round"] == r } + @c.history(h, 50).count { |e| e["round"] == r } }
    assert_operator acted.call(round), :<=, 1
    # a passive horse's turn passes at once (no wait for the turn timer)
    40.times do
      break if eng.turn && eng.turn[:round] > round + 1

      tick(0.5)
    end
    assert_operator eng.turn[:round], :>, round + 1, "turns keep moving: the horse's no longer stalls them"
  end

  # Taking the reins of a horse that is fighting on its own: an armed auto
  # rider would take over, but not while the horse is grappling; then the
  # horse goes on fighting, and stays the one the rider fights with.
  def test_mounting_a_grappling_horse_keeps_it_fighting
    vboot
    a, h = saddle
    @v.leave(a)
    s = @world.spawn("armory:steel_sword", into: a)
    @g.equip(a, s, force: true)
    d = dummy
    @c.engage(h, d)
    h.fighter.grapple = { role: "holder", other: d }
    @v.board(a, h, want: "control")
    assert_equal h, @c.combatant_of(a), "the hand-over was refused: the horse fights on"
    refute @c.engaged?(a)
    assert @c.passive?(a)
    h.fighter.grapple = nil
  end

  # -- reins: forced dismounts and incapacitation ---------------------------------------------

  def test_thrown_mid_fight_the_rider_takes_up_the_fight_and_the_horse_lets_go
    vboot
    a, h = saddle
    cmd(a, "mounted mount")
    d = horse_fighting(a, h)
    @v.eject(a, reason: :thrown)
    assert_nil @v.vehicle_of(a)
    assert_equal a, @c.combatant_of(a)
    assert @c.hostile?(a, d)
    assert_equal 0, pending(h)
    assert_operator @c.fighter(a).ready_at.to_f, :>, @t, "thrown, they take a moment"
  end

  def test_knocked_out_in_the_saddle_the_horse_stops_obeying_and_no_one_takes_over
    vboot
    a, h = saddle
    cmd(a, "mounted mount")
    d = horse_fighting(a, h)
    @c.defeat!(a, by: d)
    refute @c.alive?(a) && !@c.helpless?(a)
    assert_nil @c.controlled(a), "knocked out, the reins drop"
    assert_equal 0, pending(h), "and what the horse was told to do is dropped"
    refute @c.engaged?(a) && !@c.helpless?(a)
  end

  # -- 5. each keeps its own ----------------------------------------------------------------------

  def test_rider_and_mount_keep_their_own_statistics_resources_and_injuries
    vboot
    a, h = saddle
    stats = ->(e) { %i[strength speed durability].to_h { |s| [s, val(e, s)] } }
    sa = stats.call(a)
    sh = stats.call(h)
    horse_fighting(a, h)
    hs = res(h, :stamina)
    ae = res(a, :energy)
    cmd(a, "perform firebolt dummy")
    tick(6)
    cmd(a, "perform bite dummy")
    tick(4)
    assert_equal sa, stats.call(a), "the rider's statistics are the rider's"
    assert_equal sh, stats.call(h), "the horse's are the horse's"
    assert_operator res(a, :energy), :<, ae, "the spell spent the rider's energy"
    assert_operator res(h, :stamina), :<=, hs, "bites spend the horse's stamina, never the rider's"
    a_hurt = @rpg.resource_max(a, :health) - res(a, :health)
    h_hurt = @rpg.resource_max(h, :health) - res(h, :health)
    blows_on_a = @c.history(a, 80).sum { |e| e["target"] == a.id ? e["final"].to_f : 0 }
    blows_on_h = @c.history(h, 80).sum { |e| e["target"] == h.id ? e["final"].to_f : 0 }
    assert_in_delta blows_on_a, a_hurt, 1.0, "the rider bears the blows aimed at the rider"
    assert_in_delta blows_on_h, h_hurt, 1.0, "the horse bears its own"
  end
end
