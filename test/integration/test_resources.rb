# frozen_string_literal: true

require_relative "support"
require "net/http"

# Resources in a running server: the players' command and prompt bars,
# movement costs and exhaustion, staff commands and their audit, GMCP and
# MSDP (change-only), restarts and offline recovery, offline inspection and
# editing (locks, no stale writes), and the Studio's Resource Designer.
class TestResourcesIntegration < Minitest::Test
  include IntegrationHelpers

  AUDIT = []
  YamiMUD::Log.singleton_class.prepend(Module.new do
    def audit(msg)
      AUDIT << msg
      super
    end
  end)

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def config(extra = {})
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[example rpg resources], "start_room" => "sanctum:hall" },
                                 "studio" => { "enabled" => true, "port" => 0 },
                                 "rpg" => { "protocol_interval" => 0.1, "expiry_tick" => 0.1, "vitals_interval" => 0.2 } }, extra)
  end

  def on_loop
    q = Queue.new
    @engine.completions.push(-> { q << (begin; yield; rescue StandardError => e; e; end) })
    r = q.pop
    raise r if r.is_a?(StandardError)

    r
  end

  def rpg = @engine.rpg
  def char(name) = on_loop { @engine.world.character(name) }

  def test_players_see_their_resources_and_prompt_bars
    start_engine(@root, config)
    a = new_player("Alice", "Aria")
    out = a.cmd("resources", /Energy/)
    assert_match(/Health\s+\[#+\]\s+100\/100/, out)
    assert_match(/Stamina.*100\/100/, out)
    prompt = YamiMUD::ANSI.strip(a.cmd("look", /ENG 100\/100.*> /))
    assert_match(/<HP 100\/100 STA 100\/100 ENG 100\/100> /, prompt)
    d = a.cmd("vitals stamina", /exhausted: below[^\n]*\n/)
    assert_match(/2\/s, after 2(\.0)? s without use/, d)
    assert_match(/exhausted: below 1 \(no move\)/, d)
    a.cmd("res mana", "no resource called mana")
  end

  def test_movement_costs_and_exhaustion
    start_engine(@root, config)
    a = new_player("Alice", "Aria")
    aria = char("Aria")
    exit_dir = on_loop { aria.room.exits.values.find { |x| !x.closed? }.direction }
    on_loop { rpg.set_resource(aria, :stamina, 0.5) }
    a.expect(/catch your breath/) # the threshold's message when it was crossed
    out = a.cmd(exit_dir, /catch your breath|tired/)
    assert_match(/exhausted and must catch your breath/, out, "the restriction")
    assert_equal "sanctum:hall", on_loop { aria.room.id }, "did not move"
    on_loop { rpg.set_resource(aria, :stamina, 50) }
    a.cmd(exit_dir, /Exits:/)
    refute_equal "sanctum:hall", on_loop { aria.room.id }
    assert_operator on_loop { rpg.resource_value(aria, :stamina) }, :<, 50, "moving cost stamina"
  end

  def test_staff_commands_permissions_and_audit
    start_engine(@root, config)
    a = new_player("Alice", "Aria") # owner
    b = new_player("Bob", "Pim")
    b.cmd("rpgres Aria", /Huh|not allowed|Unknown/i) # players: no staff command
    on_loop do
      acc = @engine.accounts.find("bob")
      acc.role = "builder"
      @engine.accounts.save(acc)
    end
    b.cmd("rpgres Aria", "Only admins may inspect or change players' resources")
    a.cmd("rpgres Pim set health 40", "Health: 40/100")
    a.cmd("rpgres Pim max stamina 150", "Stamina: 150/150")
    a.cmd("rpgres Pim mod energy max add 50 vigor", "Applied vigor")
    a.cmd("rpgres Pim consume energy 30", "Energy: 70/150")
    a.cmd("rpgres Pim set health 900", "must be within 0..100")
    out = a.cmd("rpgres Pim energy", /vigor: add[^\n]*\n/)
    assert_match(/effective 150/, out)
    assert_match(/vigor: add 50 from admin:alice/i, out)
    assert_match(/RESOURCES Pim health=40 by alice \(owner\)/i, AUDIT.join("\n"))
    b.cmd("vitals", /Health.*40\/100/)
  end

  def test_gmcp_vitals_and_msdp_are_change_only
    start_engine(@root, config)
    m = client(mudlet: true)
    m.expect("Account name:")
    m.cmd("Mia", "(y/n)")
    m.cmd("y", "Choose a password:")
    m.cmd("secret123", "Repeat")
    m.cmd("secret123", "Choice:")
    m.cmd("new", "Character name:")
    m.cmd("Mira", "> ")
    v = m.gmcp_message("Char.Vitals")[1]
    assert_equal({ "health" => 100, "health_max" => 100, "stamina" => 100, "stamina_max" => 100, "energy" => 100, "energy_max" => 100 }, v)
    r = m.gmcp_message("Char.Resources")[1]
    assert_equal %w[health stamina energy], r["resources"].map { |x| x["id"] }
    count = -> { m.gmcp.count { |p, _| p == "Char.Vitals" } }
    sleep 0.6
    idle = count.()
    sleep 0.6
    assert_equal idle, count.(), "full and idle: nothing is sent"
    mira = char("Mira")
    on_loop { rpg.consume(mira, :stamina, 20) }
    m.wait_for { count.() > idle }
    assert_equal 80, m.gmcp.reverse.find { |p, _| p == "Char.Vitals" }[1]["stamina"]
    m.wait_for(15) { m.gmcp.reverse.find { |p, _| p == "Char.Vitals" }[1]["stamina"] == 100 }
    full = count.()
    sleep 0.8
    assert_equal full, count.(), "recovered: updates stop"
    sent = m.gmcp.select { |p, _| p == "Char.Vitals" }.map { |_, d| d["stamina"] }
    assert_equal sent, sent.chunk_while { |x, y| x == y }.map(&:first), "never the same values twice in a row"
    m.send_msdp([["REPORT", "HEALTH"], ["REPORT", "STAMINA_MAX"], ["REPORT", "RESOURCES"]])
    m.wait_for { m.msdp.any? { |k, _| k == "RESOURCES" } }
    assert_equal "100", m.msdp.reverse.find { |k, _| k == "HEALTH" }[1]
    assert_equal({ "NAME" => "Energy", "VALUE" => "100", "MAX" => "100" }, m.msdp.reverse.find { |k, _| k == "RESOURCES" }[1]["ENG"])
  end

  def test_values_survive_restart_with_offline_recovery
    start_engine(@root, config)
    a = new_player("Alice", "Aria")
    aria = char("Aria")
    on_loop { rpg.consume(aria, :health, 50) }
    on_loop { rpg.reserve(aria, :energy, 25, token: "spell") }
    a.cmd("quit", "Goodbye")
    stop_engine
    sleep 2
    start_engine(@root, config)
    login("Alice", "Aria")
    aria = char("Aria")
    hp = on_loop { rpg.resource_value(aria, :health) }
    assert_operator hp, :>=, 50.0
    assert_operator hp, :<, 60.0, "time away counted at the offline rate (after the 6 s delay: nothing yet)"
    assert_equal 25.0, on_loop { rpg.block(aria).reserved("energy") }
  end

  def test_offline_inspection_and_editing
    start_engine(@root, config)
    a = new_player("Alice", "Aria") # owner
    b = new_player("Bob", "Pim")
    b.cmd("quit", "Goodbye")
    wait_until { on_loop { @engine.world.character("Pim").nil? } }
    out = a.cmd("rpgres Pim", /Energy/)
    assert_match(/\(offline\)/, out)
    a.cmd("rpgres Pim set health 33", /offline, saved.*Health: 33\/100/)
    a.cmd("rpgstat Pim base strength 77", /offline, saved.*Strength: natural 77/)
    # Refused while online: the live tools apply.
    c = login("Bob", "Pim")
    assert_raises(YamiMUD::ValidationError) { on_loop { @engine.offline.edit("Pim", by: "test") { |_ch, _| nil } } }
    assert_equal 33.0, on_loop { rpg.resource_value(@engine.world.character("Pim"), :health) }.floor
    assert_equal 77, on_loop { rpg.value(@engine.world.character("Pim"), :strength) }
    c.cmd("quit", "Goodbye")
    wait_until { on_loop { @engine.world.character("Pim").nil? } }
    # Locked while being written: a login waits.
    on_loop { @engine.offline.instance_variable_get(:@locks)["pim"] = ["test", Process.clock_gettime(Process::CLOCK_MONOTONIC)] }
    d = client
    d.expect("Account name:")
    d.cmd("Bob", "Password:")
    d.cmd("secret123", "Choice:")
    d.cmd("Pim", "being updated by staff")
    on_loop { @engine.offline.instance_variable_get(:@locks).clear }
    # A stale base: the save file changed between reading and writing.
    err = assert_raises(YamiMUD::ValidationError) do
      on_loop do
        @engine.offline.edit("Pim", by: "test") do |ch, lib|
          lib.set_resource(ch, :health, 1)
          @engine.store.write_json(YamiMUD::PlayerStore.path_for("pim"), @engine.store.read_json(YamiMUD::PlayerStore.path_for("pim")).merge("title" => "changed elsewhere"))
        end
      end
    end
    assert_match(/changed while editing/, err.message)
    refute on_loop { @engine.offline.locked?("pim") }
    assert_match(/OFFLINE Pim changed by alice/i, AUDIT.join("\n"))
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

  def test_resource_designer
    start_engine(@root, config) do |e|
      e.accounts.create("Owner", "secret123", role: "owner")
      e.accounts.create("Bob", "secret123", role: "builder")
    end
    npc = on_loop do
      w = @engine.world
      p = w.create_prototype(w.areas["sanctum"], "brute", "npc", { "name" => "a brute", "resources" => { "health" => { "max" => 300 } } })
      w.spawn(p.id, into: w.room("sanctum:hall"))
    end
    studio_login("Bob")
    d = ok(http(:get, "/api/resources/defs"))
    assert d["enabled"]
    assert_equal %w[health stamina energy], d["live"]["resources"].map { |r| r["id"] }
    refute d["can_edit"]
    assert_equal 403, http(:post, "/api/record/create", { "type" => "rpg_resource", "id" => "mana", "where" => "global" })[0]
    assert_equal 403, http(:get, "/api/resources/entity?id=#{npc.id}")[0]
    sim = ok(http(:post, "/api/resources/simulate", { "resource" => "stamina", "start" => 0, "seconds" => 20, "step" => 5, "just_used" => true }))
    assert_equal [0, 6, 16, 26, 36].map(&:to_f), sim["samples"].map { |s| s["value"] }, "2 s delay, then 2/s"
    sim = ok(http(:post, "/api/resources/simulate", { "resource" => "health", "start" => 0, "seconds" => 10, "step" => 10, "position" => "sleep",
                                                       "modifiers" => [{ "target" => "regen", "op" => "mult", "value" => 2 }] }))
    assert_equal 50.0, sim["samples"].last["value"], "0.5/s x sleep 5 x 2"

    studio_login("Owner")
    ent = ok(http(:get, "/api/resources/entity?id=#{npc.id}"))
    assert_equal [300.0, 300.0], ent["resources"].first.values_at("value", "max")
    changed = ok(http(:post, "/api/resources/entity", { "id" => npc.id, "changes" => [
                        { "op" => "consume", "resource" => "health", "value" => 100 },
                        { "op" => "apply", "modifier" => { "resource" => "health", "target" => "max", "op" => "add", "value" => 50 } }
                      ] }))
    hp = changed["resources"].find { |r| r["id"] == "health" }
    assert_equal [233, 350.0], [hp["value"].floor, hp["max"]], "health keeps its percentage when its maximum changes"
    code, = http(:post, "/api/resources/entity", { "id" => npc.id, "changes" => [{ "op" => "consume", "resource" => "health", "value" => 10 },
                                                                                { "op" => "consume", "resource" => "health", "value" => 5000 }] })
    assert_equal 422, code
    assert_in_delta 233.3, on_loop { rpg.resource_value(npc, :health) }, 1, "all or nothing"

    # Definitions through the geography draft.
    ok(http(:post, "/api/record/create", { "type" => "regen_policy", "id" => "calm", "where" => "global", "data" => { "rate" => 1 } }))
    ok(http(:post, "/api/record/create", { "type" => "rpg_resource", "id" => "mana", "where" => "global",
                                           "data" => { "name" => "Mana", "abbrev" => "MP", "max" => 40, "regen" => "calm" } }))
    d = ok(http(:get, "/api/resources/defs"))
    assert_includes d["draft"]["resources"].map { |r| r["id"] }, "mana"
    assert_nil on_loop { rpg.defs.resource("mana") }, "live untouched until published"
    ok(http(:post, "/api/record/create", { "type" => "rpg_resource", "id" => "broken", "where" => "global", "data" => { "max" => -5 } }))
    code, body = http(:post, "/api/draft/publish", { "area" => "geography" })
    assert_equal 422, code
    assert_match(/rpg_resource broken/, body["error"])
    ok(http(:post, "/api/record/delete", { "type" => "rpg_resource", "id" => "broken", "where" => "global" }))
    ok(http(:post, "/api/draft/publish", { "area" => "geography", "message" => "mana" }))
    assert_equal 40.0, on_loop { rpg.defs.resource("mana").max }
    revs = ok(http(:get, "/api/revisions?area=geography"))["revisions"]
    ok(http(:post, "/api/revision/rollback", { "area" => "geography", "n" => revs.first["n"] - 1 }))
    assert_nil on_loop { rpg.defs.resource("mana") }

    # Prototype resources through the area draft.
    ok(http(:post, "/api/proto/set", { "id" => "sanctum:brute", "field" => "resources", "value" => '{"health": {"max": 500}, "stamina": 80}' }))
    ok(http(:post, "/api/draft/publish", { "area" => "sanctum" }))
    fresh = on_loop { @engine.world.spawn("sanctum:brute", into: @engine.world.room("sanctum:hall")) }
    assert_equal [500.0, 80.0], on_loop { [rpg.resource_max(fresh, :health), rpg.resource_max(fresh, :stamina)] }
    code, = http(:post, "/api/proto/set", { "id" => "sanctum:brute", "field" => "resources", "value" => '{"health": {"max": -1}}' })
    assert_equal 422, code

    # Offline players (admins): the save file, answered once written.
    p = new_player("Pat", "Pella")
    p.cmd("quit", "Goodbye")
    wait_until { on_loop { @engine.world.character("Pella").nil? } }
    off = ok(http(:post, "/api/resources/entity", { "id" => "Pella", "changes" => [{ "op" => "set", "resource" => "health", "value" => 12 }] }))
    assert off["offline"]
    assert_equal 12.0, off["resources"].find { |r| r["id"] == "health" }["value"].floor
    assert_equal 12, ok(http(:get, "/api/resources/entity?id=Pella"))["resources"].first["value"].floor
    st = ok(http(:post, "/api/stats/entity", { "id" => "Pella", "changes" => [{ "op" => "base", "stat" => "speed", "value" => 44 }] }))
    assert_equal 44, st["stats"].find { |s| s["id"] == "speed" }["effective"]
    studio_login("Bob")
    assert_equal 403, http(:get, "/api/resources/entity?id=Pella")[0]
  end
end
