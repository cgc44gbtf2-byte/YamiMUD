# frozen_string_literal: true

require "test_helper"
require_relative "test_economy_commerce"

# 0.20.0 economy, stage 3: marketplaces and auctions, escrow and
# collections, consignment and special orders, player businesses and
# contracts. Uses the stage 2 test pack and helpers.
class TestEconomyServices < TestEconomyCommerce
  TestEconomyCommerce.public_instance_methods(false).grep(/\Atest_/).each { |m| undef_method(m) }

  def setup_people(*names, room: "market:square", crowns: 10_000, credits: 10_000)
    names.map do |n|
      c = who(n, room)
      @eco.issue(to: c, cur: "crowns", amount: crowns, source: "test") if crowns.positive?
      @eco.issue(to: c, cur: "credits", amount: credits, source: "test") if credits.positive?
      c
    end
  end

  def gem_for(actor) = @world.spawn("ectest:gem", into: actor)
  def mk = @eco.markets
  def square = mk.market("square")

  def apples(actor, n)
    a = @world.spawn("ectest:apple", into: actor)
    @g.change_item(a) { |g| g["n"] = n } if n > 1
    a
  end

  # What 'collect' would hand over where the actor stands (the command's rules).
  def collect(actor)
    @eco.vault.collect!(actor) do |place|
      kind, id = place.split(":", 2)
      case kind
      when "market" then (m = mk.market(id)).nil? || mk.reachable?(m, actor)
      when "dest" then actor.room&.id == id
      when "shop" then @c.shop_in(actor.room)&.first&.key == id
      else true
      end
    end
  end

  # -- marketplaces ---------------------------------------------------------------------------------------

  def test_a_fixed_price_sale_escrows_the_goods_and_pays_the_seller_less_fees
    eboot
    a, b = setup_people("Aria", "Bram")
    gem = gem_for(a)
    l = mk.sell(a, square, gem, price: 500, cur: "crowns")
    assert_equal 5, l["fee"], "1% listing fee"
    assert_equal "escrow:store", gem.location.id
    assert_raises(ValidationError) { @world.transfer(gem, a, actor: a, reason: :get) } # nobody can touch it
    _, total = mk.buy(b, l["id"])
    assert_equal 500, total
    assert_equal b, gem.location
    refute Gear::ItemData.reserved(gem)
    assert_equal 9_995, crowns(a), "the money waits to be collected"
    got = collect(a)
    assert_equal [["market:square", [], { "crowns" => 475 }]], got, "500 less the 5% commission"
    assert_equal 9_995 + 475, crowns(a)
    assert_equal 5 + 25, @l.balance("t:crown", "crowns"), "fee and commission to the crown"
    clean!
  end

  def test_buyers_take_part_of_a_stack_and_private_offers_are_private
    eboot
    a, b, c = setup_people("Aria", "Bram", "Cy")
    l = mk.sell(a, square, apples(a, 10), price: 12, cur: "crowns")
    mk.buy(b, l["id"], qty: 4)
    assert_equal 6, l["qty"]
    assert_equal 4, Gear::ItemData.qty(b.items.find { |i| i.proto_id == "ectest:apple" })
    pv = mk.sell(a, square, gem_for(a), price: 300, to: b, cur: "crowns")
    assert_raises(ValidationError) { mk.buy(c, pv["id"]) }
    refute(mk.search(c).any? { |x| x["id"] == pv["id"] }, "and hidden from others")
    mk.buy(b, pv["id"])
    clean!
  end

  def test_auctions_hold_bids_return_outbid_money_and_settle
    eboot
    a, b, c = setup_people("Aria", "Bram", "Cy")
    gem = gem_for(a)
    au = mk.auction(a, square, gem, start: 100, buyout: 2_000, cur: "crowns")
    assert_raises(ValidationError) { mk.bid(b, au["id"], 99) }
    mk.bid(b, au["id"], 100)
    assert_equal 9_900, crowns(b), "Bram's bid is held"
    assert_raises(ValidationError) { mk.bid(c, au["id"], 104) } # at least 5% more
    mk.bid(c, au["id"], 105)
    assert_equal 10_000, crowns(b), "outbid: his money comes straight back"
    assert_raises(ValidationError) { mk.cancel(a, au["id"]) } # bids: can't be withdrawn
    @now += 90_000
    mk.settle!
    refute mk.listings.key?(au["id"])
    collect(c)
    assert_equal c, gem.location
    assert_equal 10_000 - 105, crowns(c)
    collect(a)
    assert_equal 10_000 - 1 + 100, crowns(a), "105 less 5% commission (5), less the listing fee (1)"
    # no bids: the goods go back
    g2 = gem_for(a)
    mk.auction(a, square, g2, start: 100, cur: "crowns")
    @now += 90_000
    mk.settle!
    collect(a)
    assert_equal a, g2.location
    clean!
  end

  def test_a_buyout_ends_the_auction_at_once
    eboot
    a, b, c = setup_people("Aria", "Bram", "Cy")
    gem = gem_for(a)
    au = mk.auction(a, square, gem, start: 100, buyout: 400, cur: "crowns")
    mk.bid(b, au["id"], 150)
    mk.buy(c, au["id"])
    assert_equal c, gem.location
    assert_equal 10_000, crowns(b), "the bidder is refunded"
    clean!
  end

  def test_buy_orders_hold_money_until_filled_or_expired
    eboot
    a, b = setup_people("Aria", "Bram")
    bo = mk.want(b, square, @world.prototype("ectest:apple"), qty: 5, price: 20, cur: "crowns")
    assert_equal 10_000 - 100 - 1, crowns(b), "100 held, 1 fee"
    mk.fill(a, bo["id"], qty: 3) if apples(a, 3)
    collect(a)
    assert_equal 10_000 + 57, crowns(a), "60 less the 5% commission"
    collect(b)
    assert_equal 3, Gear::ItemData.qty(b.items.find { |i| i.proto_id == "ectest:apple" })
    @now += 90_000
    mk.settle!
    collect(b)
    assert_equal 10_000 - 1 - 60, crowns(b), "the unused 40 come back"
    clean!
  end

  def test_scopes_and_automatic_delivery_to_offline_players
    eboot
    a, b = setup_people("Aria", "Bram")
    assert_equal %w[exchange square], mk.here(a).map(&:id).sort
    @world.move_actor(a, @world.room("ectest:e"))
    assert_equal %w[exchange], mk.here(a).map(&:id), "the exchange is everywhere; the boards only here"
    l = mk.sell(a, mk.market("exchange"), gem_for(a), price: 1_000, cur: "credits")
    @world.extract_character(a) # away
    mk.buy(b, l["id"])
    assert_equal({ "credits" => 980 }, @eco.vault.pending(a).dig("market:exchange", :money), "kept for her: 2% commission")
    @world.place_character(a, @world.room("market:square"))
    collect(a)
    assert_equal 10_980, a.balance("credits")
    l2 = mk.sell(a, mk.market("exchange"), gem_for(a), price: 1_000, cur: "credits")
    mk.buy(b, l2["id"])
    assert_equal 11_960, a.balance("credits"), "online: the exchange delivers at once"
    clean!
  end

  def test_escrow_survives_a_restart_and_still_settles
    eboot
    a, b = setup_people("Aria", "Bram")
    gem = gem_for(a)
    au = mk.auction(a, square, gem, start: 100, cur: "crowns")
    mk.bid(b, au["id"], 300)
    bo = mk.want(b, square, @world.prototype("ectest:apple"), qty: 2, price: 50, cur: "crowns")
    @engine.save_all!
    @engine.shutdown!
    eboot
    assert mk.listings.key?(au["id"])
    assert mk.listings.key?(bo["id"])
    g = @world.find(gem.id)
    assert_equal "escrow:store", g.location.id
    assert_equal 300, @l.balance("e:bid:#{au['id']}:c-bram", "crowns")
    @now += 90_000
    assert_equal 2, mk.settle!
    assert_equal ["c:market:square:c-bram"], @eco.vault.records.values.map { |r| r["ref"] }.uniq, "the gem is Bram's to collect"
    assert_empty @l.audit
    assert_empty @eco.orphaned_holds
  end

  # -- consignment and special orders ---------------------------------------------------------------------

  def test_consignment_sells_through_the_shop_and_pays_the_consignor_there
    eboot
    a, b = setup_people("Aria", "Bram", room: "market:pawnshop")
    ps = shop("pawnshop")
    gem = gem_for(a)
    l = mk.sell(a, mk.market("shop-#{ps.key}"), gem, price: 300, kind: "consign", cur: "crowns")
    o = @c.offers(ps, b).find { |x| x.listing&.[]("id") == l["id"] } or flunk "listed in the shop"
    till = @l.balance("m:market:pawnshop", "crowns")
    @c.buy(b, ps, o, 1)
    assert_equal b, gem.location
    assert_equal till + 30, @l.balance("m:market:pawnshop", "crowns"), "the shop's 10%"
    @world.move_actor(a, @world.room("market:square"))
    assert_empty collect(a), "collected at the shop, not elsewhere"
    @world.move_actor(a, @world.room("market:pawnshop"))
    collect(a)
    assert_equal 10_000 + 270, crowns(a)
    clean!
  end

  def test_special_orders_are_paid_now_and_filled_at_the_restock
    eboot
    a, = setup_people("Aria", room: "market:stall")
    st = shop("stall")
    @gp.economy.state(st)["stock"]["market:loaf"] = 0
    o = mk.special_order(a, st, @world.prototype("market:loaf"), 7)
    assert_equal 183, o["total"], "175 and the 5% market tax"
    assert_equal 10_000 - 183, crowns(a)
    @gp.economy.restock(st)
    assert_equal 1, mk.orders(st).size, "a restock of five isn't seven"
    @gp.economy.restock(st)
    assert_empty mk.orders(st)
    loaves = @eco.vault.pending(a)["shop:#{st.key}"][:items]
    assert_equal 7, loaves.sum { |i| Gear::ItemData.qty(i) }
    assert_equal 8, @l.balance("t:crown", "crowns")
    # and a second order, cancelled
    @gp.economy.state(st)["stock"]["market:loaf"] = 0
    mk.special_order(a, st, @world.prototype("market:loaf"), 2)
    mk.cancel_order(a, st, 1)
    assert_equal 10_000 - 183, crowns(a)
    clean!
  end

  # -- businesses -------------------------------------------------------------------------------------------

  def test_founding_needs_premises_and_costs_the_fee
    eboot
    a, = setup_people("Aria")
    bs = @eco.businesses
    assert_raises(ValidationError) { bs.create(a, "Nowhere Goods") } # the square isn't premises
    @world.move_actor(a, @world.room("market:shopfront"))
    b = bs.create(a, "Aria's Goods", kind: "store")
    assert_equal 10_000 - 500, crowns(a)
    assert_equal 500, @l.balance("t:crown", "crowns")
    assert_raises(ValidationError) { bs.create(a, "Second Shop") } # one business per premises
    bs.register_premises_check { |_actor, room| room.id == "market:shopfront" ? "The landlord says no." : nil }
    bs.all_h.delete(b["id"])
    assert_raises(ValidationError) { bs.create(a, "Again") } # (a property system can refuse)
  end

  def test_a_storefront_sells_stock_at_set_prices_while_staffed
    eboot
    a, c = setup_people("Aria", "Cy", room: "market:shopfront")
    bs = @eco.businesses
    b = bs.create(a, "Aria's Goods")
    gem = gem_for(a)
    bs.stock(b, a, gem, 250)
    @world.move_actor(a, @world.room("market:square"))
    assert_nil @c.shop_in(c.room), "nobody minding the shop"
    clerk = c.room.actors.find { |x| x.is_a?(Mobile) }
    assert_raises(ValidationError) { bs.hire_npc(b, c, clerk) } # Cy doesn't work there
    @world.move_actor(a, c.room)
    bs.hire_npc(b, a, clerk, wage: 10)
    @world.move_actor(a, @world.room("market:square"))
    sf, keeper = @c.shop_in(c.room)
    assert_equal clerk, keeper
    o = @c.offers(sf, c).first
    assert_equal 250, o.price
    _, total = @c.buy(c, sf, o, 1)
    assert_equal 262, total, "250 and the 5% market tax"
    assert_equal 250, @l.balance(bs.account(b), "crowns")
    assert_equal c, gem.location
    clean!
  end

  def test_roles_payroll_upkeep_statement_and_dividends
    eboot
    a, b2, d = setup_people("Aria", "Bram", "Dee", room: "market:shopfront")
    bs = @eco.businesses
    b = bs.create(a, "Aria's Goods")
    bs.invite(b, a, b2, "clerk", wage: 30)
    bs.join(b, b2)
    assert_equal "clerk", bs.role(b, b2)
    assert_raises(ValidationError) { bs.withdraw(b, b2, "crowns", 1) } # clerks can't
    bs.deposit(b, b2, "crowns", 200)
    assert_raises(ValidationError) { bs.invite(b, b2, d, "clerk") } # nor hire
    bs.set_role(b, a, "clerk", %w[view sell deposit withdraw])
    bs.withdraw(b, b2, "crowns", 50)
    @now += 86_401
    bs.payroll!
    assert_equal 200 - 50 - 30 - 20, @l.balance(bs.account(b), "crowns"), "wage and upkeep"
    st = bs.statement(b)["crowns"]
    assert_equal(-30, st["payroll"])
    assert_equal(-20, st["business_upkeep"])
    # not enough for the next payroll: nothing is paid that can't be afforded
    @now += 86_401
    bs.payroll!
    assert_operator @l.balance(bs.account(b), "crowns"), :>=, 0
    bs.set_owner_share(b, a, d, 25)
    assert_equal({ a.id => 75, d.id => 25 }, b["owners"])
    bs.deposit(b, a, "crowns", 400)
    before = [crowns(a), crowns(d)]
    bs.dividend(b, a, "crowns", 400)
    assert_equal [before[0] + 300, before[1] + 100], [crowns(a), crowns(d)]
    clean!
  end

  def test_a_business_is_sold_through_a_trade
    eboot
    a, b = setup_people("Aria", "Bram", room: "market:shopfront")
    bs = @eco.businesses
    biz = bs.create(a, "Aria's Goods")
    tr = @eco.trades
    tr.invite(a, b)
    tr.invite(b, a)
    tr.offer_business(a, biz)
    tr.offer_money(b, "credits", 5_000)
    tr.accept(a)
    tr.accept(b)
    assert_equal({ b.id => 100 }, biz["owners"])
    assert_equal 5_000, b.balance("credits")
    assert_equal 14_500, a.balance("credits"), "less the 10% trade fee"
    clean!
  end

  def test_an_auction_house_runs_a_marketplace_for_its_owner
    eboot
    a, b, c = setup_people("Aria", "Bram", "Cy", room: "market:shopfront")
    bs = @eco.businesses
    biz = bs.create(a, "Aria's Auctions", kind: "auction_house")
    biz["market"] = { "commission" => "10" }
    m = mk.market("biz-#{biz['id']}")
    assert mk.reachable?(m, b)
    l = mk.sell(b, m, gem_for(b), price: 1_000, cur: "crowns")
    mk.buy(c, l["id"])
    assert_equal 100, @l.balance(bs.account(biz), "crowns"), "the house's 10%"
    clean!
  end

  # -- contracts --------------------------------------------------------------------------------------------

  def cs = @eco.contracts

  def test_a_delivery_contract_pays_on_delivery_and_returns_the_deposit
    eboot
    a, b = setup_people("Aria", "Bram")
    events = []
    @engine.events.subscribe(:economy_contract_completed, owner: :test) { |e| events << e[:contract] }
    c = cs.post(a, { "kind" => "delivery", "goods" => [["ectest:apple", 3]], "pay" => 300, "deposit" => 100, "hours" => 2, "here" => true })
    assert_equal 9_700, crowns(a)
    cs.accept(b, c["id"])
    assert_equal 9_900, crowns(b)
    apples(b, 3)
    @world.move_actor(b, @world.room("market:bank"))
    assert_raises(ValidationError) { cs.deliver(b, c["id"]) } # here only
    @world.move_actor(b, @world.room("market:square"))
    cs.deliver(b, c["id"])
    assert_equal "done", c["state"]
    assert_equal 10_300, crowns(b)
    collect(a)
    assert_equal 3, Gear::ItemData.qty(a.items.find { |i| i.proto_id == "ectest:apple" })
    assert_equal [c["id"]], events
    clean!
  end

  def test_a_missed_deadline_refunds_the_client_and_forfeits_the_deposit
    eboot
    a, b = setup_people("Aria", "Bram")
    c = cs.post(a, { "kind" => "procurement", "goods" => [["ectest:gem", 1]], "pay" => 300, "deposit" => 100, "hours" => 1 })
    cs.accept(b, c["id"])
    @now += 3_601
    cs.sweep!
    assert_equal "failed", c["state"]
    assert_equal 10_100, crowns(a), "refund and Bram's deposit"
    assert_equal 9_900, crowns(b)
    clean!
  end

  def test_repair_contracts_lend_the_item_bound_and_need_it_repaired
    eboot
    a, b = setup_people("Aria", "Bram")
    sword = @world.spawn("armory:steel_sword", into: a)
    @g.change_item(sword) { |g| g["dur"] = 10 }
    c = cs.post(a, { "kind" => "repair", "item" => sword, "pay" => 200, "deposit" => 500, "hours" => 4, "condition" => 90 })
    assert_equal "escrow:store", sword.location.id
    cs.accept(b, c["id"])
    assert_equal b, sword.location
    assert Gear::ItemData.bound(sword), "bound to Bram while he has it"
    @world.move_actor(b, @world.room("market:pawnshop"))
    assert_nil @c.sell_quote(shop("pawnshop"), sword, b), "he can't sell it"
    assert_raises(ValidationError) { mk.sell(b, square, sword, price: 10, cur: "crowns") } # nor list it
    @world.move_actor(b, @world.room("market:square"))
    assert_raises(ValidationError) { cs.deliver(b, c["id"]) } # not repaired yet
    @g.change_item(sword) { |g| g.delete("dur") } # (repaired)
    cs.deliver(b, c["id"])
    collect(a)
    assert_equal a, sword.location
    refute Gear::ItemData.bound(sword)
    assert_equal 10_200, crowns(b)
    clean!
  end

  def test_service_employment_and_rentals
    eboot
    a, b = setup_people("Aria", "Bram")
    s = cs.post(a, { "kind" => "service", "service" => "Guard the stall", "pay" => 100, "hours" => 2 })
    cs.accept(b, s["id"])
    assert_raises(ValidationError) { cs.confirm(b, s["id"]) } # the client confirms
    cs.confirm(a, s["id"])
    assert_equal 10_100, crowns(b)

    e = cs.post(a, { "kind" => "employment", "wage" => 50, "every" => 24, "periods" => 3 })
    assert_equal 10_000 - 100 - 150, crowns(a)
    cs.accept(b, e["id"])
    3.times do
      @now += 86_401
      cs.sweep!
    end
    assert_equal "done", e["state"]
    assert_equal 10_100 + 150, crowns(b)

    sword = @world.spawn("armory:steel_sword", into: a)
    r = cs.post(a, { "kind" => "equipment_rental", "item" => sword, "fee" => 40, "deposit" => 400, "hours" => 2 })
    cs.accept(b, r["id"])
    assert_equal b, sword.location
    cs.give_back(b, r["id"])
    collect(a)
    assert_equal a, sword.location
    assert_equal 10_000 - 250 + 40, crowns(a)
    assert_equal 10_250 - 40, crowns(b), "deposit back, fee paid"

    r2 = cs.post(a, { "kind" => "equipment_rental", "item" => sword, "fee" => 40, "deposit" => 400, "hours" => 1 })
    cs.accept(b, r2["id"])
    @world.transfer(sword, b.room, actor: b, reason: :drop) # left lying somewhere
    @now += 3_601
    cs.sweep!
    assert_equal "failed", r2["state"]
    collect(a)
    assert_equal a, sword.location, "taken back"
    assert_equal 10_000 - 250 + 40 + 440, crowns(a), "the fee and the deposit"
    clean!
  end

  def test_cancelling_costs_the_side_that_cancels
    eboot
    a, b = setup_people("Aria", "Bram")
    c = cs.post(a, { "kind" => "service", "service" => "x", "pay" => 200, "deposit" => 100, "penalty" => 25, "hours" => 5 })
    cs.cancel(a, c["id"]) # not yet accepted: free
    assert_equal 10_000, crowns(a)
    c = cs.post(a, { "kind" => "service", "service" => "x", "pay" => 200, "deposit" => 100, "penalty" => 25, "hours" => 5 })
    cs.accept(b, c["id"])
    cs.cancel(a, c["id"])
    assert_equal 10_000 - 50, crowns(a), "a quarter of the pay to Bram"
    assert_equal 10_050, crowns(b)
    c = cs.post(a, { "kind" => "service", "service" => "x", "pay" => 200, "deposit" => 100, "hours" => 5 })
    cs.accept(b, c["id"])
    cs.cancel(b, c["id"])
    assert_equal 10_050, crowns(a), "Bram's deposit to Aria"
    clean!
  end

  def test_conditions_from_other_systems_can_hold_a_contract_open
    eboot
    a, b = setup_people("Aria", "Bram")
    cs.register_condition(:delivery) { |c, _actor| c["goods"].first[1] > 2 ? "Quests say not yet." : nil }
    c = cs.post(a, { "kind" => "delivery", "goods" => [["ectest:apple", 3]], "pay" => 30, "hours" => 2 })
    cs.accept(b, c["id"])
    apples(b, 3)
    err = assert_raises(ValidationError) { cs.deliver(b, c["id"]) }
    assert_equal "Quests say not yet.", err.message
  end

  # -- supply ------------------------------------------------------------------------------------------------

  def test_supply_counts_reserved_and_stored_money
    eboot
    a, b = setup_people("Aria", "Bram")
    au = mk.auction(a, square, gem_for(a), start: 100, cur: "crowns")
    mk.bid(b, au["id"], 250)
    s = @l.supply("crowns")
    assert_equal 250, s["reserved"]
    assert_operator s["stored"], :>=, 0
    assert_equal s["issued"] - s["destroyed"], s["circulating"]
  end

  # -- randomized -------------------------------------------------------------------------------------------

  def item_count = (n = 0; @world.each_entity { |e| n += 1 if e.is_a?(Item) }; n)

  def test_services_fuzz_keeps_every_invariant
    eboot
    rng = Random.new(Integer(ENV.fetch("FUZZ_SEED", "20261211")))
    people = setup_people("Ana", "Ben", "Cy", "Dee", crowns: 50_000, credits: 50_000)
    rooms = %w[market:square market:pawnshop market:stall market:shopfront ectest:e]
    ok = 0
    500.times do |step|
      x = people.sample(random: rng)
      y = (people - [x]).sample(random: rng)
      begin
        case rng.rand(15)
        when 0 then mk.sell(x, mk.here!(x, cur: "crowns"), (x.items.find { |i| i.proto_id == "ectest:gem" } || gem_for(x)), price: rng.rand(50..900), cur: "crowns")
        when 1 then mk.auction(x, mk.here!(x, cur: "crowns"), gem_for(x), start: rng.rand(20..200), buyout: rng.rand < 0.5 ? 2_000 : nil, cur: "crowns", hours: rng.rand(1..3))
        when 2
          l = mk.search(x).sample(random: rng) or next
          l["kind"] == "auction" ? mk.bid(x, l["id"], mk.min_bid(mk.market(l["market"]), l) + rng.rand(0..50)) : (l["kind"] == "buy" ? mk.fill(x, l["id"], qty: 1) : mk.buy(x, l["id"], qty: 1))
        when 3 then mk.want(x, mk.here!(x, cur: "crowns"), @world.prototype("ectest:apple"), qty: rng.rand(1..5), price: rng.rand(5..30), cur: "crowns")
        when 4 then (l = mk.search(x, mine: true).sample(random: rng)) && mk.cancel(x, l["id"])
        when 5 then apples(x, rng.rand(1..4))
        when 6 then collect(x)
        when 7 then @world.move_actor(x, @world.room(rooms.sample(random: rng)))
        when 8
          c = cs.post(x, { "kind" => %w[delivery service].sample(random: rng), "goods" => [["ectest:apple", rng.rand(1..3)]], "service" => "s",
                           "pay" => rng.rand(10..200), "deposit" => rng.rand(0..100), "hours" => rng.rand(1..3) })
          cs.accept(y, c["id"]) if rng.rand < 0.7
        when 9
          c = cs.mine(x).select { |k| k["state"] == "active" }.sample(random: rng) or next
          if c["contractor"] == x
            c["kind"] == "service" ? cs.cancel(x, c["id"]) : cs.deliver(x, c["id"])
          else
            c["kind"] == "service" ? cs.confirm(x, c["id"]) : cs.cancel(x, c["id"])
          end
        when 10, 11
          @now += rng.rand(60..5_000)
          mk.settle!
          cs.sweep!
        when 12
          st = shop("stall")
          @gp.economy.state(st)["stock"]["market:loaf"] = 0
          @world.move_actor(x, @world.room("market:stall"))
          mk.special_order(x, st, @world.prototype("market:loaf"), rng.rand(1..3))
        when 13 then @gp.economy.restock(shop("stall"), rng.rand(1..4))
        when 14 # a unit that fails after market business: everything as it was
          l = mk.search(x).sample(random: rng) or next
          before = [Economy::Ledger.dcopy(mk.listings), Economy::Ledger.dcopy(@eco.vault.records), crowns(x), x.items.size,
                    item_count] # (items: the escrow room itself may be made on first use, and stays)
          begin
            @eco.atomic do
              case l["kind"]
              when "auction" then mk.bid(x, l["id"], mk.min_bid(mk.market(l["market"]), l) + 1)
              when "buy" then mk.fill(x, l["id"], qty: 1)
              else mk.buy(x, l["id"], qty: rng.rand(1..l["qty"].to_i.clamp(1, 3)))
              end
              raise "abort"
            end
          rescue RuntimeError
            nil
          end
          assert_equal before, [mk.listings, @eco.vault.records, crowns(x), x.items.size, item_count], "aborted #{l['kind']}, step #{step}"
          assert_equal mk.listings.values.count { |o| o["seller"] == x.id && o["state"] == "open" }, mk.open_listings(x.id)
        end
        ok += 1
      rescue ValidationError
        nil
      end
      next unless (step % 20).zero?

      @eco.flush_coins
      assert_empty @l.audit, "ledger, step #{step}"
      assert_empty @eco.coin_audit, "coins, step #{step}"
      assert_empty @eco.orphaned_holds, "escrow, step #{step}"
      @eco.vault.records.each_key { |id| assert @world.find(id), "escrowed item #{id} exists, step #{step}" }
    end
    @now += 10**7
    mk.settle!
    cs.sweep!
    clean!
    assert_empty @eco.orphaned_holds
    assert_operator ok, :>, 200
  end
end
