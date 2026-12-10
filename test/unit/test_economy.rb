# frozen_string_literal: true

require "test_helper"
require_relative "../combat_support"

# 0.20.0 economy, stage 1: currencies, the ledger and its transaction
# engine, purses, physical coins, banks, exchange, limits and audits.
class TestEconomy < Minitest::Test
  include CombatSupport

  EPACKS = (PACKS + %w[economy]).freeze

  def eboot(extra = {})
    boot(EPACKS, Config.deep_merge({ "game" => { "start_room" => "market:square", "strict_content" => true } }, extra))
    @eco = @engine.economy
    @now = 1_800_000_000.0
    @eco.clock = -> { @now }
    @l = @eco.ledger
    @engine
  end

  def who(name, room = "market:square") = char(name, room_id: room)

  def coins(actor)
    actor.items.select { |i| i.proto_id.to_s.start_with?("market:") && i.proto_id != "market:loaf" }
         .each_with_object(Hash.new(0)) { |i, h| h[i.proto_id.split(":").last] += Gear::ItemData.qty(i) }
  end

  def clean!
    @eco.flush_coins
    assert_empty @l.audit, "ledger audit"
    assert_empty @eco.coin_audit, "coin audit"
  end

  # -- currencies ---------------------------------------------------------------------------------

  def test_formats_and_parses_denominations_decimals_and_plain_amounts
    eboot
    cr = @eco.currency("crowns")
    assert_equal "3 gold crowns, 2 silver pennies, 5 copper bits", cr.format(325)
    assert_equal "1 copper bit", cr.format(1)
    assert_equal 325, cr.parse("3 gold 2 silver 5 copper")
    assert_equal 325, cr.parse("3g2s5c")
    assert_equal 12, cr.parse("12")
    assert_nil cr.parse("three gold")
    cd = @eco.currency("credits")
    assert_equal 1250, cd.parse("12.50")
    assert_match(/12\.50/, cd.format(1250))
    assert_equal ["crowns", 300], @eco.parse_money("3 gold").then { |c, n| [c.id, n] }
    assert_equal ["credits", 1250], @eco.parse_money("12.50 credits").then { |c, n| [c.id, n] }
    # a bare amount is the local currency (the region's), else the first defined
    assert_equal ["crowns", 40], @eco.parse_money("40", at: @world.room("market:square")).then { |c, n| [c.id, n] }
    assert_equal "crowns", @eco.default_currency(@world.room("sanctum:hall"))
    # an undefined id is an implicit, plain currency rather than an error
    assert_equal "7 tokens", @eco.currency("tokens").format(7)
  end

  def test_rejects_bad_definitions
    eboot
    problems = @eco.check_records("currency" => { "bad" => { "denominations" => [{ "id" => "x", "value" => 5 }],
                                                              "representation" => "physical", "decimals" => 2 } })
    refute_empty Array(problems)
  end

  # -- ledger ---------------------------------------------------------------------------------------

  def test_issue_pay_destroy_keep_the_books_balanced
    eboot
    a = who("Aria")
    b = who("Bram")
    @eco.issue(to: a, cur: "credits", amount: 10_000, source: "test")
    @eco.pay(from: a, to: b, cur: "credits", amount: 2_500)
    @eco.destroy(from: b, cur: "credits", amount: 500, sink: "test")
    assert_equal 7_500, a.balance("credits")
    assert_equal 2_000, b.balance("credits")
    s = @l.supply("credits")
    assert_equal 10_000, s["issued"]
    assert_equal 500, s["destroyed"]
    assert_equal 9_500, s["circulating"]
    clean!
  end

  def test_overdraft_and_bad_amounts_are_refused_and_change_nothing
    eboot
    a = who("Aria")
    b = who("Bram")
    @eco.issue(to: a, cur: "credits", amount: 100, source: "test")
    assert_raises(ValidationError) { @eco.pay(from: a, to: b, cur: "credits", amount: 101) }
    assert_raises(ValidationError) { @eco.pay(from: a, to: b, cur: "credits", amount: -5) }
    assert_raises(ValidationError) { @eco.pay(from: a, to: b, cur: "credits", amount: 10**16) }
    assert_raises(ValidationError) { @eco.pay(from: a, to: b, cur: "credits", amount: 1.5) }
    assert_equal [100, 0], [a.balance("credits"), b.balance("credits")]
    clean!
  end

  def test_operation_ids_make_retries_idempotent
    eboot
    a = who("Aria")
    b = who("Bram")
    @eco.issue(to: a, cur: "crowns", amount: 500, source: "test", op: "grant:1")
    @eco.issue(to: a, cur: "crowns", amount: 500, source: "test", op: "grant:1")
    assert_equal 500, a.balance("crowns")
    3.times { @eco.pay(from: a, to: b, cur: "crowns", amount: 120, op: "pay:once") }
    assert_equal [380, 120], [a.balance("crowns"), b.balance("crowns")]
    assert @l.op_seen?("pay:once")
    clean!
  end

  def test_a_failure_inside_atomic_rolls_back_ledger_and_coins
    eboot
    a = who("Aria")
    b = who("Bram")
    @eco.issue(to: a, cur: "crowns", amount: 325, source: "test")
    @eco.issue(to: a, cur: "credits", amount: 900, source: "test")
    before = [coins(a), coins(b), a.balance("credits"), @l.balances("w:#{a.id}"), @l.supply("crowns")]
    assert_raises(RuntimeError) do
      @eco.atomic do
        @eco.pay(from: a, to: b, cur: "crowns", amount: 47)
        @eco.pay(from: a, to: b, cur: "credits", amount: 300)
        @eco.issue(to: b, cur: "crowns", amount: 1000, source: "test")
        raise "boom"
      end
    end
    assert_equal before, [coins(a), coins(b), a.balance("credits"), @l.balances("w:#{a.id}"), @l.supply("crowns")]
    clean!
  end

  # Regression: a payment's change (or a stack it set aside) spent again
  # by a second payment in the same unit (a tax on a purchase) was counted
  # twice, leaving coins the ledger didn't know about.
  def test_payments_nested_in_one_unit_never_reuse_set_aside_coins
    eboot
    a = who("Aria")
    @l.open("m:x", kind: "merchant")
    @eco.issue(to: a, cur: "crowns", amount: 873, source: "test")
    @eco.atomic do
      @eco.pay(from: a, to: "m:x", cur: "crowns", amount: 125)
      @eco.pay(from: a, to: "m:x", cur: "crowns", amount: 2)
      @eco.destroy(from: a, cur: "crowns", amount: 15, sink: "test")
    end
    assert_equal 873 - 142, a.balance("crowns")
    clean!
  end

  def test_holds_reserve_money_until_released
    eboot
    a = who("Aria")
    b = who("Bram")
    @eco.issue(to: a, cur: "credits", amount: 1_000, source: "test")
    hid = @l.hold("w:#{a.id}", "credits", 700, purpose: "bid")
    assert_equal 300, @l.available("w:#{a.id}", "credits")
    assert_raises(ValidationError) { @eco.pay(from: a, to: b, cur: "credits", amount: 400) }
    @eco.pay(from: a, to: b, cur: "credits", amount: 300)
    assert_raises(ValidationError) { @l.hold("w:#{a.id}", "credits", 1, purpose: "bid") }
    @l.release("w:#{a.id}", hid)
    assert_equal 700, @l.available("w:#{a.id}", "credits")
    clean!
  end

  def test_frozen_accounts_cannot_pay_or_be_paid
    eboot
    a = who("Aria")
    b = who("Bram")
    @eco.issue(to: a, cur: "credits", amount: 1_000, source: "test")
    @eco.pay(from: a, to: b, cur: "credits", amount: 1)
    @l.freeze!("w:#{b.id}", by: "staff", reason: "investigation")
    @eco.pay(from: a, to: b, cur: "credits", amount: 10) # refunds may still arrive
    assert_raises(ValidationError) { @eco.pay(from: b, to: a, cur: "credits", amount: 1) }
    @l.unfreeze!("w:#{b.id}")
    @l.freeze!("w:#{b.id}", by: "staff", reason: "seized", credits: false)
    assert_raises(ValidationError) { @eco.pay(from: a, to: b, cur: "credits", amount: 10) }
    @l.unfreeze!("w:#{b.id}")
    @eco.pay(from: b, to: a, cur: "credits", amount: 1)
    clean!
  end

  def test_history_records_both_parties_of_a_coin_handover
    eboot
    a = who("Aria")
    b = who("Bram")
    @eco.issue(to: a, cur: "crowns", amount: 300, source: "test")
    @eco.pay(from: a, to: b, cur: "crowns", amount: 47)
    [a, b].each do |x|
      assert(@l.history("w:#{x.id}", limit: 5).any? { |t| t["type"] == "transfer" }, "#{x.name} sees the payment")
    end
  end

  # -- physical coins -------------------------------------------------------------------------------

  def test_coin_payments_make_exact_change_and_keep_stacks_merged
    eboot
    a = who("Aria")
    b = who("Bram")
    @eco.issue(to: a, cur: "crowns", amount: 325, source: "test")
    assert_equal({ "gold_crown" => 3, "silver_penny" => 2, "copper_bit" => 5 }, coins(a))
    @eco.pay(from: a, to: b, cur: "crowns", amount: 47)
    assert_equal 278, a.balance("crowns")
    assert_equal 47, b.balance("crowns")
    assert_equal({ "silver_penny" => 4, "copper_bit" => 7 }, coins(b))
    assert_equal 1, a.items.count { |i| i.proto_id == "market:silver_penny" }, "change merged into one stack"
    assert_equal 278 + 47, @l.supply("crowns")["physical"]
    clean!
  end

  def test_coins_dropped_split_picked_up_and_destroyed_stay_accounted
    eboot
    a = who("Aria")
    @eco.issue(to: a, cur: "crowns", amount: 523, source: "test")
    gold = a.items.find { |i| i.proto_id == "market:gold_crown" }
    piece = @g.split_stack(gold, 2)
    @world.transfer(piece, a.room, actor: a, reason: :drop)
    clean!
    assert_equal 323, a.balance("crowns")
    @world.destroy(piece)
    @eco.flush_coins
    s = @l.supply("crowns")
    assert_equal 200, s["destroyed"]
    assert_equal 323, s["circulating"]
    clean!
    # coins a builder spawns from nothing are recorded as having appeared
    @world.spawn("market:silver_penny", into: a)
    @eco.flush_coins
    assert_equal 523 - 200 + 10, @l.supply("crowns")["circulating"]
    clean!
  end

  def test_digital_money_lives_only_in_the_ledger
    eboot
    a = who("Aria")
    @eco.issue(to: a, cur: "credits", amount: 500, source: "test")
    assert_empty coins(a)
    assert_equal 500, @l.balance("w:#{a.id}", "credits")
    @eco.issue(to: a, cur: "crowns", amount: 120, source: "test")
    assert_equal 0, @l.balance("w:#{a.id}", "crowns"), "crowns are carried as coins, not as a balance"
    assert_equal 120, a.balance("crowns")
    clean!
  end

  # -- banks ----------------------------------------------------------------------------------------

  def test_bank_deposit_withdraw_limits_and_permissions
    eboot
    a = who("Aria", "market:bank")
    b = who("Bram", "market:bank")
    @eco.issue(to: a, cur: "crowns", amount: 300_000, source: "test")
    bank = @eco.pick_bank(a)
    acct = @eco.open_account(a, bank)
    assert_equal 200_000, @eco.deposit(a, acct, "crowns", 200_000)
    assert_equal 100_000, a.balance("crowns")
    assert_equal 200_000, @l.balance(acct["id"], "crowns")
    @eco.withdraw(a, acct, "crowns", 60_000)
    err = assert_raises(ValidationError) { @eco.withdraw(a, acct, "crowns", 50_000) }
    assert_match(/a day/, err.message)
    @now += 86_400
    @eco.withdraw(a, acct, "crowns", 50_000)
    assert_raises(ValidationError) { @eco.withdraw(b, acct, "crowns", 1) }
    assert_raises(ValidationError) { @eco.deposit(a, acct, "credits", 1) }
    clean!
  end

  def test_interest_is_exact_and_lazy
    eboot
    a = who("Aria", "market:bank")
    @eco.issue(to: a, cur: "crowns", amount: 100_000, source: "test")
    acct = @eco.open_account(a, @eco.pick_bank(a))
    @eco.deposit(a, acct, "crowns", 100_000)
    @now += 365 * 86_400 / 2
    @eco.accrue(acct)
    @now += 365 * 86_400 / 2
    @eco.accrue(acct)
    # 2% a year accrued in two halves compounds: 1000, then 1% of 101000
    assert_equal 102_010, @l.balance(acct["id"], "crowns")
    assert_equal @l.supply("crowns")["issued"], 100_000 + (@l.balance(acct["id"], "crowns") - 100_000)
    clean!
  end

  def test_remote_bank_fees_go_to_the_bank_reserves
    eboot
    a = who("Aria")
    @eco.issue(to: a, cur: "credits", amount: 10_000, source: "test")
    bank = @eco.pick_bank(a, "orbital")
    acct = @eco.open_account(a, bank)
    @eco.deposit(a, acct, "credits", 5_000)
    @now += 2_592_000 * 3
    @eco.accrue(acct)
    assert_equal 4_700, @l.balance(acct["id"], "credits")
    assert_equal 300, @l.balance("bk:credit_union", "credits")
    clean!
  end

  def test_bank_transfer_to_an_offline_player_leaves_a_note
    eboot
    a = who("Aria", "market:bank")
    b = who("Bram", "market:bank")
    @eco.issue(to: a, cur: "crowns", amount: 1_000, source: "test")
    acct = @eco.open_account(a, @eco.pick_bank(a))
    bacct = @eco.open_account(b, @eco.pick_bank(b))
    @eco.deposit(a, acct, "crowns", 1_000)
    @eco.bank_transfer(a, acct, b, "crowns", 250)
    assert_equal 250, @l.balance(bacct["id"], "crowns")
    notes = @l.take_notes(bacct["id"])
    assert(notes.any? { |n| n["text"].include?("Aria") })
    assert_raises(ValidationError) { @eco.bank_transfer(a, acct, "Nobody", "crowns", 1) }
    clean!
  end

  def test_exchange_destroys_one_currency_and_issues_the_other_with_spread
    eboot
    a = who("Aria", "market:bank")
    @eco.issue(to: a, cur: "crowns", amount: 1_000, source: "test")
    bank = @eco.pick_bank(a)
    rate = @eco.defs.rate("crowns", "credits", region: @eco.defs.region_of(a.room))
    out = @eco.exchange(a, "crowns", 1_000, "credits", bank: bank)
    assert_equal (Rational(1_000) * rate * 98 / 100).floor, out
    assert_equal 0, a.balance("crowns")
    assert_equal out, a.balance("credits")
    assert_equal 1_000, @l.supply("crowns")["destroyed"]
    clean!
  end

  # -- limits ---------------------------------------------------------------------------------------

  def test_issue_limits_cap_a_source_per_hour
    eboot("economy" => {})
    a = who("Aria")
    limits = { "combat" => { "credits" => 1_000 } } # (the registry is frozen; a pack would set economy_policy)
    real = @eco.method(:policy)
    @eco.define_singleton_method(:policy) { |k| k.to_s == "issue_limits" ? limits : real.call(k) }
    @eco.issue(to: a, cur: "credits", amount: 800, source: "combat")
    got = @eco.issue(to: a, cur: "credits", amount: 800, source: "combat")
    assert_equal 1_000, a.balance("credits")
    assert_equal 200, got
    @now += 3_600
    @eco.issue(to: a, cur: "credits", amount: 800, source: "combat")
    assert_equal 1_800, a.balance("credits")
  end

  # -- persistence and migration -----------------------------------------------------------------------

  def test_the_ledger_and_coins_survive_a_restart
    eboot
    a = who("Aria", "market:bank")
    b = who("Bram", "market:bank")
    @eco.issue(to: a, cur: "crowns", amount: 777, source: "test")
    @eco.issue(to: a, cur: "credits", amount: 4_321, source: "test")
    @eco.pay(from: a, to: b, cur: "credits", amount: 321)
    acct = @eco.open_account(a, @eco.pick_bank(a))
    @eco.deposit(a, acct, "crowns", 500)
    before = [@l.balances("w:#{a.id}"), @l.balances("w:#{b.id}"), @l.balances(acct["id"]), @l.supply("crowns"), @l.supply("credits")]
    seq = @l.instance_variable_get(:@seq)
    @engine.save_all!
    @engine.shutdown!
    eboot
    assert_equal before, [@l.balances("w:c-aria"), @l.balances("w:c-bram"), @l.balances(acct["id"]), @l.supply("crowns"), @l.supply("credits")]
    assert_equal seq, @l.instance_variable_get(:@seq)
    assert_empty @l.audit
  end

  def test_legacy_purses_migrate_once
    eboot
    a = who("Aria")
    a.legacy_wallet = { "credits" => 450, "crowns" => 120 }
    @eco.migrate_wallet(a)
    @eco.migrate_wallet(a)
    assert_equal 450, a.balance("credits")
    assert_equal 120, a.balance("crowns")
    assert_nil(a.to_h["wallet"])
    clean!
  end

  # -- randomized ---------------------------------------------------------------------------------------

  def test_fuzz_keeps_every_invariant_and_reloads_identically
    eboot
    rng = Random.new(20_261_209)
    people = %w[Aria Bram Cass Dov].map { |n| who(n, "market:bank") }
    bank = @eco.pick_bank(people.first)
    accts = people.map { |p| @eco.open_account(p, bank) }
    people.each { |p| @eco.issue(to: p, cur: "crowns", amount: 5_000, source: "seed") }
    people.each { |p| @eco.issue(to: p, cur: "credits", amount: 50_000, source: "seed") }
    ok = 0
    600.times do |step|
      x, y = people.sample(2, random: rng)
      cur = rng.rand < 0.5 ? "crowns" : "credits"
      n = rng.rand(1..900)
      begin
        case rng.rand(9)
        when 0 then @eco.pay(from: x, to: y, cur: cur, amount: n, op: rng.rand < 0.2 ? "dup:#{rng.rand(20)}" : nil)
        when 1 then @eco.issue(to: x, cur: cur, amount: n, source: "fuzz")
        when 2 then @eco.destroy(from: x, cur: cur, amount: n, sink: "fuzz")
        when 3 then @eco.deposit(x, accts[people.index(x)], "crowns", n)
        when 4 then @eco.withdraw(x, accts[people.index(x)], "crowns", n)
        when 5
          assert_raises(RuntimeError) do
            @eco.atomic do
              @eco.pay(from: x, to: y, cur: cur, amount: [n, x.balance(cur)].min.clamp(1, 10**9))
              raise "abort"
            end
          end
        when 6 then @eco.exchange(x, "crowns", n, "credits", bank: bank)
        when 7
          gold = x.items.find { |i| i.proto_id == "market:silver_penny" && Gear::ItemData.qty(i) > 1 }
          @world.transfer(@g.split_stack(gold, 1), y, actor: x, reason: :give) if gold
        when 8 then @now += rng.rand(1..200_000)
        end
        ok += 1
      rescue ValidationError
        nil
      end
      next unless (step % 25).zero?

      @eco.flush_coins
      assert_empty @l.audit, "step #{step}"
      assert_empty @eco.coin_audit, "step #{step}"
    end
    clean!
    assert_operator ok, :>, 300
    state = people.map { |p| [@l.balances("w:#{p.id}"), p.balance("crowns")] } + accts.map { |a| @l.balances(a["id"]) } +
            [@l.supply("crowns"), @l.supply("credits")]
    @engine.save_all!
    @engine.shutdown!
    eboot
    people = %w[aria bram cass dov].map { |n| "c-#{n}" }
    after = people.map { |id| [@l.balances("w:#{id}"), nil] } + accts.map { |a| @l.balances(a["id"]) } +
            [@l.supply("crowns"), @l.supply("credits")]
    assert_equal state.map { |s| s.is_a?(Array) && s.size == 2 && s[1].is_a?(Integer) ? [s[0], nil] : s }, after
    assert_empty @l.audit
  end
end
