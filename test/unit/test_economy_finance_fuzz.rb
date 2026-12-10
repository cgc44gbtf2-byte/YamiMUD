# frozen_string_literal: true

require "test_helper"
require_relative "test_economy_banks_and_tolls"

# A randomized run of the finance features: player banks (deposits,
# withdrawals, terms, interest), secured loans (offers, pledges of goods,
# money, vehicles and businesses, repayments, forgiveness, margin calls,
# foreclosure), liens (refused transfers, sales, closing, stripping), staff
# overrides, trades with vehicles and businesses, business sales, tolls on
# foot, destroyed collateral, aborted units, and time passing. Every 10 steps
# the books, coins, escrow, liens and loans are checked for consistency; at
# the end, a restart must reproduce the same finances. FUZZ_SEED=n.
class TestEconomyFinanceFuzz < TestEconomyBanksAndTolls
  TestEconomyBanksAndTolls.public_instance_methods(false).grep(/\Atest_/).each { |m| undef_method(m) }

  STEPS = (ENV["FUZZ_STEPS"] || 400).to_i

  def check!(step, people)
    @eco.flush_coins
    assert_empty @l.audit, "ledger, step #{step}"
    assert_empty @eco.coin_audit, "coins, step #{step}"
    assert_empty @eco.orphaned_holds, "escrow and liens, step #{step}"
    assert_empty Economy::Audit.duplicates(@eco).reject { |l| l.include?("player:") }, "duplicates, step #{step}"
    vs = @engine.vehicles
    bs.all.each do |x|
      assert_equal 100, x["owners"].values.sum, "#{x['name']} shares, step #{step}"
      next unless bs.bank?(x)

      (x["loans"] || {}).each_value do |l|
        ref = bs.pledge_ref(l)
        if l["state"] == "active"
          pl = l["pledge"] or flunk "an active loan without a pledge, step #{step}"
          pl["items"].each { |id, *| assert_equal ref, @eco.vault.records.dig(id, "ref"), "pledged item in escrow, step #{step}" }
          Array(pl["businesses"]).each do |id, *|
            b2 = bs.get(id)
            assert_equal ref, b2&.dig("lien", "ref"), "pledged business under lien, step #{step}" unless Array(l["lost"]).any? { |e| e[0] == id }
          end
          Array(pl["vehicles"]).each do |id, *|
            v = @world.find(id)
            next unless v.is_a?(Vehicle) && v.world
            next if Array(l["lost"]).any? { |e| e[0] == id }

            assert_equal ref, vs.lien(v)&.[]("ref"), "pledged vehicle under lien, step #{step}"
          end
        else
          assert_empty @eco.vault.items(ref), "a #{l['state']} loan holds no goods, step #{step}"
          refute(@l.exist?(bs.pledge_acct(l)) && @l.balances(bs.pledge_acct(l)).values.any?(&:positive?), "nor money, step #{step}")
        end
      end
    end
    people.each { |p| assert_operator p.balance("crowns"), :>=, 0 }
    n = 0
    @world.each_entity { |e| n += Gear::ItemData.qty(e) if e.is_a?(Item) && e.proto_id == "ectest:apple" }
    assert_equal @apples_made.to_i, n, "apples conserved (none made or lost by trades and pledges), step #{step}"
  end

  def test_banks_loans_collateral_and_tolls_keep_every_invariant
    full_boot
    rng = Random.new(Integer(ENV.fetch("FUZZ_SEED", "20261210")))
    a, b, c, d = people = setup_people("Aria", "Bram", "Cy", "Dee", room: "market:shopfront", crowns: 20_000)
    bank, clerk = open_bank(a)
    bs.deposit(bank, a, "crowns", 10_000)
    @world.room("market:granary").set_flag("premises")
    @world.room("market:mill").set_flag("premises")
    @world.move_actor(b, @world.room("market:granary"))
    shop = bs.create(b, "Bram's Goods")
    bs.deposit(shop, b, "crowns", 1_500)
    @world.move_actor(c, @world.room("market:mill"))
    mill = bs.create(c, "Cy's Mill")
    bs.deposit(mill, c, "crowns", 900)
    people.each { |p| @world.move_actor(p, @world.room("market:shopfront")) }
    jeeps = [b, c, d, b].map { |o| jeep_for(o) }
    vs = @engine.vehicles
    stats = Hash.new(0)
    @engine.events.subscribe(:economy_loan_margin_call, owner: :fuzz) { stats[:margin_calls] += 1 }
    @engine.events.subscribe(:economy_loan_foreclosed, owner: :fuzz) { |e| stats[:foreclosed] += 1; stats[:seized_things] += Array(e[:seized]).size }
    @engine.events.subscribe(:economy_loan_taken, owner: :fuzz) { stats[:loans_taken] += 1 }
    @engine.events.subscribe(:economy_toll_paid, owner: :fuzz) { stats[:tolls] += 1 }
    @engine.events.subscribe(:economy_loan_pledged, owner: :fuzz) { stats[:pledged_more] += 1 }
    @engine.events.subscribe(:economy_loan_released, owner: :fuzz) { stats[:released] += 1 }
    @engine.events.subscribe(:economy_trade, owner: :fuzz) { stats[:trades_done] += 1 }
    ok = 0
    STEPS.times do |step|
      x = (people - [a]).sample(random: rng)
      y = (people - [x]).sample(random: rng)
      begin
        case rng.rand(27)
        when 0 # a deposit, opening an account if need be
          @world.move_actor(x, @world.room("market:shopfront"))
          @world.move_actor(clerk, x.room)
          acct = @l.account("b:pb-#{bank['id']}:#{x.id}") || @eco.open_account(x, bs.bank_def(bank))
          @eco.deposit(x, acct, "crowns", rng.rand(1..800))
        when 1
          @world.move_actor(x, @world.room("market:shopfront"))
          acct = @l.account("b:pb-#{bank['id']}:#{x.id}") or next
          @eco.withdraw(x, acct, "crowns", rng.rand(1..600))
        when 2, 3 # a loan offered
          bs.offer_loan(bank, a, x, rng.rand(100..2_500), "crowns", rate: rng.rand(0..30).to_s, days: rng.rand(1..5),
                                                                  secured: rng.rand < 0.3 ? rng.rand(2_500..4_000) : nil)
        when 4, 5 # taken, pledging a random mix (offered first if need be)
          l = bs.loans(bank).values.find { |o| o["borrower"] == x.id && o["state"] == "offered" }
          l ||= bs.offer_loan(bank, a, x, rng.rand(100..1_500), "crowns", rate: rng.rand(0..30).to_s, days: rng.rand(1..4)).first
          @world.move_actor(x, @world.room("market:shopfront"))
          goods = []
          goods << thing(x) if rng.rand < 0.5
          mine = jeeps.select { |v| v.world && vs.owners(v) == [vs.ref(x)] && !vs.lien(v) }
          mine.each { |v| v.move_to(x.room) unless v.room.equal?(x.room) }
          vehicles = rng.rand < 0.6 ? mine.first(1) : []
          firms = rng.rand < 0.5 ? bs.all.select { |f| f["owners"] == { x.id => 100 } && !f["lien"] && !bs.bank?(f) }.first(1) : []
          have = goods.sum { |i| bs.appraise(i, "crowns", x.room) } + vehicles.sum { |v| bs.vehicle_worth(v, "crowns", x.room) } +
                 firms.sum { |f| bs.business_worth(f, "crowns", x.room) }
          short = [l["secured"] - have, 0].max
          money = short.positive? || rng.rand < 0.3 ? [["crowns", short + rng.rand(-50..300)]].reject { |_, n| n <= 0 } : []
          money += money if rng.rand < 0.1 # (a duplicate line: summed, still checked against what is carried)
          goods += goods.first(1) if rng.rand < 0.1 # (pledged twice: refused)
          bs.borrow(x, l["id"], goods: goods, money: money, vehicles: vehicles, businesses: firms)
        when 6 # repaid, in part or whole
          pair = bs.loans_of(x).find { |_, o| o["state"] == "active" } or next
          b2, l = pair
          @world.move_actor(x, @world.room(b2["room"]))
          bs.repay(x, l["id"], rng.rand(1..(l["owed"] - l["repaid"] + 100)), cur: rng.rand < 0.1 ? "credits" : "crowns")
        when 7
          l = bs.loans(bank).values.select { |o| %w[offered active].include?(o["state"]) }.sample(random: rng) or next
          bs.forgive(bank, a, l["id"])
        when 8, 9 # time passes: interest, payroll, loans fall due, margin calls
          @now += rng.rand(3_600..(2 * 86_400))
          bs.sweep_loans!
          bs.payroll!
          @l.accounts.values.select { |ac| ac["bank"] == "pb-#{bank['id']}" }.each { |ac| @eco.accrue(ac) }
        when 10 # stripping a pledged business (refused below the line)
          f = bs.all.select { |o| o["owners"].key?(x.id) && !bs.bank?(o) }.sample(random: rng) or next
          case rng.rand(3)
          when 0 then bs.withdraw(f, x, "crowns", rng.rand(1..800))
          when 1 then bs.dividend(f, x, "crowns", rng.rand(1..400))
          else (i = bs.inventory(f).sample(random: rng)) && (@world.move_actor(x, @world.room(f["room"])) && bs.unstock(f, x, i))
          end
        when 11 # stocking a business (its worth goes up)
          f = bs.all.select { |o| o["owners"].key?(x.id) && !bs.bank?(o) }.sample(random: rng) or next
          @world.move_actor(x, @world.room(f["room"]))
          rng.rand < 0.5 ? bs.stock(f, x, thing(x), rng.rand(10..200)) : bs.deposit(f, x, "crowns", rng.rand(1..500))
        when 12 # a trade with vehicles, businesses, items and money
          # (half the time, whoever owns a business outright trades: they change hands as loans foreclose)
          if rng.rand < 0.5 && (owned = bs.all.find { |o| !bs.bank?(o) && !o["lien"] && o["owners"].size == 1 }) &&
             (seller = people.find { |p| p.id == owned["owners"].keys.first })
            x = seller
            y = (people - [x]).sample(random: rng)
          end
          @eco.trades.of(x)&.then { |t0| @eco.trades.cancel(t0, "fuzz", by: x) }
          @eco.trades.of(y)&.then { |t0| @eco.trades.cancel(t0, "fuzz", by: y) }
          @world.move_actor(x, @world.room("market:shopfront")) # (at the bank: a pledge mid-trade doesn't part them)
          @world.move_actor(y, x.room)
          tr = @eco.trades
          tr.invite(x, y)
          tr.invite(y, x)
          # (each offer on its own: one refused, a pledged jeep say, leaves the rest of the trade)
          offer = ->(&blk) { blk.call rescue ValidationError }
          if (v = jeeps.find { |j| j.world && vs.owners(j) == [vs.ref(x)] }) && rng.rand < 0.5
            v.move_to(x.room) unless v.room.equal?(x.room)
            offer.() { tr.offer_vehicle(x, v) }
          end
          if (f = bs.all.find { |o| o["owners"] == { x.id => 100 } && !bs.bank?(o) && !o["lien"] }) && rng.rand < 0.6
            offer.() { tr.offer_business(x, f) }
          end
          tr.offer_item(x, thing(x)) if rng.rand < 0.5
          if rng.rand < 0.5 # (stackable: joins a stack the other side has)
            count = -> { n = 0; @world.each_entity { |e| n += Gear::ItemData.qty(e) if e.is_a?(Item) && e.proto_id == "ectest:apple" }; n }
            was = count.()
            apples(x, k = rng.rand(1..3))
            apples(y, 1)
            @apples_made = @apples_made.to_i + count.() - was # (what the helper really added: it joins stacks)
            tr.offer_item(x, x.items.find { |i| i.proto_id == "ectest:apple" }, rng.rand(1..k))
          end
          tr.offer_money(y, "crowns", rng.rand(1..3_000))
          # sometimes the business offered is pledged before the end: the trade is refused, and must give everything back
          stats[:trade_with_business] += 1 if tr.of(x)&.sides&.[](x)&.[]("businesses")&.any?
          if (bid = tr.of(x)&.sides&.[](x)&.[]("businesses")&.first) && rng.rand < 0.5 && (f2 = bs.get(bid)) && !f2["lien"]
            l = bs.loans(bank).values.find { |o| o["borrower"] == x.id && o["state"] == "offered" } ||
                bs.offer_loan(bank, a, x, 100, "crowns", rate: "0", days: 3).first
            begin
              bs.borrow(x, l["id"], businesses: [f2])
              stats[:pledged_in_trade] += 1
            rescue ValidationError => e
              stats[:pledge_refused] += 1 if e
            end
          end
          tr.accept(x)
          stats[:trades_refused] += 1 if tr.accept(y) == :refused
        when 13 # what was offered is pledged before the trade ends (then the trade is refused)
          t = @eco.trades.of(x) or next
          if (bid = t.sides[x]["businesses"].first) && (f = bs.get(bid)) && !f["lien"]
            l = bs.loans(bank).values.find { |o| o["borrower"] == x.id && o["state"] == "offered" } ||
                bs.offer_loan(bank, a, x, 100, "crowns", rate: "0", days: 3).first
            @world.move_actor(x, @world.room("market:shopfront"))
            @world.move_actor(t.other(x), x.room)
            bs.borrow(x, l["id"], businesses: [f]) rescue ValidationError
          end
          @eco.trades.accept(x)
          @eco.trades.accept(t.other(x))
        when 14 # standing sales
          f = bs.all.select { |o| o["owners"] == { x.id => 100 } && !bs.bank?(o) }.sample(random: rng) or next
          bs.offer_for_sale(f, x, rng.rand(100..3_000), "crowns")
          @world.move_actor(y, @world.room(f["room"]))
          bs.buy(f, y) if rng.rand < 0.6
        when 15 # a pledged vehicle destroyed, or staff override
          v = jeeps.select { |j| j.world && vs.lien(j) }.sample(random: rng) or next
          rng.rand < 0.5 ? @world.destroy(v) : vs.clear_owner(v, by: a, force: true)
        when 16 # the toll, on foot
          @world.move_actor(x, @world.room("market:square"))
          if rng.rand < 0.5
            @engine.events.publish(:before_move, actor: x, from: x.room, to: @world.room("market:harbor"), exit: x.room.get_exit("down"))
          else
            @engine.combat.move_combatant(x, @world.room("market:harbor"), direction: "down") # (fleeing: charged on arrival)
          end
        when 17 # an aborted unit with a borrow or a repayment in it
          begin
            @eco.atomic do
              if (l = bs.loans(bank).values.find { |o| o["borrower"] == x.id && o["state"] == "offered" })
                @world.move_actor(x, @world.room("market:shopfront"))
                bs.borrow(x, l["id"], goods: [thing(x)], money: [["crowns", [l["secured"], x.balance("crowns")].min]])
              elsif (pair = bs.loans_of(x).find { |_, o| o["state"] == "active" })
                @world.move_actor(x, @world.room(pair[0]["room"]))
                bs.repay(x, pair[1]["id"], 1)
              end
              raise "abort"
            end
          rescue RuntimeError
            nil
          end
        when 18 # closing a business (refused while pledged)
          f = bs.all.select { |o| o["owners"][x.id].to_i >= 51 && !bs.bank?(o) }.sample(random: rng) or next
          @world.move_actor(x, @world.room(f["room"]))
          bs.close(f, x)
        when 19 # bank terms
          bs.set_bank_terms(bank, a, { "interest" => rng.rand(0..20).to_s, "deposit_fee" => rng.rand(0..3).to_s })
        when 20 # payments between players
          @eco.pay(from: x, to: y, cur: "crowns", amount: rng.rand(1..400))
        when 21 # a new jeep
          jeeps << jeep_for(x) if jeeps.count(&:world) < 8
        when 22, 23 # more borrowing (as 4, 5): the finance paths are the point of this run
          l = bs.loans(bank).values.find { |o| o["borrower"] == x.id && o["state"] == "offered" } ||
              bs.offer_loan(bank, a, x, rng.rand(100..1_200), "crowns", rate: "10", days: rng.rand(1..3)).first
          @world.move_actor(x, @world.room("market:shopfront"))
          firms = bs.all.select { |f| f["owners"] == { x.id => 100 } && !f["lien"] && !bs.bank?(f) }.first(1)
          mine = jeeps.select { |v| v.world && vs.owners(v) == [vs.ref(x)] && !vs.lien(v) }.first(1)
          mine.each { |v| v.move_to(x.room) unless v.room.equal?(x.room) }
          have = mine.sum { |v| bs.vehicle_worth(v, "crowns", x.room) } + firms.sum { |f| bs.business_worth(f, "crowns", x.room) }
          bs.borrow(x, l["id"], vehicles: mine, businesses: firms, money: [["crowns", [l["secured"] - have, 0].max]].reject { |_, n| n.zero? })
        when 24 # more collateral for an active loan
          pair = bs.loans_of(x).find { |_, o| o["state"] == "active" } or next
          @world.move_actor(x, @world.room(pair[0]["room"]))
          bs.add_pledge(x, pair[1]["id"], goods: rng.rand < 0.5 ? [thing(x)] : [], money: [["crowns", rng.rand(1..600)]])
        when 25 # some of it back: the borrower (if not needed), or the bank (anything)
          pair = bs.loans_of(x).find { |_, o| o["state"] == "active" && o["pledge"] } or next
          b2, l = pair
          pl = l["pledge"]
          opts = pl["items"].map(&:first) + Array(pl["vehicles"]).map(&:first) + Array(pl["businesses"]).map(&:first)
          opts << [:money, rng.rand(1..[pl["money"].to_i, 1].max)] if pl["money"].to_i.positive?
          what = opts.sample(random: rng) or next
          @world.move_actor(x, @world.room(b2["room"]))
          rng.rand < 0.7 ? bs.release_part(x, b2, l, what) : bs.release_part(a, b2, l, what, by_bank: true)
        when 26 # an offer whose collateral follows what is owed
          bs.offer_loan(bank, a, x, rng.rand(100..1_200), "crowns", rate: "5", days: rng.rand(1..4), basis: "outstanding")
        end
        ok += 1
      rescue ValidationError => e
        stats[:refused] += 1
        stats[:refused_pledged] += 1 if e.message.include?("pledged")
        stats[:refused_collateral_line] += 1 if e.message.include?("must stay at")
        stats[:refused_once] += 1 if e.message.include?("once")
      end
      stats[:vehicle_liens] = [stats[:vehicle_liens], jeeps.count { |j| j.world && vs.lien(j) }].max
      stats[:business_liens] = [stats[:business_liens], bs.all.count { |o| o["lien"] }].max
      check!(step, people) if (step % 10).zero?
    end
    @eco.trades.instance_variable_get(:@trades).values.each { |t| @eco.trades.cancel(t, "end") }
    check!(:end, people)
    assert_operator ok, :>, STEPS / 3
    warn "FUZZSTATS #{stats.sort.to_h}" if ENV["FUZZ_STATS"]
    # a restart reproduces the finances
    snapshot = lambda do
      [@l.accounts.keys.sort.to_h { |id| [id, @l.balances(id)] }, @l.supply("crowns"),
       @eco.vault.records.transform_values { |r| r["ref"] }.sort.to_h,
       bs.all.to_h { |o| [o["id"], [o["owners"], o["lien"], (o["loans"] || {}).transform_values { |l| [l["state"], l["repaid"], l["settled"]] }]] },
       jeeps.select(&:world).to_h { |v| [v.id, [vs.own(v)["o"], vs.lien(v)]] }]
    end
    before = snapshot.()
    @engine.save_all!
    @engine.shutdown!
    eboot(%w[example worldkit rpg resources equipment combat vehicles economy ectest])
    jeeps = jeeps.filter_map { |v| @world.find(v.id) }
    vs = @engine.vehicles
    after = snapshot.()
    assert_equal before, after
    assert_empty @l.audit
  end
end
