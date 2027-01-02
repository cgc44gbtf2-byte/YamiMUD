# frozen_string_literal: true

require_relative "../triggers_support"

# Reloading only a pack's conditions, triggers or timers while the game runs.
class TestSelectiveReload < Minitest::Test
  include TriggersSupport

  V1 = <<~RUBY
    condition(:dry) { set :when, "not state:flooded" }
    trigger(:splash) { set :on, "after_enter"; set :target, "room:t:b"; set :if, "condition:dry"; set :do, ["message Dust."] }
    timer(:tide) { set :target, "room:t:b"; set :every, 300; set :do, ["message The tide turns."] }
    command("swim", help: "swim") { |ctx| ctx.reply("v1") }
    on(:tide_test) { |e| e[:seen] << 1 }
  RUBY

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(ROOT, "content"), @root)
    write(V1)
    boot(packs: PACKS + %w[tides])
    @ann = player
  end

  def write(text)
    dir = File.join(@root, "content", "tides")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "pack.rb"), text)
  end

  def go = type(@ann, "east").tap { type(@ann, "west") }
  def owner = @owner ||= player("Ada", @c, role: "owner")
  def heard = [].tap { |l| @engine.events.publish(:tide_test, seen: l) }

  def test_triggers_alone
    assert_includes go, "Dust."
    at = @timers.entries.values.first["at"]
    write(V1.sub("Dust.", "Salt.").sub('ctx.reply("v1")', 'ctx.reply("v2")').sub("every, 300", "every, 60").sub("<< 1", "<< 2"))
    assert_includes type(owner, "reload tides triggers"), "1 changed (trigger:splash)"
    assert_includes go, "Salt."
    assert_equal "v1", type(@ann, "swim"), "commands stay"
    assert_equal [1], heard, "and hooks, once each"
    assert_equal at, @timers.entries.values.first["at"]
    assert_includes type(owner, "reload tides undo"), "the definitions from before are back"
    assert_includes go, "Dust."
    assert_includes type(owner, "reload tides undo"), "Reload failed"
  end

  def test_timers_and_conditions
    write(V1.sub("every, 300", "every, 60").sub('"not state:flooded"', '"state:flooded"'))
    type(owner, "reload tides timers conditions")
    assert_equal 1, @timers.entries.size
    assert_operator @timers.entries.values.first["at"] - @timers.now, :<=, 61
    refute_includes go, "Dust."
    write(V1.gsub(/^timer.*\n/, ""))
    type(owner, "reload tides timers")
    assert_empty @timers.entries, "a timer whose definition is gone ends"
    assert_empty @engine.scheduler.tasks_for(@timers)
  end

  def test_what_is_wrong_changes_nothing
    write(V1.sub('"condition:dry"', '"condtion:dry"').sub("Dust.", "Salt."))
    out = type(owner, "reload tides triggers")
    assert_includes out, "Reload failed; the previous version is still active"
    assert_includes out, "did you mean condition?"
    assert_includes go, "Dust."
    write(V1.sub("trigger(:splash)", "raise 'no'; trigger(:splash)"))
    assert_includes type(owner, "reload tides triggers"), "Reload failed"
    assert_includes go, "Dust."
    @t.define_singleton_method(:rebuild!) { singleton_class.send(:remove_method, :rebuild!) && raise(IOError, "half way") }
    write(V1.sub("Dust.", "Salt."))
    assert_includes type(owner, "reload tides triggers"), "from before are back"
    assert_includes go, "Dust."
  end

  def test_check_shows_and_changes_nothing
    write(V1.sub("Dust.", "Salt.").sub('command("swim"', 'command("dive"').sub("timer(:tide)", "timer(:ebb)"))
    out = type(owner, "reload tides check")
    ["1 new (timer:ebb)", "1 gone (timer:tide)", "1 changed (trigger:splash)", "1 new (dive)", "1 gone (swim)", "Nothing has been changed."].each { |w| assert_includes out, w }
    assert_includes go, "Dust."
    assert_equal "v1", type(@ann, "swim")
  end

  def test_a_full_reload_leaves_nothing_of_the_old_behind
    subs = @engine.events.all_subscriptions.size
    tasks = @engine.scheduler.size
    5.times { type(owner, "reload tides") }
    assert_equal subs, @engine.events.all_subscriptions.size
    assert_equal tasks, @engine.scheduler.size
    assert_equal [1], heard
    assert_equal 1, @timers.entries.size
    write(V1.gsub(/^(?:trigger|timer|on).*\n/, ""))
    type(owner, "reload tides")
    assert_empty @timers.entries
    assert_empty heard
    assert_equal subs - 1 - 1 - 1, @engine.events.all_subscriptions.size, "its hook, and what triggers and timers listened to"
  end

  def test_only_an_owner_may
    assert_equal "Huh?", type(@ann, "reload tides")
    assert_match(/Huh|not permitted/, type(player("Bob", @a, role: "admin"), "reload tides triggers"))
  end

  # (found in 1.3.0: a full reload read the saved file again, and forgot what
  # had happened since it was written)
  def test_a_full_reload_keeps_weather_and_conditions_not_yet_saved
    @engine.environment.set_condition("room:t:b", "flooded", 3.0, seconds: 600)
    @engine.loader.reload("tides")
    assert_equal 3.0, @engine.dynamics.intensity("room:t:b", "flooded")
  end
end
