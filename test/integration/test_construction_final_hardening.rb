# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../construction_support"

# Construction final hardening (1.0.0): the territory is asked again for
# upgrades and rebuilding; the world's prohibition holds at both ends
# inside one property or structure, and for projects staff force; a
# takeover that fails changes nothing; fortifying and reinforcing never
# overwrite each other, in either order.
class TestConstructionFinalHardening < Minitest::Test
  include ConstructionSupport

  LANDLORD = <<~RUBY
    territory_type :reach_land, name: "Chartered Land", level: 1, claimable: false, controllers: %w[faction],
                                policies: { construction: { default: :deny, allow: %w[members permit] } }
    territory :the_reach, type: :reach_land, name: "The Reach", areas: %w[reach estates], controller: "faction:ashford"
  RUBY
  FRONT = 'construction_zone :front_works, name: "The Front", areas: %w[front], wilderness: true, barriers: true, categories: %w[defensive]'

  def held(p) = @engine.economy.vault.items(@cs.vault_ref(p)).sum { |i| YamiMUD::Gear::ItemData.qty(i) }
  def refused(pattern, &blk) = assert_match(pattern, assert_raises(YamiMUD::ValidationError, &blk).message)
  def reach_land = @ts.holding("the_reach")
  def permit!(c) = @ts.grant_permit!("test", reach_land, c, "construction", force: true)
  def snapshot(p) = YamiMUD::Gear.deep_copy(p)

  def unpermit!(c)
    reach_land.st["permits"].delete(c.id)
    @ts.dirty!(reach_land)
  end

  # -- 1. upgrades and rebuilding ------------------------------------------------------------------

  def test_the_territory_is_asked_again_for_upgrades
    cboot
    pack("landlord", LANDLORD)
    crestart(CPACKS + ["landlord"])
    a = builder("Alice", "reach:north_lot", timber: 40, fittings: 8)
    permit!(a)
    s = raise!(a, "shelter", "north")
    assert @cs.can?(a, s, "build"), "it is hers"
    unpermit!(a)
    refused(/does not allow building/) { @cs.plan_upgrade!(a, s, bp("reinforced_shelter")) }
    assert_match(/does not allow building/, act(a, "build upgrade"))
    assert_empty @cs.live_projects
    permit!(a)
    p = @cs.plan_upgrade!(a, s, bp("reinforced_shelter"))
    unpermit!(a)
    refused(/does not allow building/) { @cs.start!(a, p) }
    assert_equal "planned", p["status"]
    permit!(a)
    @cs.start!(a, p)
    @cs.contribute!(a, p)
    unpermit!(a)
    labour(a, p)
    assert_equal ["active", "shelter", 6], [p["status"], s["blueprint"], held(p)]
    assert_match(/does not allow building/, p["blocked"])
    refused(/does not allow building/) { @cs.take_over!(a, p) }
    permit!(a)
    elapse(61)
    assert_equal ["completed", "reinforced_shelter", 0], [p["status"], s["blueprint"], held(p)]
  end

  def test_the_territory_is_asked_again_for_rebuilding_and_on_properties
    cboot
    pack("landlord", LANDLORD)
    crestart(CPACKS + ["landlord"])
    a = builder("Alice", "reach:north_lot", timber: 40)
    permit!(a)
    s = raise!(a, "shelter", "north")
    @cs.damage!(s, 10_000)
    unpermit!(a)
    refused(/does not allow building/) { @cs.plan_rebuild!(a, s) }
    permit!(a)
    p = @cs.plan_rebuild!(a, s)
    @cs.start!(a, p)
    @cs.contribute!(a, p)
    unpermit!(a)
    labour(a, p)
    assert_equal ["active", "ruined", 2], [p["status"], s["state"], held(p)]
    assert_match(/does not allow building/, p["blocked"])
    permit!(a)
    elapse(61)
    assert_equal ["completed", "standing"], [p["status"], s["state"]]
    # a structure on her own property: owning it doesn't excuse her the territory either
    plot = @ps.estate("empty_plot")
    @ps.grant!("test", plot, { "c:#{a.id}" => 100 })
    @world.move_actor(a, room("estates:plot"))
    hut = raise!(a, "shelter", "north")
    assert @cs.can?(a, hut, "build")
    unpermit!(a)
    refused(/does not allow building/) { @cs.plan_upgrade!(a, hut, bp("reinforced_shelter")) }
    permit!(a)
    q = @cs.plan_upgrade!(a, hut, bp("reinforced_shelter"))
    @cs.start!(a, q)
    unpermit!(a)
    give(a, FITTINGS, 4)
    @cs.contribute!(a, q)
    labour(a, q)
    assert_equal ["active", "shelter"], [q["status"], hut["blueprint"]]
    assert_match(/does not allow building/, q["blocked"])
  end

  # -- 2. the world's prohibition -------------------------------------------------------------------

  def test_inside_one_property_or_structure_both_ends_still_answer_to_the_world
    cboot
    a = builder("Alice", "estates:cottage", timber: 60, stone: 20, fittings: 12)
    give_coins(a, 100)
    rose = @ps.estate("rose_cottage")
    @ps.grant!("test", rose, { "c:#{a.id}" => 100 })
    loft = room("estates:cottage_loft")
    # a barrier between two rooms of her own property
    loft.set_flag("no_construction")
    refused(/Building isn't allowed at .*Loft/i) { @cs.plan!(a, bp("palisade"), a.room, dir: "up") }
    # a link between them
    refused(/Building isn't allowed at .*Loft/i) { @cs.plan!(a, bp("footbridge"), a.room, dir: "east", target: loft) }
    loft.clear_flag("no_construction")
    assert @cs.plan!(a, bp("palisade"), a.room, dir: "up"), "without the prohibition, her own property is hers to divide"
    @cs.cancel!(a, @cs.live_projects.first)
    # inside one structure on open land
    @world.move_actor(a, room("reach:north_lot"))
    s = raise!(a, "cottage", "north")
    hall = room(s["room_keys"]["hall"])
    kitchen = room(s["room_keys"]["kitchen"])
    @world.move_actor(a, hall)
    pack("inner", <<~RUBY)
      construction_blueprint :screen, name: "Screen", category: :residential, kind: :barrier, materials: { "reach:timber" => 1 }
      construction_blueprint :hatch, name: "Hatch", category: :residential, kind: :link, materials: { "reach:timber" => 1 }, size: 3
    RUBY
    crestart(CPACKS + ["inner"])
    a = reload_player("Alice", hall.id)
    s = @cs.structures.first
    hall = room(s["room_keys"]["hall"])
    kitchen = room(s["room_keys"]["kitchen"])
    loft = room(s["room_keys"]["loft"])
    kitchen.set_flag("no_construction")
    refused(/Building isn't allowed at A Cottage Kitchen/) { @cs.plan!(a, bp("screen"), hall, dir: "north") }
    kitchen.clear_flag("no_construction")
    p = @cs.plan!(a, bp("screen"), hall, dir: "north")
    @cs.start!(a, p)
    kitchen.set_flag("no_construction")
    @cs.contribute!(a, p)
    assert_equal ["active", "Building isn't allowed at A Cottage Kitchen", 1], [p["status"], p["blocked"], held(p)], "nor when it completes"
    @cs.cancel!(a, p)
    # a link between two of its own rooms (the loft lies up and south of the kitchen: no straight way, but the world is asked first)
    loft.set_flag("no_construction")
    kitchen.clear_flag("no_construction")
    refused(/Building isn't allowed at A Cottage Loft/) { @cs.plan!(a, bp("hatch"), kitchen, dir: "west", target: loft) }
    loft.clear_flag("no_construction")
    refused(/doesn't lie west/) { @cs.plan!(a, bp("hatch"), kitchen, dir: "west", target: loft) }
  end

  def test_a_forced_completion_answers_to_the_world_and_to_what_is_possible
    cboot
    a = builder("Alice", "reach:north_lot", timber: 60, fittings: 10)
    admin = player("Zed", "reach:north_lot", role: "admin")
    lot = room("reach:north_lot")
    # the site is forbidden: staff can't force it through
    p = @cs.plan!(a, bp("shelter"), lot, dir: "north")
    lot.set_flag("no_construction")
    assert_match(/held up: Building isn't allowed at The North Lot/, act(admin, "buildadmin complete #{p['id']}"))
    assert_equal ["active", true], [p["status"], p["forced"]]
    assert_empty @cs.structures
    assert_nil lot.exits["north"]
    lot.clear_flag("no_construction")
    elapse(61)
    assert_equal "completed", p["status"], "once the world allows it, the forced project goes through"
    s = st(p["result"])
    # the far end of a link is forbidden
    @world.move_actor(a, room("reach:east_lot"))
    q = @cs.plan!(a, bp("footbridge"), a.room, dir: "east", target: "reach:far_bank")
    room("reach:far_bank").set_flag("no_construction")
    @cs.admin_complete!(admin, q)
    assert_equal ["active", "Building isn't allowed at The Far Bank"], [q["status"], q["blocked"]]
    assert_nil room("reach:east_lot").exits["east"]
    room("reach:far_bank").clear_flag("no_construction")
    # an upgrade of what has fallen into ruin, and a rebuilding of what stands again
    @world.move_actor(a, lot)
    u = @cs.plan_upgrade!(a, s, bp("reinforced_shelter"))
    @cs.damage!(s, 10_000)
    @cs.admin_complete!(admin, u)
    assert_equal ["active", "shelter"], [u["status"], s["blueprint"]]
    assert_match(/in ruins: rebuild it first/, u["blocked"])
    @cs.cancel!(nil, u)
    r = @cs.plan_rebuild!(a, s)
    @cs.admin_set_durability!(admin, s, 60)
    @cs.admin_complete!(admin, r)
    assert_equal ["active", 60], [r["status"], s["durability"]]
    assert_match(/stands again/, r["blocked"])
    @cs.cancel!(nil, r)
    # geometry holds for a forced project too
    w = @cs.plan!(a, bp("shelter"), lot, dir: "east")
    @world.link(lot, "east", room("reach:landing"))
    @cs.admin_complete!(admin, w)
    assert_equal ["active", "the way east is taken"], [w["status"], w["blocked"]]
    # what staff's force does excuse: the planner's own authority
    @world.unlink(lot, "east")
    lot.set_flag("x_unused")
    leave!(a)
    elapse(61)
    assert_equal "completed", w["status"]
  end

  # -- 3. takeover ---------------------------------------------------------------------------------

  def test_a_takeover_that_fails_changes_nothing
    cboot
    pack("picky", <<~RUBY)
      $picky = true
      construction_requirement(:picky) { |c, blueprint, site, api| $picky ? nil : "The surveyor has not been." }
    RUBY
    crestart(CPACKS + ["picky"])
    a = builder("Alice", "reach:north_lot", timber: 20)
    b = builder("Bob", "reach:north_lot", timber: 5)
    p = @cs.plan!(a, bp("shelter"), a.room, dir: "north")
    @cs.start!(a, p)
    @cs.contribute!(a, p)
    # the lot becomes a property, and hers: she could take the project on as the land is now...
    pack("estate", 'property :north_estate, type: :land, name: "The North Estate", rooms: %w[reach:north_lot]')
    crestart(CPACKS + %w[picky estate])
    a = reload_player("Alice", "reach:north_lot")
    b = reload_player("Bob", "reach:north_lot")
    p = pj(p["id"])
    @ps.grant!("test", @ps.estate("north_estate"), { "c:#{a.id}" => 100 })
    labour(a, p)
    assert_match(/has changed \(place\)/, p["blocked"])
    # ...but a later check fails: nothing of it may have been written
    $picky = false
    before = snapshot(p)
    audit = @cs.audit_log(500).size
    e = assert_raises(YamiMUD::ValidationError) { @cs.take_over!(a, p) }
    assert_match(/The surveyor has not been/, e.message)
    assert_equal before, p, "the project is exactly as it was"
    assert_equal ["wilderness", "c:#{a.id}", nil, a.id], [p["place"], p["owner"], p["property"], p.dig("by", "id")]
    assert_equal [4, audit], [held(p), @cs.audit_log(500).size]
    assert_equal [p["id"]], @cs.projects_at("reach:north_lot").map { |x| x["id"] }, "its reservation stands"
    $picky = true
    refused(/already planned|is taken|being built/i) { @cs.plan!(a, bp("shelter"), a.room, dir: "north") }
    # and when everything passes, all of it is written together
    @cs.take_over!(a, p)
    assert_equal ["completed", "property", "property:north_estate", "north_estate", a.id], [p["status"], p["place"], p["owner"], p["property"], p.dig("by", "id")]
    assert_equal 0, held(p)
  end

  def test_a_failed_takeover_of_an_upgrade_changes_nothing
    cboot
    a = builder("Alice", "reach:north_lot", timber: 40, fittings: 8)
    b = builder("Bob", "reach:north_lot", timber: 5)
    s = raise!(a, "shelter", "north")
    p = @cs.plan_upgrade!(a, s, bp("reinforced_shelter"))
    @cs.start!(a, p)
    @cs.contribute!(a, p)
    @cs.transfer!(a, s, "c:#{b.id}")
    @cs.set_role!(b, s, a, "co_owner")
    @cs.damage!(s, 10_000)
    labour(a, p)
    before = snapshot(p)
    refused(/in ruins/) { @cs.take_over!(a, p) }
    assert_equal before, p
    assert_equal ["c:#{a.id}", a.id, 6], [p["owner"], p.dig("by", "id"), held(p)], "its owner on record is not half changed"
    refused(/isn't your project/) { @cs.take_over!(b, p) }
    assert_equal before, p
    # revalidation itself writes nothing, pass or fail
    @cs.admin_set_durability!(player("Zed", "reach:north_lot", role: "admin"), s, 80)
    changes = @cs.revalidate!(p, a, adopt: true)
    assert_equal({ "owner" => "c:#{b.id}" }, changes.compact)
    assert_equal before, p, "it says what would change, and changes nothing"
  end

  def test_revalidation_writes_only_once_everything_has_passed
    cboot
    pack("chartered", 'construction_blueprint :lodge, name: "Lodge", category: :residential, kind: :building, materials: { "reach:timber" => 2 }, work: 3, requires: { flag: "chartered" }, rooms: [{ key: "hall", name: "A Lodge" }], entrance: "hall"')
    crestart(CPACKS + ["chartered"])
    a = builder("Alice", "reach:north_lot", timber: 20)
    a.set_flag("chartered")
    p = @cs.plan!(a, bp("lodge"), a.room, dir: "north")
    @cs.start!(a, p)
    @cs.contribute!(a, p)
    pack("estate", 'property :north_estate, type: :land, name: "The North Estate", rooms: %w[reach:north_lot]')
    crestart(CPACKS + %w[chartered estate])
    a = reload_player("Alice", "reach:north_lot")
    p = pj(p["id"])
    @ps.grant!("test", @ps.estate("north_estate"), { "c:#{a.id}" => 100 })
    # the land passes for her as it is now; the last check of all (what the blueprint asks of her) does not
    labour(a, p)
    assert_match(/has changed \(place\)/, p["blocked"])
    a.clear_flag("chartered")
    before = snapshot(p)
    refused(/doesn't meet what Lodge asks/) { @cs.take_over!(a, p) }
    assert_equal before, p, "the checks that passed first wrote nothing"
    assert_equal ["wilderness", nil, 2], [p["place"], p["property"], held(p)]
    a.set_flag("chartered")
    @cs.take_over!(a, p)
    assert_equal ["property", "north_estate"], [p["place"], p["property"]]
    assert_equal "completed", p["status"]
    # what a passing revalidation finds is written when the project starts, and when it completes
    q = @cs.plan!(a, bp("shelter"), a.room, dir: "east")
    zone = q["zone"]
    q["zone"] = "stale"
    @cs.start!(a, q)
    assert_equal zone, q["zone"]
    q["zone"] = "stale"
    give(a, TIMBER, 4)
    @cs.contribute!(a, q)
    labour(a, q)
    assert_equal ["completed", zone], [q["status"], q["zone"]]
  end

  # -- 4. warfare ------------------------------------------------------------------------------------

  def front!
    cboot
    pack("frontworks", FRONT)
    crestart(CPACKS + ["frontworks"])
    _, b = league_vs_compact!
    f("valecompact")["members"][b.id]["rank"] = @ws.leader_rank(f("valecompact"))["id"]
    give(b, "reach:hammer")
    @world.move_actor(b, room("front:ford"))
    give(b, TIMBER, 40)
    @ws.add_supplies!(f("valecompact"), "rations", 100, why: "test")
    b
  end

  def both(s) = [[s["durability"], s["max"]], @ws.objective_state(s["objective"]).values_at("durability", "max")]

  def test_fortifying_reaches_the_structure_at_once
    b = front!
    s = raise!(b, "palisade", "north", owner: "faction")
    heard = []
    @engine.events.subscribe(:war_objective_fortified, owner: :test) { |e| heard << [e[:objective], e[:max], e[:amount]] }
    act(b, "war fortify palisade")
    assert_equal [[s["objective"], 220, 20]], heard
    assert_equal [[220, 220], [220, 220]], both(s), "no tick has run"
    assert_equal 240, @cs.reinforce!(b, s)
    act(b, "war fortify palisade")
    assert_equal 280, @cs.reinforce!(b, s)
    assert_equal [[280, 280], [280, 280]], both(s), "two fortifications and two reinforcements, all kept"
  end

  def test_neither_side_overwrites_the_other_whichever_comes_first
    b = front!
    s = raise!(b, "palisade", "north", owner: "faction")
    oid = s["objective"]
    # as if the fortification's news never arrived (a handler failed, a script changed the objective)
    @engine.events.unsubscribe_owner(:construction)
    act(b, "war fortify palisade")
    assert_equal [200, 220], [s["max"], @ws.objective_state(oid)["max"]]
    assert_equal 240, @cs.reinforce!(b, s), "the reinforcement is added to the fortification, not written over it"
    assert_equal [[240, 240], [240, 240]], both(s)
    act(b, "war fortify palisade")
    @cs.damage!(s, 30, type: "physical")
    assert_equal [[230, 260], [230, 260]], both(s), "damage on one side, a fortification on the other"
    act(b, "war fortify palisade")
    give(b, "front:timber", 2)
    act(b, "war repair palisade")
    @cs.repair!(b, s)
    assert_equal [[280, 280], [280, 280]], both(s), "a war repair, then a build repair"
    act(b, "war fortify palisade")
    @cs.rename_structure!(b, s, "The Long Wall")
    assert_equal [[300, 300], [300, 300]], both(s), "a renaming keeps it too"
    # an upgrade keeps what both added
    @engine.construction.send(:subscribe!)
    gate = raise!(b.tap { |x| give(x, FITTINGS, 12) }, "timber_gate", "east", owner: "faction")
    @engine.events.unsubscribe_owner(:construction)
    act(b, "war fortify timber")
    finish!(b, @cs.plan_upgrade!(b, gate, bp("reinforced_gate")))
    assert_equal [[315, 315], [315, 315]], both(gate), "150 + 15 fortified, then a design of 300"
    @engine.construction.send(:subscribe!)
  end

  def test_a_ruin_made_outside_war_tells_its_objective_its_final_maximum
    b = front!
    s = raise!(b, "palisade", "north", owner: "faction")
    oid = s["objective"]
    assert_equal 220, @cs.reinforce!(b, s)
    @cs.damage!(s, 10_000, type: "physical", source: "storm")
    low = s["max"]
    assert_equal "ruined", s["state"]
    assert_operator low, :<, 220, "a ruin's quality, and so its maximum, fell"
    assert_equal [[0, low], [0, low]], both(s), "the objective has the ruin's maximum, at once"
    assert_equal [0, low], s["synced"]
    assert_equal "disabled", @ws.objective_state(oid)["state"]
    # the ticks of either system don't bring the old maximum back
    elapse(120)
    @ws.tick!
    elapse(120)
    assert_equal [[0, low], [0, low]], both(s)
    # nor does a restart
    crestart(CPACKS + ["frontworks"])
    s = st(s["id"])
    elapse(120)
    assert_equal [[0, low], [0, low]], both(s)
    # nor rebuilding
    b = reload_player("Bob", "front:ford")
    give(b, TIMBER, 40)
    finish!(b, @cs.plan_rebuild!(b, s))
    assert_equal "standing", s["state"]
    assert_equal [[low, low], [low, low]], both(s), "it stands again at the maximum the ruin left it"
    elapse(120)
    assert_equal [[low, low], [low, low]], both(s)
  end
end
