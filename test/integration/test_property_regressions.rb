# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../property_support"

# Property hardening (docs/PROPERTY.md#security, #transactions): the
# majority threshold and permission escalation; auctions and escrow;
# rollback after ownership has changed; nested belongings and storage;
# pending lease offers and work revalidated when they complete.
class TestPropertyRegressions < Minitest::Test
  include PropertySupport

  def escrow = @engine.economy.ledger.balance("t:property_escrow", "crowns")
  def holds?(item, who) = item["p_hold"] == who

  def shared(shares)
    cs = shares.keys.map { |n| player(n, "estates:lane").tap { |c| give_money(c, 2000) } }
    @ps.grant!(nil, rose, cs.zip(shares.values).to_h { |c, s| ["c:#{c.id}", s] })
    cs
  end

  def fail_once(meth, match = nil)
    ps = @ps
    fired = [false]
    ps.singleton_class.send(:define_method, meth) do |*a, **k, &b|
      if !fired[0] && (match.nil? || a.any? { |x| x.to_s == match.to_s })
        fired[0] = true
        raise "injected failure in #{meth}"
      end
      super(*a, **k, &b)
    end
    fired
  end

  # -- 1. majority and escalation ---------------------------------------------------------------------

  def test_a_minority_share_is_never_a_majority
    pboot
    a, b, = shared("Alice" => 40, "Bea" => 30, "Cal" => 30)
    refute @ps.majority?(a, rose), "40% of three owners is not 51%"
    assert_includes @ps.roles_of(a, rose), "co_owner"
    refute_includes @ps.roles_of(a, rose), "owner"
    { "property sell rose for 500" => /isn't yours to sell/, "property auction rose from 100" => /isn't yours to sell/,
      "property permissions rose guest enter,withdraw" => /Only its owners/, "property upgrade rose" => /Only its owners/ }.each do |line, why|
      assert_match(why, act(a, line), line)
    end
    m = player("Mia", "estates:lane")
    assert_match(/Only its owners appoint managers/, act(a, "property role rose mia manager"))
    assert_nil rose.st["listing"]
    assert_nil rose.st["auction"]
    assert_nil rose.st["roles"]&.[](m.id)
    act(b, "property transfer rose to alice share 15")
    assert @ps.majority?(a, rose), "55% is"
    assert_match(/is for sale/, act(a, "property sell rose for 500"))
  end

  def test_managers_and_groups_cannot_grant_more_than_they_hold
    pboot
    s = owner("Sam")
    m = player("Mia", "estates:lane")
    e = player("Eve", "estates:lane")
    act(s, "property role rose mia manager")
    assert_match(/may not do yourself \(remodel\)/, act(m, "property group rose crew perms remodel"))
    assert_match(/Only its owners let others sell/, act(m, "property group rose crew perms sell"))
    assert_nil rose.st["groups"], "nothing made by a refused change"
    act(m, "property group rose crew perms enter,deposit")
    act(m, "property group rose crew add eve")
    assert_equal %w[enter deposit], rose.st["groups"]["crew"]["perms"]
    act(s, "property group rose builders perms remodel,enter")
    assert_match(/may not do yourself/, act(m, "property group rose builders add mia"), "joining a group can't escalate either")
    refute_includes rose.st["groups"]["builders"]["members"], m.id
    act(s, "property permissions rose employee enter,remodel")
    assert_match(/may not do yourself/, act(m, "property role rose eve employee"), "nor appointing a role richer than one's own")
    assert_match(/You can't change your own role|Only its owners dismiss/, act(m, "property role rose mia none"))
    act(s, "property role rose eve manager")
    assert_match(/Only its owners dismiss a manager/, act(m, "property role rose eve none"))
    assert_equal "manager", rose.st["roles"][e.id]
  end

  def test_permission_changes_are_checked_before_anything_changes
    pboot
    s = owner("Sam")
    assert_raises(YamiMUD::ValidationError) { @ps.set_group!(s, rose, "crew", perms: %w[enter fly]) }
    assert_nil rose.st["groups"], "no empty group left behind"
    @ps.set_perms!(s, rose, "guest", %w[enter])
    assert_raises(YamiMUD::ValidationError) { @ps.set_perms!(s, rose, "guest", %w[enter fly]) }
    assert_equal %w[enter], rose.st["perms"]["guest"]
  end

  # -- 2. auctions and escrow -------------------------------------------------------------------------

  def auction_with_bid(amount = 300)
    s = owner("Sam")
    b = player("Bob", "estates:lane")
    give_money(b, 1000)
    act(s, "property auction rose from 100")
    act(b, "property bid rose #{amount}")
    assert_equal amount, escrow
    [s, b]
  end

  def test_a_grant_during_an_auction_pays_the_highest_bid_back
    pboot
    _, b = auction_with_bid
    c = player("Cal", "estates:lane")
    admin = player("Ada", "estates:lane", role: "admin")
    @ps.grant!(admin, rose, { "c:#{c.id}" => 100.0 })
    assert_equal 0, escrow
    assert_equal 1000, crowns(b)
    assert_nil rose.st["auction"]
    assert(rose.st["history"].any? { |h| h["event"] == "auction_ended" && h["refunded"] == 300 })
  end

  def test_other_sales_wait_for_the_auction
    pboot
    s, b = auction_with_bid
    assert_match(/being auctioned/, act(s, "property offer rose to bob for 10"))
    assert_match(/being auctioned/, act(s, "property transfer rose to bob"))
    assert_match(/being auctioned/, act(s, "property sell rose for 10"))
    assert_match(/being auctioned/, act(b, "property buy rose"))
    rose.st["offer"] = { "to" => "c:#{b.id}", "price" => 1, "currency" => "crowns", "by" => s.id, "until" => (@ps.now + 3600).round }
    assert_match(/being auctioned/, act(b, "property accept rose"), "an offer from before can't cut it short")
    assert_equal({ "c:#{s.id}" => 100.0 }, rose.owners)
    assert_equal 300, escrow
  end

  def test_removing_a_property_pays_back_its_bids_and_deposits
    pboot
    _, b = auction_with_bid
    admin = player("Ada", "estates:lane", role: "admin")
    act(admin, "propertyadmin delete rose")
    assert_equal 0, escrow
    assert_equal 1000, crowns(b)
  end

  def test_a_failed_settlement_keeps_the_auction_and_its_money
    pboot
    s, b = auction_with_bid
    before = crowns(s)
    fired = fail_once(:pay_owners!)
    hours(25)
    assert fired[0]
    assert rose.st["auction"], "kept, to be settled later"
    assert_equal 300, rose.st["auction"]["bid"]["amount"]
    assert_equal 300, escrow
    assert_equal({ "c:#{s.id}" => 100.0 }, rose.owners)
    assert_equal before, crowns(s)
    assert_match(/injected/, rose.st["auction"]["failed"])
    @ps.sweep!
    assert_equal({ "c:#{b.id}" => 100.0 }, rose.owners)
    assert_nil rose.st["auction"]
    assert_equal 0, escrow
    assert_equal before + 294, crowns(s), "the bid less the 2% fee"
  end

  def test_an_auction_settles_once_across_restarts
    pboot
    s, b = auction_with_bid
    prestart
    hours(25)
    prestart(hot: true)
    @ps.sweep!
    assert_equal({ "c:#{b.id}" => 100.0 }, rose.owners)
    assert_equal 0, escrow
    assert_equal 1, rose.st["history"].count { |h| h["event"] == "purchased" }
    assert s
  end

  # -- 3. rollback ------------------------------------------------------------------------------------

  def test_a_failure_after_ownership_changed_puts_everything_back
    pboot
    s = owner("Sam")
    to(s, "estates:cottage")
    give(s, "estates:chest")
    act(s, "drop chest")
    chest = room("estates:cottage").contents.find { |i| i.is_a?(YamiMUD::Item) && i.proto_id == "estates:chest" }
    g = player("Gus", "estates:lane")
    act(s, "property invite gus to rose")
    act(s, "property sell rose for 500")
    b = player("Bob", "estates:cottage")
    give_money(b, 1000)
    hist = rose.st["history"].size
    audit = @ps.audit_log(100_000).size
    kv = rose.st["kv"]
    seen = watch(:property_purchased, :property_sold, :property_transferred)
    fired = fail_once(:statement!, "sale") # (called after the owners have changed)
    assert_raises(RuntimeError) { @ps.buy!(b, rose) }
    assert fired[0]
    assert_equal({ "c:#{s.id}" => 100.0 }, rose.owners)
    assert_equal 500, rose.st["listing"]["price"]
    assert rose.st["guests"].key?(g.id)
    assert_equal kv, rose.st["kv"]
    assert_equal hist, rose.st["history"].size
    assert_equal audit, @ps.audit_log(100_000).size
    assert_nil chest["p_hold"], "the old owner's things weren't held after all"
    assert_empty @ps.instance_variable_get(:@global)["held"]
    assert_equal 1000, crowns(b)
    assert_equal 2000, crowns(s)
    assert_empty seen.values.flatten, "nothing announced"
    @ps.buy!(b, rose)
    assert_equal({ "c:#{b.id}" => 100.0 }, rose.owners)
    assert holds?(chest, s.id)
  end

  def test_events_wait_for_the_outermost_unit
    pboot
    c = player("Cal", "estates:lane")
    seen = watch(:property_transferred)
    assert_raises(RuntimeError) do
      @engine.economy.atomic do
        @ps.grant!(nil, rose, { "c:#{c.id}" => 100.0 })
        raise "the outer unit fails"
      end
    end
    assert_empty seen[:property_transferred]
    refute rose.owned?
    @engine.economy.atomic do
      @ps.grant!(nil, rose, { "c:#{c.id}" => 100.0 })
      assert_empty seen[:property_transferred], "not before the outer unit commits"
    end
    assert_equal 1, seen[:property_transferred].size
  end

  def test_a_failed_remodel_puts_rooms_money_and_materials_back
    pboot("configure_remodel_template :extension, seconds: 0\n")
    s = owner("Sam", money: 5000)
    to(s, "estates:cottage")
    give(s, "estates:plank", 10)
    @name_before = room("estates:cottage").name
    fail_once(:history!, "remodeled")
    assert_raises(RuntimeError) { @ps.remodel!(s, rose, "extension", args: { "dir" => "east", "name" => "Pantry" }) }
    assert_nil room("estates:cottage").exits["east"]
    assert_nil @world.room("estates:rose_cottage_x1")
    assert_equal %w[estates:cottage estates:cottage_loft], rose.rooms
    assert_equal 5000, crowns(s)
    assert_equal 10, count_of(s, "estates:plank")
    assert_equal 0, escrow
    fail_once(:history!, "remodeled")
    assert_raises(RuntimeError) { @ps.remodel!(s, rose, "rename_room", args: { "name" => "The Parlour" }) }
    assert_equal @name_before, room("estates:cottage").name
    @ps.remodel!(s, rose, "extension", args: { "dir" => "east", "name" => "Pantry" })
    assert room("estates:cottage").exits["east"]
    assert_equal 0, count_of(s, "estates:plank")
    assert_equal 0, escrow, "paid on to where it goes"
  end

  def test_a_failed_furnishing_puts_the_item_and_room_back
    pboot
    s = owner("Sam")
    to(s, "estates:cottage")
    bed = give(s, "estates:bed")
    fail_once(:history!, "furnished")
    assert_raises(RuntimeError) { @ps.furnish!(s, bed) }
    assert bed.location.equal?(s)
    refute bed.flag?("no_take")
    assert_nil bed["p_dep"]
    refute room("estates:cottage").flag?("bed")
    assert_empty @ps.furniture(rose)
  end

  # -- 4. belongings and storage ----------------------------------------------------------------------

  def stash(c)
    to(c, "estates:cottage")
    give(c, "estates:chest")
    act(c, "drop chest")
    give(c, "estates:plank", 2)
    act(c, "put plank in chest")
    chest = room("estates:cottage").contents.find { |i| i.is_a?(YamiMUD::Item) && i.proto_id == "estates:chest" }
    [chest, chest.contents.first]
  end

  def test_what_is_inside_containers_is_held_too
    pboot
    s = owner("Sam")
    chest, plank = stash(s)
    assert_equal s.id, plank["p_dep"]
    b = player("Bob", "estates:cottage")
    @ps.grant!(nil, rose, { "c:#{b.id}" => 100.0 })
    assert holds?(chest, s.id)
    assert holds?(plank, s.id), "the plank in the chest as well as the chest"
    assert_match(/held for its owner/, act(b, "get plank from chest"))
    assert_match(/held for its owner/, act(b, "get chest"))
    assert_match(/You get|You take/, act(s, "get chest"))
    assert s.items.include?(chest)
    assert_nil chest["p_hold"]
    assert_nil plank["p_hold"]
    assert_nil @ps.instance_variable_get(:@global)["held"][s.id]
  end

  def test_taking_out_of_a_container_needs_withdraw
    pboot
    s = owner("Sam")
    stash(s)
    e = player("Eve", "estates:cottage")
    act(s, "property role rose eve employee")
    assert_match(/can't take things from Rose Cottage/, act(e, "get plank from chest"))
    give(e, "estates:lamp")
    assert_match(/put/i, act(e, "put lamp in chest"), "an employee may still put things away")
    g = player("Gus", "estates:cottage")
    act(s, "property invite gus to rose")
    give(g, "estates:lamp")
    assert_match(/can't (leave things in|use the storage of) Rose Cottage/, act(g, "put lamp in chest"))
  end

  def test_storage_counts_what_containers_hold
    pboot("configure_property_type :house, storage: 2\n")
    s = owner("Sam")
    stash(s) # (a chest and a stack of planks in it: two things)
    give(s, "estates:lamp")
    assert_match(/no room for more \(2 things\)/, act(s, "put lamp in chest"))
    assert_match(/no room for more/, act(s, "drop lamp"))
  end

  def test_held_belongings_stay_protected_once_the_property_is_gone
    pboot
    s = owner("Sam")
    chest, plank = stash(s)
    admin = player("Ada", "estates:lane", role: "admin")
    act(admin, "propertyadmin delete rose")
    assert holds?(chest, s.id)
    assert holds?(plank, s.id)
    b = player("Bob", "estates:cottage")
    assert_nil @ps.at(room("estates:cottage")), "no longer a property"
    assert_match(/held for its owner/, act(b, "get chest"))
    @ps.stop
    assert_match(/held for its owner/, act(b, "get plank from chest"), "nor with properties switched off")
    to(s, "estates:cottage")
    act(s, "get chest")
    assert s.items.include?(chest)
  end

  def test_held_stacks_never_merge_with_anyone_elses
    pboot
    s = owner("Sam")
    to(s, "estates:cottage")
    give(s, "estates:plank", 3)
    act(s, "drop plank")
    b = player("Bob", "estates:cottage")
    @ps.grant!(nil, rose, { "c:#{b.id}" => 100.0 })
    held = room("estates:cottage").contents.find { |i| i.is_a?(YamiMUD::Item) && i.proto_id == "estates:plank" }
    assert holds?(held, s.id)
    give(b, "estates:plank", 2)
    act(b, "drop plank")
    planks = room("estates:cottage").contents.select { |i| i.is_a?(YamiMUD::Item) && i.proto_id == "estates:plank" }
    assert_equal 2, planks.size, "Bob's planks keep to themselves"
    assert_equal 3, YamiMUD::Gear::ItemData.qty(held)
    assert_match(/held for its owner/, act(b, "get all.plank"))
  end

  def test_nothing_goes_into_or_merges_with_what_is_held_for_another
    pboot
    s = owner("Sam")
    chest, plank = stash(s)
    b = player("Bob", "estates:cottage")
    @ps.grant!(nil, rose, { "c:#{b.id}" => 100.0 })
    give(b, "estates:plank", 2)
    assert_match(/held for its owner/, act(b, "put plank in chest"), "it would be Sam's when he took it back")
    assert_equal [plank], chest.contents
    # (Sam's held planks on the floor; Bob's beside them; any system that
    # tidies stacks there, as production and crafting do, keeps them apart)
    floor = room("estates:cottage")
    @world.transfer(plank, floor)
    act(b, "drop plank")
    bobs = floor.contents.find { |i| i.is_a?(YamiMUD::Item) && i.proto_id == "estates:plank" && !i.equal?(plank) }
    @engine.gear.merge_stack(floor, bobs)
    assert bobs.world, "Bob's planks don't merge into Sam's held stack"
    assert_equal 2, YamiMUD::Gear::ItemData.qty(plank)
    assert_equal b.id, bobs["p_dep"]
    assert holds?(plank, s.id)
    @engine.gear.merge_stack(floor, plank)
    assert_equal 2, YamiMUD::Gear::ItemData.qty(plank), "nor the other way round"
  end

  # -- 5. pending operations --------------------------------------------------------------------------

  def test_a_lease_offer_is_void_once_the_owners_change
    pboot
    s = owner("Sam")
    b = player("Bob", "estates:lane")
    give_money(b, 500)
    act(s, "property lease rose to bob for 20")
    assert rose.st["lease_offer"]
    @ps.grant!(nil, rose, { "c:#{player('Cal', 'estates:lane').id}" => 100.0 })
    assert_nil rose.st["lease_offer"]
    assert_match(/Nobody has offered you a lease/, act(b, "property rent rose"))
    assert_equal 500, crowns(b)
  end

  def test_a_lease_offered_by_a_dismissed_manager_is_void
    pboot
    s = owner("Sam")
    player("Mia", "estates:lane")
    b = player("Bob", "estates:lane")
    give_money(b, 500)
    act(s, "property role rose mia manager")
    m = @world.players.find { |p| p.name == "Mia" }
    act(m, "property lease rose to bob for 20")
    act(s, "property role rose mia none")
    assert_match(/no longer valid: whoever offered it may no longer let Rose Cottage/, act(b, "property rent rose"))
    assert_nil rose.st["lease_offer"]
    refute rose.leased?
    assert_equal 500, crowns(b)
  end

  def test_an_offline_owners_lease_offer_stands
    pboot
    s = owner("Sam")
    b = player("Bob", "estates:lane")
    give_money(b, 500)
    act(s, "property lease rose to bob for 20")
    @engine.save_all!
    @world.extract_character(s)
    act(b, "property rent rose")
    assert rose.leased?, "the owner, as saved, may still let it"
  end

  def test_a_sublease_offer_needs_its_lease
    pboot("configure_property_type :house, lease: :lodging\n")
    s = owner("Sam")
    b = player("Bob", "estates:lane")
    c = player("Cal", "estates:lane")
    give_money(b, 500)
    give_money(c, 500)
    act(s, "property lease rose to bob for 10")
    act(b, "property rent rose")
    act(b, "property lease rose to cal for 5")
    assert rose.st["lease_offer"]["sub"]
    act(b, "property lease rose end")
    act(s, "property lease rose to bob for 10")
    act(b, "property rent rose") # (a new lease, sublettable too)
    assert rose.leased?
    rose.st["lease_offer"] = @ps.lease_terms(rose, rent: 5).merge("sub" => true, "by" => b.id, "bn" => b.name, "parent" => "old", "to" => "c:#{c.id}",
                                                                  "currency" => "crowns", "until" => (@ps.now + 3600).round) # (made under the lease before)
    assert_match(/no longer valid: the lease it was made under has ended/, act(c, "property rent rose"))
    assert_nil rose.st["lease"]["sub"]
    assert_equal 500, crowns(c)
  end

  def order_extension(s)
    to(s, "estates:cottage")
    give(s, "estates:plank", 10)
    act(s, "property expand east Pantry")
    assert_equal 1, Array(rose.st["jobs"]).size
    assert_equal 150, escrow, "held until the work is done"
  end

  def test_work_ordered_by_someone_who_lost_their_authority_is_refunded
    pboot
    s = owner("Sam", money: 5000)
    order_extension(s)
    assert_equal 4850, crowns(s)
    @ps.grant!(nil, rose, { "c:#{player('Cal', 'estates:lane').id}" => 100.0 })
    seen = watch(:property_remodel_failed)
    hours(1)
    assert_nil room("estates:cottage").exits["east"]
    assert_equal 5000, crowns(s), "paid back"
    assert_equal 10, count_of(s, "estates:plank"), "the materials too"
    assert_equal 0, escrow
    assert_equal 1, seen[:property_remodel_failed].size
    assert_nil rose.st["jobs"]
  end

  def test_work_the_territory_no_longer_allows_is_refunded
    pboot
    s = owner("Sam", money: 5000)
    order_extension(s)
    (@engine.territories.holding("lane_ward").st["policies"] ||= {})["construction"] = "members"
    hours(1)
    assert_nil room("estates:cottage").exits["east"]
    assert_equal 5000, crowns(s)
    assert(rose.st["history"].any? { |h| h["event"] == "work_failed" })
  end

  def test_an_offline_owners_work_completes_across_a_restart
    pboot
    s = owner("Sam", money: 5000)
    order_extension(s)
    @engine.save_all!
    @world.extract_character(s)
    prestart
    hours(1)
    assert room("estates:cottage").exits["east"], "done for its owner, as saved"
    assert_equal 0, escrow
  end

  def test_an_offline_orderers_refund_is_held_for_them
    pboot
    s = owner("Sam", money: 5000)
    order_extension(s)
    @engine.save_all!
    @world.extract_character(s)
    @ps.grant!(nil, rose, { "c:#{player('Cal', 'estates:lane').id}" => 100.0 })
    hours(1)
    eco = @engine.economy
    assert_equal 150, eco.ledger.balance(eco.wallet_id_for("c-sam"), "crowns"), "the money to their purse"
    planks = rose.rooms.flat_map { |r| room(r).contents }.select { |i| i.is_a?(YamiMUD::Item) && i.proto_id == "estates:plank" }
    assert_equal 10, planks.sum { |i| YamiMUD::Gear::ItemData.qty(i) }
    assert(planks.all? { |i| holds?(i, "c-sam") }, "and the materials held for them")
  end

  def test_an_upgrade_ordered_by_one_who_is_no_longer_the_majority_is_refunded
    pboot
    s = owner("Sam", money: 5000)
    to(s, "estates:cottage")
    give(s, "estates:plank", 5)
    act(s, "property upgrade rose")
    c = player("Cal", "estates:lane")
    act(s, "property transfer rose to cal share 60")
    hours(2)
    assert_equal "modest", rose.tier_id
    assert_equal 5000, crowns(s)
    assert_equal 5, count_of(s, "estates:plank")
    assert c
  end
end
