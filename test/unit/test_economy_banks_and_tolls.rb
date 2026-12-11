# frozen_string_literal: true

require "test_helper"
require_relative "test_economy_logistics"

# Banks run by players (deposits kept apart, interest from the bank's own
# money, loans, defaults on record, closing pays depositors back) and tolls
# (on foot, by vehicle, by caravan; what caravans pay shows in prices).
class TestEconomyBanksAndTolls < TestEconomyLogistics
  TestEconomyLogistics.public_instance_methods(false).grep(/\Atest_/).each { |m| undef_method(m) }

  def bs = @eco.businesses
  def full_boot = eboot(%w[example worldkit rpg resources equipment combat vehicles economy ectest])

  def say_cmd(actor, line, role = "player")
    out = []
    sess = Struct.new(:lines) do
      def send_line(l) = lines << YamiMUD::ANSI.strip(l.to_s)
      def account = nil
      def character = nil
      def gmcp(*) = nil
    end.new(out)
    # (the role reaches permission checks: a staff account of that role)
    if role != "player"
      acct = Struct.new(:role, :name) { def allowed?(cap) = YamiMUD::Permissions.allowed?(role, cap) }.new(role, "Staff")
      sess.define_singleton_method(:account) { acct }
    end
    verb, args = line.split(" ", 2)
    command = @engine.commands.lookup(verb, role)
    ctx = Commands::Context.new(engine: @engine, session: sess, actor: actor, command: command, verb: verb, args: args.to_s)
    begin
      command.handler.call(ctx)
    rescue CommandError, ValidationError => e
      out << "ERR #{e.message}"
    end
    YamiMUD::ANSI.strip(out.join("\n"))
  end

  def issued(cur) = @l.supply(cur)["issued"]

  # A bank founded at the shopfront, minded by its hired clerk.
  def open_bank(owner)
    biz = bs.create(owner, "Aria's Bank", kind: "bank")
    clerk = owner.room.actors.find { |x| x.is_a?(Mobile) }
    bs.hire_npc(biz, owner, clerk)
    [biz, clerk]
  end

  def test_a_player_bank_keeps_deposits_apart_and_pays_interest_from_its_own_money
    full_boot
    a, b = setup_people("Aria", "Bram", room: "market:shopfront")
    biz, clerk = open_bank(a)
    assert_match(/Interest: 10% a year/, say_cmd(a, "business bank interest 10"))
    say_cmd(a, "business bank deposit_fee 1")
    assert_match(/You open/, say_cmd(b, "bank open"))
    assert_match(/You deposit/, say_cmd(b, "deposit 20 gold"))
    acct = @l.account("b:pb-#{biz['id']}:#{b.id}")
    assert_equal 2_000 - 20, acct["bal"]["crowns"], "less the 1% deposit fee"
    assert_equal 20, @l.balance(bs.account(biz), "crowns"), "the fee is the bank's; the deposit isn't"
    assert_raises(ValidationError) { bs.withdraw(biz, a, "crowns", 21) } # the owners can't touch deposits
    # a year: 10% from the bank's own account, never new money
    bs.deposit(biz, a, "crowns", 500)
    before = issued("crowns")
    @now += Economy::Banking::YEAR
    @eco.accrue(acct)
    assert_equal 1_980 + 198, acct["bal"]["crowns"]
    assert_equal 520 - 198, @l.balance(bs.account(biz), "crowns")
    assert_equal before, issued("crowns"), "no money was created"
    # a bank that can't pay owes it, and pays it first next time
    bs.withdraw(biz, a, "crowns", 520 - 198)
    @now += Economy::Banking::YEAR
    @eco.accrue(acct)
    assert_equal 217, acct.dig("owed", "crowns"), "10% of 2,178 owed"
    bs.deposit(biz, a, "crowns", 1_000)
    @now += 3_600
    @eco.accrue(acct)
    assert_nil acct["owed"]
    assert_operator acct["bal"]["crowns"], :>=, 2_178 + 217
    # closed while nobody minds it (neither its clerk nor its owner)
    @world.move_actor(clerk, @world.room("market:square"))
    @world.move_actor(a, @world.room("market:square"))
    assert_match(/There is no bank here/, say_cmd(b, "withdraw 1 gold"))
    @world.move_actor(clerk, @world.room("market:shopfront"))
    assert_match(/You withdraw/, say_cmd(b, "withdraw 1 gold"))
    clean!
  end

  def worth(item) = bs.appraise(item, "crowns", item.location.room)

  def test_loans_are_secured_by_collateral_returned_when_repaid
    full_boot
    a, b = setup_people("Aria", "Bram", room: "market:shopfront")
    biz, = open_bank(a)
    bs.deposit(biz, a, "crowns", 3_000)
    assert_raises(ValidationError) { bs.offer_loan(biz, a, b, 1_000, "crowns", rate: "10", days: 7, secured: 500) } # below 100%
    out = say_cmd(a, "business lend Bram 10 gold interest 10 days 7")
    assert_match(/secured by 10 gold crowns of collateral/, out)
    lid = out[/loan (ln\w+)/, 1]
    assert_match(/Loans are secured/, say_cmd(b, "bank borrow #{lid}"), "no loan without a pledge")
    sword = thing(b)
    v = worth(sword)
    assert_operator v, :positive?
    assert_match(/needs 10 gold crowns of collateral/, say_cmd(b, "bank borrow #{lid} pledging sword")) if v < 1_000
    # the sword and money to make up the rest
    top = [1_000 - v, 0].max
    out = say_cmd(b, "bank borrow #{lid} pledging sword#{", #{top} copper" if top.positive?}")
    assert_match(/You pledge a steel sword.*and borrow 10 gold crowns/, out)
    assert_equal "escrow:store", sword.location.id, "held by the bank's escrow"
    assert_equal 10_000 + 1_000 - top, crowns(b)
    assert_raises(ValidationError) { @world.transfer(sword, b, actor: b, reason: :get) }
    clean!
    assert_empty @eco.orphaned_holds, "a live pledge isn't an orphan"
    # repaid: everything comes back
    assert_match(/You repay 11 gold crowns.*paid off/, say_cmd(b, "bank repay #{lid} 11 gold"))
    assert_equal b, sword.location, "the sword back in Bram's hands (he is at the bank)"
    assert_equal 10_000 + 1_000 - 1_100, crowns(b), "and the pledged money"
    assert_equal "repaid", bs.loans(biz)[lid]["state"]
    refute @l.exist?("e:loan:#{lid}")
    clean!
    assert_empty @eco.orphaned_holds
  end

  def test_an_unpaid_loan_is_repaid_from_deposits_or_the_bank_keeps_the_collateral
    full_boot
    a, b, c = setup_people("Aria", "Bram", "Cy", room: "market:shopfront")
    biz, = open_bank(a)
    bs.deposit(biz, a, "crowns", 3_000)
    # Bram: due, and his account at the bank covers it: the pledge comes back (to collect there)
    l1, = bs.offer_loan(biz, a, b, 500, "crowns", rate: "10", days: 2)
    bs.borrow(b, l1["id"], money: [["crowns", 500]])
    say_cmd(b, "bank open")
    say_cmd(b, "deposit 6 gold")
    @world.move_actor(b, @world.room("market:square"))
    @now += 3 * 86_400
    bs.sweep_loans!
    assert_equal "repaid", l1["state"]
    assert_equal 50, @l.balance("b:pb-#{biz['id']}:#{b.id}", "crowns")
    @world.move_actor(b, @world.room("market:shopfront"))
    before = crowns(b)
    collect(b)
    assert_equal before + 500, crowns(b), "the pledged money waited at the bank"
    # Cy: due unpaid with nothing at the bank: the bank keeps the pledge
    sword = thing(c)
    l2, = bs.offer_loan(biz, a, c, worth(sword), "crowns", rate: "20", days: 2)
    bs.borrow(c, l2["id"], goods: [sword], money: [["crowns", 100]])
    @world.move_actor(c, @world.room("market:square"))
    till = @l.balance(bs.account(biz), "crowns")
    @now += 3 * 86_400
    bs.sweep_loans!
    assert_equal "foreclosed", l2["state"]
    assert_equal bs.stock_room(biz), sword.location, "the sword is the bank's, in its stock"
    assert_equal till + 100, @l.balance(bs.account(biz), "crowns"), "and the pledged money (all of it was owed)"
    assert_equal({ "foreclosures" => 1 }, bs.record_of(c.id).slice("foreclosures"))
    assert_match(/Cy's record: 1 foreclosure/, say_cmd(a, "business lend Cy 1 gold"), "every lender sees it")
    assert(c.heard.any? { |t| t.include?("the bank kept your collateral") })
    clean!
    assert_empty @eco.orphaned_holds
  end

  def test_pledges_follow_the_rules_of_goods_and_closing_waits_for_loans
    full_boot
    a, b = setup_people("Aria", "Bram", room: "market:shopfront")
    biz, = open_bank(a)
    bs.deposit(biz, a, "crowns", 3_000)
    l, = bs.offer_loan(biz, a, b, 100, "crowns", rate: "0", days: 5)
    ring = @world.spawn("ectest:ring", into: b.room)
    @world.transfer(ring, b, actor: b, reason: :get)
    relic = @world.spawn("ectest:relic", into: b)
    assert_raises(ValidationError) { bs.borrow(b, l["id"], goods: [ring], money: [["crowns", 100]]) } # bound
    assert_raises(ValidationError) { bs.borrow(b, l["id"], goods: [relic], money: [["crowns", 100]]) } # no trade
    assert_raises(ValidationError) { bs.borrow(b, l["id"], money: [["credits", 100]]) } # the loan's currency
    assert_raises(ValidationError) { bs.borrow(b, l["id"], money: [["crowns", 99]]) } # not enough
    assert_equal "offered", l["state"], "nothing happened"
    sword = thing(b)
    bs.borrow(b, l["id"], goods: [sword], money: [["crowns", 100]])
    assert_raises(ValidationError) { bs.close(biz, a) }
    bs.forgive(biz, a, l["id"])
    assert_equal "forgiven", l["state"]
    assert_equal b, sword.location, "forgiven: the pledge goes back"
    bs.close(biz, a)
    clean!
    assert_empty @eco.orphaned_holds
  end

  def test_a_bank_sold_keeps_its_depositors
    full_boot
    a, b, c = setup_people("Aria", "Bram", "Cy", room: "market:shopfront")
    biz, = open_bank(a)
    say_cmd(b, "bank open")
    say_cmd(b, "deposit 5 gold")
    bs.offer_for_sale(biz, a, 1_000, "crowns")
    bs.buy(biz, c)
    assert_equal 500, @l.balance("b:pb-#{biz['id']}:#{b.id}", "crowns")
    assert_match(/You withdraw/, say_cmd(b, "withdraw 2 gold"))
    assert_raises(ValidationError) { bs.set_bank_terms(biz, a, { "interest" => "5" }) } # no longer hers
    bs.set_bank_terms(biz, c, { "interest" => "5" })
    clean!
  end

  def jeep_for(owner)
    j = @world.spawn("motorpool:jeep", into: owner.room)
    @engine.vehicles.prepare(j)
    @engine.vehicles.set_owner(j, owner)
    j
  end

  # A vehicle secures a loan under a lien: still used, but it can't change hands.
  def test_a_vehicle_secures_a_loan_under_a_lien
    full_boot
    a, b, c = setup_people("Aria", "Bram", "Cy", room: "market:shopfront")
    biz, = open_bank(a)
    bs.deposit(biz, a, "crowns", 3_000)
    vs = @engine.vehicles
    jeep = jeep_for(b)
    l, = bs.offer_loan(biz, a, b, 1_000, "crowns", rate: "10", days: 7)
    # refused inside its unit (the bank's account frozen): no lien is left behind
    @l.freeze!(bs.account(biz), by: "staff", reason: "audit")
    assert_raises(ValidationError) { bs.borrow(b, l["id"], vehicles: [jeep]) }
    assert_nil vs.lien(jeep)
    assert_equal "offered", l["state"]
    @l.unfreeze!(bs.account(biz))
    out = say_cmd(b, "bank borrow #{l['id']} pledging vehicle jeep")
    assert_match(/You pledge an olive jeep \(vehicle\) \(12 gold crowns, 5 silver pennies\) and borrow 10 gold crowns/i, out)
    assert_equal jeep.room, b.room, "it stays where it is, Bram's to use"
    assert vs.owner?(b, jeep)
    assert vs.allowed?(b, jeep, "drive")
    assert_raises(ValidationError) { vs.transfer(jeep, b, c) }
    assert_raises(ValidationError) { vs.set_owner(jeep, c) }
    assert_raises(ValidationError) { vs.share(jeep, b, c, "all", co_owner: true) }
    tr = @eco.trades
    tr.invite(b, c)
    tr.invite(c, b)
    assert_raises(ValidationError) { tr.offer_vehicle(b, jeep) }
    tr.cancel(tr.of(b), "test", by: b)
    clean!
    assert_empty @eco.orphaned_holds
    bs.repay(b, l["id"], 1_100)
    assert_nil vs.lien(jeep), "repaid: the lien is lifted"
    vs.transfer(jeep, b, c)
    assert vs.owner?(c, jeep)
    clean!
  end

  # Foreclosed: the pledged vehicle and business become the bank's (its largest owner's).
  def test_a_foreclosure_takes_pledged_vehicles_and_businesses
    full_boot
    a, b = setup_people("Aria", "Bram", room: "market:shopfront")
    biz, = open_bank(a)
    bs.deposit(biz, a, "crowns", 5_000)
    vs = @engine.vehicles
    jeep = jeep_for(b)
    @world.move_actor(b, @world.room("market:granary"))
    @world.room("market:granary").set_flag("premises")
    shop = bs.create(b, "Bram's Goods")
    bs.deposit(shop, b, "crowns", 800)
    @world.move_actor(b, @world.room("market:shopfront"))
    assert_equal 800, bs.business_worth(shop, "crowns", b.room)
    l, = bs.offer_loan(biz, a, b, 2_000, "crowns", rate: "10", days: 2)
    assert_raises(ValidationError) { bs.borrow(b, l["id"], businesses: [biz]) } # (not the bank itself; not his)
    bs.borrow(b, l["id"], vehicles: [jeep], businesses: [shop])
    assert_equal({ "ref" => "loan:#{l['id']}", "for" => "loan #{l['id']} from Aria's Bank" }, shop["lien"])
    # while pledged, the business can't be sold, given, re-shared or closed
    assert_raises(ValidationError) { bs.offer_for_sale(shop, b, 100, "crowns") }
    assert_raises(ValidationError) { bs.transfer!(shop, b, a) }
    assert_raises(ValidationError) { bs.set_owner_share(shop, b, a, 10) }
    assert_raises(ValidationError) { bs.close(shop, b) }
    tr = @eco.trades
    tr.invite(b, a)
    tr.invite(a, b)
    assert_raises(ValidationError) { tr.offer_business(b, shop) }
    tr.cancel(tr.of(b), "test", by: b)
    bs.deposit(shop, b, "crowns", 100) # (it keeps trading)
    # unpaid when due: both are the bank's now
    @eco.pay(from: b, to: a, cur: "crowns", amount: crowns(b))
    @now += 3 * 86_400
    bs.sweep_loans!
    assert_equal "foreclosed", l["state"]
    assert vs.owner?(a, jeep), "the jeep is Aria's (the bank's largest owner)"
    assert_nil vs.lien(jeep)
    assert_equal({ a.id => 100 }, shop["owners"], "so is Bram's Goods, with its account")
    assert_nil shop["lien"]
    assert_equal 900, @l.balance(bs.account(shop), "crowns")
    assert_equal 1, bs.record_of(b.id)["foreclosures"]
    assert_includes l["seized"], jeep.name
    assert_includes l["seized"], "Bram's Goods"
    clean!
    assert_empty @eco.orphaned_holds
  end

  # The audit finds a lien left behind by a loan that is over.
  def test_the_audit_reports_a_lien_without_a_loan
    full_boot
    b, = setup_people("Bram", room: "market:shopfront")
    jeep = jeep_for(b)
    @engine.vehicles.set_lien(jeep, "loan:ln999", "loan ln999 from nowhere")
    assert(@eco.orphaned_holds.any? { |x| x.include?("pledged for loan:ln999, which is over") })
  end

  # -- tolls ------------------------------------------------------------------------------------------

  def test_the_lane_toll_is_paid_on_foot_and_turns_back_who_cant
    full_boot
    a, b, c = setup_people("Aria", "Bram", "Cy", crowns: 0)
    @eco.issue(to: a, cur: "crowns", amount: 50, source: "test")
    tre = @eco.treasury!(@eco.treasury_id("harbor"))
    t0 = @l.balance(tre, "crowns")
    say_cmd(a, "go down")
    assert_equal "market:harbor", a.room.id
    assert_equal 48, crowns(a)
    assert_equal t0 + 2, @l.balance(tre, "crowns"), "into the harbour's treasury"
    assert(a.heard.any? { |t| t.include?("You pay 2 copper bits at The harbour lane toll") })
    say_cmd(a, "go up")
    assert_equal 48, crowns(a), "only going down"
    out = say_cmd(b, "go down")
    assert_match(/charges 2 copper bits; you have nothing|charges 2 copper bits/, out)
    assert_equal "market:square", b.room.id, "turned back"
    c.set_flag("harbor_pass")
    say_cmd(c, "go down")
    assert_equal "market:harbor", c.room.id, "couriers pass free"
    npc = @world.spawn("market:farmer", into: @world.room("market:square"))
    @engine.events.publish(:before_move, actor: npc, from: npc.room, to: @world.room("market:harbor"), exit: npc.room.get_exit("down")).then { |e| refute e.cancelled? }
    clean!
  end

  # Fleeing (or pursuing) doesn't ask the gate first: charged on arrival, or slipping through unpaid, announced.
  def test_a_toll_is_charged_on_arrival_when_a_move_skips_the_gate
    full_boot
    a, b = setup_people("Aria", "Bram", crowns: 0)
    @eco.issue(to: a, cur: "crowns", amount: 10, source: "test")
    tre = @eco.treasury!(@eco.treasury_id("harbor"))
    t0 = @l.balance(tre, "crowns")
    evaded = []
    @engine.events.subscribe(:economy_toll_evaded, owner: :test) { |e| evaded << e }
    @engine.combat.move_combatant(a, @world.room("market:harbor"), direction: "down")
    assert_equal 8, crowns(a), "charged on arrival"
    assert_equal t0 + 2, @l.balance(tre, "crowns")
    @engine.combat.move_combatant(b, @world.room("market:harbor"), direction: "down")
    assert_equal "market:harbor", b.room.id, "a fleeing player isn't stopped"
    assert_equal 1, evaded.size, "but slipping past unpaid is announced"
    assert(b.heard.any? { |t| t.include?("slip past") })
    # walking through the gate pays once, not again on arrival
    @world.move_actor(a, @world.room("market:square"))
    say_cmd(a, "go down")
    assert_equal 6, crowns(a)
    assert_empty @eco.tolls.paid_moves, "nothing left behind"
    clean!
  end

  def test_tolls_by_vehicle_are_paid_by_the_driver
    full_boot
    a, = setup_people("Aria", crowns: 0)
    @eco.issue(to: a, cur: "crowns", amount: 1, source: "test")
    jeep = @world.spawn("motorpool:jeep", into: @world.room("market:square"))
    @engine.vehicles.prepare(jeep)
    @engine.vehicles.set_owner(jeep, a)
    plan = Struct.new(:from, :to, :exit).new(@world.room("market:square"), @world.room("market:harbor"), @world.room("market:square").get_exit("down"))
    e = @engine.events.publish(:vehicle_departing, vehicle: jeep, plan: plan, by: a)
    assert e.cancelled?
    assert_match(/charges 2 copper bits/, e.cancel_reason)
    @eco.issue(to: a, cur: "crowns", amount: 5, source: "test")
    e = @engine.events.publish(:vehicle_departing, vehicle: jeep, plan: plan, by: a)
    refute e.cancelled?
    assert_equal 4, crowns(a), "once for the jeep"
    clean!
  end

  def test_caravans_pay_tolls_and_shops_ask_at_least_what_goods_cost_to_bring
    full_boot
    tre = @eco.treasury!(@eco.treasury_id("harbor"))
    t0 = @l.balance(tre, "crowns")
    stall = shop("market:stall")
    st = @gp.economy.state(stall)
    st["stock"]["market:fish"] = 0
    till_to = till("market:stall")
    lg.tick!
    trip = lg.caravans["fish_cart"]["trips"].first or flunk "a caravan set out"
    n = trip["goods"]["market:fish"]
    assert_equal t0 + 2, @l.balance(tre, "crowns"), "the lane toll, from the grocer's till"
    unit = @eco.unit_price(shop("market:fish"), @world.room("market:harbor"), nil, proto: @world.prototype("market:fish"), side: :buy).first
    paid = till_to - till("market:stall")
    assert_equal (unit * 110 / 100.0).ceil * n + 3 + 2, paid, "the fish, the margin, the trip, the toll"
    assert_equal ((Rational((unit * 110 / 100.0).ceil * n + 5, n)).ceil), trip["landed"]["market:fish"]
    @now += 601
    lg.tick!
    assert_equal trip["landed"]["market:fish"], st["landed"]["market:fish"]
    a, = setup_people("Aria", room: "market:stall")
    o = @c.offers(stall, a).find { |x| x.proto.id == "market:fish" }
    assert_operator o.price, :>=, st["landed"]["market:fish"], "never below what it cost to bring"
    clean!
  end

  # (a regression) A caravan with nothing to carry spends nothing.
  def test_a_caravan_with_nothing_to_carry_costs_nothing
    full_boot
    @gp.economy.state(shop("market:fish"))["stock"]["market:fish"] = 0
    till_to = till("market:stall")
    lg.tick!
    assert_empty lg.caravans["fish_cart"]["trips"]
    assert_equal till_to, till("market:stall")
    clean!
  end
end
