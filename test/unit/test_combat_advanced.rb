# frozen_string_literal: true

require "test_helper"
require_relative "../combat_support"

# Phase 4: body parts, injuries, states, grappling, defeat and death,
# corpses and rewards, NPC combat behavior, the environment, rules
# (logout, link-dead), hooks that misbehave and event recursion.
class TestCombatAdvanced < Minitest::Test
  include CombatSupport

  def hit(att, d, part: nil, action: "attack")
    @c.engage(att, d) unless @c.hostile?(att, d)
    @c.hold(att)
    @c.hold(d)
    @c.act(att, action, target: d, data: part ? { part: part } : nil)
    run_for(4)
    @c.history(att, 50).reverse.find { |e| e["combatant"] == att.id }
  end

  # -- body parts and injuries -----------------------------------------------------------

  def test_hit_locations_follow_the_anatomy
    boot
    d = npc("arena:dummy")
    a = Combat::Act.new(id: "x", seq: 1, defn: @c.defs.action("attack"), actor: d, declared: 0)
    rng = Random.new(5)
    counts = Hash.new(0)
    2000.times { counts[@c.hit_part(d, a, rng)] += 1 }
    assert_operator counts["torso"], :>, counts["head"] * 2, "weights: the torso is hit far more than the head"
    d.combat_data["lost"] = ["arms"]
    1000.times { refute_equal "arms", @c.hit_part(d, a, rng), "a missing part is never hit" }
    d["extra_parts"] = { "tail" => { "weight" => 50 } }
    assert_includes 50.times.map { @c.hit_part(d, a, rng) }, "tail", "an added limb can be"
    a.data[:part] = "head"
    assert_equal "head", @c.hit_part(d, a, rng), "a called shot"
    wolf = npc("arena:wolf")
    assert_equal %w[head body legs tail], @c.parts_of(wolf).keys, "another anatomy"
  end

  def test_heavy_blows_injure_and_injuries_have_effects
    fixed
    att = char("Smith")
    set_stat(att, :strength, 20)
    wield(att, "armory:war_hammer")
    d = npc("arena:dummy")
    str0 = @rpg.value(d, :strength)
    e = hit(att, d, part: "legs")
    assert_equal "legs", e["part"]
    assert_equal "fracture", e["injury"], "a heavy blunt blow to a leg breaks it"
    inj = @c.injuries(d).first
    assert_equal %w[fracture legs severe], inj.values_at("type", "part", "sev")
    assert_operator @rpg.value(d, :strength), :<, str0, "the injury's modifier applies"
    assert_includes @c.disabled_parts(d), "legs"
    err = assert_raises(ValidationError) { @c.act(d, "flee") }
    assert_match(/legs is useless/, err.message, "a broken leg stops running")
    saved = JSON.parse(JSON.generate(d.to_h))
    assert_equal "fracture", saved.dig("combat", "inj", 0, "type"), "injuries are saved"
    @c.treat(d, inj["id"], by: "test")
    assert_empty @c.injuries(d)
    assert_equal str0, @rpg.value(d, :strength)
    assert_empty @c.disabled_parts(d)
  end

  def test_bleeding_and_healing_over_time
    boot
    d = npc("arena:dummy")
    @c.apply_injury(d, @c.defs.injury("cut"), part: "arms", type: "slashing")
    h0 = hp(d)
    run_for(13)
    assert_operator hp(d), :<, h0, "a cut bleeds for a while"
    h1 = hp(d)
    run_for(30)
    assert_operator hp(d), :>=, h1, "and stops"
    @t += 400
    assert_empty @c.injuries(d), "minor wounds heal"
  end

  # -- states ------------------------------------------------------------------------------

  def test_states_restrict_actions_expire_and_respect_priority
    boot
    a = char
    assert @c.set_state(a, "stunned")
    err = assert_raises(ValidationError) { @c.act(a, "punch", target: npc("arena:dummy")) }
    assert_match(/stunned/, err.message)
    run_for(3)
    refute @c.has_state?(a, "stunned"), "states expire"
    assert @c.set_state(a, "guarding")
    assert @c.set_state(a, "unconscious")
    refute @c.has_state?(a, "guarding"), "unconsciousness ends a guard"
    refute @c.set_state(a, "guarding"), "and refuses one while it lasts"
    assert @c.helpless?(a)
    assert JSON.parse(JSON.generate(a.to_h)).dig("combat", "st", "unconscious"), "saved with the character"
  end

  # -- grappling ------------------------------------------------------------------------------

  def test_grappling_holds_restrains_costs_and_ends
    fixed
    a = char("Grip")
    set_stat(a, :strength, 60)
    d = npc("arena:dummy")
    @c.engage(a, d)
    @c.hold(a)
    @c.hold(d)
    @c.act(a, "grapple", target: d)
    run_for(1.5)
    assert_equal "held", d.fighter.grapple[:role]
    assert @c.restrained?(d)
    ev = @engine.events.publish(:before_move, actor: d, from: d.room, to: @world.room("arena:lane1"), exit: nil, cost: 1)
    assert ev.cancelled?, "a held fighter can't walk away"
    since = a.fighter.grapple[:since]
    run_until(since + 2.9)
    @rpg.set_resource(a, :stamina, 0) # (just before the upkeep: recovery can't refill it)
    run_for(0.5)
    assert_nil d.fighter.grapple, "a hold costs stamina to keep: without it, it ends"
    @c.fighter(a).grapple = { with: d, role: "holder", since: @c.clock_now }
    @c.fighter(d).grapple = { with: a, role: "held", since: @c.clock_now }
    @rpg.set_resource(a, :stamina, 100)
    @c.schedule_grapple_upkeep(a, d, @c.fighter(a).grapple[:since])
    run_for(40)
    assert_nil d.fighter.grapple, "no hold lasts beyond the policy's limit"
    refute @c.restrained?(d)
  end

  def test_escaping_a_hold
    fixed
    holder = npc
    held = char("Eel")
    set_stat(held, :strength, 200)
    set_stat(held, :speed, 200)
    @c.engage(holder, held)
    @c.hold(holder)
    @c.hold(held)
    now = @c.clock_now
    @c.fighter(holder).grapple = { with: held, role: "holder", since: now }
    @c.fighter(held).grapple = { with: holder, role: "held", since: now }
    @c.act(held, "escape")
    run_for(2)
    assert_nil held.fighter.grapple, "strength and speed won free"
  end

  # -- defeat, death, corpses, rewards -------------------------------------------------------------

  def test_npc_death_corpse_loot_lock_and_rewards_once
    boot
    a = char("Ann")
    b = char("Ben")
    v = npc("arena:dummy")
    v.adjust_balance("coins", 100)
    @c.engage(a, v)
    @c.engage(b, v)
    eng = @c.engagement_of(v)
    eng.note_damage(v, a, 30)
    eng.note_damage(v, b, 10)
    @c.defeat!(v, by: a)
    refute v.world, "the NPC is gone"
    corpse = room.contents.find { |x| x.is_a?(Item) && x.flag?("corpse") }
    assert corpse
    assert_equal [75, 25], [a.balance("coins"), b.balance("coins")], "its money, shared by contribution (none created)"
    c = corpse["corpse"]
    assert_equal %w[c:ann c:ben].sort, c["owners"].sort
    stranger = char("Cid")
    refute @c.loot_allowed?(stranger, corpse), "loot is reserved for those who earned it"
    assert @c.loot_allowed?(a, corpse)
    @c.defeat!(v, by: a)
    assert_equal 1, room.contents.count { |x| x.is_a?(Item) && x.flag?("corpse") }, "one corpse"
    assert_equal 75, a.balance("coins"), "paid once"
    @t += 700
    run_for(1)
    refute corpse.world, "corpses decay"
  end

  def test_player_death_is_not_permanent_and_respawns
    boot
    a = char
    sw = @world.spawn("armory:steel_sword", into: a)
    @c.engage(npc, a)
    @rpg.set_resource(a, :health, 0)
    @c.check_defeat(a, by: nil, act: nil)
    assert a.combat_data["def"], "the defeat is saved (a logout does not skip it)"
    assert_equal a, sw.location, "players keep their items by default"
    refute @c.engaged?(a)
    run_for(11)
    assert_nil a.combat_data["def"]
    assert_equal @engine.config["game.start_room"], a.room.id
    assert_operator hp(a), :>=, 50, "back with half health"
    refute a.flag?("dead")
  end

  def test_sparring_and_duels_are_not_lethal_and_pay_nothing
    boot
    a = char("Ann")
    b = char("Ben")
    @world.move_actor(b, room, silent: true)
    @c.offer(a, b, "spar")
    @c.accept(b, a, "spar")
    eng = @c.engagement_of(a)
    assert_equal "spar", eng.kind
    @rpg.set_resource(b, :health, 0)
    @c.check_defeat(b, by: a, act: nil)
    assert @c.has_state?(b, "incapacitated")
    assert_equal 0, @c.stats[:rewards]
    run_for(6)
    refute @c.has_state?(b, "incapacitated")
    assert_operator hp(b), :>, 0
  end

  # Challenges nobody accepts, and consents that ran out, are forgotten:
  # neither map grows with every pair that ever fought, and a character
  # who left isn't kept alive by an offer that named them.
  def test_expired_challenges_and_consents_are_forgotten
    boot
    a = char("Ann")
    b = char("Ben")
    c = char("Cid")
    @c.offer(a, b, "spar")
    @c.accept(b, a, "spar")
    @c.offer(a, c, "duel") # never accepted
    offers = @c.instance_variable_get(:@offers)
    consent = @c.instance_variable_get(:@consent)
    assert_equal 1, offers.size
    assert_equal 1, consent.size
    @t += 4000 # both the offer (60 s) and the consent (an hour) have run out
    d = char("Dee")
    @c.offer(c, d, "spar")
    assert_equal 1, offers.size, "only the new offer is left"
    assert_empty consent
    @c.gone(d)
    assert_empty offers, "an offer naming someone who left goes with them"
  end

  def test_kill_objectives_advance
    boot
    a = char
    q = @engine.gameplay.quests
    @world.geography.records["quest"] = { "cull" => { "name" => "Cull", "objectives" => ["kill:arena:dummy:2"] } }
    @engine.world_definitions_changed
    quest = q.get("cull")
    skip "quests unavailable" unless quest
    a.quest_log["active"]["cull"] = { "done" => [] }
    2.times do
      v = npc("arena:dummy")
      @c.engage(a, v)
      @c.engagement_of(v).note_damage(v, a, 10)
      @c.defeat!(v, by: a)
    end
    assert(q.status(a, quest).all?(&:done), "two defeated: done")
  end

  # -- NPC behavior -------------------------------------------------------------------------------

  def test_cowards_flee_and_surrender_aggressors_attack_allies_help
    boot
    a = char
    coward = npc("arena:coward")
    @c.engage(a, coward)
    @rpg.set_resource(coward, :health, 15)
    @c.ai_think(coward)
    assert_includes %w[flee surrender], coward.fighter.current&.category, "a coward runs (or gives up)"
    wolf = npc("arena:wolf", room_id: "arena:lane1")
    b = char("Ben", room_id: "arena:lane2")
    @world.move_actor(b, @world.room("arena:lane1"), silent: true)
    @engine.events.publish(:actor_entered, actor: b, room: @world.room("arena:lane1"), from: nil, direction: nil)
    run_for(2)
    assert @c.hostile?(wolf, b), "an aggressive NPC attacks who comes into view"
    s1 = npc
    s2 = npc
    c = char("Cid")
    @c.engage(c, s1)
    assert @c.hostile?(s2, c), "its kind comes to its aid"
  end

  def test_berserkers_never_flee
    boot
    a = char
    wolf = npc("arena:wolf")
    @c.engage(a, wolf)
    @rpg.set_resource(wolf, :health, 1)
    @c.configure_behavior_for_test(wolf, "berserk") if @c.respond_to?(:configure_behavior_for_test)
    wolf["combat_behavior"] = "berserk"
    @c.ai_think(wolf)
    refute_equal "flee", wolf.fighter.current&.category
  end

  # -- environment, rules, hooks ---------------------------------------------------------------

  def test_darkness_and_weather_hinder
    boot
    lit = room
    @t += 10
    base = @c.env_penalty(lit)
    dark = @world.room("arena:lane1")
    dark.set_attr("lighting", 0)
    @t += 10
    assert_operator @c.env_penalty(dark), :>, base, "darkness"
  end

  def test_no_quitting_mid_fight
    boot
    a = char
    @c.engage(a, npc)
    ev = @engine.events.publish(:before_quit, character: a, session: nil)
    assert ev.cancelled?
    assert_match(/middle of a fight/, ev.cancel_reason)
    assert @c.keep_linkdead?(a), "a link-dead fighter stays in the world"
  end

  def test_hooks_cannot_break_numbers
    pack("evil", <<~RUBY)
      combat_formula(:accuracy) { |_c, _ctx, _api| Float::NAN }
      combat_formula(:damage) { |comps, _ctx, _api| comps.each { |c| c["raw"] = 1e30 } }
    RUBY
    boot(PACKS + %w[evil])
    att = npc
    d = npc("arena:dummy")
    e = hit(att, d)
    assert(e["chances"].values.grep(Numeric).all? { |v| v.finite? && v.between?(0, 1) })
    assert_operator e["final"].to_f, :<=, @c.policy("max_damage")
  end

  def test_recursive_combat_events_are_bounded
    fixed
    # A careless handler that strikes again on every hit.
    @engine.events.subscribe(:combat_attack_connected) do |e|
      @c.strike(e[:act], e[:outcome].defender) if e[:outcome].defender.world && @c.alive?(e[:outcome].defender)
    end
    att = npc
    d = npc("arena:dummy")
    @rpg.set_resource(d, :health, 60)
    hit(att, d)
    assert_operator @engine.events.suppressed_count, :>=, 1, "the event bus cut the loop"
  end
end
