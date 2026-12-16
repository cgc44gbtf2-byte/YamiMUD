# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../achievements_support"

# Leaderboards and the hall of fame (1.0.0): order, ties, minimums,
# pages, periods, regions, subjects, natural against effective
# statistics, privacy, who is left out, the cache, records held and once
# held, legacies and staff's own entries.
class TestAchievementsRankings < Minitest::Test
  include AchievementsSupport

  def crowd(n, room = "sanctum:hall") = Array.new(n) { |i| player("P#{('a'.ord + i).chr}", room) }

  def test_order_ties_minimums_and_pages
    xboot_extra
    a, b, c, d = %w[Alice Bob Cara Dan].map { |n| player(n) }
    fish!(a, 5, weight: 9)
    fish!(b, 7, weight: 4)
    @t += 1
    fish!(c, 5, weight: 9)
    fish!(d, 1, weight: 6)
    assert_equal [["Bob", 7, 1], ["Alice", 5, 2], ["Cara", 5, 2], ["Dan", 1, 4]], board("anglers")["rows"].map { |r| r.values_at("name", "value", "rank") },
                 "a tie shares a rank, and the next rank is skipped"
    assert_equal %w[Alice Cara Dan], names("big_fish"), "below its minimum nobody is listed; ties go to whoever got there first"
    fish!(b, 1, weight: 20)
    assert_equal %w[Bob Alice Cara], names("big_fish"), "it shows its three best"
    assert_equal 3, board("big_fish")["total"]
    # ties: earliest
    @as.record!(b, "foes_defeated", 1)
    @t += 5
    @as.record!(a, "foes_defeated", 1)
    assert_equal [["Bob", 1], ["Alice", 2]], board("laurels")["rows"].first(2).map { |r| r.values_at("name", "rank") }, "the same points: who had them first"
    # pages
    crowd(23).each_with_index { |p, i| fish!(p, 10 + i) }
    p1 = board("anglers")
    assert_equal [27, 3, 10, 1], [p1["total"], p1["pages"], p1["rows"].size, p1["page"]]
    assert_equal ["Pw", 32], p1["rows"].first.values_at("name", "value")
    p3 = board("anglers", nil, page: 3)
    assert_equal [7, "Dan"], [p3["rows"].size, p3["rows"].last["name"]]
    assert_equal 3, board("anglers", nil, page: 99)["page"], "a page past the end is the last"
    out = act(d, "leaderboard anglers 3")
    assert_match(/Anglers.*page 3 of 3/, out)
    assert_match(/27th\s+Dan\s+1 fish/, out)
    out = act(d, "leaderboard anglers")
    assert_match(/You are 27th with 1\./, out, "where the viewer stands, though not on this page")
    assert_equal({ "rank" => 27, "value" => 1, "subject" => "c:#{d.id}" }, board("anglers", d)["me"])
    assert_match(/no leaderboard called nonsense/, act(d, "leaderboard nonsense"))
    assert_match(/Anglers\s+P/, act(d, "leaderboards"))
    # lowest first
    @engine.events.publish(:lap_run, actor: a)
    assert_equal ["Alice"], names("least_laps")
  end

  def test_periods_roll_over_and_keep_what_was
    aboot
    a = player("Alice")
    b = player("Bob")
    @as.record!(a, "foes_defeated", 5, trusted: true)
    @as.record!(b, "foes_defeated", 3, trusted: true)
    later(31)
    assert_equal [%w[Alice Bob], %w[Alice Bob]], [names("victors"), names("victors_week")]
    week = board("victors_week")["key"]
    later(8 * 86_400)
    assert_equal [], names("victors_week"), "a new week starts from nothing"
    refute_equal week, board("victors_week")["key"]
    assert_equal({ "key" => week, "top" => [["Alice", 5], ["Bob", 3]] }, board("victors_week")["previous"])
    assert_match(/Last time \(#{week}\): 1st Alice \(5\), 2nd Bob \(3\)/, act(a, "leaderboard victors of the week"))
    assert_equal %w[Alice Bob], names("victors"), "for all time is for all time"
    @as.record!(b, "foes_defeated", 1, trusted: true)
    later(31)
    assert_equal [["Bob", 1]], board("victors_week")["rows"].map { |r| r.values_at("name", "value") }
    @as.record!(a, "money_earned", 40, trusted: true)
    assert_equal ["Alice"], names("earners")
    later(32 * 86_400)
    assert_equal [], names("earners"), "and a new month"
    # a request alone sees the new period: it does not wait for the tick
    @as.record!(a, "foes_defeated", 2, trusted: true)
    @t += 31
    assert_equal ["Alice"], names("victors_week")
    @t += 8 * 86_400
    assert_equal [], names("victors_week")
  end

  def test_regions_accounts_and_factions
    aboot
    a = player("Alice", "laurels:steps")
    b = player("Bob", "reach:landing")
    3.times { |i| walk!(a, i.even? ? "laurels:hall" : "laurels:steps") }
    5.times { |i| walk!(b, i.even? ? "reach:commons" : "reach:landing") }
    walk!(b, "laurels:steps")
    later(31)
    assert_equal [["Alice", 3], ["Bob", 1]], board("hall_visitors")["rows"].map { |r| r.values_at("name", "value") }, "only what was done in the region"
    # an account's board adds up its characters
    alt = player("Alba")
    alt.account_name = "alice"
    @as.doc_for(alt)
    @as.record!(a, "foes_defeated", 1)
    @as.record!(alt, "great_foes", 1)
    @as.record!(b, "great_foes", 1)
    later(31)
    assert_equal [["Alice's household", 30], ["Bob's household", 25]], board("houses")["rows"].map { |r| r.values_at("name", "value") },
                 "shown by a character's name, never the account's login"
    assert_equal [["Alba", 25], ["Bob", 25], ["Alice", 5]].map(&:first).sort, names("laurels").sort
    # factions
    @ws.apply!(a, f("ashford"))
    @ws.apply!(b, f("valecompact"))
    @ws.apply!(alt, f("valecompact"))
    @as.record!(a, "war_contribution", 40, trusted: true)
    @as.record!(b, "war_contribution", 10, trusted: true)
    @as.record!(alt, "war_contribution", 15, trusted: true)
    @as.record_faction!("ashford", "objectives_taken", 2)
    later(31)
    assert_equal [[f("ashford")["name"], 40], [f("valecompact")["name"], 25]], board("war_effort")["rows"].map { |r| r.values_at("name", "value") }
    assert_equal [f("valecompact")["name"], f("ashford")["name"]], names("musters").first(2), "sampled on the tick: two members against one"
    assert_equal 2, @as.record_value("f:ashford", "objectives_taken")
    assert_match(/War Effort.*you: 1st/, act(a, "leaderboards"), "a member sees where their faction stands")
    assert_match(/Faction\s+Score/, act(a, "leaderboard war effort"))
  end

  def test_natural_and_effective_statistics_are_ranked_apart
    xboot_extra
    a = player("Alice")
    b = player("Bob")
    [a, b].each { |c| @engine.rpg.ensure_stats(c, nil) }
    @engine.rpg.set_base(a, :strength, 50)
    @engine.rpg.set_base(b, :strength, 40)
    @engine.rpg.apply_modifier(b, stat: :strength, op: "add", value: 30, id: "potion", source: "test")
    assert_equal [%w[Alice Bob], %w[Bob Alice]], [names("strongest"), names("strongest_now")]
    assert_equal [50, 40], board("strongest")["rows"].map { |r| r["value"] }, "what they are"
    assert_equal [70, 50], board("strongest_now")["rows"].map { |r| r["value"] }, "what they are with everything on"
    @engine.rpg.remove_modifier(b, "potion")
    assert_equal %w[Alice Bob], names("strongest_now"), "it follows as the statistic changes"
    give_coins(a, 500)
    later(31)
    assert_equal "Alice", names("richest").first, "sampled on the tick"
    assert_equal 500, board("richest")["rows"].first["value"]
    # a pack's own source, achievements counted, and what a character has built
    assert_equal [["Alice", 5], ["Bob", 3]], board("long_names")["rows"].map { |r| r.values_at("name", "value") }
    fish!(b, 3)
    later(31)
    assert_equal "Bob", names("collectors").first
    assert_operator board("collectors")["rows"].first["value"], :>=, 3
    c = builder("Cara", "reach:north_lot", timber: 10)
    raise!(c, "shelter", "north")
    later(31)
    assert_equal [["Cara", 1]], board("landlords")["rows"].map { |r| r.values_at("name", "value") }
  end

  def test_privacy_staff_and_test_characters
    xboot_extra
    a = player("Alice")
    b = player("Bob")
    admin = player("Zed", role: "admin")
    tester = player("Tess")
    tester.set_flag("test_character")
    @engine.events.publish(:character_login, character: tester, session: tester.session)
    [a, b, admin, tester].each_with_index { |c, i| fish!(c, 3 + i) }
    assert_equal %w[Bob Alice], names("anglers"), "staff and test characters are on no board"
    assert_equal [6, 5], [rec(tester, :fish), rec(admin, :fish)], "though their records are kept"
    assert_equal %w[Zed Tess Bob Alice].sort, names("staff_only", admin).sort, "unless a board says otherwise"
    assert_match(/no leaderboard called staff board/, act(a, "leaderboard staff board"), "which players may not see")
    refute_match(/Staff Board/, act(a, "leaderboards"))
    assert_match(/Staff Board/, act(admin, "leaderboards"))
    # staff are first to nothing
    @as.record!(admin, "great_foes", 1)
    assert earned?(admin, :giant_feller)
    assert_empty hall("first")
    @as.record!(admin, "places_found", 500, trusted: true)
    refute earned?(admin, :first_of_all), "nor do they take a unique feat from players"
    # a player hides their standings
    assert_match(/hidden from others/, act(b, "leaderboards privacy on"))
    assert_equal %w[Alice], names("anglers")
    assert_nil board("anglers", b)["me"]
    assert_match(/Your standings are hidden from others/, act(b, "leaderboard anglers"))
    assert_match(/Your standings are hidden/, act(b, "leaderboards"))
    assert_equal 4, rec(b, :fish)
    assert_match(/shown on the leaderboards/, act(b, "leaderboards privacy off"))
    assert_equal %w[Bob Alice], names("anglers")
    assert_match(/Usage/i, act(b, "leaderboards privacy maybe"))
    # a player's records are their own to read
    @as.record!(b, "damage_taken", 5)
    @as.record!(b, "damage_dealt", 6)
    assert_match(/Damage taken\s+5/, act(b, "records combat"))
    other = @as.show_records(a, nil, cdoc: adoc(b), own: false)
    assert_match(/Damage dealt/, other)
    refute_match(/Damage taken/, other, "a private record is its owner's to see")
  end

  def test_a_request_reads_a_cache_and_never_the_characters
    xboot_extra
    a = player("Alice")
    fish!(a, 1)
    stats = -> { @as.stats_h["board_rebuilds"].to_i }
    board("slow")
    n = stats.call
    20.times { board("slow", a, page: 1) }
    20.times { act(a, "leaderboard slow board") }
    assert_equal n, stats.call, "twenty requests, no rebuild"
    fish!(a, 1)
    board("slow")
    assert_equal [n, 1], [stats.call, board("slow")["rows"].first["value"]], "within its refresh time the cache answers"
    @t += 31
    assert_equal [2, n + 1], [board("slow")["rows"].first["value"], stats.call]
    # nothing in a request touches the subjects or the players
    @as.define_singleton_method(:subjects) { raise "a request scanned every subject" }
    @world.define_singleton_method(:players) { raise "a request scanned every player" }
    board("slow", a)
    board("anglers", a, page: 2)
    @as.show_board(a, @as.defs.leaderboard("anglers"))
    @as.hall_page(kind: "record")
    @world.singleton_class.send(:remove_method, :players)
    @as.singleton_class.send(:remove_method, :subjects)
    # the table is bounded
    pack("small", "achievement_policy max_board_entries: 10")
    arestart(APACKS + %w[achtest small])
    crowd(15).each_with_index { |p, i| fish!(p, 1 + i) }
    assert_equal 10, board("anglers", nil, per: 50)["total"]
    assert_equal 10, @as.instance_variable_get(:@boards)["anglers"]["e"].size
    assert_equal "Po", names("anglers").first
  end

  def test_the_hall_remembers_who_led_and_who_leads
    aboot
    a = player("Alice")
    b = player("Bob")
    seen = watch(:leaderboard_leader_changed)
    @as.record!(a, "foes_defeated", 5, trusted: true)
    later(31)
    @as.record!(b, "foes_defeated", 9, trusted: true)
    later(31)
    later(31)
    recs = hall("record")
    assert_equal [["Bob", "Leads Victors", 9, false], ["Alice", "Leads Victors", 5, true]], recs.map { |h| [h["name"], h["text"], h["value"], !h["until"].nil?] }
    assert_equal [["c:#{a.id}", nil], ["c:#{b.id}", "c:#{a.id}"]], seen[:leaderboard_leader_changed].map { |e| e.values_at(:subject, :was) }
    out = act(a, "halloffame")
    assert_match(/Records held \(1\)\n.*Bob: Leads Victors \(9\)/, out)
    out = act(a, "halloffame records")
    assert_match(/Bob: Leads Victors \(9\)/, out)
    assert_match(/Alice: Leads Victors \(5\) until \d{4}-\d\d-\d\d/, out, "records previously held")
    assert_match(/The hall has: /, act(a, "halloffame nonsense"))
    assert_match(/Nothing yet/, act(a, "halloffame legacies"))
    # staff write feats down, and take them out
    admin = player("Zed", role: "admin")
    assert_match(/Written into the hall \((h\d+)\)/, act(admin, "achadmin hall add alice Held the ford alone for a night"))
    id = hall("feat").first["id"]
    assert_match(/Alice: Held the ford alone for a night/, act(b, "halloffame feats"))
    assert_match(/Say what they did/, act(admin, "achadmin hall add alice {red}x"))
    assert_match(/That is for staff/, assert_raises(YamiMUD::ValidationError) { @as.hall_add!(a, a, "I am the greatest") }.message)
    assert_match(/Removed from the hall: Alice: Held the ford/, act(admin, "achadmin hall remove #{id}"))
    assert_empty hall("feat")
    assert_match(/The hall has no entry/, act(admin, "achadmin hall remove #{id}"))
    assert_equal %w[hall_removed hall_added], @as.audit_log(2).map { |e| e["event"] }
    # the hall is bounded: what was once held goes first
    pack("smallhall", "achievement_policy hall_size: 3")
    arestart(APACKS + ["smallhall"])
    a = reload_player("Alice", "sanctum:hall")
    3.times { |i| @as.hall_add!("test", a, "Feat number #{i}") }
    assert_equal ["Feat number 2", "Feat number 1", "Feat number 0"], hall.map { |h| h["text"] }
  end

  def test_a_character_who_is_gone_leaves_a_legacy
    aboot
    a = player("Alice")
    b = player("Bob")
    admin = player("Zed", role: "admin")
    @as.record!(a, "foes_defeated", 120, trusted: true)
    @as.record!(a, "great_foes", 1)
    @as.record!(a, "rooms_travelled", 300, trusted: true)
    @as.record!(b, "foes_defeated", 7, trusted: true)
    act(a, "title equip proven")
    later(31)
    assert_equal %w[Alice Bob], names("victors")
    assert_match(/Alice is remembered in the hall/, act(admin, "achadmin legacy alice fell at the ford"))
    e = hall("legacy").first
    assert_equal ["Alice", "the Proven", "fell at the ford", 1], e.values_at("name", "title", "note", "firsts")
    assert_match(/\A4 achievements, 60 points\z/, e["text"])
    assert_equal [["Distance travelled", 300], ["Opponents defeated", 120], ["Great opponents defeated", 1]], e["records"]
    assert_includes e["titles"], "the Proven"
    assert_equal ["Bob"], names("victors"), "they leave every board"
    assert_equal [["Bob", false], ["Alice", true]], hall("record").map { |h| [h["name"], !h["until"].nil?] }.then { |l| later(31); hall("record").map { |h| [h["name"], !h["until"].nil?] } }
    assert_equal 0, @as.record!(a, "foes_defeated", 1), "and nothing more is recorded for them"
    assert_equal 120, rec(a, :foes_defeated), "what they did stays on file"
    out = act(b, "halloffame legacies")
    assert_match(/Alice \(the Proven\): 4 achievements, 60 points/, out)
    assert_match(/Distance travelled 300, Opponents defeated 120/, out)
    assert_match(/remembered already/, act(admin, "achadmin legacy alice"))
    assert_equal "legacy_recorded", @as.audit_log(1).first["event"]
  end
end
