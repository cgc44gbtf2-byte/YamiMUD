# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../territory_support"

# Immediate claims and grants check all of a territory's land
# (Claims#boundary_refusal) before anything is paid, used up or changes
# hands: a territory with a protected, restricted or no_claim room in it
# can't be acquired; staff assignment still overrides.
class TestTerritoryBoundaries < Minitest::Test
  include TerritorySupport

  PACKS = TerritorySupport::WITH_EXTRACTION

  WILD = <<~RUBY
    territory_type :frontier, name: "Frontier", level: 1, claimable: false, policies: { claims: :public }
    territory_type :holy, name: "Holy ground", level: 0, claimable: false
    configure_territory_type :estate, parents: %w[region frontier], cost: { amount: 20 }, materials: { "marches:survey_stake" => 1 }
    territory :wild_region, type: :frontier, name: "The Wild Frontier", areas: %w[wilds], controller: "faction:wardens"
    territory :wild_estate, type: :estate, name: "The Wild Estate", parent: :wild_region,
                            rooms: %w[wilds:trailhead wilds:quarry wilds:riverbank]
  RUBY

  def wboot
    pack("twild", WILD)
    tboot(PACKS + %w[twild])
    @h = t("wild_estate")
  end

  def claimant
    a = player("Alice", "wilds:trailhead")
    give_money(a, 100)
    give(a, "marches:survey_stake")
    a
  end

  def holy!(state: nil, protect: true)
    @world.geography.records["territory"] = { "riverside" => { "type" => "holy", "name" => "Riverside", "rooms" => ["wilds:riverbank"],
                                                               "protected" => protect } }
    @engine.world_definitions_changed
    @ts.change_state!(t("riverside"), state, force: true) if state
    @h = t("wild_estate")
  end

  def assert_untouched(a, out, why)
    assert_match(why, out)
    assert_equal "unclaimed", @h.state
    assert_nil @h.controller
    assert_equal 100, crowns(a), "nothing paid"
    assert_equal 1, count_of(a, "marches:survey_stake"), "nothing used up"
    refute(Array(@h.st["history"]).any? { |e| e["event"] == "claimed" })
  end

  def test_clean_land_is_claimed
    wboot
    a = claimant
    assert_match(/held by Alice/, act(a, "territory claim"))
    assert_equal 80, crowns(a)
  end

  def test_a_protected_room_inside_stops_an_immediate_claim
    wboot
    holy!
    a = claimant
    seen = watch(:territory_claimed, :before_territory_claim)
    assert_untouched(a, act(a, "territory claim wild estate"), /can't be claimed: Riverside is protected/)
    assert_empty seen[:territory_claimed]
    assert_empty seen[:before_territory_claim], "refused before anyone is asked"
  end

  def test_a_restricted_territory_over_a_room_stops_an_immediate_claim
    wboot
    holy!(state: "restricted", protect: false)
    a = claimant
    assert_untouched(a, act(a, "territory claim wild estate"), /Riverside is restricted/)
  end

  def test_a_no_claim_room_stops_an_immediate_claim
    wboot
    room("wilds:quarry").set_flag("no_claim")
    a = claimant
    assert_untouched(a, act(a, "territory claim wild estate"), /can no longer be claimed \(The Old Quarry\)/)
  end

  def test_awards_keep_to_the_same_bounds
    wboot
    holy!
    a = claimant
    e = assert_raises(YamiMUD::ValidationError) { @ts.claim!(a, @h, method: "quest", requirements: false) }
    assert_match(/Riverside is protected/, e.message)
    assert_nil @h.controller
  end

  def granter
    wardens_faction!
    @h = t("wild_estate")
    warden("Wendy", "wilds:trailhead", rank: 300)
  end

  def test_grants_of_land_with_protected_or_restricted_rooms_are_refused
    wboot
    holy!
    w = granter
    e = assert_raises(YamiMUD::ValidationError) { @ts.grant!(w, t("wild_estate"), "c:c-alice") }
    assert_match(/can't be granted: Riverside is protected/, e.message)
    assert_nil t("wild_estate").controller
    holy!(state: "restricted", protect: false)
    e = assert_raises(YamiMUD::ValidationError) { @ts.grant!(w, t("wild_estate"), "c:c-alice") }
    assert_match(/Riverside is restricted/, e.message)
    @world.geography.records["territory"] = {}
    @engine.world_definitions_changed
    room("wilds:quarry").set_flag("no_claim")
    assert_match(/can't be granted: land there can no longer be claimed/, act(w, "territory grant wild estate to c:c-alice"))
    assert_nil t("wild_estate").controller
  end

  def test_a_grant_of_clean_land_goes_through
    wboot
    w = granter
    @ts.grant!(w, t("wild_estate"), "c:c-alice")
    assert_equal "c:c-alice", t("wild_estate").controller
  end

  def test_staff_assignment_still_overrides
    wboot
    holy!
    admin = player("Ada", "wilds:trailhead", role: "admin")
    player("Alice", "wilds:quarry")
    @ts.claim!(admin, @h, method: "admin")
    assert_equal "c:c-ada", @h.controller, "an admin claim"
    @ts.assign!(nil, @h, nil)
    assert_match(/claimed, Alice/, act(admin, "territoryadmin assign wild estate c:c-alice"))
    assert_equal "c:c-alice", t("wild_estate").controller
  end
end
