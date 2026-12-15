# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../warfare_support"

# Faction warfare (docs/WARFARE.md) with the warfare pack's Contested
# Front: organisations, permissions, diplomacy, declarations, capture,
# siege, contribution, supplies, NPC forces, rewards, protection,
# persistence, the territory and combat integration, GMCP and commands.
class TestWarfare < Minitest::Test
  include WarfareSupport

  # -- dormancy and definitions -----------------------------------------------------------------

  def test_dormant_without_definitions_and_switchable_off
    wboot(%w[example worldkit rpg resources equipment economy])
    refute @ws.active?
    a = player("Alice")
    assert_match(/no warfare/, act(a, "war"))
    assert_match(/no warfare/, act(a, "faction"))
    @engine.save_all!
    refute Dir.exist?(File.join(@root, "data", "warfare")), "nothing is saved"

    @engine.shutdown!
    wboot(WPACKS, { "warfare" => { "enabled" => false } })
    refute @ws.active?, "warfare.enabled false switches it off"
    assert @ts.active?, "the territory system runs on regardless"
    assert_equal "neutral", @ts.relation("faction:ashford", "faction:valecompact"), "without warfare, the territory system's own rules"
    a2 = player("Bea", "front:camp_north")
    assert_match(/no warfare/, act(a2, "war"))
  end

  def test_the_pack_loads_and_validates
    wboot
    assert @ws.active?
    assert_empty @ws.defs.problems
    assert_empty @ws.validate
    assert_equal %w[ashford valecompact], @ws.factions.map { |x| x["id"] }.sort
    assert_equal "controlled", @ws.objective_state("keep")["state"]
    assert_equal "valecompact", @ws.objective_state("keep")["owner"], "the territory's holder holds its objectives"
    assert_equal "rival", @ws.state_between("ashford", "valecompact")
    assert_equal "hostile", @ts.relation("faction:ashford", "faction:valecompact"), "the territory system sees warfare's diplomacy"
  end

  def test_invalid_records_are_reported_not_fatal
    wboot
    recs = { "war_objective" => { "bad" => { "name" => "Bad", "room" => "front:ford", "requires" => ["telepathy"] },
                                  "twin" => { "name" => "Twin", "room" => "front:ford" } },
             "war_rule" => { "broken" => { "rewards" => { "winners" => "nope" }, "schedule" => { "windows" => [{ "from" => "25:00", "to" => "1" }] } } },
             "war_relation" => { "warlike" => { "a" => "ashford", "b" => "valecompact", "state" => "at_war" } } }
    probs = @ws.check_records(recs)
    assert(probs.any? { |p| p.include?("telepathy") })
    assert(probs.any? { |p| p.include?("share room front:ford") })
    assert(probs.any? { |p| p.include?("schedule") })
    assert(probs.any? { |p| p.include?("declared, not set") })
  end

  # -- organisations ----------------------------------------------------------------------------

  def test_players_found_join_and_leave_factions_with_history
    wboot
    a = player("Alice", "front:camp_north")
    b = player("Bob", "front:camp_north")
    assert_match(/You found Iron Wolves/, act(a, "faction create Iron Wolves"))
    wolves = @ws.find_faction("iron wolves")
    assert_equal "player", wolves["origin"]
    assert_equal a.id, wolves["leader"]
    assert_equal "leader", wolves["members"][a.id]["rank"]
    assert_includes @ts.controllers_of(a), "faction:iron_wolves", "territory sees the membership"
    assert @ts.member?(a, "faction:iron_wolves")
    assert_match(/already a faction called/, act(b, "faction create iron wolves"))
    assert_match(/invite Bob/, act(a, "faction invite Bob"))
    assert_match(/You join Iron Wolves/, act(b, "faction accept iron wolves"))
    assert_equal 2, wolves["members"].size
    assert_match(/already belong/, act(b, "faction create Second Band"), "one faction per character (policy)")
    assert_match(/You leave/, act(b, "faction leave"))
    events = wolves["history"].map { |h| h["event"] }
    assert_includes events, "founded"
    assert_includes events, "invited"
    assert_includes events, "left"
  end

  def test_applications_requirements_and_open_factions
    wboot
    a = player("Alice", "front:camp_north")
    b = player("Bob", "front:camp_north")
    act(a, "faction create Iron Wolves")
    assert_match(/ask to join/, act(b, "faction join iron wolves: let me in"))
    assert_match(/Bob: let me in/, act(a, "faction applications"))
    assert_match(/let Bob into/, act(a, "faction approve bob"))
    c = player("Cy", "front:camp_north")
    assert_match(/You join Ashford League/, act(c, "faction join ashford league"), "an open content faction (hybrid)")
    wolves = @ws.find_faction("iron wolves")
    wolves["requires"] = { "standing" => { "ashford" => 300 } }
    d = player("Dee", "front:camp_north")
    assert_match(/standing 300 with Ashford League/, act(d, "faction join iron wolves"))
  end

  def test_ranks_never_escalate
    wboot
    a = player("Alice", "front:camp_north")
    b = player("Bob", "front:camp_north")
    c = player("Cy", "front:camp_north")
    act(a, "faction create Iron Wolves")
    w = @ws.find_faction("iron wolves")
    [b, c].each { |x| @ws.add_member!(w, x, by: a, how: "test") }
    assert_match(/Bob is now Officer/, act(a, "faction promote bob officer"))
    @ws.define_rank!(a, w, "officer", permissions: %w[invite recruit kick promote demote announce supplies objectives ranks])
    assert_match(/You can only give ranks below your own/, act(b, "faction promote cy officer"), "an officer can't make officers")
    assert_match(/may not promote|ranks below/, act(c, "faction promote cy officer"))
    assert_match(/Cy is now Member/, act(b, "faction promote cy member"))
    assert_match(/can't grant what you don't hold: treasury/, act(b, "faction rank define spy 20 invite,treasury Spymaster"), "no permission one doesn't hold")
    @ws.define_rank!(a, w, "quartermaster", level: 30, permissions: %w[supplies], name: "Quartermaster")
    assert_match(/stay below your own level/, act(b, "faction rank define marshal 60 invite"))
    assert_match(/ranks below your own|leader's rank passes/, act(a, "faction promote bob leader"), "nobody is promoted to leader")
    assert_match(/may not dissolve|leader may dissolve/, act(b, "faction dissolve confirm"))
    assert_match(/Bob now leads/, act(a, "faction leader bob"))
    assert_equal b.id, w["leader"]
    act(b, "faction leave")
    assert_equal a.id, w["leader"], "a leader leaving: the highest-ranked member follows"
    assert w["history"].any? { |h| h["event"] == "succession" }
  end

  def test_treasury_announcements_and_dissolution
    wboot
    a = player("Alice", "front:camp_north")
    give_money(a, 500)
    act(a, "faction create Iron Wolves")
    w = @ws.find_faction("iron wolves")
    assert_match(/pay 200 into/, act(a, "faction treasury deposit 200"))
    assert_equal 200, @ws.treasury_balance(w["id"], "crowns")
    b = player("Bob", "front:camp_north")
    @ws.add_member!(w, b, by: a, how: "test")
    assert_match(/may not treasury/, act(b, "faction treasury withdraw 50"))
    assert_match(/may not announce/, act(b, "faction announce mutiny"))
    act(a, "faction announce muster at dawn")
    assert_match(/announces:.*muster at dawn/, heard(b))
    assert_match(/for good/, act(a, "faction dissolve"))
    before = crowns(a)
    act(a, "faction dissolve confirm")
    assert_nil @ws.faction("iron_wolves")
    assert_equal before + 200, crowns(a), "the treasury goes to whoever dissolved it"
    refute @ts.member?(b, "faction:iron_wolves")
  end

  # -- diplomacy --------------------------------------------------------------------------------

  def test_diplomacy_needs_consent_to_improve_and_feeds_the_territory_system
    wboot
    a = player("Alice", "front:camp_north")
    b = player("Bob", "front:camp_north")
    act(a, "faction create Iron Wolves")
    act(b, "faction create Red Hands")
    assert_match(/now rival towards/, act(a, "diplomacy propose red hands rival"), "worse: one side alone")
    assert_equal "hostile", @ts.relation("faction:iron_wolves", "faction:red_hands")
    out = act(a, "diplomacy propose red hands allied")
    assert_match(/proposes allied/, out)
    pid = out[/\((p\d+)\)/, 1]
    assert_equal "rival", @ws.state_between("iron_wolves", "red_hands"), "better: needs the other side"
    assert_match(/proposes allied/, heard(b))
    assert_match(/Agreed/, act(b, "diplomacy accept #{pid}"))
    assert_equal "allied", @ts.relation("faction:iron_wolves", "faction:red_hands")
    assert @ts.agreement?("faction:iron_wolves", "faction:red_hands", "trade"), "trade access follows"
    assert @ts.agreement?("faction:iron_wolves", "faction:red_hands", "passage")
    assert_match(/declared, not proposed|is declared/, act(a, "diplomacy propose red hands at_war"))
  end

  def test_proposals_expire_cancel_reject_and_timed_states_lapse
    wboot
    a = player("Alice", "front:camp_north")
    b = player("Bob", "front:camp_north")
    act(a, "faction create Iron Wolves")
    act(b, "faction create Red Hands")
    act(a, "diplomacy propose red hands rival")
    p1 = act(a, "diplomacy propose red hands truce")[/\((p\d+)\)/, 1]
    assert_match(/turn down/, act(b, "diplomacy reject #{p1}"))
    p2 = act(a, "diplomacy propose red hands truce")[/\((p\d+)\)/, 1]
    assert_match(/withdraw/, act(a, "diplomacy cancel #{p2}"))
    p3 = act(a, "diplomacy propose red hands friendly")[/\((p\d+)\)/, 1]
    advance(49 * 3600, step: 3600)
    assert_nil @ws.proposals_list.find { |p| p["id"] == p3 }, "a proposal lapses"
    p4 = act(a, "diplomacy propose red hands truce")[/\((p\d+)\)/, 1]
    act(b, "diplomacy accept #{p4}")
    assert_equal "truce", @ws.state_between("iron_wolves", "red_hands")
    advance(25 * 3600, step: 3600)
    assert_equal "rival", @ws.state_between("iron_wolves", "red_hands"), "a pack's timed state falls into its after state"
  end

  def test_treaty_terms_are_paid_once_with_the_acceptance
    wboot
    a = player("Alice", "front:camp_north")
    b = player("Bob", "front:camp_north")
    give_money(a, 300)
    act(a, "faction create Iron Wolves")
    act(b, "faction create Red Hands")
    act(a, "faction treasury deposit 300")
    act(a, "diplomacy propose red hands rival")
    pid = act(a, "diplomacy propose red hands non_aggression pay 120")[/\((p\d+)\)/, 1]
    act(b, "diplomacy accept #{pid}")
    assert_equal 180, @ws.treasury_balance("iron_wolves", "crowns")
    assert_equal 120, @ws.treasury_balance("red_hands", "crowns")
    assert_raises(YamiMUD::ValidationError) { @ws.accept_proposal!(b, pid) }
    assert_equal 120, @ws.treasury_balance("red_hands", "crowns"), "nothing paid twice"
  end

  # -- declaring --------------------------------------------------------------------------------

  def test_declaration_rules_cooldowns_and_protection
    wboot
    a, b = league_vs_compact!
    c = player("Cy", "front:camp_north")
    act(c, "faction create Iron Wolves")
    assert_match(/new-faction protection/, act(a, "war declare iron wolves"), "a new faction is protected")
    assert_match(/rank in Ashford League may not declare war/, act(player("Dee", "front:camp_north").tap { |d| @ws.apply!(d, f("ashford")) }, "war declare vale compact"))
    out = act(a, "war declare vale compact")
    assert_match(/War is declared/, out)
    w = @ws.live_wars.first
    assert_equal "preparing", w["phase"]
    assert_equal "at_war", @ws.state_between("ashford", "valecompact")
    assert_equal %w[stonebridge], w["territories"]
    assert_equal %w[ford watchpost gate keep depot].sort, w["objectives"].sort
    assert_match(/already at war/, act(a, "war declare vale compact"))
    assert_match(/declares war/, heard(b), "both sides hear it")
    @ws.end_war!(w, outcome: "peace", winner: nil, why: "test")
    @ws.set_state!("ashford", "valecompact", "rival")
    assert_match(/fought too recently/, act(a, "war declare vale compact"), "declaration cooldown")
  end

  def test_unauthorised_declarations_and_allied_targets_are_refused
    wboot
    a = player("Alice", "front:camp_north")
    b = player("Bob", "front:camp_north")
    act(a, "faction create Iron Wolves")
    act(b, "faction create Red Hands")
    @t += 2 * 86_400
    pid = act(a, "diplomacy propose red hands allied")[/\((p\d+)\)/, 1]
    act(b, "diplomacy accept #{pid}")
    assert_match(/allied\. That has to end first/, act(a, "war declare red hands"))
    assert_raises(YamiMUD::ValidationError) { @ws.declare!(b, f("ashford"), f("valecompact")) }
  end

  # -- capture ------------------------------------------------------------------------------------

  def test_walking_in_takes_nothing_and_occupation_captures_the_ford
    wboot
    a, b = league_vs_compact!
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    advance(4 * 60)
    assert @ws.fighting?(w)
    f("valecompact")["npc"] = false # (NPC factions have no offline protection: their soldiers never log out)
    offline!(b)
    @world.move_actor(a, room("front:ford"))
    advance(70)
    st = @ws.objective_state("ford")
    assert_equal "valecompact", st["owner"]
    assert_match(/offline protection/, st["blocked"].to_s, "the Compact's only player is away: no capture")
    online!(b)
    advance(30)
    assert_equal "capturing", st["state"]
    assert st["progress"].between?(0.1, 0.99), "progress builds with time, not at once (#{st['progress']})"
    assert_equal "faction:valecompact", @ts.holding("stonebridge").controller, "entering alone transfers nothing"
    advance(60)
    assert_equal "ashford", st["owner"]
    assert_equal "recovering", st["state"], "just taken: it can't change hands again yet"
    assert w["score"]["attackers"].to_f >= 50
    assert w["contrib"][a.id]["by"]["capture"].to_f.positive?, "capturing counts"
  end

  def test_contested_objectives_freeze_and_defenders_push_back
    wboot
    a, b = league_vs_compact!
    act(a, "war declare vale compact")
    advance(4 * 60)
    @world.move_actor(a, room("front:ford"))
    advance(30)
    st = @ws.objective_state("ford")
    p0 = st["progress"]
    assert p0.positive?
    @world.move_actor(b, room("front:ford"))
    advance(20)
    assert_equal "contested", st["state"]
    assert_in_delta p0, st["progress"], 0.001, "contested: no progress"
    @world.move_actor(a, room("front:north_road"))
    advance(20)
    assert st["progress"] < p0, "the defenders push it back"
    assert @ws.war(@ws.live_wars.first["id"])["contrib"][b.id]["by"]["defense"].to_f.positive?, "defending counts"
  end

  def test_concurrent_capture_attempts_are_resolved_once
    wboot
    a, b = league_vs_compact!
    c = player("Cy", "front:camp_north")
    act(c, "faction create Iron Wolves")
    @t += 2 * 86_400
    act(a, "war declare vale compact")
    advance(4 * 60)
    # two League members arriving in the same instant, from the same side, make one capture
    d = player("Dee", "front:camp_north")
    @ws.apply!(d, f("ashford"))
    [a, d].each { |x| @world.move_actor(x, room("front:ford")) }
    events = []
    @engine.events.subscribe(:war_objective_captured, owner: :test) { |e| events << e[:objective] }
    advance(120)
    assert_equal ["ford"], events, "one capture, one event"
    assert_equal "ashford", @ws.objective_state("ford")["owner"]
    _ = b
  end

  def test_interaction_objectives_need_war_capture
    wboot
    a, = league_vs_compact!
    act(a, "war declare vale compact")
    advance(4 * 60)
    @world.move_actor(a, room("front:watchpost"))
    advance(30)
    st = @ws.objective_state("watchpost")
    assert_equal 0.0, st["progress"].to_f, "being there isn't enough"
    act(a, "war capture")
    advance(5)
    assert st["progress"].to_f.positive?
    @world.move_actor(a, room("front:ford"))
    advance(15)
    assert_nil st["interacting"], "leaving stops it"
  end

  def test_territory_changes_hands_only_when_its_objectives_are_held
    wboot
    a, = league_vs_compact!
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    advance(4 * 60)
    %w[ford watchpost].each do |o|
      @ws.objective_state(o).merge!("owner" => "ashford", "state" => "controlled", "held_since" => (@ws.now - 3600).round)
    end
    assert_equal "faction:valecompact", @ts.holding("stonebridge").controller, "two of three: nothing yet"
    f("ashford")["supplies"]["rations"] = 100.0
    st = @ws.objective_state("keep")
    @world.move_actor(a, room("front:keep"))
    80.times do
      advance(5)
      break if st["owner"] == "ashford"
    end
    assert_equal "ashford", st["owner"]
    assert_equal "faction:valecompact", @ts.holding("stonebridge").controller, "held for the rule's capture duration first"
    advance(70)
    h = @ts.holding("stonebridge")
    assert_equal "faction:ashford", h.controller, "conquest through the territory system"
    assert_equal "occupied", h.state
    assert h.st["history"].any? { |e| e["method"] == "conquest" }
    assert_equal 1, w["captures"]["attackers"]
  end

  # -- siege --------------------------------------------------------------------------------------

  def test_gates_hold_until_breached_and_can_be_repaired
    wboot
    a, b = league_vs_compact!
    act(a, "war declare vale compact")
    advance(4 * 60)
    @world.move_actor(a, room("front:gate"))
    assert_match(/held against you/, act(a, "east"))
    assert_equal "front:gate", a.room.id
    ram = give(a, "front:battering_ram")
    5.times do
      act(a, "war siege gate ram")
      advance(5)
    end
    st = @ws.objective_state("gate")
    assert_equal 100, st["durability"]
    assert w_contrib(a, "damage").positive?
    ram2 = give(a, "front:battering_ram")
    3.times do
      act(a, "war siege gate ram")
      advance(5)
    end
    assert_equal 0, st["durability"]
    assert(@ws.live_wars.first["log"].any? { |e| e["event"] == "breached" }, "breached")
    act(a, "east")
    assert_equal "front:keep", a.room.id, "breached: the way is open"
    @world.move_actor(b, room("front:gate"))
    give(b, "front:timber", 2)
    assert_match(/You repair/, act(b, "war repair gate"))
    assert_equal 30, st["durability"]
    _ = [ram, ram2]
  end

  # -- supplies -----------------------------------------------------------------------------------

  def test_supplies_are_deposited_spent_and_never_duplicated
    wboot
    a, b = league_vs_compact!
    give(b, "front:ration_crate", 3)
    @world.move_actor(b, room("front:depot"))
    out = act(b, "faction deposit crate")
    assert_match(/10 Rations for Vale Compact/, out)
    assert_equal 10.0, f("valecompact")["supplies"]["rations"]
    assert_equal 2, count_of(b, "front:ration_crate"), "the crate is used up"
    @world.move_actor(a, room("front:depot"))
    give(a, "front:ration_crate")
    assert_match(/depot Ashford League holds/, act(a, "faction deposit crate"), "only at your own depot")
    assert_equal 1, count_of(a, "front:ration_crate")
    assert_raises(YamiMUD::ValidationError) { @ws.spend_supplies!("valecompact", { "rations" => 11 }, "test") }
    assert_equal 10.0, f("valecompact")["supplies"]["rations"], "all or nothing"
  end

  def test_territories_generate_supplies_and_held_objectives_cost_upkeep
    wboot
    a, = league_vs_compact!
    advance(3600, step: 15)
    assert_in_delta 6.0, f("valecompact")["supplies"]["rations"].to_f, 1.0, "Stonebridge (tag river) yields 6 an hour"
    act(a, "war declare vale compact")
    f("valecompact")["supplies"]["rations"] = 0.0
    advance(4 * 60)
    advance(60)
    assert f("valecompact")["shortage"], "no rations for held objectives: short"
    assert_in_delta 0.5, @ws.logistics_factor(@ws.supplied?("valecompact")), 0.001
  end

  # -- contribution ---------------------------------------------------------------------------

  def w_contrib(c, kind) = (@ws.live_wars.first || @ws.wars.last)["contrib"].dig(c.id, "by", kind).to_f

  def test_contribution_has_diminishing_returns_and_resists_farming
    wboot
    a, b = league_vs_compact!
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    advance(4 * 60)
    pts = Array.new(5) { @ws.contribute!(w, a, "kill", 1.0, target: b.id) }
    assert_equal 3, pts.count(&:positive?), "the same target counts three times in two minutes"
    advance(130)
    assert @ws.contribute!(w, a, "kill", 1.0, target: b.id).positive?, "and again later"
    first = @ws.contribute!(w, a, "delivery", 100.0)
    later = 20.times.map { @ws.contribute!(w, a, "delivery", 100.0) }.last
    assert later < first / 3.0, "diminishing returns (#{first} then #{later})"
    refute @ws.eligible?(w, b.id), "nothing done: not eligible"
    assert @ws.eligible?(w, a.id)
    kinds = w["contrib"][a.id]["by"].keys
    assert_includes kinds, "delivery"
    assert_includes kinds, "kill"
  end

  # -- endings, rewards, consequences -------------------------------------------------------

  def test_victory_pays_rewards_once_and_applies_consequences
    wboot
    a, b = league_vs_compact!
    @engine.economy.issue(to: @ws.treasury_account("valecompact"), cur: "crowns", amount: 500, source: "test", force: true)
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    advance(4 * 60)
    20.times { @ws.contribute!(w, a, "operation", 1.0) }
    @ws.contribute!(w, b, "defense", 1.0)
    w["score"]["attackers"] = 1499.0
    @world.move_actor(a, room("front:ford"))
    before = crowns(a)
    advance(90)
    assert_equal "ended", w["phase"]
    assert_equal "victory", w["outcome"]
    assert_equal "attackers", w["winner"]
    assert_equal before + 50 + 10, crowns(a), "winners' spoils and service pay"
    assert_includes Array(a["titles"]), "of Stonebridge"
    assert a.flag?("war_victor_stonebridge"), "the merchants' discount flag"
    assert_includes Array(a["achievements"]), "stonebridge_hero"
    assert_equal 1, count_of(a, "front:victory_medal")
    assert_equal 450, @ws.treasury_balance("valecompact", "crowns"), "the losers pay 10% of their treasury"
    assert_operator @ws.treasury_balance("ashford", "crowns"), :>=, 250, "the winners' treasury: 200 reward + 50 penalty"
    @ws.settle_war!(w)
    w.delete("settled")
    @ws.settle_war!(w)
    assert_equal before + 60, crowns(a), "settling again pays nothing twice"
    assert_equal 1, count_of(a, "front:victory_medal")
    assert_equal "ceasefire", @ws.state_between("ashford", "valecompact"), "peace state after the war"
    assert_equal 1, @ws.finished_wars.size
    assert_match(/Ashford League against Vale Compact: victory/, act(a, "war history"))
  end

  def test_rewards_reach_offline_players_when_they_return
    wboot
    a, b = league_vs_compact!
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    advance(4 * 60)
    20.times { @ws.contribute!(w, b, "operation", 1.0) }
    b.session = nil
    @world.instance_variable_get(:@characters).delete(b.name.downcase)
    @ws.end_war!(w, outcome: "victory", winner: "defenders", why: "test")
    assert @ws.instance_variable_get(:@state)["pending"][b.id], "waiting for Bob"
    b2 = player("Bob", "front:camp_south")
    assert_includes Array(b2["titles"]), "of Stonebridge"
    assert_nil @ws.instance_variable_get(:@state)["pending"][b.id]
  end

  def test_a_negotiated_ceasefire_ends_the_war
    wboot
    a, b = league_vs_compact!
    m = f("valecompact")["members"][b.id]
    m["rank"] = @ws.leader_rank(f("valecompact"))["id"]
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    advance(4 * 60)
    out = act(a, "war ceasefire")
    pid = out[/\((p\d+)\)/, 1]
    assert pid, out
    assert @ws.live_war?(w), "an offer is not peace"
    act(b, "diplomacy accept #{pid}")
    assert_equal "peace", w["outcome"]
    assert_equal "ceasefire", @ws.state_between("ashford", "valecompact")
    assert_match(/bound by ceasefire/, @ws.pact_refusal(a, b).to_s, "a ceasefire keeps their members from fighting")
    advance(49 * 3600, step: 3600)
    assert_equal "hostile", @ws.state_between("ashford", "valecompact"), "and lapses"
  end

  def test_surrender_and_expiry
    wboot
    a, b = league_vs_compact!
    f("valecompact")["members"][b.id]["rank"] = @ws.leader_rank(f("valecompact"))["id"]
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    act(b, "war surrender")
    assert_equal "surrender", w["outcome"]
    assert_equal "attackers", w["winner"]
    assert_match(/fought too recently|ceasefire/, act(a, "war declare vale compact"), "the cooldown and the ceasefire after it hold")
    advance(49 * 3600, step: 3600)
    assert_match(/War is declared/, act(a, "war declare vale compact"))
    w2 = @ws.live_wars.first
    w2["score"]["defenders"] = 10.0
    advance(73 * 3600, step: 3600)
    assert_equal "expired", w2["outcome"]
    assert_equal "defenders", w2["winner"], "time out: the side ahead wins"
  end

  # -- allies -------------------------------------------------------------------------------------

  def test_allies_join_only_through_alliance
    wboot
    a, = league_vs_compact!
    c = player("Cy", "front:camp_north")
    act(c, "faction create Iron Wolves")
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    assert_match(/no alliance with either side/, act(c, "war join #{w['id']}"))
    pid = @ws.propose!(c, f("iron_wolves"), f("ashford"), "allied")["id"]
    @ws.accept_proposal!(a, pid)
    assert_match(/joins/, act(c, "war join #{w['id']}"))
    assert_equal "attackers", @ws.side_of(w, "iron_wolves")
    assert_equal "at_war", @ws.state_between("iron_wolves", "valecompact")
  end

  # -- NPC forces ----------------------------------------------------------------------------------

  def test_garrisons_are_kept_up_within_limits_and_paid_in_supplies
    wboot
    a, = league_vs_compact!
    f("valecompact")["supplies"]["rations"] = 100.0
    act(a, "war declare vale compact")
    advance(4 * 60)
    advance(10)
    guards = @ws.units_of_objective("keep")
    assert_equal 1, guards.size, "one at a time (respawn interval)"
    assert_equal "valecompact", @ws.units[guards.first.id]["faction"]
    assert_equal "front:keep", guards.first.room.id
    assert_operator f("valecompact")["supplies"]["rations"], :<, 100.0, "reinforcements cost supplies"
    advance(310)
    assert_equal 2, @ws.units_of_objective("keep").size
    advance(900)
    assert_equal 2, @ws.units_of_objective("keep").size, "never more than the garrison"
    assert_operator @ws.units.size, :<=, @ws.npc_cfg("max_units")
    @world.move_actor(a, room("front:keep"))
    advance(130)
    refute_equal "ashford", @ws.objective_state("keep")["owner"], "a garrison standing: the keep holds"
    assert_equal "contested", @ws.objective_state("keep")["state"], "the garrison counts as defenders"
  end

  def test_npc_assaults_retreat_and_stand_down
    wboot
    a, = league_vs_compact!
    f("valecompact")["supplies"]["rations"] = 100.0
    @ws.objective_state("depot").merge!("owner" => "ashford", "state" => "controlled")
    f("ashford")["supplies"]["rations"] = 100.0
    # the League's own garrison prototype, for its assaults
    @ws.objective_state("keep")
    recs = { "war_objective" => { "league_post" => { "name" => "League post", "room" => "front:north_road", "owner" => "ashford",
                                                     "garrison" => { "proto" => "front:league_raider", "count" => 1 } } } }
    @world.geography.records.merge!(recs)
    @engine.world_definitions_changed
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    advance(4 * 60)
    advance(10)
    raiders = @ws.units.select { |_, u| u["role"] == "assault" && u["war"] == w["id"] }
    assert raiders.size.between?(1, @ws.npc_cfg("max_per_objective")), "the League sends raiders, within the limit"
    rid = raiders.keys.first
    assert_equal "front:camp_north", @ws.units[rid]["home"], "from the League's headquarters"
    refute_equal "front:camp_north", @world.find(rid).room.id, "it marches"
    @ws.end_war!(w, outcome: "draw", winner: nil, why: "test")
    assert_empty @ws.units.select { |_, u| u["war"] == w["id"] }, "a war over: its units stand down"
  end

  # -- protection and PvP ---------------------------------------------------------------------

  def test_war_pvp_lifts_only_the_default_rule_inside_the_war_zone
    wboot
    a, b = league_vs_compact!
    act(a, "war declare vale compact")
    advance(4 * 60)
    @world.move_actor(a, room("front:ford"))
    @world.move_actor(b, room("front:ford"))
    assert @ws.war_pvp?(a, b), "at war, in the war zone"
    @world.move_actor(a, room("front:camp_north"))
    @world.move_actor(b, room("front:camp_north"))
    refute @ws.war_pvp?(a, b), "a safe camp: never"
    @world.move_actor(a, room("front:north_road"))
    @world.move_actor(b, room("front:north_road"))
    refute @ws.war_pvp?(a, b), "outside the war zone"
    c = player("Cy", "front:ford")
    @world.move_actor(a, room("front:ford"))
    refute @ws.war_pvp?(a, c), "only between enemies"
  end

  # -- persistence ------------------------------------------------------------------------------

  def test_everything_survives_a_restart_and_a_hot_reboot
    wboot
    a, = league_vs_compact!
    act(a, "faction say steady")
    c = player("Cy", "front:camp_north")
    act(c, "faction create Iron Wolves")
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    advance(4 * 60)
    @world.move_actor(a, room("front:ford"))
    advance(30)
    progress = @ws.objective_state("ford")["progress"]
    @ws.contribute!(w, a, "delivery", 5.0)
    total = w["contrib"][a.id]["total"]
    wrestart
    w2 = @ws.war(w["id"])
    assert_equal "active", w2["phase"]
    assert_in_delta progress, @ws.objective_state("ford")["progress"], 0.0001, "capture progress persists"
    assert_in_delta total, w2["contrib"][a.id]["total"], 0.001, "contribution persists"
    assert @ws.find_faction("iron wolves"), "player factions persist"
    assert_equal "at_war", @ws.state_between("ashford", "valecompact")
    wrestart(WPACKS, {}, hot: true)
    assert @ws.war(w["id"]), "and a hot reboot"
  end

  # -- views, GMCP, commands, script API ------------------------------------------------------

  def test_gmcp_and_commands_show_the_war
    wboot
    a, = league_vs_compact!
    act(a, "war declare vale compact")
    advance(4 * 60)
    @world.move_actor(a, room("front:ford"))
    a.session.gmcps.clear
    advance(10)
    pkgs = a.session.gmcps.map(&:first)
    %w[War.Status War.Objectives War.Territory War.Contribution War.Faction].each { |p| assert_includes pkgs, p }
    assert_match(/Ashford League against Vale Compact/, act(a, "war"))
    assert_match(/the Ford\s+capturing/, act(a, "war objectives"))
    assert_match(/Stonebridge: claimed, held by/, act(a, "war territory"))
    assert_match(/Warfare rankings/, act(a, "war rankings"))
    assert_match(/You look over the ground/, act(a, "war scout"))
    assert_match(/Ranks of Ashford League/, act(a, "faction ranks"))
    assert_match(/Vale Compact\s+At war/, act(a, "diplomacy"))
  end

  def test_the_script_api_reaches_warfare
    wboot
    api = @engine.api
    assert_same @ws, api.warfare
    assert_equal "rival", api.warfare.state_between("ashford", "valecompact")
    assert api.warfare.objective_brief(api.warfare.objective_def("ford"))
  end

  def test_structures_can_be_registered_for_future_construction
    wboot
    seen = []
    @ws.defs.hooks # (a pack's war_structure hooks hear structure events)
    d = @ws.register_structure!("palisade", { "name" => "a palisade", "room" => "front:north_road", "durability" => 50, "kind" => "fortification" })
    assert_equal "a palisade", d.name
    assert_equal 50, @ws.objective_state("palisade")["max"]
    assert_includes @ws.objectives_at(room("front:north_road")).map(&:id), "palisade"
    assert_raises(YamiMUD::ValidationError) { @ws.register_structure!("ford", { "room" => "front:ford" }) }
    assert @ws.unregister_structure!("palisade")
    assert_empty @ws.objectives_at(room("front:north_road"))
    _ = seen
  end

  def test_staff_commands_are_audited
    wboot
    a, = league_vs_compact!
    staff!(a)
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    assert_match(/ended \(draw\)/, act(a, "waradmin end #{w['id']} draw"))
    assert_match(/Warfare: no problems/, act(a, "waradmin validate"))
    assert_match(/war_ended/, act(a, "waradmin audit"))
  end
end
