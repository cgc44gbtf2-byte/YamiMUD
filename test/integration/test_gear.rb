# frozen_string_literal: true

require_relative "support"
require "net/http"

# Equipment, sets and crafting in a running server: player commands,
# GMCP, staff commands with permissions and audit, shops (selling,
# repairs, appraisal, crafting services), NPC production, and the
# Studio's Equipment tab (previews, inspector, drafts, publishing,
# rollback).
class TestGearIntegration < Minitest::Test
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
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[example rpg resources equipment], "start_room" => "sanctum:hall" },
                                 "studio" => { "enabled" => true, "port" => 0 },
                                 "gear" => { "protocol_interval" => 0.1 } }, extra)
  end

  def on_loop
    q = Queue.new
    @engine.completions.push(-> { q << (begin; yield; rescue StandardError => e; e; end) })
    r = q.pop
    raise r if r.is_a?(StandardError)

    r
  end

  def gear = @engine.gear
  def char(name) = on_loop { @engine.world.character(name) }

  def to_smithy(name)
    on_loop do
      c = @engine.world.character(name)
      @engine.world.move_actor(c, @engine.world.room("armory:smithy"), silent: true)
    end
  end

  def give(name, proto, n = 1)
    on_loop do
      c = @engine.world.character(name)
      Array.new(n) { @engine.world.spawn(proto, into: c) }
    end
  end

  def test_wearing_inspecting_comparing_and_sets
    start_engine(@root, config)
    a = new_player("Alice", "Aria")
    give("Aria", "armory:steel_sword")
    give("Aria", "armory:iron_dagger")
    %w[shadow_hood shadow_mask shadow_cloak].each { |k| give("Aria", "armory:#{k}") }
    a.cmd("wield sword", "You wield a steel sword (primary hand)")
    a.cmd("wear dagger", "You wield an iron dagger (secondary hand)")
    out = a.cmd("eq", /Carrying[^\n]*\n/)
    assert_match(/<primary hand>\s+a steel sword/, YamiMUD::ANSI.strip(out))
    a.cmd("drop sword", "You must remove a steel sword first")
    insp = YamiMUD::ANSI.strip(a.cmd("inspect sword", /\+2 Strength[^\n]*\n/))
    assert_match(/STANDARD QUALITY/, insp)
    assert_match(/Steel . One-handed sword/, insp)
    assert_match(/Slash\s+Thrust/, insp)
    assert_match(/Damage\s+4.9\s/, insp)
    assert_match(/\+2 Strength/, insp)
    assert_match(/Requires\s+strength 5\+/, insp)
    a.cmd("remove sword", "You remove a steel sword")
    give("Aria", "armory:steel_sword")
    cmp = YamiMUD::ANSI.strip(a.cmd("compare sword with dagger", /durability[^\n]*\n/))
    assert_match(/weight\s+3\s+1 \(-2\)/, cmp)
    %w[hood mask cloak].each { |k| a.cmd("wear #{k}", "You wear") }
    sets = YamiMUD::ANSI.strip(a.cmd("sets", /Bonuses add up/))
    assert_match(/Shadowstalker: 3 of 6 pieces/, sets)
    assert_match(/next bonus at 4 pieces/, sets)
    assert_equal 25, on_loop { @engine.rpg.value(@engine.world.character("Aria"), :speed) }, "10 + 15 from three pieces"
    inv = YamiMUD::ANSI.strip(a.cmd("i", /Weight[^\n]*\n/))
    assert_match(%r{Weight \d+(\.\d)?/100: Unencumbered}, inv)
  end

  def test_crafting_commands_and_cancel
    start_engine(@root, config)
    a = new_player("Alice", "Aria")
    to_smithy("Aria")
    give("Aria", "armory:smith_hammer")
    give("Aria", "armory:iron_ingot", 1)
    give("Aria", "armory:leather_strip")
    a.cmd("recipes iron dagger", /You can make it now/)
    a.cmd("craft iron dagger", "You begin making Iron Dagger")
    a.cmd("crafting", /Iron Dagger \[/)
    a.cmd("drop ingot", "is being used for crafting")
    a.cmd("craft cancel", "your materials are returned")
    a.cmd("crafting", "You aren't making anything")
    assert_equal 1, on_loop { @engine.world.character("Aria").items.select { |i| i.proto_id == "armory:iron_ingot" }.sum { |i| YamiMUD::Gear::ItemData.qty(i) } }
    give("Aria", "armory:iron_ingot", 1)
    a.cmd("craft steel ingot", "You begin making Steel Ingot")
    a.expect(/You make a steel ingot|fails|manage only|fine piece|Exceptional/, timeout: 15)
  end

  def test_salvage_enhance_socket_detach_appraise
    start_engine(@root, config)
    a = new_player("Alice", "Aria")
    give("Aria", "armory:steel_sword")
    give("Aria", "armory:ruby")
    a.cmd("socket ruby in sword", "You set a ruby into a steel sword")
    assert_match(/[◆*] Ruby\s+\+[\d.]+ /, YamiMUD::ANSI.strip(a.cmd("inspect sword", /Ruby[^\n]*\n/)))
    a.cmd("detach ruby from sword", "You take a ruby out of a steel sword")
    a.cmd("appraise sword", /You guess a steel sword is worth \d+-\d+ coins/)
    give("Aria", "armory:mail_hauberk")
    a.cmd("salvage hauberk", /You take a mail hauberk apart: an iron ingot \(x\d+\)/)
  end

  def test_shop_selling_repairs_and_staff_commands
    start_engine(@root, config)
    on_loop do
      w = @engine.world
      w.geography.records["shop"] ||= {}
      area = w.areas["armory"]
      area.records["shop"] = { "forge_shop" => { "name" => "The Forge", "room" => "armory:smithy", "buys" => ["all"], "repairs" => true, "appraises" => true } }
      @engine.world_definitions_changed
    end
    a = new_player("Alice", "Aria") # owner
    b = new_player("Bob", "Pim")
    to_smithy("Aria")
    to_smithy("Pim")
    sword = give("Pim", "armory:steel_sword").first
    on_loop { gear.degrade(sword, 50) }
    on_loop { @engine.world.character("Pim").adjust_balance("coins", 500) }
    b.cmd("appraise sword", /worth \d+ coins/)
    b.cmd("repair sword", /is repaired for \d+ coins/)
    assert_equal 150.0, on_loop { gear.view(sword).durability }
    b.cmd("value sword", /\d+/)
    b.cmd("gear Aria", /Huh\?|Unknown command/) # (1.0.26: may name a near one)
    a.cmd("gear Pim give armory:iron_ingot 5", "Gave Pim 5 x an iron ingot")
    a.cmd("gear Pim", /iron ingot x5/)
    a.cmd("gear Pim durability sword 10", %r{a steel sword: 10/150})
    a.cmd("gear Pim learn steel_sword", "Pim learns steel_sword")
    a.cmd("gear Pim loot bandit_pockets 4", "Generated:")
    log = AUDIT.join("\n")
    assert_match(/GEAR give armory:iron_ingot x5 to Pim by alice \(owner\)/i, log)
    assert_match(/GEAR durability i-\S+=10.0 by alice/i, log)
  end

  def test_partial_stacks_offline_staff_and_unique_items
    start_engine(@root, config)
    a = new_player("Alice", "Aria") # owner
    b = new_player("Bob", "Pim")
    to_smithy("Aria")
    to_smithy("Pim")
    a.cmd("gear Pim give armory:iron_ingot 5", "Gave Pim 5 x an iron ingot")
    b.cmd("drop 2 ingot", "You drop an iron ingot (x2).")
    assert_match(/iron ingot \(x3\)|iron ingot x3/, YamiMUD::ANSI.strip(b.cmd("i", /Weight[^\n]*\n/)))
    b.cmd("get 1 ingot", "You get an iron ingot.")
    b.cmd("give 9 ingot to Aria", "There are only 4 of an iron ingot.")
    b.cmd("give 3 ingot to Aria", "You give an iron ingot (x3) to Aria.")
    counts = on_loop do
      %w[Aria Pim].map { |n| @engine.world.character(n).items.select { |i| i.proto_id == "armory:iron_ingot" }.sum { |i| YamiMUD::Gear::ItemData.qty(i) } }
    end
    assert_equal [3, 1], counts, "units moved, none made or lost"
    assert_equal 1, on_loop { @engine.world.room("armory:smithy").items.count { |i| i.proto_id == "armory:iron_ingot" } }

    # a player who is not in the game
    b.cmd("wield sword", /You (aren't carrying|don't)|wield/) # (nothing to wield yet)
    a.cmd("gear Pim give armory:steel_sword", "Gave Pim")
    b.cmd("wield sword", "You wield a steel sword")
    b.cmd("quit", "Goodbye")
    sleep 0.5
    out = YamiMUD::ANSI.strip(a.cmd("gear pim", /recipes|\(offline\)[^\n]*\n(?:.*\n)*.*steel sword[^\n]*\n/))
    assert_match(/\(offline\)/, out)
    assert_match(/a steel sword \[i-\S+\] \(worn: primary hand/, out)
    a.cmd("gear pim unequip sword", "(offline, saved) Took a steel sword off Pim.")
    a.cmd("gear pim give armory:silver_ring", "(offline, saved) Gave Pim 1 x")
    a.cmd("gear pim learn steel_sword", "(offline, saved) Pim learns steel_sword.")
    a.cmd("gear pim cancel x", "Offline:")
    b2 = login("Bob", "Pim")
    inv = YamiMUD::ANSI.strip(b2.cmd("eq", /Carrying[^\n]*\n/))
    refute_match(/primary hand>\s+a steel sword/, inv, "taken off while away")
    assert(on_loop { @engine.world.character("Pim").items.any? { |i| i.proto_id == "armory:silver_ring" } })
    assert_includes on_loop { Array(@engine.world.character("Pim").craft_data["known"]) }, "steel_sword"
    a.cmd("gear unique", /No world-unique items exist|World-unique items/)
    log = AUDIT.join("\n")
    assert_match(/OFFLINE Pim changed by alice/i, log)
    assert_match(/GEAR give armory:silver_ring x1 to Pim \(offline\)/, log)
  end

  def test_npc_production_feeds_shop_stock
    start_engine(@root, config)
    shop = on_loop do
      w = @engine.world
      w.areas["armory"].records["shop"] = { "smithy" => { "name" => "Smithy", "keeper" => "armory:smith", "sells" => %w[armory:steel_ingot armory:iron_ingot],
                                                         "stock" => { "armory:steel_ingot" => 0, "armory:iron_ingot" => 4 } } }
      @engine.world_definitions_changed
      @engine.gameplay.shops_by_keeper["armory:smith"].first
    end
    smith = on_loop { @engine.world.npcs.find { |n| n.proto_id == "armory:smith" } || @engine.world.spawn("armory:smith", into: @engine.world.room("armory:smithy")) }
    on_loop { gear.npc_craft(smith, "steel_ingot", seed: 3) }
    sleep 0.2
    on_loop do
      job = Array(smith.craft_data["jobs"]).first
      gear.complete_job(smith, job["id"]) if job
    end
    stock = on_loop { [@engine.gameplay.economy.stock(shop, "armory:iron_ingot"), @engine.gameplay.economy.stock(shop, "armory:steel_ingot")] }
    assert_equal 2, stock[0], "two iron ingots taken from the shop's own stock"
    assert_includes [0, 1], stock[1], "the steel ingot joins the stock (unless the attempt failed)"
    assert_raises(YamiMUD::ValidationError) do
      on_loop do
        3.times { gear.npc_craft(smith, "steel_ingot", seed: 1) }
      end
    end
  end

  def test_gmcp_equipment_is_change_only
    start_engine(@root, config)
    m = client(mudlet: true)
    m.expect("Account name:")
    m.cmd("Mia", "(y/n)")
    m.cmd("y", "Choose a password:")
    m.cmd("secret123", "Repeat")
    m.cmd("secret123", "Choice:")
    m.cmd("new", "Character name:")
    m.cmd("Mira", "> ")
    eq = m.gmcp_message("Char.Equipment")[1]
    assert(eq["slots"].any? { |s| s["slot"] == "finger.2" })
    inv = m.gmcp_message("Char.Inventory")[1]
    assert_equal "Unencumbered", inv["encumbrance"]["state_name"]
    count = -> { m.gmcp.count { |p, _| p == "Char.Equipment" } }
    sleep 0.5
    idle = count.()
    sleep 0.5
    assert_equal idle, count.(), "nothing changes: nothing is sent"
    give("Mira", "armory:silver_ring")
    m.cmd("wear ring", "You wear a silver ring")
    m.wait_for { count.() > idle }
    last = m.gmcp.reverse.find { |p, _| p == "Char.Equipment" }[1]
    assert_equal ["a silver ring"], last["slots"].find { |s| s["slot"] == "finger" }["items"].map { |i| i["name"] }
  end

  # The client's panels name an item as the game's own text does: its
  # custom name when it has one.
  def test_gmcp_shows_custom_item_names
    start_engine(@root, config)
    m = client(mudlet: true)
    m.expect("Account name:")
    m.cmd("Nia", "(y/n)")
    m.cmd("y", "Choose a password:")
    m.cmd("secret123", "Repeat")
    m.cmd("secret123", "Choice:")
    m.cmd("new", "Character name:")
    m.cmd("Nira", "> ")
    ring, dagger = give("Nira", "armory:silver_ring") + give("Nira", "armory:iron_dagger")
    on_loop do
      gear.change_item(ring) { |g| g["name"] = "the Ring of Hollow Stars" }
      gear.change_item(dagger) { |g| g["name"] = "Pip's old knife" }
    end
    eq_count = -> { m.gmcp.count { |p, _| p == "Char.Equipment" } }
    before = eq_count.()
    m.cmd("wear ring", "You wear the Ring of Hollow Stars")
    m.wait_for { eq_count.() > before }
    eq = m.gmcp.reverse.find { |p, _| p == "Char.Equipment" }[1]
    assert_equal ["the Ring of Hollow Stars"], eq["slots"].find { |s| s["slot"] == "finger" }["items"].map { |i| i["name"] }
    m.wait_for { m.gmcp.reverse.find { |p, _| p == "Char.Inventory" }&.dig(1, "items")&.any? { |i| i["name"] == "Pip's old knife" } }
    inv = m.gmcp.reverse.find { |p, _| p == "Char.Inventory" }[1]
    assert_includes inv["items"].map { |i| i["name"] }, "Pip's old knife"
    refute_includes inv["items"].map { |i| i["name"] }, "an iron dagger"
  end

  # -- studio ----------------------------------------------------------------------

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

  def test_equipment_studio
    start_engine(@root, config) do |e|
      e.accounts.create("Owner", "secret123", role: "owner")
      e.accounts.create("Bob", "secret123", role: "builder")
    end
    npc = on_loop { @engine.world.spawn("armory:bandit", into: @engine.world.room("armory:smithy")) }
    studio_login("Bob")
    d = ok(http(:get, "/api/gear/defs"))
    assert d["enabled"]
    refute d["can_edit"]
    assert_equal 13, d["live"]["item_category"].size - 3
    assert_equal 403, http(:post, "/api/record/create", { "type" => "material", "id" => "mithril", "where" => "global" })[0]
    assert_equal 403, http(:get, "/api/gear/entity?id=#{npc.id}")[0], "not one of Bob's areas"
    pv = ok(http(:post, "/api/gear/preview/item", { "proto" => "armory:iron_dagger", "material" => "steel", "quality" => "fine" }))
    assert_equal 80 * 1.5 * 1.2, pv["view"]["max_durability"]
    assert_equal 80.0, pv["base"]["max_durability"]
    nouns = pv["strike_nouns"]
    refute_empty nouns, "what the dagger's blows are called in combat"
    assert_equal pv["view"]["weapon"]["profiles"].keys.sort, nouns.keys.sort
    nouns.each { |prof, word| assert_equal YamiMUD::Gear.profile_noun(prof, pv["view"]["weapon"]["profiles"][prof]), word }
    sp = ok(http(:post, "/api/gear/preview/set", { "set" => "shadowstalker" }))
    assert_equal [2, 3, 4], sp["rows"][3]["thresholds"]
    assert_equal ["shadow_step"], sp["rows"][5]["unlocks"]
    rp = ok(http(:post, "/api/gear/preview/recipe", { "recipe" => "steel_sword", "samples" => 500, "seed" => 2 }))
    assert_in_delta 100, rp["odds"].values.sum, 0.5
    rp2 = ok(http(:post, "/api/gear/preview/recipe", { "recipe" => "steel_sword", "samples" => 500, "seed" => 2 }))
    assert_equal rp["odds"], rp2["odds"], "seeded"
    lp = ok(http(:post, "/api/gear/preview/loot", { "table" => "armory_chest", "samples" => 1000 }))
    assert_equal 100.0, lp["items"].find { |i| i["proto"] == "armory:iron_ingot" }["chance"], "guaranteed"
    ep = ok(http(:post, "/api/gear/preview/enhancement", { "enhancement" => "sharpen" }))
    assert_equal [0.95, 0.8, 0.65, 0.5, 0.35], ep["levels"].map { |l| l["chance"] }

    studio_login("Owner")
    ins = ok(http(:get, "/api/gear/entity?id=#{npc.id}"))
    assert_equal 2, ins["items"].count { |i| i["worn"] }
    dagger = ins["items"].find { |i| i["proto"] == "armory:iron_dagger" }
    ch = ok(http(:post, "/api/gear/entity", { "id" => npc.id, "changes" => [{ "op" => "unequip", "item" => dagger["id"] },
                                                                           { "op" => "give", "proto" => "armory:steel_sword" }] }))
    refute ch["items"].find { |i| i["id"] == dagger["id"] }["worn"]
    code, = http(:post, "/api/gear/entity", { "id" => npc.id, "changes" => [{ "op" => "give", "proto" => "armory:slag" },
                                                                           { "op" => "durability", "item" => "i-nope", "value" => 1 }] })
    assert_equal 422, code
    refute(on_loop { npc.items.any? { |i| i.proto_id == "armory:slag" } }, "checked first: nothing applied")
    assert_match(/GEAR a bandit unequipped i-\S+ by Owner \(studio\)/, AUDIT.join("\n"))

    # Definitions through the geography draft.
    ok(http(:post, "/api/record/create", { "type" => "material", "id" => "mithril", "where" => "global",
                                           "data" => { "name" => "Mithril", "weight" => 0.4, "durability" => 3, "value" => 50 } }))
    d = ok(http(:get, "/api/gear/defs"))
    assert(d["draft"]["material"].any? { |m| m["id"] == "mithril" })
    assert_nil on_loop { gear.defs.material("mithril") }, "live untouched until published"
    pv = ok(http(:post, "/api/gear/preview/item", { "proto" => "armory:iron_dagger", "material" => "mithril", "draft" => true }))
    assert_equal 240.0, pv["view"]["max_durability"]
    ok(http(:post, "/api/record/create", { "type" => "item_set", "id" => "broken_set", "where" => "global", "data" => { "pieces" => ["armory:ruby"] } }))
    code, body = http(:post, "/api/draft/publish", { "area" => "geography" })
    assert_equal 422, code
    assert_match(/item_set broken_set/, body["error"])
    ok(http(:post, "/api/record/delete", { "type" => "item_set", "id" => "broken_set", "where" => "global" }))
    ok(http(:post, "/api/draft/publish", { "area" => "geography", "message" => "mithril" }))
    assert on_loop { gear.defs.material("mithril") }
    revs = ok(http(:get, "/api/revisions?area=geography"))["revisions"]
    ok(http(:post, "/api/revision/rollback", { "area" => "geography", "n" => revs.first["n"] - 1 }))
    assert_nil on_loop { gear.defs.material("mithril") }

    # Prototype gear through the area draft.
    ok(http(:post, "/api/proto/set", { "id" => "armory:slag", "field" => "gear", "value" => '{"category": "misc", "weight": 9}' }))
    ok(http(:post, "/api/draft/publish", { "area" => "armory" }))
    assert_equal 9.0, on_loop { gear.view(@engine.world.spawn("armory:slag", into: @engine.world.room("armory:smithy"))).weight }
    code, = http(:post, "/api/proto/set", { "id" => "armory:slag", "field" => "gear", "value" => '{"category": "misc", "nonsense": 1}' })
    assert_equal 422, code
  end
end
