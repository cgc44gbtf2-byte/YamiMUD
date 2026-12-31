# frozen_string_literal: true

require "test_helper"
require_relative "../party_support"

# Parties in combat (1.0.0, docs/PARTIES.md): allies and friendly fire,
# assisting and protecting, sharing a defeat by each method with every
# safeguard, reward types granted once, companions, loot by each method
# with reservations and delivery, and the instance interfaces.
class TestPartiesCombat < Minitest::Test
  include PartySupport

  REWARDS = <<~RUBY
    party_reward :bounty, name: "credits", kind: :currency, target: :credits, amount: 90
    party_reward :insight, name: "insight", kind: :stat, target: :perception, amount: 3, split: false, solo: false
    party_reward :finale, name: "finale credits", kind: :currency, target: :credits, amount: 40, per: :completion
    party_distribution(:ann_first) { |members, ctx, api| members.to_h { |id, r| [id, r["name"] == "Ann" ? 3 : 1] } }
    party_requirement(:not_cursed) { |c, party, ctx, api| ctx[:action] == :instance && c.flag?("cursed") ? "cursed" : nil }
    loot_table :party_test do
      rolls [3, 3]
      entry item: "armory:iron_dagger", weight: 1
    end
  RUBY

  def rboot(policy = "")
    pack("ptrw", REWARDS + policy)
    pboot(PACKS + ["ptrw"])
    @g.define_singleton_method(:loot_for) { |_npc, seed: nil| roll_loot("party_test", seed: seed) }
  end

  def credits(c) = @eco.ledger.balances(@eco.wallet_id(c))["credits"].to_i
  def perception(c) = @rpg.value(c, :perception, :base).to_f

  # A defeat with these damages ({attacker => amount}), the first attacker's blow last.
  def defeat(dmg, victim = npc)
    dmg.each_key { |att| @c.engage(att, victim) }
    eng = @c.engagement_of(victim)
    dmg.each { |att, n| eng.note_damage(victim, att, n) }
    @c.defeat!(victim, by: dmg.keys.first)
    victim
  end

  def corpse = room.contents.reverse.find { |x| x.is_a?(Item) && x.flag?("corpse") }
  def daggers(c) = c.items.count { |i| i.proto_id == "armory:iron_dagger" }

  # -- allies and friendly fire ------------------------------------------------------------------

  def test_members_are_allies_and_dont_attack_each_other
    pboot
    a = player("Ann")
    b = player("Ben")
    x = player("Xan")
    party_of(a, b)
    room.set_flag("pvp")
    assert_match(/is in your party/, @c.restriction(a, b))
    assert_nil @c.restriction(a, x), "outsiders: the usual player-versus-player rules"
    assert @c.ally?(a, b)
    refute @c.ally?(a, x)
    @c.offer(a, b, "spar")
    @c.accept(b, a, "spar")
    assert_nil @c.restriction(a, b), "a spar they both agreed to goes ahead"
    @ps.leave(b)
    refute @c.ally?(a, b)

    pack("ptff", "party_policy friendly_fire: true, allies: false\n")
    restart(PACKS + ["ptff"])
    a = player("Ann")
    b = player("Ben")
    party_of(a, b)
    room.set_flag("pvp")
    assert_nil @c.restriction(a, b), "friendly fire allowed by the game"
    refute @c.ally?(a, b)
  end

  def test_assist_target_and_protect_use_combat_itself
    pboot
    a = player("Ann")
    b = player("Ben")
    party_of(a, b)
    d = npc
    @c.engage(a, d)
    act(b, "party assist ann")
    assert @c.engaged?(b), "assisting joins the fight through combat"
    assert_includes @c.opponents(b), d
    act(a, "party target dummy")
    assert_equal d.id, @ps.party_of(a).marks["target"]["id"]
    out = act(b, "party protect ann")
    combat_for(3)
    assert_equal a, b.fighter&.guarding, out
    seen = watch(:party_rewards_distributed)
    before = @rpg.block(b).modifiers.size
    act(b, "party assist")
    assert_equal before, @rpg.block(b).modifiers.size, "no bonus for being in a party"
    assert_empty seen[:party_rewards_distributed]
    assert_match(/isn't in your party/, act(b, "party protect #{player('Xan').name}"))
    @c.defeat!(d, by: a)
    assert_nil @ps.party_of(a).marks["target"], "a beaten target is no longer marked"
  end

  # -- sharing a defeat --------------------------------------------------------------------------

  def test_a_defeat_is_shared_among_eligible_members_once
    rboot("party_policy rewards: { method: :equal }\n")
    a = player("Ann")
    b = player("Ben")
    idle = player("Ida")
    far = player("Far", "sanctum:hall")
    gone = player("Gon")
    solo = player("Sol")
    party_of(a, b, idle, far, gone)
    idle.session.idle = 900
    go_offline(gone)
    seen = watch(:party_encounter_participation, :party_rewards_distributed, :party_rewards_granted)
    p0 = %w[Ann Ben Ida Far Gon].to_h { |n| [n, perception(@world.character(n))] }
    defeat({ a => 60, b => 40, solo => 30 })
    report = seen[:party_encounter_participation].first[:contributions]
    assert_equal({ "c-ida" => "idle", "c-far" => "too far", "c-gon" => "disconnected" },
                 report.select { |_, r| r["excluded"] }.transform_values { |r| r["excluded"] })
    assert_equal({ "c-ann" => 0.5, "c-ben" => 0.5 }, seen[:party_rewards_distributed].first[:shares], "equal")
    assert_equal [34, 34, 20], [credits(a), credits(b), credits(solo)], "the party's part (100 of 130) split by its method; outsiders as before"
    assert_equal [0, 0, 0], [credits(idle), credits(far), credits(gone)]
    assert_equal [3.0, 3.0], [perception(a) - p0["Ann"], perception(b) - p0["Ben"]], "split: false - each their own"
    assert_equal 0.0, perception(idle) - p0["Ida"]
    assert_equal 0.0, @rpg.value(solo, :perception, :base).to_f - @rpg.value(player("Ref"), :perception, :base).to_f, "solo: false"

    e = seen[:party_rewards_granted].first
    calls = []
    grant = @ps.method(:grant)
    @ps.define_singleton_method(:grant) { |*args, **kw| calls << args && grant.call(*args, **kw) }
    @engine.events.publish(:combat_reward_distributed, victim: e[:victim], defeat: e[:defeat], shares: { "c-ann" => 1.0 })
    assert_empty calls, "a defeat's rewards are granted once"
    assert_equal 34, credits(a)
    assert_equal 1, seen[:party_rewards_granted].size
    given = grant.call(:defeat, { a => 1.0 }, victim: e[:victim], key: e[:key])
    assert_equal({}, given, "and were the guard bypassed, each reward's operation id refuses a second payment")
    assert_equal 34, credits(a)
  end

  # (1.0.40) rewards.fallen: whoever fell in the fight keeps the share they
  # earned; whoever walked off, or fell to something else, does not.
  def test_a_member_who_fell_in_the_fight_keeps_their_share
    rboot("party_policy rewards: { method: :individual, fallen: true }\n")
    a, b, heals, idle, walks = %w[Ann Ben Hal Ida Wes].map { |n| player(n) }
    party_of(a, b, heals, idle, walks)
    seen = watch(:party_encounter_participation, :party_rewards_distributed, :party_rewards_granted)
    v = npc
    [a, b, heals, idle, walks].each { |c| @c.engage(c, v) }
    eng = @c.engagement_of(v)
    { a => 100, b => 60, walks => 100 }.each { |c, n| eng.note_damage(v, c, n) }
    @ps.credit(a, :taken, 100)
    @ps.credit(heals, :healing, 40)
    [b, heals, idle].each do |c|
      @c.defeat!(c, by: v)
      @c.send(:finish_defeat, c) if c.combat_data["def"]
      @world.move_actor(c, room("sanctum:hall"), silent: true) unless c.room == room("sanctum:hall")
    end
    @world.move_actor(walks, room("sanctum:hall"), silent: true)
    @c.defeat!(v, by: a)
    report = seen[:party_encounter_participation].last[:contributions]
    assert_equal({ "c-ida" => "too far", "c-wes" => "too far" }, report.select { |_, r| r["excluded"] }.transform_values { |r| r["excluded"] },
                 "fell having done nothing; walked away")
    assert_equal({ "c-ann" => 0.5, "c-ben" => 0.3, "c-hal" => 0.2 }, seen[:party_rewards_distributed].last[:shares], "each what they earned, a healer too")
    assert_equal [45, 27, 18, 0, 0], [a, b, heals, idle, walks].map { |c| credits(c) }
    assert_equal 1, seen[:party_rewards_granted].size

    # the same people, another enemy: that fall counts for nothing here
    w = npc
    @c.engage(a, w)
    @c.engagement_of(w).note_damage(w, a, 50)
    @c.engagement_of(w).note_damage(w, b, 50)
    @c.defeat!(w, by: a)
    assert_equal "too far", seen[:party_encounter_participation].last[:contributions]["c-ben"]["excluded"]
    assert_equal 27, credits(b)
  end

  def test_the_fallen_must_be_online_in_time_and_the_policy_on
    rboot("party_policy rewards: { method: :equal, fallen: true }\n")
    a = player("Ann")
    b = player("Ben")
    party_of(a, b)
    fall = lambda do |wait: 0, offline: false|
      v = npc
      [a, b].each { |c| @c.engage(c, v) }
      eng = @c.engagement_of(v)
      [a, b].each { |c| eng.note_damage(v, c, 50) }
      @c.defeat!(b, by: v)
      @c.send(:finish_defeat, b) if b.combat_data["def"]
      @world.move_actor(b, room("sanctum:hall"), silent: true) unless b.room == room("sanctum:hall")
      s = go_offline(b) if offline
      @t += wait
      was = credits(b)
      @c.defeat!(v, by: a)
      come_back(b, s) if offline
      @world.move_actor(b, room, silent: true)
      credits(b) - was
    end
    assert_equal 45, fall.call
    assert_equal 0, fall.call(offline: true), "gone from the game: nothing, as before"
    assert_equal 45, fall.call(wait: 800)
    assert_equal 0, fall.call(wait: 1000), "a quarter of an hour, no more"
    kept = @ps.instance_variable_get(:@fallen)
    assert_equal ["c-ben"], kept.keys
    assert_kind_of String, kept["c-ben"]["foes"].first, "names of things, never the things themselves"
    @ps.stub(:rp, @ps.rp.merge("fallen" => false)) { assert_equal 0, fall.call, "off unless the game asks for it" }
    refute Parties::DEFAULT_POLICY["rewards"]["fallen"]
    raises(/rewards.fallen must be true or false/) { Parties::Registry.check_policy!({ "rewards" => { "fallen" => "yes" } }) }
  end

  def test_methods_contribution_caps_and_level_adjustment
    rboot("party_policy rewards: { method: :weighted, base: 0.25, rule: :ann_first }, level_stat: :strength\n")
    a = player("Ann")
    b = player("Ben")
    p = party_of(a, b)
    v = npc
    @c.engage(a, v)
    @c.engage(b, v)
    @ps.credit(a, :taken, 40)
    @ps.credit(b, :healing, 500)
    h = player("Hal")
    @ps.invite(a, h)
    @ps.accept(h)
    refute @ps.credit(h, :healing, 10), "not in a fight: nothing to credit"
    assert @ps.credit(h, :healing, 0, target: a), "a healer standing back heals into the target's fight"
    @ps.leave(h)
    seen = watch(:party_encounter_participation, :party_rewards_distributed)
    defeat({ a => 60 }, v)
    r = seen[:party_encounter_participation].first[:contributions]
    assert_equal 40.0, r["c-ben"]["healing"], "healing counts up to what the party lost"
    assert_equal({ "c-ann" => 0.56, "c-ben" => 0.44 }, seen[:party_rewards_distributed].first[:shares].transform_values { |x| x.round(2) })

    rows = { "a" => { "score" => 60.0, "level" => 30.0 }, "b" => { "score" => 40.0, "level" => 5.0 }, "c" => { "score" => 0.0, "level" => 30.0 } }
    norm = ->(h) { s = h.values.sum; h.transform_values { |x| (x / s).round(3) } }
    assert_equal({ "a" => 1.0 }, norm.(@ps.shares_for("individual", rows.slice("a", "c"))), "individual: nothing for no contribution")
    eq = norm.(@ps.shares_for("equal", rows))
    assert_equal 0.2, eq["b"], "more than level_gap below the highest: level_penalty of a share"
    lv = norm.(@ps.shares_for("level", rows.slice("a", "c")))
    assert_equal({ "a" => 0.5, "c" => 0.5 }, lv)
    assert_equal({ "c-ann" => 3.0, "c-ben" => 1.0 }, @ps.custom_shares(p, nil, { a => rows["a"], b => rows["b"] }).transform_keys(&:id))
    @ps.set_reward_method(a, "custom")
    assert_equal "custom", p.rewards
    raises(/Reward methods/) { @ps.set_reward_method(a, "lottery") }
    raises(/leader/) { @ps.set_reward_method(b, "equal") }
  end

  def test_companions_count_for_their_owner_never_twice
    pack("ptcomp", "party_policy companions_count: true, max_size: 2\n")
    pboot(PACKS + ["ptcomp"])
    a = player("Ann")
    b = player("Ben")
    cs = @engine.companions
    w = cs.grant!(a, "wolf_pup", source: "test")
    raises(/full \(2\)/) { @ps.invite(a, b) }
    assert_equal 2, @ps.occupied(@ps.party_of(a)), "Ann and her wolf"
    _ = w

    restart
    a = player("Ann")
    b = player("Ben")
    party_of(a, b)
    w = @engine.companions.grant!(a, "wolf_pup", source: "test")
    seen = watch(:party_rewards_distributed)
    defeat({ w => 50, b => 50 })
    shares = seen[:party_rewards_distributed].first[:shares]
    assert_equal %w[c-ann c-ben], shares.keys.sort, "the wolf's part is Ann's; it has no share of its own"
    assert_equal a, @engine.companions.owner_of(w), "membership changes no ownership"
  end

  # -- loot ---------------------------------------------------------------------------------------

  def test_round_robin_and_reservations
    rboot("party_policy loot: { method: :round_robin }\n")
    a = player("Ann")
    b = player("Ben")
    x = player("Xan")
    party_of(a, b)
    seen = watch(:party_loot_assigned, :party_loot_distributed)
    defeat({ a => 50, b => 50 })
    assert_equal [2, 1], [daggers(a), daggers(b)], "in turn, delivered at once"
    assert_equal 3, seen[:party_loot_assigned].size
    assert_equal "round_robin", seen[:party_loot_distributed].first[:method]
    defeat({ a => 50, b => 50 })
    assert_equal [3, 3], [daggers(a), daggers(b)], "the turn carries on"
    _ = x
  end

  def test_master_looter_and_who_may_take_what
    rboot("party_policy loot: { method: :master, deliver: true }\n")
    a = player("Ann")
    b = player("Ben")
    x = player("Xan")
    p = party_of(a, b)
    defeat({ a => 50, b => 50 })
    c = corpse
    assert_equal 3, c.items.size, "everything waits"
    assert_match(/master looter/, act(b, "get dagger from corpse"))
    assert_match(/master looter|isn't yours/, act(x, "get dagger from corpse"))
    assert_equal 0, daggers(b)
    act(a, "party loot give dagger ben")
    assert_equal 1, daggers(b), "handed out, into the inventory"
    raises(/Only the master looter/) { @ps.give_loot(b, c.items.first, "ann") }
    raises(/didn't earn/) { @ps.invite(a, x) && @ps.accept(x) && @ps.give_loot(a, c.items.first, "xan") }
    @ps.set_master(a, "ben")
    raises(/Only the master looter/) { @ps.give_loot(a, c.items.first, "ben") }
    advance(121)
    assert_nil @ps.reservation(c.items.first), "reservations end after lock_seconds"
    _ = p
  end

  def test_need_before_greed_rolls
    rboot("party_policy loot: { method: :need_greed, roll_seconds: 30 }\n")
    a = player("Ann")
    b = player("Ben")
    party_of(a, b)
    seen = watch(:party_loot_rolled)
    defeat({ a => 50, b => 50 })
    rolls = @ps.rolls_for(@ps.party_of(a))
    assert_equal 3, rolls.size
    assert_match(/being rolled for/, act(b, "get dagger from corpse"))
    n1, n2, n3 = rolls.map { |r| r["n"] }
    @ps.answer_roll(a, n1.to_s, "greed")
    raises(/already chosen/) { @ps.answer_roll(a, n1.to_s, "pass") }
    raises(/Need, greed or pass/) { @ps.answer_roll(b, n1.to_s, "grab") }
    @ps.answer_roll(b, n1.to_s, "need")
    assert_equal "c-ben", seen[:party_loot_rolled].first[:winner_id], "need before greed"
    act(a, "party loot pass #{n2}")
    act(b, "party loot pass #{n2}")
    assert_nil seen[:party_loot_rolled][1][:winner_id], "everyone passed: free to those who earned it"
    @ps.answer_roll(a, n3.to_s, "greed")
    advance(31)
    assert_equal "c-ann", seen[:party_loot_rolled][2][:winner_id], "out of time: no answer is a pass"
    assert_equal [1, 1], [daggers(b), daggers(a)]
  end

  def test_individual_loot_replaces_the_shared_drops
    rboot("party_policy loot: { method: :individual }\n")
    a = player("Ann")
    b = player("Ben")
    party_of(a, b)
    defeat({ a => 50, b => 50 })
    assert_equal [3, 3], [daggers(a), daggers(b)], "each their own roll"
    assert_equal 0, corpse.items.size, "and no shared drops besides"
  end

  def test_free_for_all_contribution_and_custom
    rboot("party_policy loot: { method: :contribution }\n")
    a = player("Ann")
    b = player("Ben")
    p = party_of(a, b)
    defeat({ a => 95, b => 5 })
    assert_equal 3, daggers(a) + daggers(b)
    @ps.set_loot_method(a, "ffa")
    v = defeat({ a => 50, b => 50 })
    assert_equal %w[c:ann c:ben], corpse["corpse"]["owners"].sort, "free for all: combat's own lock, for the party"
    assert_equal 3, corpse.items.size
    raises(/Loot methods/) { @ps.set_loot_method(a, "lottery") }
    raises(/no custom loot rule/) { @ps.set_loot_method(a, "custom") }
    _ = [p, v]
  end

  def test_delivery_respects_the_inventory
    rboot("party_policy loot: { method: :round_robin }\n")
    a = player("Ann")
    b = player("Ben")
    party_of(a, b)
    @ps.define_singleton_method(:carry_restriction) { |c, _i| c.name == "Ben" ? "you can't carry that much" : nil }
    defeat({ a => 50, b => 50 })
    assert_equal [2, 0], [daggers(a), daggers(b)]
    assert_match(/waiting where it fell \(you can't carry that much\)/, b.heard.join("\n"))
    assert_match(/reserved for Ben/, act(a, "get dagger from corpse"), "not even a fellow member takes it")
    assert_equal 2, daggers(a)
    act(b, "get dagger from corpse")
    assert_equal 1, daggers(b), "it waits for them"
  end

  # -- instances ----------------------------------------------------------------------------------

  def test_instance_interfaces
    rboot
    a = player("Ann")
    b = player("Ben")
    c = player("Cal")
    d = player("Dee")
    p = party_of(a, b, c)
    c.set_flag("cursed")
    seen = watch(:party_instance_claimed, :party_instance_completed, :party_ready_check_completed)
    raises(/leader and assistants/) { @ps.instance_claim(p, "crypt-1", by: b) }
    i = @ps.instance_claim(p, "crypt-1", by: a)
    assert_equal %w[c-ann c-ben], i["roster"], "the cursed can't enter (a pack's requirement)"
    assert_equal({ "c-cal" => "cursed" }, seen[:party_instance_claimed].first[:excluded])
    raises(/already claimed/) { @ps.instance_claim(p, "crypt-1") }
    assert_nil @ps.instance_eligible(a, "crypt-1")
    assert_equal "not on the instance's roster", @ps.instance_eligible(c, "crypt-1")
    @ps.invite(a, d)
    @ps.accept(d)
    assert_equal "not on the instance's roster", @ps.instance_eligible(d, "crypt-1"), "joining the party grants no access"
    raises(/leader/) { @ps.instance_add(b, "crypt-1", d) }
    raises(/can't enter: cursed/) { @ps.instance_add(a, "crypt-1", c) }
    @ps.instance_add(a, "crypt-1", d)
    assert_nil @ps.instance_eligible(d, "crypt-1"), "a replacement, added on purpose"
    @ps.leave(b)
    refute_includes @ps.instance("crypt-1")["roster"], "c-ben", "leaving the party leaves the roster"
    @ps.invite(a, b)
    @ps.accept(b)
    assert_equal "not on the instance's roster", @ps.instance_eligible(b, "crypt-1"), "and coming back doesn't restore it"

    @ps.instance_dungeon_check(a, "crypt-1")
    @ps.party_of(a).online.each { |m| @ps.answer_ready(@world.character(m.name), true) if @ps.party_of(a).check }
    assert_equal "instance", seen[:party_ready_check_completed].last[:result]["kind"]
    assert_equal({ "instance" => "crypt-1" }, seen[:party_ready_check_completed].last[:result]["data"])

    o = @ps.instance_objective("crypt-1", "candles", 2, target: 3)
    refute o["done"]
    assert @ps.instance_objective("crypt-1", "candles", 1)["done"]
    @ps.instance_checkpoint("crypt-1", "gate", room)
    assert_equal ["crypt-1", room], @ps.instance_reentry(a), "reconnecting: back to the last checkpoint"
    assert_nil @ps.instance_reentry(b)
    v = npc
    @c.engage(a, v)
    @ps.credit(a, :actions, 1)
    assert_equal ["c-ann"], @ps.instance_encounter("crypt-1", "boss", @c.engagement_of(a))
    given = @ps.instance_complete("crypt-1")
    assert_equal({ "c-ann" => { "finale" => 20 }, "c-dee" => { "finale" => 20 } }, given)
    assert_equal({}, @ps.instance_complete("crypt-1"), "completion rewards once")
    assert_equal 20, credits(d)
    restart(PACKS + ["ptrw"], {}, hot: true)
    assert @ps.instance("crypt-1"), "kept with the party (hot reboot)"
    @ps.instance_release("crypt-1")
    assert_nil @ps.instance("crypt-1")
  end
end
