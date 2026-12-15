# frozen_string_literal: true

require_relative "support"
require_relative "studio_front_helpers"

# The Studio's Faction Warfare workspace: who may read, who may change, what
# is audited, definitions through records and the geography draft, the
# simulation, and every view in the real front end (studio.js in the
# harness).
class TestWarfareStudio < Minitest::Test
  include IntegrationHelpers
  include StudioFrontHelpers

  PACKS = %w[example worldkit rpg resources equipment economy warfare].freeze

  # Runs on the engine's loop (the game's own thread) and returns the result.
  def on_loop
    q = Queue.new
    @engine.completions.push(-> { q << (begin; yield; rescue StandardError => e; e; end) })
    r = q.pop
    raise r if r.is_a?(StandardError)

    r
  end

  def wboot
    boot_studio(PACKS)
    on_loop do
      w = @engine.warfare
      c = YamiMUD::Character.new(account_name: "ivy", id: "c-ivy", name: "Ivy")
      @engine.world.place_character(c, @engine.world.room("front:ford"))
      w.add_member!(w.faction("ashford"), c, by: "test", how: "test")
      w.faction("ashford")["members"]["c-ivy"]["rank"] = "leader"
      w.declare!(c, w.faction("ashford"), w.faction("valecompact"))
    end
  end

  def wf(path, params = {}) = http(:get, "/api/warfare/#{path}#{params.empty? ? '' : "?#{URI.encode_www_form(params)}"}")

  def test_builders_read_and_admins_change_with_an_audit
    wboot
    login("Bob")
    d = ok(wf("defs"))
    assert d["enabled"]
    assert_equal false, d["can_edit"]
    assert_equal %w[depot ford gate keep watchpost], d["live"]["war_objective"].map { |x| x["id"] }.sort
    assert_includes d["permissions"], "declare_war"
    o = ok(wf("overview"))
    assert_equal 1, o["wars"].size
    wid = o["wars"].first["id"]
    assert_equal "Ashford League against Vale Compact", o["wars"].first["name"]
    assert_equal 5, o["objectives"].size
    assert(o["relations"].any? { |r| r["state"] == "at_war" })
    f = ok(wf("faction", id: "ashford"))
    assert_equal "Ivy", f["member_list"].first["name"]
    w = ok(wf("war", id: wid))
    assert_equal 5, w["objectives"].size
    assert_empty ok(wf("validate"))["problems"]
    s = ok(wf("simulate", objective: "keep", attackers: 4, defenders: 0))
    assert s["seconds_to_capture"].to_f.positive?
    assert_equal [], s["blocked"], "an NPC faction has no offline protection"
    assert_equal 422, wf("simulate", objective: "keep", attackers: "lots")[0]
    assert_equal 404, wf("faction", id: "nobody")[0]
    assert_equal 403, wf("audit")[0], "the audit is for admins"
    assert_equal 403, http(:post, "/api/warfare/admin", { "action" => "end_war", "war" => wid, "outcome" => "draw" })[0]
    assert on_loop { @engine.warfare.live_war?(@engine.warfare.war(wid)) }, "nothing changed"

    login("Owner")
    ok(http(:post, "/api/warfare/admin", { "action" => "supply", "faction" => "valecompact", "supply" => "rations", "amount" => 25 }))
    ok(http(:post, "/api/warfare/admin", { "action" => "objective", "objective" => "ford", "owner" => "ashford", "state" => "controlled" }))
    assert_equal 422, http(:post, "/api/warfare/admin", { "action" => "relation", "a" => "ashford", "b" => "valecompact", "state" => "at_war" })[0], "a war is declared, not set"
    assert_equal 422, http(:post, "/api/warfare/admin", { "action" => "objective", "objective" => "ford", "state" => "flying" })[0]
    ok(http(:post, "/api/warfare/admin", { "action" => "end_war", "war" => wid, "outcome" => "draw" }))
    log = ok(wf("audit"))["log"]
    assert_equal %w[war_ended objective_set supply_set], log.map { |e| e["event"] }.reject { |e| %w[diplomacy_changed].include?(e) }.first(3)
    assert(log.first(3).all? { |e| e["by"] == "Studio:Owner" }, "every change says who made it")
    assert_equal 25.0, on_loop { @engine.warfare.faction("valecompact")["supplies"]["rations"] }
    assert_equal "draw", on_loop { @engine.warfare.war(wid)["outcome"] }
    h = ok(wf("history"))
    assert_equal wid, h["wars"].first["id"]
  end

  def test_definitions_go_through_records_and_the_geography_draft
    wboot
    login("Owner")
    ok(http(:post, "/api/record/create", { "type" => "war_objective", "where" => "global", "id" => "mill",
                                           "data" => { "name" => "the Mill", "room" => "front:north_road", "requires" => ["occupation"] } }))
    code, err = http(:post, "/api/record/create", { "type" => "war_objective", "where" => "global", "id" => "bad",
                                                    "data" => { "room" => "front:depot", "requires" => ["telepathy"] } })
    assert_equal 422, code, "the record form checks warfare's own rules: #{err}"
    d = ok(wf("defs"))
    assert d["draft"], "the change is in the geography draft"
    assert_includes d["draft"]["war_objective"].map { |x| x["id"] }, "mill"
    refute_includes d["live"]["war_objective"].map { |x| x["id"] }, "mill", "not live until published"
    refute on_loop { @engine.warfare.objective_def("mill") }
  end

  def test_every_view_renders_in_the_real_front_end
    wboot
    login("Owner")
    steps = YamiMUD::Warfare::System.instance_method(:stats_h) && %w[overview objectives factions diplomacy logistics history simulate definitions validation audit].map do |v|
      { "name" => v, "wait" => 900, "code" => "S.wfView = '#{v}'; await viewWarfare();" }
    end
    r = front(steps + [{ "name" => "war", "wait" => 900, "code" => "await wfWar(#{on_loop { @engine.warfare.live_wars.first['id'] }.to_json});" },
                       { "name" => "faction", "wait" => 900, "code" => "closeModal(); await wfFaction('ashford', await get('/api/warfare/defs'));" },
                       { "name" => "nav", "wait" => 300, "code" => "renderNav();" }])
    assert_match(/Ashford League against Vale Compact/, step(r, "overview")["view"])
    assert_match(/the Ford.*capture_point/m, step(r, "objectives")["view"])
    assert_match(/Vale Compact/, step(r, "factions")["view"])
    assert_match(/at_war/, step(r, "diplomacy")["view"])
    assert_match(/rations/, step(r, "logistics")["view"])
    assert_match(/time to capture/, step(r, "simulate")["view"])
    assert_match(/objective \(5\)/, step(r, "definitions")["view"])
    assert_match(/No problems/, step(r, "validation")["view"])
    assert_match(/war_declared/, step(r, "audit")["view"])
    assert_match(/Contribution/, step(r, "war")["modal"])
    assert_match(/Ranks.*leader/m, step(r, "faction")["modal"])
    assert_match(/Organizations and warfare.*Faction Warfare/m, step(r, "nav")["nav"])
  end
end
