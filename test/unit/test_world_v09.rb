# frozen_string_literal: true

require_relative "../test_helper"

# 0.9.0 subsystems against a booted engine (no loop thread: every step is
# driven by the test, so results are deterministic).
class TestWorldV09 < Minitest::Test
  include YamiMUD

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def teardown
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    super
  end

  def boot(extra = {})
    base = { "game" => { "content_packs" => %w[worldkit], "start_room" => "t:a" },
             "ai" => { "danger_conditions" => { "fire" => 3 } } }
    @engine = Engine.new(build_config(@root, Config.deep_merge(base, extra))).boot!
    @world = @engine.world
    @area = @world.areas["t"]
    @a = @world.room("t:a")
    @b = @world.create_room(@area, "b", "Room B")
    @c = @world.create_room(@area, "c", "Room C")
    @world.link(@a, "east", @b)
    @world.link(@b, "west", @a)
    @world.link(@b, "east", @c)
    @world.link(@c, "west", @b)
    @world.geo_changed!
    @brain = @engine.brain
  end

  def set_hour(h) = @engine.environment.set_time("default", hour: h)

  def npc_with(mind, name: "villager", into: @a)
    @n = (@n || 0) + 1
    key = "#{name}#{@n}"
    proto = @world.create_prototype(@area, key, "npc", "name" => "a #{name}")
    proto["mind"] = mind
    @world.spawn("t:#{key}", into: into)
  end

  def item(key, data = {}, into: @a, kind: "item")
    @world.prototype("t:#{key}") || @world.create_prototype(@area, key, kind, { "name" => key.tr("_", " ") }.merge(data))
    @world.spawn("t:#{key}", into: into)
  end

  # -- autonomous NPCs ------------------------------------------------------------------

  def test_hungry_npc_eats_food_it_carries
    boot
    set_hour(12)
    npc = npc_with({ "food" => ["t:bread"], "activities" => %w[eat wander] })
    item("bread", into: npc)
    mind = @brain.mind(npc)
    mind.needs["hunger"] = 10
    @brain.think(npc)
    assert_equal "eat", mind.act["id"]
    assert_operator mind.need(:hunger), :>, 70
    assert_empty npc.items
  end

  def test_tired_npc_goes_home_at_night_and_sleeps_in_low_detail
    boot
    set_hour(23)
    npc = npc_with({ "home" => "t:c" })
    mind = @brain.mind(npc)
    mind.needs["energy"] = 5
    @brain.think(npc)
    assert_equal "sleep", mind.act["id"]
    assert_equal "jump", mind.act["phase"], "no player nearby: low detail travel"
    @brain.handle(npc, Time.now.to_f)
    assert_equal @c, npc.room
    assert_equal "busy", mind.act["phase"]
    assert npc.flag?("sleeping")
    # Waking up: the sleep is finished with the game time it lasted.
    mind.act["since"] = Time.now.to_f - 1200 # 4 game hours at time_scale 12
    @brain.think(npc)
    refute npc.flag?("sleeping")
    assert_operator mind.need(:energy), :>=, 99
  end

  def test_schedule_and_personality_shape_choices
    boot
    set_hour(10)
    worker = npc_with({ "work" => "t:b", "traits" => { "diligence" => 1.0 }, "work_hours" => "8-18", "wage" => 6 })
    idler = npc_with({ "work" => "t:b", "traits" => { "diligence" => 0.0 },
                       "schedule" => [{ "at" => "9-12", "activity" => "wander" }] })
    @brain.think(worker)
    @brain.think(idler)
    assert_equal "work", @brain.mind(worker).act["id"]
    assert_equal "wander", @brain.mind(idler).act["id"]
    # Work pays the wage per game hour worked.
    @brain.handle(worker, Time.now.to_f)
    @brain.mind(worker).act["since"] = Time.now.to_f - 600 # 2 game hours
    @brain.think(worker)
    assert_equal 12, worker.balance("coins")
  end

  def test_needs_decay_with_game_time
    boot
    npc = npc_with({ "needs" => { "hunger" => { "decay" => 10, "start" => 90 } } })
    mind = @brain.mind(npc)
    mind.decay!(3, Time.now.to_f)
    assert_in_delta 60, mind.need(:hunger), 0.01
    assert_in_delta 100, mind.need(:safety), 0.01 # negative decay recovers, capped
  end

  def test_memory_is_bounded_and_refreshes_duplicates
    boot
    npc = npc_with({ "memory" => 5 })
    mind = @brain.mind(npc)
    t = Time.now.to_f
    8.times { |i| mind.remember("saw", "c:p#{i}", now: t + i, salience: i == 0 ? 9 : 1) }
    assert_equal 5, mind.recall.size
    assert(mind.recall.any? { |m| m["s"] == "c:p0" }, "the salient memory is kept")
    mind.remember("saw", "c:p7", now: t + 100, salience: 4)
    assert_equal 5, mind.recall.size
    assert_equal 4, mind.recall("saw", subject: "c:p7").first["v"]
  end

  def test_socializing_builds_relationships_both_ways
    boot
    set_hour(14)
    a = npc_with({ "traits" => { "sociability" => 1.0 }, "activities" => %w[socialize] })
    b = npc_with({ "traits" => { "sociability" => 1.0 }, "activities" => %w[socialize] }, name: "friend")
    @brain.mind(a).needs["social"] = 0
    @brain.think(a)
    assert_equal "socialize", @brain.mind(a).act["id"]
    rel_ab = @brain.mind(a).relation("n:#{b.id}")
    rel_ba = @brain.mind(b).relation("n:#{a.id}")
    assert_equal 3, rel_ab["f"]
    assert_equal 3, rel_ba["f"]
    assert_operator rel_ab["a"], :>, 0
    assert_operator @brain.mind(a).need(:social), :>, 0
  end

  def test_npcs_notice_players_and_remember_them
    boot
    npc = npc_with({})
    ch = Character.new(id: "c1", name: "Pat", account_name: "pat")
    @world.register(ch)
    @world.move_actor(ch, @a)
    mind = @brain.mind(npc)
    assert_equal 1, mind.familiarity("c:pat")
    assert_equal 1, mind.recall("saw", subject: "c:pat").size
  end

  def test_danger_makes_npcs_flee_to_a_safe_room
    boot
    set_hour(12)
    npc = npc_with({ "traits" => { "courage" => 0.0 } }, into: @b)
    @engine.environment.set_condition("room:t:b", "fire", 80)
    mind = @brain.mind(npc)
    assert_equal 1, mind.recall("noticed").size
    assert_operator @brain.danger_level(@b), :>, 0
    @brain.think(npc)
    assert_equal "flee", mind.act["id"]
    assert_includes %w[t:a t:c], mind.act["dest"]
    @brain.handle(npc, Time.now.to_f)
    refute_equal @b, npc.room
    assert mind.knows?("danger:t:b")
    # api.danger: content packs raise the alarm the same way.
    other = npc_with({}, into: @a)
    @engine.api.danger(@a, level: 2, seconds: 30)
    assert_operator @brain.danger_level(@a), :>=, 2
    assert_equal 1, @brain.mind(other).recall("noticed").size
  end

  def test_gathering_and_trading_through_the_shared_systems
    boot
    set_hour(10)
    @world.create_prototype(@area, "ore", "item", "name" => "a lump of ore", "value" => 10)
    item("vein", { "resource" => { "yields" => "t:ore", "quantity" => 3, "max" => 3, "regen" => { "amount" => 1, "every" => 60 } } }, into: @c)
    @world.geography.records["shop"] = { "smithy" => { "name" => "Smithy", "room" => "t:a", "buys" => ["t:ore"], "wallet" => 100 } }
    @engine.world_definitions_changed
    npc = npc_with({ "gather" => ["t:ore"], "sells" => ["t:ore"], "traits" => { "diligence" => 1.0, "greed" => 1.0 },
                     "activities" => %w[gather trade], "market" => "t:a" }, into: @a)
    mind = @brain.mind(npc)
    mind.learn!("shop:smithy", room: "t:a", now: Time.now.to_f)
    @brain.think(npc)
    assert_equal "gather", mind.act["id"]
    assert_equal "t:c", mind.act["dest"]
    @brain.handle(npc, Time.now.to_f) # jump there and harvest
    assert_equal 1, npc.items.size
    assert_equal 2, @engine.interactions.quantity(@c.items.first)
    mind.act["until"] = Time.now.to_f
    @brain.think(npc)
    assert_equal "trade", mind.act["id"]
    @brain.handle(npc, Time.now.to_f)
    assert_empty npc.items
    assert_equal 5, npc.balance("coins")
    assert_equal 95, @engine.gameplay.economy.wallet(@engine.gameplay.index.get("shop", "smithy"))
  end

  def test_mind_state_persists_with_the_npc
    boot
    npc = npc_with({ "home" => "t:a" })
    mind = @brain.mind(npc)
    mind.remember("saw", "c:pat", now: 1.0, salience: 4)
    mind.relate!("c:pat", affinity: 12, familiarity: 5, now: 1.0)
    npc.adjust_balance("coins", 7)
    back = Mobile.from_h(JSON.parse(JSON.generate(npc.to_h)))
    assert_equal 12, back.mind_state.dig("rel", "c:pat", "a")
    assert_equal "saw", back.mind_state["mem"].first["k"]
    # The purse persists with the NPC's identity, in the ledger (0.20).
    assert_equal npc.id, back.id
    assert_equal 7, @engine.economy.ledger.balance("w:#{back.id}", "coins")
  end

  def test_simple_npcs_keep_lightweight_routines
    boot
    proto = @world.create_prototype(@area, "walker", "npc", "name" => "a walker")
    proto["route"] = { "rooms" => %w[t:a t:c], "interval" => 5 }
    npc = @world.spawn("t:walker", into: @a)
    refute @brain.mind?(npc)
    assert_equal 1, @engine.routines.counts["routed"]
  end

  def test_decisions_are_bounded_per_tick
    boot("ai" => { "decisions_per_tick" => 50, "tick_budget_ms" => 100 })
    120.times { npc_with({ "activities" => %w[wander] }) }
    @brain.instance_variable_get(:@due).each_key { |n| @brain.instance_variable_get(:@due)[n] = 0 }
    @brain.instance_variable_get(:@due).each { |n, _| @brain.enqueue(n, 0) }
    assert_equal 50, @brain.tick
    assert_equal 50, @brain.tick
    assert_equal 20, @brain.tick
  end

  # -- dialogue ---------------------------------------------------------------------------

  def dialogue_setup
    boot
    geo = @world.geography
    geo.records["quest"] = { "sacks" => { "name" => "Lost Sacks", "giver" => "t:miller", "objectives" => ["flag:found_sacks"],
                                          "rewards" => { "coins" => 5 } } }
    geo.records["dialogue"] = { "miller_talk" => Records.check("dialogue", {
                                                                  "start" => "hello",
                                                                  "nodes" => {
                                                                    "hello" => { "text" => "Flour's dear.",
                                                                                 "redirect" => [{ "if" => ["quest:sacks"], "to" => "thanks" }],
                                                                                 "choices" => [
                                                                                   { "text" => "Need help?", "to" => "job", "if" => ["!quest_active:sacks"] },
                                                                                   { "text" => "Buy a map (5)", "to" => "hello", "do" => ["charge:5", "give:t:map"], "once" => true },
                                                                                   { "text" => "Secret", "to" => "secret", "if" => ["affinity>=10"] },
                                                                                   { "text" => "Bye", "to" => "end" }
                                                                                 ] },
                                                                    "job" => { "text" => "Find my sacks?", "do" => ["accept:sacks", "affinity:5", "remember:helping"] },
                                                                    "thanks" => { "text" => "My sacks!", "do" => ["complete:sacks"] },
                                                                    "secret" => { "text" => "The mill floods at dusk.", "end" => true }
                                                                  }
                                                                }) }
    @world.create_prototype(@area, "map", "item", "name" => "a map")
    proto = @world.create_prototype(@area, "miller", "npc", "name" => "the miller")
    proto["dialogue"] = "miller_talk"
    proto["mind"] = {}
    @engine.world_definitions_changed
    @npc = @world.spawn("t:miller", into: @a)
    @pc = Character.new(id: "c1", name: "Pat", account_name: "pat")
    @world.register(@pc)
    @world.move_actor(@pc, @a)
    @dlg = @engine.gameplay.dialogue
  end

  def test_dialogue_branches_on_conditions_and_runs_effects
    dialogue_setup
    lines, conv = @dlg.start(@pc, @npc)
    assert_match(/Flour's dear/, lines.join)
    assert_equal ["Need help?", "Buy a map (5)", "Bye"], conv.choices.map { |c| c["text"] }
    out, conv2 = @dlg.choose(@pc, conv, 2) # cannot afford: nothing happens
    assert_match(/can't afford/, out.join)
    assert_same conv, conv2
    @pc.adjust_balance("coins", 10)
    out, conv = @dlg.choose(@pc, conv, 2)
    assert_match(/gives you a map/, out.join)
    assert_equal 5, @pc.balance("coins")
    refute_includes conv.choices.map { |c| c["text"] }, "Buy a map (5)", "a once-only choice disappears"
    out, conv = @dlg.choose(@pc, conv, 1)
    assert_match(/Quest accepted: Lost Sacks/, out.join)
    assert_nil conv
    mind = @engine.brain.mind(@npc)
    assert_equal 7, mind.affinity("c:pat") # 5 from the choice, 2 for talking at all
    assert_equal 1, mind.recall("helping", subject: "c:pat").size
    # Conditional responses: quest done -> redirect; affinity opens a branch.
    @pc.set_flag("found_sacks")
    @engine.gameplay.quests.complete(@pc, @engine.gameplay.quests.get("sacks"), giver: @npc)
    lines, = @dlg.start(@pc, @npc)
    assert_match(/My sacks!/, lines.join)
    mind.relate!("c:pat", affinity: 10, now: 1)
    @pc.quest_log["completed"].clear
    _, conv = @dlg.start(@pc, @npc)
    assert_includes conv.choices.map { |c| c["text"] }, "Secret"
    hist = @pc.conversations["miller_talk"]
    assert_equal 3, hist["n"]
    assert_includes hist["seen"], "job"
    back = Character.from_h(JSON.parse(JSON.generate(@pc.to_h)))
    assert_equal hist["seen"], back.conversations["miller_talk"]["seen"]
  end

  def test_dialogue_validation
    boot
    assert_raises(ValidationError) { Records.check("dialogue", "start" => "x", "nodes" => { "a" => { "text" => "hi" } }) }
    assert_raises(ValidationError) { Records.check("dialogue", "nodes" => { "a" => { "choices" => [{ "text" => "go", "to" => "nowhere" }] } }) }
    assert_raises(ValidationError) { Records.check("dialogue", "nodes" => { "a" => { "do" => ["explode:now"] } }) }
    assert_raises(ValidationError) { Records.check("dialogue", "nodes" => { "a" => { "choices" => [{ "text" => "x", "if" => ["affinity:9"] }] } }) }
  end

  # -- economy ----------------------------------------------------------------------------

  def shop_setup(fields)
    boot
    @world.create_prototype(@area, "bread", "item", "name" => "bread", "keywords" => ["bread"], "value" => 10)
    @world.geography.records["shop"] = { "bakery" => { "name" => "Bakery", "room" => "t:a", "sells" => ["t:bread"],
                                                       "buys" => ["t:bread"] }.merge(fields) }
    @engine.world_definitions_changed
    @gp = @engine.gameplay
    @shop = @gp.index.get("shop", "bakery")
    @pc = Character.new(id: "c1", name: "Pat", account_name: "pat")
    @world.register(@pc)
    @world.move_actor(@pc, @a)
    @pc.adjust_balance("coins", 1000)
  end

  def test_limited_stock_wallet_budget_and_restock
    shop_setup("stock" => { "t:bread" => 2 }, "max_stock" => 3, "wallet" => 12, "budget" => 10,
               "restock_every" => 600, "restock_amount" => 1)
    c = @gp.commerce
    offer = c.offers(@shop, @pc).first
    assert_equal 2, offer.stock
    c.buy(@pc, @shop, offer, 2)
    assert_empty c.offers(@shop, @pc), "sold out"
    assert_equal 32, @gp.economy.wallet(@shop) # 12 + 2 x 10
    assert_raises(ValidationError) { c.buy(@pc, @shop, offer, 1) }
    # Selling back: within the budget, and the bread joins the stock.
    c.sell(@pc, @shop, @pc.items.first)
    assert_equal 1, @gp.economy.stock(@shop, "t:bread")
    assert_equal 27, @gp.economy.wallet(@shop)
    c.sell(@pc, @shop, @pc.items.first) # spent 10: exactly the budget
    item("bread", into: @pc)
    err = assert_raises(ValidationError) { c.sell(@pc, @shop, @pc.items.first) }
    assert_match(/isn't buying any more/, err.message)
    # Restocking resets the budget and tops stock up to the maximum.
    @gp.economy.restock(@shop)
    assert_equal 0, @gp.economy.state(@shop)["spent"]
    assert_equal 3, @gp.economy.stock(@shop, "t:bread")
    err = assert_raises(ValidationError) { c.sell(@pc, @shop, @pc.items.first) }
    assert_match(/plenty of those/, err.message)
    assert_equal 3, @gp.economy.stock(@shop, "t:bread"), "never above max_stock"
  end

  def test_dynamic_prices_follow_supply
    shop_setup("stock" => { "t:bread" => 1 }, "max_stock" => 10, "dynamic" => true, "elasticity" => 1)
    scarce = @gp.commerce.offers(@shop, @pc).first.price
    @gp.economy.state(@shop)["stock"]["t:bread"] = 10
    plenty = @gp.commerce.offers(@shop, @pc).first.price
    assert_includes [18, 19], scarce # 10 x (1 + (5 - 1) / 5)
    assert_equal 5, plenty # 10 x 0.5 (the floor of the supply factor)
  end

  def test_unlimited_shop_unchanged_and_economy_state_persists
    shop_setup({})
    offer = @gp.commerce.offers(@shop, @pc).first
    assert_nil offer.stock
    @gp.commerce.buy(@pc, @shop, offer, 5)
    refute @gp.economy.tracked?(@shop)
    # Limited shop state round trip through the snapshot file.
    @world.geography.records["shop"]["bakery"]["stock"] = { "t:bread" => 4 }
    @engine.world_definitions_changed
    shop = @gp.index.get("shop", "bakery")
    @gp.commerce.buy(@pc, shop, @gp.commerce.offers(shop, @pc).first, 1)
    @engine.save_all!
    eco = Gameplay::Economy.new(@gp)
    assert_equal 3, eco.stock(shop, "t:bread")
  end

  # -- mechanisms ---------------------------------------------------------------------------

  def test_levers_linked_mechanisms_and_exits
    boot
    @a.get_exit("east").set_flag("door")
    @a.get_exit("east").set_flag("closed")
    @b.get_exit("west").set_flag("door")
    @b.get_exit("west").set_flag("closed")
    lever = item("lever", { "mechanism" => Interact::Specs.mechanism(
      "states" => %w[up down], "actions" => { "pull" => { "from" => ["up"], "to" => "down" }, "push" => { "from" => ["down"], "to" => "up" } },
      "effects" => { "down" => [{ "signal" => "gate1", "value" => "open" }], "up" => [{ "signal" => "gate1", "value" => "close" }] }
    ) })
    gate = item("winch", { "mechanism" => Interact::Specs.mechanism(
      "states" => %w[shut raised], "channel" => "gate1", "listen" => { "open" => "raised", "close" => "shut" },
      "effects" => { "raised" => [{ "exit" => "t:a/east", "do" => "open" }, { "message" => "The gate rises." }],
                     "shut" => [{ "exit" => "t:a/east", "do" => "close" }] }
    ) }, into: @c)
    pc = Character.new(id: "c1", name: "Pat", account_name: "pat")
    @world.register(pc)
    @world.move_actor(pc, @a)
    sys = @engine.interactions
    assert_match(/now down/, sys.operate(pc, lever, "pull"))
    assert_equal "raised", sys.state_of(gate)
    refute @a.get_exit("east").closed?
    refute @b.get_exit("west").closed?, "both sides of the door"
    assert_raises(ValidationError) { sys.operate(pc, lever, "pull") } # already down
    sys.operate(pc, lever, "push")
    assert @a.get_exit("east").closed?
    assert_equal({ "state" => "up" }, lever["mech"]) # saved on the item
  end

  def test_durability_destruction_repair_and_rebuilding
    boot
    @world.create_prototype(@area, "plank", "item", "name" => "a plank")
    @world.create_prototype(@area, "rubble", "item", "name" => "a heap of rubble")
    pc = Character.new(id: "c1", name: "Pat", account_name: "pat")
    @world.register(pc)
    @world.move_actor(pc, @a)
    sys = @engine.interactions
    bench = item("bench", { "mechanism" => Interact::Specs.mechanism(
      "durability" => 10, "repair" => { "items" => { "t:plank" => 1 } }, "furniture" => { "capacity" => 1, "positions" => %w[sit] }
    ) })
    sys.use_furniture(pc, bench, "sit")
    other = Character.new(id: "c2", name: "Quin", account_name: "quin")
    @world.register(other)
    @world.move_actor(other, @a)
    assert_raises(ValidationError) { sys.use_furniture(other, bench, "sit") } # full
    sys.damage(bench, 4)
    assert_equal 6, sys.mech_state(bench)["hp"]
    sys.damage(bench, 10)
    assert sys.broken?(bench)
    assert_raises(ValidationError) { sys.repair(pc, bench) } # no plank
    item("plank", into: pc)
    sys.repair(pc, bench)
    refute sys.broken?(bench)
    assert_empty pc.items
    # A structure that leaves debris is rebuilt from it.
    wall = item("wall", { "mechanism" => Interact::Specs.mechanism(
      "states" => %w[standing], "durability" => 5, "debris" => "t:rubble", "repair" => { "items" => { "t:plank" => 1 } }
    ) })
    r = sys.damage(wall, 99)
    debris = @world.find(r["debris"])
    assert_equal "t:wall", debris["rebuild"]["into"]
    assert_nil wall.world
    item("plank", into: pc)
    rebuilt = sys.repair(pc, debris)
    assert_equal "t:wall", rebuilt.proto_id
    assert_nil debris.world
  end

  # -- resources ------------------------------------------------------------------------------

  def test_resources_deplete_regenerate_and_respect_requirements_and_seasons
    boot
    @world.create_prototype(@area, "berry", "item", "name" => "a berry")
    @world.create_prototype(@area, "basket", "item", "name" => "a basket")
    bush = item("bush", { "resource" => Interact::Specs.resource(
      "yields" => "t:berry", "amount" => 2, "quantity" => 3, "max" => 3, "requires" => ["item:t:basket"],
      "regen" => { "amount" => 1, "every" => 100 }, "seasons" => { "winter" => 0 }
    ) })
    pc = Character.new(id: "c1", name: "Pat", account_name: "pat")
    @world.register(pc)
    @world.move_actor(pc, @a)
    sys = @engine.interactions
    assert_raises(ValidationError) { sys.harvest(pc, bush) } # needs a basket
    item("basket", into: pc)
    season = @engine.environment.season(@a)
    if season == "winter"
      assert_raises(ValidationError) { sys.harvest(pc, bush) }
      return
    end
    assert_equal 2, sys.harvest(pc, bush).size
    assert_equal 1, sys.harvest(pc, bush).size # only one left
    assert_raises(ValidationError) { sys.harvest(pc, bush) }
    assert_equal 1, sys.regenerating
    # A restart long after: regeneration catches up from the saved time.
    bush["res"] = { "q" => 0, "t" => Time.now.to_f - 250 }
    sys.detach(bush)
    sys.attach(bush)
    assert_equal 2, sys.quantity(bush)
    assert_equal 1, sys.regenerating
    # NPCs find nodes through the same index.
    assert_equal bush, sys.find_available("t:berry", near: @c)
  end

  # -- environmental simulation ----------------------------------------------------------------

  def test_conditions_spread_decay_interact_and_recover
    @root_pack = File.join(@root, "content", "simtest")
    FileUtils.mkdir_p(@root_pack)
    File.write(File.join(@root_pack, "pack.rb"), <<~RUBY)
      condition_type :fire do
        interval 1; decay 10; spread 1.0; spread_loss 30; min_spread 40
        suppressed_by %w[rain]; interaction 25; blocked_by %w[indoors]
        recovery "scorched"; recovery_seconds 60; danger 3
      end
    RUBY
    boot("game" => { "content_packs" => %w[worldkit simtest] })
    dyn = @engine.dynamics
    env = @engine.environment
    env.set_condition("room:t:b", "fire", 80)
    assert_equal 1, dyn.active
    dyn.update("room:t:b", "fire")
    assert_equal 70, dyn.intensity("room:t:b", "fire") # decayed
    assert_equal 40, dyn.intensity("room:t:a", "fire") # spread west: 70 - 30
    assert_equal 40, dyn.intensity("room:t:c", "fire")
    # Rain (a condition here) suppresses it on top of decay.
    env.set_condition("room:t:a", "rain", true)
    dyn.update("room:t:a", "fire")
    assert_equal 5, dyn.intensity("room:t:a", "fire") # 40 - 10 - 25
    dyn.update("room:t:a", "fire")
    assert_equal 0, dyn.intensity("room:t:a", "fire")
    assert env.condition?(@a, "scorched"), "recovery condition left behind"
    # Burnt-out rooms are not set alight again.
    dyn.update("room:t:b", "fire")
    assert_equal 0, dyn.intensity("room:t:a", "fire")
    # Builder record types work like DSL ones.
    @world.geography.records["condition_type"] = { "smog" => { "decay" => 50, "interval" => 1 } }
    dyn.load_types
    env.set_condition("room:t:c", "smog", 60)
    dyn.update("room:t:c", "smog")
    assert_equal 10, dyn.intensity("room:t:c", "smog")
  end

  # -- the Ruby DSL ------------------------------------------------------------------------

  def test_dsl_definitions_for_every_new_kind
    pack = File.join(@root, "content", "townkit")
    FileUtils.mkdir_p(pack)
    File.write(File.join(pack, "pack.rb"), <<~RUBY)
      personality :gossip do
        traits sociability: 0.95, curiosity: 0.9
      end
      need :faith do
        decay 2; start 50
      end
      occupation :scribe do
        hours "9-17"; wage 3
        work { |ctx| ctx.npc.set_flag("writing") }
      end
      activity :pray do
        score { |ctx| ctx.need(:faith) < 30 ? 5.0 : 0.0 }
        perform { |ctx| ctx.satisfy(:faith, 60); 20 }
      end
      mechanism :bell do
        states %w[still ringing]
        actions ring: { to: "ringing", message: "$n rings $o." }
        on_change { |item, from, to, api| item["rang"] = to }
      end
      resource :well do
        yields "t:water"; quantity 5; max 5
      end
      dialogue :scribe_talk do
        start :hello
        nodes hello: { text: "Ink?", choices: [{ text: "Friendly?", to: :warm, if: [->(t) { t.player.flag?("kind") }] },
                                               { text: "Bye", to: :end }] },
              warm: { text: "Always.", do: [->(t) { t.player.set_flag("befriended"); "The scribe smiles." }], end: true }
      end
    RUBY
    boot("game" => { "content_packs" => %w[worldkit townkit] })
    set_hour(10)
    npc = npc_with({ "personality" => "gossip", "occupation" => "scribe", "work" => "t:b",
                     "activities" => %w[pray work] })
    mind = @brain.mind(npc)
    assert_equal 0.95, mind.trait(:sociability)
    assert_equal 50, mind.need(:faith)
    mind.needs["faith"] = 10
    @brain.think(npc)
    assert_equal "pray", mind.act["id"]
    assert_operator mind.need(:faith), :>, 60
    mind.act["until"] = Time.now.to_f
    @brain.think(npc)
    assert_equal "work", mind.act["id"]
    @brain.handle(npc, Time.now.to_f)
    assert npc.flag?("writing"), "occupation work hook ran"
    @world.create_prototype(@area, "water", "item", "name" => "water")
    bell = item("bell", { "mechanism" => "bell" })
    well = item("well", { "resource" => "well" })
    pc = Character.new(id: "c1", name: "Pat", account_name: "pat")
    @world.register(pc)
    @world.move_actor(pc, @a)
    @engine.interactions.operate(pc, bell, "ring")
    assert_equal "ringing", bell["rang"]
    @engine.interactions.harvest(pc, well)
    assert_equal 4, @engine.interactions.quantity(well)
    sproto = @world.create_prototype(@area, "scribe", "npc", "name" => "the scribe")
    sproto["dialogue"] = "scribe_talk"
    scribe = @world.spawn("t:scribe", into: @a)
    _, conv = @engine.gameplay.dialogue.start(pc, scribe)
    assert_equal ["Bye"], conv.choices.map { |c| c["text"] }
    pc.set_flag("kind")
    _, conv = @engine.gameplay.dialogue.start(pc, scribe)
    out, = @engine.gameplay.dialogue.choose(pc, conv, 1)
    assert_match(/The scribe smiles/, out.join)
    assert pc.flag?("befriended")
  end

  # -- low-detail travel (0.10.0) -----------------------------------------------------------

  def watch(*areas)
    w = areas.to_h { |k| [k, true] }
    @brain.singleton_class.send(:remove_method, :watched_areas) if @brain.singleton_methods.include?(:watched_areas)
    @brain.define_singleton_method(:watched_areas) { w }
    @brain.instance_variable_set(:@watched_version, @brain.instance_variable_get(:@watched_version) + 1)
  end

  def test_low_detail_trip_takes_as_long_as_the_walk
    boot
    set_hour(23)
    @b.get_exit("east").duration = 30 # a long passage
    npc = npc_with({ "home" => "t:c" })
    mind = @brain.mind(npc)
    mind.needs["energy"] = 5
    @brain.think(npc)
    assert_equal "jump", mind.act["phase"]
    pace = @engine.routines.pace(npc)
    assert_in_delta 2 * pace + 30, mind.act["eta"] - mind.act["since"], 0.2
    assert_equal 1, @brain.jumping
  end

  def test_low_detail_trip_respects_walls_and_doors
    boot
    set_hour(23)
    # Neighbouring coordinates without an exit between them are not a way through.
    @a.coords = [0, 0, 0]
    @c.coords = [1, 0, 0]
    @b.coords = [0, 1, 0]
    ex = @b.get_exit("east")
    ex.flags << "door"
    ex.flags << "closed"
    npc = npc_with({ "home" => "t:c", "activities" => %w[sleep wander] })
    mind = @brain.mind(npc)
    mind.needs["energy"] = 5
    @brain.think(npc)
    refute_equal "sleep", mind.act&.dig("id"), "home is behind a shut door"
    assert_equal @a, npc.room
    # Opened, the trip works; shut again before arrival, the NPC does not pass.
    ex.flags.delete("closed")
    mind.state["avoid"]&.clear
    mind.clear_act!
    @brain.think(npc)
    assert_equal "jump", mind.act["phase"]
    ex.flags << "closed"
    @brain.handle(npc, Time.now.to_f)
    assert_equal @a, npc.room
    assert_empty mind.act.to_h, "the trip failed: the NPC decides again"
  end

  def test_watched_trip_is_walked_and_a_trip_materializes_when_watched
    boot
    set_hour(23)
    # A player is in the area: the NPC walks for real.
    watch("t")
    npc = npc_with({ "home" => "t:c" })
    mind = @brain.mind(npc)
    mind.needs["energy"] = 5
    @brain.think(npc)
    assert_equal "travel", mind.act["phase"]
    assert @engine.routines.walking?(npc)
    # Nobody watching: a jump. A player arriving mid-way finds the NPC
    # where the walk would have taken it, still walking.
    watch
    other = npc_with({ "home" => "t:c" })
    m2 = @brain.mind(other)
    m2.needs["energy"] = 5
    @brain.think(other)
    assert_equal "jump", m2.act["phase"]
    pace = @engine.routines.pace(other)
    m2.act["since"] = Time.now.to_f - (pace * 1.5)
    watch("t")
    @brain.tick
    assert_equal @b, other.room, "one step along after 1.5 steps' time"
    assert_equal "travel", m2.act["phase"]
    assert @engine.routines.walking?(other)
    assert_equal 0, @brain.jumping
  end

  def test_routes_keep_out_of_terrain_the_npc_cannot_enter
    boot
    set_hour(23)
    @b.set_attr("terrain", "water") # the short way is a swim
    @b.definition_changed!
    @world.geo_changed!
    npc = npc_with({ "home" => "t:c" })
    assert_equal ["water"], @world.impassable_terrains(npc)
    assert_nil @world.path(@a, @c, avoid: @world.impassable_terrains(npc))
    assert_equal %w[east east], @world.path(@a, @c), "unrestricted routing still finds the swim"
    mind = @brain.mind(npc)
    mind.needs["energy"] = 5
    @brain.think(npc)
    refute_equal "jump", mind.act&.dig("phase"), "no low-detail trip across water"
    # A longer way round on land is taken, by trips and walks alike.
    d = @world.create_room(@area, "d", "Room D")
    @world.link(@a, "north", d)
    @world.link(d, "southeast", @c)
    @world.geo_changed!
    assert_equal %w[north southeast], @world.path(@a, @c, avoid: @world.impassable_terrains(npc))
    mind.state["avoid"]&.clear
    mind.clear_act!
    @brain.think(npc)
    assert_equal "jump", mind.act["phase"]
    @brain.handle(npc, Time.now.to_f)
    assert_equal @c, npc.room
  end
end
