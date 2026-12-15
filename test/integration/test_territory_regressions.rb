# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../territory_support"

# Territory hardening, second pass (docs/TERRITORY.md#security):
#   1. claim methods: prices can't be bypassed by naming another method;
#      quests, contracts, grants, transfers and staff assignment only
#      through their own paths;
#   2. pending claims checked again when they complete (authority,
#      controller kind, limits, protection, the land's claims policy),
#      counted toward limits, safe with offline claimants and restarts;
#   3. grants bound by controller kinds, limits, protection and
#      restriction, and by sovereignty (officers need it explicitly);
#   4. combat, PvP, hunting and abilities checked at both ends of an
#      attack: across borders, at range, by vehicles and their targets;
#   5. nested trade taxes each reaching their own treasury, the same tax
#      to the same treasury collected once.
class TestTerritoryRegressions < Minitest::Test
  include TerritorySupport

  # -- 1. claim methods ------------------------------------------------------------------------

  def test_naming_another_method_doesnt_skip_the_price
    tboot
    a = player("Alice", "marches:wildwood")
    give_money(a, 100)
    assert_match(/held by Alice/, act(a, "territory claim by unoccupied"))
    assert_equal 60, crowns(a), "land for sale is bought, whatever method is named"
    assert_equal "purchase", t("wildwood").st["history"].last["method"]
    @ts.assign!(nil, t("wildwood"), nil)
    b = player("Bob", "marches:wildwood")
    give_money(b, 100)
    assert_match(/held by Bob/, act(b, "territory claim by marker"))
    assert_equal 60, crowns(b)
  end

  def test_players_cant_claim_by_award_grant_transfer_or_staff_methods
    tboot
    a = player("Alice", "marches:wildwood")
    give_money(a, 100)
    %w[quest contract grant transfer admin conquest].each do |m|
      assert_match(/Claim by unoccupied, purchase, marker/, act(a, "territory claim by #{m}"), m)
    end
    assert_equal "unclaimed", t("wildwood").state
    assert_equal 100, crowns(a)
    h = t("wildwood")
    { "quest" => /the game's to award/, "contract" => /the game's to award/, "grant" => /granted by the holder/,
      "transfer" => /offer its holder makes/, "admin" => /Only staff/, "conquest" => /warfare/ }.each do |m, why|
      e = assert_raises(YamiMUD::ValidationError) { @ts.claim!(a, h, method: m) }
      assert_match(why, e.message, m)
    end
    e = assert_raises(YamiMUD::ValidationError) { @ts.claim!(a, t("the_marches"), method: "purchase", requirements: true) }
    assert_match(/isn't for sale|can't be claimed|held by/, e.message)
    assert_equal 100, crowns(a)
    @ts.claim!(a, h, method: "quest", requirements: false)
    assert_equal "c:c-alice", h.controller, "the game awards it"
    assert_equal 100, crowns(a), "a reward costs nothing"
  end

  # -- 2. pending claims ---------------------------------------------------------------------------

  SLOW = "configure_territory_type :estate, establish: 3600, limit: 1\n" \
         "territory :east_wood, type: :estate, parent: :the_marches, rooms: %w[marches:orchard], price: 10\n"

  def slow_boot
    pack("tslow", SLOW)
    tboot(PACKS + %w[tslow])
    wardens_faction!
  end

  def captain(name = "Wendy", room_id = "marches:wildwood")
    w = warden(name, room_id, rank: 300)
    give_money(w, 200)
    w
  end

  def test_a_faction_claim_fails_if_its_claimant_loses_their_rank
    slow_boot
    w = captain
    assert_match(/stake a claim/, act(w, "territory claim as faction:wardens"))
    seen = watch(:territory_claim_failed, :territory_claimed)
    w.adjust_reputation("wardens", -200) # (no longer a Captain)
    advance(3700)
    h = t("wildwood")
    assert_equal "unclaimed", h.state, "not completed for someone who can't speak for the faction"
    assert_nil h.controller
    assert_equal 1, seen[:territory_claim_failed].size
    assert_empty seen[:territory_claimed]
    assert_match(/no longer speaks for The Wardens/, seen[:territory_claim_failed].first[:why])
    assert_match(/Your claim on The Wildwood fails/, heard(w))
  end

  def test_an_offline_claimant_is_checked_as_saved_across_a_restart
    slow_boot
    w = captain
    act(w, "territory claim as faction:wardens")
    @engine.save_all!
    @world.extract_character(w)
    trestart(PACKS + %w[tslow])
    wardens_faction!
    advance(3700)
    assert_equal "faction:wardens", t("wildwood").controller, "the saved Captain still speaks for the Wardens"
  end

  def test_an_offline_claimant_demoted_before_the_restart_loses_the_claim
    slow_boot
    w = captain
    act(w, "territory claim as faction:wardens")
    w.adjust_reputation("wardens", -200)
    @engine.save_all!
    @world.extract_character(w)
    trestart(PACKS + %w[tslow])
    wardens_faction!
    advance(3700)
    assert_equal "unclaimed", t("wildwood").state
  end

  def test_pending_claims_count_toward_limits
    slow_boot
    a = player("Alice", "marches:wildwood")
    give_money(a, 200)
    act(a, "territory claim")
    assert_equal "pending", t("wildwood").state
    @world.move_actor(a, room("marches:orchard"))
    assert_match(/as many estate territories as it may \(1\)/, act(a, "territory claim"), "a pending claim counts")
    assert_equal "unclaimed", t("east_wood").state
  end

  def test_land_protected_or_closed_to_claims_meanwhile_isnt_completed
    slow_boot
    a = player("Alice", "marches:wildwood")
    give_money(a, 200)
    act(a, "territory claim")
    @world.geography.records["territory"] = { "wildwood" => { "protected" => true } }
    @engine.world_definitions_changed
    advance(3700)
    assert_equal "unclaimed", t("wildwood").state
    assert_match(/protected/, t("wildwood").st["history"].reverse.find { |e| e["event"] == "claim_failed" }["why"])
    @world.geography.records["territory"] = {}
    @engine.world_definitions_changed
    @world.move_actor(a, room("marches:orchard"))
    act(a, "territory claim")
    t("the_marches").st["policies"] = { "claims" => "members" }
    advance(3700)
    assert_equal "unclaimed", t("east_wood").state, "the land around it no longer allows claims"
  end

  def test_a_pack_can_still_refuse_when_a_claim_completes
    slow_boot
    a = player("Alice", "marches:wildwood")
    give_money(a, 200)
    act(a, "territory claim")
    @engine.events.subscribe(:before_territory_claim, owner: :test) { |e| e.cancel!("The Wardens object") if e[:completing] }
    advance(3700)
    assert_equal "unclaimed", t("wildwood").state
  end

  # -- 3. grants ------------------------------------------------------------------------------------

  GRANTS = "configure_territory_type :estate, controllers: %w[c org], limit: 1\n" \
           "territory :east_wood, type: :estate, parent: :the_marches, rooms: %w[marches:orchard]\n" \
           "territory :old_mill, type: :estate, parent: :the_marches, rooms: %w[marches:ford], state: :restricted\n"

  def grant_boot
    pack("tgrant", GRANTS)
    tboot(PACKS + %w[tgrant])
    wardens_faction!
    @w = captain("Wendy", "marches:crossroads")
  end

  def test_grants_keep_to_controller_kinds_and_limits
    grant_boot
    e = assert_raises(YamiMUD::ValidationError) { @ts.grant!(@w, t("wildwood"), "faction:wardens") }
    assert_match(/held by c or org, not faction/, e.message)
    e = assert_raises(YamiMUD::ValidationError) { @ts.grant!(@w, t("wildwood"), "guild:smiths") }
    assert_match(/Nobody can hold land as guild/, e.message)
    @ts.grant!(@w, t("wildwood"), "c:c-alice")
    e = assert_raises(YamiMUD::ValidationError) { @ts.grant!(@w, t("east_wood"), "c:c-alice") }
    assert_match(/as many estate territories as it may/, e.message)
    assert_equal "unclaimed", t("east_wood").state
  end

  def test_protected_and_restricted_land_isnt_granted
    grant_boot
    e = assert_raises(YamiMUD::ValidationError) { @ts.grant!(@w, t("quiet_shrine"), "c:c-alice") }
    assert_match(/protected/, e.message)
    e = assert_raises(YamiMUD::ValidationError) { @ts.grant!(@w, t("old_mill"), "c:c-alice") }
    assert_match(/restricted/, e.message)
    admin = player("Ada", "marches:crossroads", role: "admin")
    assert_raises(YamiMUD::ValidationError) { @ts.grant!(admin, t("quiet_shrine"), "c:c-alice") }
    assert_nil t("quiet_shrine").controller
  end

  def test_officers_need_sovereignty_to_grant_or_give_land_away
    grant_boot
    b = player("Bob", "marches:crossroads")
    act(@w, "territory delegate bob in the marches")
    assert_match(/entry: members/, act(b, "territory policy the marches entry members"), "an officer governs")
    assert_match(/can't grant land within The Marches/, act(b, "territory grant wildwood to bob"))
    assert_match(/don't speak for/, act(b, "territory transfer the marches to bob"))
    assert_match(/don't govern/, act(b, "territory relinquish the marches"))
    assert_equal "unclaimed", t("wildwood").state
    assert_match(/may give it away/, act(@w, "territory delegate bob in the marches with sovereignty"))
    assert_match(/granted to Bob/, act(b, "territory grant wildwood to bob"))
    act(@w, "territory dismiss bob in the marches")
    refute @ts.sovereign?(b, t("the_marches"))
    c = player("Cid", "marches:crossroads")
    assert_match(/don't speak for/, act(b, "territory delegate cid in the marches"), "officers do not appoint officers")
    assert c
  end

  # -- 4. combat at both ends ----------------------------------------------------------------------

  Thing = Struct.new(:room)

  def link = @ts.instance_variable_get(:@combat_link)

  def test_attacks_across_a_border_obey_both_rooms
    tboot
    a = player("Alice", "marches:crossroads")
    b = player("Bob", "marches:market")
    assert_match(/fighting other players/, link.attack_restriction(a, b, a, b), "PvP into a town that forbids it")
    move(a, "marches:market")
    move(b, "marches:crossroads")
    assert_match(/fighting other players/, link.attack_restriction(a, b, a, b), "and out of it")
    move(b, "marches:shrine")
    move(a, "marches:crossroads")
    assert_match(/Quiet Shrine does not allow fighting/, link.attack_restriction(a, b, a, b), "a ranged shot into a sanctuary")
    t("highwater").st["policies"] = { "hunting" => "none" }
    wolf = Thing.new(room("marches:gate"))
    assert_match(/does not allow hunting/, link.attack_restriction(a, wolf, a, wolf), "hunting across the town's wall")
    wolf.room = room("marches:fields")
    assert_nil link.attack_restriction(a, wolf, a, wolf)
  end

  def test_vehicles_and_their_targets_are_checked_where_they_are
    tboot
    pilot = player("Alice", "sanctum:hall") # (at the controls, inside)
    tank = Thing.new(room("marches:shrine"))
    wolf = Thing.new(room("marches:fields"))
    assert_match(/Quiet Shrine/, link.attack_restriction(pilot, wolf, tank, wolf), "a vehicle firing from a sanctuary")
    tank.room = room("marches:fields")
    assert_nil link.attack_restriction(pilot, wolf, tank, wolf)
    # (real vehicles, interiors and those aboard them: test_territory_vehicles.rb)
  end

  def test_abilities_are_checked_at_the_targets_too
    tboot
    a = player("Alice", "marches:fields")
    ability = { "kind" => "utility", "category" => "spell" }
    target = Thing.new(room("marches:shrine"))
    act_ = Struct.new(:targets, :controller).new([target], a)
    assert_match(/Quiet Shrine does not allow that/, link.action_restriction(a, ability, act_))
    vehicle = Thing.new(room("marches:fields"))
    assert_match(/Quiet Shrine/, link.action_restriction(vehicle, ability, act_), "fired by a vehicle its pilot controls")
    act_.targets = [Thing.new(room("marches:fields"))]
    assert_nil link.action_restriction(a, ability, act_)
  end

  def test_the_combat_system_refuses_at_impact_across_the_border
    tboot(PACKS + %w[combat])
    skip "combat isn't enabled" unless @engine.combat.enabled?
    a = player("Alice", "marches:crossroads")
    wolf = @world.spawn("arena:wolf", into: room("marches:shrine"))
    why = @engine.combat.restriction(a, wolf, impact: true)
    assert_match(/Quiet Shrine does not allow fighting/, why.to_s)
    @world.move_actor(wolf, room("marches:fields"))
    assert_nil @engine.combat.restriction(a, wolf, impact: true)
  end

  # -- 5. nested taxes ---------------------------------------------------------------------------------

  TAXES = "tax_policy :levy, name: \"Levy\", kind: :sales, rate: \"10\", treasury: \"crown\"\n"

  def tax_boot
    pack("ttax", TAXES)
    tboot(PACKS + %w[ttax])
    @a = player("Alice", "marches:wildwood")
    @ts.assign!(nil, t("wildwood"), "c:c-alice")
    @buyer = player("Bob", "marches:wildwood")
  end

  def taxes(who = @buyer, room_id = "marches:wildwood")
    @engine.economy.taxes_for("buy", cur: "crowns", amount: 100, room: room(room_id), actor: who)
  end

  def trade(id, rule) = t(id).st["policies"] = { "trade" => rule }

  def test_each_jurisdiction_taxes_into_its_own_treasury
    tax_boot
    trade("the_marches", { "tax" => "levy" })
    trade("wildwood", { "tax" => "levy" })
    list = taxes
    assert_equal %w[t:territory_wildwood t:wardens], list.map(&:to).sort, "the estate's levy isn't sent to the region's treasury"
    assert_equal [10, 10], list.map(&:amount)
    assert_equal %w[the_marches wildwood], list.map(&:region).sort, "each says whose it is"
  end

  def test_the_same_tax_to_the_same_treasury_is_collected_once
    tax_boot
    trade("the_marches", { "tax" => "levy" })
    trade("highwater", { "tax" => "levy" }) # (the town keeps the Wardens' treasury too)
    assert_equal ["t:wardens"], taxes(@buyer, "marches:market").map(&:to), "one levy, not two"
    trade("wildwood", { "tax" => "levy", "treasury" => "wardens" })
    assert_equal ["t:wardens"], taxes.map(&:to), "two rules naming one treasury: once"
  end

  def test_a_rules_treasury_comes_first_then_the_territorys_own
    tax_boot
    trade("wildwood", { "tax" => "levy", "treasury" => "estate_box" })
    assert_equal ["t:estate_box"], taxes.map(&:to)
    trade("wildwood", { "tax" => "levy" })
    assert_equal ["t:territory_wildwood"], taxes.map(&:to), "the territory's, not the tax policy's crown"
    region = @engine.economy.taxes_for("buy", cur: "crowns", amount: 100, room: room("market:square"), actor: @buyer)
    assert_equal ["t:crown"], region.map(&:to), "regions' taxes are as they were (the kingdom's market tax)"
  end

  def test_exemptions_are_per_jurisdiction
    tax_boot
    trade("the_marches", { "tax" => "levy" })
    trade("wildwood", { "tax" => "levy" })
    w = warden("Wendy", "marches:wildwood")
    assert_equal ["t:territory_wildwood"], taxes(w).map(&:to), "a Warden is spared the region's levy, not the estate's"
    assert_equal ["t:wardens"], taxes(@a).map(&:to), "the estate's holder is spared its own"
  end

  def test_taxes_are_collected_into_each_treasury
    tax_boot
    trade("the_marches", { "tax" => "levy" })
    trade("wildwood", { "tax" => "levy" })
    eco = @engine.economy
    give_money(@buyer, 100)
    eco.atomic { eco.collect_taxes(taxes, from: @buyer, cur: "crowns", by: @buyer) }
    assert_equal 10, eco.ledger.balance("t:wardens", "crowns")
    assert_equal 10, eco.ledger.balance("t:territory_wildwood", "crowns")
    assert_equal 0, eco.ledger.balance("t:crown", "crowns")
    assert_equal 80, crowns(@buyer)
  end

  private

  def move(c, room_id) = @world.move_actor(c, room(room_id))
end
