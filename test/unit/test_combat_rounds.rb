# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../combat_support"
require_relative "../advancement_support"

# Round-based combat (1.0.35, Combat::Rounds; docs/COMBAT.md#rounds-1035):
# a combat mode in which everyone acts on the same beat and an action takes
# whole rounds. Exact, on a virtual clock, with chance turned off.
class TestCombatRounds < Minitest::Test
  include CombatSupport

  FakeSession = AdvancementSupport::FakeSession

  PACK = <<~RUBY
    combat_policy default_mode: "rounds", random: 0, pvp: true, crit: { enabled: false }, accuracy: { base: 5, min: 0.99, max: 1 },
                  defense: { dodge: { base: -9 }, block: { base: -9 }, parry: { base: -9 }, auto: [] }
    combat_state :hushed, duration: 6, restricts: %w[special]
    combat_state :braced, name: "Braced"
    combat_action :rocket, name: "Rocket Strike", category: :special, kind: :attack, uses: :none, cooldown: 12, costs: { energy: 10 },
                  damage: [{ type: "blunt", base: [20, 20] }], preparation_rounds: 1,
                  messages: { preparation: "%{attacker} heave%{s} a launcher onto %{own} shoulder, aiming toward %{target}.",
                              execution: "Locked and loaded, %{attacker} fire%{s}.", interruption: "%{attacker} lose%{s} the shot." }
    combat_action :nova, name: "Nova", category: :special, kind: :attack, uses: :none, cooldown: 30, pay: :preparation, costs: { energy: 10 },
                  damage: [{ type: "fire", base: [30, 30] }], preparation_rounds: 2, recovery_rounds: 2,
                  stages: { preparation: { state: :braced } }
    combat_action :jab, name: "Jab", category: :special, kind: :attack, uses: :none, cooldown: 4, damage: [{ type: "blunt", base: [5, 5] }]
    combat_action :poke, name: "Poke", category: :special, kind: :attack, uses: :none, cooldown: 5, damage: [{ type: "blunt", base: [5, 5] }]
    combat_action :rooted, name: "Rooted Shot", category: :special, kind: :attack, uses: :none, movement: :hold, preparation_rounds: 2,
                  damage: [{ type: "blunt", base: [5, 5] }]
    combat_action :lob, name: "Lob", category: :special, kind: :attack, uses: :none, on_lost: :miss, movement: :free, cooldown: 10, preparation_rounds: 1,
                  damage: [{ type: "blunt", base: [5, 5] }], costs: { energy: 4 }
    combat_action :steady, name: "Steady", category: :special, kind: :attack, uses: :none, preparation_rounds: 2, interrupted_by: %w[stun],
                  damage: [{ type: "blunt", base: [5, 5] }]
  RUBY

  def fight(extra = "", config: {})
    pack("rnd", PACK + extra)
    boot(PACKS + %w[rnd], config)
    @a = char("Aria", stats: { "speed" => 20, "reflexes" => 20 })
    @b = char("Brom", stats: { "speed" => 20, "reflexes" => 20 })
    [@a, @b].each { |c| @rpg.set_resource(c, :energy, 100) }
    @blows = []
    @engine.events.subscribe(:combat_damage_applied) { |e| @blows << [@t.round(2), e[:act].actor.name, e[:act].defn.id] }
    @done = []
    @engine.events.subscribe(:combat_action_completed) { |e| @done << [@t.round(2), e[:act].defn.id] }
    @c.engage(@a, @b)
    [@a, @b].each { |c| @c.hold(c) }
  end

  def act(who, id, target = (who.equal?(@a) ? @b : @a), **kw) = @c.act(who, id, target: target, **kw)
  def energy(e) = @rpg.resource_value(e, :energy).to_f

  # -- timing ------------------------------------------------------------------------------------

  def test_a_two_round_attack_prepares_then_strikes
    fight
    before = hp(@b)
    act(@a, "rocket")
    run_until(0.1)
    assert_equal "preparing", @c.action_stage(@a.fighter.current)
    assert_equal({ stage: "preparing", left: 1, of: 1 }, @c.stage_rounds(@a.fighter.current))
    run_until(1.99)
    assert_equal before, hp(@b), "preparing hurts nobody"
    assert_empty @done
    run_until(2.0)
    assert_operator hp(@b), :<, before, "it strikes as its execution begins"
    assert_equal "executing", @c.action_stage(@a.fighter.current), "and holds its round"
    assert_operator @a.fighter.current.recover_end, :==, 4.0
    run_until(4.0)
    assert_equal [[4.0, "rocket"]], @done
    said = @a.heard.join("\n")
    assert_match(/You heave a launcher onto your shoulder, aiming toward .+\./, said)
    assert_match(/^PREPARATION\nYou heave .+\n(?:.*\n)*?EXECUTION\nLocked and loaded, you fire\.\n.*, dealing \d+ blunt damage/, said, "told by its stages")
    refute_match(/RECOVERY/, said, "it has none of its own")
    assert_match(/Locked and loaded, you fire\./, said)
    assert_match(/Aria heaves a launcher onto their shoulder|.+ heaves a launcher/, @b.heard.join("\n"), "whoever it is aimed at sees it coming")
    assert_equal 1, said.scan("heave a launcher").size
  end

  def test_everyone_acts_on_the_same_beat
    fight
    run_until(0.7)
    act(@a, "jab")
    run_until(1.5)
    act(@b, "poke")
    run_until(2.0)
    assert_equal [[2.0, "Aria", "jab"], [2.0, "Brom", "poke"]], @blows.sort_by { |x| x[1] }
    assert_equal 2, @c.round_number(@a.fighter.engagement)
  end

  # Just after a beat still counts as on it (a creature answers at once).
  def test_a_moment_after_the_beat_is_still_the_beat
    fight
    run_until(2.2)
    act(@a, "jab")
    run_until(2.21)
    assert_equal 1, @blows.size
    run_until(2.3)
    act(@b, "poke")
    run_until(3.9)
    assert_equal 1, @blows.size
    run_until(4.0)
    assert_equal 2, @blows.size
  end

  def test_two_who_fell_each_other_both_fall
    fight
    @rpg.set_resource(@a, :health, 1)
    @rpg.set_resource(@b, :health, 1)
    act(@a, "jab")
    act(@b, "jab")
    run_until(0.1)
    assert_equal 2, @blows.size, "simultaneous"
    refute @c.alive?(@a)
    refute @c.alive?(@b)
  end

  def test_recovery_and_no_way_round_it
    fight
    act(@a, "nova")
    run_until(4.5)
    assert_equal 1, @blows.size
    run_until(6.1)
    assert_equal "recovering", @c.action_stage(@a.fighter.current)
    assert_equal 2, @c.stage_rounds(@a.fighter.current)[:left]
    act(@a, "jab")
    run_until(9.9)
    assert_equal 1, @blows.size, "another technique waits for the recovery"
    run_until(10.0)
    assert_equal [10.0, "Aria", "jab"], @blows.last
  end

  # Different techniques, none cooling down: still one a round.
  def test_techniques_cannot_be_spammed_past_the_rounds
    fight
    40.times do |i|
      %w[jab poke lob].each { |id| act(@a, id) rescue nil } # rubocop:disable Style/RescueModifier
      run_until((i + 1) * 0.5)
    end
    @blows.group_by { |t, _, _| (t / 2).floor }.each_value { |l| assert_equal 1, l.size, "one action a round: #{@blows}" }
  end

  def test_cooldowns_run_from_the_execution
    fight
    act(@a, "rocket")
    run_until(1.0)
    assert_equal 0.0, @c.cooldown_left(@a, @c.action_def("rocket"))
    run_until(2.0)
    assert_in_delta 11.9, @c.cooldown_left(@a, @c.action_def("rocket")), 0.01
    run_until(11.0)
    assert_raises(ValidationError) { act(@a, "rocket") }
    run_until(13.5)
    act(@a, "rocket") # (ready by the beat it begins on, six rounds later)
    assert_in_delta 14.0, @a.fighter.current.data[:begins], 0.01
  end

  # -- the queue ---------------------------------------------------------------------------------------

  def test_one_action_may_wait_its_turn
    fight
    act(@a, "rocket")
    act(@a, "jab")
    assert_equal %w[Jab], @a.fighter.queue.map(&:name)
    act(@a, "poke")
    assert_equal %w[Poke], @a.fighter.queue.map(&:name), "a new choice takes its place"
    assert_match(/Next: Poke \(instead of Jab\)/, @a.heard.join("\n"))
    e = assert_raises(ValidationError) { act(@a, "poke") }
    assert_match(/already next/, e.message)
    e = assert_raises(ValidationError) { act(@a, "rocket") }
    assert_match(/already under way/, e.message)
    run_until(4.0)
    assert_equal %w[rocket poke], @blows.map(&:last)
  end

  def test_the_queue_can_refuse_instead
    fight("combat_mode :strict, rounds: true, queue_full: :refuse, auto_attack: false\ncombat_policy default_mode: \"strict\"\n")
    act(@a, "rocket")
    act(@a, "jab")
    assert_raises(ValidationError) { act(@a, "poke") }
    assert_equal %w[Jab], @a.fighter.queue.map(&:name)
  end

  def test_a_queued_action_is_checked_again
    fight
    act(@a, "rocket")
    act(@a, "lob")
    @rpg.set_resource(@a, :energy, 10) # (the rocket's; nothing for the lob)
    run_until(6.0)
    assert_equal %w[rocket], @blows.map(&:last)
    assert_empty @a.fighter.queue
  end

  # The technique that ends a fight was used, whatever of its recovery the
  # end cut short; once.
  def test_what_ends_the_fight_counts_as_used
    fight
    @rpg.set_resource(@b, :health, 1)
    act(@a, "nova")
    run_until(12.0)
    refute @c.engaged?(@a), "over"
    assert_equal %w[nova], @done.map(&:last)
    assert_nil @a.fighter&.current
  end

  # A stumble over before the choice has its turn doesn't refuse it; what
  # would last does.
  def test_a_passing_state_does_not_refuse_the_next_choice
    fight
    act(@a, "jab")
    run_until(0.5)
    @c.set_state(@a, "hushed", duration: 1.0)
    act(@a, "lob")
    assert_equal %w[lob], @a.fighter.queue.map { |q| q.defn.id }
    run_until(4.5)
    assert_equal %w[jab lob], @blows.map(&:last)
    act(@a, "poke")
    @c.clear_queue(@a)
    @c.set_state(@a, "hushed", duration: 60)
    e = assert_raises(ValidationError) { act(@a, "poke") }
    assert_match(/while hushed/, e.message)
  end

  # What will be ready by its turn may be chosen now; what won't, not; and
  # breaking off what was under way brings nothing sooner.
  def test_a_cooldown_over_by_its_turn_does_not_refuse_the_choice
    fight
    act(@a, "poke") # (five seconds, from 0.0)
    run_until(2.0)
    act(@a, "attack")
    run_until(3.0)
    assert_match(/isn't ready yet/, assert_raises(ValidationError) { act(@a, "poke") }.message)
    run_until(4.0)
    act(@a, "attack")
    run_until(4.5)
    act(@a, "poke")
    run_until(6.5)
    assert_equal [0.0, 6.0], @blows.select { |_, _, id| id == "poke" }.map(&:first)

    run_until(8.0)
    act(@a, "nova") # (two rounds to prepare)
    run_until(8.1)
    act(@a, "poke") # (ready at 11.0)
    @c.withdraw_action(@a)
    run_until(10.9)
    assert_equal 2, @blows.count { |_, _, id| id == "poke" }, "not at 10.0"
  end

  # What can't be paid for costs nobody a round.
  def test_an_unaffordable_choice_takes_no_round
    fight
    act(@a, "jab")
    act(@a, "lob")
    @rpg.set_resource(@a, :energy, 0)
    f = @a.fighter
    f.auto = true
    run_until(4.0)
    assert_equal [[0.0, "jab"], [2.0, "attack"], [4.0, "attack"]], @blows.map { |t, _, id| [t, id] }
  end

  def test_the_commands
    fight
    run = lambda do |line|
      s = FakeSession.new(@a, "player")
      @engine.dispatcher.dispatch(s, line)
      ANSI.strip(s.lines.join("\n"))
    end
    run.("perform rocket strike brom")
    run.("queue jab brom")
    assert_match(/Now: Rocket Strike\. Next: Jab\./, run.("queue list"))
    st = run.("combat")
    assert_match(/Round: 1 \(2 seconds each\)/, st)
    assert_match(/Action: Rocket Strike at .+ \(preparing, 1 round to go\)/, st)
    assert_match(/Next: Jab/, st)
    assert_match(/Reactions: .*dodge.* \(1 left this round\)/, st)
    assert_match(/think better of Jab/, run.("queue clear"))
    assert_match(/break off your Rocket Strike/, run.("cancel action"))
    assert_nil @a.fighter.current
    run_until(6.0)
    assert_empty @blows
    assert_equal 100.0, energy(@a), "nothing was paid yet"
    assert_match(/aren't preparing anything/, run.("cancel action"))
    act(@a, "rocket")
    run_until(8.5)
    assert_match(/too late/, run.("cancel action"))
  end

  # -- what it costs --------------------------------------------------------------------------------------

  def test_paid_at_the_execution_or_as_the_preparation_begins
    fight
    act(@a, "rocket")
    run_until(1.0)
    assert_equal 100.0, energy(@a), "set aside, not spent"
    @c.interrupt(@a, source: "stun")
    assert_equal 100.0, energy(@a)
    act(@b, "nova")
    run_until(3.0)
    assert_equal 90.0, energy(@b), "paid as it began"
    @c.interrupt(@b, source: "stun")
    assert_equal 90.0, energy(@b), "and gone with it"
    run_until(10.0)
    assert_empty @blows
    assert_empty @done, "an interrupted action completes nothing"
    assert_equal 0.0, @c.cooldown_left(@a, @c.action_def("rocket"))
    assert_operator energy(@b), :<=, 100.0
  end

  def test_what_an_interruption_never_does
    fight
    seen = []
    %i[combat_action_completed combat_action_performed combat_damage_applied combat_action_interrupted].each { |n| @engine.events.subscribe(n) { |_| seen << n } }
    act(@a, "nova")
    run_until(3.0)
    assert @c.has_state?(@a, "braced"), "a state for as long as it is prepared"
    @c.set_state(@a, "stunned")
    assert_nil @a.fighter.current
    refute @c.has_state?(@a, "braced")
    run_until(12.0)
    assert_equal %i[combat_action_interrupted], seen
    assert_match(/is interrupted/, @a.heard.join("\n"))
  end

  def test_silence_breaks_what_it_forbids_and_only_that
    fight
    act(@a, "rocket")
    run_until(0.5)
    @c.set_state(@a, "hushed")
    assert_nil @a.fighter.current
    assert_match(/You lose the shot\./, @a.heard.join("\n"), "in the action's own words")
    act(@b, "steady")
    run_until(3.0)
    refute @c.interrupt(@b, source: "stagger"), "only a stun breaks this one"
    assert @c.interrupt(@b, source: "stun")
  end

  def test_a_blow_does_not_break_a_preparation_by_itself
    fight
    act(@a, "nova")
    run_until(1.0)
    act(@b, "jab")
    run_until(4.0)
    assert_includes @blows.map(&:last), "nova"
  end

  def test_durability_and_energy_control_hold_on_but_never_surely
    fight
    d = @c.rounds_def(@a.fighter.engagement)
    a = act(@a, "nova")
    low = @c.interruption_resistance(a, d)
    set_stat(@a, "energy_control", 1000)
    high = @c.interruption_resistance(a, d)
    assert_operator high, :>, low
    assert_operator high, :<=, 0.4
  end

  # -- moving, weapons, reach -------------------------------------------------------------------------------

  def test_walking_loses_a_prepared_attack
    fight
    act(@a, "rocket")
    run_until(1.0)
    @world.move_actor(@a, @world.room(@a.room.exits.values.first.to), direction: "away")
    assert_nil @a.fighter&.current
    assert_match(/You move, and lose your Rocket Strike\./, @a.heard.join("\n"))
    run_until(4.0)
    assert_empty @blows
  end

  def test_held_in_place
    fight
    act(@a, "rooted")
    run_until(0.5)
    s = FakeSession.new(@a, "player")
    way = @a.room.exits.keys.first.to_s
    @engine.dispatcher.dispatch(s, way)
    assert_match(/Not while you prepare Rooted Shot/, ANSI.strip(s.lines.join("\n")))
    assert_equal room, @a.room
  end

  def test_a_target_gone_when_it_comes
    fight
    act(@a, "rocket")
    run_until(1.0)
    dest = @world.room(@b.room.exits.values.first.to)
    @world.move_actor(@b, dest, direction: "away")
    run_until(3.0)
    assert_empty @blows
    assert_equal 100.0, energy(@a), "cancelled: nothing spent"
    @world.place_character(@b, @a.room)
    @c.engage(@a, @b)
    act(@a, "lob")
    run_until(4.5)
    @world.move_actor(@b, dest, direction: "away")
    run_until(8.0)
    assert_empty @blows
    assert_match(/Lob strikes nothing/, @a.heard.join("\n"))
    assert_operator energy(@a), :<, 100.0, "made at nothing: paid for"
    assert_operator @c.cooldown_left(@a, @c.action_def("lob")), :>, 0
  end

  def test_taking_the_weapon_away_loses_the_attack_with_it
    fight("combat_mode :rounds2, rounds: true, auto_attack: false, weapons: { sword: { slash: [1, 1, 0] } }\ncombat_policy default_mode: \"rounds2\"\n")
    sword = @world.spawn("armory:steel_sword", into: @a)
    @g.equip(@a, sword, force: true)
    act(@a, "attack")
    run_until(1.0)
    assert_equal "preparing", @c.action_stage(@a.fighter.current), "this weapon takes a round to bring to bear"
    @g.unequip(@a, sword)
    assert_nil @a.fighter.current
    run_until(5.0)
    assert_empty @blows
  end

  # -- reactions -----------------------------------------------------------------------------------------------

  def test_reactions_are_beside_the_rounds_paid_for_and_counted
    fight
    act(@b, "rocket")
    act(@a, "nova")
    run_until(0.5)
    st = sta(@a)
    act(@a, "dodge")
    run_until(0.6)
    assert_operator sta(@a), :<, st, "it costs"
    assert_equal "Nova", @a.fighter.current.name, "what one prepares goes on"
    e = assert_raises(ValidationError) { act(@a, "dodge") }
    assert_match(/already reacted this round/, e.message)
    assert_equal "dodge", @a.fighter.reaction[:kind], "ready for the next beat"
    assert_operator @a.fighter.reaction[:until], :>, 2.0
    run_until(2.5)
    act(@a, "dodge")
    set_stat(@a, "reflexes", 80)
    run_until(4.1)
    act(@a, "dodge")
    act(@a, "dodge") # (Reflexes: one more, no more than that)
    assert_raises(ValidationError) { act(@a, "dodge") }
  end

  def test_no_reaction_while_recovering
    fight
    act(@a, "nova")
    run_until(6.5)
    e = assert_raises(ValidationError) { act(@a, "dodge") }
    assert_match(/can't react while recovering/, e.message)
  end

  def test_a_chosen_reaction_is_better_against_what_is_seen_coming
    chance = lambda do |reacted|
      @t = 0.0
      fight("combat_policy defense: { dodge: { base: 0.3 } }\n")
      act(@b, "rocket", @a)
      act(@a, "dodge") if reacted
      out = nil
      @engine.events.subscribe(:combat_attack_connected) { |x| out ||= x[:outcome].chances[:defense] }
      @engine.events.subscribe(:combat_attack_missed) { |x| out ||= x[:outcome].chances[:defense] }
      run_until(2.1)
      @engine.shutdown!
      out
    end
    calm = chance.(false)
    chosen = chance.(true)
    assert_in_delta calm + 0.3, chosen, 0.02, "twice the bonus against a prepared attack"
  end

  # -- statistics ---------------------------------------------------------------------------------------------------

  def test_statistics_shorten_stages_within_bounds
    fight
    set_stat(@a, "energy_control", 1000)
    set_stat(@a, "speed", 1000)
    act(@a, "nova")
    assert_equal [1, 1, 1], @a.fighter.current.data[:timing][:rounds], "one round less, never none"
    act(@b, "rocket")
    set_stat(@b, "energy_control", 1000)
    assert_equal [1, 1, 0], @b.fighter.current.data[:timing][:rounds]
  end

  # A fast weapon and a slow one keep their worth per second.
  def test_damage_keeps_its_worth
    fight
    secs = 2.0
    { "attack" => {} }.each_key do |id|
      a = Combat::Act.new(id: "x", seq: 0, defn: @c.action_def(id), actor: @a, declared: 0)
      a.profile = { "class" => "x" }
      classic = @c.classic_timing(a)
      t = @c.timing(a)
      was = classic[:exec] + classic[:recovery] + 0.1
      assert_in_delta secs / was, t[:tempo], 0.001
    end
    a = Combat::Act.new(id: "y", seq: 0, defn: @c.action_def("rocket"), actor: @a, declared: 0)
    assert_operator @c.timing(a)[:tempo], :<, 2.0, "a cooldown's worth is not multiplied"
    assert_operator @c.timing(a)[:tempo], :>, 1.0
  end

  # -- telling ----------------------------------------------------------------------------------------------------------

  def test_round_headings_once_and_never_for_nothing
    fight
    act(@a, "jab")
    act(@b, "jab")
    run_until(9.0)
    act(@a, "poke")
    run_until(10.5)
    heads = @a.heard.join("\n").scan(/ROUND (\d+)/).flatten
    assert_equal %w[1 5 6], heads, "a round nothing happens in says nothing"
    assert_match(/ROUND 5 ─+\nNext: Poke\./, ANSI.strip(@a.heard.join("\n")), "(1.0.36) what is chosen between beats is heard")
    @a.heard.clear
    s = FakeSession.new(@a, "player")
    @engine.dispatcher.dispatch(s, "combat rounds off")
    act(@a, "jab")
    run_until(12.5)
    refute_match(/ROUND/, @a.heard.join("\n"))
  end

  def test_gmcp_says_the_round_and_the_stage
    fight
    act(@a, "nova")
    act(@a, "jab")
    run_until(2.5)
    p = @c.combat_payload(@a)
    assert_equal 2, p["round"]
    assert_equal 2.0, p["round_seconds"]
    assert_equal ["Nova", "preparing", 1, [2, 1, 2]], p["action"].values_at("name", "stage", "rounds_left", "rounds")
    assert_equal ["Jab"], p["queue"]
    assert_includes p["reactions"], "Dodge"
    refute_match(/Nova/, JSON.generate(@c.combat_payload(@b)), "a foe's action is told in words, not in one's own data")
    @c.interrupt(@a, source: "stun")
    assert_equal({ "name" => "Nova", "result" => "interrupted" }, @c.combat_payload(@a)["last_action"])
  end

  # -- when a fight changes under it --------------------------------------------------------------------------------------

  def test_fights_that_join_share_one_beat
    fight
    c = char("Cara", stats: { "speed" => 20, "reflexes" => 20 })
    d = char("Dov", stats: { "speed" => 20, "reflexes" => 20 })
    run_until(0.9)
    @c.engage(c, d)
    [c, d].each { |x| @c.hold(x) }
    @c.act(c, "jab", target: d)
    run_until(1.0)
    @c.engage(c, @a)
    assert_equal 1, [@a, @b, c, d].map { |x| x.fighter.engagement }.uniq.size
    run_until(3.5)
    [@a, @b, c, d].each { |x| @c.act(x, "poke", target: x.equal?(@a) ? @b : @a) }
    before = @blows.size
    run_until(5.4)
    assert_equal 4, @blows.size - before
    assert_equal 1, @blows.drop(before).map(&:first).uniq.size, "all on one beat: #{@blows.drop(before)}"
  end

  # Whoever loses their connection finishes what they chose, attacks no more
  # by themselves, and fights on in the same rounds when they are back.
  def test_a_lost_connection_keeps_the_rounds
    fight
    [@a, @b].each { |c| c.fighter.auto = true; @c.kick_auto(c) }
    act(@a, "rocket")
    run_until(0.5)
    @engine.events.publish(:character_linkdead, character: @a)
    run_until(4.0)
    assert_includes @done.map(&:last), "rocket"
    @blows.clear
    run_until(12.0)
    assert_empty @blows.select { |_, who, _| who == @a.name }, "nothing by themselves while away"
    refute_empty @blows, "the other fights on"
    assert_same @a.fighter.engagement, @b.fighter.engagement
    @engine.events.publish(:character_reconnect, character: @a)
    run_until(18.0)
    mine = @blows.select { |_, who, _| who == @a.name }
    refute_empty mine
    mine.each { |t, *| assert_in_delta 0, t % 2, 0.26, "on the beat" }
  end

  def test_leaving_ends_and_defeat_cancel_cleanly
    fight
    act(@a, "rocket")
    act(@b, "rocket")
    run_until(1.0)
    @c.leave(@a, reason: :left)
    run_until(6.0)
    assert_empty @blows
    assert_equal [100.0, 100.0], [energy(@a), energy(@b)]
    assert_nil @a.fighter.current
    assert_empty @done
  end

  def test_a_server_may_set_the_pace
    fight("", config: { "combat" => { "round_seconds" => 3, "reactions" => false } })
    act(@a, "rocket")
    run_until(2.9)
    assert_empty @blows
    run_until(3.0)
    assert_equal 1, @blows.size
    assert_empty @c.available_reactions(@a)
  end

  def test_other_modes_are_as_they_were
    fight("combat_policy default_mode: \"hybrid\"\n")
    refute @c.rounds?(@a.fighter.engagement)
    act(@a, "jab")
    run_until(1.5)
    assert_operator @blows.first.first, :<, 1.0
    assert_nil @c.combat_payload(@a)["round"]
    assert_equal 1.0, @c.tempo_of(@a.fighter.current)
    refute_match(/ROUND/, @a.heard.join("\n"))
  end

  def test_ordinary_attacks_go_on_by_themselves_one_a_round
    pack("rnd", PACK)
    boot(PACKS + %w[rnd])
    a = char("Aria", stats: { "speed" => 20 })
    n = npc
    times = []
    @engine.events.subscribe(:combat_action_completed) { |e| times << [e[:act].actor.equal?(a) ? :me : :it, @t.round(2)] }
    @c.engage(a, n)
    @c.kick_auto(a)
    run_until(20.5)
    %i[me it].each do |who|
      mine = times.select { |w, _| w == who }.map(&:last)
      assert_operator mine.size, :>=, 4, "#{who} #{times}"
      mine.each { |t| assert_in_delta 0, t % 2.0, 1e-6 }
      assert_equal mine.uniq, mine, "#{who}: never two in a round"
    end
  end
end
