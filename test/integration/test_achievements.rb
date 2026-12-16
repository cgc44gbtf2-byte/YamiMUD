# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../achievements_support"

# Achievements, titles, records and leaderboards (1.0.0): records kept
# from the engine's events, achievements of every kind, rewards given
# exactly once, staff review, and what survives a restart.
class TestAchievements < Minitest::Test
  include AchievementsSupport

  def test_the_system_is_dormant_without_definitions
    cboot
    as = @engine.achievements
    refute as.enabled?
    refute as.active?
    a = player("Alice")
    %w[achievements titles records leaderboards halloffame].each { |c| assert_match(/Nothing is kept on record/, act(a, c), c) }
    assert_match(/Nothing is kept on record/, act(a, "title equip x"))
    assert_equal 0, as.record!(a, "foes_defeated", 1)
    @engine.save_all!
    assert_empty @engine.store.list("achievements/subjects")
    assert_match(/Alice/, act(a, "who"))
    # switched off in the config: the definitions are there, nothing runs
    @engine.shutdown!
    aboot(APACKS, { "achievements" => { "enabled" => false } })
    refute @as.active?
    assert_match(/Nothing is kept on record/, act(player("Bob"), "achievements"))
  end

  def test_records_are_kept_from_the_engines_events
    aboot
    assert_empty @as.defs.problems
    assert_empty @as.validate.select { |p| p["level"] == "error" }
    a = player("Alice", "laurels:steps")
    b = player("Bob", "laurels:steps")
    defeat!(a)
    defeat!(a, foe(boss: true))
    defeat!(a, b)
    defeat!(b, a, outcome: "incapacitate")
    @engine.events.publish(:combat_character_died, entity: a, by: b, defeat: "d1")
    assert_equal [2, 1, 1, 1, 1], %w[foes_defeated great_foes duels_won times_defeated deaths].map { |r| rec(a, r) }
    assert_equal [0, 1, 1], %w[foes_defeated duels_won times_defeated].map { |r| rec(b, r) }
    walk!(a, "laurels:hall")
    walk!(a, "laurels:steps")
    walk!(a, "laurels:hall")
    assert_equal [3, 2], [rec(a, :rooms_travelled), rec(a, :places_found)], "a place is found once"
    assert_equal [3, 2, 0], [rec(a, :rooms_travelled, region: "laurels"), rec(a, :places_found, region: "laurels"), rec(a, :rooms_travelled, region: "reach")]
    walk!(a, "reach:landing")
    assert_equal [4, 3, 1], [rec(a, :rooms_travelled), rec(a, :rooms_travelled, region: "laurels"), rec(a, :rooms_travelled, region: "reach")]
    @engine.events.publish(:quest_completed, actor: a, quest: "errand", record: {}, rewards: {})
    @engine.events.publish(:quest_completed, actor: a, quest: "errand", record: {}, rewards: {})
    @engine.events.publish(:item_crafted, actor: a, recipe: "r", outcome: "fine", items: [1, 2, 3], job: "j")
    @engine.events.publish(:resource_extracted, character: a, deposit: "d", resource: "ore", amount: 7)
    @engine.events.publish(:harvested, actor: a, node: nil, items: [1, 2])
    @engine.events.publish(:companion_leveled, companion: nil, owner: a, level: 4, why: "test")
    @engine.events.publish(:companion_leveled, companion: nil, owner: a, level: 3, why: "test")
    @engine.events.publish(:construction_completed, project: "p1", structure: "s1", blueprint: "hut", kind: "build", owner: "c:#{a.id}", by: a.id)
    @engine.events.publish(:construction_completed, project: "p2", structure: "s2", blueprint: "hut", kind: "upgrade", owner: "c:#{a.id}", by: a.id)
    assert_equal [1, 3, 9, 4, 1], %w[tasks_completed items_made resources_gathered best_companion structures_built].map { |r| rec(a, r) }
    # for the account too, and by period
    assert_equal 2, @as.record_value("a:alice", "foes_defeated")
    assert_equal [2, 2, 0], [rec(a, :foes_defeated, "weekly"), rec(a, :foes_defeated, "monthly"), rec(a, :foes_defeated, "season")]
    @t += 8 * 86_400
    defeat!(a)
    assert_equal [3, 1, 3], [rec(a, :foes_defeated), rec(a, :foes_defeated, "weekly"), rec(a, :foes_defeated, "monthly")], "a new week"
    @t += 40 * 86_400
    assert_equal [3, 0, 0], [rec(a, :foes_defeated), rec(a, :foes_defeated, "weekly"), rec(a, :foes_defeated, "monthly")]
    out = act(a, "records")
    assert_match(/Opponents defeated\s+3\s+0\s+0/, out)
    assert_match(/Distance travelled \(rooms\)\s+4/, out)
    refute_match(/Businesses founded/, out, "what is still nothing is not listed")
    assert_match(/Businesses founded\s+0/, act(a, "records fortune"))
    assert_match(/no record category called nonsense/, act(a, "records nonsense"))
  end

  def test_a_packs_own_records
    xboot_extra
    a = player("Alice")
    fish!(a, 2, weight: 3)
    fish!(a, 4, kind: "boot", pond: "weir", weight: 9)
    fish!(a, 1, kind: "pike", pond: "mill", weight: 2)
    assert_equal [3, 2, 9], [rec(a, :fish), rec(a, :ponds), rec(a, :biggest)], "where: filters, unique: counts once, max keeps the best"
    @engine.events.publish(:song_sung, singers: [a], verses: 3)
    assert_equal 3, rec(a, :songs), "a record_source hook"
    assert_equal 4, @engine.api.achievements.record!(a, "songs", 4), "the script API"
    assert_equal 0, @as.record!(a, "nonsense", 1)
    assert_equal 0, @as.record!(a, "songs", -5), "a sum never goes down"
    assert_equal 0, @as.record!(a, "songs", Float::NAN)
    assert_equal 7, rec(a, :songs)
  end

  def test_an_achievement_is_earned_once_with_its_rewards
    xboot_extra
    a = player("Alice")
    seen = watch(:achievement_earned, :achievement_progress, :achievement_rewarded, :title_granted)
    fish!(a, 1)
    assert_empty seen[:achievement_earned]
    fish!(a, 1)
    assert_equal [0.333, 0.667], seen[:achievement_progress].select { |e| e[:achievement] == "angler" }.map { |e| e[:progress] }, "news at each quarter of the way"
    fish!(a, 1, kind: "boot")
    assert_equal 2, seen[:achievement_progress].count { |e| e[:achievement] == "angler" }, "and not otherwise"
    before = coins(a)
    fish!(a, 1)
    e = seen[:achievement_earned].find { |x| x[:achievement] == "angler" }
    assert_equal [a, "c:#{a.id}", 1, 5, false], e.values_at(:character, :subject, :times, :points, :first)
    assert earned?(a, :angler)
    assert_equal 25, coins(a) - before, "the angler's 25 (a catch of the day's 10 came with the second fish)"
    assert_equal 2, a.contents.count { |i| i.respond_to?(:proto_id) && i.proto_id == "laurels:medal" }
    assert_equal [true, true, true, true, true], [a.flag?("fished"), a.flag?("boathouse"), @as.unlocked?(a, "boathouse"), @as.cosmetic?(a, "fishing_hat"), a.flag?("fanfare_angler")]
    assert_includes titles(a), "angler"
    assert_match(/Achievement earned: Angler \(5 points\)/, a.heard.join("\n"))
    assert_match(/You receive: the title the Angler, .*2 x a bronze medal, access: boathouse, the look fishing hat, a fanfare\./, a.heard.join("\n"))
    assert_includes a.session.gmcps.map(&:first), "Achievements.Earned"
    # never again, whatever happens
    20.times { fish!(a, 1) }
    @as.check!(a)
    assert_equal 1, adoc(a)["ach"]["angler"]["n"]
    assert_equal 1, seen[:achievement_earned].count { |x| x[:achievement] == "angler" }
    assert_equal 2, a.contents.count { |i| i.respond_to?(:proto_id) && i.proto_id == "laurels:medal" }
    assert_equal 1, adoc(a)["ach"]["angler"]["paid"]
    assert earned?(a, :titled), "an achievement that asks for a title"
    assert_nil @as.earn!(a, ach("angler")), "nor by a script"
  end

  def test_requirements_hidden_and_secret_achievements
    aboot
    a = player("Alice")
    @as.record!(a, "foes_defeated", 150, trusted: true)
    assert earned?(a, :first_victory)
    assert earned?(a, :hundred_victories), "what it requires was earned first, in the same moment"
    @as.revoke_achievement!("test", a, ach("first_victory"))
    @as.revoke_achievement!("test", a, ach("hundred_victories"))
    @as.instance_variable_get(:@defs).then { |d| refute_nil d }
    # hidden: listed by name, its details kept back; secret: not listed at all
    out = act(a, "achievements combat")
    assert_match(/Giant Feller\s+25\s+hidden/, out)
    assert_match(/found, not told/, act(a, "achievement giant feller"))
    refute_match(/great opponent/i, act(a, "achievement giant feller"))
    refute_match(/Restless/, act(a, "achievements journeys"))
    assert_match(/no achievement called restless/, act(a, "achievement restless"))
    refute_match(/Restless/, act(a, "achievements progress"))
    @as.record!(a, "great_foes", 1)
    @as.record!(a, "rooms_travelled", 5000, trusted: true)
    assert_match(/Defeat a great opponent/, act(a, "achievement giant feller"))
    assert_match(/Restless/, act(a, "achievements journeys"))
    assert_match(/Travel five thousand rooms/, act(a, "achievement restless"))
    assert_match(/Giant Feller/, act(a, "achievements completed"))
  end

  def test_repeatable_achievements_count_from_the_last_time
    xboot_extra
    a = player("Alice")
    before = coins(a)
    fish!(a, 2)
    assert_equal 1, adoc(a)["ach"]["catch_of_the_day"]["n"]
    fish!(a, 2)
    assert_equal 1, adoc(a)["ach"]["catch_of_the_day"]["n"], "not within its cooldown"
    @t += 61
    fish!(a, 1)
    assert_equal 2, adoc(a)["ach"]["catch_of_the_day"]["n"], "three more since the last time"
    @t += 61
    fish!(a, 1)
    assert_equal 2, adoc(a)["ach"]["catch_of_the_day"]["n"], "one since then is not two"
    fish!(a, 1)
    assert_equal 3, adoc(a)["ach"]["catch_of_the_day"]["n"]
    @t += 61
    fish!(a, 10)
    @t += 61
    fish!(a, 10)
    assert_equal [3, 3], adoc(a)["ach"]["catch_of_the_day"].values_at("n", "paid"), "three times at most"
    assert_equal 25 + 30 + 7, coins(a) - before, "paid each time, and only then (with the angler's 25 and the household's 7)"
    assert_match(/Earned .*3 times/, act(a, "achievement catch of the day"))
    # a period of its own
    assert earned?(a, :weekly_angler)
  end

  def test_unique_and_world_first_achievements
    aboot
    a = player("Alice")
    b = player("Bob")
    seen = watch(:hall_of_fame_entry)
    @as.record!(a, "great_foes", 1)
    @as.record!(b, "great_foes", 1)
    assert earned?(a, :giant_feller) && earned?(b, :giant_feller), "anyone may earn it"
    assert_equal ["Alice"], hall("first").map { |h| h["name"] }, "the hall remembers who was first"
    assert_match(/You are the first to earn it/, a.heard.join("\n"))
    refute_match(/the first to earn it/, b.heard.join("\n"))
    assert_match(/First earned by Alice/, act(b, "achievement giant feller"))
    @as.record!(a, "places_found", 500, trusted: true)
    @as.record!(b, "places_found", 600, trusted: true)
    assert earned?(a, :first_of_all)
    refute earned?(b, :first_of_all), "one holder in the world"
    assert_match(/Alice has earned First of All, before anyone else/, b.heard.join("\n"), "announced to the world")
    assert_equal ["First of All"], hall("unique").map { |h| h["text"] }
    assert_match(/Held by Alice/, act(b, "achievement first of all"))
    assert_equal %w[first unique first], seen[:hall_of_fame_entry].map { |e| e[:kind] }
    assert_match(/someone else holds it/, assert_raises(YamiMUD::ValidationError) { @as.grant_achievement!("test", b, ach("first_of_all")) }.message)
    # taken back: the claim is free again
    @as.revoke_achievement!("test", a, ach("first_of_all"))
    assert_empty hall("unique")
    refute_includes titles(a), "first_of_all"
    @as.check!(b)
    assert earned?(b, :first_of_all)
    assert_includes titles(b), "first_of_all"
  end

  def test_account_wide_achievements_are_earned_once_for_every_character
    aboot
    a = player("Alice")
    b = player("Alba")
    b.account_name = "alice"
    @as.doc_for(b)
    @as.record!(a, "foes_defeated", 100, trusted: true)
    @as.record!(a, "great_foes", 1)
    @as.record!(a, "places_found", 500, trusted: true)
    assert_operator @as.points_of(adoc(a)), :>=, 100
    assert earned?(a, :laureate)
    assert earned?(b, :laureate), "her other character has it too"
    assert_equal 1, @as.subject("a:alice")["ach"]["laureate"]["n"]
    assert_includes titles(b), "laureate"
    act(b, "title equip laureate")
    assert_equal "Alba the Laureate", @as.decorated_name(b, color: false)
    assert_match(/account-wide/, act(b, "achievement laureate"))
    assert_equal 100, @as.record_value("a:alice", "foes_defeated"), "the account's record is what all its characters did"
    @as.record!(b, "foes_defeated", 5, trusted: true)
    assert_equal [105, 5], [@as.record_value("a:alice", "foes_defeated"), rec(b, :foes_defeated)]
  end

  def test_seasonal_achievements_and_boards
    aboot
    a = player("Alice")
    b = player("Bob")
    c = player("Cara")
    admin = player("Zed", role: "admin")
    @as.record!(a, "foes_defeated", 60, trusted: true)
    refute earned?(a, :seasons_best), "out of season, nothing seasonal is earned"
    assert_match(/can only be earned in season/, act(admin, "achadmin grant alice seasons best"))
    assert_match(/No season is running/, act(admin, "achadmin season"))
    seen = watch(:ranking_season_started, :ranking_season_ended)
    assert_match(/The First Laurels begins/, act(admin, "achadmin season start first laurels"))
    assert_match(/A new season begins: The First Laurels/, a.heard.join("\n"))
    assert_equal "first_laurels#1", seen[:ranking_season_started].first[:key]
    assert_match(/is running: end it first/, act(admin, "achadmin season start first laurels"))
    @as.record!(a, "foes_defeated", 49, trusted: true)
    refute earned?(a, :seasons_best), "only this season's victories count"
    @as.record!(a, "foes_defeated", 1, trusted: true)
    assert earned?(a, :seasons_best)
    assert_includes titles(a), "seasons_best"
    assert_equal [110, 50], [rec(a, :foes_defeated), rec(a, :foes_defeated, "season")]
    @as.record!(b, "foes_defeated", 30, trusted: true)
    assert_match(/Not enough have taken part yet \(2 of 3\)/, act(a, "leaderboard victors of the season"))
    @as.record!(c, "foes_defeated", 10, trusted: true)
    @t += 31
    assert_equal %w[Alice Bob Cara], names("victors_season")
    assert_match(/The season The First Laurels is over/, act(admin, "achadmin season end"))
    assert_equal ["1st in Victors of the Season, The First Laurels", "2nd in Victors of the Season, The First Laurels",
                  "3rd in Victors of the Season, The First Laurels"], hall("season").map { |h| h["text"] }.sort
    assert_equal [["Alice", 50], ["Bob", 30], ["Cara", 10]], seen[:ranking_season_ended].first[:standings]["victors_season"]
    refute earned?(a, :seasons_best), "the season is over: it is to be earned again"
    assert_equal 1, adoc(a)["ach"]["seasons_best"]["n"], "though it stays on record"
    assert_equal [], names("victors_season")
    act(admin, "achadmin season start first laurels")
    assert_equal "first_laurels#2", @as.season["key"]
    assert_equal 0, rec(a, :foes_defeated, "season")
    @as.record!(a, "foes_defeated", 50, trusted: true)
    assert_equal [2, 2], adoc(a)["ach"]["seasons_best"].values_at("n", "paid"), "earned and rewarded again this season"
    # a season staff name themselves, and one with dates that runs by itself
    act(admin, "achadmin season end")
    assert_match(/The season High Summer begins/, act(admin, "achadmin season start High Summer"))
    assert_equal "high_summer#1", @as.season["key"]
    act(admin, "achadmin season end")
    now = Time.at(1_800_000_000.0 + @t).utc
    pack("dated", %(ranking_season :dated, name: "Dated", starts: "#{(now + 86_400).strftime('%Y-%m-%d')}", ends: "#{(now + 3 * 86_400).strftime('%Y-%m-%d')}"))
    arestart(APACKS + ["dated"])
    later(60)
    assert_nil @as.season
    later(86_400)
    assert_equal "dated", @as.season["id"]
    later(86_400)
    assert_equal "dated#1", @as.season["key"], "it does not start twice"
    later(2 * 86_400)
    assert_nil @as.season, "it ended on its date"
    later(60)
    assert_nil @as.season
    # a dated season staff ended early stays ended
    now = Time.at(1_800_000_000.0 + @t).utc
    pack("dated", %(ranking_season :early, name: "Early", starts: "#{(now - 86_400).strftime('%Y-%m-%d')}", ends: "#{(now + 9 * 86_400).strftime('%Y-%m-%d')}"))
    arestart(APACKS + ["dated"])
    later(60)
    assert_equal "early#1", @as.season["key"]
    @as.end_season!("test")
    later(60)
    later(86_400)
    assert_nil @as.season
  end

  def test_every_kind_of_criterion
    xboot_extra
    a = player("Alice")
    @engine.rpg.ensure_stats(a, nil)
    @as.check!(a)
    %i[lucky walker flagged strong buffed officer].each { |x| refute earned?(a, x), x.to_s }
    a.set_flag("lucky")
    a.set_flag("chosen")
    4.times { |i| walk!(a, i.even? ? "laurels:hall" : "laurels:steps") }
    refute earned?(a, :walker), "a pack's condition is looked at when the character is (login, the tick, a check)"
    @as.check!(a)
    assert earned?(a, :walker), "a hook that answers [current, target]"
    assert earned?(a, :lucky)
    assert earned?(a, :flagged), "the engine's own conditions"
    # natural and effective statistics are not the same thing
    @engine.rpg.set_base(a, :strength, 40)
    @engine.rpg.apply_modifier(a, stat: :strength, op: "add", value: 25, id: "potion", source: "test")
    assert_equal [40, 65], [@engine.rpg.value(a, :strength, :natural), @engine.rpg.value(a, :strength, :effective)].map(&:round)
    assert earned?(a, :buffed), "the effective statistic, as asked"
    refute earned?(a, :strong), "the natural one is not raised by a modifier"
    @engine.rpg.set_base(a, :strength, 60)
    assert earned?(a, :strong)
    # a faction's rank
    @ws.apply!(a, f("ashford"))
    @as.check!(a)
    refute earned?(a, :officer)
    f("ashford")["members"][a.id]["rank"] = "officer"
    @as.check!(a)
    assert earned?(a, :officer)
    # several achievements, any of several, points
    b = player("Bob")
    @as.record!(b, "properties_bought", 1)
    assert earned?(b, :proprietor), "any one of them is enough"
    @as.record!(b, "foes_defeated", 1)
    @as.record!(b, "rooms_travelled", 250, trusted: true)
    refute earned?(b, :well_rounded)
    assert_match(/Well Rounded\s.*66%/, act(b, "achievements progress"))
    @as.record!(b, "items_made", 10, trusted: true)
    assert earned?(b, :well_rounded)
    assert(b.contents.any? { |i| i.proto_id == "laurels:wreath" })
  end

  def test_a_reward_that_fails_does_not_block_the_rest_and_is_tried_again
    xboot_extra
    a = player("Alice")
    before = coins(a)
    @engine.events.publish(:bell_rung, actor: a)
    assert earned?(a, :broken_gift), "the achievement is earned all the same"
    assert_equal 5, coins(a) - before, "and what can be paid is"
    op = "ach:broken_gift:c:#{a.id}:1:item:laurels:nothing:0"
    assert_equal [op], @as.audit_log(10).select { |e| e["event"] == "reward_failed" }.map { |e| e["reward"] }
    assert_equal ["pending", 1], adoc(a)["owed"][op].values_at("state", "tries"), "still owed, not marked paid"
    @as.settle!(a)
    @as.check!(a)
    assert_equal 5, coins(a) - before, "what was given is not given again"
    assert_equal 2, adoc(a)["owed"][op]["tries"]
    assert_includes @as.validate.map { |p| p["text"] }, "achievement broken_gift: reward item laurels:nothing doesn't exist"
  end

  def test_staff_give_review_and_take_back
    xboot_extra
    a = player("Alice")
    admin = player("Zed", role: "admin")
    seen = watch(:achievement_pending, :achievement_revoked, :achievement_earned)
    # staff-given: nothing earns it
    @as.check!(a)
    refute earned?(a, :storyteller)
    assert_match(/staff-reviewed/, act(a, "achievement storyteller"))
    assert_match(/Alice now has Storyteller/, act(admin, "achadmin grant alice storyteller for the tale of the weir"))
    assert earned?(a, :storyteller)
    assert_includes titles(a), "storyteller", "an achievement staff gave may give a title that is staff's to give"
    assert_equal ["Storyteller"], hall("feat").map { |h| h["text"] }
    assert_equal "for the tale of the weir", hall("feat").first["note"]
    assert_match(/earned already/, act(admin, "achadmin grant alice storyteller"))
    g = @as.audit_log(20).find { |e| e["event"] == "achievement_granted" }
    assert_equal ["c:#{admin.id}", "c:#{a.id}", "storyteller", "for the tale of the weir"], g.values_at("by", "subject", "achievement", "note")
    # staff-reviewed: the criteria put it before staff, who decide
    @as.record!(a, "structures_built", 10, trusted: true)
    refute earned?(a, :settlement_founder)
    assert_equal 1, seen[:achievement_pending].size
    @as.record!(a, "structures_built", 1, trusted: true)
    assert_equal 1, @as.pending.size, "once"
    assert_match(/Staff will review it/, a.heard.join("\n"))
    assert_match(/Awaiting staff review/, act(a, "achievement settlement founder"))
    id = @as.pending.first["id"]
    assert_match(/#{id}\s+Alice: Settlement Founder/, act(admin, "achadmin pending"))
    assert_match(/Denied/, act(admin, "achadmin deny #{id} not yet a settlement"))
    assert_empty @as.pending
    @as.record!(a, "structures_built", 1, trusted: true)
    assert_empty @as.pending, "a denial stands until staff think again"
    refute earned?(a, :settlement_founder)
    @as.grant_achievement!(admin, a, ach("settlement_founder"), note: "it is one now")
    assert earned?(a, :settlement_founder)
    b = player("Bob")
    @as.record!(b, "structures_built", 10, trusted: true)
    assert_match(/Approved/, act(admin, "achadmin approve #{@as.pending.first['id']}"))
    assert earned?(b, :settlement_founder)
    assert_match(/Nothing awaits review under r999/, act(admin, "achadmin approve r999"))
    # taken back, with the title it gave
    assert_match(/Storyteller is taken from Alice/, act(admin, "achadmin revoke alice storyteller it was someone else's tale"))
    refute earned?(a, :storyteller)
    refute_includes titles(a), "storyteller"
    refute_includes hall("feat").map { |h| h["text"] }, "Storyteller"
    assert_equal ["storyteller"], seen[:achievement_revoked].map { |e| e[:achievement] }
    assert_match(/has not earned/, act(admin, "achadmin revoke alice storyteller"))
    # a permanent title outlives the achievement that gave it
    @as.grant_achievement!(admin, a, ach("knighted"))
    @as.revoke_achievement!(admin, a, ach("knighted"))
    assert_includes titles(a), "sir"
    # what another achievement must come before waits for it, and follows at once when it comes
    fish!(a, 1)
    @as.check!(a)
    refute earned?(a, :river_knight), "its criteria are met; what it requires is not"
    assert_match(/what it requires is not earned/, assert_raises(YamiMUD::ValidationError) { @as.earn!(a, ach("river_knight"), by: "test") }.message)
    @as.grant_achievement!(admin, a, ach("knighted"))
    assert earned?(a, :river_knight)
    # players are not staff
    assert_match(/Huh|not|permission|can't/i, act(a, "achadmin grant alice storyteller"))
    assert_match(/That is for staff/, assert_raises(YamiMUD::ValidationError) { @as.grant_achievement!(a, a, ach("storyteller")) }.message)
    assert_match(/That is for staff/, assert_raises(YamiMUD::ValidationError) { @as.approve!(a, "r1") }.message)
    refute earned?(a, :storyteller)
  end

  def test_someone_away_is_given_what_is_theirs_when_they_return
    xboot_extra
    a = player("Alice")
    admin = player("Zed", role: "admin")
    before = coins(a)
    fish!(a, 1)
    leave!(a)
    @as.admin_record!(admin, @as.subject_named("alice"), "fish", 3)
    refute earned?(@as.subject_named("alice"), "angler"), "what needs them there waits for them"
    assert_match(/Alice now has Knighted/, act(admin, "achadmin grant alice knighted"))
    owed = @as.subject_named("alice")["owed"].values.select { |r| r["ach"] == "knighted" }
    assert_equal [%w[title pending]], owed.map { |r| r.values_at("kind", "state") }, "owed to her, waiting for her"
    a = back!("Alice", "sanctum:hall")
    assert_equal [%w[title done]], adoc(a)["owed"].values.select { |r| r["ach"] == "knighted" }.map { |r| r.values_at("kind", "state") }
    assert_includes titles(a), "sir"
    assert earned?(a, :angler), "and what they had earned by then is seen at login"
    assert_equal 35, coins(a) - before
    leave!(a)
    a = back!("Alice", "sanctum:hall")
    assert_equal 35, coins(a) - before, "once"
    assert_equal 2, a.contents.count { |i| i.proto_id == "laurels:medal" }
  end

  def test_everything_survives_a_restart_and_a_hot_reboot
    xboot_extra
    a = player("Alice")
    admin = player("Zed", role: "admin")
    act(admin, "achadmin season start first laurels")
    fish!(a, 3)
    defeat!(a)
    act(a, "title equip angler")
    @as.grant_title!(a, "fleeting", by: "test")
    @as.hall_add!("test", a, "Sang the river down")
    @as.set_privacy!(a, false)
    b = player("Bob")
    fish!(b, 2)
    later(31)
    @as.check!(a)
    snap = lambda do
      [rec(a, :fish), rec(a, :fish, "weekly"), rec(a, :fish, "season"), rec(a, :ponds), adoc(a)["ach"].keys.sort, adoc(a)["ach"]["angler"].values_at("n", "paid"),
       titles(a).sort, adoc(a)["title"], adoc(a)["titles"]["fleeting"]["until"], @as.season["key"], hall.map { |h| [h["kind"], h["text"]] }.sort,
       names("anglers"), names("victors"), @as.unlocked?(a, "boathouse"), @as.audit_log(100).size]
    end
    was = snap.call
    money = coins(a)
    [false, true].each do |hot|
      arestart(APACKS + ["achtest"], {}, hot: hot)
      a = reload_player("Alice", "sanctum:hall")
      reload_player("Bob", "sanctum:hall")
      @engine.events.publish(:character_login, character: a, session: a.session)
      assert_equal was, snap.call, hot ? "after a hot reboot" : "after a restart"
      assert_equal money, coins(a), "nothing is paid twice"
      assert_equal "Alice the Angler", @as.decorated_name(a, color: false)
      fish!(a, 1)
      assert_equal was[0] + 1, rec(a, :fish)
      was = snap.call
    end
    assert_equal 2, a.contents.count { |i| i.proto_id == "laurels:medal" }
    # unique claims too
    assert_equal 1, adoc(a)["ach"]["angler"]["n"]
  end

  def test_a_failed_award_changes_nothing
    xboot_extra
    a = player("Alice")
    before = coins(a)
    fish!(a, 2)
    was = YamiMUD::Gear.deep_copy(adoc(a))
    money = coins(a)
    audit = @as.audit_log(100).size
    boom = true
    @as.define_singleton_method(:deliver_owed!) { |*args, **kw| got = super(*args, **kw); raise "the ledger is on fire" if boom; got }
    seen = watch(:achievement_earned, :title_granted)
    AERRORS.clear
    begin
      fish!(a, 1)
    ensure
      errs = AERRORS.dup
      AERRORS.clear
    end
    assert_equal 1, errs.size, "the failure is logged"
    assert_equal was.except("rec", "uq", "lim"), adoc(a).except("rec", "uq", "lim"), "no entry, no title, no unlock"
    assert_equal [money, audit], [coins(a), @as.audit_log(100).size], "no money"
    assert_empty seen[:achievement_earned] + seen[:title_granted], "and no events"
    refute a.flag?("boathouse")
    assert_equal 0, a.contents.count { |i| i.proto_id == "laurels:medal" }, "no items"
    boom = false
    @as.check!(a)
    assert earned?(a, :angler)
    assert_equal 25 + 10, coins(a) - before
  end
end
