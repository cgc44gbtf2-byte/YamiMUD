# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../extraction_support"

# Resource extraction, hardening: machines' fractional production and
# running costs at normal scheduler intervals, status checks, restarts and
# hot reboots; machines re-checked against access, licences, ownership,
# fees and :before_extract while they run; one resource and one tool per
# cycle on mixed deposits; machines keeping their wear, fuel and debts
# across reinstallation.
class TestExtractionHardening < Minitest::Test
  include ExtractionSupport

  BASE = <<~RUBY
    extraction_policy base_chance: 1.0, min_chance: 1.0, max_chance: 1.0, crit_chance: 0.0, machine_tick: 60
    extraction_activity :drilling, name: "Drilling", categories: %w[ore stone]
    configure_extraction_machine :steam_drill, activity: :drilling, categories: %w[ore stone]
  RUBY

  def hboot(extra = "", packs: PACKS)
    pack("xhard", BASE + extra)
    xboot(packs + %w[xhard])
  end

  def minutes(n, step: 60) = (n * 60 / step).to_i.times { advance(step) }

  def drill_for(c, room_id = "wilds:quarry", on: "vein", fuel: 5)
    drill = @world.spawn("wilds:drill", into: room(room_id))
    fuel.times { give(c, "wilds:coal") }
    assert_match(/install/, act(c, "machine install drill on #{on}"))
    assert_match(/add/, act(c, "machine refuel drill")) if fuel.positive?
    drill
  end

  def stored(drill) = @ex.machine_status(drill)["stored"]

  # -- 1. fractional production ----------------------------------------------------------------

  def test_production_carries_its_fractions_at_normal_scheduler_intervals
    hboot
    c = player("Alice", "wilds:quarry")
    drill = drill_for(c)
    act(c, "machine start drill")
    minutes(60) # (60 ticks of a fifth of a unit each)
    assert_equal 12, drill["extraction"]["store"].values.sum, "twelve an hour, however it is ticked"
    minutes(30, step: 10)
    30.times { @ex.machine_status(drill) } # (status checks between ticks)
    assert_equal 18, stored(drill)
  end

  def test_status_checks_change_nothing
    hboot
    c = player("Alice", "wilds:quarry")
    drill = drill_for(c)
    act(c, "machine start drill")
    360.times do
      advance(10)
      @ex.machine_status(drill)
    end
    assert_equal 12, stored(drill)
    assert_in_delta 3.0, @ex.machine_status(drill)["fuel"], 1e-6, "fuel is kept exactly"
    assert_in_delta 295.0, @ex.machine_status(drill)["durability"], 1e-6
  end

  def test_fractions_survive_restarts_and_hot_reboots
    hboot
    c = player("Alice", "wilds:quarry")
    drill = drill_for(c)
    id = drill.id
    act(c, "machine start drill")
    minutes(2.5, step: 30) # half a unit
    xrestart(PACKS + %w[xhard])
    minutes(2.5, step: 30)
    assert_equal 1, stored(@world.find(id)), "half a unit before the restart and half after make one"
    minutes(2.5, step: 30)
    xrestart(PACKS + %w[xhard], hot: true)
    minutes(2.5, step: 30)
    assert_equal 2, stored(@world.find(id)), "and across a hot reboot"
  end

  # -- 3. running costs ---------------------------------------------------------------------------

  def money_boot(extra = "")
    hboot("configure_extraction_machine :steam_drill, cost: { amount: 1 }\n#{extra}",
          packs: %w[example worldkit rpg resources equipment economy extraction])
    @cur = @engine.economy.default_currency(room("wilds:quarry"))
    skip "no currency" unless @cur
  end

  def test_running_costs_accumulate_instead_of_rounding_up_each_tick
    money_boot
    c = player("Alice", "wilds:quarry")
    @engine.economy.reward(c, @cur, 100, source: "test")
    drill = drill_for(c, fuel: 10)
    act(c, "machine start drill")
    start = @engine.economy.carried(c, @cur)
    minutes(150) # 150 ticks
    50.times do
      advance(1)
      @ex.machine_status(drill)
    end
    assert_equal start - 2, @engine.economy.carried(c, @cur), "one an hour: two and a bit hours cost two, not 150"
    assert_operator drill["extraction"]["owed"].to_f, :>, 0.4, "the part of the next one is carried"
    xrestart(%w[example worldkit rpg resources equipment economy extraction xhard])
    c = reload_player("Alice", "wilds:quarry")
    minutes(30)
    assert_equal start - 3, @engine.economy.carried(c, @cur), "and survives a restart"
  end

  def test_a_machine_whose_costs_cant_be_paid_stops_without_producing
    money_boot
    c = player("Alice", "wilds:quarry")
    drill = drill_for(c)
    act(c, "machine start drill")
    minutes(90)
    st = @ex.machine_status(drill)
    refute st["running"]
    assert_equal 0, st["stored"], "no production it couldn't pay for"
  end

  # -- after a long time away: running stops where it would have ----------------------------------------

  def test_a_long_gap_costs_only_until_storage_filled
    money_boot("configure_extraction_machine :steam_drill, fuel: { item: \"wilds:coal\", per_hour: 1, capacity: 10 }\n")
    c = player("Alice", "wilds:quarry")
    @engine.economy.reward(c, @cur, 100, source: "test")
    drill = drill_for(c, fuel: 10)
    act(c, "machine start drill")
    start = @engine.economy.carried(c, @cur)
    advance(20 * 3600) # (one settlement, twenty hours on: it was full after five)
    st = @ex.machine_status(drill)
    assert_equal 60, st["stored"]
    refute st["running"]
    assert_in_delta 5.0, st["fuel"], 1e-6, "five hours of fuel, not ten"
    assert_in_delta 275.0, st["durability"], 1e-6, "five hours of wear"
    assert_equal start - 5, @engine.economy.carried(c, @cur), "five hours of running costs"
  end

  def test_a_long_gap_costs_only_until_the_deposit_ran_out
    hboot("configure_extraction_machine :steam_drill, fuel: { item: \"wilds:coal\", per_hour: 1, capacity: 10 }\n")
    c = player("Alice", "wilds:quarry")
    @ex.admin("test", "quarry_vein", "set", 18)
    drill = drill_for(c, fuel: 10)
    act(c, "machine start drill")
    advance(10 * 3600)
    st = @ex.machine_status(drill)
    assert_equal 18, st["stored"]
    assert_in_delta 8.5, st["fuel"], 1e-6, "an hour and a half, until the vein ran out"
  end

  # -- manual extraction: delivery, depletion and the fee together -------------------------------------------

  def test_a_failed_fee_payment_delivers_and_takes_nothing
    money_boot("configure_deposit_type :granite_face, quality: { common: 1 }\nextraction_policy quality_skill: 10000\n")
    a = player("Alice", "wilds:quarry")
    give(a, "wilds:pickaxe")
    give(a, "wilds:licence")
    eco = @engine.economy
    eco.reward(a, @cur, 100, source: "test")
    act(a, "quarry face") # (a paid block or two first: the stack the next ones would join)
    work(30)
    have = count_of(a, "wilds:granite")
    assert_operator have, :>, 0
    assert_equal 1, a.items.count { |i| i.proto_id == "wilds:granite" }
    money = eco.carried(a, @cur)
    before = qty("quarry_face")
    eco.define_singleton_method(:charge) { |*_a, **_k| raise YamiMUD::ValidationError, "the bank is closed" }
    act(a, "quarry face")
    work(30)
    assert_equal before, qty("quarry_face"), "nothing taken from the deposit"
    assert_equal have, count_of(a, "wilds:granite"), "nothing delivered, nothing left merged into the stack"
    assert_equal 0, floor_count("wilds:quarry", "wilds:granite")
    assert_equal money, eco.carried(a, @cur)
    assert_match(/can't pay the fee/, heard(a), "and it says so")
    eco.singleton_class.send(:remove_method, :charge)
    act(a, "quarry face x2")
    work(60)
    took = (before - qty("quarry_face")).round
    assert_operator took, :>, 0
    assert_equal have + took, count_of(a, "wilds:granite"), "paid, delivered"
    assert_equal 1, a.items.count { |i| i.proto_id == "wilds:granite" }, "and merged once paid"
    assert_equal money - took, eco.carried(a, @cur)
  end

  # -- paid deliveries of several items ----------------------------------------------------------------

  MULTI = <<~'RUBY'
    configure_extraction_machine :steam_drill, cost: { amount: 0 }
    extraction_resource :pebble, name: "Pebbles", category: :stone, item: "xt:pebble", yield: [5, 5]
    extraction_resource :shard, name: "Shards", category: :stone, item: "xt:shard", yield: [3, 3]
    extraction_activity :picking, name: "Picking", command: :pick, verb: "pick", resources: %w[pebble shard]
    deposit_type :pebble_bed, resources: { pebble: 1 }, capacity: 100, quality: { common: 1 }, fee: { amount: 1, per: :unit }
    deposit_type :shard_bed, resources: { shard: 1 }, capacity: 100, quality: { common: 1 }, fee: { amount: 1, per: :unit }
    deposit :pebbles, type: :pebble_bed, room: "wilds:quarry", name: "a pebble bed"
    deposit :shards, type: :shard_bed, room: "wilds:quarry", name: "a shard heap"
    extraction_policy quality_skill: 10000
  RUBY

  def multi_boot
    dir = File.join(@root, "content", "xhard", "world")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "xt.json"), JSON.generate(
      { "format" => 2, "key" => "xt", "name" => "Test items", "builders" => [], "flags" => [], "props" => {},
        "rooms" => [{ "kind" => "room", "id" => "xt:shelf", "name" => "Shelf", "description" => "A shelf.", "keywords" => [],
                      "flags" => [], "props" => {}, "exits" => [] }],
        "prototypes" => [
          { "id" => "xt:pebble", "kind" => "item", "data" => { "name" => "a pebble", "keywords" => ["pebble"],
                                                               "gear" => { "category" => "material", "stack_limit" => 2, "weight" => 0.1 } } },
          { "id" => "xt:shard", "kind" => "item", "data" => { "name" => "a shard", "keywords" => ["shard"],
                                                              "gear" => { "category" => "misc", "stackable" => false, "weight" => 0.1 } } }
        ], "resets" => [] }))
    money_boot(MULTI)
    @eco = @engine.economy
  end

  def stacks(c, proto) = c.items.select { |i| i.proto_id == proto }.map { |i| YamiMUD::Gear::ItemData.qty(i) }.sort

  def pick(c, what)
    act(c, "pick #{what}")
    work(30)
  end

  def closed_bank!
    @eco.define_singleton_method(:charge) { |*_a, **_k| raise YamiMUD::ValidationError, "the bank is closed" }
  end

  def open_bank! = @eco.singleton_class.send(:remove_method, :charge)

  def test_paid_delivery_of_several_stacks
    multi_boot
    a = player("Alice", "wilds:quarry")
    @eco.reward(a, @cur, 100, source: "test")
    money = @eco.carried(a, @cur)
    pick(a, "pebble")
    assert_equal [1, 2, 2], stacks(a, "xt:pebble"), "five pebbles in stacks of two"
    assert_in_delta 95.0, qty("pebbles"), 1e-6
    assert_equal money - 5, @eco.carried(a, @cur)
    held = stacks(a, "xt:pebble")
    closed_bank!
    pick(a, "pebble")
    assert_equal held, stacks(a, "xt:pebble"), "every item of the failed delivery is gone; the stacks are as they were"
    assert_equal 0, floor_count("wilds:quarry", "xt:pebble")
    assert_in_delta 95.0, qty("pebbles"), 1e-6
    assert_equal money - 5, @eco.carried(a, @cur)
    assert_match(/can't pay the fee/, heard(a))
    open_bank!
    pick(a, "pebble")
    assert_equal 10, stacks(a, "xt:pebble").sum
    assert(stacks(a, "xt:pebble").all? { |n| n <= 2 })
    assert_in_delta 90.0, qty("pebbles"), 1e-6
    assert_equal money - 10, @eco.carried(a, @cur)
  end

  def test_paid_delivery_of_several_unstackable_items
    multi_boot
    a = player("Alice", "wilds:quarry")
    @eco.reward(a, @cur, 100, source: "test")
    money = @eco.carried(a, @cur)
    pick(a, "shard")
    assert_equal [1, 1, 1], stacks(a, "xt:shard"), "three separate shards"
    assert_equal money - 3, @eco.carried(a, @cur)
    closed_bank!
    pick(a, "shard")
    assert_equal [1, 1, 1], stacks(a, "xt:shard"), "none of the three new ones remain"
    assert_equal 0, floor_count("wilds:quarry", "xt:shard")
    strays = 0
    @world.each_item { |i| strays += 1 if i.proto_id == "xt:shard" && !i.location.equal?(a) }
    assert_equal 0, strays, "none left anywhere"
    assert_in_delta 97.0, qty("shards"), 1e-6
    assert_equal money - 3, @eco.carried(a, @cur)
    open_bank!
    pick(a, "shard")
    assert_equal 6, stacks(a, "xt:shard").size
    assert_equal money - 6, @eco.carried(a, @cur)
  end

  def test_overflow_onto_the_ground_is_rolled_back_too
    multi_boot
    a = player("Alice", "wilds:quarry")
    @eco.reward(a, @cur, 100, source: "test")
    @world.instance_variable_set(:@transfer_guard, lambda { |_e, dest, _actor, reason|
      raise YamiMUD::ValidationError, "full" if dest.is_a?(YamiMUD::Character) && reason == :extraction
    })
    closed_bank!
    pick(a, "shard")
    assert_equal 0, floor_count("wilds:quarry", "xt:shard"), "dropped items of a failed delivery go too"
    assert_in_delta 100.0, qty("shards"), 1e-6
  end

  # -- 2. permissions re-checked while running --------------------------------------------------------

  def test_a_revoked_licence_stops_the_machine
    hboot
    c = player("Alice", "wilds:quarry")
    lic = give(c, "wilds:licence")
    drill = drill_for(c, on: "face")
    act(c, "machine start drill")
    minutes(30)
    made = stored(drill)
    assert_operator made, :>, 0
    @world.destroy(lic)
    minutes(30)
    st = @ex.machine_status(drill)
    refute st["running"], "no licence, no extraction, even by machine"
    assert_equal made, st["stored"]
    assert_match(/isn't|licence/, act(c, "machine start drill"))
  end

  def test_ownership_changes_and_before_extract_reach_running_machines
    hboot
    c = player("Alice", "wilds:quarry")
    drill = drill_for(c)
    act(c, "machine start drill")
    minutes(10)
    assert @ex.machine_status(drill)["running"]
    @engine.events.subscribe(:before_extract, owner: :test) { |e| e.cancel!("Claimed by the Guild.") if e[:machine] }
    minutes(10)
    refute @ex.machine_status(drill)["running"], "a claim stops the machine too"
    @engine.events.unsubscribe_owner(:test)
    @world.geography.records["extraction_deposit"] = { "quarry_vein" => { "access" => { "public" => false }, "owner" => "c:c-bob" } }
    @engine.world_definitions_changed
    assert_match(/isn't yours/, act(c, "machine start drill"), "the vein changed hands")
  end

  def test_an_offline_owner_is_still_checked
    hboot
    c = player("Alice", "wilds:quarry")
    lic = give(c, "wilds:licence")
    drill = drill_for(c, on: "face")
    act(c, "machine start drill")
    @engine.save_all!
    @world.extract_character(c)
    minutes(20)
    assert @ex.machine_status(drill)["running"], "the saved Alice still carries her licence"
    assert_operator stored(drill), :>, 0
    refute_nil lic
  end

  def test_per_unit_fees_are_paid_for_what_a_machine_takes
    money_boot("configure_extraction_machine :steam_drill, cost: { amount: 0 }\n")
    c = player("Alice", "wilds:quarry")
    give(c, "wilds:licence")
    @engine.economy.reward(c, @cur, 100, source: "test")
    drill = drill_for(c, on: "face")
    start = @engine.economy.carried(c, @cur)
    act(c, "machine start drill")
    minutes(60)
    assert_equal start - stored(drill), @engine.economy.carried(c, @cur), "the face charges one a unit"
  end

  # -- 4. one resource, one tool ------------------------------------------------------------------------

  def test_a_cycle_keeps_its_resource_and_tool_on_a_mixed_deposit
    hboot(<<~RUBY)
      configure_deposit_type :iron_vein, resources: { iron_ore: 1, copper_ore: 1 }, capacity: 1000
      configure_extraction_resource :copper_ore, tools: %w[fine]
    RUBY
    a = player("Alice", "wilds:quarry")
    plain = give(a, "wilds:pickaxe")
    fine = give(a, "wilds:pickaxe")
    YamiMUD::Gear::ItemData.change(fine) do |g|
      g["o"] = { "tool" => { "tags" => %w[pick fine], "wear" => 3, "extraction" => { "power" => 0.5 } } }
    end
    g = @engine.gear
    d_plain = g.view(plain).durability
    d_fine = g.view(fine).durability
    took = Hash.new(0)
    @engine.events.subscribe(:resource_extracted, owner: :test) { |e| took[e[:resource]] += 1 }
    chosen = []
    got = []
    @engine.events.subscribe(:resource_extracted, owner: :test) { |e| got << e[:resource] }
    act(a, "mine vein x10")
    last = nil
    200.times do
      pr = @ex.project_of(a)
      chosen << pr.res if pr && pr.cycle != last
      last = pr&.cycle
      advance(1)
    end
    assert_equal chosen, got, "each cycle produced the resource it was begun (and paid) for"
    assert_equal 10, took.values.sum
    assert(took["iron_ore"].positive? && took["copper_ore"].positive?, "both resources came up (#{took})")
    assert_in_delta took["iron_ore"] * 1.0, d_plain - g.view(plain).durability, 1e-6, "the plain pick wore for the iron only"
    assert_in_delta took["copper_ore"] * 3.0, d_fine - g.view(fine).durability, 1e-6, "the fine pick for the copper only"
  end

  def test_losing_the_chosen_tool_mid_cycle_yields_nothing
    hboot
    a = player("Alice", "wilds:quarry")
    pick = give(a, "wilds:pickaxe")
    spare = @world.spawn("wilds:pickaxe", into: room("wilds:depot"))
    before = qty("quarry_vein")
    act(a, "mine vein")
    @world.transfer(pick, room("wilds:quarry"), reason: :admin)
    @world.transfer(spare, a, reason: :admin) # (another pick: not the one the cycle began with)
    work(30)
    assert_equal before, qty("quarry_vein")
    assert_match(/no longer/, heard(a))
  end

  # -- 5. reinstalling ----------------------------------------------------------------------------------

  def test_reinstalling_keeps_wear_fuel_and_part_made_units
    hboot
    c = player("Alice", "wilds:quarry")
    drill = drill_for(c)
    act(c, "machine start drill")
    minutes(62)
    act(c, "machine stop drill")
    act(c, "machine collect drill")
    before = @ex.machine_status(drill)
    assert_operator before["durability"], :<, 300
    act(c, "machine uninstall drill")
    assert_match(/install/, act(c, "machine install drill on vein"))
    after = @ex.machine_status(drill)
    assert_in_delta before["durability"], after["durability"], 1e-6, "no free repair"
    assert_in_delta before["fuel"], after["fuel"], 1e-6
    assert_in_delta before["produced"], after["produced"], 1e-6
    assert_in_delta 0.4, drill["extraction"]["cycle"].to_f, 1e-6, "the part-made unit is kept"
    assert_match(/You need 3/, act(c, "machine repair drill"), "repairs still cost their parts")
    b = player("Bob", "wilds:quarry")
    act(c, "machine uninstall drill")
    assert_match(/isn't yours/, act(b, "machine install drill on vein"), "nor can someone else take it over")
  end
end
