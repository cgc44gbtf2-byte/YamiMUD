# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../companion_support"

# Bugs the 0.27.0 testing found, each pinned by the smallest test that
# shows it (the permission audit and the fuzzers find their own again).
class Found027Test < Minitest::Test
  include CompanionSupport

  def pass(dt) # (combat's own timeline, as CombatSupport#run_for)
    to = @t + dt
    while (n = @c.timeline.next_at) && n <= to
      @t = n
      @c.run_timeline(@t)
    end
    @t = to
  end

  # Found by the whole-engine randomized test: a flee typed after a fight
  # ended stayed queued when its actor left the world, then ran with no
  # room ("undefined method `exits' for nil" in Combat#flee!).
  def test_an_action_queued_by_someone_who_leaves_never_runs
    cboot
    o = owner("Aria", "den")
    wolf = den_cub
    @c.engage(o, wolf)
    @engine.events.publish(:character_leaving, character: o) # (the save starts: combat lets go)
    o.fighter&.engagement && flunk("still fighting after leaving")
    a = @c.act(o, @c.flee_action) # (queued while the save runs, as a link-dead auto-flee is)
    pass(0.01) until a.phase == "executing" || a.cancelled || @t > 10
    assert_equal "executing", a.phase, "the flee is under way (checked as it began)"
    @engine.send(:finish_removal, o, "has left the game.") # (the save done: out of the world)
    assert_nil o.room
    pass(5) # (past the flee's delay)
    assert_empty SwallowedErrors.list, "nothing failed on the way"
  end

  # Found by the Studio fuzz: numbers sent as arrays or objects crashed
  # routes (a 500) instead of being a bad request.
  def test_studio_numbers_must_be_numbers
    cboot([], config: { "studio" => { "enabled" => true, "port" => 0 } })
    owner_acc = @engine.accounts.create("Olga", "secret123", role: "owner")
    api = @engine.studio.api
    sess = @engine.studio.sessions.create(owner_acc, "127.0.0.1")
    call = lambda do |path, body|
      req = YamiMUD::Studio::HTTP::Request.new(method: "POST", path: path, query: {},
                                                headers: { "content-type" => "application/json", "host" => "localhost", "x-csrf-token" => sess.csrf },
                                                body: JSON.generate(body), host: "127.0.0.1", cookies: { YamiMUD::Studio::Sessions::COOKIE => sess.token })
      out = nil
      api.handle(req, nil, ->(st, payload, *_) { out = [st, payload] })
      out
    end
    st, body = call.("/api/combat/simulate", { "battles" => [1, 2, 3], "scenario" => "x" })
    assert_equal 400, st
    assert_match(/battles must be a number/, body["error"])
    st, = call.("/api/environment/time", { "calendar" => "default", "hour" => { "a" => 1 } })
    assert_equal 400, st
    st, = call.("/api/companions/preview", { "template" => "wolf_pup", "level" => "12" })
    assert_equal 200, st, "a numeric string is still a number"
    st, = call.("/api/companions/preview", { "template" => "wolf_pup", "level" => 1e400.to_s })
    assert_equal 400, st, "not a finite number"
  end

  # Found by the permission audit's first probe: previewing an area with
  # no draft crashed (a 500).
  def test_previewing_a_draft_that_does_not_exist
    cboot([], config: { "studio" => { "enabled" => true, "port" => 0 } })
    acc = @engine.accounts.create("Olga", "secret123", role: "owner")
    sess = @engine.studio.sessions.create(acc, "127.0.0.1")
    req = YamiMUD::Studio::HTTP::Request.new(method: "GET", path: "/api/draft/preview", query: { "area" => "companions" },
                                              headers: { "host" => "localhost" }, body: "", host: "127.0.0.1",
                                              cookies: { YamiMUD::Studio::Sessions::COOKIE => sess.token })
    out = nil
    @engine.studio.api.handle(req, nil, ->(st, payload, *_) { out = [st, payload] })
    assert_equal 404, out[0]
    assert_match(/no draft of companions/, out[1]["error"])
  end
end
