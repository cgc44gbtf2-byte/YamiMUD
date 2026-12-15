# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../territory_support"

# Territory and resource extraction (docs/TERRITORY.md#resource-rights):
# extraction and machine policies, re-checked during manual cycles and
# every time a machine is worked out; royalties paid to the treasury in
# the same transaction as the delivery (none if it fails); quotas;
# reserved deposits; and changes of control that leave deposits and
# machines exactly as they were.
class TestTerritoryExtraction < Minitest::Test
  include TerritorySupport

  PACKS = TerritorySupport::WITH_EXTRACTION

  CLAIM = <<~RUBY
    extraction_policy base_chance: 1.0, min_chance: 1.0, max_chance: 1.0, crit_chance: 0.0, machine_tick: 60, quality_skill: 10000
    extraction_activity :drilling, name: "Drilling", categories: %w[ore stone]
    configure_extraction_machine :steam_drill, activity: :drilling, categories: %w[ore stone], cost: { amount: 0 }
    configure_deposit_type :iron_vein, quality: { common: 1 }
    territory_type :claim, name: "Mining claim", level: 2, claimable: true, cost: { amount: 0 }
    territory :quarry_claim, type: :claim, name: "The Quarry Claim", rooms: %w[wilds:quarry]
  RUBY

  def eboot(extra = "")
    pack("tclaim", CLAIM + extra)
    tboot(PACKS + %w[tclaim])
    @q = t("quarry_claim")
  end

  def minutes(n, step: 60) = (n * 60 / step).to_i.times { advance(step) }

  def holder(name = "Hal")
    h = player(name, "wilds:quarry")
    give_money(h, 100)
    assert_match(/held by #{name}/, act(h, "territory claim"))
    h
  end

  def drill_for(c, fuel: 5)
    drill = @world.spawn("wilds:drill", into: room("wilds:quarry"))
    fuel.times { give(c, "wilds:coal") }
    assert_match(/install/, act(c, "machine install drill on vein"))
    assert_match(/add/, act(c, "machine refuel drill"))
    drill
  end

  def test_members_only_extraction_is_checked_every_cycle
    eboot
    h = holder
    a = miner("Alice")
    act(h, "territory policy quarry extraction members")
    assert_match(/does not allow you to take resources/, act(a, "mine vein"))
    assert_equal 0, ore_total(a)
    act(h, "territory policy quarry extraction public")
    act(a, "mine vein x5")
    work(12)
    got = ore_total(a)
    assert_operator got, :>, 0
    act(h, "territory policy quarry extraction members") # (mid-way)
    work(60)
    assert_equal got, ore_total(a), "the next cycle is refused"
    assert_match(/does not allow you to take resources/, heard(a))
  end

  def test_royalties_go_to_the_treasury_with_the_delivery
    eboot
    h = holder
    @q.st["policies"] = { "extraction" => { "default" => "allow", "royalty" => { "amount" => 1 } } }
    a = miner("Alice")
    give_money(a, 50)
    act(a, "mine vein")
    work(12)
    took = ore_total(a)
    assert_operator took, :>, 0
    assert_equal took, treasury(@q), "a crown a unit"
    assert_equal 50 - took, crowns(a)
    act(a, "stop")
    took = count_of(a, "wilds:iron_ore") + count_of(a, "wilds:copper_ore")
    give(h, "wilds:pickaxe")
    act(h, "mine vein")
    work(12)
    assert_operator count_of(h, "wilds:iron_ore") + count_of(h, "wilds:copper_ore"), :>, 0
    assert_equal took, treasury(@q), "its holder pays no royalty"
    assert_equal 50 - took, crowns(a)
  end

  def test_a_royalty_that_cant_be_paid_delivers_nothing
    eboot
    holder
    @q.st["policies"] = { "extraction" => { "default" => "allow", "royalty" => { "amount" => 5 } } }
    a = miner("Alice")
    give_money(a, 3)
    before = qty("quarry_vein")
    act(a, "mine vein")
    work(12)
    assert_equal 0, ore_total(a)
    assert_equal before, qty("quarry_vein"), "nothing taken from the deposit"
    assert_equal 3, crowns(a)
    assert_equal 0, treasury(@q)
    assert_match(/royalty/, heard(a))
  end

  def test_quotas_limit_what_each_may_take
    eboot
    holder
    @q.st["policies"] = { "extraction" => { "default" => "allow", "quota" => 3 } }
    a = miner("Alice")
    act(a, "mine vein x20")
    work(240)
    took = ore_total(a)
    assert_operator took, :>=, 3
    assert_operator took, :<, 7, "stopped once the quota was reached"
    assert_match(/taken all The Quarry Claim allows/, heard(a))
    advance(86_400)
    act(a, "mine vein")
    work(12)
    assert_operator ore_total(a), :>, took, "a new window"
  end

  def test_reserved_deposits_are_for_the_holders_people
    eboot
    h = holder
    @q.st["policies"] = { "extraction" => { "default" => "allow", "reserved" => ["quarry_vein"] } }
    a = miner("Alice")
    assert_match(/keeps that for its own people/, act(a, "mine vein"))
    act(h, "territory invite alice extraction to quarry")
    @q.st["policies"]["extraction"]["allow"] = ["permit"]
    act(a, "mine vein")
    work(12)
    assert_operator ore_total(a), :>, 0, "a permit named in the rule opens it"
  end

  def test_machines_are_rechecked_and_stop_when_the_land_changes_hands
    eboot
    a = player("Alice", "wilds:quarry")
    drill = drill_for(a)
    act(a, "machine start drill")
    minutes(30)
    made = @ex.machine_status(drill)["stored"]
    assert_operator made, :>, 0
    h = holder
    act(h, "territory policy quarry machines members")
    minutes(30)
    st = @ex.machine_status(drill)
    refute st["running"], "the new holder's policy stops the machine"
    assert_equal made, st["stored"]
    assert_match(/does not allow machines/, act(a, "machine start drill"))
    act(h, "territory invite alice machines to quarry")
    @q.st["policies"]["machines"] = { "default" => "deny", "allow" => %w[members permit] }
    assert_match(/starts/, act(a, "machine start drill"))
  end

  def test_machine_royalties_are_running_costs
    eboot
    holder
    @q.st["policies"] = { "machines" => { "default" => "allow", "royalty" => { "amount" => 1 } } }
    a = player("Alice", "wilds:quarry")
    give_money(a, 100)
    drill = drill_for(a)
    act(a, "machine start drill")
    minutes(60)
    made = @ex.machine_status(drill)["stored"]
    assert_operator made, :>, 0
    assert_equal made, treasury(@q), "a crown for every unit it took"
    assert_equal 100 - made, crowns(a)
  end

  def test_changes_of_control_leave_deposits_and_machines_as_they_were
    eboot
    a = player("Alice", "wilds:quarry")
    drill = drill_for(a)
    act(a, "machine start drill")
    minutes(45)
    act(a, "machine stop drill")
    before = [qty("quarry_vein"), @ex.machine_status(drill).slice("fuel", "durability", "stored", "produced")]
    h = holder
    @ts.change_state!(@q, "contested", why: "test")
    @ts.change_state!(@q, "claimed")
    b = player("Bob", "wilds:quarry")
    act(h, "territory transfer quarry to bob")
    act(b, "territory accept quarry")
    @ts.assign!(nil, @q, nil)
    after = [qty("quarry_vein"), @ex.machine_status(drill).slice("fuel", "durability", "stored", "produced")]
    assert_equal before, after
    trestart(PACKS + %w[tclaim])
    assert_equal before[0], qty("quarry_vein"), "and after a restart"
  end
end
