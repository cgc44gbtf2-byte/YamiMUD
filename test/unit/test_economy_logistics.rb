# frozen_string_literal: true

require "test_helper"
require_relative "test_economy_services"

# 0.20.0 economy, stage 4: production facilities, warehouses, freight,
# trade routes, client protocols, staff investigations, the Studio's
# definitions apart from money, and a randomized whole-economy run with a
# restart at the end.
class TestEconomyLogistics < TestEconomyServices
  TestEconomyServices.public_instance_methods(false).grep(/\Atest_/).each { |m| undef_method(m) }

  def prod = @eco.production
  def lg = @eco.logistics
  def fac(id) = prod.get(id)
  def stock(key, proto) = @gp.economy.stock(shop(key), proto)

  # Runs the economy's clocks forward: production, crafting jobs, logistics
  # (and the timeline vehicle construction runs on).
  def advance_time(seconds, step: 60)
    (seconds / step).times do
      @now += step
      @sched += step
      cb = @engine.combat
      t_end = @t + step
      while (n = cb.timeline.next_at) && n <= t_end
        @t = n
        cb.run_timeline(@t)
      end
      @t = t_end # (the RPG and vehicle clocks follow @t)
      @engine.scheduler.run_due
    end
  end

  # Only these facilities run (the others' next run is far off).
  def only(*ids)
    prod.all.each { |f| prod.state[f.id] = { "last" => ids.include?(f.id) ? 0 : 10**12, "runs" => 0, "made" => 0, "skipped" => 0, "next" => 0 } }
  end

  # A distinct item (not stackable).
  def thing(actor) = @world.spawn("armory:steel_sword", into: actor)

  def till(key)
    @eco.merchant_account(shop(key))
    @l.balance("m:#{key}", "crowns")
  end

  # -- production -------------------------------------------------------------------------------------

  def test_a_farm_extracts_within_the_regions_harvest_into_the_granary
    eboot
    only("wheat_farm")
    before = stock("market:granary", "market:wheat")
    advance_time(1_260)
    s = prod.status(fac("wheat_farm"))
    assert_operator s["made"], :>=, 10
    assert_equal before + s["made"], stock("market:granary", "market:wheat")
    refute_empty prod.status(fac("wheat_farm"))["log"].map(&:last).grep(/made 5 x a sheaf of wheat/), "a real crafting job's output"
    # worked too hard, the fields run out for a while: 60 an hour
    f = fac("wheat_farm")
    20.times { prod.state[f.id]["last"] = 0; prod.tick!; advance_time(30, step: 30) }
    assert_match(/exhausted/, prod.status(f)["why"].to_s)
  end

  def test_the_mill_takes_wheat_from_the_granary_pays_its_costs_and_makes_flour
    eboot
    gran = shop("market:granary")
    only("mill")
    before_till = till("market:granary")
    flour = stock("market:granary", "market:flour")
    wheat = stock("market:granary", "market:wheat")
    f = fac("mill")
    prod.tick!
    assert prod.status(f)["busy"], "a real crafting job: #{prod.status(f)['why']}"
    reserved = prod.stored(f).select { |i| Gear::ItemData.reserved(i) }
    refute_empty reserved, "its wheat is reserved while it works"
    advance_time(60)
    assert_equal flour + 2, stock("market:granary", "market:flour")
    assert_equal wheat - 4, @gp.economy.stock(gran, "market:wheat")
    assert_equal before_till - 2, till("market:granary"), "2 copper bits a run"
    clean!
  end

  def test_no_operator_no_money_or_a_full_storeroom_means_no_run
    eboot
    only("mill")
    till("market:granary")
    f = fac("mill")
    miller = @world.room("market:mill").actors.find { |a| a.is_a?(Mobile) }
    @world.move_actor(miller, @world.room("market:square"))
    prod.tick!
    assert_match(/nobody/, prod.status(f)["why"])
    @world.move_actor(miller, @world.room("market:mill"))
    @eco.destroy(from: "m:market:granary", cur: "crowns", amount: @l.balance("m:market:granary", "crowns"), sink: "test")
    prod.state[f.id]["last"] = 0
    prod.tick!
    assert_match(/running costs/, prod.status(f)["why"])
    @eco.issue(to: "m:market:granary", cur: "crowns", amount: 100, source: "test")
    room = prod.storage_room(f)
    @world.spawn("market:flour", into: room) { |i| Gear::ItemData.change(i) { |g| g["n"] = 100 } }
    prod.state[f.id]["last"] = 0
    prod.tick!
    assert_match(/full/, prod.status(f)["why"])
  end

  def test_a_business_runs_its_own_facility_with_a_hired_npc
    eboot
    a, = setup_people("Aria", room: "market:shopfront")
    bs = @eco.businesses
    b = bs.create(a, "Aria's Bakery", kind: "factory")
    clerk = a.room.actors.find { |x| x.is_a?(Mobile) }
    bs.hire_npc(b, a, clerk)
    3.times { bs.stock(b, a, @world.spawn("market:flour", into: a)) }
    b["facilities"] = { "1" => { "recipe" => "bake_bread", "every" => 600, "count" => 1 } }
    f = prod.of_businesses.first
    only(f.id)
    prod.tick!
    advance_time(60)
    loaves = bs.inventory(b).select { |i| i.proto_id == "market:loaf" }
    assert_equal 3, loaves.sum { |i| Gear::ItemData.qty(i) }, "baked into its own stock"
    assert_equal 2, bs.inventory(b).count { |i| i.proto_id == "market:flour" }
  end

  def test_a_facility_builds_a_vehicle_from_a_blueprint
    eboot(%w[example worldkit rpg resources equipment combat vehicles economy ectest])
    room = @world.room("motorpool:mechbay") || skip("no mech bay in this world")
    pack_room = room.id
    defs = { "production_facility" => { "mech_line" => { "room" => pack_room, "operator" => "market:clerk", "blueprint" => "scout_mech", "every" => 60 } } }
    @world.geography.records.merge!(defs)
    @eco.definitions_changed!
    clerk = @world.spawn("market:clerk", into: room)
    f = prod.get("mech_line") or flunk "facility defined"
    only(f.id)
    2.times { @world.spawn("armory:iron_ingot", into: prod.storage_room(f)) }
    prod.tick!
    assert prod.status(f)["busy"], prod.status(f)["why"]
    advance_time(120, step: 10)
    assert_equal 1, prod.status(f)["made"]
    assert(room.contents.any? { |e| e.is_a?(Vehicle) && e.proto_id == "motorpool:mech_frame" })
    _ = clerk
  end

  # -- warehouses ---------------------------------------------------------------------------------------

  def test_warehouses_keep_goods_safe_and_charge_by_the_day
    eboot
    a, b = setup_people("Aria", "Bram", room: "market:warehouse")
    w = lg.warehouse_here!(a)
    gem = gem_for(a)
    lg.store(a, w, gem)
    assert_equal "escrow:store", gem.location.id
    assert_raises(ValidationError) { lg.take(b, w, gem) } # not his
    @now += 3 * 86_400 + 1
    got, fee = lg.take(a, w, gem)
    assert_equal gem, got
    assert_equal 4, fee, "a crown bit a unit a day, four days begun"
    assert_equal 4, @l.balance("t:harbor", "crowns")
    clean!
  end

  # -- freight ------------------------------------------------------------------------------------------

  def test_freight_from_a_warehouse_into_a_vehicle_to_a_warehouse
    eboot(%w[example worldkit rpg resources equipment combat vehicles economy ectest])
    a, b = setup_people("Aria", "Bram", room: "market:warehouse")
    w = lg.warehouse_here!(a)
    gems = Array.new(3) { thing(a) }
    gems.each { |g| lg.store(a, w, g) }
    sh = lg.post(a, goods: gems.map { |g| [g, nil] }, dest: @world.room("market:warehouse").then { @world.room("market:square") }, fee: 300, cur: "crowns", deposit: 200, hours: 3, insure: 2_000)
    assert_equal 100, sh["premium"], "5% of the declared value"
    assert_equal 100, @l.balance("t:crown", "crowns")
    lg.accept(b, sh["id"])
    jeep = @world.spawn("motorpool:jeep", into: b.room)
    @engine.vehicles.set_owner(jeep, b)
    lg.load(b, sh["id"], vehicle: jeep)
    assert(gems.all? { |g| g.location.equal?(jeep) }, "in the jeep's hold")
    assert_equal "transit", sh["state"]
    assert_match(/aboard/, lg.whereabouts(sh)[0])
    @world.move_actor(b, @world.room("market:square"))
    assert_raises(ValidationError) { lg.deliver(b, sh["id"]) } # the jeep is still at the warehouse
    @world.move_actor(jeep, @world.room("market:square")) if @world.respond_to?(:move_actor)
    jeep.move_to(@world.room("market:square")) unless jeep.room.id == "market:square"
    lg.deliver(b, sh["id"])
    assert_equal 10_300, crowns(b)
    assert_empty collect(a), "collected where it was delivered"
    @world.move_actor(a, @world.room("market:square"))
    collect(a)
    assert(gems.all? { |g| g.location.equal?(a) })
    clean!
  end

  def test_late_shipments_come_back_and_destroyed_ones_are_insured
    eboot
    a, b = setup_people("Aria", "Bram", room: "market:warehouse")
    @eco.issue(to: "t:crown", cur: "crowns", amount: 5_000, source: "test") if @eco.treasury!("t:crown")
    gem = thing(a)
    sh = lg.post(a, goods: [[gem, nil]], dest: @world.room("market:square"), fee: 300, cur: "crowns", deposit: 200, hours: 1)
    lg.accept(b, sh["id"])
    lg.load(b, sh["id"])
    @now += 3_601
    lg.sweep!
    assert_equal "failed", sh["state"]
    collect(a) # (back at the warehouse, where it started)
    assert_equal a, gem.location, "the goods come back"
    assert_equal 10_000 + 200, crowns(a), "fee refunded, deposit forfeited to her"

    g2 = thing(a)
    sh2 = lg.post(a, goods: [[g2, nil]], dest: @world.room("market:square"), fee: 100, cur: "crowns", deposit: 50, hours: 5, insure: 1_000)
    lg.accept(b, sh2["id"])
    lg.load(b, sh2["id"])
    @world.destroy(g2) # the cart went into the river
    lg.sweep!
    assert_equal "lost", sh2["state"]
    collect(a)
    assert_equal 10_200 - 50 + 1_000 + 50, crowns(a), "premium paid; insurance and deposit received"
    clean!
  end

  def test_stolen_goods_are_lost_unless_the_game_recovers_them
    eboot
    a, b, c = setup_people("Aria", "Bram", "Cy", room: "market:warehouse")
    gem = thing(a)
    sh = lg.post(a, goods: [[gem, nil]], dest: @world.room("market:square"), fee: 100, cur: "crowns", hours: 1)
    lg.accept(b, sh["id"])
    lg.load(b, sh["id"])
    assert_raises(ValidationError) { @world.transfer(gem, c, actor: b, reason: :give) } # bound to the carrier
    gem.move_to(c) # a thief takes it anyway
    @eco.define_singleton_method(:policy) { |k| k.to_s == "logistics" ? YamiMUD::Economy::DEFAULT_POLICY["logistics"].merge("recover_goods" => false) : defs.policy[k.to_s] }
    @now += 3_601
    lg.sweep!
    assert_equal "lost", sh["state"]
    assert_equal c, gem.location, "not recovered"
  end

  def test_a_transport_company_is_paid_into_its_account
    eboot
    a, b = setup_people("Aria", "Bram", room: "market:shopfront")
    biz = @eco.businesses.create(b, "Bram's Carts", kind: "transport")
    @world.move_actor(a, @world.room("market:warehouse"))
    @world.move_actor(b, @world.room("market:warehouse"))
    sh = lg.post(a, goods: [[gem_for(a), nil]], dest: @world.room("market:square"), fee: 250, cur: "crowns", hours: 2)
    lg.accept(b, sh["id"], business: "Bram's Carts")
    lg.load(b, sh["id"])
    @world.move_actor(b, @world.room("market:square"))
    lg.deliver(b, sh["id"])
    assert_equal 250, @l.balance(@eco.businesses.account(biz), "crowns")
  end

  # -- trade routes -------------------------------------------------------------------------------------

  def test_the_fish_cart_moves_stock_and_money_between_shops
    eboot
    fish_from = stock("market:fish", "market:fish")
    to_before = stock("market:stall", "market:fish")
    till_from = till("market:fish")
    till_to = till("market:stall")
    lg.tick!
    trip = lg.caravans["fish_cart"]["trips"].first or flunk "a caravan departed"
    n = trip["goods"]["market:fish"]
    assert_operator n, :<=, 10
    assert_equal fish_from - n, stock("market:fish", "market:fish")
    assert_operator @l.balance("m:market:fish", "crowns"), :>, till_from, "the harbour is paid"
    assert_operator @l.balance("m:market:stall", "crowns"), :<, till_to, "by the grocer (and the trip's cost)"
    @now += 601
    lg.tick!
    assert_empty lg.caravans["fish_cart"]["trips"]
    assert_equal [to_before + n, @gp.economy.max_stock(shop("market:stall"), "market:fish")].min, stock("market:stall", "market:fish")
    clean!
  end

  # -- protocols ----------------------------------------------------------------------------------------

  def gmcp_of(char)
    sent = []
    sess = Object.new
    sess.define_singleton_method(:gmcp) { |pkg, data| sent << [pkg, data] }
    sess.define_singleton_method(:closed?) { false }
    char.define_singleton_method(:session) { sess }
    sent
  end

  def test_client_protocols_give_each_player_only_their_own_finances
    eboot
    a, b, c = setup_people("Aria", "Bram", "Cy", room: "market:shopfront")
    ga = gmcp_of(a)
    gb = gmcp_of(b)
    gc = gmcp_of(c)
    tr = @eco.trades
    tr.invite(a, b)
    tr.invite(b, a)
    tr.offer_money(a, "credits", 500)
    trade_b = gb.select { |p, _| p == "Economy.Trade" }.last[1]
    assert_equal "Aria", trade_b["with"]
    assert_equal "5.00 credits", trade_b["theirs"].first["text"]
    assert_empty gc.select { |p, _| p == "Economy.Trade" }, "Cy sees nothing of it"
    tr.cancel(tr.of(a), "x")
    biz = @eco.businesses.create(a, "Aria's Goods")
    @eco.businesses.deposit(biz, a, "crowns", 100)
    assert @eco.businesses.payload(biz, a).key?("balances")
    refute @eco.businesses.payload(biz, c).key?("balances"), "a stranger sees no accounts"
    @world.move_actor(a, @world.room("market:square"))
    @world.move_actor(c, @world.room("market:square"))
    pv = mk.sell(a, mk.market("square"), gem_for(a), price: 10, to: b, cur: "crowns")
    refute(mk.payload(mk.search(c), c)["listings"].any? { |l| l["id"] == pv["id"] }, "private offers stay private")
    @eco.flush_protocols
    @eco.changed_wallets << a
    @eco.flush_protocols
    assert(ga.any? { |p, _| p == "Char.Wallet" })
    refute(gc.any? { |p, d| p == "Char.Wallet" && d.to_s.include?("Aria") })
  end

  # -- staff investigations -----------------------------------------------------------------------------

  def test_staff_find_anomalies_duplicates_and_reconcile
    eboot
    a, b = setup_people("Aria", "Bram")
    @eco.pay(from: a, to: b, cur: "crowns", amount: 9_000)
    assert(Economy::Audit.anomalies(@eco, hours: 1, threshold: 5_000).any? { |l| l.include?("large") })
    out = Economy::Audit.reconcile(@eco)
    assert_empty out[:problems]
    gem = gem_for(a)
    @engine.store.write_json(PlayerStore.path_for("Ghost"), { "format" => 1, "character" => { "name" => "Ghost", "contents" => [{ "id" => gem.id, "proto_id" => "ectest:gem" }] } })
    assert(Economy::Audit.duplicates(@eco).any? { |l| l.start_with?(gem.id) }, "an item both here and in a saved player")
  end

  # -- definitions are not money ------------------------------------------------------------------------

  def test_publishing_and_rolling_back_definitions_never_touches_balances
    eboot
    a, b = setup_people("Aria", "Bram", room: "market:stall")
    s = shop("stall")
    @c.buy(a, s, offer(s, a, "market:loaf"), 4)
    balances = -> { [crowns(a), crowns(b), @l.balance("t:crown", "crowns"), @l.supply("crowns")] }
    before = balances.()
    ws = @engine.workspace
    ws.start_geo(by: "staff")
    ws.geo_draft.geo.records["tax_policy"] = { "market_tax" => { "rate" => "50" } }
    n = ws.publish_geo(by: "staff")
    assert_equal "50", @eco.defs.tax("market_tax")["rate"]
    assert_equal before, balances.(), "publishing changes rates, not money"
    @c.buy(b, s, offer(s, b, "market:loaf"), 1)
    after = balances.()
    rev = n.is_a?(Integer) ? n - 1 : ws.revisions("geography").size - 2
    ws.rollback_geo(rev, by: "staff", force: true)
    assert_equal "5", @eco.defs.tax("market_tax")["rate"]
    assert_equal after, balances.(), "rolling back changes rates, not money: Bram's purchase stands"
    clean!
  end

  # -- the whole economy, randomized, and a restart -------------------------------------------------------

  def test_whole_economy_fuzz_and_restart_equivalence
    eboot
    rng = Random.new(Integer(ENV.fetch("FUZZ_SEED", "20261212")))
    people = setup_people("Ana", "Ben", "Cy", "Dee", room: "market:warehouse", crowns: 50_000, credits: 50_000)
    rooms = %w[market:warehouse market:square market:stall market:harbor market:granary market:pawnshop]
    ok = 0
    400.times do |step|
      x = people.sample(random: rng)
      y = (people - [x]).sample(random: rng)
      begin
        case rng.rand(13)
        when 0 # post a shipment from the warehouse
          @world.move_actor(x, @world.room("market:warehouse"))
          g = rng.rand < 0.5 ? gem_for(x) : apples(x, rng.rand(1..4))
          lg.post(x, goods: [[g, nil]], dest: @world.room(rooms.sample(random: rng)), fee: rng.rand(10..200), cur: "crowns",
                     deposit: rng.rand(0..80), hours: rng.rand(1..3), insure: rng.rand < 0.4 ? rng.rand(50..500) : 0)
        when 1
          sh = lg.board(x).sample(random: rng) or next
          @world.move_actor(x, @world.room(sh["origin"]))
          lg.accept(x, sh["id"])
          lg.load(x, sh["id"]) if rng.rand < 0.8
        when 2
          sh = lg.shipments.values.select { |s2| s2["carrier"] == x.id && s2["state"] == "transit" }.sample(random: rng) or next
          @world.move_actor(x, @world.room(sh["dest"]))
          lg.deliver(x, sh["id"])
        when 3
          sh = lg.shipments.values.select { |s2| [s2["shipper"], s2["carrier"]].include?(x.id) && %w[posted accepted transit].include?(s2["state"]) }.sample(random: rng) or next
          lg.cancel(x, sh["id"])
        when 4
          @world.move_actor(x, @world.room("market:warehouse"))
          w = lg.warehouse_here!(x)
          rng.rand < 0.5 ? lg.store(x, w, gem_for(x)) : (i = lg.stored(w, x.id).sample(random: rng)) && lg.take(x, w, i)
        when 5 then collect(x)
        when 6 then @world.move_actor(x, @world.room(rooms.sample(random: rng)))
        when 7, 8 then advance_time(rng.rand(1..20) * 60, step: 60)
        when 9 # shopping with what was produced
          @world.move_actor(x, @world.room(%w[market:stall market:granary].sample(random: rng)))
          s, = @c.shop_in(x.room)
          o = s && @c.offers(s, x).sample(random: rng)
          @c.buy(x, s, o, rng.rand(1..3)) if o
        when 10 # a stolen or destroyed shipment
          sh = lg.shipments.values.select { |s2| s2["state"] == "transit" }.sample(random: rng) or next
          g = lg.goods(sh).sample(random: rng) or next
          rng.rand < 0.5 ? @world.destroy(g) : g.move_to(y)
        when 11 then @eco.pay(from: x, to: y, cur: %w[crowns credits].sample(random: rng), amount: rng.rand(1..500))
        when 12
          tr = @eco.trades
          @world.move_actor(y, x.room)
          tr.invite(x, y)
          tr.invite(y, x)
          tr.offer_money(x, "credits", rng.rand(1..300))
          tr.accept(x)
          tr.accept(y)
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
      assert_empty Economy::Audit.duplicates(@eco).reject { |l| l.include?("player:") }, "duplicates, step #{step}"
      lg.shipments.each_value do |sh|
        next unless sh["state"] == "transit"

        lg.goods(sh).each { |g| assert g.world, "shipment goods exist, step #{step}" }
      end
    end
    advance_time(10 * 3600, step: 600)
    @eco.trades.instance_variable_get(:@trades).values.each { |t| @eco.trades.cancel(t, "end") }
    clean!
    assert_operator ok, :>, 150
    # Recovery: everything financial is the same after a restart.
    snapshot = lambda do
      [@l.accounts.keys.sort.to_h { |id| [id, @l.balances(id)] }, @l.supply("crowns"), @l.supply("credits"),
       lg.shipments.transform_values { |s2| s2["state"] }, @eco.vault.records.transform_values { |r| r["ref"] }.sort.to_h,
       mk.listings.keys.sort, @eco.production.state.transform_values { |s2| s2["made"] }]
    end
    before = snapshot.()
    @engine.save_all!
    @engine.shutdown!
    eboot
    after = snapshot.()
    assert_equal before[0].keys, after[0].keys
    assert_equal before, after
    assert_empty @l.audit
  end
end
