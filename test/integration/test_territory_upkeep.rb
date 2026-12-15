# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../territory_support"

# Territory upkeep (docs/TERRITORY.md#upkeep): paid from the treasury each
# period, exactly once, whatever the sweep interval, restarts and hot
# reboots; grace, failures and their consequences (influence, suspension,
# abandonment); restoration; downtime that neither skips upkeep nor makes
# periods fall due all at once; influence, activity, markers and stocked
# resources as upkeep; pack upkeep rules.
class TestTerritoryUpkeep < Minitest::Test
  include TerritorySupport

  def found(name = "Brookend", where = "marches:fields", who: "Alice", money: 500)
    a = player(who, where)
    give_money(a, money)
    give(a, "marches:survey_stake")
    assert_match(/You found #{name}/, act(a, "territory found settlement #{name}"))
    [a, @ts.find_holding(name)]
  end

  def fund(a, n) = act(a, "territory treasury brookend deposit #{n}")

  def test_upkeep_is_paid_from_the_treasury_once_a_period
    tboot
    a, h = found
    fund(a, 10)
    seen = watch(:territory_upkeep_paid)
    hours(23)
    assert_equal 10, treasury(h)
    hours(2)
    assert_equal 8, treasury(h), "the first period, at its time"
    10.times { @ts.sweep! } # (sweeps and looks in between change nothing)
    @ts.settle_upkeep!(h)
    assert_equal 8, treasury(h)
    hours(24)
    assert_equal 6, treasury(h)
    assert_equal 2, seen[:territory_upkeep_paid].count { |e| e[:territory] == h.id }
    assert_equal 2, h.st.dig("upkeep", "n")
    assert_equal 42.0, h.stat("stability"), "the type's rules: +1 stability per period paid"
  end

  def test_the_same_whatever_the_sweep_interval
    pack("tfast", "territory_policy sweep: 5\n")
    tboot(PACKS + %w[tfast])
    a, h = found
    fund(a, 20)
    (72 * 60).times { advance(60) }
    assert_equal 14, treasury(h), "three periods: six, however often it is worked out"
  end

  def test_a_period_is_paid_once_across_restarts_and_hot_reboots
    tboot
    a, h = found
    fund(a, 20)
    id = h.id
    hours(25)
    assert_equal 18, treasury(h)
    trestart
    assert_equal 18, treasury(t(id)), "not paid again on start"
    trestart(PACKS, {}, hot: true)
    assert_equal 18, treasury(t(id))
    hours(24)
    assert_equal 16, treasury(t(id))
  end

  def test_an_upkeep_payment_already_made_is_not_made_again
    tboot
    a, h = found
    fund(a, 20)
    up = h.st["upkeep"]
    op = "territory:#{h.id}:upkeep:#{up['n'].to_i + 1}:#{h.st['since']}"
    # (as if the payment went through and the game stopped before the period moved on)
    eco = @engine.economy
    eco.atomic { eco.destroy(from: @ts.treasury_account(h), cur: "crowns", amount: 2, sink: "territory_upkeep", op: op) }
    assert_equal 18, treasury(h)
    hours(25)
    assert_equal 18, treasury(h), "the economy never takes the same operation twice"
    assert_equal 1, h.st.dig("upkeep", "n")
  end

  def test_unpaid_upkeep_has_a_grace_then_consequences
    tboot
    _a, h = found
    failed = watch(:territory_upkeep_failed, :territory_suspended, :territory_abandoned, :territory_upkeep_due)
    hours(25)
    assert_equal 1, failed[:territory_upkeep_due].size, "due, and warned once"
    assert_equal 0, h.st.dig("upkeep", "arrears").to_i, "still in its grace"
    hours(24)
    assert_equal 1, h.st.dig("upkeep", "arrears")
    assert_equal 10.0, h.stat("influence")
    refute h.suspended?
    hours(24)
    assert_equal 2, h.st.dig("upkeep", "arrears")
    assert h.suspended?, "suspended after two"
    assert_equal 1, failed[:territory_suspended].size
    hours(48)
    assert_equal "abandoned", h.state, "abandoned after four"
    assert_nil h.controller
    assert_equal 1, failed[:territory_abandoned].size
    assert_equal "abandoned", h.st["history"].map { |e| e["event"] == "state" ? e["to"] : nil }.compact.last
  end

  def test_paying_again_restores_a_suspended_territory
    tboot
    a, h = found
    hours(73)
    assert h.suspended?
    a2 = player("Ann", "marches:fields")
    give_money(a2, 50)
    act(a2, "territory treasury brookend deposit 20")
    hours(24)
    refute h.suspended?, "restored by the next payment"
    assert_equal 0, h.st.dig("upkeep", "arrears")
    assert(h.st["history"].any? { |e| e["event"] == "restored" })
    assert a
  end

  def test_the_holder_may_pay_early_in_its_grace
    tboot
    a, h = found
    hours(25)
    assert_equal 0, h.st.dig("upkeep", "n").to_i
    fund(a, 5)
    assert_match(/upkeep of Brookend is paid/, act(a, "territory upkeep brookend pay"))
    assert_equal 3, treasury(h)
    assert_match(/Nothing is due yet/, act(a, "territory upkeep brookend pay"))
  end

  def test_downtime_moves_upkeep_on_instead_of_charging_it_all
    tboot
    a, h = found
    fund(a, 100)
    id = h.id
    hours(1)
    @engine.save_all!
    @engine.shutdown!
    @t += 30 * 86_400 # (down for thirty days)
    tboot
    h = t(id)
    assert_equal 100, treasury(h), "nothing charged for the downtime"
    assert_equal 0, h.st.dig("upkeep", "arrears").to_i
    hours(24)
    assert_equal 98, treasury(h), "then one period, when it falls due"
  end

  def test_downtime_upkeep_can_be_charged_but_only_a_few_periods_at_a_time
    pack("tdown", "territory_policy downtime_upkeep: true, max_catchup: 2\n")
    tboot(PACKS + %w[tdown])
    a, h = found
    fund(a, 100)
    id = h.id
    @engine.save_all!
    @engine.shutdown!
    @t += 5 * 86_400
    tboot(PACKS + %w[tdown])
    h = t(id)
    assert_equal 96, treasury(h), "two periods at the start's sweep"
    advance(60)
    assert_equal 92, treasury(h), "two more at the next"
  end

  def test_influence_activity_markers_and_resources_as_upkeep
    pack("tkinds", <<~RUBY)
      configure_territory_type :settlement, upkeep: { amount: 0, influence: 5, activity: 30, markers: %w[marches:boundary_stone],
                                                      resources: { "marches:survey_stake" => 2 }, every: 24, grace: 0 }
    RUBY
    tboot(PACKS + %w[tkinds])
    a, h = found
    seen = watch(:territory_upkeep_failed)
    mine = -> { seen[:territory_upkeep_failed].select { |e| e[:territory] == h.id } }
    hours(25)
    assert_match(/boundary stone/, mine.().last[:why], "no marker stands in it")
    @world.spawn("marches:boundary_stone", into: room("marches:fields"))
    hours(24)
    assert_match(/survey stake/, mine.().last[:why], "nothing stocked at its seat")
    2.times { @world.spawn("marches:survey_stake", into: room("marches:fields")) }
    before = h.stat("influence")
    @world.move_actor(a, room("marches:crossroads"))
    @world.move_actor(a, room("marches:fields")) # (a member's presence)
    hours(24)
    assert_equal 2, mine.().size, "paid this time"
    assert_equal before - 5, h.stat("influence")
    assert_equal 0, floor_count("marches:fields", "marches:survey_stake"), "its stock used"
    @world.move_actor(a, room("marches:crossroads"))
    2.times { @world.spawn("marches:survey_stake", into: room("marches:fields")) }
    hours(48)
    assert_match(/nobody of Alice has been there/, mine.().last[:why])
  end

  def test_a_pack_rule_can_waive_or_change_upkeep
    pack("trule", <<~RUBY)
      territory_upkeep_rule(:festival) { |t, due, _api| t.stat("prosperity") >= 80 ? false : due.merge("amount" => 1) }
      configure_territory_type :settlement, upkeep: { amount: 2, every: 24, grace: 0, rule: :festival }
    RUBY
    tboot(PACKS + %w[trule])
    a, h = found
    fund(a, 10)
    hours(25)
    assert_equal 9, treasury(h), "the rule halves it"
    @ts.set_stat!(h, "prosperity", 90)
    hours(24)
    assert_equal 9, treasury(h), "and waives it in good times"
  end
end
