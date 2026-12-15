# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../property_support"

# Property security and scale (docs/PROPERTY.md#security): one buyer per
# property, ownership, leases and furniture consistent across restarts
# and hot reboots, every way in checked (walking, driving, riding,
# companions, teleports), safe removal, validation and repair, and
# thousands of properties looked up quickly.
class TestPropertyHardening < Minitest::Test
  include PropertySupport

  def test_two_buyers_cannot_both_buy_it
    pboot
    a = player("Alice", "estates:cottage")
    b = player("Bob", "estates:cottage")
    give_money(a, 1000)
    give_money(b, 1000)
    @ps.buy!(a, rose)
    e = assert_raises(YamiMUD::ValidationError) { @ps.buy!(b, rose) }
    assert_match(/isn't for sale/, e.message)
    assert_equal 1000, crowns(b)
    assert_equal 1, rose.st["history"].count { |h| h["event"] == "purchased" }
  end

  def test_payments_have_unique_operation_ids
    pboot
    s = owner("Sam")
    ops = Array.new(5) { @ps.op_id(rose, "x") }
    assert_equal 5, ops.uniq.size
    assert s
  end

  def test_runtime_and_saved_state_agree_across_restarts_and_hot_reboots
    pboot
    s = owner("Sam")
    to(s, "estates:cottage")
    give(s, "estates:bed")
    act(s, "property furnish bed")
    b = player("Bob", "estates:lane")
    give_money(b, 200)
    act(s, "property lease rose to bob for 20")
    act(b, "property rent rose")
    act(s, "property group rose friends add bob")
    @engine.save_all!
    saved = @engine.store.read_json(@ps.state_path("rose_cottage"))
    assert_equal rose.st["owners"], saved["owners"]
    assert_equal rose.st["lease"]["tenant"], saved["lease"]["tenant"]
    assert_equal rose.st["furniture"].keys, saved["furniture"].keys
    prestart
    assert_equal({ "c:c-sam" => 100.0 }, rose.owners)
    assert_equal "c:c-bob", rose.st["lease"]["tenant"]
    bed_id = rose.st["furniture"].keys.first
    bed = @world.find(bed_id)
    assert bed&.flag?("no_take"), "the same bed, still furniture"
    assert room("estates:cottage").flag?("bed")
    prestart(hot: true)
    assert_equal "c:c-bob", rose.st["lease"]["tenant"]
  end

  def test_driving_riding_and_companions_need_their_permissions
    pboot
    owner("Sam", "coach_house")
    b = player("Bob", "estates:lane")
    plan = Struct.new(:from, :to, :exit).new(room("estates:lane"), room("estates:garage"), nil)
    ev = @engine.events.publish(:vehicle_departing, vehicle: Object.new, plan: plan, by: b)
    assert ev.cancelled?
    assert_match(/Coach House is private/, ev.cancel_reason)
    @ps.invite!(owner_of(pr("coach_house")), pr("coach_house"), b)
    ev = @engine.events.publish(:vehicle_departing, vehicle: Object.new, plan: plan, by: b)
    assert_match(/can't leave vehicles in The Coach House/, ev.cancel_reason.to_s, "a guest may come in, not park")
  end

  def owner_of(p) = @world.find(p.owners.keys.first.delete_prefix("c:"))

  def test_safe_removal_shows_people_out_and_keeps_everything
    pboot("configure_remodel_template :extension, seconds: 0\n")
    s = owner("Sam", money: 5000)
    to(s, "estates:cottage")
    give(s, "estates:plank", 10)
    act(s, "property expand east Pantry")
    pantry = room("estates:cottage").exits["east"].to
    to(s, pantry)
    give(s, "estates:chest")
    act(s, "drop chest")
    admin = player("Ada", "estates:lane", role: "admin")
    assert_match(/no longer a property; everything in it is safe/, act(admin, "propertyadmin delete rose"))
    assert_equal "estates:lane", s.room.id, "shown out"
    assert_nil @world.room(pantry), "the added room is gone"
    chest = room("estates:cottage").contents.find { |i| i.is_a?(YamiMUD::Item) && i.proto_id == "estates:chest" }
    assert chest, "its contents moved, not destroyed"
    assert_equal "c-sam", chest["p_hold"]
    assert_nil @ps.estate("rose_cottage"), "no longer a property"
    act(s, "property reclaim")
    assert_equal 1, count_of(s, "estates:chest")
  end

  def test_validation_and_repair
    pboot
    s = owner("Sam")
    rose.st["furniture"] = { "x-missing" => { "cat" => "beds", "room" => "estates:cottage", "by" => s.id } }
    rose.st["owners"] = { "c:c-sam" => 60.0, "c:c-bob" => 60.0 }
    probs = @ps.validate.select { |x| x["property"] == "rose_cottage" }.map { |x| x["problem"] }.join("\n")
    assert_match(/furniture x-missing is gone/, probs)
    assert_match(/add up to 120/, probs)
    admin = player("Ada", "estates:lane", role: "admin")
    assert_match(/dropped furniture x-missing; rescaled shares/, act(admin, "propertyadmin repair rose"))
    assert_in_delta 50.0, rose.owners["c:c-sam"], 0.001
  end

  def test_records_cannot_be_changed_by_those_who_dont_own_them
    pboot
    owner("Sam")
    b = player("Bob", "estates:lane")
    { "property sell rose for 1" => /isn't yours to sell/, "property offer rose to bob for 1" => /isn't yours to sell/,
      "property auction rose from 1" => /isn't yours to sell/, "property transfer rose to bob" => /own no share/,
      "property lease rose to bob for 1" => /don't manage/, "property invite bob to rose" => /can't invite/,
      "property key rose" => /doors aren't yours/, "property code rose set 1234" => /doors aren't yours/,
      "property permissions rose guest enter withdraw" => /Only its owners/, "property finances rose withdraw 1" => /don't manage the finances/,
      "property upgrade rose" => /Only its owners/ }.each do |line, why|
      assert_match(why, act(b, line), line)
    end
    assert_equal({ "c:c-sam" => 100.0 }, rose.owners)
  end

  # -- scale ----------------------------------------------------------------------------------------

  def test_thousands_of_properties
    n = 3000
    dir = File.join(@root, "content", "pbench", "world")
    FileUtils.mkdir_p(dir)
    rooms = Array.new(n) do |i|
      exits = [{ "direction" => "east", "to" => "pbench:r#{i + 1}", "flags" => [] }] if i + 1 < n
      { "kind" => "room", "id" => "pbench:r#{i}", "name" => "Lot #{i}", "description" => "A lot.", "keywords" => [], "flags" => [], "props" => {},
        "exits" => (exits || []) + (i.positive? ? [{ "direction" => "west", "to" => "pbench:r#{i - 1}", "flags" => [] }] : []) }
    end
    File.write(File.join(dir, "pbench.json"), JSON.generate({ "format" => 2, "key" => "pbench", "name" => "Lots", "builders" => [], "flags" => [],
                                                              "props" => {}, "rooms" => rooms, "prototypes" => [], "resets" => [] }))
    src = +""
    n.times { |i| src << "property :lot_#{i}, type: :land, rooms: %w[pbench:r#{i}]#{i.even? ? ", owners: { \"c:c-x#{i}\" => 100 }" : ', listed: true'}\n" }
    pack("pbench", src)
    t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    tboot(PACKS + %w[pbench])
    @ps = @engine.properties
    boot_s = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
    assert_empty @ps.defs.problems
    assert_operator @ps.estates.size, :>=, n
    rs = Array.new(n) { |i| room("pbench:r#{i}") }
    a = player("Alice", "pbench:r0")
    t1 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    20.times { rs.each { |r| @ps.at(r) } }
    lookup_s = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t1
    t2 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    rs.each { |r| @ps.permit(a, "enter", r, quiet: true) }
    permit_s = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t2
    t3 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    @ps.sweep!
    sweep_s = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t3
    t4 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    @ps.reindex!
    reindex_s = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t4
    puts format("\n  property bench (%d properties): boot %.2fs, %d lookups %.3fs, %d permits %.3fs, sweep %.3fs, reindex %.3fs",
                @ps.estates.size, boot_s, 20 * n, lookup_s, n, permit_s, sweep_s, reindex_s)
    assert_operator lookup_s, :<, 2.0
    assert_operator permit_s, :<, 3.0
    assert_operator sweep_s, :<, 5.0
    assert_operator reindex_s, :<, 1.0
    assert_equal "lot_7", @ps.at(room("pbench:r7")).id
  end
end
