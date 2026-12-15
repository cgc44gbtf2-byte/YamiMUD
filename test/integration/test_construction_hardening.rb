# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../construction_support"

# Construction hardening (1.0.0): permission resets and role ranks,
# projects checked again when they start and when they complete (with
# their planner away), both ends of barriers and links, the world's own
# prohibitions, and one durability shared with the warfare system.
class TestConstructionHardening < Minitest::Test
  include ConstructionSupport

  def held(p) = @engine.economy.vault.items(@cs.vault_ref(p)).sum { |i| YamiMUD::Gear::ItemData.qty(i) }
  def refused(pattern, &blk) = assert_match(pattern, assert_raises(YamiMUD::ValidationError, &blk).message)

  # -- 1. permissions ------------------------------------------------------------------------------

  # Alice owns a reinforced shelter; Bob is a co-owner, Cy a tenant, Dee nobody.
  def household!
    a = builder("Alice", "reach:north_lot", timber: 20, fittings: 4)
    b = builder("Bob", "reach:north_lot")
    c = builder("Cy", "reach:north_lot")
    d = builder("Dee", "reach:north_lot")
    s = raise!(a, "reinforced_shelter", "north")
    @cs.set_role!(a, s, b, "co_owner")
    @cs.set_role!(a, s, c, "tenant")
    [a, b, c, d, s]
  end

  def test_resetting_a_role_is_checked_like_changing_it
    cboot
    a, b, c, _, s = household!
    # the owner has cut co-owners and tenants down
    @cs.set_perms!(a, s, "co_owner", %w[enter use manage])
    @cs.set_perms!(a, s, "tenant", %w[enter])
    refused(/Only someone above the co owners/) { @cs.set_perms!(b, s, "co_owner", "default") }
    assert_equal %w[enter use manage], @cs.role_perms(s, "co_owner"), "no promoting oneself by a reset"
    refused(/can't give what you don't hold \(storage, collect\)/) { @cs.set_perms!(b, s, "tenant", "default") }
    assert_equal %w[enter], @cs.role_perms(s, "tenant"), "nor handing out by a reset what one doesn't hold"
    assert_match(/can't give what you don't hold/, act(b, "build permissions reinforced tenant default"))
    # a tenant who may manage resets nothing at or above their own rank
    @cs.set_perms!(a, s, "tenant", %w[enter manage])
    refused(/Only someone above the tenants/) { @cs.set_perms!(c, s, "tenant", "default") }
    refused(/Only someone above the co owners/) { @cs.set_perms!(c, s, "co_owner", "default") }
    assert_equal [%w[enter manage], %w[enter use manage]], [@cs.role_perms(s, "tenant"), @cs.role_perms(s, "co_owner")]
    # a reset that is within one's authority works, and is audited as one
    assert_equal %w[enter], @cs.set_perms!(c, s, "guest", "default")
    assert_equal true, @cs.audit_log(1).first["reset"]
    assert_equal Construction_defaults("co_owner"), @cs.set_perms!(a, s, "co_owner", "default")
  end

  def Construction_defaults(role) = YamiMUD::Construction::DEFAULT_ROLES[role]

  def test_a_reset_cannot_hand_out_demolition_or_a_blueprints_wider_defaults
    cboot
    pack("wide", <<~RUBY)
      construction_blueprint :lodge, name: "Lodge", category: :residential, materials: { "reach:timber" => 2 },
                                     rooms: [{ key: "room", name: "A Lodge" }],
                                     access: { roles: { tenant: %w[enter use demolish], public: %w[enter use] } }
    RUBY
    crestart(CPACKS + ["wide"])
    a = builder("Alice", "reach:north_lot", timber: 4)
    b = builder("Bob", "reach:north_lot")
    c = builder("Cy", "reach:north_lot")
    s = raise!(a, "lodge", "north")
    @cs.set_role!(a, s, b, "co_owner")
    @cs.set_role!(a, s, c, "tenant")
    @cs.set_perms!(a, s, "tenant", %w[enter manage])
    @cs.set_perms!(a, s, "public", [])
    refused(/can't give what you don't hold \(demolish\)/) { @cs.set_perms!(b, s, "tenant", "default") }
    @cs.set_perms!(a, s, "co_owner", YamiMUD::Construction::PERMISSIONS)
    refused(/Only the owner decides who may take Lodge down/) { @cs.set_perms!(b, s, "tenant", "default") }
    refused(/Only the owner decides who may take Lodge down/) { @cs.set_perms!(b, s, "guest", %w[enter demolish]) }
    refused(/can't give what you don't hold \(use\)/) { @cs.set_perms!(c, s, "public", "default") }
    assert_equal [%w[enter manage], []], [@cs.role_perms(s, "tenant"), @cs.role_perms(s, "public")]
    assert_equal %w[enter use demolish], @cs.set_perms!(a, s, "tenant", "default"), "the owner may"
  end

  def test_nobody_changes_or_removes_a_role_at_or_above_their_own
    cboot
    a, b, c, d, s = household!
    @cs.set_perms!(a, s, "tenant", %w[enter use storage manage])
    refused(/Only someone above the co owners.*change Bob's role/) { @cs.set_role!(c, s, b, "none") }
    refused(/Only someone above the co owners/) { @cs.set_role!(c, s, b, "employee") }
    refused(/Alice owns/) { @cs.set_role!(b, s, a, "none") }
    refused(/Alice owns/) { @cs.set_role!(c, s, a, "tenant") }
    refused(/Only someone above the tenants.*appoint one/) { @cs.set_role!(c, s, d, "tenant") }
    refused(/Only someone above the co owners/) { @cs.set_role!(b, s, d, "co_owner") }
    refused(/Only someone above the co owners.*change what they may do/) { @cs.set_perms!(c, s, "co_owner", %w[enter]) }
    assert_match(/Only someone above the co owners/, act(c, "build role reinforced bob none"))
    assert_equal ["co_owner", "tenant", nil], [b, c, d].map { |x| @cs.appointed_role(s, x.id) }
    assert_includes s["co_owners"], "c:#{b.id}"
    assert_equal YamiMUD::Construction::DEFAULT_ROLES["co_owner"], @cs.role_perms(s, "co_owner")
    # below their own rank, with what they hold, they may
    assert_equal "employee", @cs.set_role!(c, s, d, "employee")
    assert_equal "employee", @cs.set_role!(b, s, c, "employee"), "a co-owner moves a tenant down"
    assert_equal "none", @cs.set_role!(b, s, d, "none")
    # a room kept for those above is not theirs to open
    loft = room(s["room_keys"]["loft"])
    @cs.set_restricted!(a, s, loft, "co_owner")
    @cs.set_role!(a, s, c, "tenant")
    refused(/kept for the co owners.*isn't yours to change/) { @cs.set_restricted!(c, s, loft, "none") }
    refused(/isn't yours to change/) { @cs.set_restricted!(c, s, loft, "tenant") }
    assert_equal "co_owner", s["restricted"][loft.id]
    assert_equal "none", @cs.set_restricted!(b, s, loft, "none")
  end

  def test_an_invitation_never_gives_more_than_the_inviter_holds
    cboot
    a, b, c, d, s = household!
    @cs.set_perms!(a, s, "guest", %w[enter use storage])
    @cs.set_perms!(a, s, "tenant", %w[enter manage])
    refused(/can't give what you don't hold \(use, storage\)/) { @cs.invite!(c, s, d) }
    assert_match(/can't give what you don't hold/, act(c, "build invite reinforced dee"))
    refute @cs.roles_of(d, s).include?("guest")
    assert @cs.invite!(b, s, d), "a co-owner holds all a guest gets"
    assert_equal %w[enter use storage], @cs.perms_for(d, s)
    # a guest who was given `manage` invites nobody, and turns nobody out
    @cs.set_perms!(a, s, "guest", %w[enter manage])
    e = builder("Eve", "reach:north_lot")
    refused(/Only someone above the guests.*invite one/) { @cs.invite!(d, s, e) }
    refused(/Only someone above the guests/) { @cs.revoke!(d, s, d.id) }
    assert_equal "guest", @cs.audit_log(10).find { |x| x["event"] == "guest" }["event"]
  end

  # -- 2. projects ---------------------------------------------------------------------------------

  LANDLORD = <<~RUBY
    territory_type :reach_land, name: "Chartered Land", level: 1, claimable: false, controllers: %w[faction],
                                policies: { construction: { default: :deny, allow: %w[members permit] } }
    territory :the_reach, type: :reach_land, name: "The Reach", areas: %w[reach], controller: "faction:ashford"
  RUBY

  def reach_land = @ts.holding("the_reach")
  def permit!(c) = @ts.grant_permit!("test", reach_land, c, "construction", force: true)

  def unpermit!(c)
    reach_land.st["permits"].delete(c.id)
    @ts.dirty!(reach_land)
  end

  def test_a_territorys_permit_is_asked_again_at_the_start_and_at_the_end
    cboot
    pack("landlord", LANDLORD)
    crestart(CPACKS + ["landlord"])
    a = builder("Alice", "reach:north_lot", timber: 10)
    permit!(a)
    p = @cs.plan!(a, bp("shelter"), a.room, dir: "north")
    unpermit!(a)
    refused(/does not allow building/) { @cs.start!(a, p) }
    assert_equal "planned", p["status"]
    permit!(a)
    @cs.start!(a, p)
    @cs.contribute!(a, p)
    unpermit!(a)
    labour(a, p)
    assert_equal "active", p["status"]
    assert_match(/does not allow building/, p["blocked"])
    assert_equal [4, 6], [held(p), count_of(a, TIMBER)], "what it holds stays in escrow: nothing used, nothing lost"
    assert_empty @cs.structures
    assert_nil room("reach:north_lot").exits["north"]
    3.times { @cs.tick! }
    assert_equal 4, held(p)
    permit!(a)
    elapse(61)
    assert_equal "completed", p["status"]
    assert_equal [0, 6, 1], [held(p), count_of(a, TIMBER), @cs.structures.size], "used once"
  end

  def test_a_blocked_project_gives_everything_back_when_cancelled
    cboot
    pack("landlord", LANDLORD)
    pack("costly", <<~RUBY)
      construction_blueprint :folly, name: "Folly", category: :residential, cost: { amount: 40 }, materials: { "reach:stone" => 2 }, work: 1,
                                     rooms: [{ key: "room", name: "A Folly" }]
    RUBY
    crestart(CPACKS + %w[landlord costly])
    a = builder("Alice", "reach:north_lot", stone: 5)
    b = builder("Bob", "reach:north_lot", stone: 5)
    give_coins(a, 50)
    [a, b].each { |x| permit!(x) }
    p = @cs.plan!(a, bp("folly"), a.room, dir: "north")
    @cs.start!(a, p)
    @cs.add_contributor!(a, p, b)
    @cs.contribute!(b, p, proto: STONE, qty: 1)
    @cs.contribute!(a, p)
    unpermit!(a)
    labour(b, p)
    assert_match(/does not allow building/, p["blocked"])
    total = [count_of(a, STONE) + count_of(b, STONE) + held(p), coins(a) + @engine.economy.ledger.available(@cs.escrow, cur)]
    assert_equal [10, 50], total
    @cs.cancel!(a, p)
    assert_equal [5, 5, 50, 0, 0], [count_of(a, STONE), count_of(b, STONE), coins(a), held(p), @engine.economy.ledger.available(@cs.escrow, cur)]
    refused(/is cancelled/) { @cs.take_over!(a, p) }
  end

  def test_a_factions_project_answers_to_its_planner_even_while_they_are_away
    cboot
    pack("frontworks", 'construction_zone :front_works, name: "The Front", areas: %w[front], wilderness: true, barriers: true, categories: %w[defensive]')
    crestart(CPACKS + ["frontworks"])
    _, b = league_vs_compact!
    f("valecompact")["members"][b.id]["rank"] = @ws.leader_rank(f("valecompact"))["id"]
    @world.move_actor(b, room("front:ford"))
    d = builder("Dee", "front:ford", timber: 20)
    @ws.apply!(d, f("valecompact"))
    p = @cs.plan!(b, bp("palisade"), b.room, dir: "north", owner: "faction")
    @cs.start!(b, p)
    @cs.add_contributor!(b, p, d)
    @cs.contribute!(d, p)
    leave!(b)
    # away, and still an officer: the work goes on to the end
    q = nil
    labour(d, p)
    assert_equal "completed", p["status"], "an owner who is away still answers for their project (#{p['blocked']})"
    # away, and an officer no longer: held up, with everything in escrow
    b = back!("Bob", "front:ford")
    q = @cs.plan!(b, bp("palisade"), b.room, dir: "east", owner: "faction")
    @cs.start!(b, q)
    @cs.add_contributor!(b, q, d)
    @cs.contribute!(d, q)
    leave!(b)
    f("valecompact")["members"][b.id]["rank"] = @ws.lowest_rank(f("valecompact"))["id"]
    labour(d, q)
    assert_equal "active", q["status"]
    assert_match(/don't act for Vale Compact|Bob doesn't act/i, q["blocked"])
    assert_equal 8, held(q)
    assert_equal 1, @cs.structures.size
    # someone without the faction's say can't take it over; an officer can
    refused(/isn't your project/) { @cs.take_over!(d, q) }
    f("valecompact")["members"][d.id]["rank"] = @ws.leader_rank(f("valecompact"))["id"]
    assert_match(/You answer for Palisade now\. It is complete/, act(d, "build takeover"))
    assert_equal ["completed", d.id, 0], [q["status"], q.dig("by", "id"), held(q)]
    assert_equal 2, @cs.structures.count { |s| s["owner"] == "faction:valecompact" }
    assert_equal "project_taken_over", @cs.audit_log(5).find { |e| e["event"] == "project_taken_over" }["event"]
  end

  def test_a_host_structures_permission_is_asked_again
    cboot
    pack("inner", 'construction_blueprint :rack, name: "Tool Rack", category: :industrial, kind: :fixture, materials: { "reach:timber" => 2 }, work: 2')
    crestart(CPACKS + ["inner"])
    a = builder("Alice", "reach:works", timber: 10, fittings: 4)
    b = builder("Bob", "reach:works", timber: 6)
    s = raise!(a, "workshop", "south")
    act(a, "open south")
    @cs.set_role!(a, s, b, "co_owner")
    @world.move_actor(b, room(s["rooms"].first))
    # a co-owner plans and starts inside someone else's structure (the owner is its host's)
    p = @cs.plan!(b, bp("rack"), b.room)
    assert_equal ["c:#{a.id}", s["id"]], p.values_at("owner", "host")
    @cs.start!(b, p)
    @cs.contribute!(b, p)
    @cs.set_role!(a, s, b, "none")
    @cs.invite!(a, s, b)
    labour(b, p)
    assert_equal "active", p["status"]
    assert_match(/Small Workshop isn't yours to build in/, p["blocked"])
    assert_equal [2, 4], [held(p), count_of(b, TIMBER)]
    # the owner takes it over and it completes; or a planned one can't even start
    @world.move_actor(a, room(s["rooms"].first))
    @cs.take_over!(a, p)
    assert_equal "completed", p["status"]
    q = @cs.plan!(a, bp("rack"), a.room)
    assert q
    @cs.set_role!(a, s, b, "co_owner")
    r = @cs.plan!(b, bp("rack"), b.room)
    @cs.set_role!(a, s, b, "none")
    refused(/isn't your project|isn't yours to build in/) { @cs.start!(b, r) }
    assert_equal "planned", r["status"]
  end

  def test_requirements_zones_and_the_lands_class_are_asked_again
    cboot
    pack("gate", <<~RUBY)
      $allow_building = true
      construction_requirement(:season) { |c, blueprint, site, api| $allow_building ? nil : "The building season is over." }
    RUBY
    crestart(CPACKS + ["gate"])
    a = builder("Alice", "reach:north_lot", timber: 30)
    p = @cs.plan!(a, bp("shelter"), a.room, dir: "north")
    $allow_building = false
    refused(/building season is over/) { @cs.start!(a, p) }
    $allow_building = true
    @cs.start!(a, p)
    @cs.contribute!(a, p)
    $allow_building = false
    labour(a, p)
    assert_equal ["active", "The building season is over"], [p["status"], p["blocked"]]
    $allow_building = true
    elapse(61)
    assert_equal "completed", p["status"]
    # the zone no longer takes houses
    q = @cs.plan!(a, bp("shelter"), a.room, dir: "east")
    @cs.start!(a, q)
    @cs.contribute!(a, q)
    r = @cs.plan!(a, bp("shelter"), a.room, dir: "west")
    pack("rezone", "configure_construction_zone :lots, categories: %w[agricultural infrastructure]")
    crestart(CPACKS + %w[gate rezone])
    a = reload_player("Alice", "reach:north_lot")
    q = pj(q["id"])
    r = pj(r["id"])
    refused(/isn't zoned for residential/) { @cs.start!(a, r) }
    labour(a, q)
    assert_equal ["active", "The Lots isn't zoned for residential"], [q["status"], q["blocked"]]
    assert_equal 4, held(q)
    # the lot becomes a property (someone else's): what was planned on open land is not built on it
    pack("rezone", <<~RUBY)
      property :north_estate, type: :land, name: "The North Estate", rooms: %w[reach:north_lot]
    RUBY
    crestart(CPACKS + %w[gate rezone])
    a = reload_player("Alice", "reach:north_lot")
    q = pj(q["id"])
    @cs.advance!(q)
    assert_equal "active", q["status"]
    assert_match(/can't remodel The North Estate/, q["blocked"])
    @ps.grant!("test", @ps.estate("north_estate"), { "c:#{a.id}" => 100 })
    @cs.advance!(q)
    assert_match(/the land Basic Shelter was planned on has changed \(place\)/, q["blocked"], "even its new owner planned it for other land")
    assert_equal 4, held(q)
    # she takes it on as the land is now: it is built for the property
    @cs.take_over!(a, q)
    assert_equal ["completed", "property", "property:north_estate"], [q["status"], q["place"], q["owner"]]
    assert_includes @ps.estate("north_estate").rooms, st(q["result"])["rooms"].first
  end

  def test_upgrades_and_rebuilding_are_asked_again
    cboot
    a = builder("Alice", "reach:north_lot", timber: 60, fittings: 10, stone: 20)
    b = builder("Bob", "reach:north_lot", timber: 20, fittings: 4)
    give_coins(a, 100)
    s = raise!(a, "shelter", "north")
    @cs.set_role!(a, s, b, "co_owner")
    # a co-owner plans an upgrade, and is then removed
    p = @cs.plan_upgrade!(b, s, bp("reinforced_shelter"))
    @cs.set_role!(a, s, b, "none")
    refused(/isn't your project|may not build on/) { @cs.start!(b, p) }
    @cs.set_role!(a, s, b, "co_owner")
    @cs.start!(b, p)
    @cs.contribute!(b, p)
    @cs.set_role!(a, s, b, "none")
    @cs.add_contributor!(a, p, a)
    labour(a, p)
    assert_equal ["active", "Bob may not build on Basic Shelter", "shelter"], [p["status"], p["blocked"], s["blueprint"]]
    assert_equal 6, held(p)
    # in ruins meanwhile: no upgrade either, whoever answers for it
    @cs.take_over!(a, p) rescue nil
    assert_equal "completed", p["status"]
    assert_equal "reinforced_shelter", s["blueprint"]
    q = @cs.plan_upgrade!(a, s, bp("fortified_residence"))
    @cs.start!(a, q)
    @cs.damage!(s, 10_000)
    3.times do
      @cs.contribute!(a, q) unless @cs.stage_supplied?(@cs.current_stage(q))
      labour(a, q)
      elapse(61)
    end
    assert_equal ["active", "reinforced_shelter"], [q["status"], s["blueprint"]]
    assert_match(/in ruins: rebuild it first/, q["blocked"])
    @cs.cancel!(a, q)
    # a rebuilding that is no longer needed
    r = @cs.plan_rebuild!(a, s)
    @cs.start!(a, r)
    @cs.contribute!(a, r)
    s["durability"] = 40
    s["state"] = "damaged"
    labour(a, r)
    assert_equal "active", r["status"]
    assert_match(/stands again: it needs no rebuilding/, r["blocked"])
    refused(/stands again/) { @cs.take_over!(a, r) }
    @cs.cancel!(a, r)
    # its owner changes: a project planned for the old owner is not finished for the new
    u = @cs.plan_upgrade!(a, s, bp("fortified_residence"))
    @cs.start!(a, u)
    @cs.set_role!(a, s, b, "co_owner")
    @cs.transfer!(a, s, "c:#{b.id}")
    @cs.set_role!(b, s, a, "co_owner")
    3.times do
      @cs.contribute!(a, u) unless @cs.stage_supplied?(@cs.current_stage(u))
      labour(a, u)
      elapse(61)
    end
    assert_equal "active", u["status"]
    assert_match(/has changed hands/, u["blocked"])
    @cs.take_over!(a, u)
    assert_equal ["completed", "c:#{b.id}", "fortified_residence"], [u["status"], u["owner"], s["blueprint"]]
  end

  # -- 3. barriers and exits -----------------------------------------------------------------------

  LANE = <<~RUBY
    construction_zone :lane, name: "Tanners' Lane", rooms: %w[estates:lane], wilderness: true, barriers: true, links: true,
                             categories: %w[defensive infrastructure]
  RUBY

  def plot = @ps.estate("empty_plot")

  def test_a_barrier_needs_authority_at_both_ends
    cboot
    pack("lane", LANE)
    crestart(CPACKS + ["lane"])
    a = builder("Alice", "estates:lane", timber: 20)
    b = builder("Bob", "estates:lane", timber: 20)
    @ps.grant!("test", plot, { "c:#{b.id}" => 100 })
    # Alice walls off Bob's property from the lane: refused
    out = act(a, "build plan palisade northeast")
    refute_match(/You plan/, out)
    assert_match(/Empty Plot|private|isn't yours/, out)
    # and the estate office, which belongs to nobody but is not land that takes barriers
    assert_match(/The Estate Office is not land a palisade may close off|private|isn't/, act(a, "build plan palisade southeast"))
    assert_empty @cs.live_projects
    # Bob, from inside his property, can't wall off the public lane beyond it... the lane takes barriers here, so he can
    @world.move_actor(b, room("estates:plot"))
    assert_match(/You plan Palisade/, act(b, "build plan palisade southwest"))
    @cs.cancel!(b, @cs.live_projects.first)
    # in the sample pack: the palisade line may close off the verge, not the works yard
    @world.move_actor(a, room("reach:palisade"))
    assert_match(/The Works Yard is not land a palisade may close off/, act(a, "build plan palisade west"))
    assert_match(/You plan Palisade/, act(a, "build plan palisade east"))
    # from a property into a public way that takes no barriers
    @cs.cancel!(a, @cs.live_projects.first)
    pack("lane", "construction_zone :lane, rooms: %w[estates:lane], wilderness: true, links: true")
    crestart(CPACKS + ["lane"])
    b = reload_player("Bob", "estates:plot")
    assert_match(/Tanners' Lane is not land a palisade may close off|The Lane is not land/, act(b, "build plan palisade southwest"))
  end

  def test_a_way_back_that_leads_elsewhere_is_left_alone
    cboot
    pack("frontworks", 'construction_zone :front_works, name: "The Front", areas: %w[front], wilderness: true, barriers: true, categories: %w[defensive]')
    crestart(CPACKS + ["frontworks"])
    a = builder("Alice", "front:ford", timber: 20, fittings: 6)
    b = builder("Bob", "front:watchpost")
    # the watchpost's way west is rebuilt to lead to the depot, not back to the ford
    post = room("front:watchpost")
    post.remove_exit("west")
    @world.link(post, "west", room("front:depot"))
    gate = raise!(a, "timber_gate", "east")
    assert_equal ["east", nil, "front:watchpost"], gate.values_at("dir", "rev", "target")
    assert room("front:ford").exits["east"].door?, "the gate is on its own way"
    refute post.exits["west"].door?, "and not on a way that leads somewhere else"
    assert_equal [["front:ford", "east"]], gate["doors"]
    act(b, "west")
    assert_equal "front:depot", b.room.id, "which nobody is barred from"
    # a wall with no door: only its own way is barred
    post.remove_exit("west")
    @world.link(post, "west", room("front:ford"))
    wall = raise!(a, "palisade", "south")
    assert_equal "north", wall["rev"]
    @world.move_actor(b, room("front:gate"))
    assert_match(/Palisade bars the way/, act(b, "north"))
    room("front:gate").remove_exit("north")
    @world.link(room("front:gate"), "north", room("front:keep"))
    act(b, "north")
    assert_equal "front:keep", b.room.id, "a way that no longer leads to it is no longer its"
    @cs.dismantle!(a, gate)
    refute room("front:ford").exits["east"].door?
  end

  def test_a_barriers_destination_is_checked_again_at_completion
    cboot
    pack("frontworks", 'construction_zone :front_works, name: "The Front", areas: %w[front], wilderness: true, barriers: true, categories: %w[defensive]')
    crestart(CPACKS + ["frontworks"])
    a = builder("Alice", "front:ford", timber: 20, fittings: 6)
    p = @cs.plan!(a, bp("timber_gate"), a.room, dir: "east")
    @cs.start!(a, p)
    @cs.contribute!(a, p)
    ford = room("front:ford")
    ford.remove_exit("east")
    @world.link(ford, "east", room("front:camp_north"))
    labour(a, p)
    assert_equal ["active", "the way east no longer leads to The Watchpost"], [p["status"], p["blocked"]]
    refute ford.exits["east"].door?
    refute room("front:camp_north").exits.values.any?(&:door?)
    ford.remove_exit("east")
    @world.link(ford, "east", room("front:watchpost"))
    # the way back changes instead
    room("front:watchpost").remove_exit("west")
    @world.link(room("front:watchpost"), "west", room("front:depot"))
    elapse(61)
    assert_equal ["active", "the way back from The Watchpost has changed"], [p["status"], p["blocked"]]
    refute room("front:watchpost").exits["west"].door?
    assert_equal 8, held(p)
    room("front:watchpost").remove_exit("west")
    @world.link(room("front:watchpost"), "west", ford)
    elapse(61)
    assert_equal "completed", p["status"]
    assert [ford.exits["east"], room("front:watchpost").exits["west"]].all?(&:door?)
  end

  def test_a_link_needs_authority_at_both_ends
    cboot
    pack("lane", LANE)
    crestart(CPACKS + ["lane"])
    a = builder("Alice", "estates:lane", timber: 20)
    b = builder("Bob", "estates:lane", timber: 20)
    @ps.grant!("test", plot, { "c:#{b.id}" => 100 })
    out = act(a, "build plan footbridge up to plot")
    refute_match(/You plan/, out, "no way into someone's property without their leave")
    assert_match(/Empty Plot|private|isn't yours/, out)
    assert_match(/You plan Footbridge/, act(b, "build plan footbridge up to plot"), "its owner may")
    @cs.cancel!(b, @cs.live_projects.first)
    # into a room of someone's structure
    @world.move_actor(a, room("reach:east_lot"))
    @world.move_actor(b, room("reach:far_bank"))
    hut = raise!(b, "shelter", "north")
    refused(/Basic Shelter isn't yours to build in/) { @cs.plan!(a, bp("footbridge"), a.room, dir: "up", target: hut["rooms"].first) }
    # the far end is checked again when it completes
    p = @cs.plan!(a, bp("footbridge"), a.room, dir: "east", target: "reach:far_bank")
    @cs.start!(a, p)
    @cs.contribute!(a, p)
    room("reach:far_bank").set_flag("no_construction")
    labour(a, p)
    assert_equal ["active", "Building isn't allowed at The Far Bank"], [p["status"], p["blocked"]]
    assert_nil room("reach:east_lot").exits["east"]
    room("reach:far_bank").clear_flag("no_construction")
    elapse(61)
    assert_equal "completed", p["status"]
  end

  # -- 4. the world's prohibitions -----------------------------------------------------------------

  def test_nothing_exempts_anyone_from_the_worlds_own_prohibition
    cboot
    pack("landlord", LANDLORD)
    pack("exempt", <<~RUBY)
      construction_blueprint :marker, name: "Boundary Marker", category: :residential, kind: :fixture, materials: { "reach:stone" => 1 },
                                      ownership: { permit: false }
    RUBY
    crestart(CPACKS + %w[landlord exempt])
    a = builder("Alice", "reach:north_lot", timber: 10, stone: 4)
    # a blueprint that needs no permit is excused the territory's policy...
    refute_match(/You plan/, act(a, "build plan shelter north"), "the territory forbids her")
    assert_match(/You plan Boundary Marker/, act(a, "build plan marker"))
    @cs.cancel!(a, @cs.live_projects.first)
    # ...but never the world's own prohibition
    lot = room("reach:north_lot")
    lot.set_flag("no_construction")
    assert_match(/Building isn't allowed at The North Lot/, act(a, "build plan marker"))
    permit!(a)
    assert_match(/Building isn't allowed at The North Lot/, act(a, "build plan shelter north"), "nor does a permit")
    @ws.apply!(a, f("ashford"))
    f("ashford")["members"][a.id]["rank"] = @ws.leader_rank(f("ashford"))["id"]
    assert_match(/Building isn't allowed at The North Lot/, act(a, "build plan marker"), "nor holding the land")
    staff!(a)
    assert_match(/Building isn't allowed at The North Lot/, act(a, "build plan marker"), "nor being staff")
    assert_empty @cs.live_projects
    lot.clear_flag("no_construction")
    # an area's rule is the world's too
    @world.areas["reach"].replace_rules("construction" => false)
    assert @cs.world_prohibition?(lot)
    assert_match(/Building isn't allowed at The North Lot/, act(a, "build plan marker"))
    @world.areas["reach"].replace_rules({})
    assert_match(/You plan Boundary Marker/, act(a, "build plan marker"))
  end

  def test_a_prohibition_laid_down_later_holds_projects_and_claims
    cboot
    a = builder("Alice", "reach:north_lot", timber: 20, stone: 2)
    b = builder("Bob", "reach:north_lot")
    hut = raise!(a, "shelter", "north")
    p = @cs.plan!(a, bp("shelter"), a.room, dir: "east")
    q = @cs.plan!(a, bp("shelter"), a.room, dir: "west")
    @cs.start!(a, p)
    @cs.contribute!(a, p)
    u = @cs.plan_upgrade!(a, hut, bp("reinforced_shelter"))
    room("reach:north_lot").set_flag("no_construction")
    refused(/Building isn't allowed at The North Lot/) { @cs.start!(a, q) }
    refused(/Building isn't allowed at The North Lot/) { @cs.start!(a, u) }
    labour(a, p)
    assert_equal ["active", "Building isn't allowed at The North Lot", 4], [p["status"], p["blocked"], held(p)]
    # on a property too
    plotroom = room("estates:plot")
    @ps.grant!("test", @ps.estate("empty_plot"), { "c:#{a.id}" => 100 })
    plotroom.set_flag("no_construction")
    @world.move_actor(a, plotroom)
    assert_match(/isn't allowed/, act(a, "build plan shelter north"))
    # and an abandoned structure there can't be claimed
    hut["abandoned_at"] = @cs.now - (86_400 * 30)
    refused(/Building isn't allowed/) { @cs.claim!(b, hut) }
    room("reach:north_lot").clear_flag("no_construction")
    assert @cs.claim!(b, hut)
  end

  # -- 5. warfare ------------------------------------------------------------------------------------

  def front!
    cboot
    pack("frontworks", 'construction_zone :front_works, name: "The Front", areas: %w[front], wilderness: true, barriers: true, categories: %w[defensive]')
    crestart(CPACKS + ["frontworks"])
    a, b = league_vs_compact!
    f("valecompact")["members"][b.id]["rank"] = @ws.leader_rank(f("valecompact"))["id"]
    give(b, "reach:hammer")
    @world.move_actor(b, room("front:ford"))
    give(b, TIMBER, 40)
    give(b, FITTINGS, 12)
    @ws.add_supplies!(f("valecompact"), "rations", 100, why: "test")
    [a, b]
  end

  def both(s) = [[s["durability"], s["max"]], @ws.objective_state(s["objective"]).values_at("durability", "max")]
  def agree!(s, why = nil) = both(s).then { |mine, theirs| assert_equal(mine, theirs, why || "the structure and its objective agree") }

  def test_fortifying_and_reinforcing_raise_one_maximum
    _, b = front!
    s = raise!(b, "palisade", "north", owner: "faction")
    oid = s["objective"]
    assert_equal 200, @ws.objective_def(oid)["durability"], "the objective's design is the structure's"
    agree!(s)
    assert_match(/fortif/i, act(b, "war fortify palisade"))
    assert_equal 220, @ws.objective_state(oid)["max"]
    @cs.tick!
    assert_equal [220, 220], [s["durability"], s["max"]], "the structure follows `war fortify`"
    agree!(s)
    assert_equal 240, @cs.reinforce!(b, s)
    agree!(s, "and the objective follows `build reinforce`")
    assert_equal 200, @ws.objective_def(oid)["durability"], "its design is unchanged: each limit is measured from it"
    3.times { @cs.reinforce!(b, s) }
    assert_equal 300, s["max"]
    refused(/as strong as it can be made/) { @cs.reinforce!(b, s) }
    5.times { act(b, "war fortify palisade") }
    @cs.tick!
    assert_equal 400, s["max"], "`war fortify` goes on to its own limit, twice the design"
    agree!(s)
    assert_match(/as strong as it can be made/, act(b, "war fortify palisade"))
    # damage and repair from either side keep them together
    @cs.damage!(s, 90, type: "physical")
    agree!(s)
    @cs.repair!(b, s)
    agree!(s)
    give(b, "front:timber", 2)
    act(b, "war repair palisade")
    agree!(s)
    assert_operator s["durability"], :>, 310
  end

  def test_an_upgrade_in_wartime_keeps_the_objective_in_its_war_as_it_was
    a, b = front!
    s = raise!(b, "timber_gate", "north", owner: "faction")
    oid = s["objective"]
    @cs.reinforce!(b, s)
    act(a, "war declare vale compact")
    advance(4 * 60)
    w = @ws.live_wars.first
    assert_includes w["objectives"], oid
    order = w["objectives"].dup
    os = @ws.objective_state(oid)
    os.merge!("progress" => 0.4, "capturer" => "ashford", "state" => "capturing", "cooldown_until" => 123, "held_since" => 77)
    removed = []
    @engine.events.subscribe(:war_structure_registered, owner: :test) { |e| removed << e[:objective] }
    finish!(b, @cs.plan_upgrade!(b, s, bp("reinforced_gate")))
    assert_equal "reinforced_gate", s["blueprint"]
    assert_equal order, w["objectives"], "still in its war, in its place"
    assert_empty removed, "updated, not registered again"
    os = @ws.objective_state(oid)
    assert_equal [0.4, "ashford", "capturing", 123, 77, "valecompact"], os.values_at("progress", "capturer", "state", "cooldown_until", "held_since", "owner")
    assert_equal [300, "Reinforced Gate"], [@ws.objective_def(oid)["durability"], @ws.objective_def(oid).name]
    assert_equal [315, 315], [s["max"], os["max"]], "what reinforcement added carries over"
    agree!(s)
    # renamed and reinforced in wartime: the same
    @cs.rename_structure!(b, s, "The River Gate")
    @cs.reinforce!(b, s)
    assert_equal [order, "The River Gate", "ashford"], [w["objectives"], @ws.objective_def(oid).name, @ws.objective_state(oid)["capturer"]]
    # a holder other than its owner stays the holder
    os["owner"] = "ashford"
    @cs.rename_structure!(b, s, "The Old Gate")
    assert_equal "ashford", @ws.objective_state(oid)["owner"]
  end

  def test_breach_capture_recovery_and_rebuilding_agree
    a, b = front!
    s = raise!(b, "timber_gate", "north", owner: "faction")
    oid = s["objective"]
    act(a, "war declare vale compact")
    advance(4 * 60)
    w = @ws.live_wars.first
    d = @ws.objective_def(oid)
    @world.move_actor(a, room("front:north_road"))
    @ws.damage_objective!(d, 60, by: a, how: "siege")
    agree!(s, "siege damage")
    assert_equal 90, s["durability"]
    @ws.damage_objective!(d, 1000, by: a, how: "siege")
    agree!(s, "a breach")
    assert_equal [0, 143, 90.0], [s["durability"], s["max"], s["quality"]], "a ruin's quality falls, and the one maximum with it"
    assert_equal ["ruined", "disabled"], [s["state"], @ws.objective_state(oid)["state"]]
    # the warfare system puts a breached gate back at a quarter after its time: the structure stands again with it
    @ws.objective_state(oid)["recover_until"] = @ws.now - 1
    advance(10)
    assert_equal [[36, 143], [36, 143]], both(s)
    assert_equal ["damaged", "controlled"], [s["state"], @ws.objective_state(oid)["state"]]
    # ruined again, then rebuilt through construction: the objective is whole and in play again
    @ws.damage_objective!(d, 1000, by: a, how: "siege")
    @ws.objective_state(oid).delete("recover_until")
    finish!(b, @cs.plan_rebuild!(b, s))
    assert_equal [[135, 135], [135, 135]], both(s), "a ruin rebuilt is a little less than it was, on both sides"
    assert_equal ["standing", "controlled"], [s["state"], @ws.objective_state(oid)["state"]]
    assert_includes w["objectives"], oid
    # taken: warfare leaves a captured objective at a quarter or more, and the structure agrees
    @ws.damage_objective!(d, 1000, by: a, how: "siege")
    @world.move_actor(a, room("front:ford"))
    assert_equal 0, s["durability"]
    @ws.capture!(w, d, @ws.objective_state(oid), "attackers", "ashford", [a])
    agree!(s, "after a capture")
    assert_equal [32, "damaged"], [s["durability"], s["state"]], "a quarter, as the warfare system leaves what is taken"
    assert_equal "faction:valecompact", s["owner"]
  end

  def test_a_structure_that_falls_outside_a_war_disables_its_objective
    _, b = front!
    s = raise!(b, "palisade", "north", owner: "faction")
    oid = s["objective"]
    @cs.damage!(s, 10_000, type: "weather", source: "decay")
    assert_equal ["ruined", "disabled", 0], [s["state"], @ws.objective_state(oid)["state"], @ws.objective_state(oid)["durability"]]
    admin = player("Zed", "front:ford", role: "admin")
    @cs.admin_set_durability!(admin, s, 80)
    assert_equal ["damaged", "controlled"], [s["state"], @ws.objective_state(oid)["state"]]
    agree!(s)
  end

  def test_what_warfare_changed_survives_a_restart
    _, b = front!
    s = raise!(b, "palisade", "north", owner: "faction")
    oid = s["objective"]
    @cs.tick!
    # (a change to the objective that told nobody: a script's, say)
    @ws.objective_state(oid).merge!("max" => 220, "durability" => 220)
    assert_equal [200, 220], [s["max"], @ws.objective_state(oid)["max"]], "not yet seen by the structure"
    sid = s["id"]
    crestart(CPACKS + ["frontworks"])
    s = st(sid)
    assert_equal [[220, 220], [220, 220]], both(s), "the fortification is kept, not overwritten"
    # and what construction changed last is kept too
    s["durability"] = 150
    crestart(CPACKS + ["frontworks"])
    assert_equal [[150, 220], [150, 220]], both(st(sid))
  end

  def test_a_new_owner_holds_the_objective_unless_someone_took_it
    _, b = front!
    s = raise!(b, "palisade", "north", owner: "faction")
    oid = s["objective"]
    admin = player("Zed", "front:ford", role: "admin")
    @cs.admin_owner!(admin, s, "faction:ashford")
    assert_equal %w[ashford ashford], [@ws.objective_def(oid)["owner"], @ws.objective_state(oid)["owner"]]
    @ws.objective_state(oid)["owner"] = "valecompact" # (taken in a war)
    @cs.admin_owner!(admin, s, "faction:valecompact")
    @cs.admin_owner!(admin, s, "faction:ashford")
    assert_equal "ashford", @ws.objective_def(oid)["owner"]
    agree!(s)
  end
end
