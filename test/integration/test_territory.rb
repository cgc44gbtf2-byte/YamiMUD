# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../territory_support"

# Territorial claims and sovereignty (docs/TERRITORY.md): territories,
# where they are, claiming, founding, boundaries, transfers, states,
# policies and their precedence, permits, diplomacy, the treasury, events,
# the scripting API and the commands, with the territory pack's Marches.
class TestTerritory < Minitest::Test
  include TerritorySupport

  # -- dormancy and definitions ---------------------------------------------------------------------

  def test_dormant_without_definitions
    tboot(%w[example worldkit rpg resources equipment economy])
    refute @ts.active?
    a = player("Alice")
    assert_match(/no territories/, act(a, "territory"))
    refute_match(/held by|unclaimed/, act(a, "look"), "rooms look as they did")
    assert_empty @ts.at(room)
    @engine.save_all!
    refute Dir.exist?(File.join(@root, "data", "territory")), "nothing is saved"
  end

  def test_the_pack_loads_without_problems_and_nests
    tboot
    assert @ts.active?
    assert_empty @ts.defs.problems
    list = @ts.at(room("marches:keep")).map(&:id)
    assert_equal %w[the_marches highwater wardens_keep], list, "outermost first"
    assert_equal %w[the_marches], @ts.at(room("marches:fields")).map(&:id)
    assert_empty @ts.at(room("sanctum:hall"))
    assert_equal "highwater", @ts.parent(t("wardens_keep")).id
    assert_equal %w[highwater the_marches], @ts.ancestors(t("wardens_keep")).map(&:id)
  end

  def test_rooms_show_their_territory_and_the_prompt_has_a_token
    tboot
    a = player("Alice", "marches:fields")
    assert_match(/The Marches · held by wardens/, act(a, "look"))
    assert_equal "The Marches", @ts.prompt_label(a)
    assert_includes YamiMUD::Presentation::Prompt::TOKENS, "territory"
    out = YamiMUD::Presentation::Prompt.new(@engine.presentation).preview(a.session, "%{territory}> ")
    assert_match(/The Marches>/, out)
  end

  def test_invalid_definitions_are_reported_and_left_out
    tboot
    records = {
      "territory_type" => { "ring" => { "name" => "Ring", "level" => 2 }, "inner" => { "name" => "Inner", "level" => 3 } },
      "territory" => {
        "loop_a" => { "type" => "inner", "parent" => "loop_b", "rooms" => ["marches:ford"] },
        "loop_b" => { "type" => "inner", "parent" => "loop_a", "rooms" => ["marches:meadow"] },
        "lower" => { "type" => "ring", "parent" => "highwater", "rooms" => ["marches:market"] },
        "twin" => { "type" => "settlement", "rooms" => ["marches:gate"] },
        "nowhere" => { "type" => "ring" },
        "ghost" => { "type" => "no_such", "rooms" => ["marches:ford"] },
        "badctl" => { "type" => "ring", "rooms" => ["marches:orchard"], "controller" => "guild:x" }
      }
    }
    probs = @ts.check_records(records).join("\n")
    assert_match(/territory loop_a: .*(circle|can't be inside)/, probs)
    assert_match(/territory loop_b: .*(circle|can't be inside)/, probs)
    assert_match(/lower: a Ring \(level 2\) can't be inside a Settlement/, probs)
    assert_match(/twin: overlaps highwater at level 3/, probs)
    assert_match(/nowhere: a territory needs rooms, areas or zones/, probs)
    assert_match(/ghost: type: no territory_type no_such/, probs)
    assert_match(/badctl: controller: no membership for guild/, probs)
    @world.geography.records.merge!(records)
    @engine.world_definitions_changed
    %w[loop_a loop_b lower twin nowhere ghost badctl].each { |id| assert_nil t(id), id }
    assert t("highwater"), "the valid ones stay"
  end

  # -- claiming ----------------------------------------------------------------------------------------

  def test_buying_land_for_sale
    tboot
    a = player("Alice", "marches:wildwood")
    give_money(a, 100)
    seen = watch(:before_territory_claim, :territory_claimed, :territory_state_changed)
    assert_match(/held by Alice/, act(a, "territory claim"))
    h = t("wildwood")
    assert_equal "c:c-alice", h.controller
    assert_equal "claimed", h.state
    assert_equal 60, crowns(a), "the price, once"
    assert_equal 40, treasury(t("the_marches"), "crowns"), "paid to the region it is in"
    assert_equal 1, seen[:territory_claimed].size
    assert_equal %w[unclaimed claimed], [seen[:territory_state_changed].last[:from], seen[:territory_state_changed].last[:to]]
    assert_equal "claimed", h.st["history"].last["event"]
    assert(@ts.audit_log(5).any? { |e| e["territory"] == "wildwood" && e["event"] == "claimed" })
    b = player("Bob", "marches:wildwood")
    give_money(b, 100)
    assert_match(/held by Alice/, act(b, "territory claim"), "no second claim")
    assert_equal 100, crowns(b)
  end

  def test_a_cancelled_claim_costs_nothing
    tboot
    @engine.events.subscribe(:before_territory_claim, owner: :test) { |e| e.cancel!("The Wardens object.") }
    a = player("Alice", "marches:wildwood")
    give_money(a, 100)
    assert_match(/The Wardens object/, act(a, "territory claim"))
    assert_equal 100, crowns(a)
    assert_equal "unclaimed", t("wildwood").state
  end

  def test_claims_need_their_requirements_and_the_place
    tboot
    a = player("Alice", "marches:crossroads")
    give_money(a, 10)
    assert_match(/must be in The Wildwood/, act(a, "territory claim wildwood"))
    a2 = player("Ann", "marches:wildwood")
    give_money(a2, 10)
    assert_match(/To claim The Wildwood you need: .*you have/, act(a2, "territory claim"))
    assert_equal "unclaimed", t("wildwood").state
  end

  def test_protected_and_restricted_land_cant_be_claimed
    tboot
    a = player("Alice", "marches:shrine")
    give_money(a, 1000)
    assert_match(/protected/, act(a, "territory claim"))
    @ts.change_state!(t("wildwood"), "restricted", by: nil, why: "test")
    b = player("Bob", "marches:wildwood")
    give_money(b, 100)
    assert_match(/restricted/, act(b, "territory claim"))
    assert_equal 100, crowns(b)
    give(a, "marches:survey_stake")
    assert_match(/protected/, act(a, "territory found settlement Stonering"))
  end

  def test_a_claim_for_a_faction_needs_someone_who_speaks_for_it
    tboot
    a = player("Alice", "marches:wildwood")
    give_money(a, 100)
    assert_match(/don't speak for faction:wardens/, act(a, "territory claim as faction:wardens"))
    w = warden("Wendy", "marches:wildwood", rank: 300)
    give_money(w, 100)
    assert_match(/don't speak for/, act(w, "territory claim as faction:wardens"), "a member without an officer's rank")
    wardens_faction!
    assert_match(/held by The Wardens/, act(w, "territory claim as faction:wardens"))
    assert_equal "faction:wardens", t("wildwood").controller
  end

  def test_establishing_a_claim_takes_time_and_survives_a_restart
    pack("tslow", "configure_territory_type :estate, establish: 3600\n")
    tboot(PACKS + %w[tslow])
    a = player("Alice", "marches:wildwood")
    give_money(a, 100)
    assert_match(/stake a claim/, act(a, "territory claim"))
    assert_equal "pending", t("wildwood").state
    b = player("Bob", "marches:wildwood")
    give_money(b, 100)
    assert_match(/being claimed/, act(b, "territory claim"))
    advance(1800)
    trestart(PACKS + %w[tslow])
    assert_equal "pending", t("wildwood").state, "still pending after the restart"
    advance(1900)
    assert_equal "claimed", t("wildwood").state
    assert_equal "c:c-alice", t("wildwood").controller
  end

  def test_downtime_doesnt_count_toward_pending_claims_or_upkeep
    pack("tslow", "configure_territory_type :estate, establish: 3600\n")
    tboot(PACKS + %w[tslow])
    a = player("Alice", "marches:wildwood")
    give_money(a, 100)
    act(a, "territory claim")
    @engine.save_all!
    @engine.shutdown!
    @t += 5 * 86_400 # (the game is down five days)
    tboot(PACKS + %w[tslow])
    assert_equal "pending", t("wildwood").state, "the downtime didn't establish it"
    advance(3700)
    assert_equal "claimed", t("wildwood").state
  end

  # -- founding and boundaries ---------------------------------------------------------------------------

  def found(name = "Brookend", where = "marches:fields", who: "Alice")
    a = player(who, where)
    give_money(a, 500)
    give(a, "marches:survey_stake", 2)
    assert_match(/You found #{name}/, act(a, "territory found settlement #{name}"))
    [a, @ts.find_holding(name)]
  end

  def test_founding_a_settlement_uses_its_cost_and_materials
    tboot
    a, h = found
    assert h.founded?
    assert_equal "the_marches", h.parent_id
    assert_equal "c:c-alice", h.controller
    assert_equal 475, crowns(a)
    assert_equal 1, count_of(a, "marches:survey_stake"), "one stake used"
    assert_equal %w[the_marches] + [h.id], @ts.at(room("marches:fields")).map(&:id)
    assert_match(/Brookend · held by Alice/, act(a, "look"))
    assert_match(/already a territory called Brookend/, act(a, "territory found settlement Brookend"))
    b = player("Bob", "marches:fields")
    give_money(b, 100)
    give(b, "marches:survey_stake")
    assert_match(/already holds this place/, act(b, "territory found settlement Rival"), "no overlap at one level")
  end

  def test_founding_inside_land_whose_policy_forbids_it
    tboot
    a = player("Alice", "marches:market")
    give_money(a, 100)
    give(a, "marches:survey_stake", 3)
    assert_match(/already holds this place/, act(a, "territory found settlement Stall"), "Highwater is a settlement already")
    t("the_marches").st["policies"] = { "claims" => "members" }
    move(a, "marches:fields")
    assert_match(/The Marches does not allow you to claim land within it/, act(a, "territory found settlement Brookend"))
    w = warden("Wendy", "marches:fields")
    give_money(w, 100)
    give(w, "marches:survey_stake")
    assert_match(/You found Brookend/, act(w, "territory found settlement Brookend"), "its own people may")
    t("the_marches").st["policies"] = {}
    room("marches:ford").set_flag("no_claim")
    move(a, "marches:ford")
    assert_match(/can't be claimed/, act(a, "territory found settlement Fordside"))
    assert_equal 100, crowns(a), "nothing paid for refused claims"
    assert_equal 3, count_of(a, "marches:survey_stake")
  end

  def test_expanding_and_contracting_keep_the_rules_of_boundaries
    tboot
    a, h = found
    move(a, "marches:meadow")
    assert_match(/now part of Brookend/, act(a, "territory expand"))
    assert_equal 465, crowns(a), "expansion has its cost"
    move(a, "marches:shrine")
    assert_match(/protected|doesn't border/, act(a, "territory expand brookend"))
    move(a, "marches:gate")
    assert_match(/doesn't border|already holds|outside/, act(a, "territory expand brookend"))
    move(a, "marches:ford")
    act(a, "territory expand brookend")
    assert_equal 3, @ts.room_ids(h).size
    move(a, "marches:meadow")
    assert_match(/split Brookend in two/, act(a, "territory contract brookend"), "the meadow joins the fields to the ford")
    move(a, "marches:ford")
    assert_match(/gives up The Ford/, act(a, "territory contract brookend"))
    assert_equal %w[marches:fields marches:meadow], @ts.room_ids(h).sort
    assert_equal %w[the_marches], @ts.at(room("marches:ford")).map(&:id), "the index follows"
    b = player("Bob", "marches:orchard")
    assert_match(/don't govern/, act(b, "territory expand brookend"))
  end

  # 1.0.7: protection keeps others out, not the holder: a protected
  # territory with a holder still grows (and an unheld one still doesn't).
  def test_a_protected_territory_still_grows_for_its_holder
    tboot
    a, h = found
    @ts.change_state!(h, "protected", by: "test", why: "test", force: true)
    move(a, "marches:meadow")
    assert_match(/now part of Brookend/, act(a, "territory expand"))
    assert_equal "protected", h.state
    b = player("Bob", "marches:orchard")
    assert_match(/don't govern/, act(b, "territory expand brookend"))
  end

  def test_a_settlement_has_a_size_limit
    pack("tsmall", "configure_territory_type :settlement, max_rooms: 2\n")
    tboot(PACKS + %w[tsmall])
    a, = found
    move(a, "marches:meadow")
    act(a, "territory expand brookend")
    move(a, "marches:orchard")
    assert_match(/as large as a settlement may be/, act(a, "territory expand brookend"))
  end

  def test_relinquishing_a_founded_settlement_removes_it
    tboot
    a, h = found
    @engine.save_all!
    assert @engine.store.read_json(@ts.state_path(h.id))
    seen = watch(:territory_relinquished)
    assert_match(/give up Brookend/, act(a, "territory relinquish brookend"))
    assert_nil @ts.find_holding("Brookend")
    assert_equal %w[the_marches], @ts.at(room("marches:fields")).map(&:id)
    assert_equal true, seen[:territory_relinquished].first[:removed]
    @engine.save_all!
    assert_nil @engine.store.read_json(@ts.state_path(h.id)), "its file is gone"
  end

  def test_borders_and_neighbours
    tboot
    _a, h = found
    b = @ts.borders(h)
    assert_equal ["marches:fields"], b.keys
    assert_equal %w[east north west], b["marches:fields"].map(&:first).sort
    assert(b["marches:fields"].all? { |_, _, other| other.nil? }, "no other settlement around it")
    assert @ts.borders?(t("highwater"), t("quiet_shrine")) == false
    assert @ts.borders?(t("highwater"), t("the_marches"))
    hb = @ts.borders(t("highwater"))
    assert_equal ["marches:gate"], hb.keys, "only the gate leads out of the town"
    assert_match(/Neighbours|border place/, @ts.borders_text(t("highwater")))
  end

  # -- founded territories persist ------------------------------------------------------------------------

  def test_founded_territories_and_their_state_survive_restarts_and_hot_reboots
    tboot
    a, h = found
    move(a, "marches:meadow")
    act(a, "territory expand brookend")
    act(a, "territory policy brookend entry members")
    act(a, "territory treasury brookend deposit 30")
    id = h.id
    trestart
    h = t(id)
    assert h
    assert_equal "c:c-alice", h.controller
    assert_equal %w[marches:fields marches:meadow], @ts.room_ids(h).sort
    assert_equal "members", h.st["policies"]["entry"]
    assert_equal 30, treasury(h)
    trestart(PACKS, {}, hot: true)
    assert_equal %w[marches:fields marches:meadow], @ts.room_ids(t(id)).sort
  end

  # -- transfers --------------------------------------------------------------------------------------------

  def test_a_transfer_for_a_price_is_paid_once_to_the_holder
    tboot
    a, h = found("Brookend", "marches:orchard")
    b = player("Bob", "marches:orchard")
    give_money(b, 100)
    assert_match(/don't speak for/, act(b, "territory transfer brookend to me"), "no unauthorized transfers")
    assert_match(/offer Brookend to Bob/, act(a, "territory transfer brookend to bob for 30"))
    c = player("Cid", "marches:orchard")
    give_money(c, 100)
    assert_match(/isn't to you/, act(c, "territory accept brookend"))
    before = crowns(a)
    seen = watch(:territory_transferred)
    assert_match(/now held by Bob/, act(b, "territory accept brookend"))
    assert_equal "c:c-bob", h.controller
    assert_equal 70, crowns(b)
    assert_equal before + 30, crowns(a)
    assert_equal 1, seen[:territory_transferred].size
    assert_match(/Nobody has offered/, act(b, "territory accept brookend"), "accepted once")
    assert_equal 70, crowns(b)
  end

  def test_an_offer_runs_out
    tboot
    a, = found("Brookend", "marches:orchard")
    b = player("Bob", "marches:orchard")
    act(a, "territory transfer brookend to bob")
    hours(25)
    assert_match(/Nobody has offered|run out/, act(b, "territory accept brookend"))
    assert_equal "c:c-alice", @ts.find_holding("Brookend").controller
  end

  def test_a_holder_who_cant_pay_keeps_nothing_half_done
    tboot
    a, h = found("Brookend", "marches:orchard")
    b = player("Bob", "marches:orchard")
    give_money(b, 10)
    act(a, "territory transfer brookend to bob for 30")
    assert_match(/You need/, act(b, "territory accept brookend"))
    assert_equal "c:c-alice", h.controller
    assert_equal 10, crowns(b)
  end

  # -- states ------------------------------------------------------------------------------------------------

  def test_state_transitions_are_validated
    tboot
    h = t("wildwood")
    assert_equal %w[pending claimed protected restricted], @ts.transitions("unclaimed")
    e = assert_raises(YamiMUD::ValidationError) { @ts.change_state!(h, "occupied") }
    assert_match(/can't go from unclaimed to occupied/, e.message)
    e = assert_raises(YamiMUD::ValidationError) { @ts.change_state!(h, "claimed") }
    assert_match(/assign a holder/, e.message)
    hw = t("highwater")
    seen = watch(:territory_state_changed)
    @ts.change_state!(hw, "contested", why: "a rival claim")
    assert_equal "contested", hw.state
    assert hw.held?, "a contested territory is still held"
    @ts.change_state!(hw, "occupied")
    @ts.change_state!(hw, "claimed")
    assert_equal %w[contested occupied claimed], seen[:territory_state_changed].map { |x| x[:to] }
    @ts.change_state!(hw, "unclaimed", force: true)
    assert_nil hw.controller, "unclaimed: nobody holds it"
  end

  def test_conquest_is_left_to_warfare
    tboot
    a = player("Alice", "marches:wildwood")
    assert_raises(YamiMUD::ValidationError) { @ts.claim!(a, t("wildwood"), method: "conquest") }
  end

  # -- policies ------------------------------------------------------------------------------------------------

  def test_entry_policies_permits_and_messages
    tboot
    a = player("Alice", "marches:market")
    give_money(a, 10)
    assert_match(/Wardens bar the door/, act(a, "east"))
    assert_equal "marches:market", a.room.id
    w = warden("Wendy", "marches:market")
    assert_match(/Keep/, act(w, "east"), "its own people go in")
    wardens_faction!
    move(w, "marches:market")
    assert_match(/has a permit \(entry\)/, act(w, "territory invite alice entry for 2 to keep"))
    assert_match(/Keep/, act(a, "east"), "with a permit")
    move(a, "marches:market")
    hours(3)
    assert_match(/Wardens bar the door/, act(a, "east"), "the permit ran out")
    act(w, "territory invite alice to keep")
    act(w, "territory revoke alice from keep")
    assert_match(/Wardens bar the door/, act(a, "east"), "revoked")
  end

  def test_an_entry_fee_goes_to_the_treasury_and_spares_members
    tboot
    a = player("Alice", "marches:crossroads")
    give_money(a, 10)
    act(a, "north")
    assert_equal "marches:gate", a.room.id
    assert_equal 9, crowns(a)
    assert_equal 1, treasury(t("highwater"))
    act(a, "south")
    act(a, "north")
    assert_equal 8, crowns(a), "each time in from outside"
    move(a, "marches:gate")
    act(a, "north")
    assert_equal 8, crowns(a), "nothing within it"
    w = warden("Wendy", "marches:crossroads")
    give_money(w, 10)
    act(w, "north")
    assert_equal 10, crowns(w), "members pass free"
    poor = player("Pip", "marches:crossroads")
    assert_match(/charges/, act(poor, "north"), "no money, no way in")
    assert_equal "marches:crossroads", poor.room.id
  end

  def test_outer_territories_take_precedence_and_inner_ones_only_restrict
    tboot
    hw = t("highwater")
    keep = t("wardens_keep")
    a = player("Alice", "marches:market")
    @ts.assign!(nil, keep, "c:c-alice")
    @ts.set_policy!(a, keep, "trade", "public")
    hw.st["policies"] = { "trade" => "none" }
    ok, why, h = @ts.permit(player("Bob", "marches:keep"), "trade", room("marches:keep"))
    refute ok, "the town forbids trade: the keep can't allow it"
    assert_equal "highwater", h.id
    assert_match(/Highwater/, why)
    hw.st["policies"] = {}
    ok, = @ts.permit(@world.character("bob"), "trade", room("marches:keep"))
    assert ok
  end

  def test_the_world_comes_first_and_staff_pass_territories
    tboot
    r = room("marches:market")
    a = player("Alice", "marches:market")
    ok, = @ts.permit(a, "extraction", r)
    refute ok, "Highwater keeps extraction for its people"
    admin = player("Ada", "marches:market", role: "admin")
    ok, = @ts.permit(admin, "extraction", r)
    assert ok, "staff pass a territory's policies"
    @world.areas["marches"].replace_rules({ "combat" => false })
    @world.geo_changed!
    ok, why, = @ts.permit(admin, "combat", r)
    refute ok, "the world's own rules bind staff too"
    assert_match(/isn't allowed here/, why)
  end

  def test_suspended_and_unheld_territories_apply_nothing
    tboot
    a = player("Alice", "marches:market")
    refute @ts.permit?(a, "extraction", room("marches:market"))
    t("highwater").st["upkeep"] = { "suspended" => true }
    assert @ts.permit?(a, "extraction", room("marches:market")), "suspended"
    t("highwater").st["upkeep"] = {}
    @ts.change_state!(t("highwater"), "unclaimed", force: true)
    assert @ts.permit?(a, "extraction", room("marches:market")), "unclaimed"
  end

  def test_policies_by_individual_rank_standing_licence_and_condition
    pack("tcond", <<~RUBY)
      territory_condition(:at_night) { |c, _t, _topic, _api| c["night"] == true }
    RUBY
    tboot(PACKS + %w[tcond])
    h = t("highwater")
    r = room("marches:market")
    a = player("Alice", "marches:market")
    {
      { "default" => "deny", "allow" => ["name:alice"] } => true,
      { "default" => "deny", "allow" => ["name:bob"] } => false,
      { "default" => "allow", "deny" => ["name:alice"] } => false,
      { "default" => "deny", "allow" => ["standing:guild:50"] } => false,
      { "default" => "deny", "allow" => ["flag:courier"] } => false,
      { "default" => "deny", "allow" => ["condition:at_night"] } => false,
      { "default" => "deny", "allow" => ["license:marches:boundary_stone"] } => false
    }.each do |rule, want|
      h.st["policies"] = { "hunting" => rule }
      assert_equal want, @ts.permit?(a, "hunting", r), rule.inspect
    end
    a.adjust_reputation("guild", 60)
    a["night"] = true
    give(a, "marches:boundary_stone")
    a.set_flag("courier") if a.respond_to?(:set_flag)
    { { "default" => "deny", "allow" => ["standing:guild:50"] } => true,
      { "default" => "deny", "allow" => ["condition:at_night"] } => true,
      { "default" => "deny", "allow" => ["license:marches:boundary_stone"] } => true }.each do |rule, want|
      h.st["policies"] = { "hunting" => rule }
      assert_equal want, @ts.permit?(a, "hunting", r), rule.inspect
    end
  end

  def test_policy_changes_need_authority_and_are_checked
    tboot
    a, h = found
    b = player("Bob", "marches:fields")
    assert_match(/don't govern/, act(b, "territory policy brookend entry none"), "no permission escalation")
    assert_match(/Rules:/, act(a, "territory policy brookend entry sometimes"))
    assert_match(/unknown topic|isn't a rule|subjects/, act(a, 'territory policy brookend entry {"default": "deny", "allow": "members"}'))
    seen = watch(:territory_policy_changed)
    assert_match(/entry: members/, act(a, "territory policy brookend entry members"))
    assert_equal 1, seen[:territory_policy_changed].size
    assert_match(/entry: public/, act(a, "territory policy brookend entry default"))
    act(a, "territory delegate bob in brookend")
    assert_match(/entry: allies/, act(b, "territory policy brookend entry allies"), "an officer governs")
    act(a, "territory dismiss bob in brookend")
    assert_match(/don't govern/, act(b, "territory policy brookend entry public"))
    assert_match(/don't speak for/, act(b, "territory delegate bob in brookend"))
    assert h
  end

  # -- diplomacy -------------------------------------------------------------------------------------------------

  def test_alliances_and_hostility
    tboot
    hw = t("highwater")
    keep = t("wardens_keep")
    f = player("Finn", "marches:market")
    f["org"] = "ferrymen"
    assert_equal "allied", @ts.standing_with(f, keep), "the River Pact"
    assert_match(/Keep/, act(f, "east"), "allies may enter the keep")
    _a, h = found("Brookend", "marches:orchard")
    alice = @world.character("alice")
    assert_equal "neutral", @ts.standing_with(alice, hw)
    w = warden("Wendy", "marches:market")
    wardens_faction!
    act(w, "territory relation highwater c:c-alice hostile")
    assert_equal "hostile", @ts.relation("faction:wardens", "c:c-alice"), "one side is enough for hostility"
    move(alice, "marches:crossroads")
    give_money(alice, 10)
    assert_match(/does not allow you in/, act(alice, "north"), "Highwater turns away its enemies")
    act(w, "territory relation highwater c:c-alice allied")
    assert_equal "neutral", @ts.relation("faction:wardens", "c:c-alice"), "an alliance needs both sides"
    act(alice, "territory relation brookend faction:wardens allied")
    assert_equal "allied", @ts.relation("faction:wardens", "c:c-alice")
    assert h
  end

  def test_agreements_open_topics_while_both_keep_them
    tboot
    _a, h = found("Brookend", "marches:orchard")
    alice = @world.character("alice")
    act(alice, "territory policy brookend extraction members")
    b = player("Bob", "marches:orchard")
    refute @ts.permit?(b, "extraction", room("marches:orchard"))
    h.st["policies"]["extraction"] = "allies"
    act(alice, "territory agree brookend c:c-bob resource_sharing 2")
    refute @ts.permit?(b, "extraction", room("marches:orchard")), "one side only"
    @ts.diplo("c:c-bob")["c:c-alice"] = { "agreements" => { "resource_sharing" => 0 } }
    assert @ts.permit?(b, "extraction", room("marches:orchard")), "both keep it"
    hours(3)
    refute @ts.permit?(b, "extraction", room("marches:orchard")), "Alice's side ran out"
  end

  # -- combat, trade and harvesting -------------------------------------------------------------------------------

  def test_combat_restrictions_reach_the_combat_system
    tboot
    link = @ts.instance_variable_get(:@combat_link)
    a = player("Alice", "marches:market")
    b = player("Bob", "marches:market")
    assert_match(/fighting other players/, link.attack_restriction(a, b, a, b))
    move(a, "marches:shrine")
    move(b, "marches:shrine")
    assert_match(/Quiet Shrine does not allow fighting/, link.attack_restriction(a, b, a, b))
    move(a, "marches:fields")
    assert_match(/Quiet Shrine/, link.attack_restriction(a, b, a, b), "the target's room counts too")
    move(b, "marches:fields")
    assert_nil link.attack_restriction(a, b, a, b)
    assert @engine.combat.extensions.include?(link)
  end

  def test_trade_taxes_become_economy_taxes_and_spare_members
    tboot
    hw = t("highwater")
    hw.st["policies"] = { "trade" => { "default" => "allow", "tax" => "harbor_duty", "treasury" => "wardens" } }
    a = player("Alice", "marches:market")
    eco = @engine.economy
    list = eco.taxes_for("sell", cur: "crowns", amount: 100, room: room("marches:market"), actor: a, origin: "kingdom")
    assert(list.any? { |x| x.id == "harbor_duty" }, "the territory's tax applies here")
    w = warden("Wendy", "marches:market")
    list = eco.taxes_for("sell", cur: "crowns", amount: 100, room: room("marches:market"), actor: w, origin: "kingdom")
    refute(list.any? { |x| x.id == "harbor_duty" }, "members are exempt")
    assert_empty eco.taxes_for("sell", cur: "crowns", amount: 100, room: room("marches:fields"), actor: a, origin: "kingdom")
                    .select { |x| x.id == "harbor_duty" }
  end

  def test_trade_and_harvest_vetoes
    tboot
    t("highwater").st["policies"] = { "trade" => "members", "harvesting" => "none" }
    a = player("Alice", "marches:market")
    ev = @engine.events.publish(:before_buy, actor: a, shop: {}, shop_id: "x")
    assert ev.cancelled?
    assert_match(/trade/, ev.cancel_reason)
    ev = @engine.events.publish(:before_harvest, actor: a, node: nil, amount: 1)
    assert ev.cancelled?
  end

  # -- the treasury and statistics ---------------------------------------------------------------------------------

  def test_the_treasury_takes_from_anyone_and_gives_to_its_governors
    tboot
    a, h = found
    b = player("Bob", "marches:fields")
    give_money(b, 50)
    assert_match(/into the treasury/, act(b, "territory treasury brookend deposit 20"))
    assert_equal 20, treasury(h)
    assert_match(/don't govern/, act(b, "territory treasury brookend withdraw 5"))
    before = crowns(a)
    act(a, "territory treasury brookend withdraw 5")
    assert_equal before + 5, crowns(a)
    assert_equal 15, treasury(h)
    assert_match(/treasury holds/, act(a, "territory treasury brookend withdraw 500"), "no money made from nothing")
    assert_equal 15, treasury(h)
  end

  def test_statistics_change_by_events_and_scripts_and_are_bounded
    tboot
    _a, h = found
    seen = watch(:territory_influence_changed)
    @ts.adjust_stat!(h, "influence", 500)
    assert_equal 100.0, h.stat("influence"), "bounded by stat_max"
    @ts.adjust_stat!(h, "influence", -30, reason: "test")
    assert_equal 70.0, h.stat("influence")
    assert_equal 2, seen[:territory_influence_changed].size
    @ts.adjust_stat!(h, "renown", 5)
    assert_equal 5.0, h.stat("renown"), "a game's own statistics"
    hours(49) # (no treasury: the first period fails once its grace is over)
    assert_equal 1, h.st.dig("upkeep", "arrears")
    assert_equal 45.0, h.stat("prosperity"), "the type's rule: an unpaid upkeep costs prosperity"
    assert_equal 60.0, h.stat("influence"), "and its failures cost influence"
  end

  # -- requirements of types -------------------------------------------------------------------------------

  def test_markers_members_adjacency_and_limits
    pack("treq", <<~RUBY)
      configure_territory_type :estate, markers: %w[marches:boundary_stone], adjacent: true, limit: 1, cost: { amount: 0 }
      territory :east_wood, type: :estate, parent: :the_marches, rooms: %w[marches:orchard]
      territory :far_wood, type: :estate, parent: :the_marches, rooms: %w[marches:ford]
      territory :mid_wood, type: :estate, parent: :the_marches, rooms: %w[marches:fields]
    RUBY
    tboot(PACKS + %w[treq])
    a = player("Alice", "marches:fields")
    give_money(a, 100)
    assert_match(/a marker here \(a boundary stone\)/, act(a, "territory claim"))
    @world.spawn("marches:boundary_stone", into: room("marches:fields"))
    assert_match(/held by Alice/, act(a, "territory claim"))
    @world.move_actor(a, room("marches:orchard"))
    @world.spawn("marches:boundary_stone", into: room("marches:orchard"))
    assert_match(/as many estate territories as it may \(1\)/, act(a, "territory claim"))
    @ts.relinquish!(a, t("mid_wood"))
    assert_equal "unclaimed", t("mid_wood").state
  end

  def test_adjacent_claims_must_border_land_already_held
    pack("tadj", <<~RUBY)
      configure_territory_type :estate, adjacent: true, cost: { amount: 0 }
      territory :mid_wood, type: :estate, parent: :the_marches, rooms: %w[marches:fields]
      territory :far_wood, type: :estate, parent: :the_marches, rooms: %w[marches:ford]
      territory :next_wood, type: :estate, parent: :the_marches, rooms: %w[marches:meadow]
    RUBY
    tboot(PACKS + %w[tadj])
    a = player("Alice", "marches:fields")
    act(a, "territory claim")
    @world.move_actor(a, room("marches:ford"))
    assert_match(/must border land c:c-alice already holds/, act(a, "territory claim"))
    @world.move_actor(a, room("marches:meadow"))
    assert_match(/held by Alice/, act(a, "territory claim"), "the meadow borders the fields")
  end

  def test_organisations_need_members_in_the_world
    pack("tmem", "configure_territory_type :estate, min_members: 2, cost: { amount: 0 }\n" \
                 "territory_policy officer_ranks: %w[Captain chief]\n")
    tboot(PACKS + %w[tmem])
    a = player("Alice", "marches:wildwood")
    a["org"] = "ferrymen"
    a["org_rank"] = "chief"
    give_money(a, 100)
    assert_match(/2 members of org:ferrymen in the world \(1 now\)/, act(a, "territory claim as org:ferrymen"))
    b = player("Bob", "marches:crossroads")
    b["org"] = "ferrymen"
    assert_match(/held by ferrymen/, act(a, "territory claim as org:ferrymen"))
  end

  # -- movement ---------------------------------------------------------------------------------------------

  def test_entering_and_leaving_are_events_and_reach_the_client
    tboot
    a = player("Alice", "marches:crossroads")
    give_money(a, 10)
    seen = watch(:territory_entered, :territory_exited)
    act(a, "north")
    assert_equal ["highwater"], seen[:territory_entered].map { |e| e[:territory] }
    pkg = a.session.gmcps.reverse.find { |p, _| p == "Territory.Here" }
    assert pkg, "Territory.Here"
    assert_equal %w[the_marches highwater], pkg[1]["territories"].map { |x| x["id"] }
    assert_match(/You enter Highwater, held by wardens/, heard(a))
    act(a, "south")
    assert_equal ["highwater"], seen[:territory_exited].map { |e| e[:territory] }
  end

  def test_mounts_vehicles_and_pets_have_their_own_topics
    tboot
    hw = t("highwater")
    hw.st["policies"] = { "mounts" => "none", "vehicles" => "members", "pets" => "none" }
    a = player("Alice", "marches:crossroads")
    gate = room("marches:gate")
    entering = [hw]
    assert_match(/does not allow mounts/, @ts.movement_refusal(a, gate, entering, [], "mounts"))
    assert_match(/does not allow your vehicle/, @ts.movement_refusal(a, gate, entering, [], "vehicles"))
    assert_match(/does not allow companions/, @ts.movement_refusal(a, gate, entering, [], "pets"))
    assert_nil @ts.movement_refusal(a, gate, entering, [])
    assert_nil @ts.movement_refusal(a, gate, [], [hw], "mounts"), "moving within: passage only"
  end

  # -- the scripting API -------------------------------------------------------------------------------------------

  def test_the_scripting_api
    tboot
    api = @engine.api
    assert_equal @ts, api.territories
    assert_equal %w[the_marches highwater], api.territories.territories_at("marches:market").map(&:id)
    assert_equal "faction:wardens", api.territories.controller_of("highwater")
    assert_equal "claimed", api.territories.state_of("highwater")
    a = player("Alice", "marches:wildwood")
    assert api.territories.permit?(a, "entry", room("marches:wildwood"))
    h = api.territories.claim!(a, t("wildwood"), method: "quest", requirements: false)
    assert_equal "c:c-alice", h.controller
    assert_equal "quest", h.st["history"].last["method"]
    assert_equal [h], api.territories.held_by("c:c-alice")
  end

  # -- commands ------------------------------------------------------------------------------------------------------

  def test_the_commands_show_what_there_is
    tboot
    a, = found
    assert_match(/Territories here.*The Marches.*Brookend/m, act(a, "territory"))
    assert_match(/Territories \(\d+\)/, act(a, "territory list"))
    assert_match(/Brookend/, act(a, "territory list mine"))
    assert_match(/Wildwood/, act(a, "territory list claimable"))
    out = act(a, "territory inspect brookend")
    assert_match(/a settlement \(level 3\)/, out)
    assert_match(/Upkeep:/, out)
    assert_match(/Policies:/, out)
    assert_match(/Brookend.*places/, act(a, "territory map"))
    assert_match(/Borders of Brookend/, act(a, "territory borders brookend"))
    assert_match(/founded/, act(a, "territory history brookend"))
    assert_match(/entry +yes/, act(a, "territory permissions"))
    assert_match(/Treasury of Brookend/, act(a, "territory treasury brookend"))
    assert_match(/every 24.0h/, act(a, "territory upkeep brookend"))
    assert_match(/neutral/, act(a, "territory relation brookend faction:wardens"))
    assert_match(/no territory called/, act(a, "territory inspect atlantis"))
  end

  def test_staff_commands
    tboot
    admin = player("Ada", "marches:wildwood", role: "admin")
    assert_match(/claimed, Ada/, act(admin, "territoryadmin assign wildwood me"))
    assert_match(/is now contested/, act(admin, "territoryadmin state wildwood contested"))
    assert_match(/influence 80/, act(admin, "territoryadmin stat wildwood influence 80"))
    assert_match(/sound|error|warning/, act(admin, "territoryadmin validate"))
    assert_match(/wildwood/, act(admin, "territoryadmin audit wildwood"))
    assert_match(/unclaimed/, act(admin, "territoryadmin assign wildwood none"))
    assert_match(/worked out/, act(admin, "territoryadmin sweep"))
  end

  private

  def move(c, room_id) = @world.move_actor(c, room(room_id))
end
