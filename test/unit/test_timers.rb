# frozen_string_literal: true

require_relative "../triggers_support"

# Timers that outlive the server (docs/TIMERS.md).
class TestTimers < Minitest::Test
  include TriggersSupport

  def live = @timers.entries
  def one = live.values.first
  def fired(id) = live.values.find { |e| e["id"].end_with?(id) }&.fetch("n", 0)

  # The server goes down and comes back `seconds` later.
  def down_for(seconds, how: :shutdown)
    case how
    when :shutdown then @engine.shutdown!
    when :hotboot, :crash
      # (the new process finds what was saved last, not what a shutdown saves)
      @timers.closing!("hotboot") if how == :hotboot
      @engine.save_all!
      copy = tmpdir
      FileUtils.cp_r(Dir.children(@root).map { |f| File.join(@root, f) }, copy)
      @engine.shutdown!
      @root = copy
    end
    MovedClock.ahead += seconds
    @engine = nil
    boot
    %w[a b c].each { |k| instance_variable_set("@#{k}", @world.room("t:#{k}")) }
    @engine.scheduler.run_due
  end

  def left(e = one) = (e["left"] || (e["at"] - @timers.now)).round

  # -- running -----------------------------------------------------------------------------------

  def test_again_and_again
    boot
    timer("drip", "target" => "room:a", "every" => 60, "do" => "message Drip.")
    ann = player
    assert_equal 1, live.size
    later(59)
    assert_equal 0, one["n"]
    later(2)
    assert_includes ann.session.text, "Drip."
    5.times { later(60) }
    assert_equal 6, one["n"]
    assert_equal 1, live.size
    assert_equal 1, @engine.scheduler.tasks_for(@timers).size
  end

  def test_once_is_once
    boot
    timer("boom", "target" => "room:a", "after" => 30, "do" => "message Boom.")
    ann = player
    later(31)
    assert_equal 1, ann.session.lines.grep(/Boom/).size
    later(1000)
    3.times { @engine.world_definitions_changed }
    later(1000)
    assert_equal 1, ann.session.lines.grep(/Boom/).size
    down_for(10)
    ann = player("Ann", @a)
    later(1000)
    assert_empty ann.session.lines.grep(/Boom/), "not again after a restart"
  end

  def test_so_many_times
    boot
    timer("toll", "target" => "room:a", "every" => 10, "times" => 3, "do" => "message Toll.")
    ann = player
    8.times { later(10) }
    assert_equal 3, ann.session.lines.grep(/Toll/).size
  end

  def test_on_everything_of_a_kind_and_gone_with_it
    boot
    timer("grow", "target" => "item:plant", "every" => 100, "do" => "message $o grows a little.")
    p1 = item("plant")
    p2 = item("plant", into: @b)
    assert_equal 2, live.size, "each plant has its own"
    assert_equal [p1.id, p2.id].sort, live.values.map { |e| e["owner"] }.sort
    @world.destroy(p1)
    assert_equal 1, live.size
    assert_equal 1, @engine.scheduler.tasks_for(@timers).size
    assert_empty @timers.orphans
    later(101)
    assert_equal 1, one["n"]
  end

  def test_started_by_a_trigger_stopped_held_and_let_go
    boot
    timer("seal", "target" => "room:b", "after" => 120, "start" => "manual", "do" => ["open a/east", "message The seal opens."])
    trigger("trip", "on" => "after_enter", "target" => "room:b", "do" => ["close a/east", "start seal"])
    trigger("calm", "on" => "examine", "target" => "item:panel", "do" => "stop seal")
    trigger("hold", "on" => "examine", "target" => "item:brake", "do" => "pause seal")
    trigger("go", "on" => "examine", "target" => "item:release", "do" => "resume seal")
    [@a.get_exit("east"), @b.get_exit("west")].each { |x| x.set_flag("door") }
    %w[panel brake release].each { |k| item(k, into: @b) }
    assert_empty live
    ann = player
    type(ann, "east")
    assert @a.get_exit("east").closed?
    assert @timers.running?("seal", @b)
    later(60)
    type(ann, "examine brake")
    refute @timers.running?("seal", @b)
    later(500)
    assert @a.get_exit("east").closed?, "it stands still while it is held"
    type(ann, "examine release")
    later(59)
    assert @a.get_exit("east").closed?
    later(5)
    refute @a.get_exit("east").closed?
    assert_includes ann.session.text, "The seal opens."
    assert_empty live
    type(ann, "west") && type(ann, "east")
    assert_equal 1, live.size
    type(ann, "examine panel")
    assert_empty live
  end

  def test_if_it_is_not_so_it_waits_for_the_next_time
    boot
    timer("pump", "target" => "room:a", "every" => 60, "if" => "state:powered", "do" => "message The pump turns over.")
    ann = player
    later(61)
    refute_includes ann.session.text, "pump"
    @engine.environment.set_condition("room:t:a", "powered")
    later(60)
    assert_includes ann.session.text, "The pump turns over."
  end

  def test_triggers_hear_of_it
    boot
    timer("fuse", "target" => "room:a", "after" => 10)
    trigger("after", "on" => "expire", "target" => "room:a", "match" => { "timer" => "fuse" }, "do" => "message It is done.")
    ann = player
    later(11)
    assert_includes ann.session.text, "It is done."
  end

  # -- definitions change -----------------------------------------------------------------------------

  def test_never_two_of_one
    boot
    timer("tick", "target" => "room:a", "every" => 60, "do" => "message Tick.")
    at = one["at"]
    5.times { @engine.world_definitions_changed }
    @engine.content_changed
    @timers.start
    assert_equal 1, live.size
    assert_equal at, one["at"], "and it keeps its time"
    assert_equal 1, @engine.scheduler.tasks_for(@timers).size
    ann = player
    later(61)
    assert_equal 1, ann.session.lines.grep(/Tick/).size
  end

  def test_a_definition_taken_away_or_moved
    boot
    timer("tick", "target" => "room:a", "every" => 600, "do" => "message Tick.")
    record("timer", "tick", "target" => "room:b", "every" => 600, "do" => "message Tick.")
    assert_equal ["t:tick@room:t:b"], live.keys
    record("timer", "tick", "target" => "room:b", "every" => 20, "do" => "message Tick.")
    assert_operator left, :<=, 20, "quicker now than when it was started"
    record("timer", "tick", "target" => "room:b", "every" => 20, "do" => "message Tick.", "enabled" => false)
    assert_empty live
    @area.records["timer"].delete("tick")
    @engine.world_definitions_changed
    assert_empty live
    assert_empty @engine.scheduler.tasks_for(@timers)
  end

  # -- the server was down ---------------------------------------------------------------------------------

  def test_resume_goes_on_with_what_was_left
    boot
    timer("field", "target" => "room:a", "after" => 100, "do" => "message The field falls.")
    later(0)
    down_for(5000)
    assert_in_delta 100, left, 3
    ann = player("Ann", @a)
    later(101)
    assert_includes ann.session.text, "The field falls."
  end

  def test_pause_waits_until_it_is_let_go
    boot
    timer("field", "target" => "room:a", "after" => 100, "downtime" => "pause", "do" => "message The field falls.")
    down_for(5000)
    assert_nil one["at"]
    assert_in_delta 100, one["left"], 3
    later(1000)
    assert_equal 1, live.size
    assert @timers.resume_timer("field")
    later(101)
    assert one["done"]
  end

  def test_skip_leaves_out_what_came_due
    boot
    timer("bell", "target" => "room:a", "every" => 60, "downtime" => "skip", "do" => "message Bell.")
    down_for(1000)
    assert left.between?(0, 60), left.to_s
    assert_equal 0, one["n"]
    later(61)
    assert_equal 1, one["n"]
  end

  def test_catch_up_has_an_end
    boot
    timer("ore", "target" => "room:a", "every" => 60, "downtime" => "catch_up", "catch_up" => 4, "do" => "message Ore.")
    down_for(60 * 60 * 24 * 30)
    12.times { later(1) }
    assert_equal 4, one["n"], "four, not forty thousand"
    assert_operator left, :>, 30
  end

  def test_catch_up_does_only_what_was_due
    boot
    timer("ore", "target" => "room:a", "every" => 60, "downtime" => "catch_up", "catch_up" => 10, "do" => "message Ore.")
    down_for(150)
    12.times { later(1) }
    assert_equal 2, one["n"]
  end

  def test_a_hot_reboot_is_no_interruption
    boot
    %w[resume pause skip catch_up].each { |d| timer("x#{d}", "target" => "room:a", "every" => 300, "downtime" => d, "do" => "message #{d}") }
    down_for(2, how: :hotboot)
    assert_equal 4, live.size
    live.each_value do |e|
      assert e["at"], e.inspect
      assert_in_delta 298, left(e), 3, e["id"]
    end
    assert_equal 4, @engine.scheduler.tasks_for(@timers).size
  end

  def test_a_crash_counts_from_the_last_sign_of_life
    boot
    timer("field", "target" => "room:a", "after" => 1000, "do" => "message x")
    down_for(5000, how: :crash)
    assert_in_delta 1000, left, 5
  end

  def test_things_and_their_timers_come_back_together
    boot
    timer("grow", "target" => "item:plant", "every" => 100, "do" => "message grows")
    item("plant")
    save!
    down_for(50)
    assert_equal 1, live.size
    assert @world.find(one["owner"]), "the same plant"
  end

  # -- mistakes ---------------------------------------------------------------------------------------------------

  def test_what_is_refused
    { { "target" => "room:a", "do" => "message x" } => /every .* or after/, { "target" => "room:a", "every" => 1, "do" => "message x" } => /5 seconds/,
      { "target" => "room:a", "every" => 5, "after" => 5 } => /every .* or after/, { "target" => "room:a", "after" => 5, "times" => 2 } => /times is for every/,
      { "target" => "room:a", "every" => 10, "downtime" => "hurry" } => /downtime is/, { "every" => 10 } => /target: what it is on/,
      { "target" => "exit:a/east", "every" => 10 } => /a timer is on one of/, { "target" => "room:a", "every" => 10, "do" => "pay 5" } => /gives nobody anything/,
      { "target" => "room:a", "every" => 10, "catch_up" => 999 } => /1 to 24/, { "target" => "room:a", "every" => 10, "start" => "soon" } => /auto or manual/ }.each do |data, msg|
      assert_match msg, assert_raises(ValidationError, data.inspect) { Timers.check(data, area: "t") }.message
    end
  end

  def test_an_error_in_one_does_not_stop_it_or_the_others
    boot
    timer("bad", "target" => "room:a", "every" => 60, "do" => "state item:x on") rescue nil # rubocop:disable Style/RescueModifier
    timer("gone", "target" => "room:a", "every" => 60, "do" => "open b/west")
    @b.remove_exit("west")
    timer("good", "target" => "room:a", "every" => 60, "do" => "message Good.")
    ann = player
    3.times { later(61) }
    assert_equal 3, ann.session.lines.grep(/Good/).size
    assert_equal 3, fired("gone")
  end

  # -- with somebody who is away ---------------------------------------------------------------------

  def gone!(c)
    c.session = nil
    @engine.remove_character(c, "leaves.")
    300.times { c.world ? (sleep 0.01) && @engine.completions.drain && later(0.05) : break }
    assert_nil c.world
  end

  def test_what_somebody_takes_along_waits_for_them
    boot
    timer("glow", "target" => "item:t:lamp", "every" => 100, "do" => ["message It glows."])
    ann = player
    lamp = item("lamp", into: ann)
    later(40)
    gone!(ann)
    later(5000)
    assert_equal 1, live.size
    assert_in_delta 60, one["left"], 3, "its clock stood still"
    assert_empty @timers.orphans, "that is no orphan"
    refute @timers.resume_timer("t:glow", owner: lamp.id), "and nobody can start it there"
    back = @engine.players.load("Ann")
    @world.place_character(back, @a)
    back.session = FakeSession.new(back, "player")
    @engine.events.publish(:character_login, character: back, session: back.session)
    assert_in_delta 60, left, 3
    later(61)
    assert_equal 1, fired("glow")
    assert_equal 1, live.size, "one clock, not two"
    # given away and destroyed: that is the end of it
    @world.destroy(back.items.first)
    assert_empty live
  end

  def test_a_thing_not_seen_for_half_a_year_is_given_up
    boot
    timer("glow", "target" => "item:t:lamp", "every" => 100, "do" => ["message It glows."])
    ann = player
    item("lamp", into: ann)
    gone!(ann)
    down_for(100 * 86_400)
    assert_equal 1, live.size
    down_for(100 * 86_400)
    assert_empty live
  end

  def test_an_npc_that_is_not_there_is_not_waited_for
    boot
    timer("yawn", "target" => "npc:t:rat", "every" => 100, "do" => ["message Yawn."])
    rat = npc("rat")
    @world.unregister(rat)
    later(101)
    assert_empty live
  end

  # -- from a pack ----------------------------------------------------------------------------------

  def test_packs_ask_start_and_stop
    boot
    timer("gate", "target" => "room:b", "after" => 60, "start" => "manual", "do" => ["message Clang."])
    api = @engine.api
    ann = player
    refute api.timer_running?("t:gate")
    api.start_timer("t:gate", seconds: 30)
    assert api.timer_running?("t:gate")
    assert_equal 30, left
    assert api.stop_timer("t:gate")
    refute api.timer_running?("t:gate")
    refute api.stop_timer("t:gate")
    assert_raises(ValidationError) { api.start_timer("t:none") }
    assert api.meets?(ann, "player and not fighting")
    refute api.meets?(ann, "here:t:rat")
    refute api.meets?(ann, "nonsense:1"), "what cannot be asked does not hold"
  end
end
