# frozen_string_literal: true

require_relative "support"
require_relative "studio_front_helpers"

# The Studio's Achievements and Rankings workspace: who may read, who may
# change, what is audited, definitions through records and the geography
# draft, and every view in the real front end (studio.js in the harness).
class TestAchievementsStudio < Minitest::Test
  include IntegrationHelpers
  include StudioFrontHelpers

  PACKS = %w[example worldkit rpg resources equipment economy property warfare construction achievements].freeze

  # Runs on the engine's loop (the game's own thread) and returns the result.
  def on_loop
    q = Queue.new
    @engine.completions.push(-> { q << (begin; yield; rescue StandardError => e; e; end) })
    r = q.pop
    raise r if r.is_a?(StandardError)

    r
  end

  # Ivy has defeated a few opponents and built ten structures (which awaits review); Sam has done less.
  def aboot
    boot_studio(PACKS)
    on_loop do
      s = @engine.achievements
      w = @engine.world
      ivy = YamiMUD::Character.new(account_name: "ivy", id: "c-ivy", name: "Ivy")
      sam = YamiMUD::Character.new(account_name: "sam", id: "c-sam", name: "Sam")
      [ivy, sam].each { |c| w.place_character(c, w.room("laurels:hall")) }
      s.record!(ivy, "foes_defeated", 12, trusted: true)
      s.record!(sam, "foes_defeated", 4, trusted: true)
      s.record!(ivy, "great_foes", 1)
      s.record!(ivy, "structures_built", 10, trusted: true)
      s.pending.first["id"]
    end
  end

  def ac(path, params = {}) = http(:get, "/api/achievements/#{path}#{params.empty? ? '' : "?#{URI.encode_www_form(params)}"}")
  def admin(body) = http(:post, "/api/achievements/admin", body)
  def sys = @engine.achievements

  def test_builders_read_and_admins_change_with_an_audit
    rid = aboot
    login("Bob")
    d = ok(ac("defs"))
    assert d["enabled"]
    assert_equal false, d["can_edit"]
    assert_includes d["live"]["achievement"].map { |x| x["id"] }, "first_victory"
    assert_includes d["sources"].keys, "kills"
    assert_equal %w[record stat achievements points requires hook title faction_rank], d["criteria"]
    o = ok(ac("overview"))
    assert_equal [true, false, []], [o["enabled"], o["can_edit"], o["pending"]], "what awaits review is admins' to see"
    assert_equal [{ "rank" => 1, "name" => "Ivy", "value" => 12 }, { "rank" => 2, "name" => "Sam", "value" => 4 }], o["boards"].find { |b| b["id"] == "victors" }["top"]
    assert_equal 1, o["earned"]["giant_feller"]
    assert_equal "Ivy", o["firsts"]["giant_feller"]["name"]
    b = ok(ac("board", id: "victors", per: 1, page: 2))
    assert_equal [2, 2, ["Sam"]], [b["page"], b["pages"], b["rows"].map { |r| r["name"] }]
    assert_equal 404, ac("board", id: "nonsense")[0]
    assert_empty ok(ac("validate"))["problems"].select { |x| x["level"] == "error" }
    assert_equal 403, ac("audit")[0]
    assert_equal 403, ac("subject", name: "Ivy")[0], "a player's file is admins'"
    [{ "action" => "grant", "name" => "Sam", "achievement" => "storyteller" }, { "action" => "revoke", "name" => "Ivy", "achievement" => "first_victory" },
     { "action" => "approve", "id" => rid }, { "action" => "deny", "id" => rid }, { "action" => "title_grant", "name" => "Sam", "title" => "storyteller" },
     { "action" => "title_revoke", "name" => "Ivy", "title" => "proven" }, { "action" => "record", "name" => "Sam", "record" => "foes_defeated", "value" => 999 },
     { "action" => "season_start", "season" => "first_laurels" }, { "action" => "season_end" }, { "action" => "hall_add", "name" => "Sam", "text" => "Was here" },
     { "action" => "legacy", "name" => "Ivy" }, { "action" => "rebuild" }, { "action" => "tick" }].each do |body|
      assert_equal 403, admin(body)[0], body["action"]
    end
    assert_equal [false, 4, 1, nil], on_loop { [sys.earned?("c:c-sam", "storyteller"), sys.record_value("c:c-sam", "foes_defeated"), sys.pending.size, sys.season] }, "nothing changed"

    login("Owner")
    o = ok(ac("overview"))
    assert_equal [["Ivy", "Settlement Founder"]], o["pending"].map { |x| x.values_at("name", "achievement_name") }
    ok(admin({ "action" => "approve", "id" => rid, "note" => "a fine village" }))
    ok(admin({ "action" => "grant", "name" => "Sam", "achievement" => "storyteller", "note" => "the ballad" }))
    ok(admin({ "action" => "title_grant", "name" => "Sam", "title" => "first_citizen" }))
    ok(admin({ "action" => "record", "name" => "Sam", "record" => "foes_defeated", "value" => 20 }))
    ok(admin({ "action" => "season_start", "season" => "first_laurels" }))
    ok(admin({ "action" => "hall_add", "name" => "Sam", "text" => "Sang the ballad of the ford" }))
    assert_equal 422, admin({ "action" => "season_start", "season" => "first_laurels" })[0]
    assert_equal 422, admin({ "action" => "record", "name" => "Sam", "record" => "foes_defeated", "value" => "lots" })[0]
    assert_equal 422, admin({ "action" => "grant", "name" => "Sam", "achievement" => "storyteller" })[0], "earned already"
    assert_equal 404, admin({ "action" => "grant", "name" => "Nobody", "achievement" => "storyteller" })[0]
    assert_equal 404, admin({ "action" => "grant", "name" => "Sam", "achievement" => "nonsense" })[0]
    assert_equal 422, admin({ "action" => "explode" })[0]
    assert_equal [true, true, %w[first_citizen proven storyteller], 20, "first_laurels#1"],
                 on_loop { [sys.earned?("c:c-ivy", "settlement_founder"), sys.earned?("c:c-sam", "storyteller"), sys.held_titles(sys.subject("c:c-sam")).map { |t, _| t.id }.sort, sys.record_value("c:c-sam", "foes_defeated"), sys.season["key"]] }
    s = ok(ac("subject", name: "Sam"))
    assert_equal ["c:c-sam", "sam", 30], s.values_at("id", "account", "points")
    assert_includes s["achievements"].map { |a| [a["id"], a["by"], a["note"]] }, ["storyteller", "Studio:Owner", "the ballad"]
    assert_includes s["audit"].map { |e| e["event"] }, "record_set"
    ok(admin({ "action" => "revoke", "name" => "Sam", "achievement" => "storyteller" }))
    ok(admin({ "action" => "title_revoke", "name" => "Sam", "title" => "first_citizen" }))
    ok(admin({ "action" => "season_end" }))
    ok(admin({ "action" => "legacy", "name" => "Ivy", "note" => "retired" }))
    assert_equal [false, %w[proven], nil, true], on_loop { [sys.earned?("c:c-sam", "storyteller"), sys.held_titles(sys.subject("c:c-sam")).map { |t, _| t.id }, sys.season, !sys.subject("c:c-ivy")["gone"].nil?] }
    log = ok(ac("audit"))["log"]
    want = %w[achievement_granted title_granted record_set season_started hall_added achievement_revoked title_revoked season_ended legacy_recorded]
    want.each { |e| assert_includes log.map { |x| x["event"] }, e }
    assert_equal ["Studio:Owner"], log.select { |e| want.include?(e["event"]) }.map { |e| e["by"] }.uniq, "every change says who made it"
  end

  def test_definitions_go_through_records_and_the_geography_draft
    aboot
    login("Owner")
    ok(http(:post, "/api/record/create", { "type" => "achievement", "where" => "global", "id" => "centurion",
                                           "data" => { "name" => "Centurion", "points" => 10, "criteria" => [{ "record" => "foes_defeated", "min" => 10 }],
                                                       "rewards" => { "titles" => ["proven"] } } }))
    ok(http(:post, "/api/record/create", { "type" => "title", "where" => "global", "id" => "bold", "data" => { "name" => "Bold", "text" => "the Bold", "position" => "suffix" } }))
    ok(http(:post, "/api/record/create", { "type" => "leaderboard", "where" => "global", "id" => "finders",
                                           "data" => { "name" => "Finders", "source" => { "record" => "places_found" }, "period" => "weekly" } }))
    [["achievement", { "criteria" => [{ "wish" => 3 }] }], ["achievement", { "criteria" => [{ "record" => "foes_defeated", "min" => "many" }] }],
     ["achievement", { "rewards" => { "experience" => 5 } }], ["achievement", { "surprise" => true }], ["title", { "position" => "sideways" }],
     ["title", { "text" => "{red}Angry" }], ["title", { "effects" => [{ "stat" => "might" }] }], ["leaderboard", { "source" => { "magic" => 1 } }],
     ["record_stat", { "track" => [{ "who" => "actor" }] }], ["ranking_season", { "starts" => "someday" }]].each_with_index do |(type, data), i|
      code, err = http(:post, "/api/record/create", { "type" => type, "where" => "global", "id" => "bad#{i}", "data" => { "name" => "Bad" }.merge(data) })
      assert_equal 422, code, "the record form checks the system's own rules (#{type} #{data.keys.first}): #{err}"
    end
    d = ok(ac("defs"))
    assert d["draft"], "the change is in the geography draft"
    assert_includes d["draft"]["achievement"].map { |x| x["id"] }, "centurion"
    refute_includes d["live"]["achievement"].map { |x| x["id"] }, "centurion", "not live until published"
    assert_empty d["draft"]["new_problems"]
    refute on_loop { sys.earned?("c:c-ivy", "centurion") }
    ok(http(:post, "/api/record/create", { "type" => "achievement", "where" => "global", "id" => "ghostly",
                                           "data" => { "name" => "Ghostly", "criteria" => [{ "record" => "no_such_record" }] } }))
    assert_includes ok(ac("defs"))["draft"]["new_problems"], "achievement ghostly: unknown record no_such_record", "a draft says what it would break"
    login("Bob")
    assert_equal 403, http(:post, "/api/record/create", { "type" => "achievement", "where" => "global", "id" => "bobs", "data" => { "name" => "Bob's", "manual" => true } })[0]
  end

  def test_every_view_renders_in_the_real_front_end
    aboot
    login("Owner")
    on_loop { sys.hall_add!("test", sys.subject("c:c-sam"), "Held the ford alone") }
    steps = %w[overview achievements titles records leaderboards hall validation audit].map do |v|
      { "name" => v, "wait" => 900, "code" => "S.acView = '#{v}'; S.acBoard = 'victors'; await viewAchievements();" }
    end
    r = front(steps + [{ "name" => "players", "wait" => 900, "code" => "S.acView = 'players'; S.acPlayer = 'Ivy'; await viewAchievements();" },
                       { "name" => "nav", "wait" => 300, "code" => "renderNav();" }])
    assert_match(/Season.*No season is running.*Awaiting review.*Ivy.*Settlement Founder.*Approve/m, step(r, "overview")["view"])
    assert_match(/achievement \(\d+\).*first_victory.*record foes_defeated ≥ 1.*gives titles: proven.*hold it/m, step(r, "achievements")["view"])
    assert_match(/title \(11\).*Name the Proven.*no effects/m, step(r, "titles")["view"])
    assert_match(/record stat \(\d+\).*foes_defeated.*source kills.*Built-in sources/m, step(r, "records")["view"])
    assert_match(/leaderboard \(13\).*Standings.*Ivy.*12.*Sam.*4/m, step(r, "leaderboards")["view"])
    assert_match(/feat Sam Held the ford alone.*first Ivy First to earn Giant Feller/m, step(r, "hall")["view"])
    assert_match(/No problems|commendations/, step(r, "validation")["view"])
    assert_match(/hall_added/, step(r, "audit")["view"])
    assert_match(/Ivy.*c:c-ivy.*account ivy.*Achievements \(\d+\).*First Victory.*Revoke.*Titles.*Proven.*Records.*Opponents defeated.*12/m, step(r, "players")["view"])
    assert_match(/Character systems.*Achievements & Rankings/m, step(r, "nav")["nav"])
  end
end
