# frozen_string_literal: true

require "test_helper"
require_relative "../party_support"

# The party system's hardening pass (1.0.0): loot rolls through restarts,
# hot reboots, disbanding and switching off; rewards only for the
# eligible (no fallback to combat's recipients); deadlines that never
# spin while everyone is away; history only for those who could hear;
# one defeat, one quest credit (and once-only reputation and custom
# rewards), restart-safe.
class TestPartiesHardening < Minitest::Test
  include PartySupport

  LOOT = <<~RUBY
    loot_table :party_test do
      rolls [2, 2]
      entry item: "armory:iron_dagger", weight: 1
    end
  RUBY

  def lboot(policy, packs: PACKS, hot: false, restart: false)
    pack("pthard", LOOT + policy)
    restart ? restart(packs + ["pthard"], {}, hot: hot) : pboot(packs + ["pthard"])
    @g.define_singleton_method(:loot_for) { |_npc, seed: nil| roll_loot("party_test", seed: seed) }
  end

  def defeat(dmg, victim = npc)
    dmg.each_key { |att| @c.engage(att, victim) }
    eng = @c.engagement_of(victim)
    dmg.each { |att, n| eng.note_damage(victim, att, n) }
    @c.defeat!(victim, by: dmg.keys.first)
    victim
  end

  def corpse = room.contents.reverse.find { |x| x.is_a?(Item) && x.flag?("corpse") }
  def daggers(c) = c.items.count { |i| i.proto_id == "armory:iron_dagger" }
  def credits(c) = @eco.ledger.balances(@eco.wallet_id(c))["credits"].to_i

  # -- 1. loot recovery ---------------------------------------------------------------------------

  def test_pending_rolls_survive_a_hot_reboot_with_their_answers
    lboot("party_policy loot: { method: :need_greed, roll_seconds: 60 }\n")
    a = player("Ann")
    b = player("Ben")
    p = party_of(a, b)
    defeat({ a => 50, b => 50 })
    rolls = @ps.rolls_for(p)
    assert_equal 2, rolls.size
    @ps.answer_roll(a, rolls.first["n"].to_s, "greed")
    items = corpse.items.map(&:id)
    lboot("party_policy loot: { method: :need_greed, roll_seconds: 60 }\n", hot: true, restart: true)
    p = @ps.party(p.id)
    assert p, "a hot reboot keeps the party"
    again = @ps.rolls_for(p)
    assert_equal rolls.map { |r| r["id"] }, again.map { |r| r["id"] }, "and its pending rolls"
    assert_equal({ "c-ann" => "greed" }, again.first["answers"], "with the answers given")
    a = player("Ann")
    b = player("Ben")
    come_back(a)
    come_back(b)
    x = @world.find(items.first)
    assert_match(/being rolled for/, @ps.loot_restriction(b, x), "the reservation holds")
    seen = watch(:party_loot_rolled)
    @ps.answer_roll(b, again.first["n"].to_s, "need")
    assert_equal "c-ben", seen[:party_loot_rolled].first[:winner_id]
    assert_equal 1, @ps.rolls_for(p).size, "one resolved, one waits"
    advance(61)
    assert_empty @ps.rolls_for(p), "the other runs out of time after the reboot"
    n = @ps.instance_variable_get(:@roll_seq)
    assert_operator n, :>=, 2, "roll numbers carry on (no two rolls share a number)"
  end

  def test_a_cold_start_restores_persistent_rolls_and_releases_temporary_ones
    lboot("party_policy persistence: :persistent, loot: { method: :need_greed, roll_seconds: 600 }\n")
    a = player("Ann")
    b = player("Ben")
    p = party_of(a, b)
    defeat({ a => 50, b => 50 })
    lboot("party_policy persistence: :persistent, loot: { method: :need_greed, roll_seconds: 600 }\n", restart: true)
    assert_equal 2, @ps.rolls_for(@ps.party(p.id)).size, "persistent: kept through a cold start"

    lboot("party_policy loot: { method: :need_greed, roll_seconds: 600 }\n", restart: true)
    assert_nil @ps.party(p.id), "temporary parties end with a cold start"
    assert_empty @ps.instance_variable_get(:@rolls)
    a = player("Ann")
    c = corpse
    held = c.items.select { |i| i[Parties::Loot::KEY] }
    refute_empty held, "the items still say who rolls for them"
    held.each { |i| assert_nil @ps.reservation(i), "an orphaned roll reserves nothing" }
    act(a, "get dagger from corpse")
    assert_equal 1, daggers(a), "free to those who earned it"
  end

  def test_rolls_whose_party_or_item_is_gone_are_released_on_load
    lboot("party_policy persistence: :persistent, loot: { method: :need_greed, roll_seconds: 600 }\n")
    a = player("Ann")
    b = player("Ben")
    p = party_of(a, b)
    defeat({ a => 50, b => 50 })
    gone, moved = corpse.items
    @world.destroy(gone)
    @world.transfer(moved, room, reason: :admin)
    lboot("party_policy persistence: :persistent, loot: { method: :need_greed, roll_seconds: 600 }\n", restart: true)
    assert_empty @ps.rolls_for(@ps.party(p.id)), "an item gone or moved: its roll is dropped"
    m = @world.find(moved.id)
    assert_nil m[Parties::Loot::KEY], "and the moved item's reservation cleared"
  end

  def test_disbanding_and_switching_off_release_rolls
    lboot("party_policy loot: { method: :need_greed, roll_seconds: 600 }\n")
    a = player("Ann")
    b = player("Ben")
    p = party_of(a, b)
    defeat({ a => 50, b => 50 })
    items = corpse.items.dup
    @ps.disband(a)
    items.each { |i| assert_nil @ps.reservation(i), "a disbanded party's rolls are released" }

    @world.destroy(corpse)
    p = party_of(a, b)
    defeat({ a => 50, b => 50 })
    held = corpse.items.dup
    @world.geography.records["party_policy"] = { "default" => { "enabled" => false } }
    @ps.rebuild!
    refute @ps.active?
    act(b, "get dagger from corpse")
    assert_equal 1, daggers(b), "switched off: nothing is enforced"
    @world.geography.records.delete("party_policy")
    @ps.rebuild!
    assert @ps.active?
    taken = held.find { |i| i.location.equal?(b) }
    seen = watch(:party_loot_rolled)
    advance(601)
    assert_equal 2, seen[:party_loot_rolled].size, "switched back on: the rolls end on time"
    assert_nil taken[Parties::Loot::KEY], "the item taken meanwhile is left where it is, unreserved"
    assert taken.location.equal?(b)
    _ = p
  end

  # -- 2. reward eligibility ------------------------------------------------------------------------

  REWARDS = <<~RUBY
    party_reward :bounty, name: "credits", kind: :currency, target: :credits, amount: 90
  RUBY

  def test_no_eligible_member_means_no_reward_never_combats_recipients
    lboot(REWARDS + "party_policy rewards: { method: :equal }\n")
    a = player("Ann")
    b = player("Ben", "sanctum:hall")
    party_of(a, b)
    seen = watch(:combat_reward_distributed, :party_rewards_distributed)
    v = npc
    @c.engage(a, v)
    @c.engagement_of(v).note_damage(v, a, 100)
    sess = a.session
    a.session = nil
    @engine.events.publish(:character_linkdead, character: a) # (still in the world, still in the fight)
    seen2 = watch(:party_encounter_participation)
    @c.defeat!(v, by: a)
    assert_equal({ "c-ann" => "disconnected", "c-ben" => "too far" },
                 seen2[:party_encounter_participation].first[:contributions].transform_values { |r| r["excluded"] },
                 "combat would have rewarded Ann; the party finds no one eligible")
    assert_equal 0, credits(a), "disconnected: nothing"
    assert_equal 0, credits(b), "too far: nothing"
    assert_empty seen[:combat_reward_distributed], "no one eligible: no rewards at all"
    assert_empty corpse.items, "nor loot"

    come_back(a, sess)
    v = npc
    @c.engage(a, v)
    @c.engagement_of(v).note_damage(v, a, 100)
    @world.move_actor(a, room("sanctum:hall"), silent: true) # (struck, then walked off)
    @c.defeat!(v, by: nil)
    assert_equal 0, credits(a), "gone by the end: too far"
    @world.move_actor(a, room, silent: true)
    v = npc
    @c.engage(a, v)
    @c.engagement_of(v).note_damage(v, a, 100)
    @c.defeat!(v, by: nil)
    assert_equal 90, credits(a), "no killer, the body gone from the world: combat says where it fell, and Ann was there"
    before = credits(a)

    s = player("Sol")
    room.area.props["instance"] = "pit"
    v = npc
    @c.engage(a, v)
    @c.engage(s, v)
    @c.engagement_of(v).note_damage(v, a, 50)
    @c.engagement_of(v).note_damage(v, s, 50)
    @c.defeat!(v, by: s)
    assert_equal 0, credits(b), "another instance: nothing"
    assert_equal 45, credits(s), "someone outside any party: combat's own share, as before"
    assert_equal 45, credits(a) - before
    assert_equal({ "c-ann" => 1.0 }, seen[:party_rewards_distributed].last[:shares])
    assert_equal "another instance", @ps.ineligible(b, room, contributed: true)
  end

  def test_the_combat_extension_respects_an_empty_answer
    lboot(REWARDS)
    a = player("Ann")
    v = npc
    @c.engage(a, v)
    @c.engagement_of(v).note_damage(v, a, 100)
    link = @c.extensions.find { |e| e.is_a?(Parties::CombatLink) }
    link.define_singleton_method(:reward_weights) { |*_| {} }
    @c.defeat!(v, by: a)
    assert_equal 0, @c.stats[:rewards], "an empty answer is respected"
    link.singleton_class.remove_method(:reward_weights)
    v = npc
    @c.engage(a, v)
    @c.engagement_of(v).note_damage(v, a, 100)
    @c.defeat!(v, by: a)
    assert_equal 1, @c.stats[:rewards], "nil (no party involved): combat's own shares"
  end

  # -- 3. deadlines --------------------------------------------------------------------------------

  def test_an_absent_leader_with_everyone_away_doesnt_spin_the_scheduler
    pboot
    a = player("Ann")
    b = player("Ben")
    p = party_of(a, b)
    go_offline(b)
    go_offline(a)
    runs = @ps.stats[:deadline_runs]
    100.times { advance(30) }
    assert_operator @ps.stats[:deadline_runs] - runs, :<=, 2, "nothing to do while everyone is away: no runs"
    assert_operator @engine.scheduler.tasks_for(:parties).size, :<=, 2
    assert_equal "c-ann", p.leader_id, "no one to take over"
    assert @ps.party(p.id), "within expire_seconds"
    advance(700)
    assert_nil @ps.party(p.id), "then expired, on time"
  end

  def test_leadership_resumes_on_login_and_expiry_and_indefinite_parties
    pack("ptexp", "party_policy expire_seconds: 0, persistence: :persistent\n")
    pboot(PACKS + ["ptexp"])
    a = player("Ann")
    b = player("Ben")
    p = party_of(a, b)
    go_offline(a)
    go_offline(b)
    runs = @ps.stats[:deadline_runs]
    100.times { advance(3600) }
    assert @ps.party(p.id), "expire_seconds 0: a party waits for its members indefinitely"
    assert_operator @ps.stats[:deadline_runs] - runs, :<=, 1
    come_back(b)
    assert_equal "c-ben", p.leader_id, "the leader's grace long over: the first one back leads"

    restart
    a = player("Ann")
    b = player("Ben")
    p = party_of(a, b)
    go_offline(a)
    go_offline(b)
    advance(3599)
    assert @ps.party(p.id)
    advance(2)
    assert_nil @ps.party(p.id), "abandoned for expire_seconds: disbanded"
  end

  # -- 4. communication privacy ---------------------------------------------------------------------

  def test_history_holds_only_what_reached_each_member
    pack("ptpriv", "party_policy comm: { range: :area, deaf_flags: %w[deafened] }\n")
    pboot(PACKS + ["ptpriv"])
    a = player("Ann")
    b = player("Ben")
    c = player("Cal")
    far = player("Far", "sanctum:hall")
    off = player("Off")
    p = party_of(a, b, c, far, off)
    s = go_offline(off)
    c.set_flag("deafened")
    @ps.chat(a, "secret plan")
    @ps.announce(a, "secret announcement")
    c.clear_flag("deafened")
    come_back(off, s)
    texts = ->(x) { @ps.history_for(x, 200).map { |h| h["text"] } }
    assert_includes texts.(a), "secret plan", "the speaker"
    assert_includes texts.(b), "secret plan", "who heard it"
    refute_includes texts.(c), "secret plan", "deaf when it was said"
    refute_includes texts.(c), "secret announcement"
    refute_includes texts.(far), "secret plan", "out of range"
    refute_includes texts.(off), "secret plan", "offline when it was said"
    assert_equal %w[c-ann c-ben], p.history.find { |h| h["text"] == "secret plan" }["to"].sort
    assert(texts.(c).any? { |t| t.include?("joins the party") }, "notices are everyone's")

    room("sanctum:hall").area.props["instance"] = "vault"
    @ps.chat(b, "inside")
    refute_includes texts.(far), "inside", "never across an instance"
    @ps.kick(a, "cal")
    raises(/aren't in a party/) { @ps.history_for(c) }
    @ps.invite(a, c)
    @ps.accept(c)
    refute_includes texts.(c), "inside", "back in the party: only what came after"
    p.history << { "n" => p.props["hseq"].to_i + 1, "t" => @ps.now, "kind" => "chat", "from" => "Ann", "text" => "legacy" }
    p.props["hseq"] = p.props["hseq"].to_i + 1
    assert_includes texts.(a), "legacy", "an old message without recipients: its speaker only"
    refute_includes texts.(b), "legacy"
  end

  # -- 5. one defeat, one credit -----------------------------------------------------------------------

  QUEST = <<~RUBY
    party_reward :hunt, kind: :quest
    party_reward :fame, kind: :reputation, target: :hunters, amount: 3, split: false
    party_reward :token, kind: :custom, rule: :tokens, amount: 1, split: false
    party_formula(:tokens) { |victim, recipients, ctx, api| ctx[:give] ? (recipients.each { |c| c["tokens"] = c["tokens"].to_i + 1 }; 1) : 1 }
  RUBY

  def quest!(c)
    @world.geography.records["quest"] = { "cull" => { "name" => "Cull", "objectives" => ["kill:arena:dummy:5"] } }
    @engine.world_definitions_changed
    c.quest_log["active"]["cull"] = { "done" => [] }
  end

  def defeats_done(c, defeat) = [RewardLedger.done?(c, "kill:#{@c.op_prefix}:#{defeat}:arena:dummy") ? 1 : 0,
                                 Array(c[RewardLedger::PROP]).size.positive? ? 1 : 0].sum

  def kills(c) = c.quest_log.dig("active", "cull", "counts")&.values&.sum.to_i

  def test_a_defeat_credits_a_quest_kill_once
    lboot(QUEST)
    a = player("Ann")
    b = player("Ben")
    party_of(a, b)
    quest!(a)
    quest!(b)
    seen = watch(:party_rewards_granted, :combat_reward_distributed)
    defeat({ a => 50, b => 50 })
    assert_equal [1, 1], [kills(a), kills(b)], "combat's credit and the party's quest reward: one kill"
    assert_equal 3, a.standing("hunters")
    assert_equal 1, a["tokens"].to_i
    e = seen[:combat_reward_distributed].first
    @ps.instance_variable_get(:@granted).clear # (as after a restart: the in-memory guard is gone)
    @ps.defeat_rewards(e.data)
    assert_equal [1, 3, 1], [kills(a), a.standing("hunters"), a["tokens"].to_i], "the operations on the character refuse a repeat"
    @engine.gameplay.quests.note_kill(a, "arena:dummy", op: "#{@c.op_prefix}:#{e[:defeat]}")
    assert_equal 1, kills(a), "nor can anything else credit that defeat again"
    defeat({ a => 50, b => 50 })
    assert_equal 2, kills(a), "a new defeat counts"
    copy = Character.from_h(JSON.parse(JSON.generate(a.to_h)))
    assert_equal 2, defeats_done(copy, e[:defeat]), "the ledger is saved with the character"
    assert_operator Array(a[RewardLedger::PROP]).size, :<=, RewardLedger::MAX
  end

  def test_the_ledger_is_bounded_and_restart_safe
    pboot
    a = player("Ann")
    n = 0
    3.times { RewardLedger.once(a, "op1") { n += 1 } }
    assert_equal 1, n
    250.times { |i| RewardLedger.once(a, "x#{i}") { nil } }
    assert_equal RewardLedger::MAX, a[RewardLedger::PROP].size, "bounded"
    refute RewardLedger.done?(a, "op1"), "the oldest are forgotten"
    assert RewardLedger.done?(a, "x249")
    raised = assert_raises(RuntimeError) { RewardLedger.once(a, "fails") { raise "boom" } }
    assert_equal "boom", raised.message
    refute RewardLedger.done?(a, "fails"), "a failed reward isn't recorded as given"
    copy = Character.from_h(JSON.parse(JSON.generate(a.to_h)))
    assert RewardLedger.done?(copy, "x249"), "read back from the saved character"
  end
end
