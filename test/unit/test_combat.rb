# frozen_string_literal: true

require "test_helper"
require_relative "../combat_support"

# Universal Combat and Projectile System (0.14.0), unit level: the engine
# booted with the default packs, time driven by a virtual clock (the same
# Timeline the live game drives from the scheduler).
class TestCombat < Minitest::Test
  include YamiMUD
  include TestSupport

  include CombatSupport

  # -- definitions and dormancy ---------------------------------------------------------

  def test_definitions_load_from_the_pack_and_are_content
    boot
    assert @c.enabled?
    assert_empty @c.defs.problems
    assert_equal %w[hybrid automatic manual turn_based realtime rounds], @c.defs.ids(:mode)
    assert_equal "hybrid", @c.policy("default_mode"), "hybrid is the reference mode"
    assert @c.defs.action("attack") && @c.defs.projectile("arrow") && @c.defs.anatomy("humanoid")
    refute @c.policy("pvp"), "no PvP unless a game allows it"
    assert_equal "player_defeat", @c.policy("death")["player"]
    refute @c.defs.death("player_defeat")["permanent"], "permanent death is never the default"
  end

  def test_dormant_without_a_pack_and_invalid_definitions_are_refused
    boot(%w[example rpg resources equipment])
    refute @c.enabled?
    @engine.shutdown!
    pack("bad", "combat_action :bad, kind: :attack, damage: [{ type: 'fire', base: [9, 2] }]\n")
    boot(PACKS + %w[bad])
    assert_nil @c.defs.action("bad"), "a pack with an invalid definition is refused whole"
    problems = @c.check_records({ "combat_policy" => { "default" => { "random" => "x" } } })
    assert(problems.any? { |p| p.include?("random must be a number") })
    problems = @c.check_records({ "combat_action" => { "zap" => { "kind" => "attack", "damage" => [{ "type" => "fire", "base" => [9, 2] }] } } })
    assert(problems.any? { |p| p.include?("min above max") })
  end

  # -- personal combat (controller and combatant the same entity) ------------------------

  def test_personal_combat_engagement_and_automatic_attacks
    boot
    a = char
    wield(a, "armory:steel_sword")
    %i[strength speed reflexes].each { |x| set_stat(a, x, 30) }
    s = npc("arena:wolf") # aggressive: fights to the end
    st0 = sta(a)
    eng = @c.engage(a, s)
    assert_equal eng, @c.engagement_of(s), "one engagement for both"
    assert @c.hostile?(a, s)
    assert_equal s, a.fighter.target
    assert_equal a, s.fighter.target, "the attacked fights back"
    run_for(5)
    assert_operator @c.stats[:strikes], :>=, 4, "both attack on their own (hybrid: automatic basic attacks)"
    a_act = @c.history(a).find { |e| e["combatant"] == a.id }
    assert_equal a.id, a_act["controller"], "personal combat: controller and combatant are the same"
    assert_operator sta(a), :<, st0, "attacks cost the attacker stamina"
    assert_operator hp(s), :<, 50
    run_for(120)
    refute s.world, "the NPC fell (and its corpse remains)"
    assert(room.contents.any? { |x| x.is_a?(Item) && x.flag?("corpse") })
    assert_nil @c.engagement_of(a), "the engagement ended with no one left to fight"
  end

  def test_the_engagement_tracks_participants_and_ends_cleanly
    boot
    a = char
    b = npc
    d = npc("arena:dummy")
    eng = @c.engage(a, b)
    @c.engage(d, a) # someone else joins
    assert_equal 3, eng.size
    assert_equal [b, d].map(&:id).sort, @c.opponents(a).map(&:id).sort
    assert eng.seed.positive? || eng.seed.zero?
    @c.leave(b, reason: :left)
    refute eng.member?(b)
    @world.destroy(d)
    assert @c.engagement_of(a).nil? || @c.opponents(a).empty?, "a destroyed entity leaves combat (no stale references)"
    assert_raises(ValidationError) { @c.act(a, "attack", target: d) }
  end

  def test_invalid_targets_are_refused
    boot
    a = char
    assert_raises(ValidationError) { @c.engage(a, a) }
    medic = @world.room("arena:infirmary").contents.find { |x| x.is_a?(Mobile) }
    assert medic
    err = assert_raises(ValidationError) { @c.engage(a, medic) }
    assert_match(/can't be attacked|safe/i, err.message)
    b = char("Bram")
    err = assert_raises(ValidationError) { @c.engage(a, b) }
    assert_match(/players/, err.message, "no PvP outside PvP areas")
  end

  # -- modes ------------------------------------------------------------------------------

  def test_manual_mode_does_nothing_on_its_own_and_automatic_defends_by_itself
    boot
    a = char
    s = npc
    eng = @c.engage(a, s)
    @c.set_mode(eng, "manual")
    run_for(5)
    assert_empty(@c.history(a).select { |e| e["combatant"] == a.id }, "manual: no attack unless chosen")
    refute_empty(@c.history(a).select { |e| e["combatant"] == s.id }, "the NPC's controller (its AI) still decides")
    @c.act(a, "attack", target: s)
    run_for(3)
    assert_equal 1, @c.history(a).count { |e| e["combatant"] == a.id }, "exactly the one chosen"
    @c.set_mode(eng, "automatic")
    a.fighter.stance = nil
    run_for(10)
    defended = @c.history(a, 50).select { |e| e["target"] == a.id && e["defense"] }
    refute_empty defended, "automatic mode defends without a stance"
  end

  def test_turn_based_mode_alternates_by_initiative
    boot
    a = char
    s = npc
    eng = @c.engage(a, s)
    @c.set_mode(eng, "turn_based")
    first = @c.current_turn(eng)
    assert [a, s].include?(first)
    other = first.equal?(a) ? s : a
    @c.act(first, "attack", target: other)
    err = assert_raises(ValidationError) { 5.times { @c.act(other, "attack", target: first) } }
    assert_match(/already doing/, err.message, "the other waits: its action is queued until its turn")
    run_for(1)
    order = @c.history(a, 20).map { |e| e["combatant"] }
    assert_equal [first.id, other.id], order.first(2), "turns alternate"
  end

  def test_realtime_and_hybrid_share_the_resolution_pipeline
    boot
    a = char
    s = npc("arena:dummy")
    eng = @c.engage(a, s)
    @c.set_mode(eng, "realtime")
    @c.act(a, "attack", target: s)
    run_for(3)
    e1 = @c.history(a).last
    @c.set_mode(eng, "hybrid")
    run_for(3)
    e2 = @c.history(a).select { |e| e["combatant"] == a.id }.last
    common = %w[action contact detected chances timing seed]
    assert_equal common, common & e1.keys
    assert_equal common, common & e2.keys
  end

  # -- timing, queues, flooding, interruption, refunds ---------------------------------------

  def test_speed_scales_execution_and_reflexes_scale_reaction
    boot
    slow = char("Slow")
    fast = char("Fast")
    set_stat(slow, :speed, 5)
    set_stat(fast, :speed, 80)
    set_stat(slow, :reflexes, 5)
    set_stat(fast, :reflexes, 80)
    assert_operator @c.speed_factor(fast), :<, @c.speed_factor(slow)
    assert_operator @c.reaction_time(fast), :<, @c.reaction_time(slow)
    set_stat(fast, :speed, 5)
    assert_operator @c.reaction_time(fast), :<, @c.reaction_time(slow), "reaction is Reflexes, independent of Speed"
    assert_in_delta @c.speed_factor(fast), @c.speed_factor(slow), 1e-9, "execution is Speed, independent of Reflexes"
  end

  def test_command_spam_cannot_bypass_timing_or_queues
    boot
    a = char
    s = npc("arena:dummy")
    @c.engage(a, s)
    errors = 0
    20.times do
      @c.act(a, "attack", target: s)
    rescue ValidationError
      errors += 1
    end
    assert_operator errors, :>=, 16, "at most one running and a few queued; the rest refused"
    assert_operator a.fighter.queue.size, :<=, @c.policy("queue")
    started = @c.stats[:started]
    run_for(0.05)
    assert_equal started, @c.stats[:started], "queued actions wait for the current one"
  end

  # (1.1.2) Several of one action queued in advance: only the first one goes,
  # the cooldown it begins holds for the rest.
  def test_queued_actions_cannot_skip_their_cooldown
    pack("cool", "combat_action :zap, name: 'Zap', category: :special, kind: :attack, uses: :none, cooldown: 20, " \
                 "damage: [{ type: 'fire', base: [1, 1] }]\n")
    boot(PACKS + %w[cool])
    a = char
    s = npc("arena:dummy")
    @c.engage(a, s)
    a.fighter.auto = false
    done = []
    @engine.events.subscribe(:combat_action_completed) { |e| done << @t if e[:act].defn.id == "zap" }
    3.times { @c.act(a, "zap", target: s) }
    run_for(15)
    assert_equal 1, done.size
    run_for(8)
    @c.act(a, "zap", target: s)
    run_for(2)
    assert_equal 2, done.size, "ready again once it is over"
  end

  def test_interrupting_preparation_releases_reserved_resources
    boot
    a = char
    s = npc("arena:dummy")
    @c.engage(a, s)
    a.fighter.auto = false
    st0 = sta(a)
    act = @c.act(a, "heavy", target: s)
    assert_equal "preparing", act.phase
    assert_equal st0, sta(a), "set aside, not yet spent"
    assert @c.interrupt(a)
    assert act.cancelled
    assert_equal st0, sta(a), "an interrupted preparation spends nothing"
    assert_nil a.fighter.current
  end

  def test_cooldowns_survive_logging_out
    boot
    a = char
    s = npc("arena:dummy")
    @c.engage(a, s)
    a.fighter.auto = false
    @c.act(a, "heavy", target: s)
    run_for(5)
    saved = JSON.parse(JSON.generate(a.to_h))
    assert saved.dig("combat", "cd", "heavy"), "saved with the character"
    a2 = Character.from_h(saved)
    @t -= 3.5 # (the wall clock is what counts: 0.5 s left of the 4 s cooldown since the action ended)
    assert_operator @c.cooldown_left(a2, @c.defs.action("heavy")), :>, 0
  end

  def test_simultaneous_blows_can_fell_both_fighters
    fixed
    a = npc
    b = npc
    @rpg.set_resource(a, :health, 1)
    @rpg.set_resource(b, :health, 1)
    @c.engage(a, b)
    a.fighter.auto = b.fighter.auto = false
    @c.act(a, "attack", target: b)
    @c.act(b, "attack", target: a)
    run_for(5)
    refute a.world, "both fell in the same instant"
    refute b.world
    assert_equal 1, @c.stats[:simultaneous]
  end

  # -- statistic independence ---------------------------------------------------------------

  def test_perceiving_an_attack_does_not_mean_reacting_in_time
    fixed
    att = npc
    d = npc("arena:dummy")
    set_stat(d, :perception, 200)
    set_stat(d, :reflexes, 0)
    set_stat(d, :speed, 0)
    @c.engage(att, d)
    run_for(6)
    entries = @c.history(d, 20).select { |e| e["target"] == d.id }
    refute_empty entries
    assert(entries.all? { |e| e["detected"] }, "keen senses notice every attack")
    assert(entries.all? { |e| %w[too_slow failed].include?(e["defense_result"]) || e["defense_result"].nil? }, "but no time to react")
  end

  def test_no_single_statistic_guarantees_anything
    fixed
    a = npc
    d = npc
    %i[strength speed reflexes perception].each { |s| set_stat(a, s, 1000) }
    %i[strength speed reflexes perception].each { |s| set_stat(d, s, 1) }
    ctx = @c.context_for(Combat::Act.new(id: "x", seq: 1, defn: @c.defs.action("attack"), actor: a, declared: 0).tap do |x|
                           x.profile = @c.attack_profile(a, @c.defs.action("attack"))
                         end, d)
    hit = @c.hit_chance(ctx, nil)
    assert_operator hit, :<=, @c.policy("accuracy")["max"]
    assert_operator hit, :<, 1.0, "a huge statistic advantage still leaves a chance to miss"
  end

  # -- controllers and combatants -----------------------------------------------------------------

  # A machine with its own statistics, resources and a built-in weapon.
  def mech_pack
    pack("mech", <<~RUBY)
      combat_policy random: 0, crit: { enabled: false }
      combat_action :cannon, name: "Cannon", category: :basic_attack, kind: :attack, uses: :none, exec: 0.5, recovery: 0.5,
                             damage: [{ type: "blunt", base: [10, 10], stat: { strength: 1.0 } }], costs: { stamina: 5 }
    RUBY
    boot(PACKS + %w[mech])
  end

  def mech_setup
    mech_pack
    pilot = char("Pilot")
    m = machine(stats: { "strength" => 20, "durability" => 20, "reflexes" => 20, "speed" => 20, "perception" => 20 })
    @c.control(pilot, m)
    [pilot, m]
  end

  def test_a_controller_operates_a_separate_combatant
    pilot, m = mech_setup
    assert Combat::Combatant.valid?(m), "a machine is a combatant by capability, not class"
    refute m.is_a?(Character) || m.is_a?(Mobile)
    assert_equal m, @c.combatant_of(pilot)
    assert_equal pilot, @c.controller_of(m)
    d = npc("arena:dummy")
    @c.engage(pilot, d)
    assert @c.hostile?(m, d), "the combatant engages, not the pilot"
    refute @c.engaged?(pilot)
    pilot_hp = hp(pilot)
    pilot_sta = sta(pilot)
    m_sta = sta(m)
    a = @c.act(pilot, "cannon", target: d)
    assert_equal m, a.actor
    assert_equal pilot, a.controller
    run_for(2)
    e = @c.history(m).find { |x| x["combatant"] == m.id }
    assert_equal pilot.id, e["controller"]
    assert_equal m.id, e["combatant"]
    assert_operator sta(m), :<, m_sta, "the machine pays its own costs"
    assert_equal pilot_sta, sta(pilot), "not the pilot"
    assert_equal pilot_hp, hp(pilot)
  end

  def test_controller_statistics_never_become_the_combatants
    pilot, m = mech_setup
    d = npc("arena:dummy")
    @c.engage(pilot, d)
    m.fighter.auto = false
    d.fighter.stance = nil # (no defense: the blow lands, so its damage is known)
    @c.act(pilot, "cannon", target: d)
    run_for(2)
    own = -> { @c.history(m, 50).reverse.find { |e| e["combatant"] == m.id && e["raw"] } }
    base = own.()["raw"]
    refute_nil base, "the cannon hit"
    set_stat(pilot, :strength, 900)
    set_stat(pilot, :durability, 900)
    @c.act(pilot, "cannon", target: d)
    run_for(2)
    assert_equal base, own.()["raw"], "pilot Strength does not increase mechanical damage"
    # Durability: the machine's mitigation is its own.
    hits = []
    att = npc
    @c.engage(att, m)
    att.fighter.auto = false
    2.times do |i|
      set_stat(pilot, :durability, i.zero? ? 1 : 900)
      before = hp(m)
      @c.act(att, "attack", target: m)
      run_for(3)
      hits << (before - hp(m))
    end
    assert_equal hits[0], hits[1], "pilot Durability does not protect the machine"
  end

  def test_controller_reflexes_count_only_where_a_policy_says_so
    pilot, m = mech_setup
    set_stat(pilot, :reflexes, 900)
    side = Combat::Side.new(m, pilot)
    plain = @c.reaction_time(side)
    assert_in_delta @c.reaction_time(Combat::Side.new(m, m)), plain, 1e-9, "by default the machine's own reflexes"
    @engine.shutdown!
    pack("pilots", "combat_policy timing: { reaction_stats: { 'controller.reflexes' => 1.0 } }\n")
    boot(PACKS + %w[mech pilots])
    pilot = char("Pilot")
    m = machine(stats: { "reflexes" => 20 })
    set_stat(pilot, :reflexes, 900)
    @c.control(pilot, m)
    assert_operator @c.reaction_time(Combat::Side.new(m, pilot)), :<, plain, "with the policy, the pilot's reflexes"
  end

  def test_damage_lands_on_the_combatant_not_its_controller
    pilot, m = mech_setup
    att = npc
    @c.engage(att, m)
    @c.fighter(m).stance = nil # (no defense: every blow lands)
    before_p = hp(pilot)
    before_m = hp(m)
    run_for(6)
    assert_operator hp(m), :<, before_m
    assert_equal before_p, hp(pilot), "the pilot is untouched (occupant damage is for a vehicle system to decide)"
  end

  def test_switching_controllers_leaves_the_combatant_unchanged
    pilot, m = mech_setup
    other = char("Other")
    wield(pilot, "armory:steel_sword") # +2 strength for its wielder
    snapshot = %i[strength speed durability reflexes perception].to_h { |s| [s, @rpg.value(m, s)] }
    @c.release_control(pilot)
    @c.control(other, m)
    assert_equal snapshot, %i[strength speed durability reflexes perception].to_h { |s| [s, @rpg.value(m, s)] }
    assert_equal other, @c.controller_of(m)
    assert_equal 12, @rpg.value(pilot, :strength), "equipment modifiers stay with their wearer"
    assert_equal 20, @rpg.value(m, :strength), "and never leak to the machine"
    assert_raises(ValidationError) { @c.act(pilot, "cannon", as: m) }
  end
end
