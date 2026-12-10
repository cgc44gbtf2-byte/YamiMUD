# frozen_string_literal: true

require "test_helper"
require_relative "test_economy_collateral_review"

# Collateral management (0.21.5): more collateral and some of it back
# (`bank pledge`, `bank release`, `business release`), what a loan must keep
# as it is repaid (basis loan or outstanding), loans saved by older versions
# brought up to date, and item events held for packs while a unit runs.
class TestEconomyCollateralManagement < TestEconomyCollateralReview
  TestEconomyCollateralReview.public_instance_methods(false).grep(/\Atest_/).each { |m| undef_method(m) }

  def test_more_collateral_answers_a_margin_call_and_what_isnt_needed_comes_back
    a, b, biz, shop = setup_loan(money: 1_000)
    l, = bs.offer_loan(biz, a, b, 1_000, "crowns", rate: "0", days: 30)
    bs.borrow(b, l["id"], businesses: [shop])
    # the business loses value: a margin call
    @eco.destroy(from: bs.account(shop), cur: "crowns", amount: 400, sink: "test")
    bs.sweep_loans!
    assert l["margin"]
    # answered: 5 gold more, pledged at the bank
    out = say_cmd(b, "bank pledge #{l['id']} 5 gold")
    assert_match(/You pledge 5 gold crowns more to loan #{l['id']}.*worth 11 gold crowns of 10 gold crowns needed/, out)
    assert_nil l["margin"], "the call is answered"
    assert_equal 500, @l.balance("e:loan:#{l['id']}", "crowns")
    # some back: only what isn't needed
    assert_match(/needs 10 gold crowns of collateral; without that it would have 6 gold crowns/, say_cmd(b, "bank release #{l['id']} 5 gold"))
    before = crowns(b)
    assert_match(/You take back 1 gold crown from loan/, say_cmd(b, "bank release #{l['id']} 1 gold"))
    assert_equal before + 100, crowns(b), "into his hands (he is at the bank)"
    # pledging something already pledged, or the wrong currency, is refused
    assert_match(/once/, say_cmd(b, "bank pledge #{l['id']} business Bram's Goods"))
    assert_match(/collateral money is in crowns/, say_cmd(b, "bank release #{l['id']} 5 credits"))
    # the bank may give back anything: the business, lien lifted
    assert_match(/gives back Bram's Goods/, say_cmd(a, "business release #{l['id']} business Bram's Goods"))
    assert_nil shop["lien"]
    bs.withdraw(shop, b, "crowns", 600) # (no longer collateral)
    clean!
    assert_empty @eco.orphaned_holds
  end

  def test_collateral_can_follow_what_is_still_owed
    a, b, biz, = setup_loan(money: 0)
    sword = thing(b)
    # basis "outstanding": repaying half frees half
    out = say_cmd(a, "business lend Bram 10 gold days 5 basis outstanding")
    assert_match(/less as it is repaid/, out)
    l1 = bs.loans(biz).values.find { |o| o["state"] == "offered" }
    assert_equal "outstanding", l1["basis"]
    bs.borrow(b, l1["id"], money: [["crowns", 1_000]])
    bs.repay(b, l1["id"], 500)
    assert_equal 500, bs.required_collateral(l1)
    say_cmd(b, "bank release #{l1['id']} 5 gold")
    assert_equal 500, @l.balance("e:loan:#{l1['id']}", "crowns"), "half back"
    bs.repay(b, l1["id"], 500)
    assert_equal "repaid", l1["state"]
    # basis "loan" (the default): all of it stays until the loan is repaid
    l2, = bs.offer_loan(biz, a, b, 1_000, "crowns", rate: "0", days: 5)
    assert_equal "loan", l2["basis"]
    bs.borrow(b, l2["id"], money: [["crowns", 1_000]], goods: [sword])
    bs.repay(b, l2["id"], 900)
    assert_equal 1_000, bs.required_collateral(l2)
    assert_raises(ValidationError) { bs.release_part(b, biz, l2, [:money, 500]) }
    bs.release_part(b, biz, l2, sword.id) # (the sword is beyond what is needed)
    assert_equal b, sword.location
    # the bank's policy decides offers that don't say
    base = bs.settings
    bs.define_singleton_method(:settings) { base.merge("collateral_basis" => "outstanding") }
    l3, = bs.offer_loan(biz, a, @people_c ||= setup_people("Cy").first, 100, "crowns", rate: "0", days: 5)
    assert_equal "outstanding", l3["basis"]
    clean!
  end

  # Loans saved by 0.21.0 (unsecured) and 0.21.1-0.21.2 (goods pledged without their value).
  def test_loans_saved_by_older_versions_are_brought_up_to_date
    a, b, biz, = setup_loan(money: 0)
    c, d = setup_people("Cy", "Dee", room: "market:shopfront")
    sword = thing(d)
    l_old, = bs.offer_loan(biz, a, b, 500, "crowns", rate: "0", days: 2)
    bs.borrow(b, l_old["id"], money: [["crowns", 500]])
    l_goods, = bs.offer_loan(biz, a, d, bs.appraise(sword, "crowns", d.room), "crowns", rate: "0", days: 30)
    bs.borrow(d, l_goods["id"], goods: [sword])
    l_offer, = bs.offer_loan(biz, a, c, 300, "crowns", rate: "0", days: 2)
    bram_id = b.id
    @engine.save_all!
    @engine.shutdown!
    # rewrite the file as 0.21.0-0.21.2 left it
    doc = @engine.store.read_json(Economy::Businesses::FILE)
    doc["format"] = 1
    loans = doc["businesses"][biz["id"]]["loans"]
    loans[l_old["id"]].delete("pledge") # (0.21.0: unsecured)
    loans[l_old["id"]].delete("secured")
    loans[l_offer["id"]].delete("secured")
    loans.each_value { |l| l.delete("basis") }
    loans[l_goods["id"]]["pledge"]["items"].each { |e| e.pop } # (0.21.1: no value)
    @engine.store.write_json(Economy::Businesses::FILE, doc)
    eboot(%w[example worldkit rpg resources equipment combat vehicles economy ectest])
    biz = bs.get(biz["id"])
    lo = bs.loans(biz)[l_old["id"]]
    lg_ = bs.loans(biz)[l_goods["id"]]
    lf = bs.loans(biz)[l_offer["id"]]
    assert_equal "unsecured", lo["legacy"]
    assert_equal 0, lo["secured"]
    assert_equal 300, lf["secured"], "the offer asks today's collateral"
    assert_operator lg_["pledge"]["items"].first[3], :>, 0, "the pledged sword valued again"
    assert_equal %w[loan], bs.loans(biz).values.map { |l| l["basis"] }.uniq
    bs.sweep_loans!
    assert_nil lg_["margin"], "a fully secured loan isn't called for collateral it has"
    @engine.save_all!
    assert_equal 2, @engine.store.read_json(Economy::Businesses::FILE)["format"], "saved in the new format"
    # the unsecured one, due unpaid: a default, as it was made
    @now += 3 * 86_400
    bs.sweep_loans!
    assert_equal "defaulted", lo["state"]
    assert_equal 1, bs.record_of(bram_id)["defaults"], "on Bram's record (he is away)"
    clean!
  end

  # Packs hear item events only for units that succeed; the engine at once.
  def test_item_events_reach_packs_only_when_the_unit_succeeds
    full_boot
    a, = setup_people("Aria")
    heard = []
    engine_heard = []
    @engine.events.subscribe(:transferred, owner: "pack:test", transactional: true) { |e| heard << [:moved, e[:entity].id] }
    @engine.events.subscribe(:entity_spawned, owner: "pack:test", transactional: true) { |e| heard << [:spawned, e[:entity].id] }
    @engine.events.subscribe(:entity_destroyed, owner: "pack:test", transactional: true) { |e| heard << [:destroyed, e[:entity].id] }
    @engine.events.subscribe(:transferred, owner: :test_engine) { |e| engine_heard << e[:entity].id }
    sword = thing(a)
    heard.clear
    assert_raises(RuntimeError) do
      @eco.atomic do
        @eco.vault.put(sword, ref: "test", owner: a.id)
        @eco.pay(from: a, to: setup_people("Bo").first, cur: "crowns", amount: 37) # (coins made and taken)
        assert_empty heard, "nothing while the unit runs"
        raise "boom"
      end
    end
    assert_empty heard, "nothing for a unit that failed"
    refute_empty engine_heard, "the engine heard at once (stacking, reservations)"
    @eco.atomic { @eco.vault.put(sword, ref: "test2", owner: a.id) }
    assert_includes heard, [:moved, sword.id], "heard once it succeeded"
    # in order: a coin made inside a unit and merged away as it finishes is heard made, then gone
    heard.clear
    @eco.atomic { @eco.pay(from: a, to: @world.character("bo"), cur: "crowns", amount: 37) }
    made = heard.select { |k, _| k == :spawned }.map(&:last)
    heard.each_with_index do |(k, id), i|
      next unless k == :destroyed && made.include?(id)

      assert_operator heard.index([:spawned, id]), :<, i, "spawned before destroyed"
    end
    @eco.vault.release(sword, a)
    clean!
  end
  def apples_of(c) = c.items.select { |i| i.proto_id == "ectest:apple" }.sum { |i| Gear::ItemData.qty(i) }

  # (review of 0.21.5) A refused trade gave stackable items away: they had
  # joined the receiver's stack inside the unit, so the trade's own rollback
  # found nothing to give back. And that rollback ran outside the unit, so
  # packs heard items come back that they never saw leave.
  def test_a_refused_trade_gives_every_item_back_and_packs_hear_nothing
    a, b, biz, shop = setup_loan
    c, = setup_people("Cy", room: "market:shopfront")
    apples(b, 3)
    apples(c, 2)
    sword = thing(b)
    heard = []
    @engine.events.subscribe(:transferred, owner: "pack:test", transactional: true) { |e| heard << e[:entity].id }
    tr = @eco.trades
    tr.invite(b, c)
    tr.invite(c, b)
    tr.offer_item(b, b.items.find { |i| i.proto_id == "ectest:apple" }, 3)
    tr.offer_item(b, sword)
    tr.offer_business(b, shop)
    tr.offer_money(c, "crowns", 100)
    l, = bs.offer_loan(biz, a, b, 500, "crowns", rate: "0", days: 3)
    bs.borrow(b, l["id"], businesses: [shop]) # (pledged while on offer: the trade will be refused at the end)
    heard.clear
    tr.accept(b)
    assert_equal :refused, tr.accept(c)
    assert_equal [3, 2], [apples_of(b), apples_of(c)], "the apples stay Bram's"
    assert_equal b, sword.location
    assert_equal tr.of(b).rsv, Gear::ItemData.reserved(sword), "still offered (the trade is open)"
    assert_empty heard, "packs heard nothing: nothing happened"
    # the same trade without the business goes through, stacks joined once
    tr.remove(b, "3")
    tr.accept(b)
    assert_equal :done, tr.accept(c)
    assert_equal [0, 5], [apples_of(b), apples_of(c)]
    assert_equal 1, c.items.count { |i| i.proto_id == "ectest:apple" }, "one stack"
    refute_empty heard
    clean!
  end

  # (found by the finance fuzz, 0.21.6) A trade cancelled inside a unit that
  # then failed: the unit rolled the refund back into an escrow whose trade
  # was gone, until its owner logged in again.
  def test_a_trade_cancelled_inside_a_failed_unit_still_returns_the_money
    _a, b, = setup_loan
    c, = setup_people("Cy", room: "market:shopfront")
    tr = @eco.trades
    tr.invite(b, c)
    tr.invite(c, b)
    before = c.balance("crowns")
    tr.offer_money(c, "crowns", 100)
    assert_equal before - 100, c.balance("crowns")
    begin
      @eco.atomic do
        @world.move_actor(c, @world.room("market:square")) # (walks away: the trade ends)
        raise "abort"
      end
    rescue RuntimeError
      nil
    end
    assert_nil tr.of(c)
    assert_equal before, c.balance("crowns"), "the 100 came back, rollback or not"
    assert_empty @eco.orphaned_holds
    clean!
  end

  # (review of 0.21.6) A trade refused inside a larger unit that goes on to
  # succeed: the refusal used to undo nothing (the outer unit decided), so
  # the money and the goods changed hands and packs heard it.
  def test_a_trade_refused_inside_a_larger_unit_moves_nothing
    a, b, biz, shop = setup_loan
    c, = setup_people("Cy", room: "market:shopfront")
    apples(b, 3)
    apples(c, 2)
    heard = []
    @engine.events.subscribe(:transferred, owner: "pack:test", transactional: true) { |e| heard << e[:entity].id }
    tr = @eco.trades
    tr.invite(b, c)
    tr.invite(c, b)
    tr.offer_item(b, b.items.find { |i| i.proto_id == "ectest:apple" }, 3)
    tr.offer_business(b, shop)
    tr.offer_money(c, "crowns", 100)
    l, = bs.offer_loan(biz, a, b, 500, "crowns", rate: "0", days: 3)
    bs.borrow(b, l["id"], businesses: [shop])
    heard.clear
    was = [b.balance("crowns"), c.balance("crowns")]
    r = nil
    @eco.atomic do
      tr.accept(b)
      r = tr.accept(c)
    end
    assert_equal :refused, r
    assert_equal [3, 2], [apples_of(b), apples_of(c)]
    assert_equal was, [b.balance("crowns"), c.balance("crowns")], "no money changed hands"
    assert_equal({ b.id => 100 }, shop["owners"])
    refute_nil tr.of(b), "the trade is still open"
    assert_empty heard
    tr.cancel(tr.of(b), "done")
    assert_equal was[1] + 100, c.balance("crowns"), "Cy's offer came back"
    assert_empty @eco.orphaned_holds
    clean!
  end

  # (review of 0.21.5) A loan made unsecured took collateral it could never settle.
  def test_an_unsecured_legacy_loan_takes_no_collateral
    a, b, biz, = setup_loan(money: 0)
    l, = bs.offer_loan(biz, a, b, 500, "crowns", rate: "0", days: 2)
    bs.borrow(b, l["id"], money: [["crowns", 500]])
    l["legacy"] = "unsecured" # (as the migration leaves a loan from 0.21.0, here with money already pledged)
    l["secured"] = 0
    assert_match(/made unsecured; it takes no collateral/, say_cmd(b, "bank pledge #{l['id']} 1 gold"))
    # falls due unpaid: a default, and what was pledged goes back (nothing stays under it)
    @eco.pay(from: b, to: a, cur: "crowns", amount: crowns(b))
    @world.move_actor(b, @world.room("market:square"))
    @now += 3 * 86_400
    bs.sweep_loans!
    assert_equal "defaulted", l["state"]
    refute(@l.exist?("e:loan:#{l['id']}") && @l.balance("e:loan:#{l['id']}", "crowns").positive?, "no money left in escrow")
    @world.move_actor(b, @world.room("market:shopfront"))
    collect(b)
    assert_equal 500, crowns(b), "the pledge came back to him"
    clean!
    assert_empty @eco.orphaned_holds
  end

  # (review of 0.21.5) A release checks that what it gives back is still held for that loan.
  def test_a_release_checks_the_collateral_is_still_held_for_the_loan
    a, b, biz, = setup_loan(money: 0)
    sword = thing(b)
    l, = bs.offer_loan(biz, a, b, 500, "crowns", rate: "0", days: 5)
    bs.borrow(b, l["id"], goods: [sword], money: [["crowns", 500]])
    @eco.vault.refile(sword, "elsewhere") # (re-filed meanwhile, by whatever means)
    e = assert_raises(ValidationError) { bs.release_part(a, biz, l, sword.id, by_bank: true) }
    assert_match(/no longer held for loan/, e.message)
    assert_equal "escrow:store", sword.location.id, "nothing delivered"
    assert_equal "elsewhere", @eco.vault.records.dig(sword.id, "ref")
    @eco.vault.refile(sword, "loan:#{l['id']}")
    l["pledge"]["money"] = 900 # (a pledge record that says more than the escrow holds)
    assert_match(/holds 5 gold crowns of pledged money/, assert_raises(ValidationError) { bs.release_part(a, biz, l, [:money, 800], by_bank: true) }.message)
    assert_equal 500, @l.balance("e:loan:#{l['id']}", "crowns")
    l["pledge"]["money"] = 500
    bs.release_part(a, biz, l, sword.id, by_bank: true)
    assert_equal b, sword.location
    clean!
  end
end
