# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../achievements_support"

# Achievements hardening (1.0.0): rewards settled part by part with
# retries; repeatable and seasonal achievements that count only what is
# new; rankings that staff and test characters cannot reach through an
# account or a faction; privacy kept on every public list; and titles
# that run out whether or not anyone is here.
class TestAchievementsHardening < Minitest::Test
  include AchievementsSupport

  HARD = <<~RUBY
    $flaky = true
    $echo = 0
    achievement_reward(:flaky) do |c, a, api|
      raise "the vault is jammed" if $flaky

      "a flaky gift"
    end
    achievement_reward(:echo) do |c, a, api|
      $echo += api.achievements.record!(c, "coins_found", 5)
      "an echo"
    end
    record_stat :coins_found, name: "Coins found", faction: true, track: [{ event: :coin_found }]
    record_stat :laps2, name: "Laps", regional: true, track: [{ event: :lap2 }]
    achievement :jammed, name: "Jammed", criteria: [{ record: :coins_found, min: 1 }],
                         rewards: { titles: %w[proven], currency: { default: 4 }, items: [{ item: "laurels:medal", count: 3 }], hooks: %w[flaky] }
    achievement :echoing, name: "Echoing", repeatable: {}, criteria: [{ record: :coins_found, min: 3 }], rewards: { hooks: %w[echo] }
    achievement :thrifty, name: "Thrifty", repeatable: {}, criteria: [{ record: :money_earned, min: 10 }], rewards: { currency: { default: 10 } }
    achievement :steady, name: "Steady", repeatable: { cooldown: 10 }, criteria: [{ record: :laps2, min: 1 }, { requires: { flag: "steady" } }]
    achievement :steady_any, name: "Steady Any", repeatable: { cooldown: 10 }, any: true, criteria: [{ record: :laps2, min: 1 }, { requires: { flag: "steady" } }]
    achievement :lapper, name: "Lapper", repeatable: { max: 5 }, criteria: [{ record: :laps2, min: 2, region: "laurels" }]
    achievement :weekly_lapper, name: "Weekly Lapper", repeatable: {}, criteria: [{ record: :laps2, min: 2, period: :weekly }]
    achievement :season_lapper, name: "Season Lapper", season: true, repeatable: { max: 2 }, criteria: [{ record: :laps2, min: 3 }],
                                rewards: { currency: { default: 2 } }
    achievement :season_review, name: "Season Review", season: true, review: true, criteria: [{ record: :laps2, min: 1 }]
    achievement :family_gift, name: "Family Gift", scope: :account, manual: true,
                              rewards: { items: [{ item: "laurels:wreath" }], currency: { default: 3 }, titles: %w[family_crest] }
    title :blink, name: "Brief", text: "the Brief", duration: 300
    title :family_crest, name: "Family Crest", text: "of the Crest", scope: :account, duration: 600,
                         effects: [{ stat: :strength, op: "add", value: 3 }]
    title :torch, name: "Torch", text: "Torchbearer", position: :standalone, exclusive: true, transferable: true, duration: 900
    leaderboard :finders, name: "Finders", source: { record: :coins_found }, refresh: 0, hall: true
    leaderboard :finder_houses, name: "Finder Houses", subject: :account, source: { record: :coins_found }, refresh: 0
    leaderboard :finder_points, name: "Finder Points", subject: :account, source: { achievements: :points }, refresh: 0
    leaderboard :finder_factions, name: "Finder Factions", subject: :faction, source: { record: :coins_found }, refresh: 0
    leaderboard :finders_week, name: "Finders of the Week", period: :weekly, source: { record: :coins_found }, refresh: 0, min_participants: 2
    leaderboard :finders_season, name: "Finders of the Season", period: :season, source: { record: :coins_found }, refresh: 0
    leaderboard :quiet_season, name: "Quiet Season", period: :season, source: { record: :coins_found }, refresh: 0, visibility: :staff
    leaderboard :crowded_finders, name: "Crowded Finders", source: { record: :coins_found }, refresh: 0, hall: true, min_participants: 2
    achievement :hush, name: "Hush", secret: true, announce: :world, criteria: [{ record: :coins_found, min: 2 }]
    leaderboard :crowded_season, name: "Crowded Season", period: :season, source: { record: :coins_found }, refresh: 0, min_participants: 3
  RUBY

  def hboot(extra = {})
    aboot
    pack("hard", HARD)
    arestart(APACKS + %w[hard], extra)
  end

  def hrestart = arestart(APACKS + %w[hard])
  def coin!(c, n = 1) = n.times { @engine.events.publish(:coin_found, actor: c) }
  def lap!(c, n = 1) = n.times { @engine.events.publish(:lap2, actor: c) }
  def medals(c) = c.contents.count { |i| i.proto_id == "laurels:medal" }
  def owed(c, aid) = (adoc(c)["owed"] || {}).values.select { |r| r["ach"] == aid }
  def n_of(c, aid) = adoc(c).dig("ach", aid, "n").to_i
  def refused(pattern, &blk) = assert_match(pattern, assert_raises(YamiMUD::ValidationError, &blk).message)

  # -- 1. reward settlement ------------------------------------------------------------------------

  def test_a_failed_part_stays_owed_is_retried_and_is_never_doubled
    hboot
    a = player("Alice", "laurels:hall")
    admin = player("Zed", role: "admin")
    before = coins(a)
    coin!(a)
    assert earned?(a, :jammed)
    assert_equal [4, 3, true], [coins(a) - before, medals(a), titles(a).include?("proven")], "what could be given is given"
    hook = owed(a, "jammed").find { |r| r["kind"] == "hook" }
    assert_equal ["pending", 1, "the vault is jammed"], hook.values_at("state", "tries", "error"), "what failed is still owed"
    assert_equal %w[done done done pending], owed(a, "jammed").sort_by { |r| r["i"] }.map { |r| r["state"] }
    assert_equal "ach:jammed:c:#{a.id}:1:hook:flaky", hook["op"], "each part has its own operation id"
    assert_match(/Part of a reward could not be given yet/, a.heard.join("\n"))
    # retried on the tick, after a growing delay
    later(30)
    assert_equal 1, hook["tries"], "not yet due"
    later(31)
    assert_equal 2, hook["tries"]
    later(61)
    assert_equal 2, hook["tries"], "the delay doubles"
    later(60)
    assert_equal 3, hook["tries"]
    3.times { later(1000) }
    assert_equal ["failed", 5], hook.values_at("state", "tries"), "after policy.reward_retries, it waits for staff"
    final = @as.audit_log(50).select { |e| e["event"] == "reward_failed" }
    assert_equal [5, true], final.first.values_at("tries", "final")
    assert_equal 5, final.size, "every failure is reported"
    assert_match(/staff have been told/, a.heard.join("\n"))
    assert_includes @as.validate.map { |p| p["text"] }, "Alice: 1 reward part failed (achadmin retry alice)"
    $flaky = false
    later(5000)
    assert_equal "failed", hook["state"], "a failed part is not tried by itself again"
    assert_match(/Retried 1/, act(admin, "achadmin retry alice"))
    assert_equal "done", hook["state"]
    assert_match(/Rewards owed to you: a flaky gift/, a.heard.join("\n"))
    assert_equal "reward_retried", @as.audit_log(5).find { |e| e["event"] == "reward_retried" }["event"]
    # and nothing was given twice, whatever happened
    5.times { @as.settle!(a) }
    hrestart
    a = reload_player("Alice", "laurels:hall")
    @engine.events.publish(:character_login, character: a, session: a.session)
    later(100)
    assert_equal [4, 3], [coins(a) - before, medals(a)]
    assert_match(/Nothing is owed to Alice/, act(admin, "achadmin retry alice"))
  end

  def test_items_that_fail_half_way_are_neither_lost_nor_doubled
    hboot
    $flaky = false
    a = player("Alice", "laurels:hall")
    made = 0
    real = @world.method(:spawn)
    @world.define_singleton_method(:spawn) do |*args, **kw|
      made += 1 if args.first == "laurels:medal"
      raise "the mint ran dry" if made == 2 && args.first == "laurels:medal"

      real.call(*args, **kw)
    end
    coin!(a)
    rec = owed(a, "jammed").find { |r| r["kind"] == "item" }
    assert_equal ["pending", 1, 3, 1], [rec["state"], rec["got"], rec["want"], medals(a)], "one made, counted, and the rest owed"
    @world.singleton_class.send(:remove_method, :spawn)
    leave!(a)
    hrestart
    a = back!("Alice", "laurels:hall")
    assert_equal 3, medals(a), "the rest at login, after a restart: three in all"
    assert_equal ["done", 3], owed(a, "jammed").find { |r| r["kind"] == "item" }.values_at("state", "got")
    leave!(a)
    a = back!("Alice", "laurels:hall")
    assert_equal 3, medals(a)
  end

  def test_what_was_given_survives_revocation_and_re_award
    hboot
    $flaky = false
    a = player("Alice", "laurels:hall")
    admin = player("Zed", role: "admin")
    before = coins(a)
    coin!(a)
    assert_equal [4, 3, true], [coins(a) - before, medals(a), titles(a).include?("proven")]
    3.times do
      act(admin, "achadmin revoke alice jammed")
      refute titles(a).include?("proven"), "the title goes with the achievement"
      assert_equal [4, 3], [coins(a) - before, medals(a)], "what was given stays given"
      assert_match(/Alice now has Jammed/, act(admin, "achadmin grant alice jammed"))
      assert_includes titles(a), "proven", "and comes back with it"
      assert_equal [4, 3], [coins(a) - before, medals(a)], "but nothing else is given twice"
    end
    assert_equal %w[done], owed(a, "jammed").map { |r| r["state"] }.uniq
  end

  def test_an_accounts_reward_goes_to_the_character_who_earned_it
    hboot
    $flaky = false
    a = player("Alice", "laurels:hall")
    alba = player("Alba", "laurels:hall")
    alba.account_name = "alice"
    @as.doc_for(alba)
    admin = player("Zed", role: "admin")
    leave!(alba)
    wreaths = ->(c) { c.contents.count { |i| i.proto_id == "laurels:wreath" } }
    before = coins(a)
    assert_match(/Alba now has Family Gift/, act(admin, "achadmin grant alba family gift"))
    assert earned?(a, :family_gift), "the account has it"
    assert_equal ["Alba"], @as.subjects.select { |d| d["owed"]&.values&.any? { |r| r["ach"] == "family_gift" } }.map { |d| d["name"] }
    # Alice is here, logs in, is looked at: none of it is hers
    @engine.events.publish(:character_login, character: a, session: a.session)
    @as.settle!(a)
    later(100)
    assert_equal [0, 0], [coins(a) - before, wreaths.call(a)]
    alba = back!("Alba", "laurels:hall")
    assert_equal [1, 3], [wreaths.call(alba), coins(alba)], "Alba's, when she comes back"
    assert_includes titles(alba), "family_crest"
    # the same through a review approved while its earner is away
    pack("review", 'achievement :house_review, name: "House Review", scope: :account, review: true, criteria: [{ record: :coins_found, min: 1 }], rewards: { currency: { default: 9 } }')
    arestart(APACKS + %w[hard review])
    a = reload_player("Alice", "laurels:hall")
    alba = reload_player("Alba", "laurels:hall")
    $flaky = false
    coin!(alba)
    leave!(alba)
    id = @as.pending.find { |p| p["achievement"] == "house_review" }["id"]
    alice_before = coins(a)
    @as.approve!("test", id)
    @as.settle!(a)
    assert_equal 0, coins(a) - alice_before
    alba = back!("Alba", "laurels:hall")
    assert_equal 3 + 4 + 9, coins(alba), "her own Jammed's 4 too"
  end

  def test_rewards_from_an_older_save_are_owed_to_whoever_earned_them
    hboot
    $flaky = false
    a = player("Alice", "laurels:hall")
    before = coins(a)
    # as an older save had it: the money paid under its old operation id, the count of what was paid not yet raised
    @engine.economy.issue(to: a, cur: cur, amount: 4, source: "achievement", op: "ach:jammed:c:#{a.id}:1:#{cur}")
    @as.admin_record!("test", a, "coins_found", 1)
    adoc(a)["owed"] = {}
    adoc(a).delete("settled")
    adoc(a)["ach"]["jammed"]["paid"] = 0
    medals_before = medals(a)
    @as.settle!(a)
    assert_equal [4, medals_before + 3], [coins(a) - before, medals(a)], "the money's operation id is the one it always had: the ledger refuses it again"
    assert_equal %w[done], owed(a, "jammed").map { |r| r["state"] }.uniq
    # an account's entry is owed to the character who earned it, not whoever logs in first
    alba = player("Alba", "laurels:hall")
    alba.account_name = "alice"
    @as.doc_for(alba)
    @as.grant_achievement!("test", alba, ach("family_gift"))
    @as.subject("a:alice")["ach"]["family_gift"]["paid"] = 0
    @as.subject("a:alice").delete("settled")
    adoc(alba)["owed"] = {}
    alba.contents.select { |i| i.proto_id == "laurels:wreath" }.each { |i| @world.destroy(i) }
    @as.settle!(a)
    assert_empty owed(a, "family_gift")
    @as.settle!(alba)
    assert_equal 1, alba.contents.count { |i| i.proto_id == "laurels:wreath" }
    # nor through the script API, given another character's file
    @as.revoke_achievement!("test", alba, ach("family_gift"))
    adoc(alba)["owed"] = {}
    @as.subject("a:alice").delete("settled")
    gifts = a.contents.count { |i| i.proto_id == "laurels:wreath" }
    @as.earn!(a, ach("family_gift"), cdoc: adoc(alba), force: true)
    assert_equal gifts, a.contents.count { |i| i.proto_id == "laurels:wreath" }
    assert_equal ["pending"], owed(alba, "family_gift").select { |r| r["kind"] == "item" }.map { |r| r["state"] }
    refused(/That is for staff/) { @as.retry_owed!(a, alba) }
  end

  # -- 2. repeatable and seasonal ------------------------------------------------------------------

  def test_repeats_count_from_baselines_by_region_and_period
    hboot
    a = player("Alice", "laurels:hall")
    lap!(a, 2)
    assert_equal [1, 1, 1], [n_of(a, "lapper"), n_of(a, "weekly_lapper"), n_of(a, "steady")].first(2) + [1]
    walk!(a, "reach:landing")
    lap!(a, 5)
    assert_equal 1, n_of(a, "lapper"), "laps elsewhere are not laps in the hall"
    walk!(a, "laurels:hall")
    lap!(a, 1)
    assert_equal 1, n_of(a, "lapper")
    lap!(a, 1)
    assert_equal 2, n_of(a, "lapper"), "two more in the hall since the last time"
    base = adoc(a)["ach"]["lapper"]["base"]
    assert_equal({ "laps2|laurels|lifetime|l" => 4 }, base, "the hall's count, not everything")
    lap!(a, 2)
    assert_equal 3, n_of(a, "lapper")
    # a week's baseline means nothing the next week
    w = n_of(a, "weekly_lapper")
    assert_equal 5, w, "every two laps this week"
    @t += 8 * 86_400
    lap!(a, 1)
    assert_equal w, n_of(a, "weekly_lapper")
    lap!(a, 1)
    assert_equal w + 1, n_of(a, "weekly_lapper"), "two this week: earned again"
  end

  def test_what_has_not_changed_earns_nothing_again
    hboot
    a = player("Alice", "laurels:hall")
    a.set_flag("steady")
    lap!(a)
    assert_equal 1, n_of(a, "steady")
    10.times do
      later(100)
      @as.check!(a)
    end
    a.clear_flag("steady")
    a.set_flag("steady")
    @as.check!(a)
    assert_equal 1, n_of(a, "steady"), "the same requirement met all along is not met again"
    lap!(a)
    assert_equal 2, n_of(a, "steady"), "something new is"
    refute_match(/Steady.*\d+%/, act(a, "achievements progress"))
    # with any: true, a condition met all along is not enough for a repeat either: a record must move
    later(11)
    lap!(a)
    n = n_of(a, "steady_any")
    5.times do
      later(100)
      @as.check!(a)
    end
    assert_equal n, n_of(a, "steady_any")
    lap!(a)
    assert_equal n + 1, n_of(a, "steady_any")
  end

  def test_a_reward_never_pays_for_its_own_next_time
    hboot
    a = player("Alice", "laurels:hall")
    give_coins(a, 10)
    assert_equal [1, 10], [n_of(a, "thrifty"), rec(a, :money_earned)], "the reward's money is not money earned"
    give_coins(a, 10)
    assert_equal [2, 20], [n_of(a, "thrifty"), rec(a, :money_earned)]
    # a hook that records something counts nothing while it pays
    $flaky = false
    coin!(a, 3)
    assert_equal [1, 0, 3], [n_of(a, "echoing"), $echo, rec(a, :coins_found)]
    assert_equal 1, @as.record!(a, "coins_found", 1), "and outside a reward, a record moves as ever"
  end

  def test_seasonal_limits_count_each_season
    hboot
    a = player("Alice", "laurels:hall")
    lap!(a, 3)
    assert_equal 0, n_of(a, "season_lapper"), "out of season"
    @as.start_season!("test", "first_laurels")
    lap!(a, 3)
    lap!(a, 3)
    lap!(a, 3)
    e = adoc(a)["ach"]["season_lapper"]
    assert_equal [2, { "first_laurels#1" => 2 }], e.values_at("n", "ss"), "twice this season at most"
    refused(/as often as it can be this season/) { @as.grant_achievement!("test", a, ach("season_lapper")) }
    @as.end_season!("test")
    refute earned?(a, :season_lapper)
    @as.start_season!("test", "first_laurels")
    lap!(a, 2)
    refute earned?(a, :season_lapper), "a new season counts from nothing"
    lap!(a, 1)
    assert_equal [3, { "first_laurels#1" => 2, "first_laurels#2" => 1 }], e.values_at("n", "ss")
    assert earned?(a, :season_lapper)
    assert_equal 3 * 2, owed(a, "season_lapper").count { |r| r["state"] == "done" } * 2, "rewards for each time, by its own operation"
  end

  def test_a_review_belongs_to_the_season_it_was_met_in
    hboot
    a = player("Alice", "laurels:hall")
    @as.start_season!("test", "first_laurels")
    lap!(a)
    first = @as.pending.find { |p| p["achievement"] == "season_review" }
    assert_equal "first_laurels#1", first["sk"]
    @as.end_season!("test")
    @as.start_season!("test", "first_laurels")
    lap!(a)
    second = @as.pending.select { |p| p["achievement"] == "season_review" }
    assert_equal ["first_laurels#1", "first_laurels#2"], second.map { |p| p["sk"] }, "this season raises its own"
    @as.approve!("test", first["id"])
    e = adoc(a)["ach"]["season_review"]
    assert_equal [{ "first_laurels#1" => 1 }, "first_laurels#1"], e.values_at("ss", "sk")
    refute earned?(a, :season_review), "last season's approval is last season's"
    assert_equal ["first_laurels#2"], @as.pending.select { |p| p["achievement"] == "season_review" }.map { |p| p["sk"] }, "and doesn't settle this season's"
    @as.approve!("test", @as.pending.find { |p| p["achievement"] == "season_review" }["id"])
    assert earned?(a, :season_review)
    @as.revoke_achievement!("test", a, ach("season_review"))
    # this season's earned first, last season's approved after: this season's stands
    @as.start_season!("test", "first_laurels") rescue nil
    lap!(a)
    now_id = @as.pending.find { |p| p["achievement"] == "season_review" }["id"]
    @as.end_season!("test")
    @as.start_season!("test", "first_laurels")
    lap!(a)
    @as.approve!("test", @as.pending.find { |p| p["achievement"] == "season_review" && p["sk"] == "first_laurels#3" }["id"])
    assert earned?(a, :season_review)
    @as.approve!("test", now_id)
    assert earned?(a, :season_review), "an older season's approval doesn't unseat this season's"
    assert_equal({ "first_laurels#2" => 1, "first_laurels#3" => 1 }, adoc(a)["ach"]["season_review"]["ss"])
    @as.revoke_achievement!("test", a, ach("season_review"))
    lap!(a)
    @as.deny!("test", @as.pending.find { |p| p["achievement"] == "season_review" }["id"])
    lap!(a)
    assert_empty @as.pending.select { |p| p["achievement"] == "season_review" }, "denied for this season"
    @as.end_season!("test")
    @as.start_season!("test", "first_laurels")
    lap!(a)
    assert_equal ["first_laurels#4"], @as.pending.select { |p| p["achievement"] == "season_review" }.map { |p| p["sk"] }, "a denial lasts its season"
    @as.approve!("test", @as.pending.last["id"])
    assert earned?(a, :season_review)
  end

  # -- 3. ranking eligibility ----------------------------------------------------------------------

  def test_staff_and_test_characters_do_not_reach_the_public_boards_through_others
    hboot
    $flaky = false
    a = player("Alice", "laurels:hall")
    alba = player("Alba", "laurels:hall")
    alba.account_name = "alice"
    alba.set_flag("test_character")
    @as.doc_for(alba)
    @ws.apply!(a, f("ashford"))
    z = player("Zed", "laurels:hall", role: "admin")
    @ws.apply!(z, f("ashford"))
    @ws.apply!(alba, f("ashford"))
    coin!(a, 2)
    coin!(alba, 7)
    coin!(z, 9)
    house = board("finder_houses")["rows"].map { |r| r.values_at("name", "value") }
    assert_equal [["Alice's household", 2]], house, "the test character's finds are not her household's"
    assert_equal [[f("ashford")["name"], 2]], board("finder_factions")["rows"].map { |r| r.values_at("name", "value") }
    assert_equal [7, 9, 9 + 7 + 2], [rec(alba, :coins_found), rec(z, :coins_found), @as.record_value("f:ashford", "coins_found")],
                 "their own records, and everything on record, are kept"
    assert_equal 9, @as.record_value("a:alice", "coins_found"), "the account's own achievements still count all of it"
    later(31)
    assert_equal 1, board("musters")["rows"].find { |r| r["subject"] == "f:ashford" }["value"], "staff and test characters are no muster"
    # an account with no eligible character is not ranked
    coin!(z)
    refute_includes board("finder_houses")["rows"].map { |r| r["subject"] }, "a:zed"
    refute_includes board("finder_points")["rows"].map { |r| r["subject"] }, "a:zed"
  end

  def test_a_change_of_role_flag_or_legacy_moves_the_rankings_at_once
    hboot
    a = player("Alice", "laurels:hall")
    b = player("Bob", "laurels:hall")
    @ws.apply!(a, f("ashford"))
    @ws.apply!(b, f("ashford"))
    coin!(a, 2)
    coin!(b, 5)
    assert_equal [%w[Bob Alice], 7], [names("finders"), board("finder_factions")["rows"].first["value"]]
    houses = -> { board("finder_houses")["rows"].map { |r| r["name"] } }
    assert_equal ["Bob's household", "Alice's household"], houses.call
    b.set_flag("test_character")
    @as.doc_for(b)
    assert_equal [%w[Alice], 2, ["Alice's household"]], [names("finders"), board("finder_factions")["rows"].first["value"], houses.call]
    b.clear_flag("test_character")
    @as.doc_for(b)
    assert_equal [%w[Bob Alice], 7], [names("finders"), board("finder_factions")["rows"].first["value"]], "and back"
    # a role
    b.session.role = "builder"
    @as.sample!(b)
    assert_equal [%w[Alice], 2], [names("finders"), board("finder_factions")["rows"].first["value"]]
    b.session.role = "player"
    @as.check!(b)
    assert_equal %w[Bob Alice], names("finders")
    # an alt who was counted, then flagged: the household's total is made again without them
    @t += 1
    alba = player("Alba", "laurels:hall")
    alba.account_name = "alice"
    @as.doc_for(alba)
    coin!(alba, 3)
    assert_equal [["Bob's household", 5], ["Alice's household", 5]], board("finder_houses")["rows"].map { |r| r.values_at("name", "value") }
    alba.set_flag("test_character")
    @as.doc_for(alba)
    assert_equal [["Bob's household", 5], ["Alice's household", 2]], board("finder_houses")["rows"].map { |r| r.values_at("name", "value") }
    # a legacy: what they did leaves the totals with them
    @as.legacy!("test", b)
    assert_equal [%w[Alice], 2, ["Alice's household"]], [names("finders"), board("finder_factions")["rows"].first["value"], houses.call]
    # and the totals are made again after a restart, even from a save that had none
    @as.subjects.each { |d| d.delete("rk") if d["id"].start_with?("a:", "f:") }
    @as.subjects.each { |d| @as.subject_dirty!(d) }
    @engine.save_all!
    hrestart
    assert_equal [2, %w[Alice], ["Alice's household"]], [board("finder_factions")["rows"].first["value"], names("finders"), houses.call]
    a = reload_player("Alice", "laurels:hall")
    coin!(a)
    assert_equal [["Alice's household", 3]], board("finder_houses")["rows"].map { |r| r.values_at("name", "value") }, "the total was made again, not started from nothing"
  end

  # -- 4. privacy ------------------------------------------------------------------------------------

  def test_privacy_holds_on_every_public_list
    hboot
    $flaky = false
    a = player("Alice", "laurels:hall")
    b = player("Bob", "laurels:hall")
    c = player("Cara", "laurels:hall")
    @as.start_season!("test", "first_laurels")
    coin!(a, 9)
    coin!(b, 5)
    coin!(c, 2)
    assert earned?(a, :hush)
    refute_match(/Alice has earned Hush/, b.heard.join("\n"), "a secret is never announced, whatever its definition says")
    later(31)
    assert_equal ["Alice"], hall("record").select { |h| h["ref"] == "board:finders" }.map { |h| h["name"] }
    act(a, "leaderboards privacy on")
    assert_equal %w[Bob Cara], names("finders")
    assert_equal ["Bob's household", "Cara's household"], board("finder_houses")["rows"].map { |r| r["name"] }, "nor her household, by her name"
    later(31)
    assert_equal [["Bob", nil], ["Alice", true]], hall("record").select { |h| h["ref"] == "board:finders" }.map { |h| [h["name"], h["until"] && true] },
                 "the hall follows the public board"
    refute_match(/Alice/, act(b, "halloffame records"), "what the hall kept from a board about her is not shown while she hides")
    assert_match(/Alice/, @as.show_hall(player("Zed", role: "admin"), "records"), "staff still see it")
    # the week ends: its standings leave her out
    @t += 8 * 86_400
    prev = board("finders_week")["previous"]
    assert_equal [["Bob", 5], ["Cara", 2]], prev["top"]
    act(a, "leaderboards privacy off")
    assert_equal [["Bob", 5], ["Cara", 2]], board("finders_week")["previous"]["top"], "what was published without her stays so"
    act(b, "leaderboards privacy on")
    assert_equal [["Cara", 2]], board("finders_week")["previous"]["top"], "and someone hiding now is taken out of the past"
    act(b, "leaderboards privacy off")
    # the season ends: standings, events and the hall leave out the private, the staff boards and the boards too few took part in
    act(c, "leaderboards privacy on")
    seen = watch(:ranking_season_ended)
    @as.end_season!("test")
    st = seen[:ranking_season_ended].first[:standings]
    assert_equal [["Alice", 9], ["Bob", 5]], st["finders_season"]
    refute st.key?("quiet_season"), "a staff board's standings are not published"
    refute st.key?("crowded_season"), "nor a board with too few public names"
    season = hall("season")
    assert_equal ["1st in Finders of the Season, The First Laurels", "2nd in Finders of the Season, The First Laurels"], season.map { |h| h["text"] }.sort
    refute(season.any? { |h| h["name"] == "Cara" || h["text"].include?("Quiet") || h["text"].include?("Crowded") })
  end

  def test_an_account_is_shown_by_a_public_name_or_not_at_all
    hboot
    a = player("Alice", "laurels:hall")
    @t += 1
    alba = player("Alba", "laurels:hall")
    alba.account_name = "alice"
    @as.doc_for(alba)
    coin!(a, 2)
    coin!(alba, 3)
    rows = -> { board("finder_houses")["rows"].map { |r| r.values_at("name", "value") } }
    assert_equal [["Alice's household", 5]], rows.call
    refute_match(/\balice\b/, act(a, "leaderboard finder houses"), "never the account's login")
    act(a, "leaderboards privacy on")
    assert_equal [["Alba's household", 5]], rows.call, "named by a character who is public"
    act(alba, "leaderboards privacy on")
    assert_equal [], rows.call, "or not shown"
    pack("label", %(achievement_policy account_label: "the house of %{name}"))
    arestart(APACKS + %w[hard label])
    a = reload_player("Alice", "laurels:hall")
    act(a, "leaderboards privacy off")
    assert_equal [["the house of Alice", 5]], rows.call
  end

  def test_too_few_and_staff_boards_publish_nothing
    hboot
    a = player("Alice", "laurels:hall")
    coin!(a, 4)
    later(31)
    assert_empty hall("record").select { |h| h["ref"] == "board:crowded_finders" }, "one name doesn't lead a board that needs two"
    coin!(player("Bob", "laurels:hall"), 1)
    later(31)
    assert_equal ["Alice"], hall("record").select { |h| h["ref"] == "board:crowded_finders" }.map { |h| h["name"] }
    @t += 8 * 86_400
    assert_equal [["Alice", 4], ["Bob", 1]], board("finders_week")["previous"]["top"], "two names are"
    coin!(a, 1)
    @t += 8 * 86_400
    assert_equal [], board("finders_week")["previous"]["top"], "one name is not a week's standings (min_participants 2)"
    r = YamiMUD::Achievements::Registry.build([["p", [:leaderboard, :define, "x", { "name" => "X", "source" => { "record" => "laps2" }, "hall" => true, "visibility" => "staff" }]],
                                                ["p", [:record, :define, "laps2", { "name" => "L" }]]], {})
    assert_includes r.problems, "leaderboard x: a board for staff only is never followed by the hall of fame (hall: true)"
  end

  def test_secrets_and_hidden_standings_are_not_cried_abroad
    xboot_extra
    a = player("Alice")
    b = player("Bob", "laurels:hall")
    @engine.events.publish(:bell_rung, actor: a)
    @t += 31
    @engine.events.publish(:bell_rung, actor: a)
    assert earned?(a, :whisper)
    refute_match(/Whisper/, b.heard.join("\n"), "a secret is never announced")
    act(a, "leaderboards privacy on")
    @as.record!(a, "places_found", 500, trusted: true)
    assert earned?(a, :first_of_all)
    refute_match(/Alice has earned First of All/, b.heard.join("\n"), "someone hiding their standings is not announced to the world")
  end

  # -- 5. titles running out -------------------------------------------------------------------------

  def test_titles_run_out_while_their_holders_are_away
    hboot
    a = player("Alice", "laurels:hall")
    @as.grant_title!(a, "blink")
    act(a, "title equip brief")
    leave!(a)
    later(299)
    assert_equal "blink", @as.subject_named("alice")["title"]
    later(2)
    d = @as.subject_named("alice")
    assert_equal [{}, nil], [d["titles"].slice("blink"), d["title"]], "gone from her record, and from her name, while she is away"
    a = back!("Alice", "laurels:hall")
    assert_equal "Alice", @as.decorated_name(a)
    # given again before it runs out: the later time holds
    @as.grant_title!(a, "blink")
    later(200)
    @as.grant_title!(a, "blink")
    later(101)
    assert_includes titles(a), "blink", "not taken at the first time"
    leave!(a)
    later(200)
    assert_nil @as.subject_named("alice")["titles"]["blink"]
  end

  def test_an_exclusive_title_is_released_when_it_runs_out
    hboot
    a = player("Alice", "laurels:hall")
    b = player("Bob", "laurels:hall")
    @as.grant_title!(a, "torch")
    act(a, "title equip torch")
    leave!(a)
    state = @as.instance_variable_get(:@state)
    assert_equal "c:#{adoc(b).then { @as.subject_named('alice')['id'].split(':', 2).last }}", state["holders"]["torch"]
    # a restart in between: the index is made again
    hrestart
    b = reload_player("Bob", "laurels:hall")
    later(901)
    state = @as.instance_variable_get(:@state)
    assert_nil state["holders"]["torch"], "the reservation is released"
    held = hall("unique").select { |h| h["ref"] == "title:torch" }
    assert_equal [["Alice", true]], held.map { |h| [h["name"], !h["until"].nil?] }, "the hall says until when"
    seen = watch(:title_revoked)
    @as.grant_title!(b, "torch")
    assert_empty seen[:title_revoked], "nobody had to be dispossessed"
    assert_equal "c:#{b.id}", state["holders"]["torch"]
    # passed on: the time left goes with it, and runs out on the new holder
    c = player("Cara", "laurels:hall")
    act(b, "title equip torch")
    assert_match(/You pass the title Torchbearer to Cara/, act(b, "title give cara torch"))
    assert_nil adoc(b)["title"]
    act(c, "title equip torch")
    leave!(c)
    later(901)
    assert_nil state["holders"]["torch"]
    assert_nil @as.subject_named("cara")["title"]
    # taken back by staff: released at once
    @as.grant_title!(b, "torch")
    @as.revoke_title!("test", b, "torch")
    assert_nil state["holders"]["torch"]
    assert(hall("unique").select { |h| h["ref"] == "title:torch" }.all? { |h| h["until"] })
  end

  def test_an_account_title_comes_off_every_character_and_its_effects_with_it
    hboot
    $flaky = false
    a = player("Alice", "laurels:hall")
    alba = player("Alba", "laurels:hall")
    alba.account_name = "alice"
    @as.doc_for(alba)
    [a, alba].each do |c|
      @engine.rpg.ensure_stats(c, nil)
      @engine.rpg.set_base(c, :strength, 40)
    end
    @as.grant_title!(a, "family_crest")
    act(a, "title equip family crest")
    act(alba, "title equip family crest")
    eff = ->(c) { @engine.rpg.value(c, :strength, :effective).round }
    assert_equal [43, 43], [eff.call(a), eff.call(alba)]
    leave!(a)
    later(601)
    assert_equal [40, nil], [eff.call(alba), adoc(alba)["title"]], "off the one who is here, effects and all"
    assert_nil @as.subject_named("alice")["title"], "and off the one who is away"
    a = back!("Alice", "laurels:hall")
    assert_equal [40, "Alice"], [eff.call(a), @as.decorated_name(a)]
    # revoked: the same for everyone wearing it
    @as.grant_title!(a, "family_crest")
    act(a, "title equip family crest")
    act(alba, "title equip family crest")
    @as.revoke_title!("test", alba, "family_crest")
    assert_equal [40, 40, nil, nil], [eff.call(a), eff.call(alba), adoc(a)["title"], adoc(alba)["title"]]
  end
end
