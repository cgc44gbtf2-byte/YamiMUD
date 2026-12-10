# frozen_string_literal: true

require "test_helper"
require_relative "../combat_support"

# 0.20.0 economy, stage 2: merchants, regions, taxes, dynamic prices and
# secure trading.
class TestEconomyCommerce < Minitest::Test
  include CombatSupport

  EPACKS = (PACKS + %w[economy ectest]).freeze

  # A test pack: two regions (West and East) with every kind of tax, a
  # restricted good, regional prices, a dynamic shop with demand, an
  # unlimited shop, and items that are bound, not tradable or unique.
  def ectest_pack
    pack("ectest", <<~RUBY)
      tax_policy :vat, name: "VAT", kind: :sales, rate: "20", inclusive: true, treasury: "state"
      tax_policy :burn, name: "Burn tax", kind: :sales, rate: "10", destroy: true, exempt: ["flag:guild"]
      tax_policy :stamp, name: "Stamp duty", kind: :transaction, rate: "1", flat: 1, treasury: "state"
      tax_policy :income, name: "Income tax", kind: :employment, rate: "25", treasury: "state"
      tax_policy :savings, name: "Savings tax", kind: :banking, rate: "50", treasury: "state"
      tax_policy :levy, name: "Export levy", kind: :export, rate: "5", treasury: "west"
      tax_policy :duty, name: "Import duty", kind: :import, rate: "10", treasury: "east"
      economic_region :west, name: "West", rooms: %w[ectest:w], currency: :crowns,
                             taxes: %w[vat burn stamp income savings levy], restricted: %w[ectest:contraband],
                             prices: { "category:material" => "3/2" }
      economic_region :east, name: "East", rooms: %w[ectest:e], currency: :crowns, taxes: %w[duty],
                             pricing: { mode: "dynamic", interval: 60, max_move: "1/10", reversion: "1/5" },
                             demand: { "ectest:apple" => 60 }
      bank :westbank, name: "West Bank", rooms: %w[ectest:w], currencies: %w[crowns], interest: "10"
      economy_policy trade: { fee: { percent: "10", treasury: "state" }, timeout: 120 }
    RUBY
    FileUtils.mkdir_p(File.join(@root, "content", "ectest", "world"))
    room = ->(k) { { "kind" => "room", "id" => "ectest:#{k}", "name" => "Room #{k}", "description" => "", "keywords" => [], "flags" => [], "props" => {}, "exits" => [] } }
    item = lambda do |k, v, gear|
      { "id" => "ectest:#{k}", "kind" => "item", "data" => { "name" => "a #{k}", "keywords" => [k], "description" => "A #{k}.", "value" => v, "gear" => gear } }
    end
    area = { "format" => 2, "key" => "ectest", "name" => "Economy tests", "builders" => [], "reset_interval" => 600, "flags" => [], "props" => {},
             "rooms" => %w[w e u].map { |k| room.(k) },
             "prototypes" => [item.("gem", 100, { "category" => "material", "weight" => 0.1 }),
                              item.("apple", 10, { "category" => "consumable", "stackable" => true, "weight" => 0.1 }),
                              item.("contraband", 50, { "category" => "material" }),
                              item.("ring", 80, { "category" => "material", "bind" => { "mode" => "character", "on" => "acquire" } }),
                              item.("relic", 80, { "category" => "material", "no_trade" => true }),
                              item.("crown", 80, { "category" => "material", "unique" => "owner" })],
             "resets" => [],
             "records" => { "shop" => {
               "wshop" => { "name" => "West shop", "room" => "ectest:w", "sells" => %w[ectest:gem ectest:apple ectest:contraband],
                            "buys" => ["all"], "wallet" => 100_000, "currency" => "crowns",
                            "discounts" => [{ "name" => "guild", "requires" => ["flag:guild"], "percent" => "25" }] },
               "eshop" => { "name" => "East shop", "room" => "ectest:e", "sells" => %w[ectest:apple], "buys" => %w[ectest:gem ectest:apple],
                            "wallet" => 500, "currency" => "crowns", "stock" => { "ectest:apple" => 10 }, "max_stock" => 40, "target" => 10 },
               "ushop" => { "name" => "Free shop", "room" => "ectest:u", "sells" => %w[ectest:apple ectest:gem], "buys" => %w[ectest:apple ectest:gem],
                            "markdown" => 1, "currency" => "crowns" }
             } } }
    File.write(File.join(@root, "content", "ectest", "world", "ectest.json"), JSON.generate(area))
  end

  def eboot(packs = EPACKS, extra = {})
    ectest_pack
    boot(packs, Config.deep_merge({ "game" => { "start_room" => "market:square", "strict_content" => true } }, extra))
    @eco = @engine.economy
    @now ||= 1_800_000_000.0
    @eco.clock = -> { @now }
    @sched = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    @engine.scheduler.instance_variable_set(:@clock, -> { @sched })
    @l = @eco.ledger
    @gp = @engine.gameplay
    @c = @gp.commerce
    assert_empty @eco.defs.problems
    @engine
  end

  def advance(seconds)
    @now += seconds
    @sched += seconds
    @engine.scheduler.run_due
  end

  def who(name, room) = char(name, room_id: room)
  def shop(key) = @gp.index.get("shop", key.include?(":") ? key : (%w[wshop eshop ushop].include?(key) ? "ectest:#{key}" : "market:#{key}"))
  def offer(shop, actor, proto) = @c.offers(shop, actor).find { |o| o.proto.id == proto && !o.item }
  def crowns(a) = a.balance("crowns")

  def clean!
    @eco.flush_coins
    assert_empty @l.audit, "ledger audit"
    assert_empty @eco.coin_audit, "coin audit"
  end

  # -- prices and taxes --------------------------------------------------------------------------

  def test_the_example_grocer_prices_taxes_and_treasury
    eboot
    a = who("Aria", "market:stall")
    @eco.issue(to: a, cur: "crowns", amount: 1_000, source: "test")
    s = shop("stall")
    items, total = @c.buy(a, s, offer(s, a, "market:loaf"), 2)
    assert_equal 52, total, "2 x 25, plus 5% market tax (2.5, rounded down)"
    assert_equal 2, @l.balance("t:crown", "crowns")
    assert_equal 948, crowns(a)
    assert_equal "kingdom", items.first.gear["org"], "where it was bought"
    q = @c.sell_quote(s, items.first, a)
    assert_equal [12, 24], [q.unit, q.total], "half its value each, for the stack of 2"
    clean!
  end

  def test_inclusive_destroyed_and_exempt_sales_taxes_and_discounts
    eboot
    a = who("Aria", "ectest:w")
    m = who("Mia", "ectest:w")
    m.set_flag("guild")
    [a, m].each { |x| @eco.issue(to: x, cur: "crowns", amount: 1_000, source: "test") }
    s = shop("wshop")
    # 100 x 3/2 (materials cost more in the West) = 150, VAT 20% included (25), burn 10% on top (15, destroyed)
    _, total = @c.buy(a, s, offer(s, a, "ectest:gem"), 1)
    assert_equal 165, total
    assert_equal 25, @l.balance("t:state", "crowns")
    assert_equal 125, @l.balance("m:ectest:wshop", "crowns") - 100_000, "the merchant keeps the price less the VAT in it"
    assert_equal 15, @l.supply("crowns")["destroyed"]
    # a guild member: 25% off (113), VAT included (18), exempt from the burn tax
    _, total = @c.buy(m, s, offer(s, m, "ectest:gem"), 1)
    assert_equal 113, total
    assert_equal 25 + 18, @l.balance("t:state", "crowns")
    clean!
  end

  def test_transfer_wage_interest_and_exchange_taxes
    eboot
    a = who("Aria", "ectest:w")
    b = who("Bram", "ectest:w")
    @eco.issue(to: a, cur: "crowns", amount: 10_000, source: "test")
    @eco.pay(from: a, to: b, cur: "crowns", amount: 1_000)
    assert_equal 1_000, crowns(b)
    assert_equal 10_000 - 1_000 - 11, crowns(a), "stamp duty: 1% + 1, on top"
    assert_equal 11, @l.balance("t:state", "crowns")
    npc = @world.spawn("sanctum:keeper", into: @world.room("ectest:w"))
    got = @eco.issue(to: npc, cur: "crowns", amount: 400, source: "wage", type: "wage")
    assert_equal 300, got
    assert_equal 11 + 100, @l.balance("t:state", "crowns"), "income tax withheld"
    acct = @eco.open_account(a, @eco.pick_bank(a))
    @eco.deposit(a, acct, "crowns", 5_000)
    @now += 365 * 86_400
    @eco.accrue(acct)
    assert_equal 5_250, @l.balance(acct["id"], "crowns"), "10% interest, half of it taxed"
    assert_equal 11 + 100 + 250, @l.balance("t:state", "crowns")
    clean!
  end

  def test_import_and_export_duties_follow_where_goods_came_from
    eboot
    a = who("Aria", "ectest:w")
    @eco.issue(to: a, cur: "crowns", amount: 1_000, source: "test")
    ws = shop("wshop")
    gem = @c.buy(a, ws, offer(ws, a, "ectest:gem"), 1)[0].first
    assert_equal "west", gem.gear["org"]
    @world.move_actor(a, @world.room("ectest:e"))
    es = shop("eshop")
    q = @c.sell_quote(es, gem, a)
    assert_equal({ "duty" => 5, "levy" => 2 }, q.taxes.to_h { |t| [t.id, t.amount] }, "10% import into the East, 5% export from the West")
    before = crowns(a)
    got = @c.sell(a, es, gem)
    assert_equal q.total, got
    assert_equal before + got, crowns(a)
    assert_equal [5, 2], [@l.balance("t:east", "crowns"), @l.balance("t:west", "crowns")]
    clean!
  end

  def test_restricted_goods_and_merchant_capital
    eboot
    a = who("Aria", "ectest:w")
    @eco.issue(to: a, cur: "crowns", amount: 10_000, source: "test")
    ws = shop("wshop")
    err = assert_raises(ValidationError) { @c.buy(a, ws, offer(ws, a, "ectest:contraband"), 1) }
    assert_match(/can't be traded in West/, err.message)
    gems = Array.new(6) { @world.spawn("ectest:gem", into: a) }
    @world.move_actor(a, @world.room("ectest:e"))
    es = shop("eshop") # 500 in its till: buys gems at 50 until it can't
    sold = gems.count do |g|
      @c.sell(a, es, g)
      true
    rescue ValidationError => e
      assert_match(/can't afford/, e.message)
      false
    end
    assert_operator sold, :<, 6
    assert_operator @l.available("m:ectest:eshop", "crowns"), :>=, 0
    clean!
  end

  def test_no_buy_sell_loop_makes_money_anywhere
    eboot
    a = who("Aria", "ectest:u")
    @eco.issue(to: a, cur: "crowns", amount: 100_000, source: "test")
    a.set_flag("guild")
    [%w[ectest:u ushop], %w[ectest:w wshop], %w[ectest:e eshop], %w[market:stall stall]].each do |room, key|
      @world.move_actor(a, @world.room(room))
      s = shop(key)
      @eco.haggle(s, a) if s["haggle"]
      @c.offers(s, a).each do |o|
        next if @eco.restricted(@eco.defs.region_of(a.room), o.proto)

        start = crowns(a)
        items, = @c.buy(a, s, o, 1)
        items.each { |i| @c.sell(a, s, i) if @c.sell_quote(s, i, a) }
        assert_operator crowns(a), :<, start, "#{key}: buying #{o.name} and selling it back loses money"
      end
    end
    clean!
  end

  def test_shortages_and_regional_prices
    eboot
    a = who("Aria", "ectest:w")
    ws = shop("wshop")
    assert_equal 10, @c.buy_price(ws, @world.prototype("ectest:apple"), a)
    assert_equal 150, @c.buy_price(ws, @world.prototype("ectest:gem"), a)
    @eco.prices.set_shortage("west", "ectest:apple", "3", seconds: 3600)
    assert_equal 30, @c.buy_price(ws, @world.prototype("ectest:apple"), a)
    @now += 3601
    @eco.prices.tick!
    assert_equal 10, @c.buy_price(ws, @world.prototype("ectest:apple"), a)
    @world.move_actor(a, @world.room("market:harbor"))
    assert_equal 20, @c.buy_price(shop("fish"), @world.prototype("market:fish"), a), "fish is half price at the harbour"
  end

  # -- dynamic prices ---------------------------------------------------------------------------------

  def test_dynamic_prices_move_in_bounded_steps_stay_in_range_and_drift_home
    eboot(EPACKS, {})
    a = who("Aria", "ectest:e")
    es = shop("eshop")
    @eco.defs.policy # (east: dynamic, every 60s, steps of at most 10%, factor 1/2..2)
    idx = -> { @eco.prices.factor(es, "ectest:apple", @eco.defs.region("east")) }
    # Heavy one-sided buying, far beyond any step: rises by at most 10% a step, never past 2.
    seen = [idx.()]
    30.times do
      @eco.prices.note(es, "ectest:apple", @eco.defs.region("east"), bought: 1_000)
      @now += 61
      @eco.prices.tick!
      seen << idx.()
    end
    seen.each_cons(2) { |x, y| assert_operator y, :<=, x * Rational(11, 10) + Rational(1, 10_000) }
    assert_equal 2, seen.last
    # Nothing happens: it drifts back down, never below 1 (no overshoot), never by more than a step.
    back = [idx.()]
    60.times do
      @now += 61
      @eco.prices.instance_variable_get(:@consumed).clear
      @eco.policy("consumers") # (demand keeps buying: hold stock at the target so only reversion acts)
      @gp.economy.state(es)["stock"]["ectest:apple"] = 10
      @eco.prices.tick!
      back << idx.()
    end
    back.each_cons(2) { |x, y| assert_operator y, :<=, x }
    assert_operator back.last, :>=, 1
    assert_operator back.last, :<, Rational(11, 10)
    # Alternating pressure doesn't swing wider and wider.
    swings = []
    20.times do |i|
      @eco.prices.note(es, "ectest:apple", @eco.defs.region("east"), bought: i.even? ? 50 : 0, sold: i.odd? ? 50 : 0)
      @now += 61
      @gp.economy.state(es)["stock"]["ectest:apple"] = 10
      @eco.prices.tick!
      swings << idx.()
    end
    assert_operator swings.max - swings.min, :<=, Rational(1, 4)
    assert(swings.all? { |x| x.positive? })
    _ = a
  end

  def test_scarce_stock_raises_prices_and_customers_buy_without_players
    eboot
    es = shop("eshop")
    east = @eco.defs.region("east")
    stock = -> { @gp.economy.stock(es, "ectest:apple") }
    till = @l.balance("m:ectest:eshop", "crowns")
    @eco.prices.tick! # (starts the clock for demand)
    @now += 600 # 60 an hour: 10 apples in 10 minutes
    @eco.prices.tick!
    assert_equal 0, stock.(), "townsfolk bought the stock"
    assert_operator @l.balance("m:ectest:eshop", "crowns"), :>, till, "and paid for it"
    @eco.prices.note(es, "ectest:apple", east) # (an entry to adjust)
    @now += 61
    @eco.prices.tick!
    assert_operator @eco.prices.factor(es, "ectest:apple", east), :>, 1, "empty shelves: prices rise"
    clean!
  end

  def test_dynamic_prices_survive_a_restart
    eboot
    es = shop("eshop")
    @eco.prices.note(es, "ectest:apple", @eco.defs.region("east"), bought: 100)
    @now += 61
    @eco.prices.tick!
    f = @eco.prices.factor(es, "ectest:apple", @eco.defs.region("east"))
    assert_operator f, :>, 1
    @engine.save_all!
    @engine.shutdown!
    eboot
    assert_equal f, @eco.prices.factor(shop("eshop"), "ectest:apple", @eco.defs.region("east"))
  end

  # -- item instances and buyback ---------------------------------------------------------------------

  def test_a_pawnbroker_keeps_the_very_item_and_its_seller_may_buy_it_back
    eboot
    a = who("Aria", "market:pawnshop")
    b = who("Bram", "market:pawnshop")
    [a, b].each { |x| @eco.issue(to: x, cur: "crowns", amount: 5_000, source: "test") }
    ps = shop("pawnshop")
    sword = @world.spawn("armory:iron_ingot", into: a)
    @g.change_item(sword, history: %w[forged test]) { |g| g["name"] = "Aria's ingot" }
    gear_before = sword.gear.dup
    paid = @c.sell(a, ps, sword)
    assert_equal "stockroom:market_pawnshop", sword.location.id, "in the shop's stockroom"
    assert_equal [], @c.offers(ps, b).map(&:name), "not for sale while its seller may buy it back"
    back = @c.buyback_offers(ps, a)
    assert_equal [sword.id], back.map { |o| o.item.id }
    assert_equal paid, back.first.price
    @now += 1801
    assert_empty @c.buyback_offers(ps, a)
    o = @c.offers(ps, b).find { |x| x.item&.id == sword.id } or flunk "for sale to anyone now"
    assert_operator o.price, :>, paid, "sold on above what it paid"
    @engine.save_all!
    @engine.shutdown!
    eboot
    ps = shop("pawnshop")
    b = who("Bram", "market:pawnshop")
    @eco.issue(to: b, cur: "crowns", amount: 5_000, source: "test")
    o = @c.offers(ps, b).find { |x| x.item&.id == sword.id } or flunk "still in stock after a restart"
    items, = @c.buy(b, ps, o, 1)
    assert_equal sword.id, items.first.id, "the very same item"
    assert_equal gear_before.except("org"), items.first.gear.except("org")
    # (test characters aren't saved as players, so the coins Aria had are
    # gone with her; the integration tests audit coins across restarts)
    assert_empty @l.audit
  end

  def test_buyback_for_shops_that_dont_keep_instances
    eboot
    a = who("Aria", "ectest:u")
    @eco.issue(to: a, cur: "crowns", amount: 1_000, source: "test")
    us = shop("ushop")
    gem = @c.buy(a, us, offer(us, a, "ectest:gem"), 1)[0].first
    @c.sell(a, us, gem)
    refute gem.world, "an ordinary shop consumes what it buys"
  end

  # -- haggling ------------------------------------------------------------------------------------------

  def test_haggling_uses_the_games_formula_once_per_visit
    eboot
    a = who("Aria", "market:stall")
    s = shop("stall")
    loaf = @world.prototype("market:loaf")
    assert_equal 25, @c.buy_price(s, loaf, a)
    assert_equal 5, @eco.haggle(s, a), "the example formula: half the shop's 10%"
    assert_equal 24, @c.buy_price(s, loaf, a)
    assert_raises(ValidationError) { @eco.haggle(s, a) }
    @now += 601
    assert_equal 25, @c.buy_price(s, loaf, a), "it lasts a while"
    assert_raises(ValidationError) { @eco.haggle(shop("pawnshop"), a) }
  end

  # -- trading ---------------------------------------------------------------------------------------------

  def open_trade(a, b)
    tr = @eco.trades
    assert_equal :invited, tr.invite(a, b)
    tr.invite(b, a)
  end

  def test_a_trade_swaps_items_coins_and_credits_at_once_less_the_fee
    eboot
    a = who("Aria", "market:square")
    b = who("Bram", "market:square")
    @eco.issue(to: a, cur: "crowns", amount: 1_000, source: "test")
    @eco.issue(to: b, cur: "credits", amount: 5_000, source: "test")
    gem = @world.spawn("ectest:gem", into: a)
    apples = @world.spawn("ectest:apple", into: b)
    @g.change_item(apples) { |g| g["n"] = 5 }
    tr = @eco.trades
    t = open_trade(a, b)
    tr.offer_item(a, gem)
    tr.offer_money(a, "crowns", 300)
    part = tr.offer_item(b, apples, 3)
    tr.offer_money(b, "credits", 2_000)
    assert_equal 700, crowns(a), "the coins wait in escrow"
    assert_equal 3_000, @l.available("w:#{b.id}", "credits"), "the credits are held"
    assert_equal :waiting, tr.accept(a)
    assert_equal :done, tr.accept(b)
    refute tr.live?(t.id)
    assert_equal b, gem.location
    assert_equal a, part.location
    assert_equal 3, Gear::ItemData.qty(part)
    assert_equal 2, Gear::ItemData.qty(apples)
    assert_equal 270, crowns(b), "300 less the 10% fee"
    assert_equal 1_800, a.balance("credits")
    assert_equal 30, @l.balance("t:state", "crowns")
    assert_equal 200, @l.balance("t:state", "credits")
    refute Gear::ItemData.reserved(gem)
    assert_empty @eco.orphaned_holds
    clean!
  end

  def test_changing_an_offer_withdraws_both_acceptances
    eboot
    a = who("Aria", "market:square")
    b = who("Bram", "market:square")
    @eco.issue(to: a, cur: "credits", amount: 1_000, source: "test")
    gem = @world.spawn("ectest:gem", into: b)
    tr = @eco.trades
    open_trade(a, b)
    tr.offer_money(a, "credits", 500)
    tr.offer_item(b, gem)
    tr.accept(a)
    tr.remove(a, "1") # takes the money back
    tr.offer_money(a, "credits", 100)
    assert_equal :waiting, tr.accept(b), "Aria's earlier acceptance no longer counts"
    assert_equal b, gem.location
    assert_equal :done, tr.accept(a)
    assert_equal a, gem.location
    assert_equal 900, a.balance("credits")
    clean!
  end

  def test_offered_things_are_reserved_until_the_trade_ends
    eboot
    a = who("Aria", "market:square")
    b = who("Bram", "market:square")
    @eco.issue(to: a, cur: "credits", amount: 1_000, source: "test")
    gem = @world.spawn("ectest:gem", into: a)
    tr = @eco.trades
    t = open_trade(a, b)
    tr.offer_item(a, gem)
    tr.offer_money(a, "credits", 800)
    assert_raises(ValidationError) { @world.transfer(gem, a.room, actor: a, reason: :drop) }
    assert_raises(ValidationError) { @eco.pay(from: a, to: b, cur: "credits", amount: 300) }
    assert_raises(ValidationError) { tr.offer_item(a, gem) }
    assert_nil @c.sell_quote(shop("ushop"), gem, a), "a shop won't take it either"
    tr.cancel(t, "test")
    @world.transfer(gem, a.room, actor: a, reason: :drop)
    @eco.pay(from: a, to: b, cur: "credits", amount: 300)
    clean!
  end

  def test_trades_respect_binding_no_trade_and_unique_items
    eboot
    a = who("Aria", "market:square")
    b = who("Bram", "market:square")
    @eco.issue(to: b, cur: "credits", amount: 1_000, source: "test")
    ring = @world.spawn("ectest:ring", into: a.room)
    @world.transfer(ring, a, actor: a, reason: :get) # bound to Aria on picking it up
    assert Gear::ItemData.bound(ring)
    relic = @world.spawn("ectest:relic", into: a)
    crown = @world.spawn("ectest:crown", into: a)
    @world.spawn("ectest:crown", into: b) # Bram already has one
    tr = @eco.trades
    open_trade(a, b)
    assert_raises(ValidationError) { tr.offer_item(a, ring) }
    assert_raises(ValidationError) { tr.offer_item(a, relic) }
    tr.offer_item(a, crown)
    tr.offer_money(b, "credits", 400)
    tr.accept(a)
    refute tr.accept(b) == :done && crown.location.equal?(b)
    assert_equal a, crown.location, "refused: everything stays where it was"
    assert_equal 1_000, @l.balance("w:#{b.id}", "credits"), "no money moved"
    assert_equal 600, b.balance("credits"), "(the 400 offered are still held: the trade stays open)"
    assert tr.of(a), "the trade stays open"
    assert_equal tr.of(a).rsv, Gear::ItemData.reserved(crown)
    clean!
  end

  def test_a_vehicle_changes_owner_through_a_trade_only_if_its_owner_offers_it
    eboot(%w[example worldkit rpg resources equipment combat vehicles economy ectest])
    a = who("Aria", "market:square")
    b = who("Bram", "market:square")
    @eco.issue(to: b, cur: "credits", amount: 10_000, source: "test")
    vs = @engine.vehicles
    jeep = @world.spawn("motorpool:jeep", into: a.room)
    vs.set_owner(jeep, a)
    tr = @eco.trades
    open_trade(a, b)
    assert_raises(ValidationError) { tr.offer_vehicle(b, jeep) } # not his to give
    tr.offer_vehicle(a, jeep)
    tr.offer_money(b, "credits", 5_000)
    tr.accept(a)
    assert_equal :done, tr.accept(b)
    assert vs.owner?(b, jeep)
    refute vs.owner?(a, jeep)
    assert_equal 4_500, a.balance("credits"), "less the 10% fee"
    clean!
  end

  def test_walking_away_dying_disconnecting_or_waiting_too_long_cancels
    eboot
    tr = @eco.trades
    %i[walk defeat linkdead logout expire].each do |how|
      a = who("Aria#{how}", "market:square")
      b = who("Bram#{how}", "market:square")
      @eco.issue(to: a, cur: "crowns", amount: 250, source: "test")
      gem = @world.spawn("ectest:gem", into: a)
      open_trade(a, b)
      tr.offer_item(a, gem)
      tr.offer_money(a, "crowns", 120)
      case how
      when :walk then @world.move_actor(a, @world.room("market:bank"))
      when :defeat then @engine.events.publish(:combat_character_defeated, entity: a)
      when :linkdead then @engine.events.publish(:character_linkdead, character: a)
      when :logout then @engine.events.publish(:character_logout, character: a)
      when :expire then advance(121)
      end
      refute tr.of(a), "#{how} cancels the trade"
      refute tr.of(b)
      refute Gear::ItemData.reserved(gem), "#{how}: the item is free again"
      assert_equal 250, crowns(a), "#{how}: the coins came back"
    end
    clean!
  end

  def test_a_trade_interrupted_by_a_crash_gives_everything_back
    eboot
    a = who("Aria", "market:square")
    b = who("Bram", "market:square")
    @eco.issue(to: a, cur: "crowns", amount: 500, source: "test")
    @eco.issue(to: a, cur: "credits", amount: 900, source: "test")
    gem = @world.spawn("ectest:gem", into: a)
    tr = @eco.trades
    open_trade(a, b)
    tr.offer_item(a, gem)
    tr.offer_money(a, "crowns", 340)
    tr.offer_money(a, "credits", 600)
    @engine.persistence_snapshot! if @engine.respond_to?(:persistence_snapshot!)
    @engine.save_all!
    doc = @engine.players.instance_variable_get(:@store) && nil
    @engine.shutdown!
    eboot
    back = @engine.players.load("Aria") || flunk("no saved Aria")
    @world.place_character(back, @world.room("market:square"))
    @engine.events.publish(:character_login, character: back)
    g = back.items.find { |i| i.proto_id == "ectest:gem" }
    refute Gear::ItemData.reserved(g), "reservation released"
    assert_equal 500, back.balance("crowns"), "escrowed coins returned as coins"
    assert_equal 900, @l.available("w:#{back.id}", "credits"), "hold released"
    assert_empty @eco.orphaned_holds
    _ = doc
    clean!
  end

  # -- randomized ------------------------------------------------------------------------------------------

  def test_commerce_fuzz_keeps_every_invariant
    eboot
    rng = Random.new(Integer(ENV.fetch("FUZZ_SEED", "20261210")))
    rooms = %w[market:stall market:pawnshop market:harbor ectest:w ectest:e ectest:u]
    people = %w[Ana Ben Cy Dee].map { |n| who(n, rooms.first) }
    people.each do |p|
      @eco.issue(to: p, cur: "crowns", amount: 20_000, source: "seed")
      @eco.issue(to: p, cur: "credits", amount: 20_000, source: "seed")
    end
    tr = @eco.trades
    ok = 0
    800.times do |step|
      x = people.sample(random: rng)
      y = (people - [x]).sample(random: rng)
      begin
        case rng.rand(12)
        when 0, 1 # buy something somewhere
          s, = @c.shop_in(x.room)
          next unless s

          o = @c.offers(s, x).sample(random: rng) or next
          @c.buy(x, s, o, o.item ? 1 : rng.rand(1..4))
        when 2, 3 # sell something
          s, = @c.shop_in(x.room)
          it = x.items.reject { |i| Gear::ItemData.reserved(i) || @eco.coin_currency(i) }.sample(random: rng)
          @c.sell(x, s, it) if s && it
        when 4 then @world.move_actor(x, @world.room(rooms.sample(random: rng))) if !tr.of(x) || rng.rand < 0.2
        when 5 # buy back
          s, = @c.shop_in(x.room)
          o = s && @c.buyback_offers(s, x).first
          @c.buy(x, s, o, o.stock.to_i) if o
        when 6 then @eco.pay(from: x, to: y, cur: %w[crowns credits].sample(random: rng), amount: rng.rand(1..300))
        when 7 # open or join a trade
          @world.move_actor(y, x.room) unless y.room.equal?(x.room)
          tr.invite(x, y)
          tr.invite(y, x)
        when 8 # offer something
          t = tr.of(x) or next
          if rng.rand < 0.5 && (it = x.items.reject { |i| Gear::ItemData.reserved(i) || Gear::ItemData.worn?(i) }.sample(random: rng))
            tr.offer_item(x, it, [Gear::ItemData.qty(it), rng.rand(1..3)].min)
          else
            tr.offer_money(x, %w[crowns credits].sample(random: rng), rng.rand(1..500))
          end
          _ = t
        when 9 # accept; often the other side agrees straight away
          t = tr.of(x) or next
          tr.accept(x)
          tr.accept(t.other(x)) if tr.live?(t.id) && rng.rand < 0.7
        when 10 then (t = tr.of(x)) && (rng.rand < 0.3 ? tr.cancel(t, "fuzz", by: x) : tr.remove(x, "1"))
        when 11
          @now += rng.rand(1..900)
          @sched += rng.rand(1..300)
          @engine.scheduler.run_due
          @eco.prices.tick!
        end
        ok += 1
      rescue ValidationError
        nil
      end
      next unless (step % 20).zero?

      @eco.flush_coins
      assert_empty @l.audit, "ledger, step #{step}"
      assert_empty @eco.coin_audit, "coins, step #{step}"
      # every hold and reservation belongs to a live trade
      people.each do |p|
        @l.holds("w:#{p.id}").each_value { |h| assert tr.live?(h["ref"]), "hold of a dead trade, step #{step}" if h["purpose"] == "trade" }
        p.items.each do |i|
          r = Gear::ItemData.reserved(i)
          assert(tr.by_rsv(r)&.sides&.key?(p), "reservation #{r} without its trade, step #{step}") if r.to_s.start_with?("tr-")
        end
      end
    end
    tr.instance_variable_get(:@trades).values.each { |t| tr.cancel(t, "end") }
    clean!
    assert_empty @eco.orphaned_holds
    assert_operator ok, :>, 300
    assert_operator tr.stats[:completed], :>, 0 unless ENV["FUZZ_SEED"] # (the default run completes trades; other seeds check invariants)
  end
end
