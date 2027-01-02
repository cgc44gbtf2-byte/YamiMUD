# frozen_string_literal: true

require_relative "../triggers_support"

# The commands trigger, timer and condition: everything a builder does with
# them in the game, and what a builder may not do.
class TestTriggerCommands < Minitest::Test
  include TriggersSupport

  def builder(name = "Bob", room = @a, areas: %w[t])
    areas.each { |a| @world.areas[a].add_builder(name.downcase) } if @world.areas["t"].respond_to?(:add_builder)
    @area.builders << name.downcase unless @area.builders.include?(name.downcase) || !areas.include?("t")
    player(name, room, role: "builder")
  end

  def test_a_trigger_from_nothing_to_running
    boot
    proto("coin")
    bob = builder
    out = type(bob, "trigger create bell after_enter room:b")
    assert_includes out, "Trigger bell is made in t"
    assert_includes out, "Not yet: do: what it does"
    assert_includes type(bob, "trigger add bell message A bell rings for $n."), "It is complete."
    assert_includes type(bob, "trigger add bell tell Ding."), "2. tell Ding."
    assert_includes type(bob, "trigger set bell if not flag:deaf"), "if = not flag:deaf"
    assert_includes type(bob, "trigger set bell priority 5"), "priority = 5"
    ann = player
    assert_includes type(ann, "east"), "A bell rings for Ann."
    out = type(bob, "trigger show bell")
    ["Trigger t:bell", "after_enter", "room:t:b", "if         not flag:deaf", "1. message A bell rings", "2. tell Ding.", "ran 1", "owner      bob"].each { |s| assert_includes out, s }
    assert_includes type(bob, "trigger drop bell 2"), "1. message"
    assert_includes type(bob, "trigger list all"), "t:bell"
    type(bob, "trigger off bell")
    type(ann, "west")
    refute_includes type(ann, "east"), "bell rings"
    assert_includes type(bob, "trigger show bell"), "switched off by bob"
    type(bob, "trigger on bell")
    type(ann, "west")
    assert_includes type(ann, "east"), "bell rings"
    type(bob, "trigger delete bell")
    assert_nil @t.find("bell")
  end

  def test_a_preview_and_what_it_says
    boot
    bob = builder
    type(bob, "trigger create gate before_enter room:b")
    type(bob, "trigger set gate require item:t:card or faction:guild>=50")
    out = type(bob, "trigger test gate")
    assert_match(/no\s+any of these/, out)
    assert_includes out, "a player would be told: You need"
    assert_includes out, "Nothing was changed."
    assert_includes type(bob, "condition test flag:x or not fighting"), "yes not:"
    assert_includes type(bob, "condition test (flag:x"), "')' is missing"
  end

  def test_match_is_easy_to_write
    boot
    bob = builder
    type(bob, "trigger create hum mechanism item:lever")
    assert_includes type(bob, "trigger set hum match state=on"), "match = state=on"
    assert_includes type(bob, "trigger set hum match colour=red"), "says state, from"
    assert_includes type(bob, "trigger set hum match none"), "match = (none)"
    assert_includes type(bob, "trigger set hum colour red"), "Its fields are"
  end

  def test_timers
    boot
    bob = builder
    assert_includes type(bob, "timer create drip every 60"), "Timer drip is made in t"
    type(bob, "timer add drip message Drip.")
    out = type(bob, "timer show drip")
    assert_includes out, "every 1m"
    assert_match(/next in (?:59s|1m 0s)/, out)
    assert_includes out, "its clock stood still"
    assert_includes type(bob, "timer pause drip"), "held"
    assert_includes type(bob, "timer list"), "1 held"
    assert_includes type(bob, "timer resume drip"), "goes on"
    assert_includes type(bob, "timer stop drip"), "ended"
    assert_includes type(bob, "timer start drip"), "started"
    later(61)
    assert_includes bob.session.text, "Drip."
    assert_includes type(bob, "timer set drip downtime maybe"), "downtime is resume, pause"
    type(bob, "timer delete drip")
    assert_empty @timers.entries
  end

  def test_conditions_with_a_name
    boot
    bob = builder
    assert_includes type(bob, "condition create trusted flag:sworn or faction:guild>=200"), "Use it as condition:t:trusted."
    type(bob, "condition set trusted message The guild does not know you.")
    assert_includes type(bob, "condition show trusted"), "says: The guild does not know you."
    assert_includes type(bob, "condition list"), "flag:sworn or faction:guild>=200"
    assert_includes type(bob, "condition kinds faction"), "faction:<faction>>=<n>"
    assert_equal "The guild does not know you.", @cond.refusal(@cond.ask("condition:t:trusted", actor: player))
  end

  # -- who may ------------------------------------------------------------------------------------------

  def test_players_do_not_have_them
    boot
    ann = player
    %w[trigger timer condition].each { |c| assert_equal "Huh?", type(ann, c) }
  end

  def test_a_builder_works_in_their_own_area_only
    boot
    @world.create_area("u", "Elsewhere")
    o = @world.create_room(@world.areas["u"], "o", "Outside")
    trigger("bell", "on" => "after_enter", "target" => "room:b", "do" => "tell x")
    timer("tick", "target" => "room:a", "every" => 60, "do" => "message x")
    eve = builder("Eve", o, areas: [])
    @world.areas["u"].builders << "eve"
    refute_includes type(eve, "trigger list all"), "t:bell"
    assert_includes type(eve, "trigger show t:bell"), "not in an area you build in"
    assert_includes type(eve, "trigger off t:bell"), "not in an area you build in"
    assert_includes type(eve, "trigger create t:x after_enter room:b"), "not a builder"
    assert_includes type(eve, "trigger delete t:bell"), "not a builder"
    assert_includes type(eve, "trigger set t:bell deny x"), "not a builder"
    assert_includes type(eve, "timer stop t:tick"), "not in an area you build in"
    assert_match(/not permitted/, type(eve, "trigger create global x after_enter world"))
    assert_match(/not permitted/, type(eve, "trigger trace all"))
    assert @t.on?(@t.find("t:bell"))
    # nor can they reach out of it
    type(eve, "trigger create far after_enter area")
    assert_includes type(eve, "trigger add far open t:a/east"), "outside the area u"
    assert_includes type(eve, "trigger set far target room:t:b"), "outside the area u"
  end

  # -- watching ---------------------------------------------------------------------------------------------

  def test_tracing_is_off_until_asked_for_and_ends_by_itself
    boot
    trigger("bell", "on" => "after_enter", "target" => "room:b", "if" => "flag:ringer", "do" => "message Ding.")
    refute @t.tracing?
    ann = player
    bob = builder
    assert_includes type(bob, "trigger trace bell 5"), "You are watching the trigger t:bell for 5 minutes"
    n = bob.session.lines.size
    type(ann, "east")
    ann.set_flag("ringer")
    type(ann, "west") && type(ann, "east")
    seen = bob.session.lines.drop(n).join("\n")
    assert_match(/t:bell \(after_enter\) at t:b by Ann: skipped if: /, seen)
    assert_match(/t:bell \(after_enter\) at t:b by Ann: ran .* ms/, seen)
    assert_includes type(bob, "trigger log"), "skipped"
    later(301)
    refute @t.tracing?, "over after five minutes"
  end

  def test_tracing_forgets_its_oldest_lines
    boot
    trigger("bell", "on" => "after_enter", "target" => "room:b", "do" => "message Ding.")
    bob = builder
    type(bob, "trigger trace here 60")
    type(bob, "trigger trace bell 60")
    assert_equal 1, @t.watches.size, "one each"
    ann = player
    250.times { @engine.events.publish(:actor_entered, actor: ann, room: @b, from: @a, direction: "east") }
    w = @t.watches.first
    assert_equal Triggers::Tracing::MAX_LINES, w.lines.size
    assert_equal 50, w.dropped
    assert_includes type(bob, "trigger trace stop"), "You stop watching"
    refute @t.tracing?
  end

  def test_the_lists_of_what_there_is
    boot
    bob = builder
    ev = type(bob, "trigger events")
    Triggers::Events::LIST.each_key { |e| assert_includes ev, e }
    ac = type(bob, "trigger actions")
    Triggers::Actions::LIST.each_value { |a| assert_includes ac, a.id }
    k = type(bob, "condition kinds")
    Conditions.all_kinds.each { |x| assert_includes k, x.id }
  end

  def test_drafts_and_validation
    boot
    bob = builder
    type(bob, "draft start t")
    type(bob, "trigger create later after_enter room:b")
    type(bob, "trigger add later message Later.")
    type(bob, "trigger add later open nowhere/north")
    assert_nil @t.find("later"), "not in the game before it is published"
    assert_includes type(bob, "draft validate"), "no exit t:nowhere/north"
    type(bob, "trigger drop later 2")
    type(bob, "draft publish")
    ann = player
    assert_includes type(ann, "east"), "Later."
  end
end
