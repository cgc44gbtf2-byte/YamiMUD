# frozen_string_literal: true

require "test_helper"
require_relative "test_economy_collateral_management"

# 0.22.1: nested units guard records independently (each savepoint puts back
# what it changed, the outer unit keeps its own changes), and trades put
# goods back without letting them merge away, whatever the nesting.
class TestEconomySavepoints < TestEconomyCollateralManagement
  public_instance_methods(true).grep(/\Atest_/).each { |m| undef_method(m) } # (only the tests below)

  def nest(record, value)
    @eco.atomic do
      @eco.guard(record)
      record["v"] = value
      yield if block_given?
    end
  end

  def swallow
    yield
  rescue RuntimeError
    nil
  end

  # -- guarded records ------------------------------------------------------------------------------

  def test_a_failed_inner_unit_puts_back_a_record_the_outer_unit_guarded_too
    full_boot
    rec = { "v" => 0, "list" => [] }
    @eco.atomic do
      @eco.guard(rec)
      rec["v"] = 1
      rec["list"] << "outer"
      swallow do
        @eco.atomic do
          @eco.guard(rec)
          rec["v"] = 2
          rec["list"] << "inner"
          raise "inner fails"
        end
      end
    end
    assert_equal({ "v" => 1, "list" => ["outer"] }, rec, "only the outer unit's change remains")
  end

  def test_three_levels_each_put_back_their_own
    full_boot
    rec = { "v" => 0 }
    order = []
    @eco.atomic do
      @eco.guard(rec)
      rec["v"] = 1
      @eco.atomic do
        @eco.guard(rec)
        rec["v"] = 2
        swallow do
          @eco.atomic do
            @eco.guard(rec)
            @eco.on_rollback { order << :third }
            rec["v"] = 3
            raise "third fails"
          end
        end
        assert_equal 2, rec["v"], "the third level is undone, the second stands"
        swallow do
          @eco.atomic do
            @eco.on_rollback { order << :fourth_a }
            @eco.on_rollback { order << :fourth_b }
            rec["v"] = 4 # (unguarded at this level: the guard above restores)
            @eco.guard(rec)
            raise "fourth fails"
          end
        end
      end
    end
    assert_equal 4, rec["v"], "a change made before guarding is the caller's to protect"
    assert_equal %i[third fourth_b fourth_a], order, "undo in reverse order, once each"
    rec2 = { "v" => 0 }
    assert_raises(RuntimeError) do
      @eco.atomic do
        @eco.guard(rec2)
        rec2["v"] = 1
        @eco.atomic do
          @eco.guard(rec2)
          rec2["v"] = 2
          @eco.atomic do
            @eco.guard(rec2)
            rec2["v"] = 3
          end
        end
        raise "outer fails"
      end
    end
    assert_equal({ "v" => 0 }, rec2, "the outer failure puts back everything, through every level")
  end

  def test_records_guarded_first_inside_a_successful_savepoint_go_back_with_the_outer_unit
    full_boot
    rec = { "v" => 0 }
    assert_raises(RuntimeError) do
      @eco.atomic do
        @eco.atomic do
          @eco.guard(rec)
          rec["v"] = 1
        end
        @eco.guard(rec)
        rec["v"] = 2
        raise "outer fails"
      end
    end
    assert_equal({ "v" => 0 }, rec)
  end

  def test_vehicle_ownership_is_guarded_per_savepoint
    full_boot
    vs = @engine.vehicles
    a, b, c = setup_people("Aria", "Bram", "Cy", room: "market:shopfront")
    jeep = @world.spawn("motorpool:jeep", into: a.room)
    vs.prepare(jeep)
    vs.set_owner(jeep, a)
    @eco.atomic do
      @eco.guard_vehicle(jeep)
      vs.set_owner(jeep, b)
      swallow do
        @eco.atomic do
          @eco.guard_vehicle(jeep)
          vs.set_owner(jeep, c)
          raise "inner fails"
        end
      end
    end
    assert_equal [vs.ref(b)], vs.owners(jeep), "Bram's, as the outer unit left it"
  end

  def test_events_of_a_failed_nested_unit_are_dropped
    full_boot
    heard = []
    @engine.events.subscribe(:economy_transaction, owner: :t) { |e| heard << e[:transaction]["id"] }
    a, b = setup_people("Aria", "Bram")
    heard.clear
    @eco.pay(from: a, to: b, cur: "crowns", amount: 3)
    one = heard.size # (what a single payment publishes)
    heard.clear
    @eco.atomic do
      @eco.pay(from: a, to: b, cur: "crowns", amount: 5)
      swallow do
        @eco.atomic do
          @eco.pay(from: a, to: b, cur: "crowns", amount: 7)
          @eco.atomic { @eco.pay(from: a, to: b, cur: "crowns", amount: 11) }
          raise "fails"
        end
      end
    end
    assert_operator one, :>=, 1
    assert_equal one, heard.size, "the 5 was heard; the 7 and the 11 never were"
    assert_equal 10_000 + 3 + 5, crowns(b), "Bram received the 3 and the 5 only (fees are Aria's)"
  end

  # (found by the savepoint fuzz) Change made by the outer unit, spent in
  # part by a nested unit that fails: the part goes back into it.
  def test_coins_split_off_change_come_back_when_a_nested_unit_fails
    full_boot
    a, b = setup_people("Aria", "Bram", room: "market:shopfront")
    @eco.atomic do
      @eco.pay(from: a, to: b, cur: "crowns", amount: 5)
      swallow do
        @eco.atomic do
          @eco.pay(from: a, to: b, cur: "crowns", amount: 7)
          raise "inner fails"
        end
      end
    end
    clean!
    @eco.atomic do
      @eco.pay(from: a, to: b, cur: "crowns", amount: 2)
      @eco.atomic do
        @eco.pay(from: a, to: b, cur: "crowns", amount: 3)
        swallow do
          @eco.atomic do
            @eco.pay(from: a, to: b, cur: "crowns", amount: 1)
            @eco.pay(from: b, to: a, cur: "crowns", amount: 1)
            raise "third level fails"
          end
        end
        @eco.pay(from: a, to: b, cur: "crowns", amount: 4)
      end
    end
    clean!
  end

  # (found by the savepoint fuzz) Payments and change at random depths,
  # failing at random levels, outermost included: coins and the ledger
  # agree after each. Change split inside a savepoint goes back into the
  # coins it came from (not into a stack set aside to be spent, and not
  # loose, to outlive them).
  def run_plan(plan, depth, a, b)
    return if depth >= plan.size

    fails, amt, back = plan[depth]
    swallow do
      @eco.atomic do
        @eco.pay(from: a, to: b, cur: "crowns", amount: amt)
        @eco.pay(from: b, to: a, cur: "crowns", amount: back) if back
        run_plan(plan, depth + 1, a, b)
        raise "fails" if fails
      end
    end
  end

  def test_nested_payments_with_change_keep_coins_and_ledger_in_step
    full_boot
    a, b = setup_people("Aria", "Bram", room: "market:shopfront")
    rng = Random.new((ENV["FUZZ_SEED"] || 7).to_i)
    300.times do |n|
      plan = Array.new(rng.rand(1..4)) { [rng.rand < 0.4, rng.rand(1..30), rng.rand < 0.4 ? rng.rand(1..30) : nil] }
      run_plan(plan, 0, a, b)
      @eco.flush_coins
      assert_empty @eco.coin_audit, "trial #{n}: #{plan.inspect}"
    end
    clean!
  end

  def test_appearance_changes_follow_savepoints
    full_boot
    app = @engine.appearance
    a, = setup_people("Aria")
    d = a.appearance_data
    @eco.atomic do
      app.change(a) { |x| x["d"] = "outer" }
      swallow do
        @eco.atomic do
          app.change(a) { |x| x["d"] = "inner" }
          raise "inner fails"
        end
      end
    end
    assert_equal "outer", d["d"]
  end

  # -- trades with partial stacks ----------------------------------------------------------------------

  def trade_partial(b, c, n: 2, have: 5)
    apples(b, have)
    apples(c, 1)
    tr = @eco.trades
    tr.invite(b, c)
    tr.invite(c, b)
    part = tr.offer_item(b, b.items.find { |i| i.proto_id == "ectest:apple" && !Gear::ItemData.reserved(i) }, n)
    [tr, part]
  end

  def test_a_refused_trade_of_part_of_a_stack_keeps_the_offered_part
    a, b, biz, shop = setup_loan
    c, = setup_people("Cy", room: "market:shopfront")
    tr, part = trade_partial(b, c)
    tr.offer_business(b, shop)
    l, = bs.offer_loan(biz, a, b, 500, "crowns", rate: "0", days: 3)
    bs.borrow(b, l["id"], businesses: [shop])
    tr.accept(b)
    assert_equal :refused, tr.accept(c)
    assert part.world, "the offered part still exists (it did not merge into Bram's other apples)"
    assert_equal b, part.location
    assert_equal tr.of(b).rsv, Gear::ItemData.reserved(part), "still reserved for the trade"
    assert_equal [5, 1], [apples_of(b), apples_of(c)]
    assert_equal 2, b.items.count { |i| i.proto_id == "ectest:apple" }, "the 3 and the offered 2, apart"
    tr.cancel(tr.of(b), "done")
    assert_equal 1, b.items.count { |i| i.proto_id == "ectest:apple" }, "cancelled: back in one stack"
    assert_equal 5, apples_of(b)
    assert(b.items.none? { |i| Gear::ItemData.reserved(i) })
    clean!
  end

  # 0.22.1 review: a move back that fails must not leave the part flagged
  # "merge later" (it could then never join a stack, nor be joined).
  def test_a_failed_move_back_does_not_leave_the_part_unmergeable
    a, b, biz, shop = setup_loan
    c, = setup_people("Cy", room: "market:shopfront")
    tr, part = trade_partial(b, c)
    tr.offer_business(b, shop)
    l, = bs.offer_loan(biz, a, b, 500, "crowns", rate: "0", days: 3)
    bs.borrow(b, l["id"], businesses: [shop])
    tr.accept(b)
    w = @world
    real = w.method(:transfer)
    w.define_singleton_method(:transfer) do |item, to, **kw|
      raise "injected: the move back fails" if item.equal?(part) && kw[:reason] == :admin
      real.call(item, to, **kw)
    end
    begin
      assert_equal :refused, tr.accept(c)
    ensure
      w.singleton_class.send(:remove_method, :transfer)
    end
    refute part.instance_variable_defined?(:@merge_later), "not left flagged after a failed move back"
  end

  def test_a_completed_trade_inside_a_failed_unit_gives_goods_and_money_back
    full_boot
    b, c = setup_people("Bram", "Cy", room: "market:shopfront")
    tr, = trade_partial(b, c)
    before = [crowns(b), crowns(c)]
    tr.offer_money(c, "crowns", 100)
    heard = []
    @engine.events.subscribe(:transferred, owner: "pack:test", transactional: true) { |e| heard << e[:entity].proto_id }
    assert_raises(RuntimeError) do
      @eco.atomic do
        tr.accept(b)
        assert_equal :done, tr.accept(c)
        raise "the larger unit fails"
      end
    end
    assert_nil tr.of(b), "the trade ended"
    assert_equal [5, 1], [apples_of(b), apples_of(c)]
    assert_equal before, [crowns(b), crowns(c)], "Cy's money is back in her hands"
    assert(b.items.none? { |i| Gear::ItemData.reserved(i) }, "no reservation for a trade that is gone")
    assert_equal 1, b.items.count { |i| i.proto_id == "ectest:apple" }, "the apples back in one stack"
    assert_empty heard, "packs heard nothing: nothing happened"
    assert_empty @eco.orphaned_holds
    clean!
  end

  def test_a_cancelled_trade_inside_a_failed_unit_releases_everything
    full_boot
    b, c = setup_people("Bram", "Cy", room: "market:shopfront")
    tr, = trade_partial(b, c)
    tr.offer_money(c, "crowns", 100)
    before = crowns(c)
    swallow do
      @eco.atomic do
        @world.move_actor(c, @world.room("market:square")) # (walks away: cancelled)
        raise "fails"
      end
    end
    assert_nil tr.of(b)
    assert_equal before + 100, crowns(c)
    assert_equal 5, apples_of(b)
    assert(b.items.none? { |i| Gear::ItemData.reserved(i) })
    assert_empty @eco.orphaned_holds
    clean!
  end

  def test_rollback_keeps_item_events_quiet_after_a_refund_inside_it
    full_boot
    b, c = setup_people("Bram", "Cy", room: "market:shopfront")
    tr, = trade_partial(b, c, n: 5, have: 5)
    tr.offer_money(c, "crowns", 100)
    heard = []
    @engine.events.subscribe(:transferred, owner: "pack:test", transactional: true) { |e| heard << e[:entity].proto_id }
    assert_raises(RuntimeError) do
      @eco.atomic do
        tr.accept(b)
        tr.accept(c)
        raise "fails"
      end
    end
    assert_empty heard, "the refunds made while rolling back must not let item moves through"
  end
end
