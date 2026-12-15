# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../property_support"

# Property ownership and real estate (docs/PROPERTY.md): definitions,
# where properties are, buying, listings, offers, auctions with escrow,
# shares, grants, belongings held for those who lose access, roles and
# permissions, keys, codes, doors, every way in, territories, the API and
# the commands, with the property pack's Tanners' Lane.
class TestProperty < Minitest::Test
  include PropertySupport

  # -- dormancy and definitions -----------------------------------------------------------------

  def test_dormant_without_definitions
    pboot(packs: %w[example worldkit rpg resources equipment economy], ward: false)
    refute @ps.active?
    a = player("Alice")
    assert_match(/no property/, act(a, "property"))
    assert_nil @ps.at(room)
    @engine.save_all!
    refute Dir.exist?(File.join(@root, "data", "property")), "nothing is saved"
  end

  def test_the_pack_loads_and_indexes_its_rooms
    pboot
    assert @ps.active?
    assert_empty @ps.defs.problems
    assert_equal "rose_cottage", @ps.at(room("estates:cottage_loft")).id
    assert_nil @ps.at(room("estates:lane"))
    assert_equal room("estates:lane"), @ps.exterior(rose)
    assert_equal 5, @ps.estates.count { |p| @ps.asking(p) }, "listed for sale"
    a = player("Alice", "estates:lane")
    give_money(a, 50)
    act(a, "open north")
    assert_match(/Rose Cottage · for sale, 4 gold crowns/, act(a, "north"))
  end

  def test_invalid_definitions_are_reported
    pboot
    probs = @ps.check_records(
      "property" => { "twin" => { "type" => "house", "rooms" => ["estates:cottage"] },
                      "ghost" => { "type" => "castle", "rooms" => ["estates:plot"] },
                      "big" => { "type" => "apartment", "rooms" => %w[estates:office estates:lane estates:plot] },
                      "split" => { "type" => "house", "rooms" => %w[estates:office sanctum:hall] },
                      "badshare" => { "type" => "land", "rooms" => ["estates:office"], "owners" => { "c:a" => 60, "c:b" => 60 } } },
      "property_type" => { "odd" => { "tiers" => ["nope"] } }
    ).join("\n")
    assert_match(/twin: estates:cottage is already part of rose_cottage/, probs)
    assert_match(/ghost: type: no property_type castle/, probs)
    assert_match(/big: 3 rooms: a Apartment has at most 2/, probs)
    assert_match(/split: a property's rooms are in one area/, probs)
    assert_match(/badshare: .*add up to 120/, probs)
    assert_match(/property_type odd: tiers: no property_tier nope/, probs)
  end

  # -- buying ------------------------------------------------------------------------------------

  def test_buying_pays_the_price_and_the_fee_once
    pboot
    a = player("Alice", "estates:cottage")
    give_money(a, 1000)
    seen = watch(:before_property_purchase, :property_purchased, :property_sold)
    assert_match(/now owned by Alice/, act(a, "property buy"))
    assert_equal({ "c:c-alice" => 100.0 }, rose.owners)
    assert_equal 1000 - 400 - 8, crowns(a), "price and a 2% fee"
    assert_equal 8, @engine.economy.ledger.balance("t:ward", "crowns"), "the fee to the territory's treasury"
    assert_equal 1, seen[:property_purchased].size
    assert_empty seen[:property_sold], "nobody sold it"
    b = player("Bob", "estates:cottage")
    give_money(b, 1000)
    assert_match(/isn't for sale/, act(b, "property buy rose"))
    assert_equal 1000, crowns(b)
  end

  def test_where_property_can_be_bought
    pboot
    a = player("Alice", "estates:warehouse")
    give_money(a, 1000)
    assert_match(/Go to Rose Cottage \(or an estate agent\)/, act(a, "property buy rose"))
    to(a, "estates:office")
    @world.spawn("estates:agent", into: room("estates:office")) unless room("estates:office").actors.any? { |x| x.is_a?(YamiMUD::Mobile) }
    assert_match(/now owned by Alice/, act(a, "property buy rose"), "through the estate clerk")
  end

  def test_a_cancelled_or_unaffordable_purchase_changes_nothing
    pboot
    a = player("Alice", "estates:cottage")
    give_money(a, 100)
    assert_match(/costs 4 gold crowns, 8 copper bits with fees/, act(a, "property buy"))
    give_money(a, 900)
    @engine.events.subscribe(:before_property_purchase, owner: :test) { |e| e.cancel!("The clerk is out.") }
    assert_match(/The clerk is out/, act(a, "property buy"))
    assert_equal 1000, crowns(a)
    refute rose.owned?
  end

  def test_a_sale_that_fails_midway_leaves_money_and_owners_as_they_were
    pboot
    seller = owner("Sam")
    @ps.list!(seller, rose, 300)
    b = player("Bob", "estates:cottage")
    give_money(b, 1000)
    eco = @engine.economy
    real = eco.method(:pay)
    calls = 0
    eco.define_singleton_method(:pay) do |**kw|
      calls += 1
      raise YamiMUD::ValidationError, "the bank is closed" if calls == 2 # (the fee, after the seller was paid)

      real.call(**kw)
    end
    assert_raises(YamiMUD::ValidationError) { @ps.buy!(b, rose) }
    eco.singleton_class.send(:remove_method, :pay)
    assert_equal({ "c:c-sam" => 100.0 }, rose.owners, "still Sam's")
    assert_equal 1000, crowns(b), "nothing paid"
    assert_equal 2000, crowns(seller), "nothing received"
    assert rose.listed?
  end

  def test_shares_split_the_proceeds
    pboot
    s1 = owner("Sam")
    s2 = player("Tia", "estates:lane")
    @ps.transfer!(s1, rose, "c:c-tia", share: 25)
    assert_equal({ "c:c-sam" => 75.0, "c:c-tia" => 25.0 }, rose.owners)
    assert_match(/isn't yours to sell/, act(s2, "property sell rose for 400"), "a quarter share can't sell")
    @ps.list!(s1, rose, 400)
    b = player("Bob", "estates:cottage")
    give_money(b, 1000)
    act(b, "property buy")
    assert_equal 2000 + 300, crowns(s1)
    assert_equal 100, crowns(s2)
  end

  # -- offers and auctions ---------------------------------------------------------------------------

  def test_private_offers
    pboot
    s = owner("Sam")
    b = player("Bob", "estates:lane")
    c = player("Cid", "estates:lane")
    give_money(b, 500)
    assert_match(/You offer Rose Cottage to Bob for 2 gold crowns/, act(s, "property offer rose to bob for 200"))
    assert_match(/isn't to you/, act(c, "property accept rose"))
    assert_match(/now owned by Bob/, act(b, "property accept rose"))
    assert_equal 500 - 200 - 4, crowns(b)
    assert_equal 2200, crowns(s)
    assert_match(/Nobody has offered/, act(b, "property accept rose"))
  end

  def test_auctions_hold_bids_in_escrow_and_sell_to_the_highest
    pboot
    s = owner("Sam")
    b = player("Bob", "estates:lane")
    c = player("Cid", "estates:lane")
    give_money(b, 1000)
    give_money(c, 1000)
    act(s, "property auction rose from 300 for 2")
    assert_match(/least you can bid is 3 gold crowns/, act(b, "property bid rose 250"))
    act(b, "property bid rose 300")
    assert_equal 700, crowns(b), "held in escrow"
    act(c, "property bid rose 350")
    assert_equal 1000, crowns(b), "outbid: paid back at once"
    assert_equal 650, crowns(c)
    assert_match(/must run its course/, (begin; @ps.cancel_auction!(s, rose); rescue YamiMUD::ValidationError => e; e.message; end))
    hours(3)
    assert_equal({ "c:c-cid" => 100.0 }, rose.owners)
    assert_equal 2000 + 350 - 7, crowns(s), "the bid less the fee"
    assert_equal 0, @engine.economy.ledger.balance("t:property_escrow", "crowns"), "escrow empty"
  end

  def test_an_auction_without_bids_ends_quietly
    pboot
    s = owner("Sam")
    act(s, "property auction rose from 300 for 1")
    hours(2)
    assert_nil rose.st["auction"]
    assert_equal({ "c:c-sam" => 100.0 }, rose.owners)
  end

  # -- ownership changes keep belongings safe ----------------------------------------------------------

  def test_a_former_owners_belongings_are_held_and_reclaimed
    pboot
    s = owner("Sam")
    to(s, "estates:cottage")
    give(s, "estates:bed")
    give(s, "estates:plank", 3)
    act(s, "property furnish bed")
    act(s, "drop plank")
    @ps.list!(s, rose, 300)
    b = player("Bob", "estates:cottage")
    give_money(b, 1000)
    act(b, "property buy")
    bed = room("estates:cottage").contents.find { |i| i.respond_to?(:proto_id) && i.proto_id == "estates:bed" }
    assert bed, "nothing moved or destroyed"
    assert_equal "c-sam", bed["p_hold"]
    assert_match(/held for its owner/, act(b, "get bed"))
    assert_match(/held for its owner/, act(b, "get plank"))
    to(s, "estates:lane")
    assert_match(/You take back/, act(s, "property reclaim"))
    assert_equal 1, count_of(s, "estates:bed")
    assert_equal 3, count_of(s, "estates:plank")
    assert_empty room("estates:cottage").contents.select { |i| i.is_a?(YamiMUD::Item) }
  end

  # -- roles, permissions, keys, codes ---------------------------------------------------------------

  def test_entry_needs_a_role_a_guest_invitation_a_key_or_the_code
    pboot
    s = owner("Sam")
    b = player("Bob", "estates:lane")
    act(s, "open north")
    assert_match(/Rose Cottage is private/, act(b, "north"))
    act(s, "property invite bob for 1 to rose")
    assert_match(/Rose Cottage/, act(b, "north"))
    to(b, "estates:lane")
    hours(2)
    assert_match(/is private/, act(b, "north"), "the invitation ran out")
    key = @ps.make_key!(s, rose)
    @world.transfer(key, b)
    assert_match(/Rose Cottage/, act(b, "north"), "with a key")
    to(b, "estates:lane")
    @ps.rekey!(s, rose)
    assert_match(/is private/, act(b, "north"), "the locks were changed")
    act(s, "property code rose set 4711")
    assert_match(/Wrong code/, act(b, "property code rose 1234"))
    act(b, "property code rose 4711")
    assert_match(/Rose Cottage/, act(b, "north"), "with the code")
  end

  def test_keys_are_limited_and_only_the_doors_permission_makes_them
    pboot
    s = owner("Sam")
    b = player("Bob", "estates:lane")
    assert_match(/doors aren't yours/, act(b, "property key rose"))
    5.times { @ps.make_key!(s, rose) }
    assert_match(/has all the keys its locks allow \(5\)/, act(s, "property key rose"))
    @ps.rekey!(s, rose)
    assert_match(/key to Rose Cottage made/, act(s, "property key rose"))
  end

  def test_roles_groups_and_permission_changes
    pboot
    s = owner("Sam")
    m = player("Meg", "estates:lane")
    e = player("Eve", "estates:lane")
    g = player("Gus", "estates:lane")
    act(s, "property role rose meg manager")
    act(s, "property role rose eve employee")
    assert @ps.permit?(m, "tenants", room("estates:cottage"))
    refute @ps.permit?(e, "withdraw", room("estates:cottage"))
    assert @ps.permit?(e, "deposit", room("estates:cottage"))
    act(s, "property group rose cleaners add gus")
    act(s, "property group rose cleaners perms enter storage")
    assert @ps.permit?(g, "storage", room("estates:cottage"))
    assert_match(/Only its owners set its permissions/, act(m, "property permissions rose employee enter withdraw"))
    act(s, "property permissions rose employee enter withdraw")
    assert @ps.permit?(e, "withdraw", room("estates:cottage"))
    assert_match(/Only its owners appoint managers/, act(m, "property role rose gus manager"))
    assert_match(/Only its owners let others sell/, act(m, "property group rose cleaners perms sell"))
    assert_match(/isn't yours to sell|Only owners/, act(m, "property sell rose for 10"))
  end

  def test_faction_and_business_owners
    pboot
    rose_f = rose
    @ps.grant!(nil, rose_f, { "faction:wardens" => 100.0 })
    wardens_faction!
    w = warden("Wendy", "estates:lane", rank: 300)
    r = warden("Rob", "estates:lane", rank: 50)
    assert_equal ["owner", "public"], @ps.roles_of(w, rose)
    assert_includes @ps.roles_of(r, rose), "member"
    assert @ps.permit?(r, "enter", room("estates:cottage"))
    refute @ps.permit?(r, "sell", room("estates:cottage"))
  end

  def test_doors_and_locks_follow_the_property
    pboot
    s = owner("Sam")
    b = player("Bob", "estates:lane")
    act(s, "property lock rose")
    assert room("estates:lane").exits["north"].locked?
    assert_match(/lack the key|doors aren't yours/, act(b, "unlock north"))
    act(s, "unlock north")
    refute room("estates:lane").exits["north"].locked?, "the owner unlocks without a key"
    act(s, "close north") if !room("estates:lane").exits["north"].closed?
    k = @ps.make_key!(s, rose)
    @world.transfer(k, b)
    act(s, "lock north")
    assert_match(/You unlock/, act(b, "unlock north"), "a key of the property")
    assert_match(/You open/, act(b, "open north"))
  end

  # -- every way in ----------------------------------------------------------------------------------------

  def test_teleports_and_other_moves_are_turned_back
    pboot
    owner("Sam")
    b = player("Bob", "estates:lane")
    seen = watch(:property_access_denied)
    @world.move_actor(b, room("estates:cottage_loft")) # (a teleport, a script: no exit taken)
    assert_equal "estates:lane", b.room.id, "turned back to where they came from"
    assert(seen[:property_access_denied].any? { |e| e[:turned_back] })
    to(b, "sanctum:hall")
    @world.move_actor(b, room("estates:cottage"))
    assert_equal "sanctum:hall", b.room.id
  end

  def test_a_type_can_allow_teleporting_in
    pboot("configure_property_type :house, teleport: true\n")
    owner("Sam")
    b = player("Bob", "estates:lane")
    @world.move_actor(b, room("estates:cottage"))
    assert_equal "estates:cottage", b.room.id
  end

  # -- territories ------------------------------------------------------------------------------------

  def test_territories_come_first_and_never_take_property
    pboot
    s = owner("Sam")
    ward = t("lane_ward")
    ward.st["policies"] = { "construction" => "none" }
    to(s, "estates:cottage")
    assert_match(/does not allow building here/, act(s, "property expand east Pantry"), "the territory's construction policy")
    ward.st["policies"] = {}
    @ts.assign!(nil, ward, "org:ferrymen")
    @ts.change_state!(ward, "occupied")
    @ts.assign!(nil, ward, nil)
    assert_equal({ "c:c-sam" => 100.0 }, rose.owners, "a change of sovereign doesn't confiscate property")
    ward.st["policies"] = { "entry" => "none" }
    @ts.assign!(nil, ward, "faction:wardens")
    ok, why, = @ps.permit(s, "remodel", room("estates:cottage"))
    assert ok, why
  end

  # -- API and commands ---------------------------------------------------------------------------------

  def test_the_scripting_api
    pboot
    api = @engine.api
    assert_equal @ps, api.properties
    a = player("Alice", "estates:lane")
    api.properties.grant!(nil, api.properties.property("old_warehouse"), ["c:c-alice"], why: "inherited")
    assert api.properties.owns?(a, "old_warehouse")
    assert_equal ["old_warehouse"], api.properties.owned_by("c:c-alice").map(&:id)
    assert_equal "old_warehouse", api.properties.property_at("estates:warehouse").id
    assert api.properties.permit?(a, "storage", room("estates:warehouse"))
    assert_equal({ "c:c-alice" => 100.0 }, api.properties.owners_of("old_warehouse"))
  end

  def test_the_commands
    pboot
    s = owner("Sam")
    to(s, "estates:cottage")
    assert_match(/You are here as: owner/, act(s, "property"))
    assert_match(/Properties \(5\)/, act(s, "property list"))
    assert_match(/Rose Cottage/, act(s, "property list mine"))
    assert_match(/Corner Shop/, act(s, "property list sale"))
    assert_match(/a house \(Modest\)/, act(s, "property inspect"))
    assert_match(/Permissions of Rose Cottage/, act(s, "property permissions rose"))
    assert_match(/Taxes of Rose Cottage/, act(s, "property taxes rose"))
    assert_match(/Charges of Rose Cottage/, act(s, "property maintenance rose"))
    assert_match(/granted|transferred/, act(s, "property history rose"))
    assert_match(/Finances of Rose Cottage/, act(s, "property finances rose"))
    assert_match(/Nothing of yours is held/, act(s, "property reclaim"))
    assert_match(/no property called/, act(s, "property inspect atlantis"))
  end

  def test_staff_commands
    pboot
    admin = player("Ada", "estates:lane", role: "admin")
    player("Bob", "estates:lane")
    assert_match(/Rose Cottage: Bob/, act(admin, "propertyadmin assign rose bob"))
    assert_match(/for sale at/, act(admin, "propertyadmin list rose 900"))
    assert_match(/sound|warning|error/, act(admin, "propertyadmin validate"))
    assert_match(/rose_cottage/, act(admin, "propertyadmin audit rose"))
    assert_match(/Rose Cottage: nobody/, act(admin, "propertyadmin assign rose none"))
    assert_equal "Huh?", act(player("Pat", "estates:lane"), "propertyadmin validate")
  end
end
