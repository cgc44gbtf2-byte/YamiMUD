# frozen_string_literal: true

require "test_helper"
require_relative "../combat_support"

# (1.0.26) What the engine gained for new players, in any game: near
# spellings, "what?" before a usage line, and practice targets.
class TestNewcomerEngine < Minitest::Test
  include CombatSupport

  def line(c, text, role: "player")
    out = []
    s = Struct.new(:character, :account, :out) do
      def send_line(t = "") = out << t
      def send_text(t) = out << t
      def role = account.role
    end.new(c, Struct.new(:role, :name).new(role, "a"), out)
    @engine.dispatcher.dispatch(s, text)
    ANSI.strip(out.join("\n"))
  end

  def test_distance
    d = Commands::Suggestions.method(:distance)
    assert_equal 0, d.("look", "look")
    assert_equal 1, d.("loko", "look"), "two letters swapped are one slip"
    assert_equal 2, d.("equpimnt", "equipment", 3)
    assert_nil d.("abc", "xyz", 1)
    assert_equal 3, d.("", "abc")
  end

  def test_a_near_command_is_named_and_never_run
    boot
    c = char
    n = c.room.id
    assert_match(/Unknown command\. Did you mean 'inventory'\?/, line(c, "invnetory"))
    assert_match(/Huh\? \(Type 'help'/, line(c, "xyzzyplugh"))
    assert_equal n, c.room.id
    line(c, "norht")
    assert_equal n, c.room.id, "an exit suggested is not walked"
  end

  def test_only_what_the_player_may_know_is_named
    boot
    c = char
    staff = @engine.commands.all.reject { |x| x.allowed?("player") }.map(&:name).select { |x| x.size > 5 }
    assert_operator staff.size, :>, 5
    staff.each { |w| refute_includes line(c, "#{w[0..-2]}#{w[-1] == 'q' ? 'w' : 'q'}"), "'#{w}'" }
    s = Commands::Suggestions.new(@engine)
    sword = @world.spawn("armory:steel_sword", into: c.room)
    assert_includes s.things(c), "sword"
    sword.define_singleton_method(:flag?) { |f| f.to_s == "hidden" }
    refute_includes s.things(c), "sword"
    ex = c.room.exits.values.first
    assert_includes s.exits(c), ex.direction
    ex.define_singleton_method(:hidden?) { true }
    @world.define_singleton_method(:exit_visible?) { |_r, x, _a| !x.equal?(ex) }
    refute_includes s.exits(c), ex.direction
  end

  def test_refusals_say_what_was_missing_and_what_is_near
    boot
    c = char
    @world.spawn("armory:steel_sword", into: c)
    assert_match(/\AWear what\?\nUsage: wear|\AWield what\?\nUsage: wield/, line(c, "wield"))
    assert_match(/Did you mean 'sword'\?/, line(c, "wield swrod"))
    assert_empty @g.worn_items(c)
  end

  def test_it_can_be_switched_off
    boot(PACKS, "game" => { "suggestions" => false })
    assert_match(/Huh\?/, line(char, "invnetory"))
    refute_match(/Did you mean/, line(char("Bo"), "wield swrod"))
  end

  def test_events_after_a_command
    boot
    c = char
    seen = []
    @engine.events.subscribe(:command_completed) { |e| seen << [:ok, e[:command], e[:args]] }
    @engine.events.subscribe(:command_failed) { |e| seen << [:no, e[:command], e[:message].to_s[0, 9]] }
    line(c, "inventory")
    line(c, "get nothingatall")
    assert_equal [:ok, "inventory", ""], seen[0]
    assert_equal :no, seen[1][0]
    assert_equal "get", seen[1][1]
  end

  def test_a_practice_target_is_struck_even_in_a_safe_room_and_gives_nothing
    boot
    c = char
    c.room.define_singleton_method(:flag?) { |f| f.to_s == "safe" || super(f) }
    plain = npc
    post = npc
    post["practice"] = true
    assert @c.practice_target?(post)
    refute @c.practice_target?(plain)
    assert @c.practice_withholds?(post, "skills")
    assert @c.restriction(c, plain), "a safe room is safe"
    assert_nil @c.restriction(c, post)
    post["practice"] = ["skills"]
    refute @c.practice_withholds?(post, "skills")
    assert @c.practice_withholds?(post, "records")
    assert @c.practice_withholds?(post, "bond")
    refute @c.practice_target?(c), "a character is never one"
    c["practice"] = true
    refute @c.practice_target?(c)
  end
end
