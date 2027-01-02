# frozen_string_literal: true

require_relative "../test_helper"
require "bundled_support"

# Sitting, resting and sleeping without furniture (1.0.33).
class TestPosture < Minitest::Test
  include BundledSupport

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(ROOT, "content"), @root)
    @t = 0
    full_boot
    @me = prepare!(full_char("Restless"))
    @road = @world.room("sanctum:garden")
    @world.place_character(@me, @road)
    @sys = @engine.interactions
  end

  def teardown
    @engine&.shutdown!
    super
  end

  def run_line(c, line)
    s = FakeSession.new(c, "player")
    @engine.dispatcher.dispatch(s, line)
    ANSI.strip(s.lines.join("\n"))
  end

  def test_every_way_of_saying_it
    { "sit" => "You sit down.", "rest" => "You settle down to rest.", "sleep" => "You lie down and go to sleep." }.each do |cmd, said|
      ["", " down", " here", " on ground", " on the ground", " on floor", " on the floor", " ground"].each do |where|
        assert_includes run_line(@me, "#{cmd}#{where}"), said, "#{cmd}#{where}"
        assert_equal [nil, cmd], @sys.using(@me)
        assert_match(/You are already/, run_line(@me, cmd))
        assert_match(/stand up/, run_line(@me, "stand"))
      end
    end
    assert_match(/already standing/, run_line(@me, "stand"))
    run_line(@me, "sleep")
    assert_match(/You wake and stand up/, run_line(@me, "wake"))
    refute_match(/You sit/, run_line(@me, "sit on zeppelin"))
    assert_nil @sys.using(@me)
  end

  def test_others_see_it
    other = full_char("Watcher")
    @world.place_character(other, @road)
    assert_match(/Restless is here/, run_line(other, "look"))
    run_line(@me, "sleep")
    assert(other.heard.any? { |l| l.include?("lies down and goes to sleep") })
    assert_match(/Restless is asleep here/, run_line(other, "look"))
    run_line(@me, "rest")
    assert_match(/Restless is resting here/, run_line(other, "look"))
    run_line(@me, "stand")
    assert_match(/Restless is here/, run_line(other, "look"))
  end

  # Half of what furniture adds; all of it where there is a bed.
  def test_it_helps_recovery
    amount = lambda do |how, bed: false|
      run_line(@me, "stand")
      bed ? @road.set_flag("bed") : @road.clear_flag("bed")
      @rpg.set_resource(@me, :health, 10)
      run_line(@me, how) if how
      @t += 40
      got = @rpg.resource_value(@me, :health) - 10
      run_line(@me, "stand")
      got
    end
    up = amount.(nil)
    assert_operator up, :>, 0
    assert_in_delta 1.5, amount.("sit") / up, 0.05
    assert_in_delta 2.0, amount.("rest") / up, 0.05
    assert_in_delta 3.0, amount.("sleep") / up, 0.05
    assert_in_delta 5.0, amount.("sleep", bed: true) / up, 0.1
  end

  def test_walking_off_and_fighting_get_you_up
    run_line(@me, "rest")
    way = @road.exits.find { |_, e| @world.room(e.to) && !e.closed? && e.flags.empty? }.first
    @me.heard.clear
    run_line(@me, way.to_s)
    refute @me.room.equal?(@road), "walked #{way}"
    assert_nil @sys.using(@me)
    assert_includes @me.heard.join("\n"), "You get up."

    @world.place_character(@me, @road)
    foe = @world.spawn("arena:wolf", into: @road)
    run_line(@me, "sleep")
    @me.heard.clear
    @c.engage(foe, @me)
    assert_nil @sys.using(@me), "nobody fights asleep"
    assert_includes @me.heard.join("\n"), "You get to your feet."
    assert_match(/You can't rest in the middle of a fight/, run_line(@me, "rest"))
    assert_nil @sys.using(@me)
  end
end
