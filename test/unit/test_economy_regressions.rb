# frozen_string_literal: true

require "test_helper"
require_relative "test_economy_logistics"

# Bugs found by the 0.20.0 audit (leak scenario, command fuzzing, review),
# one test each.
class TestEconomyRegressions < TestEconomyLogistics
  TestEconomyLogistics.public_instance_methods(false).grep(/\Atest_/).each { |m| undef_method(m) }

  # Runs a command line as `actor`; what it printed, or "ERR <refusal>".
  def say_cmd(actor, line, role = "player")
    out = []
    sess = Struct.new(:lines) do
      def send_line(l) = lines << YamiMUD::ANSI.strip(l.to_s)
      def account = nil
      def character = nil
      def gmcp(*) = nil
    end.new(out)
    verb, args = line.split(" ", 2)
    command = @engine.commands.lookup(verb, role)
    ctx = Commands::Context.new(engine: @engine, session: sess, actor: actor, command: command, verb: verb, args: args.to_s)
    begin
      command.handler.call(ctx)
    rescue CommandError, ValidationError => e
      out << "ERR #{e.message}"
    end
    out.join("\n")
  end

  def full_boot = eboot(%w[example worldkit rpg resources equipment combat vehicles economy ectest])

  # 'warehouse take 0' (or a word) took the last item: list[-1].
  def test_numbers_that_arent_a_listed_number_pick_nothing
    full_boot
    a, = setup_people("Aria", room: "market:warehouse")
    w = lg.warehouse_here!(a)
    swords = Array.new(2) { thing(a) }
    swords.each { |s| lg.store(a, w, s) }
    %w[0 x -1 99999999999999999999].each do |n|
      assert_match(/There is no item/, say_cmd(a, "warehouse take #{n}"), "warehouse take #{n}")
    end
    assert(swords.all? { |s| lg.stored(w, a.id).include?(s) }, "both still stored")
    @world.move_actor(a, @world.room("market:stall"))
    assert_match(/doesn't sell that/, say_cmd(a, "buy 99999999999999999999"), "a huge number is no offer, not an error")
    @world.move_actor(a, @world.room("market:pawnshop"))
    sold = thing(a)
    @c.sell(a, shop("pawnshop"), sold)
    assert_match(/Which/, say_cmd(a, "buyback x"), "not the last thing sold")
    assert_match(/Which/, say_cmd(a, "buyback 0"))
    refute_equal a, sold.location
    assert_nil Commands::Views.nth(%w[a b], 0)
    assert_nil Commands::Views.nth(%w[a b], "-1")
    assert_equal "b", Commands::Views.nth(%w[a b], "2")
    assert_equal [1, "99999999999.sword"], Targeting.parse("99999999999.sword"), "too long to be a count"
  end

  # Shipping bypassed binding: a bound or no-trade item reached another player.
  def test_bound_and_no_trade_goods_cant_be_shipped_to_someone_else
    full_boot
    a, b = setup_people("Aria", "Bram", room: "market:warehouse")
    ring = @world.spawn("ectest:ring", into: a.room)
    @world.transfer(ring, a, actor: a, reason: :get)
    assert Gear::ItemData.bound(ring)
    relic = @world.spawn("ectest:relic", into: a)
    sq = @world.room("market:square")
    assert_raises(ValidationError) { lg.post(a, goods: [[ring, nil]], dest: sq, fee: 10, cur: "crowns") }
    assert_raises(ValidationError) { lg.post(a, goods: [[relic, nil]], dest: sq, fee: 10, cur: "crowns", consignee: b) }
    assert_equal a, ring.location
    assert_equal a, relic.location
    sh = lg.post(a, goods: [[relic, nil]], dest: sq, fee: 10, cur: "crowns") # to herself: fine
    lg.accept(b, sh["id"])
    lg.load(b, sh["id"])
    assert_raises(ValidationError) { @world.transfer(relic, a, actor: b, reason: :give) }
    clean!
  end

  # A load cut short (a full hold) left the rest in escrow with no way to load it.
  def test_a_load_cut_short_can_be_finished
    full_boot
    a, b = setup_people("Aria", "Bram", room: "market:warehouse")
    swords = Array.new(3) { thing(a) }
    sh = lg.post(a, goods: swords.map { |s| [s, nil] }, dest: @world.room("market:square"), fee: 30, cur: "crowns", hours: 2)
    lg.accept(b, sh["id"])
    vs = @engine.vehicles
    jeep = @world.spawn("motorpool:jeep", into: b.room)
    vs.set_owner(jeep, b)
    calls = 0
    orig = vs.method(:cargo_put)
    vs.define_singleton_method(:cargo_put) do |*args|
      (calls += 1) == 2 ? raise(ValidationError, "The hold is full.") : orig.call(*args)
    end
    assert_raises(ValidationError) { lg.load(b, sh["id"], vehicle: jeep) }
    vs.singleton_class.send(:remove_method, :cargo_put)
    assert_equal "transit", sh["state"]
    assert_equal 1, swords.count { |s| @eco.vault.held?(s) }, "one still waits in escrow"
    lg.load(b, sh["id"]) # the rest, by hand
    assert(swords.none? { |s| @eco.vault.held?(s) })
    @world.move_actor(b, @world.room("market:square"))
    jeep.move_to(@world.room("market:square"))
    lg.deliver(b, sh["id"])
    assert_equal "delivered", sh["state"]
    clean!
  end

  # A run that failed after drawing resources or paying costs kept the
  # resources drawn and the money spent.
  def test_a_run_that_cant_start_draws_and_spends_nothing
    full_boot
    only("mill", "wheat_farm")
    g = @eco.gear
    orig = g.method(:craft)
    g.define_singleton_method(:craft) { |*_a, **_k| raise ValidationError, "The millstone is cracked." }
    paid = till("granary")
    advance_time(1_800, step: 300)
    assert_equal paid, till("granary"), "no running costs for runs that never started"
    assert_empty prod.instance_variable_get(:@extracted), "no wheat drawn from the region"
    assert_match(/cracked/, prod.status(fac("mill"))["why"].to_s)
    g.singleton_class.send(:remove_method, :craft)
    _ = orig
    advance_time(1_800, step: 300)
    refute_empty prod.instance_variable_get(:@extracted), "drawn once it runs"
    clean!
  end

  # The issue-limit windows kept every hour (up to 512 keys), copied in every unit.
  def test_issue_windows_keep_only_the_last_two_hours
    eboot
    a, = setup_people("Aria")
    10.times do
      @eco.issue(to: a, cur: "crowns", amount: 1, source: "test")
      @now += 3_600
    end
    @eco.issue(to: a, cur: "crowns", amount: 1, source: "test")
    hours = @l.instance_variable_get(:@windows).keys.map { |k| k.split("|").last.to_i }.uniq
    assert_operator hours.size, :<=, 2, "only this hour and the last: #{hours}"
  end

  # A rolled-back unit forgot its operation ids by scanning every id kept.
  def test_a_rolled_back_payment_can_be_retried_with_the_same_id
    eboot
    a, b = setup_people("Aria", "Bram")
    assert_raises(RuntimeError) do
      @eco.atomic do
        @eco.pay(from: a, to: b, cur: "credits", amount: 5, op: "retry-me")
        raise "boom"
      end
    end
    @eco.pay(from: a, to: b, cur: "credits", amount: 5, op: "retry-me")
    assert_equal 10_005, b.balance("credits")
    @eco.pay(from: a, to: b, cur: "credits", amount: 5, op: "retry-me")
    assert_equal 10_005, b.balance("credits"), "and only once"
    clean!
  end

  # Selling a cancelled or bought listing's seller count went stale with
  # the incremental counter; it must match a recount.
  def test_open_listing_counts_match_a_recount
    eboot
    a, b = setup_people("Aria", "Bram")
    ls = Array.new(4) { mk.sell(a, square, thing(a), price: 50, cur: "crowns") }
    mk.buy(b, ls[0]["id"])
    mk.cancel(a, ls[1]["id"])
    au = mk.auction(a, square, thing(a), start: 10, cur: "crowns", hours: 1)
    @now += 7_200
    mk.settle!
    recount = mk.listings.values.count { |l| l["seller"] == a.id && l["state"] == "open" }
    assert_equal recount, mk.open_listings(a.id)
    assert_equal 2, recount
    _ = au
    clean!
  end
  def units(proto) = (n = 0; @world.each_entity { |e| n += Gear::ItemData.qty(e) if e.is_a?(Item) && e.proto_id == proto }; n)
  def held(actor, proto) = actor.items.select { |i| i.proto_id == proto }.sum { |i| Gear::ItemData.qty(i) }

  # Escrow handing a stack to someone who already held that stack counted
  # it twice (the transfer hook merged it, then escrow merged it again):
  # every way goods come out of escrow, into a stack already there.
  def test_goods_out_of_escrow_into_a_stack_are_counted_once
    full_boot
    a, b = setup_people("Aria", "Bram", room: "market:warehouse")
    apples(a, 3)
    apples(b, 3)
    total = units("ectest:apple")
    check = ->(what) { assert_equal total, units("ectest:apple"), what }
    # warehouse: store part of a stack, take it back
    w = lg.warehouse_here!(a)
    part = lg.store(a, w, a.items.find { |i| i.proto_id == "ectest:apple" }, qty: 2)
    lg.take(a, w, part)
    check.("warehouse take")
    # market: a partial buy, then the rest, into Bram's apples
    @world.move_actor(a, @world.room("market:square"))
    @world.move_actor(b, @world.room("market:square"))
    l = mk.sell(a, square, a.items.find { |i| i.proto_id == "ectest:apple" }, qty: 3, price: 2, cur: "crowns")
    mk.buy(b, l["id"], qty: 1)
    check.("market buy, part of a stack")
    mk.buy(b, l["id"])
    check.("market buy, the rest")
    assert_equal 6, held(b, "ectest:apple")
    # a cancelled listing comes back into the seller's stack
    l2 = mk.sell(b, square, b.items.find { |i| i.proto_id == "ectest:apple" }, qty: 2, price: 2, cur: "crowns")
    mk.cancel(b, l2["id"])
    check.("cancelled listing")
    # a collection, delivered by a buy order filled while Aria is elsewhere
    apples(a, 1)
    total = units("ectest:apple")
    o = mk.want(a, square, @world.prototype("ectest:apple"), qty: 2, price: 2, cur: "crowns")
    mk.fill(b, o["id"], qty: 2)
    collect(a)
    check.("collected into a stack")
    # a trade
    tr = @eco.trades
    tr.invite(a, b)
    tr.invite(b, a)
    tr.offer_item(b, b.items.find { |i| i.proto_id == "ectest:apple" }, 1)
    tr.accept(a)
    tr.accept(b)
    check.("trade")
    # a shipment loaded by a carrier who carries apples, delivered and collected
    sh = lg.post(a, goods: [[a.items.find { |i| i.proto_id == "ectest:apple" }, 1]], dest: @world.room("market:stall"), fee: 5, cur: "crowns")
    lg.accept(b, sh["id"])
    lg.load(b, sh["id"])
    check.("shipment loaded")
    @world.move_actor(b, @world.room("market:stall"))
    lg.deliver(b, sh["id"])
    @world.move_actor(a, @world.room("market:stall"))
    collect(a)
    check.("shipment delivered and collected")
    clean!
  end
  # Crowns are carried only as coins: a dividend (or wage, sale, closing
  # share) paid into the purse of an owner who was away could never be
  # spent. Players in the game are paid in coin; purses become coins on
  # arrival.
  def test_coin_money_paid_while_away_becomes_spendable_coins
    eboot
    a, = setup_people("Aria", room: "market:shopfront")
    dee = Character.new(id: "c-dee", name: "Dee", account_name: "dee") # (away)
    bs = @eco.businesses
    biz = bs.create(a, "Aria's Goods")
    biz["owners"] = { a.id => 50, dee.id => 50 }
    biz["names"][dee.id] = "Dee"
    bs.deposit(biz, a, "crowns", 400)
    before = a.items.select { |i| i.proto_id == "market:gold_crown" || i.proto_id.to_s.include?("penny") || i.proto_id.to_s.include?("bit") }.size
    bs.dividend(biz, a, "crowns", 400)
    assert_equal 200, @l.balance("w:c-dee", "crowns"), "waiting in Dee's purse"
    assert_operator a.items.size, :>=, before, "Aria, in the game, got coins"
    @world.place_character(dee, @world.room("market:square"))
    @eco.arrived(dee)
    assert_equal 0, @l.balance("w:c-dee", "crowns"), "turned into coins"
    assert_equal 200, dee.balance("crowns")
    @eco.pay(from: dee, to: a, cur: "crowns", amount: 150) # spendable
    assert_equal 50, dee.balance("crowns")
    clean!
  end
end
