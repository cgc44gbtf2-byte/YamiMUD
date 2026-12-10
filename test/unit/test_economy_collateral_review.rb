# frozen_string_literal: true

require "test_helper"
require_relative "test_economy_banks_and_tolls"

# Findings of the 0.21.2 collateral review, one test each: duplicate
# pledges, trades changing ownership outside their unit, stripping a
# pledged business, repayments in the wrong currency, vehicle rollback
# (history and events), and staff clearing a lien.
class TestEconomyCollateralReview < TestEconomyBanksAndTolls
  TestEconomyBanksAndTolls.public_instance_methods(false).grep(/\Atest_/).each { |m| undef_method(m) }

  # Bram's bank-ready setup: Aria's bank with money; Bram's business on the granary premises with `money` in it.
  def setup_loan(money: 800)
    full_boot
    a, b = setup_people("Aria", "Bram", room: "market:shopfront")
    biz, = open_bank(a)
    bs.deposit(biz, a, "crowns", 5_000)
    @world.room("market:granary").set_flag("premises")
    @world.move_actor(b, @world.room("market:granary"))
    shop = bs.create(b, "Bram's Goods")
    bs.deposit(shop, b, "crowns", money) if money.positive?
    @world.move_actor(b, @world.room("market:shopfront"))
    [a, b, biz, shop]
  end

  def test_each_thing_is_pledged_once_and_money_counts_in_total
    a, b, biz, shop = setup_loan
    jeep = jeep_for(b)
    l, = bs.offer_loan(biz, a, b, 2_000, "crowns", rate: "0", days: 3)
    sword = thing(b)
    e = assert_raises(ValidationError) { bs.borrow(b, l["id"], businesses: [shop, shop, shop]) }
    assert_match(/once/, e.message, "800 counted three times would have made 2,400")
    assert_raises(ValidationError) { bs.borrow(b, l["id"], vehicles: [jeep, jeep]) }
    assert_raises(ValidationError) { bs.borrow(b, l["id"], goods: [sword, sword], money: [["crowns", 2_000]]) }
    assert_match(/You have/, assert_raises(ValidationError) { bs.borrow(b, l["id"], money: [["crowns", 6_000], ["crowns", 6_000]]) }.message,
                 "two 6,000 pledges from 10,000 carried")
    assert_match(/Pledge each thing once/, say_cmd(b, "bank borrow #{l['id']} pledging business Bram's Goods, business Bram's Goods"))
    assert_equal "offered", l["state"]
    assert_nil shop["lien"]
    assert_nil @engine.vehicles.lien(jeep)
    clean!
  end

  def test_a_trade_refused_at_the_end_moves_nothing
    a, b, biz, shop = setup_loan
    c, = setup_people("Cy", room: "market:shopfront")
    jeep = jeep_for(b)
    tr = @eco.trades
    tr.invite(b, c)
    tr.invite(c, b)
    tr.offer_business(b, shop)
    tr.offer_vehicle(b, jeep)
    tr.offer_money(c, "crowns", 3_000)
    hist = Economy::Ledger.dcopy(@engine.vehicles.vd(jeep)["hist"])
    events = []
    @engine.events.subscribe(:vehicle_owner_changed, owner: :test) { |e| events << e }
    @engine.events.subscribe(:economy_business_transferred, owner: :test) { |e| events << e }
    # pledged while on offer
    l, = bs.offer_loan(biz, a, b, 500, "crowns", rate: "0", days: 3)
    bs.borrow(b, l["id"], businesses: [shop])
    hist = Economy::Ledger.dcopy(@engine.vehicles.vd(jeep)["hist"])
    tr.accept(b)
    refute_equal :done, tr.accept(c)
    assert_equal({ b.id => 100 }, shop["owners"], "the business stays Bram's")
    assert @engine.vehicles.owner?(b, jeep), "so does the jeep (it was in the same trade)"
    assert_equal hist, @engine.vehicles.vd(jeep)["hist"], "and its history says nothing happened"
    assert_equal 10_000 - 3_000, crowns(c), "Cy's money is still held for the trade, not paid"
    assert_equal 10_000 - 500 - 800 + 500, crowns(b), "Bram got nothing for it (founding fee, his deposit, the loan)"
    assert_empty events, "nothing announced"
    # cancelled: the held money goes back
    tr.cancel(tr.of(b), "test", by: b)
    assert_equal 10_000, crowns(c)
    clean!
  end

  def test_a_pledged_business_cant_be_stripped_and_is_watched
    a, b, biz, shop = setup_loan(money: 800)
    @world.move_actor(b, @world.room("market:granary"))
    bs.stock(shop, b, (sword = thing(b)), 50)
    sv = bs.appraise(sword, "crowns", @world.room("market:shopfront"))
    @world.move_actor(b, @world.room("market:shopfront"))
    worth = bs.business_worth(shop, "crowns", b.room)
    assert_equal 800 + sv, worth
    l, = bs.offer_loan(biz, a, b, worth, "crowns", rate: "0", days: 30)
    bs.borrow(b, l["id"], businesses: [shop])
    assert_match(/must stay at/, assert_raises(ValidationError) { bs.withdraw(shop, b, "crowns", 1) }.message)
    assert_raises(ValidationError) { bs.dividend(shop, b, "crowns", 100) }
    assert_raises(ValidationError) { bs.unstock(shop, b, sword) }
    bs.deposit(shop, b, "crowns", 200)
    bs.withdraw(shop, b, "crowns", 200) # (what is above the line can go)
    assert_raises(ValidationError) { bs.withdraw(shop, b, "crowns", 1) }
    bs.withdraw(shop, b, "credits", 0) rescue nil # (another currency doesn't count)
    # its value falls anyway (the sword is lost): a margin call, then due
    @world.destroy(sword)
    b.heard.clear
    bs.sweep_loans!
    assert l["margin"], "a margin call"
    assert(b.heard.any? { |t| t.include?("Margin call on loan #{l['id']}") })
    assert_equal "active", l["state"], "within the grace period"
    @now += 25 * 3600
    bs.sweep_loans!
    assert_equal "foreclosed", l["state"], "short past the grace: due, and foreclosed"
    assert_equal({ a.id => 100 }, shop["owners"])
    clean!
    assert_empty @eco.orphaned_holds
  end

  def test_a_loan_is_repaid_only_in_its_own_currency
    a, b, biz, = setup_loan(money: 0)
    l, = bs.offer_loan(biz, a, b, 500, "crowns", rate: "0", days: 3)
    bs.borrow(b, l["id"], money: [["crowns", 500]])
    out = say_cmd(b, "bank repay #{l['id']} 5 credits")
    assert_match(/repaid in crowns, not credits/, out)
    assert_equal 0, l["repaid"]
    assert_equal 10_000, b.balance("credits"), "no credits taken"
    assert_raises(ValidationError) { bs.repay(b, l["id"], 5, cur: "credits") }
    assert_match(/You repay 5 gold crowns/, say_cmd(b, "bank repay #{l['id']} 5 gold"))
    clean!
  end

  def test_a_failed_pledge_leaves_no_vehicle_history_or_events
    a, b, biz, = setup_loan(money: 0)
    jeep = jeep_for(b)
    vs = @engine.vehicles
    before = vs.ownership_snapshot(jeep)
    events = []
    @engine.events.subscribe(:vehicle_owner_changed, owner: :test) { |e| events << e }
    l, = bs.offer_loan(biz, a, b, 1_000, "crowns", rate: "0", days: 3)
    @l.freeze!(bs.account(biz), by: "staff", reason: "audit")
    assert_raises(ValidationError) { bs.borrow(b, l["id"], vehicles: [jeep]) }
    assert_equal before, vs.ownership_snapshot(jeep), "owner, lien and history as they were"
    assert_empty events
    # a foreclosure that fails part-way puts the jeep back too, history and all
    @l.unfreeze!(bs.account(biz))
    bs.borrow(b, l["id"], vehicles: [jeep])
    pledged = vs.ownership_snapshot(jeep)
    @eco.pay(from: b, to: a, cur: "crowns", amount: crowns(b))
    @now += 4 * 86_400
    bs.define_singleton_method(:seize_holdings) do |bk, ln, seized|
      super(bk, ln, seized)
      raise ValidationError, "the registry is closed"
    end
    bs.sweep_loans!
    assert_equal "active", l["state"], "the step failed: nothing settled"
    assert_equal pledged, vs.ownership_snapshot(jeep), "the jeep is still Bram's, pledged, its history untouched"
    assert_empty events, "and no owner change was announced"
    clean!
  end

  def test_staff_take_a_pledged_vehicle_only_by_an_audited_override
    a, b, biz, = setup_loan(money: 0)
    jeep = jeep_for(b)
    vs = @engine.vehicles
    l, = bs.offer_loan(biz, a, b, 1_000, "crowns", rate: "0", days: 3)
    bs.borrow(b, l["id"], vehicles: [jeep])
    assert_raises(ValidationError) { vs.clear_owner(jeep, by: a) }
    assert vs.lien(jeep), "the lien stands"
    out = say_cmd(a, "vehicleadmin owner #{jeep.id} none", "owner")
    assert_match(/pledged as collateral.*override/, out)
    assert vs.owner?(b, jeep)
    say_cmd(a, "vehicleadmin owner #{jeep.id} none override", "owner")
    assert_nil vs.lien(jeep)
    assert_nil vs.own(jeep)["o"]
    assert_equal jeep.id, l["lost"].first.first, "the loan records the collateral it lost"
    assert(vs.vd(jeep)["hist"].any? { |h| h[2].include?("LIEN OVERRIDDEN") })
    assert_equal 0, bs.collateral_now(biz, l), "and counts it no more"
    clean!
  end
  # (found by the second audit) The owner of an escrow account (a buy
  # order, a bid, a shipment fee, a loan's pledged money) could move its
  # money out with 'bank transfer', leaving the order or pledge with nothing
  # behind it. Only bank accounts can be withdrawn from, moved, shared or closed.
  def test_escrow_cant_be_moved_by_its_owner
    a, b, biz, = setup_loan(money: 0)
    o = mk.want(b, square, @world.prototype("ectest:apple"), qty: 2, price: 100, cur: "crowns")
    assert_match(/may not move money/, say_cmd(b, "bank transfer 2 gold from e:lst:#{o['id']} to Aria"))
    assert_equal 200, @l.balance("e:lst:#{o['id']}", "crowns")
    l, = bs.offer_loan(biz, a, b, 500, "crowns", rate: "0", days: 3)
    bs.borrow(b, l["id"], money: [["crowns", 500]])
    assert_match(/may not move money/, say_cmd(b, "bank transfer 5 gold from e:loan:#{l['id']} to Aria"))
    assert_match(/isn't a bank account/, say_cmd(b, "bank close e:loan:#{l['id']}"))
    assert_match(/Only its owner or a manager/, say_cmd(b, "bank share e:loan:#{l['id']} Aria withdraw"))
    assert_equal 500, @l.balance("e:loan:#{l['id']}", "crowns")
    assert_match(/collateral for loan/, say_cmd(b, "bank accounts"), "still visible to its owner")
    say_cmd(b, "bank open")
    say_cmd(b, "deposit 1 gold")
    assert_match(/You transfer/, say_cmd(b, "bank transfer 50 copper from b:pb-#{biz['id']}:#{b.id} to Aria"), "a bank account still can")
    assert_match(/not to buy order/, say_cmd(b, "bank transfer 10 copper from b:pb-#{biz['id']}:#{b.id} to e:lst:#{o['id']}"), "and only into one")
    assert_match(/not to/, say_cmd(b, "bank transfer 10 copper from b:pb-#{biz['id']}:#{b.id} to sys:issuer"))
    assert_equal 200, @l.balance("e:lst:#{o['id']}", "crowns")
    clean!
  end
end
