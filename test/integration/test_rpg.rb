# frozen_string_literal: true

require_relative "support"
require "net/http"

# Statistics in a running server: the players' command and its formats,
# staff commands and their permissions and audit, GMCP and MSDP, restarts,
# and the Studio's Statistics Designer (authorization, drafts, publishing,
# rollback, previews and live edits).
class TestRPGIntegration < Minitest::Test
  include IntegrationHelpers

  # Audit entries, as the audit log would receive them.
  AUDIT = []
  YamiMUD::Log.singleton_class.prepend(Module.new do
    def audit(msg)
      AUDIT << msg
      super
    end
  end)

  def audit_text = AUDIT.join("\n")

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def config(extra = {})
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[example rpg], "start_room" => "sanctum:hall" },
                                 "studio" => { "enabled" => true, "port" => 0 },
                                 "rpg" => { "protocol_interval" => 0.1, "expiry_tick" => 0.1 } }, extra)
  end

  def on_loop
    q = Queue.new
    @engine.completions.push(-> { q << (begin; yield; rescue StandardError => e; e; end) })
    r = q.pop
    raise r if r.is_a?(StandardError)

    r
  end

  def char(name) = on_loop { @engine.world.character(name) }
  def rpg = @engine.rpg

  def test_players_see_their_statistics
    start_engine(@root, config)
    a = new_player("Alice", "Aria") # first account: owner
    out = a.cmd("stats", /Intelligence/)
    assert_match(/Statistics of Aria/, out)
    assert_match(/Physical(.|\n)*STR\s+Strength\s+10\s+E\+/, out)
    assert_match(/Sensory and Reactive(.|\n)*Energy and Ability(.|\n)*Cognitive/, out)
    a.cmd("statistics compact", "compact line")
    assert_match(/STR 10 E\+ \| SPD 10 E\+ \| DUR 10/, a.cmd("stats", /INT 10/))
    a.cmd("stats table", "as a table")
    # Changes show natural and effective separately, with sources.
    on_loop do
      c = @engine.world.character("Aria")
      rpg.progress(c, :speed, 30)
      rpg.apply_modifier(c, stat: :speed, op: "percent", value: 50, source: "potion:haste", duration: 300)
    end
    out = a.cmd("stats speed", /Effective:\s+\d+ \(\S+\)/)
    assert_match(/Base:\s+10/, out)
    assert_match(/Progression: \+30/, out)
    assert_match(/Natural:\s+40 \(D\+\)/, out)
    assert_match(/Modifier:\s+\+50% from haste \(temporary\), \d+m left/, out) # (1.0.11: words, not "potion:haste")
    assert_match(/Effective:\s+60 \(C\)/, out)
    assert_match(/Speed\s+60\s+C\s+40 D\+\s+\+20\s+\+30/, a.cmd("stats", /Intelligence/)) # (value, rank, natural with its rank, modifiers' total, progression)
    a.cmd("stats luck", "There is no statistic called luck")
    # Persisted with the character, across a restart.
    a.cmd("quit", "Goodbye")
    stop_engine
    start_engine(@root, config)
    b = login("Alice", "Aria")
    assert_match(/Effective:\s+60 \(C\)/, b.cmd("stats spd", /Effective:\s+\d+ \(\S+\)/))
  end

  def test_staff_commands_permissions_and_audit
    start_engine(@root, config)
    owner = new_player("Olga", "Orla")
    bob = new_player("Bobby", "Brom")
    pete = new_player("Pete", "Pim")
    on_loop do
      a = @engine.accounts.find("bobby")
      a.role = "builder"
      @engine.accounts.save(a)
      p = @engine.world.prototype(@engine.world.areas["sanctum"].prototypes.values.find { |x| x.kind == "npc" }.id)
      p["stats"] = { "strength" => 200 }
      @engine.rpg.definitions_changed!
      @npc = @engine.world.room("sanctum:hall").npcs.find { |n| n.proto_id == p.id } # the example world's own
    end
    keeper = @npc.name.split.last
    pete.cmd("rpgstat #{keeper}", /Huh|not allowed|don't know|Unknown/i)
    bob.cmd("rpgstat Orla", "Only admins may inspect or change players' statistics")
    bob.cmd("rpgstat #{keeper}", "You may only inspect NPCs of areas you build")
    out = owner.cmd("rpgstat #{keeper}", /Intelligence/)
    assert_match(/STR\s+Strength\s+200\s+S/, out)
    owner.cmd("rpgstat #{keeper} mod strength percent 50 60 rage", "Applied rage")
    out = owner.cmd("rpgstat #{keeper} strength", /Calculation: [^\n]*round[^\n]*\n/)
    assert_match(/Effective:\s+300 \(SS\)/, out)
    assert_match(/Calculation: natural 200, percent 200→300/, out)
    owner.cmd("rpgstat #{keeper} base durability 77", "Durability: natural 77")
    owner.cmd("rpgstat #{keeper} base durability 77777", /must be within 0..1000/)
    owner.cmd("rpgstat #{keeper} unmod rage", "Removed rage")
    owner.cmd("rpgstat Brom progress perception 5", "Perception: natural 15")
    owner.cmd("rpgstat defs", /STR\s+Strength(.|\n)*Policy: order add → percent → mult → override/)
    audit = audit_text
    assert_match(/STATS #{Regexp.escape(@npc.id)} \+rage percent 50 by olga \(owner\)/i, audit)
    assert_match(/STATS Brom perception progression=5 by olga/i, audit)
    # The NPC's change was acknowledged after it was saved.
    assert_equal 77.0, JSON.parse(File.read(Dir[File.join(@root, "data", "world", "state", "sanctum.json")].first))
                           .dig("rooms", "sanctum:hall", "npcs").find { |n| n["id"] == @npc.id }.dig("stats", "base", "durability")
  end

  def test_gmcp_and_msdp
    start_engine(@root, config)
    a = new_player("Alice", "Aria")
    m = client(mudlet: true)
    m.expect("Account name:")
    m.cmd("Mia", "(y/n)")
    m.cmd("y", "Choose a password:")
    m.cmd("secret123", "Repeat")
    m.cmd("secret123", "Choice:")
    m.cmd("new", "Character name:")
    m.cmd("Mira", "> ")
    first = m.gmcp_message("Char.Stats")[1]
    assert_equal %w[strength speed durability reflexes perception energy_control ability_output intelligence],
                 first["stats"].map { |s| s["id"] }
    assert_equal({ "natural" => 10, "effective" => 10, "effective_rank" => "E+" }, first["stats"][0].slice("natural", "effective", "effective_rank"))
    count = -> { m.gmcp.count { |p, _| p == "Char.Stats" } }
    sent = count.()
    # A change is sent once; nothing is sent when nothing visible changed.
    on_loop { rpg.apply_modifier(@engine.world.character("Mira"), stat: :strength, op: "add", value: 40, source: "ring") }
    m.wait_for { count.() > sent }
    latest = m.gmcp.reverse.find { |p, _| p == "Char.Stats" }[1]
    assert_equal [50, "C", ["ring"]], latest["stats"][0].values_at("effective", "effective_rank", "sources")
    sent = count.()
    on_loop { rpg.apply_modifier(@engine.world.character("Mira"), stat: :strength, op: "add", value: 40, source: "ring") } # same again
    sleep 0.4
    assert_equal sent, count.(), "unchanged values are not resent"
    # Other players' statistics never reach this client.
    on_loop { rpg.progress(@engine.world.character("Aria"), :speed, 100) }
    sleep 0.4
    assert_equal sent, count.()
    refute(m.gmcp.any? { |_, d| d.to_s.include?("Aria") })
    # MSDP: REPORT STATS.
    m.send_msdp([["REPORT", "STATS"]])
    m.wait_for { m.msdp.any? { |k, _| k == "STATS" } }
    stats = m.msdp.reverse.find { |k, _| k == "STATS" }[1]
    assert_equal({ "NAME" => "Strength", "NATURAL" => "10", "EFFECTIVE" => "50", "RANK" => "C", "NATURAL_RANK" => "E+" }, stats["STR"])
    _ = a
  end

  def test_persistent_and_transient_modifiers_across_a_restart
    start_engine(@root, config)
    a = new_player("Alice", "Aria")
    on_loop do
      c = @engine.world.character("Aria")
      rpg.transaction(c) do |tx|
        tx.apply(stat: :reflexes, op: "add", value: 100, source: "long", duration: 3600)
        tx.apply(stat: :reflexes, op: "add", value: 1, source: "short", duration: 1.0)
        tx.apply(stat: :reflexes, op: "add", value: 10, source: "sess", persistence: "session")
        tx.apply(stat: :reflexes, op: "add", value: 1000, source: "trans", persistence: "transient")
      end
    end
    aria = char("Aria")
    assert_equal 1000, on_loop { rpg.value(aria, :reflexes) }
    a.cmd("quit", "Goodbye")
    stop_engine
    sleep 1.1 # "short" expires while the server is down
    start_engine(@root, config)
    b = login("Alice", "Aria")
    c = char("Aria")
    assert_equal 110, on_loop { rpg.value(c, :reflexes) }, "persistent kept; expired, session (cold start) and transient gone"
    remaining = on_loop { rpg.block(c).modifiers(:reflexes).first.remaining(rpg.now) }
    assert_in_delta 3600 - 2, remaining, 5, "the expiry kept counting in wall-clock time"
    _ = b
  end

  # -- studio --------------------------------------------------------------------------

  def http(method, path, body = nil)
    net = Net::HTTP.new("127.0.0.1", @engine.studio.port)
    req = method == :get ? Net::HTTP::Get.new(path) : Net::HTTP::Post.new(path)
    req["Cookie"] = @cookie if @cookie
    if method == :post
      req["Content-Type"] = "application/json"
      req["X-CSRF-Token"] = @csrf.to_s
      req.body = JSON.generate(body || {})
    end
    res = net.request(req)
    data = JSON.parse(res.body) rescue res.body # rubocop:disable Style/RescueModifier
    if path == "/api/login" && res.code == "200"
      @cookie = res["set-cookie"].split(";").first
      @csrf = data["csrf"]
    end
    [res.code.to_i, data]
  end

  def ok(r)
    raise "#{r[0]}: #{r[1]}" unless r[0].between?(200, 299)

    r[1]
  end

  def studio_login(name)
    @cookie = @csrf = nil
    ok(http(:post, "/api/login", { "account" => name, "password" => "secret123" }))
  end

  def test_statistics_designer
    start_engine(@root, config) do |e|
      e.accounts.create("Owner", "secret123", role: "owner")
      e.accounts.create("Bob", "secret123", role: "builder")
    end
    npc = on_loop do
      w = @engine.world
      p = w.create_prototype(w.areas["sanctum"], "brute", "npc", { "name" => "a brute", "stats" => { "strength" => 300 } })
      w.spawn(p.id, into: w.room("sanctum:hall"))
    end
    studio_login("Bob")
    d = ok(http(:get, "/api/stats/defs"))
    assert d["enabled"]
    assert_equal 8, d["live"]["statistics"].size
    refute d["can_edit"]
    # Definitions are global records: builders may not change them.
    assert_equal 403, http(:post, "/api/record/create", { "type" => "statistic", "id" => "strength", "where" => "global" })[0]
    # Bob does not build sanctum: no live NPC inspection either.
    assert_equal 403, http(:get, "/api/stats/entity?id=#{npc.id}")[0]
    # Previews change nothing and need no entity.
    pv = ok(http(:post, "/api/stats/preview", { "stat" => "strength", "natural" => 100,
                                                "modifiers" => [{ "op" => "add", "value" => 20 }, { "op" => "mult", "value" => 2 },
                                                                { "op" => "percent", "value" => 50 }] }))
    assert_equal [100, 360, "B", "SS"], pv.values_at("natural", "effective", "natural_rank", "effective_rank")
    assert_equal ["natural", "add", "percent", "mult", "clamp and round"], pv["trace"].map { |t| t["step"] }
    assert_equal 422, http(:post, "/api/stats/preview", { "stat" => "strength", "modifiers" => [{ "op" => "mult", "value" => -1 }] })[0]

    studio_login("Owner")
    # Live inspector and an audited transactional change.
    ent = ok(http(:get, "/api/stats/entity?id=#{npc.id}"))
    assert_equal 300, ent["stats"].find { |s| s["id"] == "strength" }["effective"]
    changed = ok(http(:post, "/api/stats/entity", { "id" => npc.id, "changes" => [
                        { "op" => "base", "stat" => "speed", "value" => 55 },
                        { "op" => "apply", "modifier" => { "stat" => "strength", "op" => "percent", "value" => 10, "duration" => 120 } }
                      ] }))
    str = changed["stats"].find { |s| s["id"] == "strength" }
    assert_equal [330, 1], [str["effective"], str["modifiers"].size]
    assert_equal "studio:owner", str["modifiers"][0]["source"]
    # All or nothing: a bad second change leaves the first undone.
    code, = http(:post, "/api/stats/entity", { "id" => npc.id, "changes" => [{ "op" => "base", "stat" => "speed", "value" => 1 },
                                                                            { "op" => "base", "stat" => "speed", "value" => 5000 }] })
    assert_equal 422, code
    assert_equal 55, on_loop { rpg.value(npc, :speed) }
    assert_match(/STATS #{Regexp.escape(npc.id)} speed base=55; \+admin:studio:owner:strength percent 10 by owner \(studio\)/i,
                 audit_text)

    # Definitions through the geography draft: rename, a new statistic, a ladder.
    ok(http(:post, "/api/record/create", { "type" => "statistic", "id" => "energy_control", "where" => "global",
                                           "data" => { "name" => "Mana Control", "abbrev" => "MAC" } }))
    ok(http(:post, "/api/record/create", { "type" => "rank_ladder", "id" => "tiers", "where" => "global",
                                           "data" => { "thresholds" => { "Low" => 0, "Mid" => 100, "High" => 500 } } }))
    ok(http(:post, "/api/record/create", { "type" => "statistic", "id" => "willpower", "where" => "global",
                                           "data" => { "name" => "Willpower", "abbrev" => "WIL", "category" => "cognitive",
                                                       "start" => 5, "max" => 100, "ranks" => "tiers" } }))
    d = ok(http(:get, "/api/stats/defs"))
    assert_equal "Mana Control", d["draft"]["statistics"].find { |s| s["id"] == "energy_control" }["name"]
    assert_equal "Energy Control", d["live"]["statistics"].find { |s| s["id"] == "energy_control" }["name"], "live untouched until published"
    assert_equal "Energy Control", on_loop { rpg.defs.stat("energy_control").name }
    # A broken definition blocks publishing.
    ok(http(:post, "/api/record/create", { "type" => "stat_modifier", "id" => "broken", "where" => "global",
                                           "data" => { "stat" => "nonexistent", "value" => 1 } }))
    code, body = http(:post, "/api/draft/publish", { "area" => "geography" })
    assert_equal 422, code
    assert_match(/statistics: stat_modifier broken: unknown statistic/, body["error"])
    ok(http(:post, "/api/record/delete", { "type" => "stat_modifier", "id" => "broken", "where" => "global" }))
    ok(http(:post, "/api/draft/publish", { "area" => "geography", "message" => "statistics" }))
    assert_equal ["Mana Control", "MAC"], on_loop { rpg.defs.stat("energy_control").to_h.values_at("name", "abbrev") }
    assert_equal "Mid", on_loop { rpg.ensure_stats(npc); rpg.set_base(npc, :willpower, 100); rpg.rank(npc, :willpower).name }
    # Rollback restores the earlier definitions.
    revs = ok(http(:get, "/api/revisions?area=geography"))["revisions"]
    ok(http(:post, "/api/revision/rollback", { "area" => "geography", "n" => revs.first["n"] - 1 }))
    assert_equal "Energy Control", on_loop { rpg.defs.stat("energy_control").name }
    assert_nil on_loop { rpg.defs.stat("willpower") }
    assert_equal 330, on_loop { rpg.value(npc, :strength) }, "entities keep working; data for removed statistics is ignored"

    # Prototype statistics go through the area draft.
    ok(http(:post, "/api/proto/set", { "id" => "sanctum:brute", "field" => "stats", "value" => '{"strength": 400, "intelligence": null}' }))
    assert_equal 330, on_loop { rpg.value(npc, :strength) }, "the draft does not touch the live prototype"
    ok(http(:post, "/api/draft/publish", { "area" => "sanctum" }))
    fresh = on_loop { @engine.world.spawn("sanctum:brute", into: @engine.world.room("sanctum:hall")) }
    assert_equal [400, false], on_loop { [rpg.value(fresh, :strength), rpg.block(fresh).has?(:intelligence)] }
    code, body = http(:post, "/api/proto/set", { "id" => "sanctum:brute", "field" => "stats", "value" => '{"strength": "lots"}' })
    assert_equal 422, code, body.inspect
  end
end
