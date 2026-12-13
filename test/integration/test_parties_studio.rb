# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../party_support"

# The Studio's Parties tab (1.0.0): definitions with drafts, the reward
# simulator (the game's own sharing, live or draft policy, nothing
# changed), live parties for admins and audited staff actions.
class TestPartiesStudio < Minitest::Test
  include PartySupport

  Req = YamiMUD::Studio::HTTP::Request

  def studio(account, verb, path, params = {})
    sess = @engine.studio.sessions.create(account, "127.0.0.1")
    headers = { "content-type" => "application/json", "host" => "localhost", "x-csrf-token" => sess.csrf }
    req = Req.new(method: verb, path: path, query: verb == "GET" ? params.transform_values(&:to_s) : {}, headers: headers,
                  body: verb == "POST" ? JSON.generate(params) : "", host: "127.0.0.1",
                  cookies: { YamiMUD::Studio::Sessions::COOKIE => sess.token })
    out = nil
    @engine.studio.api.handle(req, nil, ->(st, payload, *_) { out = [st, payload] })
    out
  end

  def ok(r)
    assert_equal 200, r[0], r[1].inspect
    r[1]
  end

  def test_definitions_simulation_live_and_actions
    pack("ptsim", "party_policy rewards: { idle_seconds: 300, heal_cap: 1.0 }, level_stat: :strength\n")
    pboot(PACKS + ["ptsim"], { "studio" => { "enabled" => true, "port" => 0 } })
    bob = @engine.accounts.create("Bob", "secret123", role: "builder")
    ada = @engine.accounts.create("Ada", "secret123", role: "admin")

    d = ok(studio(bob, "GET", "/api/parties/defs"))
    assert d["enabled"]
    refute d["can_edit"]
    assert_equal %w[defender damage support healer scout], d["live"]["party_role"].map { |r| r["id"] }
    assert_equal Parties::LOOT_METHODS, d["loot_methods"]

    sim = ok(studio(bob, "POST", "/api/parties/simulate", { "pool" => 100, "members" => [
                      { "name" => "Tank", "damage" => 40, "prevented" => 60, "taken" => 100 },
                      { "name" => "Healer", "healing" => 500, "taken" => 0 },
                      { "name" => "Afk", "idle" => 900 },
                      { "name" => "Far", "damage" => 10, "present" => false }
                    ] }))
    assert_equal 100.0, sim["members"]["Healer"]["healing"], "healing capped at what the party lost"
    assert_equal "idle", sim["members"]["Afk"]["excluded"]
    assert_equal "too far", sim["members"]["Far"]["excluded"]
    assert_equal({ "Tank" => 50.0, "Healer" => 50.0, "Afk" => 0.0, "Far" => 0.0 }, sim["shares"]["equal"])
    assert_equal 0.0, sim["shares"]["individual"]["Afk"]
    assert_equal 422, studio(bob, "POST", "/api/parties/simulate", { "members" => [] })[0]
    assert_equal 403, studio(bob, "GET", "/api/parties/live")[0]

    a = player("Ann")
    b = player("Ben")
    p = party_of(a, b)
    @ps.chat(a, "hello")
    live = ok(studio(ada, "GET", "/api/parties/live"))
    assert_equal [p.id], live["parties"].map { |x| x["id"] }
    assert_equal 2, live["stats"]["members"]
    show = ok(studio(ada, "GET", "/api/parties/show", { "id" => p.id }))
    assert_equal %w[Ann Ben], show["members"].map { |m| m["name"] }
    assert(show["history"].any? { |h| h["text"] == "hello" })
    ok(studio(ada, "POST", "/api/parties/action", { "id" => p.id, "action" => "leader", "member" => "c-ben" }))
    assert_equal "c-ben", p.leader_id
    ok(studio(ada, "POST", "/api/parties/action", { "id" => p.id, "action" => "kick", "member" => "Ann" }))
    refute p.member?("c-ann")
    assert_equal 422, studio(ada, "POST", "/api/parties/action", { "id" => p.id, "action" => "explode" })[0]
    ok(studio(ada, "POST", "/api/parties/action", { "id" => p.id, "action" => "disband" }))
    assert_nil @ps.party(p.id)
    assert_equal 404, studio(ada, "GET", "/api/parties/show", { "id" => p.id })[0]

    # an admin's draft policy is previewed, not applied
    ok(studio(ada, "POST", "/api/record/create", { "type" => "party_policy", "id" => "default", "where" => "global",
                                                   "data" => { "rewards" => { "method" => "equal", "idle_seconds" => 0 } } }))
    draft = ok(studio(ada, "POST", "/api/parties/simulate", { "draft" => true, "method" => "weighted", "members" => [{ "name" => "Afk", "idle" => 900 }] }))
    assert_nil draft["members"]["Afk"]["excluded"], "the draft's idle_seconds 0: no idle rule"
    assert_equal 300.0, @ps.rp["idle_seconds"], "live is untouched"
    assert(ok(studio(ada, "GET", "/api/parties/defs"))["draft"])
  end
end
