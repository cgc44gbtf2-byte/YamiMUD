# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../warfare_support"

# Warfare final hardening (1.0.0): a treaty that cannot be accepted moves no
# money and keeps its proposal; every operation of a war consequence has a
# persistent completion id, so a retry neither repeats nor skips any, and
# no failure is swallowed; healing is credited to the healer whose healing
# ability restored it, in the one war it belongs to.
class TestWarfareFinalHardening < Minitest::Test
  include WarfareSupport

  SIMULATED = /simulated failure/

  def teardown
    WERRORS.reject! { |e| e.match?(SIMULATED) }
    super
  end

  def fail_first(obj, name, times = 1)
    orig = obj.method(name)
    left = times
    obj.define_singleton_method(name) do |*args, **kw, &blk|
      if left.positive?
        left -= 1
        raise "simulated failure"
      end
      orig.call(*args, **kw, &blk)
    end
  end

  def unstub(obj, name) = obj.singleton_class.send(:remove_method, name)

  def fund(fid, amount) = @engine.economy.issue(to: @ws.treasury_account(fid), cur: "crowns", amount: amount, source: "test", force: true)
  def bal(fid) = @ws.treasury_balance(fid, "crowns")
  def wstate = @ws.instance_variable_get(:@state)

  # -- 1. treaties ---------------------------------------------------------------------------------

  def wolves_and_hands!
    a = player("Alice", "front:camp_north")
    b = player("Bob", "front:camp_north")
    act(a, "faction create Iron Wolves")
    act(b, "faction create Red Hands")
    act(a, "diplomacy propose red hands rival")
    [a, b]
  end

  def test_a_treaty_the_treasury_cannot_pay_changes_nothing
    wboot
    a, b = wolves_and_hands!
    fund("iron_wolves", 100)
    pid = act(a, "diplomacy propose red hands non_aggression pay 120")[/\((p\d+)\)/, 1]
    assert_match(/lacks/, act(b, "diplomacy accept #{pid}"))
    assert_equal [100, 0], [bal("iron_wolves"), bal("red_hands")], "no money moved"
    assert wstate["proposals"].key?(pid), "the proposal stands"
    assert_equal "rival", @ws.state_between("iron_wolves", "red_hands")
    fund("iron_wolves", 50)
    act(b, "diplomacy accept #{pid}")
    assert_equal [30, 120], [bal("iron_wolves"), bal("red_hands")]
    assert_equal "non_aggression", @ws.state_between("iron_wolves", "red_hands")
    refute wstate["proposals"].key?(pid)
  end

  def test_a_treaty_refused_by_a_war_or_a_protection_moves_no_money
    wboot
    a, b = league_vs_compact!
    staff!(a)
    f("valecompact")["members"][b.id]["rank"] = @ws.leader_rank(f("valecompact"))["id"]
    fund("ashford", 300)
    pid = @ws.propose!(a, f("ashford"), f("valecompact"), "non_aggression", pay: { "amount" => 100 })["id"]
    real = @ws.method(:hook_refusal)
    @ws.define_singleton_method(:hook_refusal) do |kind, x, y, what, **kw|
      kind == :protections && what.to_s.start_with?("diplomacy") ? "The council forbids it." : real.call(kind, x, y, what, **kw)
    end
    e = assert_raises(YamiMUD::ValidationError) { @ws.accept_proposal!(b, pid) }
    assert_match(/council forbids/, e.message, "a protection that applies now is checked at acceptance")
    assert_equal [300, 0], [bal("ashford"), bal("valecompact")]
    assert wstate["proposals"].key?(pid)
    unstub(@ws, :hook_refusal)
    act(a, "war declare vale compact")
    assert_raises(YamiMUD::ValidationError) { @ws.accept_proposal!(b, pid) }
    assert_equal [300, 0], [bal("ashford"), bal("valecompact")], "refused under the war: nothing paid"
    assert wstate["proposals"].key?(pid), "nor the proposal taken away"
  end

  def test_a_treaty_whose_state_cannot_be_set_is_undone
    wboot
    a, b = wolves_and_hands!
    fund("iron_wolves", 200)
    pid = act(a, "diplomacy propose red hands non_aggression pay 120")[/\((p\d+)\)/, 1]
    fail_first(@ws, :set_state!)
    assert_raises(RuntimeError) { @ws.accept_proposal!(b, pid) }
    assert_equal [200, 0], [bal("iron_wolves"), bal("red_hands")], "the payment is undone with it"
    assert wstate["proposals"].key?(pid)
    unstub(@ws, :set_state!)
    @ws.accept_proposal!(b, pid)
    assert_equal [80, 120], [bal("iron_wolves"), bal("red_hands")], "paid once"
  end

  def test_a_paid_peace_that_fails_part_way_leaves_the_war_as_it_was
    wboot
    a, b = league_vs_compact!
    f("valecompact")["members"][b.id]["rank"] = @ws.leader_rank(f("valecompact"))["id"]
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    advance(4 * 60)
    st = @ws.objective_state("ford")
    st.merge!("state" => "capturing", "capturer" => "ashford", "progress" => 0.4)
    fund("ashford", 300)
    pid = @ws.propose!(a, f("ashford"), f("valecompact"), "ceasefire", pay: { "amount" => 100 })["id"]
    snap = -> { YamiMUD::Gear.deep_copy([w, wstate["diplomacy"], wstate["cooldowns"], wstate["objectives"]]) }
    before = snap.call
    heard = []
    %i[war_diplomacy_changed war_ended].each { |n| @engine.events.subscribe(n, owner: :test) { |e| heard << n } }
    fail_first(@ws, :release_objectives!) # (after the phase, the cooldowns and the diplomacy have changed)
    assert_raises(RuntimeError) { @ws.accept_proposal!(b, pid) }
    assert @ws.live_war?(w), "the war goes on"
    assert_equal before, snap.call, "the war, the diplomacy, the cooldowns and the objectives as they were"
    assert_equal [300, 0], [bal("ashford"), bal("valecompact")], "the payment rolled back"
    assert wstate["proposals"].key?(pid)
    assert_empty heard, "no news of a peace that did not happen"
    unstub(@ws, :release_objectives!)
    @ws.accept_proposal!(b, pid)
    assert_equal "peace", w["outcome"]
    assert_equal [200, 100], [bal("ashford"), bal("valecompact")]
    assert_equal "ceasefire", @ws.state_between("ashford", "valecompact")
    assert_equal 0.0, @ws.objective_state("ford")["progress"]
    assert_equal %i[war_diplomacy_changed war_ended], heard
  end

  # -- 2. consequences -----------------------------------------------------------------------------

  def ended_war!
    a, b = league_vs_compact!
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    @ws.end_war!(w, outcome: "draw", winner: nil, why: "test")
    [a, b, w]
  end

  def test_each_consequence_operation_is_done_once
    wboot
    _, b, w = ended_war!
    h = @ts.holding("stonebridge")
    st = h.stat("stability")
    c = { "type" => "stability", "amount" => -5 }
    2.times { @ws.apply_consequence!(w, c, "defenders", "attackers", "w:c9") }
    assert_in_delta st - 5, h.stat("stability"), 0.001, "lowered once"
    assert w["consequence_ops"].key?("w:c9:stability:valecompact:stonebridge")
    rep = { "type" => "reparations", "amount" => 10, "days" => 3 }
    2.times { @ws.apply_consequence!(w, rep, "defenders", "attackers", "w:c8") }
    assert_equal 1, wstate["reparations"].count { |r| r["id"] == "w:c8:valecompact" }
    calls = []
    real = @engine.gameplay.factions.method(:adjust)
    @engine.gameplay.factions.define_singleton_method(:adjust) do |ch, fid, n, **kw|
      calls << [ch.id, fid, n]
      real.call(ch, fid, n, **kw)
    end
    d = player("Dee", "front:camp_north")
    @ws.apply!(d, f("valecompact"))
    d.session = nil
    @world.instance_variable_get(:@characters).delete(d.name.downcase)
    2.times { @ws.apply_consequence!(w, { "type" => "reputation", "amount" => -3 }, "defenders", "attackers", "w:c7") }
    assert_equal [[b.id, "ashford", -3]], calls, "a member's reputation once"
    assert_equal 1, Array(wstate.dig("pending", d.id)).count { |p| p["op"].include?("w:c7:reputation") }, "one who is away has it waiting, once"
  end

  def test_a_failed_operation_is_raised_kept_open_and_retried_alone
    wboot
    _, b, w = ended_war!
    d = player("Dee", "front:camp_north")
    @ws.apply!(d, f("valecompact"))
    fail_first(@ws, :grant_character!)
    rep = { "type" => "reputation", "amount" => -2 }
    assert_raises(YamiMUD::ValidationError) { @ws.apply_consequence!(w, rep, "defenders", "attackers", "w:c1") }
    done = w["consequence_ops"].keys.grep(/w:c1:reputation/)
    assert_equal 1, done.size, "the one that worked is done; the one that failed is not"
    unstub(@ws, :grant_character!)
    @ws.apply_consequence!(w, rep, "defenders", "attackers", "w:c1")
    assert_equal 2, w["consequence_ops"].keys.grep(/w:c1:reputation/).size
    [b, d].each { |x| assert_equal 1, Array(x["war_rewards"]).count { |o| o.include?("w:c1:reputation") } }
    # no error is swallowed: occupation that fails is not taken as done
    @ts.set_controller!(@ts.holding("stonebridge"), "faction:ashford", by: "test", method: "conquest", why: "test")
    fail_first(@ts, :change_state!)
    assert_raises(YamiMUD::ValidationError) { @ws.apply_consequence!(w, { "type" => "occupation" }, "defenders", "attackers", "w:c2") }
    refute w["consequence_ops"].key?("w:c2:occupy:stonebridge")
    @ws.apply_consequence!(w, { "type" => "occupation" }, "defenders", "attackers", "w:c2")
    assert_equal "occupied", @ts.holding("stonebridge").state
  end

  def test_consequence_retries_fall_on_the_first_attempts_recipients
    wboot
    a, b, w = ended_war!
    d = player("Dee", "front:camp_north")
    @ws.apply!(d, f("valecompact"))
    rep = { "type" => "reputation", "amount" => -2 }
    fail_first(@ws, :grant_character!) # (Bob's fails; Dee's is given)
    assert_raises(YamiMUD::ValidationError) { @ws.apply_consequence!(w, rep, "defenders", "attackers", "w:r1") }
    unstub(@ws, :grant_character!)
    f("valecompact")["members"].delete(d.id) # Dee leaves, Ned joins
    n = player("Ned", "front:camp_north")
    @ws.apply!(n, f("valecompact"))
    @ws.apply_consequence!(w, rep, "defenders", "attackers", "w:r1")
    got = ->(x) { Array(x["war_rewards"]).count { |o| o.include?("w:r1:") } }
    assert_equal [1, 1, 0], [got.call(b), got.call(d), got.call(n)], "the members when it first fell, once each"
    # territories: those held when it first fell, even after changing hands
    h = @ts.holding("stonebridge")
    st = h.stat("stability")
    fail_first(@ts, :adjust_stat!)
    assert_raises(YamiMUD::ValidationError) { @ws.apply_consequence!(w, { "type" => "stability", "amount" => -6 }, "defenders", "attackers", "w:r2") }
    @ts.set_controller!(h, "faction:ashford", by: "test", method: "conquest", why: "test")
    @ws.apply_consequence!(w, { "type" => "stability", "amount" => -6 }, "defenders", "attackers", "w:r2")
    assert_in_delta st - 6, h.stat("stability"), 0.001
    # a penalty: the sum worked out first, whatever the treasury holds by the retry
    fund("valecompact", 500)
    fail_first(@ws, :pay_between!)
    c = { "type" => "treasury_penalty", "percent" => 10 }
    assert_raises(YamiMUD::ValidationError) { @ws.apply_consequence!(w, c, "defenders", "attackers", "w:r3") }
    fund("valecompact", 500)
    @ws.apply_consequence!(w, c, "defenders", "attackers", "w:r3")
    assert_equal 950, bal("valecompact"), "10% of 500, not of 1,000"
    wid = w["id"]
    wrestart
    assert_equal [b.id, d.id].sort, @ws.war(wid)["consequence_targets"]["w:r1"]["members"]["valecompact"].sort, "kept in the war's file"
    assert a
  end

  def test_a_penalty_is_not_skipped_when_the_ledger_fails
    wboot
    _, _, w = ended_war!
    fund("valecompact", 500)
    led = @engine.economy.ledger
    fail_first(led, :available)
    c = { "type" => "treasury_penalty", "percent" => 10 }
    assert_raises(YamiMUD::ValidationError) { @ws.apply_consequence!(w, c, "defenders", "attackers", "w:c3") }
    refute w["consequence_ops"].key?("w:c3:penalty:valecompact"), "an error is not an empty treasury"
    unstub(led, :available)
    2.times { @ws.apply_consequence!(w, c, "defenders", "attackers", "w:c3") }
    assert_equal 450, bal("valecompact")
  end

  def test_consequence_completion_survives_a_restart
    wboot
    _, _, w = ended_war!
    st = @ts.holding("stonebridge").stat("stability")
    @ws.apply_consequence!(w, { "type" => "stability", "amount" => -4 }, "defenders", "attackers", "#{w['id']}:c5")
    wid = w["id"]
    wrestart
    w = @ws.war(wid)
    assert w["consequence_ops"].key?("#{wid}:c5:stability:valecompact:stonebridge")
    @ws.apply_consequence!(w, { "type" => "stability", "amount" => -4 }, "defenders", "attackers", "#{wid}:c5")
    assert_in_delta st - 4, @ts.holding("stonebridge").stat("stability"), 0.001
  end

  def test_a_reparation_installment_that_errors_is_kept_and_paid_once
    wboot
    _, _, w = ended_war!
    fund("valecompact", 100)
    @ws.apply_consequence!(w, { "type" => "reparations", "amount" => 10, "days" => 2 }, "defenders", "attackers", "w:c6")
    fail_first(@ws, :pay_between!)
    @ws.reparations_tick!
    r = wstate["reparations"].first
    assert_equal 2, r["left"], "the installment is not used up by an error"
    assert_match(/simulated/, r["error"])
    unstub(@ws, :pay_between!)
    @t += 301
    @ws.reparations_tick!
    assert_equal 90, bal("valecompact")
    assert_equal 1, r["left"]
    @ws.reparations_tick!
    assert_equal 90, bal("valecompact"), "not again before its day"
  end

  # -- 3. healing ----------------------------------------------------------------------------------

  Act = Struct.new(:defn, :targets, :actor)

  # A healing ability: while it is performed, `during` runs (a pack's
  # script restoring someone's vital resource).
  def ability!(actor, target, kind: "heal", &during)
    act = Act.new({ "category" => kind }, [target], actor)
    sub = @engine.events.subscribe(:combat_action_performed, owner: :test) { during&.call }
    @engine.events.publish(:combat_action_performed, act: act, actor: actor)
    @engine.events.publish(:combat_action_completed, act: act, actor: actor)
  ensure
    @engine.events.unsubscribe(sub) if sub
  end

  def restore(who, n, by:)
    vital = @engine.combat.vital_id(who)
    @engine.rpg.restore(who, vital, n, by: by, reason: :heal)
  end

  def wound(who, n) = @engine.rpg.consume(who, @engine.combat.vital_id(who), n, partial: true)
  def healing(w, c) = w["contrib"].dig(c.id, "by", "healing").to_f

  def test_healing_is_credited_to_the_healer_whose_ability_restored_it
    wboot
    a, = league_vs_compact!
    e = player("Eve", "front:ford")
    g = player("Gus", "front:ford")
    [e, g].each { |x| @ws.apply!(x, f("ashford")) }
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    advance(4 * 60)
    @world.move_actor(a, room("front:ford"))
    wound(e, 40)
    ability!(a, e) { restore(e, 5, by: nil) }
    assert_equal 0.0, healing(w, a), "regeneration names no healer"
    ability!(a, e) { restore(e, 5, by: g) }
    assert_equal 0.0, healing(w, a), "what another restored is not this healer's"
    assert_equal 0.0, healing(w, g), "nor the other's, who carried out no healing ability"
    wound(a, 20)
    ability!(a, a) { restore(a, 10, by: a) }
    assert_equal 0.0, healing(w, a), "self-healing"
    ability!(a, e) {}
    restore(e, 5, by: a)
    assert_equal 0.0, healing(w, a), "outside a healing ability (even just after one)"
    ability!(a, g) { restore(e, 5, by: a) }
    assert_equal 0.0, healing(w, a), "an ability aimed at someone else"
    ability!(a, e, kind: "attack") { restore(e, 5, by: a) }
    assert_equal 0.0, healing(w, a), "an ability that isn't healing"
    credited = []
    real = @ws.method(:contribute!)
    @ws.define_singleton_method(:contribute!) do |war, who, kind, n, **kw|
      credited << [who.name, kind, n] if kind == "healing"
      real.call(war, who, kind, n, **kw)
    end
    ability!(a, e) { restore(e, 8, by: a) }
    assert_operator healing(w, a), :>, 0, "the healer's own healing"
    vital = @engine.combat.vital_id(e)
    blk = @engine.rpg.block(e)
    missing = blk.max(vital) - blk.current(vital)
    ability!(a, e) { restore(e, 1000, by: a) }
    assert_equal [["Alice", "healing", 8.0], ["Alice", "healing", missing]], credited, "for what it restored, not what was cast"
    assert_equal 0.0, healing(w, g)
  end

  def test_concurrent_war_healing_goes_to_the_war_being_fought_there
    wboot
    a, = league_vs_compact!
    c = player("Cy", "front:camp_north")
    e = player("Eve", "front:north_road")
    @ws.apply!(e, f("ashford"))
    act(c, "faction create Iron Wolves")
    @t += 2 * 86_400
    act(a, "war declare vale compact")
    w1 = @ws.live_wars.first
    act(a, "diplomacy propose iron wolves rival")
    w2 = @ws.declare!(a, f("ashford"), f("iron_wolves"), nil)
    [w1, w2].each { |w| w["territories"] = ["the_front"] }
    advance(4 * 60)
    @world.move_actor(a, room("front:north_road"))
    wound(e, 30)
    ability!(a, e) { restore(e, 5, by: a) }
    assert_equal [0.0, 0.0], [healing(w1, a), healing(w2, a)], "both wars here, nothing to tell them apart: neither"
    @world.move_actor(c, room("front:north_road"))
    ability!(a, e) { restore(e, 5, by: a) }
    assert_equal 0.0, healing(w1, a)
    assert_operator healing(w2, a), :>, 0, "the Iron Wolves are here: their war"
  end
end
