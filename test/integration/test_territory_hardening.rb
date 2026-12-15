# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../territory_support"

# Territory security and scale (docs/TERRITORY.md#security): no duplicate
# claims, unauthorized transfers or grants, permission escalation by
# officers, money made or taken twice, upkeep avoided by restarts, invalid
# room references left unreported; and thousands of territories and rooms
# looked up quickly.
class TestTerritoryHardening < Minitest::Test
  include TerritorySupport

  def found(name = "Brookend", where = "marches:fields", who: "Alice", money: 500)
    a = player(who, where)
    give_money(a, money)
    give(a, "marches:survey_stake")
    assert_match(/You found #{name}/, act(a, "territory found settlement #{name}"))
    [a, @ts.find_holding(name)]
  end

  def test_a_territory_is_claimed_once_and_paid_for_once
    tboot
    a = player("Alice", "marches:wildwood")
    b = player("Bob", "marches:wildwood")
    give_money(a, 100)
    give_money(b, 100)
    h = t("wildwood")
    @ts.claim!(a, h, method: "purchase")
    assert_raises(YamiMUD::ValidationError) { @ts.claim!(b, h, method: "purchase") }
    assert_raises(YamiMUD::ValidationError) { @ts.claim!(a, h, method: "purchase") }
    assert_equal 60, crowns(a)
    assert_equal 100, crowns(b)
    assert_equal 40, treasury(t("the_marches"))
    assert_equal 1, h.st["history"].count { |e| e["event"] == "claimed" }
  end

  def test_payments_have_unique_operation_ids
    tboot
    a, h = found
    ids = Array.new(5) { @ts.op_id(h, "claim") }
    assert_equal 5, ids.uniq.size
    eco = @engine.economy
    paid = []
    eco.define_singleton_method(:charge) do |*args, **kw|
      paid << kw[:op]
      super(*args, **kw)
    end
    move(a, "marches:meadow")
    act(a, "territory expand brookend")
    move(a, "marches:orchard")
    act(a, "territory expand brookend")
    assert_equal 2, paid.compact.uniq.size, "two expansions, two operations"
  end

  def test_officers_govern_but_cannot_give_the_land_away
    tboot
    a, = found
    b = player("Bob", "marches:fields")
    act(a, "territory delegate bob in brookend")
    assert_match(/entry: members/, act(b, "territory policy brookend entry members"))
    assert_match(/don't speak for/, act(b, "territory transfer brookend to bob"))
    assert_match(/don't govern/, act(b, "territory relinquish brookend"))
    player("Cid", "marches:fields")
    assert_match(/don't speak for/, act(b, "territory delegate cid in brookend"))
    assert_equal "c:c-alice", @ts.find_holding("Brookend").controller
  end

  def test_only_the_holder_of_the_land_above_grants_within_it
    tboot
    a = player("Alice", "marches:wildwood")
    e = assert_raises(YamiMUD::ValidationError) { @ts.grant!(a, t("wildwood"), "c:c-alice") }
    assert_match(/can't grant land within The Marches/, e.message)
    wardens_faction!
    w = warden("Wendy", "marches:wildwood")
    @ts.grant!(w, t("wildwood"), "c:c-alice")
    assert_equal "c:c-alice", t("wildwood").controller
    e = assert_raises(YamiMUD::ValidationError) { @ts.grant!(w, t("wildwood"), "c:c-wendy") }
    assert_match(/held by Alice/, e.message, "a grant doesn't take land from its holder")
    assert_raises(YamiMUD::ValidationError) { @ts.grant!(w, t("quiet_shrine"), "c:c-wendy") }
  end

  def test_no_money_is_made_or_lost_in_the_treasury
    tboot
    a, h = found
    eco = @engine.economy
    total = -> { crowns(a) + treasury(h) }
    before = total.()
    assert_match(/whole amount|How much/, act(a, "territory treasury brookend deposit -5"))
    assert_raises(YamiMUD::ValidationError) { @ts.deposit!(a, h, -5, "crowns") }
    assert_raises(YamiMUD::ValidationError) { @ts.withdraw!(a, h, -5, "crowns") }
    assert_match(/You don't have/, act(a, "territory treasury brookend deposit 100000"))
    act(a, "territory treasury brookend deposit 50")
    act(a, "territory treasury brookend withdraw 20")
    assert_match(/treasury holds/, act(a, "territory treasury brookend withdraw 31"))
    assert_equal before, total.(), "what leaves one arrives in the other"
    assert_equal 30, treasury(h)
    assert eco
  end

  def test_restarts_dont_avoid_upkeep
    tboot
    a, h = found
    act(a, "territory treasury brookend deposit 20")
    id = h.id
    5.times do
      hours(10)
      trestart
    end
    assert_equal 16, treasury(t(id)), "two periods in fifty hours, restarts or not"
  end

  def test_invalid_room_references_are_found_and_repaired
    tboot
    _a, h = found
    h.st["rooms_add"] = ["marches:nowhere"]
    @ts.reindex!
    probs = @ts.validate
    assert(probs.any? { |p| p["territory"] == h.id && p["problem"].include?("marches:nowhere") })
    admin = player("Ada", "marches:fields", role: "admin")
    assert_match(/dropped 1 missing rooms/, act(admin, "territoryadmin repair brookend"))
    assert_empty(@ts.validate.select { |p| p["territory"] == h.id })
    h.st["state"] = "occupied"
    h.st["controller"] = nil
    assert(@ts.validate.any? { |p| p["territory"] == h.id && p["problem"].include?("held by nobody") })
    act(admin, "territoryadmin repair brookend")
    assert_equal "unclaimed", h.state
  end

  def test_overlapping_and_outside_rooms_are_reported
    tboot
    _a, h = found
    h.st["rooms_add"] = ["marches:market"] # (Highwater's: same level)
    @ts.reindex!
    probs = @ts.validate.map { |p| p["problem"] }.join("\n")
    assert_match(/shares marches:market with/, probs)
    h.st["rooms_add"] = []
    h.st["def"]["parent"] = "highwater"
    probs = @ts.validate.map { |p| p["problem"] }.join("\n")
    assert_match(/outside highwater/, probs)
  end

  def test_holding_a_staff_command_needs_staff
    tboot
    a = player("Alice", "marches:wildwood")
    assert_raises(YamiMUD::ValidationError) { @ts.claim!(a, t("wildwood"), method: "admin") }
    assert_equal "Huh?", act(a, "territoryadmin assign wildwood me")
  end

  # -- scale --------------------------------------------------------------------------------------------

  def bench_pack(n)
    dir = File.join(@root, "content", "tbench", "world")
    FileUtils.mkdir_p(dir)
    rooms = Array.new(n) do |i|
      exits = []
      exits << { "direction" => "east", "to" => "bench:r#{i + 1}", "flags" => [] } if i + 1 < n
      exits << { "direction" => "west", "to" => "bench:r#{i - 1}", "flags" => [] } if i.positive?
      { "kind" => "room", "id" => "bench:r#{i}", "name" => "Plot #{i}", "description" => "A plot.", "keywords" => [], "flags" => [], "props" => {},
        "exits" => exits }
    end
    File.write(File.join(dir, "bench.json"), JSON.generate({ "format" => 2, "key" => "bench", "name" => "Bench", "builders" => [], "flags" => [],
                                                             "props" => {}, "rooms" => rooms, "prototypes" => [], "resets" => [] }))
    src = +"territory_type :plot, name: \"Plot\", level: 2, claimable: true\n"
    src << "territory_type :ward, name: \"Ward\", level: 1, claimable: false\n"
    src << "territory :bench_region, type: :ward, areas: %w[bench], controller: \"faction:wardens\"\n"
    n.times { |i| src << "territory :plot_#{i}, type: :plot, rooms: %w[bench:r#{i}]#{i.even? ? ', controller: "c:c-x' + i.to_s + '"' : ''}\n" }
    pack("tbench", src)
  end

  def test_thousands_of_territories_and_rooms
    n = 3000
    bench_pack(n)
    t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    tboot(PACKS + %w[tbench])
    boot_s = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
    assert_empty @ts.defs.problems
    assert_operator @ts.holdings.size, :>=, n + 1
    rooms = Array.new(n) { |i| room("bench:r#{i}") }
    t1 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    @ts.reindex!
    reindex_s = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t1
    t2 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    rooms.each { |r| assert_equal 2, @ts.at(r).size } # (cold: every room worked out once)
    cold_s = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t2
    t3 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    20.times { rooms.each { |r| @ts.at(r) } }
    warm_s = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t3
    a = player("Alice", "bench:r0")
    t4 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    rooms.each { |r| @ts.permit(a, "entry", r, quiet: true) }
    permit_s = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t4
    t5 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    @ts.sweep!
    sweep_s = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t5
    puts format("\n  territory bench (%d territories, %d rooms): boot %.2fs, reindex %.3fs, cold lookups %.3fs, warm %d lookups %.3fs, " \
                "%d permits %.3fs, sweep %.3fs", @ts.holdings.size, n, boot_s, reindex_s, cold_s, 20 * n, warm_s, n, permit_s, sweep_s)
    assert_operator reindex_s, :<, 2.0
    assert_operator cold_s, :<, 2.0
    assert_operator warm_s, :<, 2.0
    assert_operator permit_s, :<, 3.0
    assert_operator sweep_s, :<, 3.0
    assert_equal %w[bench_region plot_7], @ts.at(room("bench:r7")).map(&:id)
    assert_equal "c:c-x8", t("plot_8").controller
  end

  private

  def move(c, room_id) = @world.move_actor(c, room(room_id))
end
