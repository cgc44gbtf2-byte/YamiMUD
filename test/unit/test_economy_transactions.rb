# frozen_string_literal: true

require "test_helper"
require_relative "test_economy_logistics"

# A unit of economic work happens entirely or not at all: money (the
# ledger), coins, goods in escrow, the records that describe them
# (listings, contracts, shipments, businesses), and what the world hears of
# it (events, messages). And a step of a long-lived agreement settles once.
class TestEconomyTransactions < TestEconomyLogistics
  TestEconomyLogistics.public_instance_methods(false).grep(/\Atest_/).each { |m| undef_method(m) }

  def bs = @eco.businesses
  def full_boot = eboot(%w[example worldkit rpg resources equipment combat vehicles economy ectest])
  def units(proto) = (n = 0; @world.each_entity { |e| n += Gear::ItemData.qty(e) if e.is_a?(Item) && e.proto_id == proto }; n)
  def held(actor, proto) = actor.items.select { |i| i.proto_id == proto }.sum { |i| Gear::ItemData.qty(i) }

  def boom!(&blk)
    assert_raises(RuntimeError) { @eco.atomic { blk.call; raise "boom" } }
  end

  # A closure refused part-way (its account is frozen) changes nothing:
  # no auction cancelled, no goods moved, no money paid, production running.
  def test_a_refused_closure_changes_nothing
    full_boot
    a, d, c = setup_people("Aria", "Dee", "Cy", room: "market:shopfront")
    biz = bs.create(a, "Aria's Auctions", kind: "auction_house")
    bs.set_owner_share(biz, a, d, 40)
    bs.deposit(biz, a, "crowns", 1_000)
    clerk = a.room.actors.find { |x| x.is_a?(Mobile) }
    bs.hire_npc(biz, a, clerk)
    swords = Array.new(2) { thing(a) }
    swords.each { |s| bs.stock(biz, a, s, 100) }
    3.times { bs.stock(biz, a, @world.spawn("market:flour", into: a)) }
    biz["facilities"] = { "1" => { "recipe" => "bake_bread", "every" => 600, "count" => 1 } }
    f = prod.of_businesses.first
    only(f.id)
    prod.tick!
    job = prod.st(f)["job"]
    biz["market"] = { "commission" => "10" }
    l = mk.auction(c, mk.market("biz-#{biz['id']}"), (lot = thing(c)), start: 50, cur: "crowns", hours: 5)
    mk.bid(d, l["id"], 60)
    @world.move_actor(a, @world.room("market:warehouse"))
    lg.store(a, lg.warehouse_here!(a), (crate = thing(a)), business: biz["name"])
    @world.move_actor(a, @world.room("market:shopfront"))
    @l.freeze!(bs.account(biz), by: "staff", reason: "under investigation")
    heard = []
    @engine.events.subscribe(:economy_business_closed, owner: :test) { |e| heard << e }
    @engine.events.subscribe(:economy_market_cancelled, owner: :test) { |e| heard << e }
    before = { a: crowns(a), d: crowns(d), c: crowns(c), acct: @l.balance(bs.account(biz), "crowns"), vault: Economy::Ledger.dcopy(@eco.vault.records) }

    err = assert_raises(ValidationError) { bs.close(biz, a) }
    assert_match(/frozen/, err.message)
    assert_equal biz, bs.get(biz["id"]), "still in business"
    assert_equal({ "1" => { "recipe" => "bake_bread", "every" => 600, "count" => 1 } }, biz["facilities"])
    assert_equal job, prod.st(f)["job"], "still baking"
    assert @eco.gear.job_alive?(job)
    assert_equal "open", mk.listings[l["id"]]["state"], "the auction stands"
    assert_equal d.id, mk.listings[l["id"]]["bidder"], "with its bid"
    assert_equal 2, mk.open_listings(c.id) + 1
    assert_equal "escrow:store", lot.location.id
    assert(swords.all? { |s| s.location.equal?(bs.stock_room(biz)) }, "the stock in its stockroom")
    assert_equal "escrow:store", crate.location.id
    diff = (before[:vault].to_a - @eco.vault.records.to_a) + (@eco.vault.records.to_a - before[:vault].to_a)
    assert_empty diff, "escrow exactly as it was"
    assert_equal [before[:a], before[:d], before[:c], before[:acct]], [crowns(a), crowns(d), crowns(c), @l.balance(bs.account(biz), "crowns")]
    assert @l.exist?(bs.account(biz))
    assert_empty heard, "nothing announced"
    assert_empty @eco.vault.pending(d), "nothing waits to be collected"
    clean!
    assert_empty @eco.orphaned_holds

    # unfrozen, it closes, and everything goes as it should
    @l.unfreeze!(bs.account(biz))
    bs.close(biz, a)
    assert_nil bs.get(biz["id"])
    assert_equal 1, heard.count { |e| e.name == :economy_business_closed }
    clean!
  end

  # Goods that went out of escrow inside a failed unit come back, also from a stack they had joined.
  def test_a_failed_unit_puts_listings_escrow_and_stacks_back
    full_boot
    a, b = setup_people("Aria", "Bram")
    apples(b, 3)
    l = mk.sell(a, square, apples(a, 5), price: 4, cur: "crowns")
    total = units("ectest:apple")
    hist = mk.history.size
    boom! { mk.buy(b, l["id"], qty: 2) }
    assert_equal 5, mk.listings[l["id"]]["qty"], "the listing as it was"
    assert_equal "open", mk.listings[l["id"]]["state"]
    assert_equal 3, held(b, "ectest:apple"), "nothing joined Bram's apples"
    assert_equal total, units("ectest:apple")
    assert_equal 10_000, crowns(b)
    boom! { mk.buy(b, l["id"]) } # (all of it: the listing closes in the unit)
    assert_equal "open", mk.listings[l["id"]]["state"]
    assert_equal hist, mk.history.size, "no history of a sale that didn't happen"
    assert_equal 1, mk.open_listings(a.id)
    mk.buy(b, l["id"], qty: 2)
    assert_equal 5, held(b, "ectest:apple")
    assert_equal total, units("ectest:apple")
    clean!
    assert_empty @eco.orphaned_holds
  end

  # (review of 0.21.6) Goods split off a stored stack and taken out to a
  # holder of the same goods merged into their stack inside the unit; a
  # failed unit could no longer put them back.
  def test_a_failed_unit_puts_back_part_of_a_stack_taken_from_storage
    full_boot
    a, = setup_people("Aria")
    @world.move_actor(a, @world.room("market:warehouse"))
    w = lg.warehouse_here!(a)
    lg.store(a, w, apples(a, 5))
    apples(a, 1)
    total = units("ectest:apple")
    boom! { lg.take(a, w, lg.stored(w, a.id).first, qty: 2) }
    assert_equal 1, held(a, "ectest:apple"), "nothing taken out"
    assert_equal [5], lg.stored(w, a.id).map { |i| Gear::ItemData.qty(i) }
    assert_equal total, units("ectest:apple")
    lg.take(a, w, lg.stored(w, a.id).first, qty: 2)
    assert_equal [3], a.items.select { |i| i.proto_id == "ectest:apple" }.map { |i| Gear::ItemData.qty(i) }, "one stack, once it succeeds"
    assert_equal [3], lg.stored(w, a.id).map { |i| Gear::ItemData.qty(i) }
    clean!
  end

  # (review of 0.21.6) A nested unit is a savepoint: an inner failure that
  # the caller rescues puts back the inner work only, drops what it queued,
  # and the outer unit's own work still commits.
  def test_a_failed_inner_unit_is_put_back_and_the_outer_one_stands
    full_boot
    a, b = setup_people("Aria", "Bram")
    heard = []
    @engine.events.subscribe(:economy_transaction, owner: :test) { |e| heard << e[:tx]&.[]("amount") || e }
    @eco.atomic do
      @eco.pay(from: a, to: b, cur: "crowns", amount: 10)
      begin
        @eco.atomic do
          @eco.pay(from: a, to: b, cur: "crowns", amount: 500)
          raise ValidationError, "no"
        end
      rescue ValidationError
        nil
      end
      @eco.pay(from: a, to: b, cur: "crowns", amount: 20)
    end
    assert_equal [9_970, 10_030], [crowns(a), crowns(b)], "the 500 went back; the 10 and 20 stand"
    assert_equal 2, heard.size, "the world heard of two payments, not three"
    # and the outer unit still decides about its own work
    boom! do
      @eco.pay(from: a, to: b, cur: "crowns", amount: 1)
      (@eco.atomic { @eco.pay(from: a, to: b, cur: "crowns", amount: 2) })
    end
    assert_equal [9_970, 10_030], [crowns(a), crowns(b)]
    clean!
  end

  # Events and messages wait for the unit, and are dropped with it.
  def test_events_and_messages_follow_the_unit
    full_boot
    a, b, c = setup_people("Aria", "Bram", "Cy")
    seen = []
    @engine.events.subscribe(:economy_transaction, owner: :test) { |e| seen << e[:transaction]["id"] }
    @engine.events.subscribe(:economy_market_bid, owner: :test) { |e| seen << e[:listing] }
    during = nil
    @eco.atomic do
      @eco.pay(from: a, to: b, cur: "credits", amount: 5)
      during = seen.size
    end
    assert_equal 0, during, "not while the unit is open"
    assert_equal 1, seen.size, "once it has succeeded"
    seen.clear
    boom! { @eco.pay(from: a, to: b, cur: "credits", amount: 5) }
    assert_empty seen, "a payment rolled back is never announced"
    l = mk.auction(a, square, thing(a), start: 20, cur: "crowns", hours: 2)
    mk.bid(b, l["id"], 30)
    seen.clear
    b.heard.clear
    boom! { mk.bid(c, l["id"], 50) }
    assert_empty seen
    refute(b.heard.any? { |t| t.include?("outbid") }, "Bram wasn't outbid after all")
    assert_equal b.id, mk.listings[l["id"]]["bidder"]
    mk.bid(c, l["id"], 50)
    assert(b.heard.any? { |t| t.include?("outbid") })
    clean!
  end

  # A long-lived contract's steps settle once each, named in the ledger,
  # however long it runs (not by the ledger's idempotency window).
  def test_each_step_of_a_long_contract_settles_once
    full_boot
    a, b = setup_people("Aria", "Bram")
    cs = @eco.contracts
    c = cs.post(a, { "kind" => "employment", "wage" => 10, "every" => 1, "periods" => 5, "service" => "guard the gate" })
    cs.accept(b, c["id"])
    cs.pay_wage(c)
    paid = crowns(b) + @l.balances("c:contract:#{b.id}").fetch("crowns", 0)
    c["paid"] -= 1 # (a stale counter, as a bug or a replay might leave it)
    refute @eco.settle_once(c, "wage:1") { flunk "settled twice" }
    cs.pay_wage(c)
    assert_equal paid, crowns(b) + @l.balances("c:contract:#{b.id}").fetch("crowns", 0), "the first wage isn't paid again"
    assert_includes c["settled"], "wage:1"
    tx = @l.history("w:#{a.id}", limit: 50).find { |t| t.dig("meta", "settlement") } ||
         @l.recent(200).find { |t| t.dig("meta", "settlement").to_s.start_with?("#{c['id']}:wage") }
    assert tx, "the wage's transactions name their step"
    clean!
  end
end
