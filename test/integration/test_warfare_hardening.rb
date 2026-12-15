# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../warfare_support"

# Warfare hardening (1.0.0): rewards and consequences that fail are retried,
# never marked done, never paid twice, and recovered after a restart;
# strategic objectives fall only to the real NPC, in place, under every
# capture rule; allies join only within limits, treaties and cooldowns;
# concurrent wars share no objective and keep each other's diplomacy;
# contribution only counts on the battlefield, for what was effective, in
# the right war.
class TestWarfareHardening < Minitest::Test
  include WarfareSupport

  SIMULATED = /simulated failure|ledger is down|out of bronze/

  # (the failures these tests cause on purpose are expected in the log;
  # any other exception in warfare code still fails the test)
  def teardown
    WERRORS.reject! { |e| e.match?(SIMULATED) }
    super
  end

  # (a stub that fails the first n calls, then does the real thing)
  def fail_first(obj, name, times = 1, message = "simulated failure")
    orig = obj.method(name)
    left = times
    obj.define_singleton_method(name) do |*args, **kw, &blk|
      if left.positive?
        left -= 1
        raise message
      end
      orig.call(*args, **kw, &blk)
    end
  end

  def unstub(obj, name) = obj.singleton_class.send(:remove_method, name)

  def war_won_by_league!(a, b)
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    advance(4 * 60)
    20.times { @ws.contribute!(w, a, "operation", 1.0) }
    @ws.contribute!(w, b, "defense", 1.0) if b
    w
  end

  # -- 1. rewards and consequences ------------------------------------------------------------

  def test_a_failed_reward_is_kept_open_retried_and_paid_once
    wboot
    a, b = league_vs_compact!
    w = war_won_by_league!(a, b)
    before = crowns(a)
    fail_first(@ws, :grant_character!, 1, "the ledger is down")
    @ws.end_war!(w, outcome: "victory", winner: "attackers", why: "test")
    refute w["settled"], "a failed grant leaves the settlement open"
    assert_equal 1, w["settle_failures"].size
    assert_match(/ledger is down/, w["settle_failures"].values.first["error"])
    refute(w["paid"].keys.any? { |k| k == w["settle_failures"].keys.first }, "never marked done")
    assert_operator w["settle_retry_at"].to_f, :>, @ws.now
    got = crowns(a) - before
    advance(35)
    assert w["settled"], "retried on a later tick"
    assert_nil w["settle_failures"]
    assert_equal 60, crowns(a) - before, "everything once (#{got} before the retry)"
    w.delete("settled")
    @ws.settle_war!(w)
    assert_equal 60, crowns(a) - before, "settling again pays nothing twice"
    assert_equal 1, count_of(a, "front:victory_medal")
  end

  def test_an_unfinished_settlement_is_recovered_after_a_restart
    wboot
    a, b = league_vs_compact!
    w = war_won_by_league!(a, b)
    fail_first(@ws, :grant_character!, 1_000)
    @ws.end_war!(w, outcome: "victory", winner: "attackers", why: "test")
    refute w["settled"]
    wid = w["id"]
    wrestart
    w2 = @ws.war(wid)
    refute w2["settled"], "the open settlement is in the war's file"
    a2 = player("Alice", "front:camp_north")
    advance(35)
    w2 = @ws.war(wid)
    assert w2["settled"], "and finished after the restart"
    assert_includes Array(a2["titles"]), "of Stonebridge"
    assert_equal 1, count_of(a2, "front:victory_medal")
  end

  def test_offline_rewards_that_fail_to_arrive_stay_waiting
    wboot
    a, b = league_vs_compact!
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    advance(4 * 60)
    20.times { @ws.contribute!(w, b, "operation", 1.0) }
    b.session = nil
    @world.instance_variable_get(:@characters).delete(b.name.downcase)
    @ws.end_war!(w, outcome: "victory", winner: "defenders", why: "test")
    assert w["settled"], "handed to the waiting list, the war is settled"
    pending = -> { @ws.instance_variable_get(:@state)["pending"] }
    n = pending.call[b.id].size
    fail_first(@ws, :grant_character!, 1_000)
    b2 = player("Bob", "front:camp_south")
    assert_equal n, pending.call[b.id].size, "a failed delivery stays waiting"
    assert(pending.call[b.id].all? { |p| p["attempts"].to_i >= 1 })
    refute_includes Array(b2["titles"]), "of Stonebridge"
    unstub(@ws, :grant_character!)
    advance(70)
    assert_nil pending.call[b.id], "delivered on a later tick"
    assert_includes Array(b2["titles"]), "of Stonebridge"
    @ws.deliver_pending!(b2)
    assert_equal 1, Array(b2["titles"]).count("of Stonebridge")
  end

  def test_a_failed_consequence_is_retried_and_applied_once
    wboot
    a, b = league_vs_compact!
    @engine.economy.issue(to: @ws.treasury_account("valecompact"), cur: "crowns", amount: 500, source: "test", force: true)
    w = war_won_by_league!(a, b)
    fail_first(@ws, :apply_consequence!, 1)
    @ws.end_war!(w, outcome: "victory", winner: "attackers", why: "test")
    refute w["settled"]
    refute w["paid"].key?("consequence:0")
    assert_equal 500, @ws.treasury_balance("valecompact", "crowns"), "nothing taken by the failed attempt"
    advance(35)
    assert w["settled"]
    assert_equal 450, @ws.treasury_balance("valecompact", "crowns"), "10% once"
    w.delete("settled")
    @ws.settle_war!(w)
    assert_equal 450, @ws.treasury_balance("valecompact", "crowns")
  end

  def test_item_rewards_are_all_or_nothing
    wboot
    a, = league_vs_compact!
    entry = { "type" => "item", "item" => "front:victory_medal", "count" => 3 }
    calls = 0
    orig = @world.method(:spawn)
    @world.define_singleton_method(:spawn) do |*args, **kw, &blk|
      calls += 1
      raise "out of bronze" if calls == 2

      orig.call(*args, **kw, &blk)
    end
    assert_raises(RuntimeError) { @ws.grant_character!(a, entry, "op-medals") }
    assert_equal 0, count_of(a, "front:victory_medal"), "the one made before the failure is taken back"
    refute_includes Array(a["war_rewards"]), "op-medals"
    unstub(@world, :spawn)
    assert @ws.grant_character!(a, entry, "op-medals")
    assert_equal 3, count_of(a, "front:victory_medal")
    assert_equal :already, @ws.grant_character!(a, entry, "op-medals")
    assert_equal 3, count_of(a, "front:victory_medal")
    assert_raises(YamiMUD::ValidationError) { @ws.grant_character!(a, { "type" => "item", "item" => "front:no_such" }, "op-none") }
  end

  def test_resource_access_rewards_are_granted_as_a_system
    wboot
    a, = league_vs_compact!
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    assert @ws.grant_character!(a, { "type" => "resource_access", "topic" => "extraction", "hours" => 2 }, "op-permit", w)
    assert @ts.holding("stonebridge").st.dig("permits", a.id, "extraction"), "a war reward needs no governor's authority"
  end

  # -- 2. strategic objectives -------------------------------------------------------------------

  def captain_war!(a)
    @world.geography.records["war_objective"] = { "captain" => {
      "name" => "the Captain", "kind" => "strategic_npc", "room" => "front:south_road", "territory" => "stonebridge",
      "npc" => "front:keep_guard", "holds_territory" => false, "requires" => %w[occupation interaction], "value" => 10
    } }
    @engine.world_definitions_changed
    act(a, "war declare vale compact")
    advance(4 * 60)
    advance(10)
    @ws.live_wars.first
  end

  def defeat!(npc, by) = @engine.events.publish(:combat_character_defeated, entity: npc, by: by, controller: by)

  def test_strategic_objectives_fall_only_to_the_real_npc_in_place_under_every_rule
    wboot
    a, = league_vs_compact!
    captain_war!(a)
    st = @ws.objective_state("captain")
    real = @world.find(st["npc_id"].to_s)
    assert real, "the Compact fields its captain"
    assert_equal "front:south_road", real.room.id
    captures = []
    @engine.events.subscribe(:war_objective_captured, owner: :test) { |e| captures << e[:objective] }
    @world.move_actor(a, room("front:south_road"))

    defeat!(real, a)
    assert_empty captures, "its requirements hold: nobody worked it"
    assert_match(/working/, st["blocked"].to_s)
    act(a, "war capture captain") # (from here on, every requirement is met: each refusal below is the rule under test)

    decoy = @world.spawn("front:keep_guard", into: room("front:south_road"))
    defeat!(decoy, a)
    assert_empty captures, "another guard of the same kind is not the captain"

    @world.move_actor(real, room("front:gate"))
    @world.move_actor(a, room("front:gate"))
    st["interacting"] = { "side" => "attackers", "by" => a.id, "until" => (@ws.now + 60).round } # (every other rule met)
    defeat!(real, a)
    assert_empty captures, "the captain felled away from the objective counts for nothing (killer beside it or not)"
    @world.move_actor(real, room("front:south_road"))
    @world.move_actor(a, room("front:south_road"))
    act(a, "war capture captain")

    room("front:south_road").set_flag("safe")
    defeat!(real, a)
    assert_empty captures, "a safe room: never taken"
    room("front:south_road").clear_flag("safe")

    defeat!(real, a)
    assert_equal ["captain"], captures
    assert_equal "ashford", st["owner"]
    defeat!(real, a)
    defeat!(real, a)
    assert_equal ["captain"], captures, "one capture, one event"
  end

  def test_strategic_captures_respect_offline_protection_and_cooldowns
    wboot
    a, b = league_vs_compact!
    captain_war!(a)
    f("valecompact")["npc"] = false # (after the records change, which re-reads the content factions)
    st = @ws.objective_state("captain")
    real = @world.find(st["npc_id"].to_s)
    @world.move_actor(a, room("front:south_road"))
    act(a, "war capture captain")
    offline!(b)
    defeat!(real, a)
    assert_equal "valecompact", st["owner"], "its holders are all away: offline protection"
    assert_match(/offline/, st["blocked"].to_s)
    online!(b)
    st.merge!("state" => "recovering", "cooldown_until" => (@ws.now + 600).round)
    act(a, "war capture captain") rescue nil # rubocop:disable Style/RescueModifier
    defeat!(real, a)
    assert_equal "valecompact", st["owner"], "recovering: not yet"
  end

  # -- 3. participation ---------------------------------------------------------------------------

  def test_allies_join_only_within_treaties_cooldowns_limits_and_never_beside_an_enemy
    wboot
    a, = league_vs_compact!
    c = player("Cy", "front:camp_north")
    d = player("Dee", "front:camp_north")
    act(c, "faction create Iron Wolves")
    act(d, "faction create Red Hands")
    @t += 2 * 86_400
    [c, d].each { |x| @ws.accept_proposal!(a, @ws.propose!(x, @ws.primary_faction(x), f("ashford"), "allied")["id"]) }
    @ws.set_state!("iron_wolves", "valecompact", "non_aggression")
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    assert_match(/non-aggression pact\. That has to end first/, act(c, "war join #{w['id']}"), "a treaty with the foe stands")
    @ws.set_state!("iron_wolves", "valecompact", "rival")
    @ws.instance_variable_get(:@state)["cooldowns"][@ws.pair("iron_wolves", "valecompact")] = (@ws.now + 3600).round
    assert_match(/fought too recently/, act(c, "war join #{w['id']}"))
    @ws.instance_variable_get(:@state)["cooldowns"].clear

    fake = ->(id, leader) { { "id" => id, "name" => id, "phase" => "active", "declared" => 1, "sides" => { "attackers" => { "leader" => leader, "factions" => [leader] }, "defenders" => { "leader" => "nobody", "factions" => ["nobody"] } }, "objectives" => [], "territories" => [], "contrib" => {}, "score" => {}, "captures" => {} } }
    wars = @ws.instance_variable_get(:@wars)
    wars["wx1"] = fake.("wx1", "iron_wolves")
    wars["wx2"] = fake.("wx2", "iron_wolves")
    assert_match(/fights 2 wars already/, act(c, "war join #{w['id']}"), "the war limit")
    wars.delete("wx1")
    wars.delete("wx2")

    act(c, "diplomacy propose red hands rival")
    @ws.declare!(c, f("iron_wolves"), f("red_hands"))
    assert_match(/joins/, act(d, "war join #{w['id']}"))
    assert_match(/at war with Red Hands.*can't fight beside it/, act(c, "war join #{w['id']}"), "no fighting beside an enemy")
    refute @ws.side_of(w, "iron_wolves")
  end

  def test_diplomacy_cannot_be_changed_under_a_war
    wboot
    a, b = league_vs_compact!
    staff!(a)
    f("valecompact")["members"][b.id]["rank"] = @ws.leader_rank(f("valecompact"))["id"]
    pid = @ws.propose!(a, f("ashford"), f("valecompact"), "non_aggression")["id"]
    act(a, "war declare vale compact")
    assert_raises(YamiMUD::ValidationError) { @ws.accept_proposal!(b, pid) }
    assert_equal "at_war", @ws.state_between("ashford", "valecompact"), "a proposal from before the war doesn't end it"
    assert_match(/at war .*only peace ends it/, act(a, "waradmin relation ashford valecompact allied"), "nor can staff paper over it")
    assert_raises(YamiMUD::ValidationError) { @ws.set_state!("ashford", "valecompact", "friendly") }
    advance(3 * 86_400, step: 3600)
    assert_equal "at_war", @ws.state_between("ashford", "valecompact"), "nothing lapses it either"
  end

  # -- 4. concurrent wars ------------------------------------------------------------------------

  def test_overlapping_wars_share_no_objective_and_ending_one_keeps_the_other
    wboot
    a, = league_vs_compact!
    c = player("Cy", "front:camp_north")
    act(c, "faction create Iron Wolves")
    @t += 2 * 86_400
    act(a, "war declare vale compact")
    w1 = @ws.live_wars.first
    act(c, "diplomacy propose vale compact rival")
    w2 = @ws.declare!(c, f("iron_wolves"), f("valecompact"))
    assert_equal 5, w1["objectives"].size
    assert_empty w2["objectives"], "every objective of the zone is already fought over in the first war"
    assert_empty @ws.objectives_in(w2)
    # (a second war over the same pair, as older data could hold)
    w2["sides"]["attackers"]["factions"] << "ashford"
    advance(4 * 60)
    @world.move_actor(a, room("front:ford"))
    advance(30)
    st = @ws.objective_state("ford")
    assert st["progress"].positive?
    score = w1["score"]["attackers"]
    @ws.end_war!(w1, outcome: "draw", winner: nil, why: "test")
    assert_equal "at_war", @ws.state_between("ashford", "valecompact"), "still at war in the other war: no peace"
    assert_equal 0.0, st["progress"], "the ended war's capture under way is released"
    refute st.key?("capturer")
    assert_equal "valecompact", st["owner"], "holders stay"
    advance(30)
    assert_equal score, w1["score"]["attackers"], "an ended war scores nothing more"
    assert_empty w2["objectives"]
  end

  def test_consequences_leave_territories_fought_over_in_another_war
    wboot
    a, = league_vs_compact!
    c = player("Cy", "front:camp_north")
    act(c, "faction create Iron Wolves")
    @t += 2 * 86_400
    act(a, "war declare vale compact")
    w1 = @ws.live_wars.first
    act(c, "diplomacy propose vale compact rival")
    w2 = @ws.declare!(c, f("iron_wolves"), f("valecompact"))
    assert_includes w2["territories"], "stonebridge"
    @ws.end_war!(w1, outcome: "draw", winner: nil, why: "test")
    @ws.apply_consequence!(w1, { "type" => "territory_loss" }, "defenders", "attackers", "t1")
    assert_equal "faction:valecompact", @ts.holding("stonebridge").controller, "fought over in the other war: not handed over"
    @ws.end_war!(w2, outcome: "draw", winner: nil, why: "test")
    @ws.apply_consequence!(w1, { "type" => "territory_loss" }, "defenders", "attackers", "t2")
    assert_equal "faction:ashford", @ts.holding("stonebridge").controller
  end

  # -- 5. contribution ------------------------------------------------------------------------------

  Act = Struct.new(:defn, :targets, :actor)

  # A healing ability, as a pack carries it out: while it is performed,
  # a script restores the ally's vital resource naming the healer (`by`).
  def heal!(healer, ally, gained, kind: "heal", by: healer)
    rpg = @engine.rpg
    vital = @engine.combat.vital_id(ally)
    rpg.consume(ally, vital, gained, partial: true) if gained.positive? # (room to heal)
    act = Act.new({ "category" => kind }, [ally], healer)
    sub = @engine.events.subscribe(:combat_action_performed, owner: :test) do
      rpg.restore(ally, vital, gained, by: by, reason: :heal) if gained.positive?
    end
    @engine.events.publish(:combat_action_performed, act: act, actor: healer)
    @engine.events.publish(:combat_action_completed, act: act, actor: healer)
  ensure
    @engine.events.unsubscribe(sub) if sub
  end

  def test_battlefield_contribution_counts_only_in_the_war_zone_while_fighting
    wboot
    a, b = league_vs_compact!
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    assert_equal 0.0, @ws.contribute!(w, a, "damage", 10.0, room: room("front:ford")), "not while preparing"
    advance(4 * 60)
    assert_equal 0.0, @ws.contribute!(w, a, "damage", 10.0, room: room("front:north_road")), "outside the war zone"
    assert_operator @ws.contribute!(w, a, "damage", 10.0, room: room("front:ford")), :>, 0
    assert_operator @ws.contribute!(w, a, "delivery", 5.0), :>, 0, "logistics count wherever they are done"
    assert_equal 0.0, @ws.contribute!(w, a, "damage", 0.0, room: room("front:ford")), "nothing for nothing"
    _ = b
  end

  def test_healing_counts_what_it_restored_and_support_only_when_it_matters
    wboot
    a, b = league_vs_compact!
    e = player("Eve", "front:ford")
    @ws.apply!(e, f("ashford"))
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    advance(4 * 60)
    @world.move_actor(a, room("front:ford"))
    heal!(a, e, 30.0)
    first = w["contrib"].dig(a.id, "by", "healing").to_f
    assert_operator first, :>, 0, "healing that restored something"
    heal!(a, e, 0.0)
    assert_equal first, w["contrib"].dig(a.id, "by", "healing").to_f, "topping up someone whole counts for nothing"
    heal!(a, e, 0.0, kind: "buff")
    assert_equal 0.0, w["contrib"].dig(a.id, "by", "support").to_f, "a buff on an ally facing nobody counts for nothing"
    @world.move_actor(b, room("front:ford"))
    heal!(a, e, 0.0, kind: "buff")
    assert_operator w["contrib"].dig(a.id, "by", "support").to_f, :>, 0, "with an enemy there, it matters"
    @world.move_actor(e, room("front:north_road"))
    @world.move_actor(a, room("front:north_road"))
    before = w["contrib"].dig(a.id, "by", "healing").to_f
    heal!(a, e, 25.0)
    assert_equal before, w["contrib"].dig(a.id, "by", "healing").to_f, "off the battlefield"
  end

  def test_contribution_goes_to_the_right_war_when_several_are_fought
    wboot
    a, = league_vs_compact!
    c = player("Cy", "front:camp_north")
    e = player("Eve", "front:ford")
    @ws.apply!(e, f("ashford"))
    act(c, "faction create Iron Wolves")
    @t += 2 * 86_400
    act(a, "war declare vale compact")
    w1 = @ws.live_wars.first
    act(a, "diplomacy propose iron wolves rival")
    w2 = @ws.declare!(a, f("ashford"), f("iron_wolves"), nil)
    w2["territories"] = ["the_front"] # (the Wolves' war is fought over the whole front)
    advance(4 * 60)
    @world.move_actor(a, room("front:ford"))
    heal!(a, e, 20.0)
    assert_operator w1["contrib"].dig(a.id, "by", "healing").to_f, :>, 0
    assert_equal 0.0, w2["contrib"].dig(a.id, "by", "healing").to_f, "one heal, credited in one war only"
    @world.move_actor(a, room("front:north_road"))
    assert_operator @ws.record_contribution(a, "operation", 1.0), :>, 0, "on the second war's ground only: that war"
    assert_operator w2["contrib"].dig(a.id, "by", "operation").to_f, :>, 0
    @world.move_actor(a, room("front:ford"))
    assert_equal 0.0, @ws.record_contribution(a, "operation", 1.0), "both wars here: ambiguous, credited to neither"
    assert_operator @ws.record_contribution(a, "operation", 1.0, war: w1["id"]), :>, 0, "unless the war is named"
  end
end
