# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../property_support"

# Final property hardening (docs/PROPERTY.md#transactions, #remodelling,
# #owners): failures that restore removed rooms, their exits, occupants
# and furniture, unmake refunds and leave a deletion undone; materials
# reserved in the economy's escrow so no two jobs spend the same units and
# none are lost or made; partial share transfers that reconcile access,
# belongings and what departing shareholders started.
class TestPropertyFinal < Minitest::Test
  include PropertySupport

  def escrow = @engine.economy.ledger.balance("t:property_escrow", "crowns")
  def vault = @engine.economy.vault
  def planks_anywhere = all_planks.sum { |i| YamiMUD::Gear::ItemData.qty(i) }

  def all_planks
    out = []
    @world.each_item { |i| out << i if i.proto_id == "estates:plank" }
    out
  end

  def reserved_planks = all_planks.select { |i| vault.held?(i) }.sum { |i| YamiMUD::Gear::ItemData.qty(i) }

  def fail_once(meth, match = nil)
    fired = [false]
    @ps.singleton_class.send(:define_method, meth) do |*a, **k, &b|
      if !fired[0] && (match.nil? || a.any? { |x| x.to_s == match.to_s })
        fired[0] = true
        raise "injected failure in #{meth}"
      end
      super(*a, **k, &b)
    end
    fired
  end

  def item_in(room_id, proto) = room(room_id).contents.find { |i| i.is_a?(YamiMUD::Item) && i.proto_id == proto }

  # A cottage with a pantry (built at once), a chest and a lamp (furniture) in it.
  def with_pantry(extra = "")
    pboot("configure_remodel_template :extension, seconds: 0\nconfigure_remodel_template :demolish, seconds: 0\n#{extra}")
    s = owner("Sam", money: 5000)
    to(s, "estates:cottage")
    give(s, "estates:plank", 10)
    act(s, "property expand east Pantry")
    pantry = room(room("estates:cottage").exits["east"].to)
    to(s, pantry.id)
    give(s, "estates:chest")
    act(s, "drop chest")
    give(s, "estates:lamp")
    act(s, "property furnish lamp")
    [s, pantry]
  end

  # -- 1. complete rollback ---------------------------------------------------------------------------

  def test_a_failed_room_removal_puts_the_room_back_whole
    s, pantry = with_pantry
    g = player("Gus", pantry.id)
    act(s, "property invite gus to rose")
    lamp = item_in(pantry.id, "estates:lamp")
    chest = item_in(pantry.id, "estates:chest")
    money = crowns(s)
    fail_once(:history!, "remodeled") # (after the room has gone)
    assert_raises(RuntimeError) { @ps.remodel!(s, rose, "demolish") }
    assert @world.room(pantry.id).equal?(pantry), "the very room, back in the world"
    assert_includes pantry.area.rooms.keys, pantry.id
    assert_equal pantry.id, room("estates:cottage").exits["east"].to
    assert_equal "estates:cottage", pantry.exits["west"].to
    assert chest.location.equal?(pantry)
    assert lamp.location.equal?(pantry)
    assert lamp.flag?("no_take")
    assert_equal pantry.id, @ps.furniture(rose)[lamp.id]["room"]
    assert g.room.equal?(pantry), "who was there is there again"
    assert s.room.equal?(pantry)
    assert_equal rose, @ps.at(pantry), "and the index knows it"
    assert_includes rose.rooms, pantry.id
    assert_equal money, crowns(s)
    @ps.remodel!(s, rose, "demolish")
    assert_nil @world.room(pantry.id)
    assert chest.location.equal?(room("estates:cottage"))
  end

  def test_a_rolled_back_refund_unmakes_what_it_made
    pboot
    s = owner("Sam")
    to(s, "estates:cottage")
    job = { "id" => "jold", "t" => 1, "kind" => "remodel", "template" => "extension", "room" => "estates:cottage", "args" => { "dir" => "east" },
            "by" => s.id, "materials" => { "estates:plank" => 4 } } # (ordered before materials were reserved: they were used up then)
    assert_raises(RuntimeError) do
      @engine.economy.atomic do
        @ps.cancel_job!(rose, job, "test")
        raise "the unit fails"
      end
    end
    assert_equal 0, planks_anywhere, "nothing made by a refund that didn't happen"
    @engine.economy.atomic { @ps.cancel_job!(rose, job, "test") }
    assert_equal 4, count_of(s, "estates:plank")
  end

  def test_a_rolled_back_refund_leaves_reserved_materials_in_escrow
    pboot
    s = owner("Sam", money: 5000)
    to(s, "estates:cottage")
    give(s, "estates:plank", 10)
    act(s, "property expand east Pantry")
    job = rose.st["jobs"].first
    assert_raises(RuntimeError) do
      @engine.economy.atomic do
        @ps.cancel_job!(rose, job, "test")
        raise "the unit fails"
      end
    end
    assert_equal 10, reserved_planks
    assert_equal 0, count_of(s, "estates:plank")
    assert_equal 10, planks_anywhere
    @engine.economy.atomic { @ps.cancel_job!(rose, job, "test") }
    @engine.economy.atomic { @ps.cancel_job!(rose, job, "again") }
    assert_equal 10, count_of(s, "estates:plank"), "given back once"
    assert_equal 10, planks_anywhere
  end

  def test_a_failed_deletion_changes_nothing
    s, pantry = with_pantry
    b = player("Bob", "estates:lane")
    give_money(b, 1000)
    give(s, "estates:plank", 5)
    act(s, "property upgrade rose") # (work in progress, its money and materials in escrow)
    act(s, "property auction rose from 100")
    act(b, "property bid rose 300")
    g = player("Gus", pantry.id)
    chest = item_in(pantry.id, "estates:chest")
    lamp = item_in(pantry.id, "estates:lamp")
    held_escrow = escrow
    seen = watch(:property_deleted, :property_auction_ended)
    admin = player("Ada", "estates:lane", role: "admin")
    fail_once(:publish, "property_deleted") # (the last step of all)
    assert_raises(RuntimeError) { @ps.delete!(admin, rose) }
    assert_equal held_escrow, escrow, "no refund that didn't happen"
    assert_equal 300, rose.st["auction"]["bid"]["amount"]
    assert_equal 1, rose.st["jobs"].size
    assert_equal 5, reserved_planks
    assert_equal({ "c:#{s.id}" => 100.0 }, rose.owners)
    assert @world.room(pantry.id).equal?(pantry)
    assert_equal pantry.id, room("estates:cottage").exits["east"].to
    assert chest.location.equal?(pantry)
    assert_nil chest["p_hold"]
    assert lamp.flag?("no_take")
    assert g.room.equal?(pantry)
    assert_equal rose, @ps.at(pantry)
    assert_empty @ps.instance_variable_get(:@global)["held"]
    assert_nil @world.geography.records.dig("property", "rose_cottage")
    assert_empty seen.values.flatten
    @ps.delete!(admin, rose)
    assert_equal 0, escrow
    assert_equal 1000, crowns(b)
    assert_nil @world.room(pantry.id)
    assert_equal s.id, chest["p_hold"]
  end

  # -- 2. material reservation ------------------------------------------------------------------------

  def test_two_jobs_in_one_unit_cannot_spend_the_same_materials
    pboot
    s = owner("Sam", money: 5000)
    to(s, "estates:cottage")
    give(s, "estates:plank", 10)
    why = nil
    @engine.economy.atomic do
      @ps.remodel!(s, rose, "extension", args: { "dir" => "east", "name" => "Pantry" }) # (10 planks)
      begin
        @ps.upgrade!(s, rose) # (5 more)
      rescue YamiMUD::ValidationError => e
        why = e.message
      end
    end
    assert_match(/You need 5 x a plank/, why)
    assert_equal 10, reserved_planks
    assert_equal 1, rose.st["jobs"].size
    assert_equal 10, planks_anywhere
  end

  def test_reserved_materials_are_nobody_elses
    pboot
    s = owner("Sam", money: 5000)
    to(s, "estates:cottage")
    give(s, "estates:plank", 12)
    act(s, "property expand east Pantry")
    assert_equal 2, count_of(s, "estates:plank"), "only the units the work needs"
    assert_match(/You need 5 x a plank/, act(s, "property upgrade rose"))
    assert_equal 10, reserved_planks
  end

  def test_materials_are_conserved_by_completion_cancellation_and_rollback
    pboot
    s = owner("Sam", money: 5000)
    to(s, "estates:cottage")
    give(s, "estates:plank", 10)
    assert_raises(RuntimeError) do
      @engine.economy.atomic do
        @ps.remodel!(s, rose, "extension", args: { "dir" => "east", "name" => "Pantry" })
        raise "the unit fails"
      end
    end
    assert_equal 10, count_of(s, "estates:plank"), "a rolled-back order reserves nothing"
    assert_equal 0, reserved_planks
    assert_equal 10, planks_anywhere
    act(s, "property expand east Pantry")
    @ps.grant!(nil, rose, { "c:#{player('Cal', 'estates:lane').id}" => 100.0 })
    hours(1)
    assert_equal 10, count_of(s, "estates:plank"), "cancelled: the same units back"
    assert_equal 10, planks_anywhere
    @ps.grant!(nil, rose, { "c:#{s.id}" => 100.0 })
    act(s, "property expand east Pantry")
    hours(1)
    assert room("estates:cottage").exits["east"]
    assert_equal 0, planks_anywhere, "done: used up, nothing left anywhere"
  end

  def test_completion_that_fails_keeps_the_materials_reserved
    pboot
    s = owner("Sam", money: 5000)
    to(s, "estates:cottage")
    give(s, "estates:plank", 10)
    act(s, "property expand east Pantry")
    fail_once(:history!, "remodeled")
    begin
      @ps.settle_jobs!(rose, @ps.now + 7200)
    rescue RuntimeError
      nil
    end
    assert_equal 10, reserved_planks, "back in escrow"
    assert_equal 1, rose.st["jobs"].size
    assert_nil room("estates:cottage").exits["east"]
    @ps.settle_jobs!(rose, @ps.now + 7200)
    assert room("estates:cottage").exits["east"]
    assert_equal 0, planks_anywhere
  end

  # -- 3. partial transfers ---------------------------------------------------------------------------

  def three(sam = 50, cal = 30, dee = 20)
    cs = %w[Sam Cal Dee].map { |n| player(n, "estates:cottage").tap { |c| give_money(c, 2000) } }
    @ps.grant!(nil, rose, cs.zip([sam, cal, dee]).to_h { |c, sh| ["c:#{c.id}", sh] })
    cs
  end

  def test_a_departing_shareholders_access_and_belongings
    pboot
    s, c, d = three(60, 25, 15)
    give(c, "estates:chest")
    act(c, "drop chest")
    chest = item_in("estates:cottage", "estates:chest")
    give(c, "estates:plank", 2)
    act(c, "put plank in chest")
    plank = chest.contents.first
    act(s, "property key rose")
    act(c, "property key rose")
    act(s, "property code rose set 4321")
    act(s, "property role rose cal manager")
    assert_equal "manager", rose.st["roles"][c.id]
    act(c, "property transfer rose to dee share 25")
    assert_equal({ "c:#{s.id}" => 60.0, "c:#{d.id}" => 40.0 }, rose.owners)
    assert_equal c.id, chest["p_hold"], "what the leaver left is held for them"
    assert_equal c.id, plank["p_hold"]
    assert_match(/held for its owner/, act(s, "get chest"))
    refute @ps.valid_key?(c, rose), "their key opens nothing"
    assert_nil rose.st["code"]
    assert_nil rose.st["roles"][c.id]
    refute @ps.allowed?(c, rose, "enter")
    act(c, "get chest")
    assert c.items.include?(chest), "and they take it back"
  end

  def test_a_listing_and_offers_go_with_the_authority_that_made_them
    pboot
    s, c, = three(60, 30, 10)
    b = player("Bob", "estates:cottage")
    give_money(b, 1000)
    act(s, "property sell rose for 500")
    act(s, "property transfer rose to dee share 5") # (55%: still the majority)
    assert rose.st["listing"], "kept while its maker may still sell"
    act(s, "property lease rose to bob for 20")
    act(s, "property transfer rose to cal share 20") # (35%: no longer)
    assert_nil rose.st["listing"]
    assert rose.st["lease_offer"], "a co-owner may still let it: that offer stands"
    assert(rose.st["history"].any? { |h| h["event"] == "listing_void" })
    assert_match(/isn't for sale/, act(b, "property buy rose"))
    assert_equal 1000, crowns(b)
    assert c
  end

  def test_an_auction_called_off_when_its_seller_loses_authority
    pboot
    wardens_faction!
    w = warden("Wendy", "estates:lane")
    @ps.grant!(nil, rose, { "faction:wardens" => 100.0 })
    b = player("Bob", "estates:lane")
    give_money(b, 1000)
    act(w, "property auction rose from 100")
    act(b, "property bid rose 300")
    assert_equal 300, escrow
    w.adjust_reputation("wardens", -200) # (no longer a captain)
    hours(25)
    assert_nil rose.st["auction"], "called off, not sold"
    assert_equal({ "faction:wardens" => 100.0 }, rose.owners)
    assert_equal 0, escrow
    assert_equal 1000, crowns(b)
  end

  def test_a_bid_on_an_auction_whose_seller_lost_authority
    pboot
    wardens_faction!
    w = warden("Wendy", "estates:lane")
    @ps.grant!(nil, rose, { "faction:wardens" => 100.0 })
    b = player("Bob", "estates:lane")
    c = player("Cal", "estates:lane")
    give_money(b, 1000)
    give_money(c, 1000)
    act(w, "property auction rose from 100")
    act(b, "property bid rose 300")
    w.adjust_reputation("wardens", -200)
    assert_match(/called off/, act(c, "property bid rose 400"))
    assert_equal 1000, crowns(b), "the standing bid paid back"
    assert_equal 1000, crowns(c)
    assert_nil rose.st["auction"]
  end

  def test_staff_and_definition_listings_stand
    pboot
    s = owner("Sam")
    admin = player("Ada", "estates:lane", role: "admin")
    act(admin, "propertyadmin list rose 900")
    act(s, "property transfer rose to #{player('Cal', 'estates:lane').name.downcase} share 60")
    assert rose.st["listing"], "staff's listing stands whoever owns what"
    assert_equal 900, rose.st["listing"]["price"]
    assert_equal 150, pr("empty_plot").then { |p| @ps.asking(p)[0] }
  end
end
