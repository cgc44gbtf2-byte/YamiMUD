# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../construction_support"

# Construction with the systems around it (1.0.0): military structures as
# objectives of the warfare system, and building on properties, whose
# owners, tenants and sale decide.
class TestConstructionWarfare < Minitest::Test
  include ConstructionSupport

  FRONT = <<~RUBY
    construction_zone :front_works, name: "The Front", areas: %w[front], wilderness: true, barriers: true, categories: %w[defensive]
  RUBY

  def fboot
    cboot
    pack("frontworks", FRONT)
    crestart(CPACKS + ["frontworks"])
  end

  # Bob leads the Vale Compact (which holds Stonebridge); Alice leads the League.
  def sides!
    a, b = league_vs_compact!
    f("valecompact")["members"][b.id]["rank"] = @ws.leader_rank(f("valecompact"))["id"]
    give(b, "reach:hammer")
    [a, b]
  end

  def wall!(b, at = "front:ford", dir = "north", blueprint = "palisade")
    @world.move_actor(b, room(at))
    give(b, TIMBER, 12)
    give(b, FITTINGS, 4)
    raise!(b, blueprint, dir, owner: "faction")
  end

  def test_a_factions_wall_is_an_objective_of_the_warfare_system
    fboot
    a, b = sides!
    heard = []
    @engine.events.subscribe(:war_structure_registered, owner: :test) { |e| heard << e[:objective] }
    s = wall!(b)
    assert_equal ["faction:valecompact", "barrier", "north", "front:north_road"], [s["owner"], s["work"], s["dir"], s["target"]]
    oid = s["objective"]
    assert_equal [oid], heard
    d = @ws.objective_def(oid)
    assert_equal ["wall", "front:ford", "north", 200, "valecompact", "stonebridge", false],
                 [d["kind"], d["room"], d["exit"], d["durability"], d["owner"], d["territory"], d["holds_territory"]]
    assert_equal [200, 200, "valecompact"], @ws.objective_state(oid).values_at("durability", "max", "owner")
    assert_match(/A warfare objective/, act(b, "structure inspect palisade"))
    # only its own pass, from either side
    @world.move_actor(a, room("front:north_road"))
    assert_match(/Palisade bars the way/, act(a, "south"))
    @world.move_actor(a, room("front:ford"))
    assert_match(/Palisade bars the way/, act(a, "north"))
    act(b, "north")
    assert_equal "front:north_road", b.room.id
    # a private wall is nobody's objective
    c = builder("Cy", "front:keep", timber: 10)
    p = raise!(c, "palisade", "west")
    assert_nil p["objective"]
    assert_equal 1, @ws.structure_defs.size
  end

  def test_siege_damage_and_repairs_flow_both_ways
    fboot
    a, b = sides!
    s = wall!(b)
    oid = s["objective"]
    ram = give(a, "front:battering_ram")
    @world.move_actor(a, room("front:north_road"))
    assert_match(/can't be damaged now/, act(a, "war siege palisade ram"))
    assert_equal 200, s["durability"], "no war, no siege"
    act(a, "war declare vale compact")
    w = @ws.live_wars.first
    assert_includes w["objectives"], oid, "a war over its ground is fought over it too"
    act(a, "war siege palisade ram")
    assert_equal 200, s["durability"], "wars have a preparation time"
    advance(4 * 60)
    assert @ws.fighting?(w)
    assert_match(/being fought over/, act(b, "build dismantle palisade"))
    out = act(a, "war siege palisade ram")
    dmg = 200 - s["durability"]
    assert_operator dmg, :>, 0, out
    assert_equal s["durability"], @ws.objective_state(oid)["durability"], "the structure and its objective are one"
    assert_equal dmg.to_f, w["contrib"][a.id]["by"]["damage"], "the warfare system counts it as siege damage"
    # the defenders repair it with `build repair`: the objective follows
    @world.move_actor(b, room("front:ford"))
    give(b, TIMBER, 3)
    act(b, "build repair palisade")
    assert_equal [s["durability"], 200].min, @ws.objective_state(oid)["durability"]
    assert_operator s["durability"], :>, 200 - dmg
    # or with `war repair`: the structure follows
    @cs.damage!(s, 0)
    advance(10)
    act(a, "war siege palisade ram")
    before = s["durability"]
    @ws.add_supplies!(f("valecompact"), "rations", 50, why: "test")
    give(b, "front:timber", 2)
    out = act(b, "war repair palisade")
    assert_operator s["durability"], :>=, before, out
    assert_equal s["durability"], @ws.objective_state(oid)["durability"]
    assert ram
  end

  def test_a_wall_raised_during_a_war_is_part_of_it
    fboot
    a, b = sides!
    act(a, "war declare vale compact")
    advance(4 * 60)
    w = @ws.live_wars.first
    s = wall!(b)
    assert_includes w["objectives"], s["objective"]
    @world.move_actor(a, room("front:north_road"))
    give(a, "front:battering_ram")
    act(a, "war siege palisade ram")
    assert_operator s["durability"], :<, 200, "and can be besieged at once"
  end

  def test_a_breached_wall_lets_everyone_through_and_stays_its_owners
    fboot
    a, b = sides!
    s = wall!(b)
    oid = s["objective"]
    act(a, "war declare vale compact")
    advance(4 * 60)
    w = @ws.live_wars.first
    @world.move_actor(a, room("front:north_road"))
    d = @ws.objective_def(oid)
    @ws.damage_objective!(d, 1000, by: a, how: "siege")
    assert_equal [0, "ruined"], [s["durability"], s["state"]]
    assert_equal "disabled", @ws.objective_state(oid)["state"]
    act(a, "south")
    assert_equal "front:ford", a.room.id, "a ruin bars nobody"
    # taken in the war: the objective changes hands, the structure does not
    @engine.events.publish(:war_objective_captured, war: w["id"], objective: oid, faction: "ashford", from: "valecompact", side: "attackers")
    assert_equal "faction:valecompact", s["owner"]
    assert_equal 1, @cs.structures.size, "a conquest destroys nothing"
    # the land itself changes hands: still theirs
    @ts.set_controller!(@ts.holding("stonebridge"), "faction:ashford", by: "test", method: "conquest", why: "test")
    assert_equal "faction:valecompact", s["owner"], "holding the land is not owning what stands on it"
    refute @cs.can?(a, s, "build")
  end

  def test_conquest_transfers_or_destroys_only_where_rules_say_so
    fboot
    pack("spoils", <<~RUBY)
      construction_blueprint :spoil_wall, name: "Earthwork", category: :defensive, kind: :barrier, materials: { "reach:timber" => 2 },
                                          durability: 100, warfare: { kind: :wall, capture: :transfer }
      construction_blueprint :burn_wall, name: "Abatis", category: :defensive, kind: :barrier, materials: { "reach:timber" => 2 },
                                         durability: 100, warfare: { kind: :barrier, capture: :destroy }
    RUBY
    crestart(CPACKS + %w[frontworks spoils])
    _, b = sides!
    spoil = wall!(b, "front:ford", "north", "spoil_wall")
    burn = wall!(b, "front:ford", "east", "burn_wall")
    plain = wall!(b, "front:ford", "west", "palisade")
    @cs.make_key!(b, plain) rescue nil
    [spoil, burn, plain].each do |s|
      @engine.events.publish(:war_objective_captured, war: "w1", objective: s["objective"], faction: "ashford", from: "valecompact", side: "attackers")
    end
    assert_equal ["faction:ashford", "faction:valecompact", "faction:valecompact"], [spoil, burn, plain].map { |s| s["owner"] }
    assert_equal %w[standing ruined standing], [spoil, burn, plain].map { |s| s["state"] }
    assert_equal "ashford", @ws.objective_def(spoil["objective"])["owner"], "its objective is registered for its new owner"
    assert_equal "structure_owner", @cs.audit_log(5).find { |e| e["how"] == "conquest" }&.[]("event")
    # the policy can say it for a whole category
    pack("spoils2", 'construction_policy war: { transfer: %w[military] }')
    crestart(CPACKS + %w[frontworks spoils spoils2])
    plain = @cs.structures.find { |s| s["blueprint"] == "palisade" }
    @engine.events.publish(:war_objective_captured, war: "w1", objective: plain["objective"], faction: "ashford", from: "valecompact", side: "attackers")
    assert_equal "faction:ashford", plain["owner"]
  end

  def test_gates_towers_and_headquarters
    fboot
    a, b = sides!
    gate = wall!(b, "front:ford", "north", "timber_gate")
    ex = room("front:ford").exits["north"]
    assert [ex.door?, ex.locked?, room("front:north_road").exits["south"].door?].all?, "a gate is a door on the way, locked"
    assert_equal ["gate", ["combat"]], @ws.objective_def(gate["objective"]).then { |d| [d["kind"], d["requires"]] }
    @world.move_actor(a, room("front:north_road"))
    act(a, "unlock south")
    assert room("front:north_road").exits["south"].locked?, "an enemy has no key"
    act(b, "unlock north")
    refute ex.locked?
    act(b, "open north")
    act(a, "south")
    assert_equal "front:ford", a.room.id, "an open gate lets anyone through in peace"
    # upgraded in place: the same objective, stronger
    oid = gate["objective"]
    give(b, TIMBER, 10)
    give(b, FITTINGS, 6)
    finish!(b, @cs.plan_upgrade!(b, gate, bp("reinforced_gate")))
    assert_equal ["reinforced_gate", 300, oid], [gate["blueprint"], gate["max"], gate["objective"]]
    assert_equal [300, 300, "valecompact"], @ws.objective_state(oid).values_at("max", "durability", "owner")
    # whoever holds the objective still holds it when it is registered again
    @ws.objective_state(oid)["owner"] = "ashford"
    give(b, TIMBER, 4)
    @cs.reinforce!(b, gate)
    assert_equal [330, "ashford"], @ws.objective_state(oid).values_at("max", "owner"), "a stronger gate, the same holder"
    assert_equal "faction:valecompact", gate["owner"]
    # a command post is the faction's headquarters
    @world.move_actor(b, room("front:keep"))
    give(b, STONE, 6)
    hq = raise!(b, "command_post", "north", owner: "faction")
    assert_equal hq["rooms"].first, f("valecompact")["hq"]
    assert_raises(YamiMUD::ValidationError) { @cs.plan!(b, bp("command_post"), b.room, dir: "east") } # not for oneself
    @cs.dismantle!(b, hq)
    assert_equal "front:camp_south", f("valecompact")["hq"], "back where it was"
    assert_nil @ws.structure_def(hq["objective"].to_s)
  end

  def test_objectives_are_registered_again_after_a_restart
    fboot
    _, b = sides!
    s = wall!(b)
    oid = s["objective"]
    @cs.damage!(s, 50, type: "physical")
    assert_equal 150, @ws.objective_state(oid)["durability"]
    crestart(CPACKS + ["frontworks"])
    s = @cs.structures.first
    assert_equal oid, s["objective"]
    assert_equal [150, 200], @ws.objective_state(oid).values_at("durability", "max")
    assert_equal s["id"], @cs.structure_for_objective(oid)["id"]
    b = reload_player("Bob", "front:ford")
    @cs.dismantle!(b, s)
    assert_nil @ws.structure_def(oid)
    assert_empty @ws.objectives_at(room("front:ford")).map(&:id).grep(/\Ast_/)
  end

  # -- properties ----------------------------------------------------------------------------------

  def plot = @ps.estate("empty_plot")

  def test_building_on_a_property_belongs_to_the_property
    cboot
    a = builder("Alice", "estates:plot", timber: 30, fittings: 6)
    b = builder("Bob", "estates:plot", timber: 30)
    assert_match(/isn't yours|can't|private|allow/i, act(a, "build plan shelter north"), "nobody owns the plot: only staff change it")
    @ps.grant!("test", plot, { "c:#{a.id}" => 100 })
    assert_match(/You plan Basic Shelter to the north \(project p\d+, for The Empty Plot\)/, act(a, "build plan shelter north"))
    refute_match(/You plan/, act(b, "build plan shelter east"), "a property is its owners' to build on")
    p = @cs.live_projects.first
    assert_equal ["property", "property:empty_plot", "empty_plot"], p.values_at("place", "owner", "property")
    s = finish!(a, p)
    r = room(s["rooms"].first)
    assert_equal plot, @ps.at(r), "the new room is part of the property"
    assert_includes plot.rooms, r.id
    assert_match(/Part of The Empty Plot/, act(a, "structure inspect basic"))
    assert_match(/its access is the property's/, act(a, "build permissions basic"))
    assert_match(/its access is the property's/, act(a, "build role basic bob tenant"))
    @world.move_actor(b, room("estates:lane"))
    assert_match(/private/, act(b, "northeast"))
    assert_equal "estates:lane", b.room.id, "the property keeps strangers out"
    # sold: the structure follows the property
    @ps.grant!("test", plot, { "c:#{b.id}" => 100 })
    refute @cs.can?(a, s, "build")
    assert @cs.can?(b, s, "demolish")
    assert_match(/isn't yours to take down/, act(a, "build dismantle basic"))
    act(b, "northeast")
    act(b, "north")
    assert_equal r, b.room
    @world.move_actor(b, room("estates:plot"))
    @cs.dismantle!(b, s)
    refute_includes plot.rooms, r.id
    assert_nil @world.room(r.id)
    assert_nil @ps.at(r.id)
  end

  def test_a_planner_who_loses_the_property_cannot_finish_on_it
    cboot
    a = builder("Alice", "estates:plot", timber: 30)
    b = builder("Bob", "estates:plot", timber: 30)
    @ps.grant!("test", plot, { "c:#{a.id}" => 100 })
    p = @cs.plan!(a, bp("shelter"), a.room, dir: "north")
    @cs.start!(a, p)
    @cs.contribute!(a, p)
    @ps.grant!("test", plot, { "c:#{b.id}" => 100 })
    labour(a, p)
    assert_equal ["active", "Alice may no longer build on The Empty Plot"], [p["status"], p["blocked"]]
    assert_equal 1, plot.rooms.size, "nothing was built on Bob's land"
    assert_equal 4, @engine.economy.vault.items(@cs.vault_ref(p)).sum { |i| YamiMUD::Gear::ItemData.qty(i) }, "and nothing was used"
    @cs.cancel!(a, p)
    assert_equal 30, count_of(a, TIMBER)
  end

  def test_a_propertys_rooms_tenants_and_majority_are_respected
    cboot
    a = builder("Alice", "estates:plot", timber: 80, stone: 20, fittings: 12)
    b = builder("Bob", "estates:plot", timber: 30)
    give_coins(a, 100)
    @ps.grant!("test", plot, { "c:#{a.id}" => 60, "c:#{b.id}" => 40 })
    assert_match(/You plan/, act(b, "build plan shelter north"), "a co-owner builds")
    s = finish!(b, @cs.live_projects.first)
    assert_match(/isn't yours to take down/, act(b, "build dismantle basic"), "taking down takes the majority")
    # the plot holds six rooms: it has two now
    @cs.plan!(a, bp("cottage"), a.room, dir: "east")
    assert_match(/room for no more than 6 rooms/, act(a, "build plan cottage west"))
    # a tenant builds only if the owners let them
    @cs.cancel!(a, @cs.live_projects.first)
    c = builder("Cy", "estates:plot", timber: 10)
    @ps.offer_lease!(a, plot, "c:#{c.id}", rent: 1, period: 24, deposit: 0)
    give_coins(c, 20)
    @ps.accept_lease!(c, plot)
    refute_match(/You plan/, act(c, "build plan shelter east"))
    @ps.set_perms!(a, plot, "tenant", %w[enter remodel storage deposit withdraw])
    assert_match(/You plan/, act(c, "build plan shelter east"))
    refute_match(/You plan/, act(a, "build plan shelter west"), "while it is let, the owners keep only the tenancy, the accounts and the sale")
    refute @cs.can?(a, s, "demolish"), "nor take down what stands there"
  end

  def test_storage_on_a_property_adds_to_the_propertys_own
    cboot
    pack("anywhere", "configure_construction_blueprint :storehouse, ownership: { on: %w[property wilderness] }")
    crestart(CPACKS + ["anywhere"])
    a = builder("Alice", "estates:plot", timber: 20, stone: 4)
    @ps.grant!("test", plot, { "c:#{a.id}" => 100 })
    cap = @ps.capacity(plot, "storage")
    s = raise!(a, "storehouse", "north")
    assert_equal cap + 40, @ps.capacity(plot, "storage")
    @cs.damage!(s, 10_000)
    assert_equal cap, @ps.capacity(plot, "storage"), "a ruin stores nothing"
    finish!(a, @cs.plan_rebuild!(a, s))
    assert_equal cap + 40, @ps.capacity(plot, "storage")
    @cs.dismantle!(a, s)
    assert_equal cap, @ps.capacity(plot, "storage")
  end

  def test_property_categories_and_the_switch
    cboot
    pack("picky", <<~RUBY)
      configure_construction_blueprint :workshop, ownership: { on: %w[property], property_categories: %w[industrial] }
    RUBY
    crestart(CPACKS + ["picky"])
    a = builder("Alice", "estates:plot", timber: 20, fittings: 4)
    @ps.grant!("test", plot, { "c:#{a.id}" => 100 })
    assert_match(/isn't built on a vacant land/, act(a, "build plan workshop north"))
    @world.move_actor(a, room("reach:works"))
    assert_match(/isn't built on open land/, act(a, "build plan workshop south"))
    pack("picky", "construction_policy property_building: false")
    crestart(CPACKS + ["picky"])
    a = reload_player("Alice", "estates:plot")
    assert_match(/Nothing is built on properties/, act(a, "build plan shelter north"))
  end
end
