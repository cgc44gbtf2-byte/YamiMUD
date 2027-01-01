# frozen_string_literal: true

require "test_helper"
require_relative "test_economy_logistics"
require_relative "../leak_support"

# Leaks in the economy: rounds of everything a player does with money and
# goods (payments, shops, the market boards, auctions, trades, contracts,
# warehouses, freight, collections), with the production chain and caravans
# running, then the players log out. Nothing a round created and removed may
# stay alive, and no collection may grow with the rounds (see
# test_leaks.rb). The same two players come back each round, so their
# accounts are the same accounts: anything that grows is left over.
class TestEconomyLeaks < TestEconomyLogistics
  TestEconomyLogistics.public_instance_methods(false).grep(/\Atest_/).each { |m| undef_method(m) }
  include LeakSupport

  # Two hours pass and everything is saved.
  def settle
    advance_time(7_200, step: 300)
    mk.settle!
    @eco.contracts.sweep!
    @engine.save_all!
    20.times do
      @engine.completions.drain
      break if @world.instance_variable_get(:@pending_writes).to_a.empty?

      sleep 0.02
    end
  end

  def logout(c)
    @engine.remove_character(c, "leaves.")
    # (1.0.42: as long as the save takes. Five seconds were not always enough
    # on a machine running the rest of the suite)
    give_up = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 60
    while c.world && Process.clock_gettime(Process::CLOCK_MONOTONIC) < give_up
      sleep 0.01
      @engine.completions.drain
      @engine.scheduler.run_due
    end
    flunk "#{c.name} never left" if c.world
  end

  def round(_i)
    a, b = setup_people("Ana", "Ben", crowns: 5_000, credits: 2_000)
    out = [a, b]
    @eco.pay(from: a, to: b, cur: "crowns", amount: 25)
    # a shop
    @world.move_actor(a, @world.room("market:stall"))
    st = shop("stall")
    if (o = @c.offers(st, a).first)
      items, = @c.buy(a, st, o, 1)
      out.concat(items)
      @c.sell(a, st, items.first) rescue ValidationError
    end
    @world.move_actor(a, @world.room("market:square"))
    # the market boards: a sale, an auction with bids, a buy order
    g = gem_for(a)
    l = mk.sell(a, square, g, price: 100, cur: "crowns")
    mk.buy(b, l["id"])
    au = mk.auction(a, square, gem_for(a), start: 20, cur: "crowns", hours: 1)
    mk.bid(b, au["id"], 25)
    order = mk.want(b, square, @world.prototype("ectest:apple"), qty: 2, price: 5, cur: "crowns")
    apples(a, 1)
    mk.fill(a, order["id"], qty: 1)
    mk.cancel(b, order["id"])
    # a trade
    tr = @eco.trades
    tr.invite(a, b)
    tr.invite(b, a)
    out << (tg = gem_for(a))
    tr.offer_item(a, tg)
    tr.offer_money(b, "crowns", 30)
    tr.accept(a)
    tr.accept(b)
    # a contract, taken and given up
    cs = @eco.contracts
    c = cs.post(a, { "kind" => "service", "service" => "s", "pay" => 40, "deposit" => 10, "hours" => 1 })
    cs.accept(b, c["id"])
    cs.confirm(a, c["id"])
    # the warehouse, and a shipment carried to the square
    @world.move_actor(a, @world.room("market:warehouse"))
    @world.move_actor(b, @world.room("market:warehouse"))
    w = lg.warehouse_here!(a)
    lg.store(a, w, (s1 = thing(a)))
    lg.take(a, w, s1)
    sh = lg.post(a, goods: [[(s2 = thing(a)), nil]], dest: @world.room("market:square"), fee: 30, cur: "crowns", deposit: 10, hours: 2,
                    insure: 100)
    lg.accept(b, sh["id"])
    lg.load(b, sh["id"])
    @world.move_actor(b, @world.room("market:square"))
    lg.deliver(b, sh["id"])
    @world.move_actor(a, @world.room("market:square"))
    out.push(s1, s2)
    # a business founded, stocked, sold to Ben by a standing offer, and closed
    bs = @eco.businesses
    @world.move_actor(a, @world.room("market:shopfront"))
    @world.move_actor(b, @world.room("market:shopfront"))
    biz = bs.create(a, "Ana's Goods")
    bs.deposit(biz, a, "crowns", 100)
    bs.stock(biz, a, (s3 = thing(a)), 50)
    bs.offer_for_sale(biz, a, 200, "crowns")
    bs.buy(biz, b)
    bs.close(biz, b)
    out << s3
    # a bank: Ben deposits, borrows and repays; Ana closes it (the deposit goes back)
    bank = bs.create(a, "Ana's Bank", kind: "bank")
    bs.deposit(bank, a, "crowns", 300)
    pb = @eco.businesses.bank_def(bank)
    acct = @eco.open_account(b, pb)
    @eco.deposit(b, acct, "crowns", 50)
    l, = bs.offer_loan(bank, a, b, 100, "crowns", rate: "10", days: 1)
    jeep = @world.spawn("motorpool:jeep", into: b.room)
    @engine.vehicles.prepare(jeep)
    @engine.vehicles.set_owner(jeep, b)
    bs.borrow(b, l["id"], goods: [(pledged = thing(b))], vehicles: [jeep])
    bs.add_pledge(b, l["id"], money: [["crowns", 40]])
    bs.release_part(b, bank, l, [:money, 40])
    bs.repay(b, l["id"], 110)
    @world.destroy(jeep)
    out.push(pledged, jeep)
    bs.close(bank, a)
    # the harbour lane toll, both ways
    @world.move_actor(a, @world.room("market:square"))
    @engine.events.publish(:before_move, actor: a, from: a.room, to: @world.room("market:harbor"), exit: a.room.get_exit("down"))
    [a, b].each { |x| @world.move_actor(x, @world.room("market:square")) }
    advance_time(3_700, step: 300) # the auction ends
    mk.settle!
    [a, b].each { |x| collect(x) }
    out.concat(a.items + b.items)
    # The same names come back as new characters next round (their files
    # are written over), so what they carry is spent first: the coin audit
    # counts the coins in players' files.
    [a, b].each do |x|
      %w[crowns credits].each { |cur| (n = x.balance(cur)).positive? && @eco.destroy(from: x, cur: cur, amount: n, sink: "test") }
    end
    @eco.flush_coins
    [a, b].each { |x| logout(x) }
    out.uniq.reject { |o| o.respond_to?(:world) && o.world && !o.is_a?(Character) }
  end

  def test_a_whole_economy_round_leaves_nothing_behind
    eboot(%w[example worldkit rpg resources equipment combat vehicles economy ectest])
    # Bounded by design, so filled first: the facilities' storerooms (two
    # days of production) and each account's recent-transaction list (30).
    advance_time(2 * 86_400, step: 900)
    12.times { |i| round(i) }
    # Bounded by design, not filled: finished shipments and contracts are
    # kept 7 and 30 days (at most 2,000 each), the ledger's open history
    # segment is sealed when full, it keeps the last 8 segments it read in
    # memory, and histories are capped.
    kept = [/@history|@revisions/, /@logistics\.@shipments/, /@contracts\.@all_h/, /@ledger\.@(seg_cache|current)/]
    check_leaks("economy", ignore: kept) { |i| round(i) }
    clean!
    assert_empty @eco.orphaned_holds
  end
end
