# frozen_string_literal: true

require "test_helper"
require_relative "test_economy_logistics"

# Player businesses close (by an owner, or by themselves when they stop
# paying their way) and are sold by a standing offer a buyer takes at the
# premises.
class TestEconomyBusinessLifecycle < TestEconomyLogistics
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

  def audit_clean!
    clean!
    assert_empty @eco.orphaned_holds
    @eco.vault.records.each { |id, r| assert @world.find(id), "escrowed #{id} (#{r['ref']}) exists" }
  end

  def test_closing_shares_out_the_money_and_hands_over_everything
    full_boot
    a, d, c = setup_people("Aria", "Dee", "Cy", room: "market:shopfront")
    biz = bs.create(a, "Aria's Auctions", kind: "auction_house")
    bs.set_owner_share(biz, a, d, 40)
    bs.deposit(biz, a, "crowns", 1_000)
    clerk = a.room.actors.find { |x| x.is_a?(Mobile) }
    bs.hire_npc(biz, a, clerk, wage: 5)
    swords = Array.new(2) { thing(a) }
    swords.each { |s| bs.stock(biz, a, s, 100) }
    # a facility at work, flour in the stock for it
    3.times { bs.stock(biz, a, @world.spawn("market:flour", into: a)) }
    biz["facilities"] = { "1" => { "recipe" => "bake_bread", "every" => 600, "count" => 1 } }
    f = prod.of_businesses.first
    only(f.id)
    prod.tick!
    assert prod.st(f)["job"], "baking"
    # its auction house has a listing with a bid
    biz["market"] = { "commission" => "10" }
    m = mk.market("biz-#{biz['id']}")
    l = mk.auction(c, m, thing(c), start: 50, cur: "crowns", hours: 5)
    mk.bid(d, l["id"], 60)
    # goods in a warehouse, stored for the business
    @world.move_actor(a, @world.room("market:warehouse"))
    w = lg.warehouse_here!(a)
    crate = thing(a)
    lg.store(a, w, crate, business: biz["name"])
    @now += 86_400 * 2
    @world.move_actor(a, @world.room("market:shopfront"))

    assert_match(/at least 51%/, say_cmd(d, "business close confirm"), "a 40% owner can't")
    preview = say_cmd(a, "business close")
    assert_match(/for good/, preview)
    assert_match(/auction/, preview)
    assert bs.get(biz["id"]), "nothing happens before 'confirm'"
    before = [crowns(a), crowns(d)]
    out = say_cmd(a, "business close confirm")
    assert_match(/is closed/, out)
    assert_nil bs.get(biz["id"])
    refute @l.exist?(bs.account(biz)), "its account is closed"
    assert_nil @c.stockroom(bs.storefront(biz), create: false), "its stockroom is gone"
    refute @l.owned_by("business:#{biz['id']}").any?
    fee = 2 # a crown a day for two days, from the account
    left = 1_000 - fee
    rest = left - (left * 60 / 100) - (left * 40 / 100) # (the rounding remainder goes to whoever closes it)
    assert_equal before[0] + (left * 60 / 100) + rest, crowns(a)
    assert_equal before[1] + (left * 40 / 100) + 60, crowns(d), "her share, and her bid back (she is in the game)"
    assert(swords.all? { |s| s.location.equal?(a) }, "the stock into her hands: she is there")
    assert(prod.of_businesses.none?, "no facility")
    refute prod.state.key?(f.id)
    assert_equal 3, a.items.select { |i| i.proto_id == "market:flour" }.sum { |i| Gear::ItemData.qty(i) }, "the baking stopped; the flour is back"
    refute mk.listings.key?(l["id"]), "the auction is cancelled"
    @world.move_actor(c, @world.room("market:shopfront"))
    collect(c)
    collect(d)
    assert_equal 10_000 + (1_000 - fee) * 40 / 100, crowns(d), "Dee's bid came back"
    @world.move_actor(a, @world.room("market:warehouse"))
    collect(a)
    assert_equal a, crate.location, "the stored goods wait at the warehouse"
    audit_clean!
  end

  def test_closing_waits_for_shipments_it_carries
    full_boot
    a, s = setup_people("Aria", "Sam", room: "market:warehouse")
    @world.move_actor(a, @world.room("market:shopfront"))
    biz = bs.create(a, "Aria's Haulage", kind: "transport")
    @world.move_actor(a, @world.room("market:warehouse"))
    sh = lg.post(s, goods: [[thing(s), nil]], dest: @world.room("market:square"), fee: 30, cur: "crowns", hours: 2)
    lg.accept(a, sh["id"], business: biz["name"])
    assert_raises(ValidationError) { bs.close(biz, a) }
    lg.load(a, sh["id"])
    @world.move_actor(a, @world.room("market:square"))
    lg.deliver(a, sh["id"])
    assert_equal 30, @l.balance(bs.account(biz), "crowns")
    bs.close(biz, a)
    assert_equal 10_000 - 500 + 30, crowns(a), "(less the founding fee)"
    audit_clean!
  end

  def test_a_standing_offer_sells_the_business_to_a_buyer_at_the_premises
    full_boot
    a, b, c = setup_people("Aria", "Bram", "Cy", room: "market:shopfront")
    biz = bs.create(a, "Aria's Goods")
    bs.deposit(biz, a, "crowns", 300)
    bs.stock(biz, a, (sword = thing(a)), 100)
    assert_match(/for sale for 20 gold crowns/, say_cmd(a, "business sell 20 gold"))
    @world.move_actor(a, @world.room("market:bank")) # the seller needn't be there
    @world.move_actor(b, @world.room("market:square"))
    assert_match(/Aria's Goods.*20 gold crowns/, say_cmd(b, "business forsale"))
    assert_match(/Go to Aria's Goods/, say_cmd(b, "business buy Aria's Goods"))
    @world.move_actor(b, @world.room("market:shopfront"))
    seller_before = crowns(a)
    assert_match(/You buy Aria's Goods/, say_cmd(b, "business buy Aria's Goods"))
    assert_equal({ b.id => 100 }, biz["owners"])
    assert_equal seller_before + 2_000, crowns(a)
    assert_equal 10_000 - 2_000, crowns(b)
    assert_equal 300, @l.balance(bs.account(biz), "crowns"), "the account comes with it"
    assert_includes bs.inventory(biz), sword
    assert_nil biz["sale"]
    assert_match(/isn't for sale/, say_cmd(c, "business buy Aria's Goods"))
    # a private offer, and one gone stale when the ownership changed
    bs.offer_for_sale(biz, b, 500, "crowns", to: c)
    assert_raises(ValidationError) { bs.buy(biz, a) }
    bs.set_owner_share(biz, b, a, 10)
    assert_nil biz["sale"], "a change of ownership withdraws the offer"
    assert_raises(ValidationError) { bs.offer_for_sale(biz, b, 500, "crowns") } # only a sole owner sells this way
    audit_clean!
  end

  def test_a_business_that_stops_paying_closes_by_itself
    full_boot
    a, = setup_people("Aria", room: "market:shopfront")
    base = bs.settings
    bs.define_singleton_method(:settings) { base.merge("close_unpaid" => 2) }
    biz = bs.create(a, "Aria's Goods")
    bs.deposit(biz, a, "crowns", 25) # one period's upkeep (20)
    bs.stock(biz, a, (sword = thing(a)), 100)
    @world.move_actor(a, @world.room("market:square"))
    2.times do # the first is paid, the second isn't
      @now += 86_401
      bs.payroll!
    end
    assert bs.get(biz["id"]), "one unpaid period so far"
    assert_equal 1, biz["unpaid"]
    @now += 86_401
    bs.payroll!
    assert_nil bs.get(biz["id"]), "closed after two in a row"
    assert_equal 10_000 - 500 - 25 + 5, crowns(a), "what was left came back"
    @world.move_actor(a, @world.room("market:shopfront"))
    collect(a)
    assert_equal a, sword.location
    audit_clean!
  end

  def test_an_auction_house_that_stops_auctioning_returns_goods_and_bids
    full_boot
    a, b, c = setup_people("Aria", "Bram", "Cy", room: "market:shopfront")
    biz = bs.create(a, "Aria's Auctions", kind: "auction_house")
    biz["market"] = { "commission" => "10" }
    l = mk.auction(b, mk.market("biz-#{biz['id']}"), (lot = thing(b)), start: 50, cur: "crowns", hours: 5)
    mk.bid(c, l["id"], 70)
    say_cmd(a, "business auction off")
    refute mk.listings.key?(l["id"])
    collect(b)
    collect(c)
    assert_equal b, lot.location
    assert_equal 10_000, crowns(c)
    audit_clean!
  end
end
