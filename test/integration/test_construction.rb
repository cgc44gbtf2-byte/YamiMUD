# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../construction_support"

# Player construction (1.0.0): projects from plan to completion, materials
# and money in escrow, shared work, the rooms and exits a structure makes,
# access, upgrades, repair and taking down, functions and utilities,
# upkeep and abandonment.
class TestConstruction < Minitest::Test
  include ConstructionSupport

  # -- lifecycle -----------------------------------------------------------------------------------

  def test_a_project_goes_from_plan_to_structure
    cboot
    a = builder("Alice", "reach:north_lot", timber: 6)
    out = act(a, "build plan shelter north")
    assert_match(/You plan Basic Shelter to the north \(project (p\d+)\)/, out)
    p = @cs.live_projects.first
    assert_equal "planned", p["status"]
    assert_equal 6, count_of(a, TIMBER), "planning costs nothing"
    assert_match(/hasn't been started/, act(a, "build contribute"))
    assert_match(/Work on Basic Shelter begins/, act(a, "build start"))
    assert_match(/aren't all in yet/, act(a, "build work"))
    assert_match(/You give 4 x a length of timber/, act(a, "build contribute"))
    assert_equal 2, count_of(a, TIMBER)
    assert_match(/Progress: 50%/, act(a, "build status"))
    assert_match(/67% built/, act(a, "build work"))
    assert_match(/catch your breath/, act(a, "build work"))
    @t += 7
    act(a, "build work")
    @t += 7
    assert_match(/Basic Shelter is complete/, act(a, "build work"))
    assert_equal "completed", p["status"]
    s = st(p["result"])
    assert_equal ["c:#{a.id}", "standing", 80, 80], [s["owner"], s["state"], s["durability"], s["max"]]
    r = room(s["rooms"].first)
    assert_equal "A Shelter", r.name
    assert_equal r.id, room("reach:north_lot").exits["north"].to
    assert_equal "reach:north_lot", r.exits["south"].to
    assert_equal [1, 2, 0], r.coords, "it takes its place on the map"
    assert_empty @engine.economy.vault.items(@cs.vault_ref(p)), "its materials are used up"
    act(a, "north")
    assert_equal r, a.room
    assert_match(/Basic Shelter/, act(a, "structures"))
    assert_equal %w[project_planned project_started project_completed], @cs.audit_log(10).map { |e| e["event"] }.reverse
  end

  def test_stages_run_in_order_with_money_time_and_work
    cboot
    a = builder("Alice", "reach:north_lot", timber: 20, stone: 10, fittings: 6)
    give_coins(a, 100)
    heard = []
    %i[construction_stage_completed construction_completed].each { |n| @engine.events.subscribe(n, owner: :test) { |e| heard << [n, e[:stage]].compact } }
    p = @cs.plan!(a, bp("cottage"), a.room, dir: "north")
    @cs.start!(a, p)
    assert_equal "planning", @cs.current_stage(p)["id"]
    assert_match(/This stage needs no a length of timber|needs no/, act(a, "build contribute timber"))
    before = coins(a)
    act(a, "build contribute money")
    assert_equal before - 10, coins(a)
    assert_equal "foundation", @cs.current_stage(p)["id"], "a stage with only a cost completes when it is paid"
    assert_match(/2 x a block of stone/, act(a, "build contribute stone 2"))
    assert_equal({ STONE => 4 }, @cs.stage_needs(@cs.current_stage(p)))
    act(a, "build contribute stone 99")
    assert_equal 4, count_of(a, STONE), "never more than the stage needs"
    labour(a, p)
    assert_equal "framework", @cs.current_stage(p)["id"]
    act(a, "build contribute")
    labour(a, p)
    act(a, "build contribute")
    labour(a, p)
    assert_equal "interior", @cs.current_stage(p)["id"]
    act(a, "build contribute")
    s = @cs.current_stage(p)
    assert s["ready_at"], "its time starts when everything else is in"
    assert_in_delta 120, @cs.eta_of(p), 1
    elapse(60)
    assert_equal "interior", @cs.current_stage(p)["id"]
    elapse(70)
    assert_equal "completion", @cs.current_stage(p)["id"], "the tick completes a timed stage"
    act(a, "build contribute")
    assert_equal "completed", p["status"]
    assert_equal({ cur => 15 }, p["spent"])
    assert_equal 6, heard.count { |n, _| n == :construction_stage_completed }
    assert_equal [[:construction_completed]], heard.last(1)
    s = st(p["result"])
    assert_equal 3, s["rooms"].size
    hall = room(s["room_keys"]["hall"])
    assert_equal s["room_keys"]["kitchen"], hall.exits["north"].to
    assert_equal s["room_keys"]["loft"], hall.exits["up"].to
    assert_equal hall.id, room(s["room_keys"]["loft"]).exits["down"].to
    assert hall.exits["south"].door?, "its front door"
    assert_equal 1, room(s["room_keys"]["kitchen"]).items.count { |i| i.proto_id == "reach:hearth" && i.flag?("no_take") }, "its fixture"
  end

  def test_an_instant_blueprint_completes_when_it_is_supplied
    cboot
    pack("instant", <<~RUBY)
      construction_blueprint :marker, name: "Boundary Marker", category: :infrastructure, kind: :fixture, materials: { "reach:stone" => 1 }
      configure_construction_zone :lots, categories: %w[residential agricultural infrastructure]
    RUBY
    crestart(CPACKS + ["instant"])
    a = builder("Alice", "reach:north_lot", stone: 1)
    p = @cs.plan!(a, bp("marker"), a.room)
    @cs.start!(a, p)
    assert_equal "active", p["status"]
    @cs.contribute!(a, p)
    assert_equal "completed", p["status"], "no work and no time: done when its materials are in"
    assert_equal [p["result"]], @cs.structures_on(a.room).map { |s| s["id"] }
  end

  def test_cancelling_gives_back_what_the_unfinished_stage_holds
    cboot
    a = builder("Alice", "reach:north_lot", timber: 20, stone: 10)
    b = builder("Bob", "reach:north_lot", stone: 3)
    give_coins(a, 50)
    p = @cs.plan!(a, bp("cottage"), a.room, dir: "north")
    @cs.start!(a, p)
    @cs.contribute!(a, p)
    @cs.add_contributor!(a, p, b)
    @cs.contribute!(b, p, proto: STONE, qty: 3)
    @cs.contribute!(a, p, proto: STONE, qty: 2)
    assert_equal [0, 8, coins(a)], [count_of(b, STONE), count_of(a, STONE), coins(a)]
    money = coins(a)
    leave!(b)
    assert_match(/is cancelled/, act(a, "build cancel"))
    assert_equal "cancelled", p["status"]
    assert_equal 10, count_of(a, STONE), "hers come back to her hand"
    assert_equal money, coins(a), "the finished stage's money is spent"
    assert_empty @cs.live_projects
    assert_nil room("reach:north_lot").exits["north"]
    b = back!("Bob", "reach:north_lot")
    assert_match(/waiting for you \('build reclaim'\)/, heard(b))
    assert_equal 0, count_of(b, STONE)
    assert_match(/You take back/, act(b, "build reclaim"))
    assert_equal 3, count_of(b, STONE), "his wait for him"
    assert_match(/Nothing is waiting/, act(b, "build reclaim"))
    # the site is free again
    assert @cs.plan!(a, bp("shelter"), a.room, dir: "north")
  end

  def test_money_of_an_unfinished_stage_is_refunded
    cboot
    pack("costly", <<~RUBY)
      construction_blueprint :folly, name: "Folly", category: :residential, cost: { amount: 40 }, materials: { "reach:stone" => 2 },
                                     rooms: [{ key: "room", name: "A Folly" }]
    RUBY
    crestart(CPACKS + ["costly"])
    a = builder("Alice", "reach:north_lot")
    give_coins(a, 60)
    p = @cs.plan!(a, bp("folly"), a.room, dir: "east")
    @cs.start!(a, p)
    @cs.contribute!(a, p, money: 25)
    assert_equal 35, coins(a)
    @cs.cancel!(a, p)
    assert_equal 60, coins(a)
    assert_equal 0, @engine.economy.ledger.available(@cs.escrow, cur)
  end

  # -- cooperation ---------------------------------------------------------------------------------

  def test_only_those_allowed_contribute_and_everyone_is_credited
    cboot
    a = builder("Alice", "reach:north_lot", timber: 2)
    b = builder("Bob", "reach:north_lot", timber: 5)
    c = builder("Cy", "reach:commons", timber: 5)
    p = @cs.plan!(a, bp("shelter"), a.room, dir: "north")
    @cs.start!(a, p)
    @cs.add_contributor!(a, p, c)
    e = assert_raises(YamiMUD::ValidationError) { @cs.contribute!(c, p) }
    assert_match(/is being built at The North Lot/, e.message, "materials are handed in at the site")
    assert_equal 5, count_of(c, TIMBER)
    assert_match(/isn't yours to contribute to/, act(b, "build contribute"))
    assert_match(/isn't yours to work on/, act(b, "build work"))
    assert_match(/isn't your project/, act(b, "build cancel"))
    assert_match(/Bob may contribute/, act(a, "build allow bob"))
    @cs.contribute!(a, p)
    assert_match(/You give 2 x a length of timber/, act(b, "build contribute"))
    assert_equal 3, count_of(b, TIMBER)
    e = assert_raises(YamiMUD::ValidationError) { @cs.work!(c, p) }
    assert_match(/is being built at The North Lot/, e.message, "and so is the work done")
    d = player("Dee", "reach:north_lot")
    @cs.add_contributor!(a, p, d)
    assert_match(/You need a hammer/, act(d, "build work"), "a stage's tools are needed to work on it")
    assert_equal 0.0, @cs.current_stage(p)["worked"]
    @cs.work!(a, p)
    @cs.work!(b, p)
    assert_match(/isn't your project/, act(b, "build allow cy"))
    @t += 7
    @cs.work!(b, p)
    assert_equal "completed", p["status"]
    assert_equal [1.0, 2.0], [p["contrib"][a.id]["work"], p["contrib"][b.id]["work"]]
    assert_equal({ TIMBER => 2 }, p["contrib"][b.id]["materials"])
    assert_equal "c:#{a.id}", st(p["result"])["owner"], "helping gives no ownership"
  end

  def test_a_public_work_takes_anyones_help
    cboot
    a = builder("Alice", "reach:commons")
    b = builder("Bob", "reach:commons", stone: 6)
    give_coins(b, 20)
    assert_match(/can't be built for Alice/, act(a, "build plan public_well public"))
    assert_match(/don't act for/, act(a, "build plan public_well public for gov:reach"))
    staff!(a)
    assert_match(/You plan Public Well \(project p\d+, for /, act(a, "build plan public_well public for gov:reach"))
    p = @cs.live_projects.first
    assert p["public"]
    act(a, "build start")
    @cs.work!(b, p)
    labour(b, p)
    assert_equal "lining", @cs.current_stage(p)["id"]
    act(b, "build contribute")
    assert_equal "completed", p["status"]
    s = st(p["result"])
    assert_equal ["gov:reach", true], [s["owner"], s["public"]]
    assert_equal 1.0, @cs.facility_level(room("reach:commons"), "water")
    assert_equal 1, room("reach:commons").items.count { |i| i.proto_id == "reach:well_head" }
    # a public work is never abandoned
    elapse(86_400 * 45, step: 86_400)
    refute @cs.abandoned?(s)
    # private building has no place on the commons
    staff!(a, "player")
    give(a, TIMBER, 4)
    assert_match(/not open to private building|isn't zoned/, act(a, "build plan shelter north"))
  end

  def test_hired_workers_and_equipment_do_the_work
    cboot
    a = builder("Alice", "reach:north_lot", timber: 10, stone: 6)
    give(a, "reach:tackle")
    give_coins(a, 100)
    p = @cs.plan!(a, bp("cottage"), a.room, dir: "north")
    @cs.start!(a, p)
    @cs.contribute!(a, p)
    @cs.contribute!(a, p)
    assert_equal "foundation", @cs.current_stage(p)["id"]
    money = coins(a)
    assert_match(/You hire Labourers for Cottage/, act(a, "build hire labourers 1"))
    assert_equal money - 3, coins(a)
    assert_match(/You set Block and tackle to work/, act(a, "build hire tackle"))
    assert_equal 0, count_of(a, "reach:tackle"), "the equipment is held at the site"
    assert_match(/No more block and tackle/, act(a, "build hire tackle"))
    assert_in_delta ((4 + 6 + 4) / 10.0 * 3600) + 120, @cs.eta_of(p), 1, "the work left at 10 an hour, and the timed stage"
    elapse(600)
    assert_in_delta 600 * 10 / 3600.0, @cs.current_stage(p)["worked"], 0.01
    elapse(900)
    assert_equal "framework", @cs.current_stage(p)["id"], "the hired work finished the stage"
    elapse(3600)
    assert_equal ["tackle"], p["workers"].map { |w| w["def"] }, "the labourers' hour is up"
    @cs.cancel!(a, p)
    assert_equal 1, count_of(a, "reach:tackle"), "equipment comes back"
  end

  # -- rooms and exits -----------------------------------------------------------------------------

  def test_expansions_add_floors_and_cellars_within_the_structures_capacity
    cboot
    a = builder("Alice", "reach:north_lot", timber: 60, stone: 30, fittings: 12)
    give_coins(a, 100)
    s = raise!(a, "cottage", "north")
    hall = room(s["room_keys"]["hall"])
    assert_match(/extends a structure/, act(a, "build plan cellar"))
    act(a, "open north")
    act(a, "north")
    assert_equal hall, a.room
    assert_match(/built down of where you stand|is built down/, act(a, "build plan cellar east"))
    p = @cs.plan!(a, bp("cellar"), a.room)
    assert_equal "down", p["dir"]
    finish!(a, p)
    assert_equal 4, s["rooms"].size
    cellar = room(hall.exits["down"].to)
    assert_equal "A Cellar", cellar.name
    assert_equal hall.id, cellar.exits["up"].to
    assert_equal [1, 2, -1], cellar.coords
    assert_equal s["id"], @cs.structure_at(cellar)["id"], "an expansion's rooms are the structure's"
    assert_equal 1, @cs.structures.size
    # the loft is above the hall already: an upper floor goes up from the loft
    assert_match(/already has a way up/, act(a, "build plan upper_floor"))
    act(a, "up")
    finish!(a, @cs.plan!(a, bp("upper_floor"), a.room))
    assert_equal 6, s["rooms"].size
    passage = room(a.room.exits["up"].to)
    assert_equal "An Upper Chamber", room(passage.exits["east"].to).name
    # the cottage holds six rooms and no more
    act(a, "up")
    assert_match(/room for no more than 6 rooms/, act(a, "build plan cellar"))
  end

  def test_owners_name_describe_and_arrange_their_rooms
    cboot
    a = builder("Alice", "reach:north_lot", timber: 40, stone: 10, fittings: 6)
    b = builder("Bob", "reach:north_lot")
    give_coins(a, 50)
    s = raise!(a, "cottage", "north")
    act(a, "open north")
    act(a, "north")
    assert_match(/Done/, act(a, "build name The Long Hall"))
    assert_equal "The Long Hall", a.room.name
    assert_match(/Done/, act(a, "build describe A long room with a table for twelve and a fire at each end."))
    assert_match(/table for twelve/, a.room.description)
    assert_match(/colour codes/, act(a, "build describe {red}A room that shouts in red at everyone who enters."))
    assert_match(/10 to 2000/, act(a, "build describe short"))
    assert_match(/Functions here: study, pantry, bedroom/, act(a, "build function throne"))
    act(a, "build function bedroom")
    assert a.room.flag?("bed")
    act(a, "build function study")
    refute a.room.flag?("bed")
    assert_equal "study", a.room["structure_function"]
    assert_match(/You hang a door/, act(a, "build door north pantry door"))
    assert a.room.exits["north"].door?
    assert room(a.room.exits["north"].to).exits["south"].door?
    assert_match(/already/, act(a, "build door north"))
    act(a, "build undoor north")
    refute a.room.exits["north"].door?
    # a way that leads out of the structure (one a builder made) takes no door of the owner's
    @world.link(a.room, "west", room("reach:landing"))
    assert_match(/That way leads out of Cottage/, act(a, "build door west"))
    refute a.room.exits["west"].door?
    @world.unlink(a.room, "west")
    # the way out is the structure's own; a guest changes nothing
    @cs.invite!(a, s, b)
    @world.move_actor(b, a.room)
    assert_match(/isn't yours to manage/, act(b, "build name Bob's Place"))
    assert_match(/isn't yours to manage/, act(b, "build door north"))
    assert_equal "The Long Hall", a.room.name
    assert s["custom_text"][a.room.id]
  end

  def test_room_texts_can_wait_for_approval_or_be_switched_off
    cboot
    pack("approval", "construction_policy descriptions: :approval")
    crestart(CPACKS + ["approval"])
    a = builder("Alice", "reach:north_lot", timber: 4)
    s = raise!(a, "shelter", "north")
    act(a, "north")
    assert_match(/waits for staff/, act(a, "build name Alice's Rest"))
    assert_equal "A Shelter", a.room.name
    t = @cs.pending_texts.first
    assert_raises(YamiMUD::ValidationError) { @cs.review_text!(a, t["id"], true) }
    admin = player("Zed", "reach:landing", role: "admin")
    assert_match(/Alice.*name/, act(admin, "buildadmin texts"))
    act(admin, "buildadmin approve #{t['id']}")
    assert_equal "Alice's Rest", a.room.name
    assert_empty @cs.pending_texts
    assert s
    pack("approval", "construction_policy descriptions: :off")
    crestart(CPACKS + ["approval"])
    a = reload_player("Alice", a.room.id)
    assert_match(/keep their blueprint's text/, act(a, "build name Something Else"))
  end

  def test_links_join_rooms_that_lie_that_way_and_nothing_else
    cboot
    a = builder("Alice", "reach:east_lot", timber: 20)
    assert_match(/Join it to which room/, act(a, "build plan footbridge east"))
    assert_match(/doesn't lie east of here/, act(a, "build plan footbridge east to north_lot"))
    assert_match(/doesn't lie north of here/, act(a, "build plan footbridge north to far_bank"))
    assert_match(/already has a way west/, act(a, "build plan footbridge west to commons"))
    assert_match(/You plan Footbridge to the east/, act(a, "build plan footbridge east to far_bank"))
    p = @cs.live_projects.first
    finish!(a, p)
    s = st(p["result"])
    assert_equal "reach:far_bank", room("reach:east_lot").exits["east"].to
    assert_equal "reach:east_lot", room("reach:far_bank").exits["west"].to
    assert_empty s["rooms"]
    act(a, "east")
    assert_equal "reach:far_bank", a.room.id
    # the commons is for public works
    @world.move_actor(a, room("reach:commons"))
    assert_match(/not open to private building/, act(a, "build plan footbridge up to north_lot"))
    # and a zone that takes no links takes none
    @world.move_actor(a, room("reach:east_lot"))
    @cs.dismantle!(a, s)
    pack("gap", "configure_construction_zone :far_side, links: false")
    crestart(CPACKS + ["gap"])
    a = reload_player("Alice", "reach:far_bank")
    assert_match(/The Far Bank is not land a footbridge may join/, act(a, "build plan footbridge west to east_lot"))
  end

  # -- access --------------------------------------------------------------------------------------

  def test_a_private_structure_keeps_strangers_out_and_roles_let_them_in
    cboot
    a = builder("Alice", "reach:north_lot", timber: 20, fittings: 4)
    b = builder("Bob", "reach:north_lot")
    c = builder("Cy", "reach:north_lot")
    s = raise!(a, "reinforced_shelter", "north")
    act(a, "open north")
    assert_match(/Reinforced Shelter is private/, act(b, "north"))
    assert_equal "reach:north_lot", b.room.id
    @world.move_actor(b, room(s["rooms"].first)) # a teleport nobody checked
    assert_equal "reach:north_lot", b.room.id, "turned back"
    assert_match(/Bob is a guest/, act(a, "build invite reinforced bob"))
    act(b, "north")
    assert_equal s["rooms"].first, b.room.id
    assert_match(/kept for the tenants/, act(b, "up"))
    assert_match(/isn't yours to manage/, act(b, "build invite reinforced cy"))
    assert_match(/Bob is a tenant/, act(a, "build role reinforced bob tenant"))
    act(b, "up")
    assert_equal s["room_keys"]["loft"], b.room.id
    assert_match(/isn't yours to build on/, act(b, "build upgrade reinforced"))
    assert_match(/isn't yours to take down/, act(b, "build dismantle reinforced"))
    # the owner changes what a role may do; nobody gives what they don't hold
    assert_match(/Tenants of Reinforced Shelter may: enter, use/, act(a, "build permissions reinforced tenant enter,use"))
    assert_match(/Bob is a co owner/, act(a, "build role reinforced bob co_owner"))
    assert_match(/can't give what you don't hold \(demolish\)/, act(b, "build permissions reinforced guest demolish"))
    assert_match(/Only someone above the co owners of Reinforced Shelter may appoint one/, act(b, "build role reinforced cy co_owner"))
    assert_match(/can't change your own role/, act(b, "build role reinforced bob none"))
    act(a, "build role reinforced bob none")
    assert_match(/no longer a guest/, act(a, "build revoke reinforced bob"))
    @world.move_actor(b, room("reach:north_lot"))
    assert_match(/private/, act(b, "north"))
    assert_match(/Access to Reinforced Shelter/, act(a, "build permissions reinforced"))
    assert c
  end

  def test_locks_keys_and_new_locks
    cboot
    a = builder("Alice", "reach:north_lot", timber: 20, fittings: 4)
    b = builder("Bob", "reach:north_lot")
    s = raise!(a, "reinforced_shelter", "north")
    @cs.invite!(a, s, b)
    assert_match(/You lock Reinforced Shelter/, act(a, "build lock reinforced"))
    door = room("reach:north_lot").exits["north"]
    assert door.locked?
    act(b, "unlock north")
    assert door.locked?, "a guest has no key"
    assert_match(/isn't yours to manage/, act(b, "build key reinforced"))
    assert_match(/You have a key to Reinforced Shelter/, act(a, "build key reinforced"))
    key = a.items.find { |i| i.proto_id == "reach:key" }
    @world.transfer(key, b)
    act(b, "unlock north")
    refute door.locked?, "the key works"
    act(a, "build lock reinforced")
    act(a, "build rekey reinforced")
    act(b, "unlock north")
    assert door.locked?, "after new locks the old key opens nothing"
    act(a, "unlock north")
    refute door.locked?, "the owner needs none"
    4.times { @cs.make_key!(a, s) }
    assert_raises(YamiMUD::ValidationError) { @cs.make_key!(a, s) }
  end

  def test_party_and_public_roles
    cboot
    a = builder("Alice", "reach:market_row", timber: 6)
    b = builder("Bob", "reach:market_row")
    give_coins(a, 20)
    s = raise!(a, "market_stall", "north")
    act(b, "north")
    assert_equal s["rooms"].first, b.room.id, "a stall is open to the public"
    assert room(s["rooms"].first).flag?("premises"), "and is business premises"
    assert_equal %w[enter use], @cs.perms_for(b, s)
    assert_match(/isn't yours to manage/, act(b, "build name Bob's Stall"))
  end

  # -- upgrades ------------------------------------------------------------------------------------

  def test_a_structure_is_upgraded_without_being_rebuilt
    cboot
    a = builder("Alice", "reach:north_lot", timber: 30, stone: 10, fittings: 6)
    give_coins(a, 50)
    s = raise!(a, "shelter", "north")
    r = room(s["rooms"].first)
    act(a, "north")
    @cs.set_room_text!(a, s, r, "name", "Alice's Den")
    chest = @world.spawn("reach:stone", into: r)
    @cs.damage!(s, 30, source: "test")
    assert_equal 50, s["durability"]
    assert_match(/You plan to make Basic Shelter Reinforced Shelter/, act(a, "build upgrade"))
    p = @cs.live_projects.first
    assert_match(/under way already/, act(a, "build upgrade"))
    assert_match(/under way there/, act(a, "build dismantle"))
    assert_equal({ TIMBER => 4, FITTINGS => 2 }, @cs.current_stage(p)["materials"], "the upgrade's own cost, not the full price")
    @world.move_actor(a, room("reach:north_lot"))
    finish!(a, p)
    assert_equal ["reinforced_shelter", 160, 130], [s["blueprint"], s["max"], s["durability"]], "its damage stays; the gain is added"
    assert_equal r.id, s["rooms"].first, "the same room"
    assert_equal "Alice's Den", r.name, "a name its owner gave stays"
    assert_includes r.items, chest
    loft = room(r.exits["up"].to)
    assert_equal "A Sleeping Loft", loft.name
    assert_equal 2, s["rooms"].size
    assert_equal ["Fortified Residence"], Array(bp(s["blueprint"])["upgrades"]).map { |u| bp(u).name }
    assert_raises(YamiMUD::ValidationError) { @cs.plan_upgrade!(a, s, bp("cottage")) }
    p2 = @cs.plan_upgrade!(a, s, bp("fortified_residence"))
    finish!(a, p2)
    assert_equal ["fortified_residence", "A Bedchamber"], [s["blueprint"], loft.name]
    assert_equal 1, r.items.count { |i| i.proto_id == "reach:hearth" }
    assert s["charges"]["maintenance"], "upkeep follows the blueprint"
    assert_equal %w[upgraded upgraded], s["history"].select { |h| h["event"] == "upgraded" }.map { |h| h["event"] }
    assert_equal "Fortified Residence", s["name"], "its name follows what it is"
    assert_match(/can't be upgraded/, act(a, "build upgrade fortified"))
  end

  # -- durability ----------------------------------------------------------------------------------

  def test_damage_resistance_ruin_repair_and_rebuilding
    cboot
    a = builder("Alice", "reach:north_lot", timber: 40)
    s = raise!(a, "shelter", "north")
    assert_equal 20, @cs.damage!(s, 20, type: "physical")
    assert_equal 30, @cs.damage!(s, 20, type: "fire"), "weak to fire (-50%)"
    assert_equal [30, "damaged"], [s["durability"], s["state"]]
    assert_match(/You repair Basic Shelter \(\+8; 38\/80\)/, act(a, "build repair"))
    assert_equal 35, count_of(a, TIMBER), "a tenth of the structure for a share of its materials (one length)"
    @cs.damage!(s, 500, type: "storm")
    assert_equal [0, "ruined", 90.0, 76], [s["durability"], s["state"], s["quality"], s["max"]]
    assert_match(/in ruins: it has to be rebuilt/, act(a, "build repair"))
    assert_match(/still stands|in ruins/, act(a, "build reinforce"))
    assert_equal 1, s["rooms"].size, "its rooms remain"
    assert_match(/You plan to rebuild/, act(a, "build rebuild"))
    p = @cs.live_projects.first
    assert_equal({ TIMBER => 2 }, p["stages"].first["materials"], "half the cost")
    finish!(a, p)
    assert_equal [76, "standing"], [s["durability"], s["state"]], "a ruin rebuilt is not quite what it was"
    assert_match(/You renovate/, act(a, "build renovate"))
    assert_equal [100.0, 80], [s["quality"], s["max"]]
    max = s["max"]
    assert_match(/You reinforce Basic Shelter \(now #{max + 8} at most\)/, act(a, "build reinforce"))
    5.times { YamiMUD.best_effort("x") { @cs.reinforce!(a, s) } }
    assert_equal (max * 1.5).round, s["max"], "up to half again"
    assert_match(/as strong as it can be made/, act(a, "build reinforce"))
    act(a, "build repair")
    assert_match(/needs no repair/, act(a, "build repair"))
  end

  def test_players_cannot_damage_structures_and_protected_ones_take_none
    cboot
    a = builder("Alice", "reach:north_lot", timber: 4)
    admin = player("Zed", "reach:north_lot", role: "admin")
    s = raise!(a, "shelter", "north")
    assert_match(/Huh|don't know|not/i, act(a, "buildadmin damage basic 50"), "the staff command is staff's")
    assert_match(/loses 50/, act(admin, "buildadmin damage basic 50"))
    act(admin, "buildadmin protect basic")
    assert_equal 0, @cs.damage!(s, 20)
    assert_match(/is protected/, act(a, "build dismantle basic"))
    act(admin, "buildadmin unprotect basic")
    assert_equal 20, @cs.damage!(s, 20)
  end

  def test_wear_and_weather
    cboot
    a = builder("Alice", "reach:north_lot", timber: 4)
    s = raise!(a, "shelter", "north")
    elapse(86_400 + 20, step: 3600)
    assert_equal 78, s["durability"], "2 a day"
    @engine.environment.define_singleton_method(:weather) { |_room| "storm" }
    elapse(86_400, step: 3600)
    assert_equal 72, s["durability"], "three times as much in a storm"
  end

  # -- taking down -------------------------------------------------------------------------------

  def test_dismantling_removes_what_was_built_and_recovers_materials
    cboot
    a = builder("Alice", "reach:north_lot", timber: 40, stone: 10, fittings: 6)
    b = builder("Bob", "reach:north_lot")
    give_coins(a, 50)
    s = raise!(a, "cottage", "north")
    hall = room(s["room_keys"]["hall"])
    loft = room(s["room_keys"]["loft"])
    ids = s["rooms"].dup
    @cs.invite!(a, s, b)
    @world.move_actor(b, loft)
    thing = @world.spawn(STONE, into: loft)
    hearth = room(s["room_keys"]["kitchen"]).items.find { |i| i.proto_id == "reach:hearth" }
    assert_match(/isn't yours to take down/, act(b, "build dismantle"))
    @cs.damage!(s, 120)
    before = [count_of(a, TIMBER), count_of(a, STONE), count_of(a, FITTINGS)]
    out = act(a, "build dismantle cottage")
    assert_match(/You take down Cottage\. You recover/, out)
    ["4 x a length of timber", "1 x a block of stone", "1 x a set of iron fittings"].each { |x| assert_includes out, x }
    assert_equal [before[0] + 4, before[1] + 1, before[2] + 1], [count_of(a, TIMBER), count_of(a, STONE), count_of(a, FITTINGS)],
                 "half of 16, 6 and 4, by its condition (50%)"
    ids.each { |id| assert_nil @world.room(id) }
    assert_nil room("reach:north_lot").exits["north"]
    assert_equal "reach:north_lot", b.room.id, "whoever was inside is put out at the site"
    assert_includes room("reach:north_lot").items, thing, "and what was inside"
    assert_nil hearth.world, "its fixtures go with it"
    assert_empty @cs.structures
    assert_nil @world.room_at(@world.map_space(room("reach:north_lot").area), [1, 2, 0])
    assert hall
    assert_equal "structure_dismantled", @cs.audit_log(1).first["event"]
  end

  def test_nothing_is_taken_down_that_would_cut_others_off
    cboot
    a = builder("Alice", "reach:east_lot", timber: 40)
    b = builder("Bob", "reach:east_lot", timber: 10)
    bridge = raise!(a, "footbridge", "east", target: "reach:far_bank")
    @world.move_actor(b, room("reach:far_bank"))
    # (the far bank can still be reached by the verge, so the bridge may go)
    assert_nil @cs.removal_refusal(bridge)
    room("reach:far_bank").remove_exit("southwest")
    room("reach:wilds").remove_exit("northeast")
    assert_match(/Someone in The Far Bank would be cut off/, act(a, "build dismantle footbridge"))
    @world.move_actor(b, room("reach:east_lot"))
    hut = raise!(b, "shelter", "north")
    @world.move_actor(b, room("reach:far_bank"))
    far = raise!(b, "shelter", "north")
    @world.move_actor(b, room("reach:east_lot"))
    assert_match(/Basic Shelter would be cut off/, act(a, "build dismantle footbridge"))
    @world.move_actor(b, room("reach:far_bank"))
    @cs.dismantle!(b, far)
    @world.move_actor(b, room("reach:east_lot"))
    assert_match(/You take down Footbridge/, act(a, "build dismantle footbridge"))
    assert_nil room("reach:east_lot").exits["east"]
    assert hut
  end

  def test_a_structure_inside_another_goes_first
    cboot
    a = builder("Alice", "reach:works", timber: 40, fittings: 10)
    s = raise!(a, "workshop", "south")
    act(a, "south")
    pack("inner", <<~RUBY)
      construction_blueprint :rack, name: "Tool Rack", category: :industrial, kind: :fixture, materials: { "reach:timber" => 1 }
    RUBY
    crestart(CPACKS + ["inner"])
    a = reload_player("Alice", a.room.id)
    s = @cs.structures.first
    rack = raise!(a, "rack")
    assert_equal s["id"], rack["host"]
    @world.move_actor(a, room("reach:works"))
    assert_match(/Tool Rack stands in Small Workshop: it has to go first/, act(a, "build dismantle small"))
  end

  # -- functions and utilities -------------------------------------------------------------------

  def test_a_workshop_is_a_crafting_station_that_needs_power
    cboot
    a = builder("Alice", "reach:works", timber: 40, fittings: 10)
    s = raise!(a, "workshop", "south")
    shop = room(s["rooms"].first)
    assert shop.flag?("workshop")
    assert_equal({ "type" => "workbench" }, shop["station"])
    assert_equal "workbench", @engine.gear.station_data(shop)["type"], "crafting sees a station"
    elapse(10)
    assert_equal ["power"], s["unpowered"], "nothing makes power yet"
    refute shop.flag?("workshop")
    assert_nil shop["station"]
    assert_match(/Short of: mill power/, act(a, "structure inspect small"))
    wheel = raise!(a, "water_wheel")
    elapse(20)
    assert_empty s["unpowered"]
    assert shop.flag?("workshop"), "with the wheel turning, it works again"
    assert_match(/Mill power: makes 6\.0, uses 2\.0/, act(a, "structure inspect small"))
    # what the workshop doesn't use is stored, up to the wheel's capacity
    elapse(3600 * 4)
    assert_equal 12.0, @cs.network_status(s).first["stored"]
    @cs.damage!(wheel, 1000)
    elapse(10)
    assert_equal ["power"], s["unpowered"], "a wheel in ruins makes and stores nothing"
    # someone else's wheel is not hers
    b = builder("Bob", "reach:works", timber: 20, fittings: 6)
    raise!(b, "water_wheel")
    elapse(20)
    assert_equal ["power"], s["unpowered"]
    # a ruin does nothing, whoever asks it to
    @cs.damage!(s, 10_000)
    s["unpowered"] = []
    @cs.apply_functions!(s)
    refute shop.flag?("workshop"), "its functions stay off while it is in ruins"
  end

  def test_storage_production_healing_and_personnel
    cboot
    a = builder("Alice", "reach:works", timber: 60, stone: 10, fittings: 6)
    b = builder("Bob", "reach:works", timber: 3)
    give_coins(a, 50)
    # a storehouse: its capacity, and storage to leave or take
    store = raise!(a, "storehouse", "south")
    act(a, "open south")
    @cs.invite!(a, store, b)
    act(b, "south")
    assert_match(/can't use the storage/, act(b, "drop timber"))
    @world.move_actor(a, room(store["rooms"].first))
    act(a, "drop timber")
    assert_match(/can't use the storage/, act(b, "get timber"))
    store["fn_storage"] = 1
    assert_match(/no room for more \(1 things\)/, act(a, "drop stone"))
    # a garden: seed in, grain out
    @world.move_actor(a, room("reach:works"))
    garden = raise!(a, "kitchen_garden")
    elapse(700)
    assert_empty garden["output"].to_a.select { |_, n| n.positive? }
    assert garden["starved"]
    give(a, "reach:seed", 3)
    assert_match(/no use for a length of timber/, act(a, "build supply kitchen timber"))
    assert_match(/You stock Kitchen Garden with 3 x a sack of seed/, act(a, "build supply kitchen seed 3"))
    assert_equal 0, count_of(a, "reach:seed")
    elapse(1300)
    assert_equal({ "reach:grain" => 4 }, garden["output"])
    @world.move_actor(b, room("reach:works"))
    assert_match(/can't collect/, act(b, "build collect kitchen"))
    assert_match(/You collect 4 x a measure of grain/, act(a, "build collect kitchen"))
    assert_equal 4, count_of(a, "reach:grain")
    assert_match(/nothing to collect/, act(a, "build collect kitchen"))
    elapse(3000)
    assert_equal 2, garden["output"]["reach:grain"], "one sack of seed was left"
    # an infirmary mends those who rest in it
    ward = raise!(a, "infirmary", "west")
    @world.move_actor(b, room(ward["rooms"].first))
    vital = @engine.combat.vital_id(b)
    @engine.rpg.consume(b, vital, 20, partial: true)
    was = @engine.rpg.block(b).current(vital)
    elapse(30)
    assert_operator @engine.rpg.block(b).current(vital), :>, was
  end

  def test_a_tower_houses_its_watchman
    cboot
    a = builder("Alice", "reach:palisade", timber: 20, fittings: 4)
    tower = raise!(a, "watch_tower")
    elapse(10)
    guards = room("reach:palisade").contents.select { |e| e.respond_to?(:proto_id) && e.proto_id == "reach:watchman" }
    assert_equal 1, guards.size
    assert_equal 1.0, @cs.facility_level(room("reach:palisade"), "lookout")
    @world.destroy(guards.first)
    elapse(300)
    assert_empty room("reach:palisade").contents.select { |e| e.respond_to?(:proto_id) && e.proto_id == "reach:watchman" }, "not before the respawn time"
    elapse(400)
    assert_equal 1, room("reach:palisade").contents.count { |e| e.respond_to?(:proto_id) && e.proto_id == "reach:watchman" }
    @cs.dismantle!(a, tower)
    assert_equal 0, room("reach:palisade").contents.count { |e| e.respond_to?(:proto_id) && e.proto_id == "reach:watchman" }, "he goes with the tower"
  end

  def test_packs_define_functions_of_their_own
    cboot
    pack("beacon", <<~RUBY)
      $beacon = []
      construction_function(:beacon) { |structure, event, data, api| $beacon << [structure["name"], event, data["config"]["reach"]] }
      construction_labor(:strong) { |c, project, amount, api| c.name == "Alice" ? amount * 3 : nil }
      construction_quality(:rough) { |project, api| 60 }
      construction_requirement(:no_bob) { |c, blueprint, site, api| c.name == "Bob" ? "Bob is not trusted with a hammer." : nil }
      construction_access(:badge) { |c, structure, permission, api| permission == "enter" && c["badge"] == true }
      construction_blueprint :beacon, name: "Beacon", category: :defensive, kind: :fixture, materials: { "reach:timber" => 2 }, work: 3,
                                      durability: 100, functions: { beacon: { reach: 5 } }
    RUBY
    crestart(CPACKS + ["beacon"])
    a = builder("Alice", "reach:palisade", timber: 10)
    b = builder("Bob", "reach:palisade", timber: 10)
    assert_match(/Bob is not trusted with a hammer/, act(b, "build plan beacon"))
    p = @cs.plan!(a, bp("beacon"), a.room)
    @cs.start!(a, p)
    @cs.contribute!(a, p)
    assert_equal 3.0, @cs.work!(a, p), "the pack's labour rule"
    s = st(p["result"])
    assert_equal [60.0, 80], [s["quality"], s["max"]], "the pack's quality rule: 80% of the design"
    elapse(10)
    @cs.damage!(s, 10)
    assert_equal [["Beacon", "completed", 5], ["Beacon", "tick", 5], ["Beacon", "damaged", 5]], $beacon.uniq
    @world.move_actor(a, room("reach:north_lot"))
    give(a, TIMBER, 4)
    hut = raise!(a, "shelter", "north")
    @world.move_actor(b, room("reach:north_lot"))
    assert_match(/private/, act(b, "north"))
    b["badge"] = true
    act(b, "north")
    assert_equal hut["rooms"].first, b.room.id, "the pack's access rule"
  end

  # -- upkeep and abandonment --------------------------------------------------------------------

  def test_maintenance_is_paid_once_a_period_and_neglect_wears_it_down
    cboot
    a = builder("Alice", "reach:north_lot", timber: 20, stone: 12, fittings: 6)
    give_coins(a, 10)
    s = raise!(a, "fortified_residence", "north")
    money = coins(a)
    elapse(86_400 + 60, step: 3600)
    assert_equal money - 2, coins(a), "paid from her purse"
    @cs.tick!
    assert_equal money - 2, coins(a), "once"
    @engine.economy.destroy(from: a, cur: cur, amount: coins(a), sink: "test")
    elapse(86_400, step: 3600)
    assert_equal [1, 360], [s["charges"]["maintenance"]["missed"], s["durability"]], "within its grace"
    elapse(86_400 * 2, step: 3600)
    assert_equal 3, s["charges"]["maintenance"]["missed"]
    assert_equal 355, s["durability"], "past its grace, neglect costs durability"
    give_coins(a, 10)
    elapse(86_400, step: 3600)
    assert_equal 0, s["charges"]["maintenance"]["missed"]
  end

  def test_an_abandoned_structure_opens_and_can_be_claimed
    cboot
    a = builder("Alice", "reach:north_lot", timber: 20, fittings: 4)
    b = builder("Bob", "reach:north_lot")
    s = raise!(a, "reinforced_shelter", "north")
    @cs.set_locked!(a, s, true)
    offline!(a)
    elapse(86_400 * 29, step: 86_400)
    refute @cs.abandoned?(s)
    elapse(86_400 * 2, step: 3600 * 12)
    assert @cs.abandoned?(s)
    refute room("reach:north_lot").exits["north"].locked?, "its doors stand open"
    act(b, "north")
    assert_equal s["rooms"].first, b.room.id, "anyone may go in"
    assert_match(/can be claimed in \d+ hours/, act(b, "build claim"))
    elapse(86_400 * 7, step: 86_400)
    assert_match(/is yours now/, act(b, "build claim"))
    assert_equal ["c:#{b.id}", false], [s["owner"], @cs.abandoned?(s)]
    assert_equal 1, s["kv"], "the old keys open nothing"
    online!(a)
    refute @cs.can?(a, s, "manage")
  end

  def test_an_owner_who_comes_back_keeps_the_structure
    cboot
    a = builder("Alice", "reach:north_lot", timber: 4)
    s = raise!(a, "shelter", "north")
    offline!(a)
    elapse(86_400 * 31, step: 86_400)
    assert @cs.abandoned?(s)
    online!(a)
    @cs.on_login(a)
    refute @cs.abandoned?(s)
    elapse(86_400 * 20, step: 86_400)
    @cs.on_login(a)
    elapse(86_400 * 20, step: 86_400)
    refute @cs.abandoned?(s), "each visit starts the count again"
  end

  def test_idle_projects_are_cancelled_and_abandoned_structures_cleared
    cboot
    pack("clear", "construction_policy demolish_days: 10, project_idle_days: 5")
    crestart(CPACKS + ["clear"])
    a = builder("Alice", "reach:north_lot", timber: 10)
    s = raise!(a, "shelter", "north")
    p = @cs.plan!(a, bp("shelter"), a.room, dir: "east")
    @cs.start!(a, p)
    @cs.contribute!(a, p)
    leave!(a)
    elapse(86_400 * 6, step: 86_400 / 4)
    assert_equal ["cancelled", "left idle"], [p["status"], p["why"]]
    assert_equal 4, @engine.economy.vault.pending(a)["construction"][:items].sum { |i| YamiMUD::Gear::ItemData.qty(i) }, "her timber waits for her"
    elapse(86_400 * 36, step: 86_400 / 2)
    assert_empty @cs.structures, "abandoned for ten days: cleared away"
    assert_nil room("reach:north_lot").exits["north"]
    assert s
  end

  # -- commands and views ------------------------------------------------------------------------

  def test_commands_explain_themselves
    cboot
    a = builder("Alice", "reach:north_lot", timber: 4)
    assert_match(/Nothing is built or being built here/, act(a, "build"))
    assert_match(/Residential.*Basic Shelter/m, act(a, "build blueprints")) # (1.0.11: by name)
    assert_match(/Defensive/, act(a, "build blueprints defensive"))
    refute_match(/Residential/, act(a, "build blueprints defensive"))
    assert_match(/no blueprint called castle/, act(a, "build inspect castle"))
    assert_match(/You could plan it here/, act(a, "build inspect shelter"))
    assert_match(/Here: The Lots isn't zoned for commercial/, act(a, "build inspect market_stall"))
    assert_match(/Labourers +people +6\.0 work an hour/, act(a, "build workers"))
    assert_match(/Your structures: none/, act(a, "structures"))
    assert_match(/Usage: build/, act(a, "build frobnicate"))
    s = raise!(a, "shelter", "north")
    assert_match(/It is called Briar Hut now/, act(a, "build rename basic Briar Hut"))
    assert_match(/Briar Hut \(#{s['id']}; Basic Shelter\) standing/, act(a, "structure briar"))
    assert_match(/Briar Hut/, act(a, "structures here"))
    gm = a.session.gmcps.select { |pkg, _| pkg.start_with?("Construction.") }.map(&:first).uniq
    assert_equal %w[Construction.Here Construction.Projects Construction.Structures], gm.sort
    here = a.session.gmcps.reverse.find { |pkg, _| pkg == "Construction.Here" }[1]
    assert_equal "Briar Hut", here["structures"].first["name"] if here["structures"].any?
  end

  def test_without_the_pack_nothing_changes
    cboot(WarfareSupport::WPACKS)
    refute @cs.active?
    a = player("Alice", "front:camp_north")
    assert_match(/Nothing is built in this world/, act(a, "build"))
    assert_raises(YamiMUD::ValidationError) { @cs.plan!(a, nil, a.room) }
    refute @engine.store.list("construction").any?
  end
end
