# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../territory_support"

# Pending claims (docs/TERRITORY.md#claiming): on completion the whole of
# a territory's land is checked again, whatever it is made of (rooms,
# areas, zones; with or without a seat); and claims saved before
# claimant names were kept still complete, or fail safely.
class TestTerritoryPending < Minitest::Test
  include TerritorySupport

  PACKS = TerritorySupport::WITH_EXTRACTION

  WILD = <<~RUBY
    configure_territory_type :estate, establish: 3600, cost: { amount: 0 }
    territory :wild_estate, type: :estate, name: "The Wild Estate", areas: %w[wilds]
  RUBY

  def wboot(extra = "")
    pack("twild", WILD + extra)
    tboot(PACKS + %w[twild])
    @h = t("wild_estate")
  end

  def claim(name = "Alice", where = "wilds:trailhead")
    a = player(name, where)
    give_money(a, 100)
    assert_match(/stake a claim/, act(a, "territory claim wild estate"))
    a
  end

  def failure_why(h = @h) = h.st["history"].reverse.find { |e| e["event"] == "claim_failed" }&.[]("why")

  def test_an_area_territory_without_a_seat_rechecks_every_room
    wboot
    assert_nil @h["seat"]
    claim
    room("wilds:quarry").set_flag("no_claim") # (a room far from where the claim was made)
    advance(3700)
    assert_equal "unclaimed", @h.state
    assert_match(/can no longer be claimed \(The Old Quarry\)/, failure_why)
  end

  def test_protected_land_laid_over_an_area_meanwhile
    wboot
    claim
    @world.geography.records["territory_type"] = { "shrine" => { "name" => "Shrine", "level" => 1, "claimable" => false } }
    @world.geography.records["territory"] = { "riverside" => { "type" => "shrine", "rooms" => ["wilds:riverbank"], "protected" => true } }
    @engine.world_definitions_changed
    advance(3700)
    assert_equal "unclaimed", t("wild_estate").state
    assert_match(/Riverside is protected/i, failure_why(t("wild_estate")))
  end

  def test_a_zone_territory_rechecks_the_rooms_of_its_zone
    wboot
    @world.geography.create("frontier", level: "region", name: "The Frontier")
    @world.areas["wilds"].parent = "frontier"
    @world.geo_changed!
    @world.geography.records["territory"] = { "wild_estate" => { "enabled" => false },
                                              "frontier_claim" => { "type" => "estate", "name" => "The Frontier Claim", "zones" => ["frontier"] } }
    @engine.world_definitions_changed
    h = t("frontier_claim")
    assert_includes @ts.room_ids(h), "wilds:forest"
    a = player("Alice", "wilds:forest")
    give_money(a, 100)
    act(a, "territory claim frontier claim")
    assert_equal "pending", h.state
    room("wilds:scrapyard").set_flag("no_claim")
    advance(3700)
    assert_equal "unclaimed", h.state
    assert_match(/scrap/i, failure_why(h))
  end

  def test_the_land_unchanged_completes
    wboot
    claim
    advance(3700)
    assert_equal "c:c-alice", @h.controller
  end

  # -- claims saved before claimant names were kept ----------------------------------------------

  def legacy!(h = @h)
    h.st["pending"].delete("bn")
    @ts.dirty!(h)
  end

  def test_a_legacy_claim_completes_for_an_online_claimant
    wboot
    claim
    legacy!
    advance(3700)
    assert_equal "c:c-alice", @h.controller
  end

  def test_a_legacy_claim_finds_its_offline_claimant_after_a_restart
    wboot
    a = claim
    legacy!
    @engine.save_all!
    @world.extract_character(a)
    trestart(PACKS + %w[twild])
    @h = t("wild_estate")
    refute @h.st["pending"].key?("bn"), "saved as it was"
    advance(3700)
    assert_equal "c:c-alice", @h.controller, "the claimant's name found from their saved character"
  end

  def test_a_legacy_claim_whose_claimant_is_gone_fails_safely
    wboot
    a = claim
    legacy!
    @engine.save_all!
    @world.extract_character(a)
    File.delete(File.join(@root, "data", @engine.players.path("alice")))
    trestart(PACKS + %w[twild])
    @h = t("wild_estate")
    advance(3700)
    assert_equal "unclaimed", @h.state
    assert_match(/claimant is gone/, failure_why)
  end
end
