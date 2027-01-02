# frozen_string_literal: true

require_relative "../triggers_support"

# Triggers set up as data (docs/TRIGGERS.md).
class TestTriggers < Minitest::Test
  include TriggersSupport

  # -- before and after --------------------------------------------------------------------------

  def test_coming_in_and_going_out
    boot
    trigger("hello", "on" => "after_enter", "target" => "room:b", "do" => ["tell Warm air meets you.", "message $n comes in from the cold."])
    trigger("bye", "on" => "after_leave", "target" => "room:b", "do" => "message The door falls shut behind $n.")
    ann = player
    bea = player("Bea", @b)
    type(ann, "east")
    assert_equal @b, ann.room
    assert_includes ann.session.text, "Warm air meets you."
    assert_includes bea.session.text, "Ann comes in from the cold."
    refute_includes bea.session.text, "Warm air"
    type(ann, "west")
    assert_includes bea.session.text, "The door falls shut behind Ann."
    assert_equal 1, @t.find("hello").stats.fired
  end

  def test_before_may_refuse_with_a_reason_and_nothing_else_happens
    boot
    proto("card")
    t = trigger("gate", "on" => "before_enter", "target" => "room:b", "require" => "item:t:card or faction:guild>=50")
    trigger("bell", "on" => "after_enter", "target" => "room:b", "do" => "tell A bell rings.")
    ann = player
    out = type(ann, "east")
    assert_equal @a, ann.room
    assert_match(/\AYou need a card or standing 50 with guild/i, out)
    refute_includes out, "bell"
    assert_equal 1, t.stats.refused
    item("card", into: ann)
    assert_includes type(ann, "east"), "A bell rings."
    assert_equal @b, ann.room
  end

  def test_deny_has_its_own_words_and_if_narrows_it
    boot
    trigger("curfew", "on" => "before_leave", "target" => "room:a", "if" => "time:22-5", "deny" => "The sentry bars $n's way until morning.")
    ann = player
    @engine.environment.set_time("default", hour: 23)
    assert_includes type(ann, "east"), "The sentry bars Ann's way until morning."
    assert_equal @a, ann.room
    @engine.environment.set_time("default", hour: 12)
    type(ann, "east")
    assert_equal @b, ann.room
  end

  def test_what_comes_before_may_only_speak
    { { "on" => "before_enter", "target" => "room:b", "do" => "give t:coin" } => /may still be refused.*after_enter/,
      { "on" => "after_enter", "target" => "room:b", "require" => "flag:x", "do" => "tell x" } => /still be refused/,
      { "on" => "after_enter", "target" => "room:b" } => /do: what it does/,
      { "on" => "nonsense", "target" => "room:b", "do" => "tell x" } => /no event 'nonsense'/,
      { "on" => "after_enter", "target" => "room:b", "do" => "explode" } => /no action 'explode'/,
      { "on" => "after_enter", "target" => "room:b", "do" => "pay 50" } => /gives something each time/,
      { "on" => "after_enter", "target" => "room:b", "do" => "pay 50", "limit" => 1 } => nil,
      { "on" => "after_enter", "target" => "room:b", "do" => "tell x", "match" => { "colour" => "red" } } => /from, direction/,
      { "on" => "after_enter", "target" => "moon", "do" => "tell x" } => /not one of/,
      { "on" => "after_enter", "do" => "tell x" } => /target: what it is on/ }.each do |data, msg|
      if msg then assert_match(msg, assert_raises(ValidationError, data.inspect) { Triggers.check(data, area: "t") }.message)
      else assert Triggers.check(data, area: "t")
      end
    end
  end

  def test_actions_keep_their_form
    boot
    list = ["give t:gem 2", { "do" => "message", "text" => "Hm | no.", "to" => "others", "about" => "quest" }, "condition flooded 60", "start fuse", "open a/east"]
    record("trigger", "x", "on" => "after_enter", "target" => "room:b", "cooldown" => 100, "do" => list)
    kept = @area.records["trigger"]["x"]["do"]
    assert_equal ["give t:gem 2", "condition flooded 60", "start fuse", "open a/east"], kept.values_at(0, 2, 3, 4)
    assert_equal list[1], JSON.parse(kept[1])
    assert_equal kept, Records.check("trigger", { "do" => kept })["do"], "and again the same"
    assert_equal kept, Records.check("trigger", { "do" => kept.values_at(0, 2, 3, 4).join(" | ") })["do"].insert(1, kept[1]), "typed in one line"
    t = @t.find("x")
    assert_nil t.error
    assert_equal "t:a/east", t.actions.last["exit"]
  end

  # -- every sort of thing -------------------------------------------------------------------------------

  def test_exits_and_doors
    boot
    ex = @a.get_exit("east")
    %w[door closed].each { |f| ex.set_flag(f) }
    @b.get_exit("west").then { |x| %w[door closed].each { |f| x.set_flag(f) } }
    trigger("creak", "on" => "after_open", "target" => "exit:a/east", "match" => { "open" => true }, "do" => "message The hinges scream.")
    trigger("sealed", "on" => "before_open", "target" => "exit:a/east", "match" => { "do" => "open" }, "require" => "flag:strong", "deny" => "It will not budge.")
    trigger("through", "on" => "after_pass", "target" => "exit:a/east", "do" => "tell Dust falls from the lintel.")
    ann = player
    assert_includes type(ann, "open east"), "It will not budge."
    ann.set_flag("strong")
    assert_includes type(ann, "open east"), "The hinges scream."
    assert_includes type(ann, "east"), "Dust falls from the lintel."
  end

  def test_things
    boot
    trigger("read", "on" => "examine", "target" => "item:plaque", "do" => "tell The letters glow for a moment.")
    trigger("nope", "on" => "before_pickup", "target" => "item:plaque", "deny" => "It is bolted to the wall.")
    trigger("take", "on" => "pickup", "target" => "item:idol", "do" => ["message The floor trembles.", "signal alarm on"])
    trigger("put", "on" => "drop", "target" => "item:idol", "do" => "message The trembling stops.")
    trigger("ring", "on" => "signal", "target" => "area", "match" => { "name" => "alarm" }, "do" => "announce A horn sounds.")
    item("plaque")
    item("idol")
    ann = player
    bea = player("Bea", @c)
    assert_includes type(ann, "look plaque"), "The letters glow"
    assert_includes type(ann, "examine plaque"), "The letters glow"
    assert_includes type(ann, "get plaque"), "It is bolted to the wall."
    assert_includes type(ann, "get idol"), "The floor trembles."
    assert_includes bea.session.text, "A horn sounds.", "a signal set off another trigger, heard in the whole area"
    assert_includes type(ann, "drop idol"), "The trembling stops."
  end

  def test_mechanisms_and_their_states
    boot
    item("lever", mechanism: { "states" => %w[off on], "channel" => "gate", "listen" => { "open" => "on" },
                               "actions" => { "pull" => { "from" => ["off"], "to" => "on" }, "push" => { "from" => ["on"], "to" => "off" } } })
    trigger("hum", "on" => "mechanism", "target" => "item:lever", "match" => { "state" => "on" }, "do" => "message A hum rises.")
    trigger("use", "on" => "interact", "target" => "item:lever", "match" => { "verb" => "push" }, "do" => "message The hum dies.")
    trigger("stuck", "on" => "before_interact", "target" => "item:lever", "if" => "flag:weak", "deny" => "You are too weak.")
    trigger("remote", "on" => "after_enter", "target" => "room:b", "do" => "signal gate open")
    ann = player
    assert_includes type(ann, "pull lever"), "A hum rises."
    assert_includes type(ann, "push lever"), "The hum dies."
    ann.set_flag("weak")
    assert_includes type(ann, "pull lever"), "You are too weak."
    ann.clear_flag("weak")
    type(ann, "east")
    assert_equal "on", @engine.interactions.state_of(@a.items.first), "the signal reached the lever in the other room"
  end

  def test_people_quests_weather_and_time
    boot
    npc("clerk")
    trigger("greet", "on" => "talk", "target" => "npc:clerk", "do" => "tell The clerk looks up.")
    trigger("rain", "on" => "weather_change", "target" => "area", "match" => { "to" => "rain" }, "do" => "announce Drops hiss on the hot stones.")
    trigger("noon", "on" => "hour", "target" => "room:a", "match" => { "hour" => 12 }, "do" => "announce x")
    trigger("done", "on" => "quest_complete", "target" => "room:a", "match" => { "quest" => "errand" }, "do" => ["pay 5", "tell A coin for your trouble."])
    record("quest", "errand", { "name" => "Errand", "objectives" => "flag:done" })
    ann = player
    type(ann, "talk clerk")
    assert_includes ann.session.text, "The clerk looks up."
    @engine.events.publish(:weather_changed, scope: "area:t", from: "clear", to: "rain")
    assert_equal 1, @t.find("rain").stats.fired
    q = @engine.gameplay.quests
    q.accept(ann, q.get("errand"))
    ann.set_flag("done")
    q.complete(ann, q.get("errand"))
    assert_includes ann.session.text, "A coin for your trouble."
    assert_equal 5, ann.balance(@engine.economy.default_currency)
  end

  def test_an_area_hears_of_those_who_cross_its_border
    boot
    other = @world.create_area("u", "Elsewhere") if @world.respond_to?(:create_area)
    skip "no create_area" unless other
    o = @world.create_room(other, "o", "Outside")
    @world.link(@a, "north", o)
    @world.link(o, "south", @a)
    @world.geo_changed!
    trigger("border", "on" => "after_enter", "target" => "area", "do" => "tell You cross into the hills.")
    ann = player("Ann", o)
    type(ann, "south")
    assert_equal 1, @t.find("border").stats.fired
    type(ann, "east")
    type(ann, "west")
    assert_equal 1, @t.find("border").stats.fired, "steps inside the area are not coming in"
  end

  # -- order, limits, chance ------------------------------------------------------------------------------------

  def test_priority
    boot
    trigger("low", "on" => "after_enter", "target" => "room:b", "priority" => 1, "do" => "tell third")
    trigger("high", "on" => "after_enter", "target" => "room:b", "priority" => 50, "do" => "tell first")
    trigger("mid", "on" => "after_enter", "target" => "area", "priority" => 20, "do" => "tell second")
    trigger("mid2", "on" => "after_enter", "target" => "room:b", "priority" => 20, "do" => "tell second-b")
    ann = player("Ann", @a)
    # (an area's trigger hears only of those who come from outside)
    type(ann, "east")
    assert_equal %w[first second-b third], ann.session.lines.grep(/first|second|third/)
  end

  def test_limits_and_cooldowns
    boot
    trigger("gift", "on" => "after_enter", "target" => "room:b", "limit" => 1, "per" => "actor", "do" => ["pay 10", "tell A purse lies here."])
    trigger("echo", "on" => "after_enter", "target" => "room:b", "cooldown" => 100, "do" => "message Echo.")
    ann = player
    bea = player("Bea")
    3.times { type(ann, "east") && type(ann, "west") }
    assert_equal 10, ann.balance(@engine.economy.default_currency)
    assert_equal 1, @t.find("echo").stats.fired
    type(bea, "east")
    assert_equal 10, bea.balance(@engine.economy.default_currency), "each has their own"
    type(bea, "west")
    later(101)
    type(ann, "east")
    assert_equal 2, @t.find("echo").stats.fired
  end

  def test_limits_last_over_a_restart
    boot
    trigger("gift", "on" => "after_enter", "target" => "room:b", "limit" => 1, "per" => "actor", "do" => ["pay 10", "flag thanked"])
    ann = player
    type(ann, "east")
    @t.grant_pass(ann, "vault", 500)
    @t.switch(@t.find("gift"), false, by: "test")
    @engine.shutdown!
    boot
    t = @t.find("gift")
    refute @t.on?(t), "switched off stays off"
    @t.switch(t, true, by: "test")
    ann = player("Ann", @world.room("t:a"))
    @a = @world.room("t:a")
    type(ann, "east")
    assert_equal 0, t.stats.fired
    assert @t.pass?(ann, "vault")
    assert @cond.met?("pass:vault", actor: ann)
    later(600)
    refute @t.pass?(ann, "vault")
  end

  def test_what_was_counted_for_a_creature_goes_with_it
    boot
    proto("coin")
    trigger("first", "target" => "npc:t:rat", "on" => "examine", "limit" => 1, "per" => "entity", "do" => ["give t:coin 1"])
    ann = player
    runs = @t.instance_variable_get(:@runs)
    120.times do
      rat = npc("rat")
      2.times { type(ann, "examine rat") }
      assert_equal 1, runs.size
      @world.destroy(rat)
    end
    assert_empty runs, "nothing stays of those who are gone"
    assert_equal 120, ann.items.sum { |i| i.respond_to?(:count) && i.count.is_a?(Integer) ? i.count : 1 }
  end

  def test_a_trace_ends_with_its_reader
    boot
    root = player("Root", @a, role: "admin")
    20.times { type(root, "trigger trace all") }
    assert_equal 1, @t.watches.size
    waiting = @engine.scheduler.waiting.count { |t| t.label.to_s.include?("trigger trace") }
    assert_equal 1, waiting, "asked again and again, one task waits"
    root.session.define_singleton_method(:closed?) { true }
    trigger("hm", "target" => "room:b", "on" => "after_enter", "do" => ["message Hm."])
    type(player("Ann"), "east")
    refute @t.watches.any? { |w| w.until > @t.now }
    assert_nil @t.watch_of("root")
    refute @t.tracing?
  end

  def test_who_it_is_for
    boot
    trigger("players", "on" => "after_enter", "target" => "room:b", "do" => "message p")
    trigger("npcs", "on" => "after_enter", "target" => "room:b", "who" => "npcs", "do" => "message n")
    trigger("anyone", "on" => "after_enter", "target" => "room:b", "who" => "anyone", "do" => "message a")
    @world.move_actor(npc("dog"), @b, direction: "east")
    assert_equal [0, 1, 1], %w[players npcs anyone].map { |i| @t.find(i).stats.fired }
    @world.move_actor(player, @b, direction: "east")
    assert_equal [1, 1, 2], %w[players npcs anyone].map { |i| @t.find(i).stats.fired }
  end

  # -- all or nothing ------------------------------------------------------------------------------------------------

  def test_a_refused_exchange_leaves_everything_as_it_was
    boot
    proto("gem")
    proto("coupon")
    trigger("swap", "on" => "examine", "target" => "item:machine", "do" => ["take t:coupon 2", "give t:gem 1", "pay 5", "flag traded", "message The machine whirrs."])
    item("machine")
    ann = player
    item("coupon", into: ann)
    out = type(ann, "examine machine")
    assert_match(/You have no a coupon \(2 are needed\)|You have no coupon/i, out)
    assert_equal ["t:coupon"], ann.items.map(&:proto_id)
    refute ann.flag?("traded")
    refute_includes out, "whirrs"
    item("coupon", into: ann)
    out = type(ann, "examine machine")
    assert_includes out, "whirrs"
    assert_equal ["t:gem"], ann.items.map(&:proto_id)
    assert_equal 5, ann.balance(@engine.economy.default_currency)
  end

  def test_what_fails_half_way_is_put_back
    boot
    proto("gem")
    t = trigger("trap", "on" => "examine", "target" => "item:machine", "limit" => 1, "do" => ["give t:gem 2", "pay 5", "standing guild 20", "flag rich", "pass vip 60", "message Never said."])
    item("machine")
    ann = player
    ann.adjust_reputation("guild", 7)
    broken = true
    @engine.economy.define_singleton_method(:issue) { |**kw| broken ? raise(IOError, "disk on fire") : super(**kw) }
    # (the pay comes after the gems: they have to go again)
    Log.expect_swallowed(/trigger t:trap/) if Log.respond_to?(:expect_swallowed)
    out = type(ann, "examine machine")
    refute_includes out, "Never said"
    assert_empty ann.items
    refute ann.flag?("rich")
    refute @t.pass?(ann, "vip")
    assert_equal 7, ann.standing("guild")
    assert_equal 1, t.stats.errors
    assert_match(/disk on fire/, t.stats.last_error["text"])
    broken = false
    type(ann, "examine machine")
    assert_equal 2, ann.items.size, "the failed try did not use up the one time"
    assert_equal 1, t.stats.fired
  end

  def test_one_that_keeps_failing_is_switched_off
    boot
    t = trigger("bad", "on" => "after_enter", "target" => "room:b", "do" => "tell hello")
    Triggers::Actions.singleton_class.prepend(Module.new do
      def perform(list, run)
        raise "boom" if run.by == "t:bad" && Thread.current[:trigger_boom]

        super
      end
    end)
    ann = player
    Thread.current[:trigger_boom] = true
    6.times { type(ann, "east") && type(ann, "west") }
    refute @t.on?(t)
    assert_equal Triggers::System::BREAKER, t.stats.errors
    assert_match(/errors in a row/, @t.off_since(t)["by"])
  ensure
    Thread.current[:trigger_boom] = nil
  end

  # -- no end of it -------------------------------------------------------------------------------------------------------

  def test_triggers_that_set_each_other_off_come_to_an_end
    boot
    trigger("ping", "on" => "signal", "target" => "area", "match" => { "name" => "ping" }, "do" => "signal pong")
    trigger("pong", "on" => "signal", "target" => "area", "match" => { "name" => "pong" }, "do" => "signal ping")
    trigger("self", "on" => "signal", "target" => "area", "match" => { "name" => "self" }, "do" => "signal self")
    trigger("start", "on" => "after_enter", "target" => "room:b", "do" => ["signal ping", "signal self"])
    type(player, "east")
    fired = %w[ping pong self].map { |i| @t.find(i).stats.fired }
    assert_equal [1, 1, 1], fired, "none runs inside itself"
  end

  def test_a_long_chain_is_cut
    boot
    20.times { |i| trigger("c#{i}", "on" => "signal", "target" => "area", "match" => { "name" => "s#{i}" }, "do" => "signal s#{i + 1}") }
    100.times { |i| (@area.records["trigger"] ||= {})["w#{i}"] = Records.check("trigger", { "on" => "signal", "target" => "area", "match" => { "name" => "wide" }, "do" => "signal none" }) }
    @engine.world_definitions_changed
    @engine.events.publish(:trigger_signal, name: "s0", room: @a)
    assert_equal Triggers::System::MAX_DEPTH, 20.times.count { |i| @t.find("c#{i}").stats.fired.positive? }
    @engine.events.publish(:trigger_signal, name: "wide", room: @a)
    assert_equal Triggers::System::MAX_PER_EVENT, 100.times.count { |i| @t.find("w#{i}").stats.fired.positive? }
    assert_operator @t.stopped, :>=, 2
  end

  # -- definitions come and go -------------------------------------------------------------------------------------------------

  def test_nothing_is_listened_to_without_triggers_and_nothing_stays_behind
    boot
    subs = -> { Triggers::Events::LIST.values.flatten.map(&:bus).uniq.sum { |b| @engine.events.subscribers(b).count { |s| s.owner.equal?(@t) } } }
    assert_equal 0, subs.call
    trigger("x", "on" => "after_enter", "target" => "room:b", "do" => "tell x")
    5.times { @engine.world_definitions_changed }
    assert_equal 1, subs.call, "once, however often definitions change"
    type(player, "east")
    assert_equal 1, @t.find("x").stats.fired
    @area.records["trigger"].delete("x")
    @engine.world_definitions_changed
    assert_equal 0, subs.call
    assert_nil @t.find("x")
  end

  def test_a_broken_one_is_listed_and_does_nothing
    boot
    record("trigger", "half", { "on" => "after_enter" })
    t = @t.find("half")
    assert_match(/target/, t.error)
    refute @t.on?(t)
    type(player, "east")
  end

  def test_an_areas_trigger_stays_in_its_area
    boot
    { "open ruins:hall/north" => /outside the area/, "passage t:a/up ruins:vault 60" => /ruins:vault is outside the area/, { "do" => "message", "to" => "world", "text" => "x" } => /stays in its area/,
      { "do" => "message", "to" => "ruins:hall", "text" => "x" } => /outside the area/,
      { "do" => "condition", "name" => "flooded", "scope" => "area:ruins" } => /stays in its area/,
      { "do" => "spawn", "proto" => "t:rat", "room" => "ruins:hall" } => /outside the area/ }.each do |act, msg|
      assert_match msg, assert_raises(ValidationError) { Triggers.check({ "on" => "after_enter", "target" => "area", "do" => [act] }, area: "t") }.message
    end
    assert_match(/outside the area/, assert_raises(ValidationError) { Triggers.check({ "on" => "after_enter", "target" => "room:ruins:hall", "do" => "tell x" }, area: "t") }.message)
    assert_match(/cannot listen to the whole world/, assert_raises(ValidationError) { Triggers.check({ "on" => "hour", "target" => "world", "do" => "message x" }, area: "t") }.message)
    assert_match(/cannot listen to the whole world/, assert_raises(ValidationError) { Timers.check({ "every" => 60, "target" => "world", "do" => "message x" }, area: "t") }.message)
    # a thing of another area's: only where this builder builds
    t = Triggers.check({ "on" => "pickup", "target" => "item:ruins:idol", "do" => "tell x" }, area: "t")
    assert_equal "t", t.within
  end

  # -- asking without doing -------------------------------------------------------------------------------------------------------

  def test_a_preview_changes_nothing
    boot
    proto("gem")
    item("machine")
    t = trigger("all", "on" => "examine", "target" => "item:machine", "if" => "flag:a or item:t:gem", "limit" => 1,
                       "do" => ["give t:gem 1", "pay 5", "flag x", "signal boom", "open a/east", "condition flooded 60", "message $n touches $o."])
    ann = player
    before = JSON.generate(ann.to_h)
    m = @world.mutations
    out = @t.preview(t, actor: ann, room: @a).map { |l| ANSI.strip(l) }.join("\n")
    assert_equal before, JSON.generate(ann.to_h)
    assert_equal m, @world.mutations
    assert_empty @t.uses(t)
    assert_includes out, "give them 1 x a gem"
    assert_includes out, "Ann touches a machine."
    assert_match(/no\s+any of these/, out)
    assert_includes out, "Nothing was changed."
  end
end
