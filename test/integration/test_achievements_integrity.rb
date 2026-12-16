# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../achievements_support"

# Achievements integrity (1.0.0): an account's rewards issued once
# whichever of its characters earns them; money within the issuing
# limits, never marked settled before it is all paid; revocation that
# finds every recipient; seasons that keep to themselves; and account and
# faction totals that respect time and eligibility.
class TestAchievementsIntegrity < Minitest::Test
  include AchievementsSupport

  INTEG = <<~RUBY
    record_stat :finds, name: "Finds", faction: true, regional: true, track: [{ event: :found }]
    record_stat :mood, name: "Mood", aggregate: :last, faction: true, regional: true, track: [{ event: :mood, amount: :level }]
    $gifts = 0
    achievement_reward(:gift) do |c, a, api|
      $gifts += 1
      "a gift"
    end
    title :finder, name: "Finder", text: "the Finder"
    title :keeper, name: "Keeper", text: "Keeper of Finds", position: :standalone, permanent: true
    title :house_mark, name: "House Mark", text: "of the House", scope: :account
    achievement :house_find, name: "House Find", scope: :account, criteria: [{ record: :finds, min: 2 }],
                             rewards: { items: [{ item: "laurels:wreath" }], currency: { default: 5 }, hooks: %w[gift], titles: %w[finder keeper house_mark] }
    achievement :house_honour, name: "House Honour", scope: :account, manual: true,
                               rewards: { items: [{ item: "laurels:wreath" }], titles: %w[finder keeper house_mark] }
    achievement :purse, name: "Purse", criteria: [{ record: :finds, min: 1 }], rewards: { currency: { default: 25 } }
    achievement :house_review, name: "House Review", scope: :account, review: true, criteria: [{ record: :finds, min: 1 }]
    achievement :season_rounds, name: "Season Rounds", season: true, repeatable: { cooldown: 100 }, criteria: [{ record: :finds, min: 2, period: :lifetime }]
    achievement :season_check, name: "Season Check", season: true, review: true, scope: :account, criteria: [{ record: :finds, min: 1 }]
    achievement :season_tally, name: "Season Tally", season: true, review: true, repeatable: { cooldown: 100 },
                               criteria: [{ record: :finds, min: 2, period: :lifetime }]
    achievement :house_points, name: "House Points", scope: :account, points: 40, criteria: [{ record: :finds, min: 50 }]
    leaderboard :moods, name: "Moods", source: { record: :mood }, subject: :account, refresh: 0
    leaderboard :faction_moods, name: "Faction Moods", source: { record: :mood }, subject: :faction, refresh: 0
    leaderboard :hall_moods, name: "Hall Moods", source: { record: :mood }, subject: :account, region: "laurels", refresh: 0
    leaderboard :week_moods, name: "Week Moods", source: { record: :mood }, subject: :account, period: :weekly, refresh: 0
    leaderboard :house_points, name: "House Points", source: { achievements: :points }, subject: :account, refresh: 0
    economic_region :laurel_lands, name: "Laurel Lands", areas: %w[laurels], currency: :credits
  RUBY

  def iboot(extra = "")
    aboot
    pack("integ", INTEG + extra)
    arestart(APACKS + %w[integ])
    econ_clock!
  end

  # (the economy's issuing limits are per hour of its own clock: on the test's time too)
  def econ_clock! = @engine.economy.instance_variable_set(:@clock, -> { 1_800_000_000.0 + @t })

  def irestart
    arestart(APACKS + %w[integ])
    econ_clock!
  end
  def find!(c, n = 1) = n.times { @engine.events.publish(:found, actor: c) }
  def mood!(c, level) = @engine.events.publish(:mood, actor: c, level: level)
  def wreaths(c) = c.contents.count { |i| i.proto_id == "laurels:wreath" }
  def owed(c, aid) = (adoc(c)["owed"] || {}).values.select { |r| r["ach"] == aid }
  def credits(c) = @engine.economy.carried(c, "credits")
  def refused(pattern, &blk) = assert_match(pattern, assert_raises(YamiMUD::ValidationError, &blk).message)

  def alt!(name, of, room = "laurels:hall")
    c = player(name, room)
    c.account_name = of
    @as.doc_for(c)
    c
  end

  # -- 1. an account's rewards ---------------------------------------------------------------------

  def test_an_accounts_rewards_are_issued_once_whichever_character_earns_them_again
    iboot
    a = player("Alice", "laurels:hall")
    @t += 1
    alba = alt!("Alba", "alice")
    find!(a, 2)
    assert earned?(a, :house_find)
    assert_equal [1, 1, %w[finder house_mark keeper]], [wreaths(a), $gifts, titles(a).sort]
    money = credits(a)
    holder = @as.subject("a:alice")
    assert_equal ["c:#{a.id}"], holder["settled"].select { |op, _| op.start_with?("ach:house_find:") }.values.uniq, "the account keeps who it was issued to"
    # taken back, and earned again by Alba: nothing is issued twice, to either of them
    3.times do |i|
      @as.revoke_achievement!("test", a, ach("house_find"))
      refute earned?(alba, :house_find)
      @as.record!(i.even? ? alba : a, "finds", 1)
      @as.check!(alba)
      @as.check!(a)
      assert earned?(alba, :house_find)
    end
    assert_equal [1, 0, 1], [wreaths(a), wreaths(alba), $gifts], "one wreath, one gift, ever"
    assert_equal [money, 25], [credits(a), credits(alba)], "(Alba's 25 are her own Purse's)"
    assert_includes titles(a), "keeper", "a permanent title stays where it was"
    refute_includes titles(alba), "keeper", "and is not issued again"
    assert_empty owed(alba, "house_find").reject { |r| r["kind"] == "title" }, "nothing but titles was owed to Alba"
    # and after a restart, the same
    irestart
    a = reload_player("Alice", "laurels:hall")
    alba = reload_player("Alba", "laurels:hall")
    @as.revoke_achievement!("test", alba, ach("house_find"))
    find!(alba)
    @as.check!(alba)
    assert earned?(alba, :house_find)
    assert_equal [1, 0, 0, 25], [wreaths(a), wreaths(alba), $gifts, credits(alba)], "(the pack's counter began again with the restart)"
  end

  def test_achievements_paid_before_settlement_records_are_not_paid_again
    iboot
    a = player("Alice", "laurels:hall")
    find!(a, 2)
    assert_equal [1, 1], [wreaths(a), $gifts]
    # as a save from before settlement records: the entry says it was paid; no records, no index
    @as.subjects.each { |d| %w[owed settled].each { |k| d.delete(k) } && @as.subject_dirty!(d) }
    @engine.save_all!
    irestart
    a = reload_player("Alice", "laurels:hall")
    alba = alt!("Alba", "alice")
    refute_empty @as.subject("a:alice")["settled"].keys.grep(/\Aach:house_find:a:alice:1:item:/), "what the entry says was paid is marked issued at start"
    @as.revoke_achievement!("test", a, ach("house_find"))
    find!(alba)
    @as.check!(alba)
    assert earned?(alba, :house_find)
    assert_equal [1, 0, 0], [wreaths(a), wreaths(alba), $gifts], "nothing paid before is paid again (the pack's counter began again with the restart)"
    assert_includes titles(alba), "finder", "titles were taken back with it: those are given again"
  end

  # -- 2. money ------------------------------------------------------------------------------------

  def test_money_held_back_by_the_issuing_limits_stays_owed_and_is_paid_once
    iboot("\neconomy_policy issue_limits: { achievement: { crowns: 10 } }\n")
    a = player("Alice", "reach:landing")
    before = coins(a)
    find!(a)
    rec = owed(a, "purse").first
    assert_equal ["pending", 10, 25, 1], [rec["state"], rec["issued"], rec["amount"], rec["tranche"]], "as much as the limits allow, and the rest owed"
    assert_equal 10, coins(a) - before
    assert_match(/You receive .+; the rest follows as the treasury allows/, a.heard.join("\n"))
    assert_equal ["reward_waiting"], @as.audit_log(10).map { |e| e["event"] }.grep(/reward_/).uniq
    # the limits are per hour: nothing more until the next one, and waiting is not failing
    10.times { later(61) }
    assert_equal [10, "pending", 0], [coins(a) - before, rec["state"], rec["tries"]]
    @t = ((1_800_000_000 + @t) / 3600 + 1) * 3600 - 1_800_000_000
    later(61)
    assert_equal [20, 20, 2], [coins(a) - before, rec["issued"], rec["tranche"]]
    # a restart in between changes nothing: the amount issued is on the record, each tranche has its own operation
    irestart
    a = reload_player("Alice", "reach:landing")
    @engine.events.publish(:character_login, character: a, session: a.session)
    assert_equal 20, coins(a) - before
    @t += 3600
    later(61)
    rec = owed(a, "purse").first
    assert_equal ["done", 25, 3, 25], [rec["state"], rec["issued"], rec["tranche"], coins(a) - before]
    5.times { later(3600) }
    @as.settle!(a)
    assert_equal 25, coins(a) - before, "settled means paid in full, once"
    ops = %w[crowns crowns:2 crowns:3].map { |x| "ach:purse:c:#{a.id}:1:#{x}" }
    assert(ops.all? { |op| @engine.economy.ledger.op_seen?(op) })
  end

  def test_a_retry_after_an_issue_the_record_missed_pays_nothing_twice
    iboot
    a = player("Alice", "reach:landing")
    before = coins(a)
    # paid by the ledger, but the record was lost (an older save, a crash between the two)
    @engine.economy.issue(to: a, cur: "crowns", amount: 25, source: "achievement", op: "ach:purse:c:#{a.id}:1:crowns")
    find!(a)
    rec = owed(a, "purse").first
    assert_equal ["done", 25], rec.values_at("state", "issued")
    assert_equal 25, coins(a) - before
  end

  def test_the_default_currency_is_settled_when_the_reward_is_owed
    iboot("\neconomy_policy issue_limits: { achievement: { credits: 10 } }\n")
    a = player("Alice", "laurels:hall")
    find!(a)
    rec = owed(a, "purse").first
    assert_equal ["default", "credits"], rec.values_at("currency", "cur"), "where she was when she earned it"
    walk!(a, "reach:landing")
    crowns = coins(a)
    @t += 3600
    later(61)
    @t += 3600
    later(61)
    assert_equal ["done", 25, crowns], [rec["state"], credits(a), coins(a)], "paid in it wherever she is when it is paid"
    irestart
    a = reload_player("Alice", "reach:landing")
    @as.settle!(a)
    assert_equal 25, credits(a)
  end

  # -- 3. revocation and titles --------------------------------------------------------------------

  def test_revocation_finds_every_recipient_and_cancels_titles_still_owed
    iboot
    a = player("Alice", "laurels:hall")
    @t += 1
    alba = alt!("Alba", "alice")
    @as.grant_achievement!("test", alba, ach("house_honour"))
    assert_equal %w[finder house_mark keeper], titles(alba).sort
    act(alba, "title equip finder")
    leave!(alba)
    # staff take it back through Alice: Alba is away, and her titles go all the same
    @as.revoke_achievement!("test", a, ach("house_honour"))
    d = @as.subject_named("alba")
    assert_equal [%w[keeper], nil], [d["titles"].keys.sort, d["title"]], "her nonpermanent titles, and the one she wore"
    refute_includes titles(a), "house_mark", "the account's title too"
    alba = back!("Alba", "laurels:hall")
    assert_equal [%w[keeper], "Alba"], [titles(alba).select { |t| %w[finder keeper].include?(t) }.sort, @as.decorated_name(alba)]
    assert_equal 1, wreaths(alba), "what else was given stays given"
    # a title still owed when it is taken back is never given
    leave!(alba)
    @as.grant_achievement!("test", @as.subject_named("alba"), ach("house_honour"))
    assert_equal %w[finder house_mark], owed_names = @as.subject_named("alba")["owed"].values.select { |r| r["ach"] == "house_honour" && r["state"] == "pending" }.map { |r| r["title"] }.sort
    @as.revoke_achievement!("test", a, ach("house_honour"))
    assert_empty @as.subject_named("alba")["owed"].values.select { |r| r["ach"] == "house_honour" && r["state"] == "pending" }, "cancelled: #{owed_names.join(', ')}"
    irestart
    alba = back!("Alba", "laurels:hall")
    assert_equal %w[keeper], titles(alba).select { |t| %w[finder house_mark keeper].include?(t) }, "not after a restart either"
    refute(@as.subject("a:alice")["titles"]&.key?("house_mark"))
    # given again: the titles come back, nothing else
    @as.grant_achievement!("test", alba, ach("house_honour"))
    assert_equal [%w[finder house_mark keeper], 1], [titles(alba).select { |t| %w[finder keeper house_mark].include?(t) }.sort, wreaths(alba)]
  end

  # -- 4. seasons ----------------------------------------------------------------------------------

  def test_an_earlier_seasons_approval_leaves_this_season_alone
    iboot
    a = player("Alice", "laurels:hall")
    @as.start_season!("test", "first_laurels")
    find!(a)
    s1 = @as.pending.find { |p| p["achievement"] == "season_check" }
    @as.end_season!("test")
    @as.start_season!("test", "first_laurels")
    find!(a, 2)
    e = adoc(a)["ach"]["season_rounds"]
    assert_equal [1, { "first_laurels#2" => 1 }], e.values_at("n", "ss")
    sb = e["sb"]["first_laurels#2"].dup
    last = e["sl"]["first_laurels#2"]
    @t += 500
    # last season's review approved now: this season's counts, baselines, cooldown and review stay as they were
    @as.approve!("test", s1["id"])
    assert_equal [sb, last], [e["sb"]["first_laurels#2"], e["sl"]["first_laurels#2"]]
    find!(a, 2)
    assert_equal({ "first_laurels#2" => 2 }, e["ss"], "two more since this season's own last time")
    assert_equal({ "first_laurels#1" => 1 }, @as.subject("a:alice")["ach"]["season_check"]["ss"])
    refute earned?(a, :season_check), "the approval was last season's"
    irestart
    a = reload_player("Alice", "laurels:hall")
    e = adoc(a)["ach"]["season_rounds"]
    assert_equal [2, e["sl"]["first_laurels#2"]], [e["ss"]["first_laurels#2"], e["sl"]["first_laurels#2"]]
    find!(a)
    @as.check!(a)
    assert_equal 2, e["ss"]["first_laurels#2"], "its cooldown runs from this season's last time"
  end

  def test_an_earlier_seasons_approval_never_moves_this_seasons_baseline_or_cooldown
    iboot
    a = player("Alice", "laurels:hall")
    tally = -> { @as.pending.select { |p| p["achievement"] == "season_tally" } }
    @as.start_season!("test", "first_laurels")
    find!(a, 2)
    p1 = tally.call.first
    assert_equal "first_laurels#1", p1["sk"]
    @as.end_season!("test")
    @as.start_season!("test", "first_laurels")
    @as.check!(a)
    p2 = tally.call.find { |p| p["sk"] == "first_laurels#2" }
    @as.approve!("test", p2["id"])
    t0 = @t
    # nothing new since: no repeat, past the cooldown or not
    @t += 150
    @as.check!(a)
    assert_empty tally.call.select { |p| p["sk"] == "first_laurels#2" }, "this season's baseline holds: nothing new, no repeat"
    @t = t0 + 50
    find!(a)
    @as.approve!("test", p1["id"])
    e = @as.subject("c:#{a.id}")["ach"]["season_tally"]
    assert_equal({ "first_laurels#1" => 1, "first_laurels#2" => 1 }, e["ss"])
    assert_equal [t0 + 1_800_000_000, [2]], [e["sl"]["first_laurels#2"], e["sb"]["first_laurels#2"].values], "this season's last time and baseline, untouched"
    # past this season's own cooldown, with two new since this season's own baseline: it repeats
    @t = t0 + 101
    find!(a)
    assert_equal 1, tally.call.count { |p| p["sk"] == "first_laurels#2" }, "last season's approval moved neither"
    irestart
    a = reload_player("Alice", "laurels:hall")
    e = @as.subject("c:#{a.id}")["ach"]["season_tally"]
    assert_equal [t0 + 1_800_000_000, [2]], [e["sl"]["first_laurels#2"], e["sb"]["first_laurels#2"].values]
  end

  def test_an_accounts_denial_holds_for_every_character_of_it
    iboot
    a = player("Alice", "laurels:hall")
    alba = alt!("Alba", "alice")
    find!(a)
    @as.deny!("test", @as.pending.find { |p| p["achievement"] == "house_review" }["id"])
    find!(alba)
    @as.check!(alba)
    assert_empty @as.pending.select { |p| p["achievement"] == "house_review" }, "Alba can't ask again what was denied the account"
    irestart
    alba = reload_player("Alba", "laurels:hall")
    find!(alba)
    @as.check!(alba)
    assert_empty @as.pending.select { |p| p["achievement"] == "house_review" }
    # a seasonal one: denied for the account, for that season
    @as.start_season!("test", "first_laurels")
    find!(alba)
    @as.deny!("test", @as.pending.find { |p| p["achievement"] == "season_check" }["id"])
    a = reload_player("Alice", "laurels:hall")
    find!(a)
    assert_empty @as.pending.select { |p| p["achievement"] == "season_check" }
    @as.end_season!("test")
    @as.start_season!("test", "first_laurels")
    find!(a)
    assert_equal ["first_laurels#2"], @as.pending.select { |p| p["achievement"] == "season_check" }.map { |p| p["sk"] }
  end

  # -- 5. leaderboards -----------------------------------------------------------------------------

  def test_last_is_the_latest_across_characters_regions_periods_and_restarts
    iboot
    a = player("Alice", "laurels:hall")
    @t += 1
    alba = alt!("Alba", "alice")
    @ws.apply!(a, f("ashford"))
    @ws.apply!(alba, f("ashford"))
    mood!(a, 9)
    @t += 5
    mood!(alba, 3)
    rows = ->(id) { board(id)["rows"].map { |r| r["value"] } }
    assert_equal [[3], [3], [3], [3]], [rows.call("moods"), rows.call("faction_moods"), rows.call("hall_moods"), rows.call("week_moods")]
    @t += 5
    mood!(a, 7)
    assert_equal [[7], [7]], [rows.call("moods"), rows.call("faction_moods")]
    # in another region, the hall's own last stays
    walk!(alba, "reach:landing")
    @t += 5
    mood!(alba, 1)
    assert_equal [[1], [7], [1]], [rows.call("moods"), rows.call("hall_moods"), rows.call("faction_moods")]
    # a new week: only this week's moods
    @t += 8 * 86_400
    mood!(a, 6)
    assert_equal [[6], [6]], [rows.call("week_moods"), rows.call("moods")]
    # eligibility changes make the totals again: by time, not by who comes first
    @t += 5
    mood!(alba, 2)
    alba.set_flag("test_character")
    @as.doc_for(alba)
    assert_equal [[6], [6]], [rows.call("moods"), rows.call("faction_moods")], "Alice's latest, once Alba no longer counts"
    alba.clear_flag("test_character")
    @as.doc_for(alba)
    assert_equal [[2], [2]], [rows.call("moods"), rows.call("faction_moods")], "and Alba's, the latest, when she counts again"
    @t += 5
    mood!(a, 4)
    alba.set_flag("test_character")
    @as.doc_for(alba)
    alba.clear_flag("test_character")
    @as.doc_for(alba)
    assert_equal [[4], [4], [4]], [rows.call("moods"), rows.call("faction_moods"), rows.call("week_moods")], "Alice's, the latest, whoever comes first in the account"
    irestart
    a = reload_player("Alice", "laurels:hall")
    @as.rebuild_boards!("test")
    assert_equal [[4], [4], [4]], [rows.call("moods"), rows.call("faction_moods"), rows.call("week_moods")], "the same after a restart and a rebuild"
  end

  def test_excluded_characters_add_nothing_to_an_accounts_achievements
    iboot
    a = player("Alice", "laurels:hall")
    tess = alt!("Tess", "alice")
    tess.set_flag("test_character")
    @as.doc_for(tess)
    find!(tess, 50)
    assert earned?(tess, :house_points), "the account has it: its own records count everything"
    @as.sample!(a)
    pts = board("house_points")["rows"].find { |r| r["subject"] == "a:alice" }
    assert_nil(pts && pts["value"].to_i >= 40 ? pts : nil, "but an achievement a test character earned for the account is not ranked")
    irestart
    a = reload_player("Alice", "laurels:hall")
    @as.sample!(a)
    pts = board("house_points")["rows"].find { |r| r["subject"] == "a:alice" }
    assert_nil(pts && pts["value"].to_i >= 40 ? pts : nil)
    # earned by an eligible character, it is
    @as.revoke_achievement!("test", a, ach("house_points"))
    @as.grant_achievement!("test", a, ach("house_points"))
    @as.sample!(a)
    assert_operator board("house_points")["rows"].find { |r| r["subject"] == "a:alice" }["value"], :>=, 40
  end
end
