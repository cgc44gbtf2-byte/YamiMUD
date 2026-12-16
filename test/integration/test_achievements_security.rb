# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../achievements_support"

# Achievements security (1.0.0): what would be farming is not counted,
# rewards are never paid twice, records and rankings move only as the
# engine's events say, staff's tools are staff's, and commands, names and
# events are as the configuration and the documentation say.
class TestAchievementsSecurity < Minitest::Test
  include AchievementsSupport

  def test_defeating_oneself_or_ones_own_is_not_a_victory
    aboot
    a = player("Alice")
    alt = player("Alba")
    alt.account_name = "alice"
    b = player("Bob")
    defeat!(a, a)
    defeat!(a, alt)
    defeat!(alt, a)
    assert_equal [0, 0, 0, 0], [rec(a, :duels_won), rec(alt, :duels_won), rec(a, :foes_defeated), @as.record_value("a:alice", "duels_won")]
    assert_equal 2, rec(a, :times_defeated), "being defeated is still being defeated"
    # the same victim again and again is one victory per window
    5.times { defeat!(a, b) }
    assert_equal 1, rec(a, :duels_won)
    @t += 3601
    defeat!(a, b)
    assert_equal 2, rec(a, :duels_won)
    defeat!(a, player("Cara"))
    assert_equal 3, rec(a, :duels_won), "someone else is someone else"
    # damage done to oneself or one's own is not damage dealt
    o = Struct.new(:attacker, :controller)
    hit = ->(by, target, n) { @engine.events.publish(:combat_damage_applied, outcome: o.new(by, nil), target: target, amount: n, occupants: [], act: nil, hit: 0) }
    hit.call(a, a, 50)
    hit.call(a, alt, 50)
    assert_equal [0, 100], [rec(a, :damage_dealt), rec(a, :damage_taken) + rec(alt, :damage_taken)]
    hit.call(a, b, 12)
    hit.call(a, foe, 8)
    assert_equal 20, rec(a, :damage_dealt)
    # healing oneself, or by another name than healing, is not healing given
    heal = ->(by, who, reason) { @engine.events.publish(:resource_changed, entity: who, resource: "health", value: 30, was: 10, max: 50, reason: reason, by: by) }
    heal.call(a, a, :healing)
    heal.call(a, alt, :healing)
    heal.call(a, b, :regeneration)
    assert_equal 0, rec(a, :healing_done)
    heal.call(a, b, :healing)
    assert_equal 20, rec(a, :healing_done)
    # an npc's victory is nobody's record
    defeat!(foe, b)
    assert_nil @as.subject("c:m-1")
  end

  def test_money_passed_between_players_is_not_earned
    aboot
    a = player("Alice")
    b = player("Bob")
    eco = @engine.economy
    give_coins(a, 300)
    assert_equal 300, rec(a, :money_earned), "what the world pays is earned"
    10.times do
      eco.pay(from: a, to: b, cur: cur, amount: 100, type: "payment", fee: false)
      eco.pay(from: b, to: a, cur: cur, amount: 100, type: "payment", fee: false)
    end
    assert_equal [300, 0, 0, 0], [rec(a, :money_earned), rec(b, :money_earned), rec(a, :money_spent), rec(b, :money_spent)]
    # paid to the world, and paid by it
    eco.pay(from: a, to: "sys:sink", cur: cur, amount: 30, type: "payment", fee: false)
    eco.pay(from: "sys:issuer", to: b, cur: cur, amount: 20, type: "payment", fee: false)
    eco.pay(from: "sys:issuer", to: b, cur: cur, amount: 20, type: "refund", fee: false)
    assert_equal [30, 20], [rec(a, :money_spent), rec(b, :money_earned)], "a refund is not income"
    refute earned?(b, :first_earnings)
    eco.pay(from: a, to: b, cur: cur, amount: 50, type: "transfer", fee: false)
    assert_equal 20, rec(b, :money_earned), "nor a gift"
    assert earned?(a, :first_earnings)
  end

  def test_talking_to_nobody_is_not_company
    aboot
    a = player("Alice")
    say = ->(c, text = "Good morning to you all.") { @engine.events.publish(:said, actor: c, room: c.room, message: text) }
    say.call(a)
    assert_equal 0, rec(a, :conversations), "alone"
    alt = player("Alba")
    alt.account_name = "alice"
    say.call(a)
    assert_equal 0, rec(a, :conversations), "with one's own other character"
    b = player("Bob")
    say.call(a, "x")
    assert_equal 0, rec(a, :conversations), "a keystroke is not a conversation"
    30.times { say.call(a) }
    assert_equal 1, rec(a, :conversations), "once per cooldown"
    @t += 61
    @engine.events.publish(:emoted, actor: a, room: a.room, message: "bows to the company.")
    assert_equal 2, rec(a, :conversations)
    offline!(b)
    @t += 61
    say.call(a)
    assert_equal 2, rec(a, :conversations), "someone link-dead is not listening"
  end

  def test_a_records_own_limits
    xboot_extra
    a = player("Alice")
    10.times { @engine.events.publish(:bell_rung, actor: a) }
    assert_equal 1, rec(a, :bells), "its cooldown"
    @t += 31
    @engine.events.publish(:bell_rung, actor: a)
    assert_equal 2, rec(a, :bells)
    20.times { @engine.events.publish(:lap_run, actor: a) }
    assert_equal 5, rec(a, :laps), "its hourly cap"
    @t += 3600
    20.times { @engine.events.publish(:lap_run, actor: a) }
    assert_equal 10, rec(a, :laps)
    @t += 3600
    assert_equal 5, @as.record!(a, "laps", 20), "one large amount is cut to what the hour has room for"
    assert_equal 15, rec(a, :laps)
    # the same thing counted once, however often it is reported
    5.times { @engine.events.publish(:quest_completed, actor: a, quest: "errand", record: {}, rewards: {}) }
    5.times { @engine.events.publish(:construction_completed, project: "p", structure: "s7", blueprint: "hut", kind: "build", owner: "c:#{a.id}", by: a.id) }
    5.times { @engine.events.publish(:property_purchased, property: "rose", buyer: "c:#{a.id}", sellers: [], price: 1, currency: cur, fee: 0, by: a, method: "sale") }
    assert_equal [1, 1, 1], [rec(a, :tasks_completed), rec(a, :structures_built), rec(a, :properties_bought)]
    refute earned?(a, :dependable), "one task five times over is not five tasks"
    # the memory of what was counted is bounded
    pack("tiny", "achievement_policy max_unique: 10")
    arestart(APACKS + %w[achtest tiny])
    a = reload_player("Alice", "sanctum:hall")
    30.times { |i| fish!(a, 1, pond: "pond#{i}") }
    assert_equal 10, rec(a, :ponds)
    assert_operator adoc(a)["uq"]["ponds"].size, :<=, 10
  end

  def test_rewards_are_never_paid_twice
    xboot_extra
    a = player("Alice")
    alt = player("Alba")
    alt.account_name = "alice"
    @as.doc_for(alt)
    before = coins(a) + coins(alt)
    fish!(a, 3)
    fish!(alt, 3)
    assert_equal 1, @as.subject("a:alice")["ach"]["household"]["n"], "the account's achievement, earned by its characters together"
    paid = coins(a) + coins(alt) - before
    assert_equal (25 + 10) * 2 + 7, paid, "each character's own, and the account's once"
    # logging in again, checking again, settling again: nothing more
    [a, alt].each do |c|
      3.times { @engine.events.publish(:character_login, character: c, session: c.session) }
      @as.settle!(c)
      @as.check!(c)
    end
    later(30)
    assert_equal paid, coins(a) + coins(alt) - before
    assert_equal [1, 1], @as.subject("a:alice")["ach"]["household"].values_at("n", "paid")
    assert_nil @as.earn!(a, ach("angler"))
    assert_nil @as.earn!(alt, ach("household"))
    # a ledger operation that was made is never made again, even with the count put back
    adoc(a)["ach"]["angler"]["paid"] = 0
    @as.settle!(a)
    assert_equal paid, coins(a) + coins(alt) - before, "the money has a one-time operation id"
  end

  def test_staff_tools_are_staffs_and_every_change_is_audited
    xboot_extra
    a = player("Alice")
    b = player("Bob")
    builder = player("Bea", role: "builder")
    admin = player("Zed", role: "admin")
    %w[status validate audit pending rebuild tick].each { |w| assert_equal "Huh?", act(a, "achadmin #{w}"), w }
    assert_equal "Huh?", act(builder, "achadmin grant bea knighted")
    [-> { @as.admin_record!(a, a, "fish", 99) }, -> { @as.rebuild_boards!(a) }, -> { @as.start_season!(a, "first_laurels") },
     -> { @as.end_season!(a) }, -> { @as.legacy!(a, b) }, -> { @as.hall_remove!(a, "h1") }, -> { @as.deny!(a, "r1") },
     -> { @as.revoke_achievement!(a, b, ach("angler")) }].each do |try|
      assert_match(/That is for staff/, assert_raises(YamiMUD::ValidationError, &try).message)
    end
    assert_equal 0, rec(a, :fish)
    # staff set a record: audited, and everything that hangs on it follows
    assert_match(/Alice: Fish caught is now 3/, act(admin, "achadmin record set alice fish 3"))
    assert earned?(a, :angler)
    assert_equal ["Alice"], names("anglers")
    assert_match(/Alice: Fish caught is now 5/, act(admin, "achadmin record add alice fish 2"))
    assert_match(/A record is a number/, act(admin, "achadmin record set alice fish lots"))
    assert_match(/There is no such record/, act(admin, "achadmin record set alice nonsense 3"))
    log = @as.audit_log(10).select { |e| e["event"] == "record_set" }
    assert_equal [["c:#{admin.id}", "c:#{a.id}", "fish", 5, 3], ["c:#{admin.id}", "c:#{a.id}", "fish", 3, 0]], log.map { |e| e.values_at("by", "subject", "record", "value", "was") }
    assert_match(/record_set by c:#{admin.id}/, act(admin, "achadmin audit 5"))
    # what staff see of a player
    out = act(admin, "achadmin show alice")
    assert_match(/Subject:\s+c:#{a.id}/, out)
    assert_match(/Achievements:\s+.*angler/, out)
    assert_match(/Fish caught \(fish\)\s+5/, out)
    assert_match(/Nothing is wrong|warning|info/, act(admin, "achadmin validate"))
    assert_match(/Subjects:/, act(admin, "achadmin status"))
    # a rebuild puts the boards back from the documents
    @as.instance_variable_get(:@boards)["anglers"]["e"]["c:#{b.id}"] = [9999, 0]
    @as.instance_variable_set(:@rank, {})
    assert_equal %w[Bob Alice], names("anglers"), "a table edited by hand"
    assert_match(/The leaderboards are rebuilt/, act(admin, "achadmin rebuild"))
    assert_equal %w[Alice], names("anglers")
    assert_equal "boards_rebuilt", @as.audit_log(1).first["event"]
    assert_match(/has been looked at again/, act(admin, "achadmin check alice"))
    assert_match(/Achievements ticked/, act(admin, "achadmin tick"))
  end

  def test_what_players_type_is_only_looked_up
    aboot
    a = player("Alice")
    ["achievement {red}x{x}", "achievement ../../state", "achievements %{name}", "leaderboard #{'x' * 500}", "title equip {red}", "halloffame 99999999999",
     "halloffame firsts -5", "leaderboard victors 0", "leaderboard victors -3", "records ' OR 1=1", "title give nobody proven", "titles %s"].each do |line|
      out = act(a, line)
      refute_match(/Something went wrong/, out, line)
    end
    assert_empty AERRORS
    assert_match(/Usage/i, act(a, "title wear"))
    assert_match(/Usage/i, act(a, "achievement"))
    assert_match(/Usage/i, act(a, "title juggle proven"))
  end

  def test_command_names_are_configuration
    aboot(APACKS, { "achievements" => { "commands" => { "achievements" => "feats", "leaderboards" => "standings", "title" => "epithet" },
                                         "aliases" => { "halloffame" => ["legends"] } } })
    a = player("Alice")
    defeat!(a)
    assert_match(/'epithet equip proven' wears it/, a.heard.join("\n"), "before any command was typed")
    assert_equal "Huh?", act(a, "achievements")
    out = act(a, "feats")
    assert_match(/5 points, 1 of/, out)
    assert_match(/feats completed \| progress/, out, "the hints use the names in force")
    assert_match(/Leaderboards/, act(a, "standings"))
    assert_match(/Leaderboards/, act(a, "rankings"), "the stock aliases stay")
    assert_match(/Alice the Proven/, act(a, "epithet equip proven"))
    assert_match(/Hall of Fame/, act(a, "legends"))
    assert_match(/Hall of Fame/, act(a, "hof"))
    b = player("Bob")
    defeat!(b)
    assert_match(/'epithet equip proven' wears it/, b.heard.join("\n"))
  end

  def test_events_and_protocol
    xboot_extra
    a = player("Alice")
    pkgs = a.session.gmcps.map(&:first)
    assert_includes pkgs, "Achievements.Summary"
    assert_includes pkgs, "Achievements.Season"
    assert_includes pkgs, "Achievements.Titles"
    s = a.session.gmcps.reverse.find { |p, _| p == "Achievements.Summary" }.last
    assert_equal [0, 0, "Alice", nil], s.values_at("points", "earned", "name", "season")
    a.session.gmcps.clear
    fish!(a, 2)
    fish!(a, 1)
    got = a.session.gmcps.select { |p, _| p == "Achievements.Earned" }.map(&:last)
    e = got.find { |x| x["id"] == "angler" }
    assert_equal ["Angler", 5, true, 1, false], e.values_at("name", "points", "earned", "times", "first")
    assert_equal 1.0, e["progress"]
    assert_includes a.session.gmcps.map(&:first), "Achievements.Progress"
    # a pack hears what happens
    pack("listener", <<~RUBY)
      $heard = []
      on(:achievement_earned) { |e| $heard << [:earned, e[:achievement]] }
      on(:title_granted) { |e| $heard << [:title, e[:title]] }
      on(:hall_of_fame_entry) { |e| $heard << [:hall, e[:kind]] }
    RUBY
    arestart(APACKS + %w[achtest listener])
    b = player("Bob")
    fish!(b, 3)
    assert_includes $heard, [:earned, "angler"]
    assert_includes $heard, [:title, "angler"]
    # the protocol can be switched off
    pack("quiet", "achievement_policy protocol: false")
    arestart(APACKS + %w[achtest quiet])
    c = player("Cara")
    fish!(c, 3)
    assert_empty c.session.gmcps.map(&:first).grep(/\AAchievements\./)
  end

  def test_the_warfare_systems_own_achievements_are_awarded
    aboot
    pack("warach", 'achievement :war_hero, name: "War Hero", manual: true, points: 30')
    arestart(APACKS + ["warach"])
    a = player("Alice")
    @engine.events.publish(:war_achievement, character: a, achievement: "war_hero", war: "w1")
    @engine.events.publish(:war_achievement, character: a, achievement: "war_hero", war: "w1")
    @engine.events.publish(:war_achievement, character: a, achievement: "unknown_thing", war: "w1")
    assert_equal 1, adoc(a)["ach"]["war_hero"]["n"]
    # war contribution feeds the member and their faction
    @ws.apply!(a, f("ashford"))
    @engine.events.publish(:war_contribution, war: "w1", character: a, kind: "capture", points: 120.5, total: 120.5)
    assert_equal [120.5, 120.5], [rec(a, :war_contribution), @as.record_value("f:ashford", "war_contribution")]
    assert earned?(a, :for_the_cause)
    @engine.events.publish(:war_objective_captured, war: "w1", objective: "ford", faction: "ashford", from: nil, side: "a")
    assert_equal 1, @as.record_value("f:ashford", "objectives_taken")
  end
end
