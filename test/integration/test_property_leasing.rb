# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../property_support"

# Leases (docs/PROPERTY.md#leases): offers, deposits in escrow, rent each
# period exactly once (online or offline, across restarts and downtime),
# grace, late fees, arrears and eviction, expiry and renewal, ending a
# lease, subletting, and the tenant's belongings held, never destroyed.
class TestPropertyLeasing < Minitest::Test
  include PropertySupport

  def lease(rent: 20, terms: "")
    @s = owner("Sam")
    @b = player("Bob", "estates:lane")
    give_money(@b, 500)
    assert_match(/You offer Bob a lease/, act(@s, "property lease rose to bob for #{rent} #{terms}"))
    assert_match(/You lease Rose Cottage/, act(@b, "property rent rose"))
    rose.st["lease"]
  end

  def week = hours(168)

  # Money in the purse account (what an offline character pays from; coins
  # carried are in their hands, which are not in the world).
  def purse(c, n)
    eco = @engine.economy
    eco.pay(from: c, to: eco.wallet_id_for(c.id), cur: "crowns", amount: n, type: "payment", fee: false)
  end

  # (no taxes, maintenance or services: the account holds only rent)
  QUIET = "configure_property_type :house, services: [], tax: nil, maintenance: nil\n"

  def pboot(extra = "", **kw) = super(QUIET + extra.to_s, **kw)

  def test_a_lease_takes_a_deposit_and_the_first_rent
    pboot
    seen = watch(:property_leased)
    l = lease
    assert_equal 500 - 20 - 20, crowns(@b)
    assert_equal 20, acct(rose), "the first rent, into the property's account"
    assert_equal 20, @engine.economy.ledger.balance("t:property_escrow", "crowns"), "the deposit, in escrow"
    assert_equal "c:c-bob", l["tenant"]
    assert_equal 1, seen[:property_leased].size
    assert_includes @ps.roles_of(@b, rose), "tenant"
    assert @ps.permit?(@b, "storage", room("estates:cottage"))
    refute @ps.permit?(@s, "enter", room("estates:cottage")), "the owner keeps only tenants, finances and sell"
    assert @ps.permit?(@s, "finances", room("estates:cottage"))
  end

  def test_rent_is_paid_each_period_once
    pboot
    lease
    5.times { @ps.sweep! }
    week
    assert_equal 40, acct(rose)
    assert_equal 2, rose.st["lease"]["paid"]
    10.times { @ps.sweep! }
    assert_equal 40, acct(rose), "sweeps in between charge nothing"
  end

  def test_an_offline_tenant_pays_from_their_purse_and_a_restart_pays_nothing_twice
    pboot
    lease
    purse(@b, 100)
    @engine.save_all!
    @world.extract_character(@b)
    week
    assert_equal 40, acct(rose), "paid while away"
    prestart
    assert_equal 40, acct(rose), "nothing again on start"
    prestart(hot: true)
    assert_equal 40, acct(rose)
  end

  def test_late_rent_then_eviction_holds_the_tenants_belongings
    pboot
    lease
    to(@b, "estates:cottage")
    give(@b, "estates:plank", 4)
    act(@b, "drop plank")
    give(@b, "estates:lamp")
    act(@b, "property furnish lamp")
    @engine.economy.adjust(@b, "crowns", -crowns(@b))
    seen = watch(:property_rent_late, :property_lease_expired, :property_evicted)
    week
    assert_equal 0, seen[:property_rent_late].size, "in its grace"
    hours(24)
    assert_equal 1, seen[:property_rent_late].size
    assert_equal 1, rose.st["lease"]["arrears"]
    assert_match(/You don.t manage/, act(player("Cid", "estates:lane"), "property lease rose evict"), "only those who manage it")
    week
    hours(24)
    assert_nil rose.st["lease"], "evicted after two periods in arrears"
    assert_equal 1, seen[:property_evicted].size
    assert_equal "estates:lane", @b.room.id, "shown out"
    held = room("estates:cottage").contents.select { |i| i.is_a?(YamiMUD::Item) }
    assert_equal %w[estates:lamp estates:plank], held.map(&:proto_id).sort, "nothing destroyed"
    assert(held.all? { |i| i["p_hold"] == "c-bob" })
    act(@b, "property reclaim")
    assert_equal 4, count_of(@b, "estates:plank")
    assert_equal 1, count_of(@b, "estates:lamp")
    assert_equal 40, acct(rose), "the first rent, and the deposit kept against what is owed"
    assert_equal 0, @engine.economy.ledger.balance("t:property_escrow", "crowns")
  end

  def test_the_owner_may_evict_a_tenant_in_arrears
    pboot
    lease
    @engine.economy.adjust(@b, "crowns", -crowns(@b))
    week
    hours(24)
    assert_match(/evicted/, act(@s, "property lease rose evict"))
    assert_nil rose.st["lease"]
  end

  def test_a_lease_expires_and_returns_the_deposit
    pboot("configure_lease_template :weekly, renew: false\n")
    lease(terms: "periods 2")
    week
    week
    assert_nil rose.st["lease"], "two periods, then over"
    assert_equal 500 - 20 - 20 - 20 + 20, crowns(@b), "the second rent paid, the deposit back"
  end

  def test_the_tenant_gives_it_up
    pboot
    lease
    assert_match(/The lease of Rose Cottage ends/, act(@b, "property lease rose end"))
    assert_nil rose.st["lease"]
    assert_equal 480, crowns(@b), "deposit back"
    assert_match(/isn't yours to end|isn't leased/, act(@s, "property lease rose end"))
  end

  def test_subletting_only_where_the_lease_allows
    pboot("configure_property_type :house, lease: :lodging\n")
    lease(terms: "every 24")
    c = player("Cid", "estates:lane")
    give_money(c, 200)
    assert_match(/You offer Cid a lease/, act(@b, "property lease rose to cid for 10 every 24"))
    act(c, "property rent rose")
    sub = rose.st["lease"]["sub"]
    assert_equal "c:c-cid", sub["tenant"]
    assert_includes @ps.roles_of(c, rose), "subtenant"
    before = crowns(@b)
    hours(24)
    assert_equal before - 20 + 10, crowns(@b), "pays the owner, is paid by the subtenant"
    act(@b, "property lease rose end")
    assert_nil rose.st["lease"]
    assert_equal 200 - 10 - 10 - 10 + 10, crowns(c), "the sublease ended with it, its deposit back"
  end

  def test_a_weekly_lease_cannot_be_sublet
    pboot
    lease
    player("Cid", "estates:lane")
    assert_match(/doesn't allow subletting/, act(@b, "property lease rose to cid for 10"))
  end

  def test_downtime_moves_rent_on
    pboot
    lease
    purse(@b, 100)
    @engine.save_all!
    @engine.shutdown!
    @t += 30 * 86_400
    tboot(@ppacks)
    @ps = @engine.properties
    assert_equal 20, acct(rose), "nothing charged for the downtime"
    assert_equal 0, rose.st["lease"]["arrears"].to_i
    week
    assert_equal 40, acct(rose)
  end
end
