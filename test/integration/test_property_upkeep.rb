# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../property_support"

# Taxes, maintenance, services and finances (docs/PROPERTY.md#taxes-and-maintenance):
# paid from the property's account each period exactly once, to the
# territory's treasury or out of the economy; failures lower its
# condition and value; insurance; exemptions; statements; restarts and
# downtime charge nothing twice.
class TestPropertyUpkeep < Minitest::Test
  include PropertySupport

  def funded(n = 100)
    s = owner("Sam")
    act(s, "property finances rose deposit #{n}")
    s
  end

  def day = hours(24)

  def test_taxes_go_to_the_territory_and_maintenance_out_of_the_economy
    pboot
    s = funded
    seen = watch(:property_tax_paid, :property_charge_paid)
    day
    tax = 4 # (1% of 400)
    assert_equal tax, @engine.economy.ledger.balance("t:ward", "crowns"), "the lane's territory collects the tax"
    assert_equal 100 - tax - 2 - 1 - 2, acct(rose), "tax, maintenance, utilities, insurance"
    assert_equal 2, @engine.economy.ledger.balance("t:lane_insurers", "crowns"), "the insurer's premium"
    assert_equal 1, seen[:property_tax_paid].size
    assert_match(/Finances of Rose Cottage/, act(s, "property finances rose"))
    assert(rose.st["statement"].any? { |e| e["what"] == "tax" })
  end

  def test_each_period_is_charged_once_across_restarts
    pboot
    funded
    day
    left = acct(rose)
    10.times { @ps.sweep! }
    prestart
    assert_equal left, acct(rose)
    prestart(hot: true)
    assert_equal left, acct(rose)
    day
    assert_equal left - 9, acct(rose)
  end

  def test_a_charge_paid_but_not_yet_saved_isnt_paid_again
    pboot
    funded
    before = Marshal.load(Marshal.dump(rose.st["charges"]))
    day
    left = acct(rose)
    rose.st["charges"] = before # (the ledger committed; the property's state was lost in a crash)
    @ps.sweep!
    assert_equal left, acct(rose), "the ledger remembers each period's payment"
    assert_equal 1, rose.st["charges"]["tax"]["n"]
    assert_equal 1, rose.st["statement"].count { |e| e["what"] == "tax" }, "and the statement shows it once"
  end

  def test_downtime_isnt_charged
    pboot
    funded
    @engine.save_all!
    @engine.shutdown!
    @t += 20 * 86_400
    tboot(@ppacks)
    @ps = @engine.properties
    assert_equal 100, acct(rose)
    day
    assert_equal 91, acct(rose)
  end

  def test_unpaid_maintenance_lowers_condition_and_value_unless_insured
    pboot("configure_property_type :house, services: []\n")
    owner("Sam")
    value = @ps.appraisal(rose)
    seen = watch(:property_maintenance_failed)
    hours(24 + 49)
    assert_equal 1, seen[:property_maintenance_failed].size
    assert_equal 90.0, rose.condition
    assert_equal (value * 0.9).round, @ps.appraisal(rose)
  end

  def test_insurance_pays_failed_maintenance
    pboot("configure_property_type :house, services: %w[insurance], tax: nil, maintenance: { amount: 30, every: 24, grace: 48, failures: { condition: -10 } }\n")
    s = owner("Sam")
    act(s, "property finances rose deposit 10") # (premiums, but not the costly upkeep)
    @engine.economy.issue(to: @engine.economy.treasury!("t:lane_insurers"), cur: "crowns", amount: 100, source: "test", force: true)
    hours(24 + 49)
    assert_equal 100.0, rose.condition, "insured"
    assert(rose.st["statement"].any? { |e| e["what"] == "maintenance_insured" })
  end

  def test_exempt_owners_pay_no_tax
    pboot
    @ps.grant!(nil, rose, ["gov:lane"])
    @engine.economy.issue(to: @ps.account(rose), cur: "crowns", amount: 100, source: "test", force: true)
    day
    assert_equal 0, @engine.economy.ledger.balance("t:ward", "crowns")
    assert_equal 95, acct(rose), "maintenance and services still"
  end

  def test_only_finances_take_money_out
    pboot
    s = funded
    b = player("Bob", "estates:lane")
    assert_match(/don't manage the finances/, act(b, "property finances rose withdraw 10"))
    assert_match(/account holds/, act(s, "property finances rose withdraw 1000"))
    act(s, "property finances rose withdraw 10")
    assert_equal 90, acct(rose)
  end
end
