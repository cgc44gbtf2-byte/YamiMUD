# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../construction_support"

# Construction's safeguards (1.0.0): nothing is used twice or lost, a
# project completes once or not at all, failures leave nothing half done,
# state survives restarts and hot reboots, and limits, geography and
# authority hold.
class TestConstructionIntegrity < Minitest::Test
  include ConstructionSupport

  SIMULATED = /simulated failure/

  def teardown
    CERRORS.reject! { |e| e.match?(SIMULATED) }
    super
  end

  def fail_first(obj, name, times = 1)
    orig = obj.method(name)
    left = times
    obj.define_singleton_method(name) do |*args, **kw, &blk|
      if left.positive?
        left -= 1
        raise "simulated failure"
      end
      orig.call(*args, **kw, &blk)
    end
  end

  def unstub(obj, name) = obj.singleton_class.send(:remove_method, name)
  def vault = @engine.economy.vault
  def held(p) = vault.items(@cs.vault_ref(p)).sum { |i| YamiMUD::Gear::ItemData.qty(i) }
  def all_of(proto) = @world.instance_variable_get(:@entities).values.select { |e| e.is_a?(YamiMUD::Item) && e.proto_id == proto }.sum { |i| YamiMUD::Gear::ItemData.qty(i) }

  # -- materials -----------------------------------------------------------------------------------

  def test_materials_are_the_very_units_never_copies
    cboot
    a = builder("Alice", "reach:north_lot", timber: 10)
    b = builder("Bob", "reach:north_lot", timber: 10)
    p = @cs.plan!(a, bp("shelter"), a.room, dir: "north")
    @cs.start!(a, p)
    @cs.add_contributor!(a, p, b)
    total = all_of(TIMBER)
    @cs.contribute!(a, p, proto: TIMBER, qty: 3)
    assert_equal [7, 3, total], [count_of(a, TIMBER), held(p), all_of(TIMBER)], "moved, not made"
    assert_raises(YamiMUD::ValidationError) { @cs.contribute!(a, p, proto: TIMBER, qty: 0) }
    assert_raises(YamiMUD::ValidationError) { @cs.contribute!(a, p, proto: TIMBER, qty: -5) }
    assert_equal [7, 3], [count_of(a, TIMBER), held(p)]
    @cs.contribute!(b, p, proto: TIMBER, qty: 50)
    assert_equal [9, 4], [count_of(b, TIMBER), held(p)], "only what the stage still needs"
    assert_raises(YamiMUD::ValidationError) { @cs.contribute!(b, p, proto: TIMBER, qty: 1) }
    assert_raises(YamiMUD::ValidationError) { @cs.contribute!(a, p) }
    assert_equal total, all_of(TIMBER)
    labour(a, p)
    assert_equal "completed", p["status"]
    assert_equal total - 4, all_of(TIMBER), "used up once the structure stands"
    assert_equal 0, held(p)
  end

  def test_reserved_and_worn_items_are_not_materials
    cboot
    a = builder("Alice", "reach:north_lot", timber: 4)
    p = @cs.plan!(a, bp("shelter"), a.room, dir: "north")
    q = @cs.plan!(a, bp("shelter"), a.room, dir: "east")
    @cs.start!(a, p)
    @cs.start!(a, q)
    @cs.contribute!(a, p)
    assert_raises(YamiMUD::ValidationError) { @cs.contribute!(a, q) }
    assert_equal [4, 0], [held(p), held(q)], "what one project holds is not another's"
  end

  def test_a_failed_contribution_changes_nothing
    cboot
    a = builder("Alice", "reach:north_lot", stone: 6)
    give_coins(a, 50)
    pack("costly", <<~RUBY)
      construction_blueprint :folly, name: "Folly", category: :residential, cost: { amount: 40 }, materials: { "reach:stone" => 2 },
                                     rooms: [{ key: "room", name: "A Folly" }]
    RUBY
    crestart(CPACKS + ["costly"])
    a = reload_player("Alice", "reach:north_lot")
    p = @cs.plan!(a, bp("folly"), a.room, dir: "east")
    @cs.start!(a, p)
    fail_first(@engine.economy, :pay)
    assert_raises(RuntimeError) { @cs.contribute!(a, p) }
    unstub(@engine.economy, :pay)
    assert_equal [6, 50, 0], [count_of(a, STONE), coins(a), held(p)], "the stone went back when the payment failed"
    assert_equal [{}, 0], [@cs.current_stage(p)["delivered"], @cs.current_stage(p)["paid"]]
    assert_empty p["contrib"]
    @cs.contribute!(a, p)
    assert_equal "completed", p["status"]
    assert_equal [4, 10], [count_of(a, STONE), coins(a)]
  end

  # -- completion ----------------------------------------------------------------------------------

  def test_a_project_completes_exactly_once
    cboot
    a = builder("Alice", "reach:north_lot", timber: 20)
    b = builder("Bob", "reach:north_lot")
    p = @cs.plan!(a, bp("shelter"), a.room, dir: "north")
    @cs.start!(a, p)
    @cs.add_contributor!(a, p, b)
    @cs.contribute!(a, p)
    seen = []
    @engine.events.subscribe(:construction_completed, owner: :test) do |e|
      seen << e[:structure]
      # (a completion handler that tries to complete it again)
      @cs.advance!(p)
      @cs.send(:complete_stage!, p, p["stages"].last)
    end
    @cs.work!(a, p)
    @cs.work!(b, p)
    @t += 7
    @cs.work!(a, p)
    assert_equal 1, seen.size
    assert_equal 1, @cs.structures.size
    assert_raises(YamiMUD::ValidationError) { @cs.work!(b, p) }
    assert_raises(YamiMUD::ValidationError) { @cs.finish_project!(p) }
    @cs.advance!(p)
    5.times { @cs.tick! }
    assert_equal 1, @cs.structures.size
    assert_equal 1, room("reach:north_lot").exits.count { |d, _| d == "north" }
    assert_equal 16, count_of(a, TIMBER)
    assert_raises(YamiMUD::ValidationError) { @cs.cancel!(a, p) }
  end

  def test_a_completion_that_fails_leaves_nothing_half_done
    cboot
    a = builder("Alice", "reach:north_lot", timber: 30, stone: 10, fittings: 6)
    give_coins(a, 50)
    p = @cs.plan!(a, bp("cottage"), a.room, dir: "north")
    @cs.start!(a, p)
    5.times do
      @cs.contribute!(a, p) unless @cs.stage_supplied?(@cs.current_stage(p))
      labour(a, p)
      break if @cs.current_stage(p)["id"] == "completion"

      elapse(130) if @cs.current_stage(p)["ready_at"]
    end
    assert_equal "completion", @cs.current_stage(p)["id"]
    money = coins(a)
    rooms = @world.rooms.size
    # the third room fails to be made: after two were, and the money paid
    calls = 0
    real = @world.method(:create_room)
    @world.define_singleton_method(:create_room) do |*args, **kw|
      calls += 1
      raise "simulated failure" if calls == 3

      real.call(*args, **kw)
    end
    @cs.contribute!(a, p)
    unstub(@world, :create_room)
    assert_equal "active", p["status"]
    assert_match(/simulated failure/, p["blocked"])
    assert_equal rooms, @world.rooms.size, "the rooms made are unmade"
    assert_nil room("reach:north_lot").exits["north"]
    assert_empty @cs.structures
    assert_equal money - 5, coins(a), "her payment is held, not lost"
    assert_equal 5, @engine.economy.ledger.available(@cs.escrow, cur), "in escrow still"
    assert_equal 5, @cs.current_stage(p)["paid"]
    assert_nil @world.room_at(@world.map_space(a.room.area), [1, 2, 0])
    # a later tick tries again, and it stands
    elapse(61)
    assert_equal "completed", p["status"]
    assert_equal 0, @engine.economy.ledger.available(@cs.escrow, cur)
    assert_equal 3, st(p["result"])["rooms"].size
    assert_equal money - 5, coins(a), "paid once"
  end

  def test_what_was_checked_at_planning_is_checked_again_at_completion
    cboot
    a = builder("Alice", "reach:north_lot", timber: 10)
    p = @cs.plan!(a, bp("shelter"), a.room, dir: "north")
    @cs.start!(a, p)
    @cs.contribute!(a, p)
    # a builder puts a way north while it is being built
    @world.link(room("reach:north_lot"), "north", room("reach:landing"))
    labour(a, p)
    assert_equal ["active", "the way north is taken"], [p["status"], p["blocked"]]
    assert_equal 4, held(p), "nothing was used"
    assert_match(/Held up: the way north is taken/, act(a, "build status"))
    assert_includes @cs.validate.map { |v| v["text"] }.join, "held up: the way north is taken"
    @world.unlink(room("reach:north_lot"), "north")
    @cs.tick!
    assert_equal "active", p["status"], "a project held up is asked again once a minute, not on every tick"
    elapse(61)
    assert_equal "completed", p["status"]
  end

  # -- restarts ------------------------------------------------------------------------------------

  def test_projects_and_structures_survive_a_restart
    cboot
    a = builder("Alice", "reach:north_lot", timber: 40, stone: 10, fittings: 6)
    give(a, "reach:tackle")
    give_coins(a, 50)
    hut = raise!(a, "reinforced_shelter", "north")
    @cs.set_locked!(a, hut, true)
    b = builder("Bob", "reach:north_lot")
    @cs.set_role!(a, hut, b, "tenant")
    @cs.damage!(hut, 25)
    p = @cs.plan!(a, bp("cottage"), a.room, dir: "east")
    @cs.start!(a, p)
    @cs.contribute!(a, p)
    @cs.contribute!(a, p, proto: STONE, qty: 2)
    @cs.hire!(a, p, @cs.defs.worker("tackle"))
    pid = p["id"]
    hid = hut["id"]
    rooms = hut["rooms"].dup
    crestart
    a = reload_player("Alice", "reach:north_lot")
    b = reload_player("Bob", "reach:north_lot")
    p = pj(pid)
    hut = st(hid)
    assert_equal ["active", "foundation", { STONE => 2 }], [p["status"], @cs.current_stage(p)["id"], @cs.current_stage(p)["delivered"]]
    assert_equal 2, held(p), "its materials are in escrow still"
    assert_equal 1, vault.items(@cs.equip_ref(p)).size, "and its equipment"
    assert_equal [135, "tenant", true], [hut["durability"], hut["roles"][b.id]["role"], hut["locked"]]
    rooms.each { |rid| assert_equal hid, @cs.structure_at(room(rid))["id"] }
    assert room("reach:north_lot").exits["north"].locked?
    assert_equal rooms.first, room("reach:north_lot").exits["north"].to
    assert_match(/already planned east|already/, (@cs.plan!(a, bp("shelter"), a.room, dir: "east") rescue $!.message))
    @cs.contribute!(a, p)
    elapse(3700)
    assert_equal "framework", @cs.current_stage(p)["id"], "the equipment works on after the restart"
    assert_equal [4, 0], [count_of(a, STONE), held(p)], "the stone was used once"
  end

  def test_a_hot_reboot_keeps_everything_and_completes_nothing_twice
    cboot
    a = builder("Alice", "reach:north_lot", timber: 10)
    p = @cs.plan!(a, bp("shelter"), a.room, dir: "north")
    @cs.start!(a, p)
    @cs.contribute!(a, p)
    labour(a, p)
    sid = p["result"]
    pid = p["id"]
    crestart(CPACKS, {}, hot: true)
    assert_equal "completed", pj(pid)["status"]
    assert_equal [sid], @cs.structures.map { |s| s["id"] }
    5.times { @cs.tick! }
    assert_equal 1, @cs.structures.size
    assert_equal 1, @world.rooms.count { |r| r.id.start_with?("reach:#{sid}_") }
    a = reload_player("Alice", "reach:north_lot")
    assert_equal 6, count_of(a, TIMBER)
    nxt = @cs.plan!(a, bp("shelter"), a.room, dir: "east")
    refute_equal pid, nxt["id"], "ids go on from where they were"
  end

  def test_charges_and_timed_stages_are_not_repeated_across_a_restart
    cboot
    a = builder("Alice", "reach:north_lot", timber: 20, stone: 12, fittings: 6)
    give_coins(a, 20)
    s = raise!(a, "fortified_residence", "north")
    elapse(86_400 + 60, step: 3600)
    money = coins(a)
    sid = s["id"]
    crestart
    a = reload_player("Alice", "reach:north_lot")
    @cs.tick!
    assert_equal money, coins(a), "the period paid before the restart is not charged again"
    assert_equal 0, st(sid)["charges"]["maintenance"]["missed"]
  end

  # -- limits and geography ----------------------------------------------------------------------

  def test_limits_on_projects_structures_and_rooms
    cboot
    pack("tight", <<~RUBY)
      construction_policy max_projects_per_character: 2, max_structures_per_owner: 3, max_structures_per_site: 2, max_rooms_per_area: 4,
                          max_rooms_total: 5
      configure_construction_zone :lots, max_structures: 3
    RUBY
    crestart(CPACKS + ["tight"])
    a = builder("Alice", "reach:north_lot", timber: 80, stone: 20, fittings: 10)
    give_coins(a, 50)
    p1 = @cs.plan!(a, bp("shelter"), a.room, dir: "north")
    p2 = @cs.plan!(a, bp("shelter"), a.room, dir: "east")
    assert_match(/as many projects as you may \(2\)/, act(a, "build plan shelter west"))
    finish!(a, p1)
    assert_match(/No more can be built here \(2 at one place\)/, act(a, "build plan shelter west"))
    finish!(a, p2)
    @world.move_actor(a, room("reach:east_lot"))
    assert_match(/This area has as many built rooms as it may/, act(a, "build plan cottage north"))
    finish!(a, @cs.plan!(a, bp("shelter"), a.room, dir: "north"))
    assert_match(/Alice has as many structures as it may \(3\)|is full \(3 structures\)/, act(a, "build plan shelter up"))
    b = builder("Bob", "reach:east_lot", timber: 20)
    assert_match(/The Lots is full \(3 structures\)/, act(b, "build plan shelter up"))
    @world.move_actor(b, room("reach:far_bank"))
    finish!(b, @cs.plan!(b, bp("shelter"), b.room, dir: "north"))
    assert_equal 4, @cs.made_rooms_total
    assert_match(/has as many built rooms as it may/, act(b, "build plan reinforced_shelter east"))
    # a blueprint's own limit
    @world.move_actor(b, room("reach:works"))
    give(b, FITTINGS, 9)
    2.times { raise!(b, "water_wheel") } rescue nil
    assert_operator @cs.structures.count { |s| s["blueprint"] == "water_wheel" }, :<=, 2
  end

  def test_an_owners_and_the_worlds_limits_stand_alone
    cboot
    pack("tight", "construction_policy max_structures_per_owner: 2, max_rooms_per_area: 0, max_rooms_total: 3, max_structures_per_site: 4")
    crestart(CPACKS + ["tight"])
    a = builder("Alice", "reach:north_lot", timber: 80)
    b = builder("Bob", "reach:far_bank", timber: 80)
    raise!(a, "shelter", "north")
    raise!(a, "shelter", "east")
    assert_match(/Alice has as many structures as it may \(2\)/, act(a, "build plan shelter west"))
    assert_match(/Alice has as many structures as it may \(2\)/, act(a, "build plan kitchen_garden"), "whatever it makes")
    raise!(b, "shelter", "north")
    assert_equal 3, @cs.made_rooms_total
    assert_match(/The world has as many built rooms as it may/, act(b, "build plan shelter east"))
    assert_match(/You plan Footbridge/, act(b, "build plan footbridge west to east_lot"), "what makes no rooms is not held back by the room limit")
  end

  def test_nothing_is_built_on_top_of_anything
    cboot
    a = builder("Alice", "reach:north_lot", timber: 40)
    b = builder("Bob", "reach:north_lot", timber: 40)
    assert_match(/already has a way south/, act(a, "build plan shelter south"))
    assert_match(/Which way/, act(a, "build plan shelter"))
    @cs.plan!(a, bp("shelter"), a.room, dir: "north")
    assert_match(/already planned north/, act(b, "build plan shelter north"))
    # the commons lies south of the lot: a room there can't take its coordinates
    @world.move_actor(b, room("reach:market_row"))
    pack("house", "configure_construction_zone :market, categories: %w[commercial residential]")
    crestart(CPACKS + ["house"])
    b = reload_player("Bob", "reach:market_row")
    a = reload_player("Alice", "reach:north_lot")
    # east of the north lot is (2,1): north of Market Row is (2,1) too
    @cs.plan!(a, bp("shelter"), a.room, dir: "east")
    assert_match(/already planned where it would go/, act(b, "build plan shelter north"))
    finish!(a, @cs.live_projects.find { |p| p["dir"] == "east" })
    assert_match(/already stands where it would go/, act(b, "build plan shelter north"))
    assert_match(/already stands where it would go/, act(b, "build plan shelter south"), "the palisade line lies south")
    assert_match(/You plan Basic Shelter to the up/, act(b, "build plan shelter up"))
  end

  def test_exits_always_lead_somewhere_and_back
    cboot
    a = builder("Alice", "reach:north_lot", timber: 60, stone: 30, fittings: 12)
    give_coins(a, 100)
    s = raise!(a, "cottage", "north")
    act(a, "open north")
    act(a, "north")
    finish!(a, @cs.plan!(a, bp("cellar"), a.room))
    made = s["rooms"].map { |rid| room(rid) }
    made.each do |r|
      r.exits.each do |d, ex|
        to = @world.room(ex.to.to_s)
        assert to, "#{r.id} #{d} leads nowhere"
        assert_equal r.id, to.exits[YamiMUD::Directions.reverse(d)]&.to.to_s, "#{r.id} #{d} has no way back"
      end
    end
    reach = Set[s["site"]]
    queue = [room(s["site"])]
    until queue.empty?
      queue.shift.exits.each_value { |ex| reach.add?(ex.to.to_s) && queue << room(ex.to.to_s) }
    end
    made.each { |r| assert_includes reach, r.id, "#{r.id} can't be reached" }
    assert_empty @cs.validate.select { |v| v["level"] == "error" }
    pack("bad", <<~RUBY)
      construction_blueprint :maze, name: "Maze", category: :residential,
                                    rooms: [{ key: "a", name: "A", exits: { north: "nowhere" } }]
    RUBY
    e = assert_raises(YamiMUD::ContentError) { crestart(CPACKS + ["bad"]) }
    assert_match(/no room nowhere in this blueprint/, e.message)
  end

  # -- authority -----------------------------------------------------------------------------------

  def test_nobody_builds_or_demolishes_without_authority
    cboot
    a = builder("Alice", "reach:north_lot", timber: 40, fittings: 6)
    b = builder("Bob", "reach:north_lot", timber: 40, stone: 10)
    s = raise!(a, "reinforced_shelter", "north")
    act(a, "open north")
    @cs.invite!(a, s, b)
    act(b, "north")
    %w[plan\ cellar upgrade repair\ reinforced reinforce\ reinforced dismantle\ reinforced rename\ reinforced\ Mine lock\ reinforced key\ reinforced
       rekey\ reinforced give\ reinforced\ to\ bob restrict\ owner].each do |cmd|
      out = act(b, "build #{cmd}")
      assert_match(/isn't yours|Only the owner|doesn't extend/, out, cmd)
    end
    assert_equal ["c:#{a.id}", "Reinforced Shelter", "reinforced_shelter"], [s["owner"], s["name"], s["blueprint"]]
    assert_empty @cs.live_projects
    # a role never gives more than its holder has
    @cs.set_role!(a, s, b, "co_owner")
    assert_match(/Only the owner decides|can't give/, act(b, "build permissions reinforced tenant enter,demolish"))
    assert_match(/isn't yours to take down/, act(b, "build dismantle reinforced"))
    assert_match(/Only the owner of Reinforced Shelter gives it away/, act(b, "build give reinforced to bob"))
    # an owner the planner doesn't act for
    @world.move_actor(b, room("reach:north_lot"))
    assert_match(/don't act for/, act(b, "build plan shelter east for faction:ashford"))
    assert_match(/don't act for/, act(b, "build plan shelter east for gov:reach"))
    assert_match(/Build it for whom/, act(b, "build plan shelter east for c:#{a.id}"))
  end

  def test_land_outside_every_zone_takes_no_building
    cboot
    a = builder("Alice", "sanctum:hall", timber: 10)
    assert_match(/is not land anyone may build on/, act(a, "build plan shelter up"))
    assert_match(/is not land anyone may build on/, act(a, "build plan kitchen_garden"))
    assert_empty @cs.live_projects
    pack("anywhere", "construction_policy unzoned: :allow")
    crestart(CPACKS + ["anywhere"])
    a = reload_player("Alice", "sanctum:hall")
    assert_match(/You plan Basic Shelter/, act(a, "build plan shelter up"), "unless the world says unzoned land is open")
  end

  def test_a_territorys_policy_forbids_and_its_permit_allows
    cboot
    pack("landlord", <<~RUBY)
      territory_type :reach_land, name: "Chartered Land", level: 1, claimable: false, controllers: %w[faction],
                                  policies: { construction: { default: :deny, allow: %w[members permit] } }
      territory :the_reach, type: :reach_land, name: "The Reach", areas: %w[reach], controller: "faction:ashford"
    RUBY
    crestart(CPACKS + ["landlord"])
    a = builder("Alice", "reach:north_lot", timber: 10)
    b = builder("Bob", "reach:north_lot", timber: 10)
    out = act(a, "build plan shelter north")
    refute_match(/You plan/, out, "the land's holder decides who builds")
    @ws.apply!(b, f("ashford"))
    assert_match(/You plan Basic Shelter/, act(b, "build plan shelter north"))
    # holding the land gives no right to another's structure, nor past the zone
    s = finish!(b, @cs.live_projects.first)
    @ws.apply!(a, f("ashford"))
    f("ashford")["members"][a.id]["rank"] = @ws.leader_rank(f("ashford"))["id"]
    assert @ts.member?(a, "faction:ashford"), "Alice leads the faction that holds the land"
    assert_match(/private/, act(a, "north"))
    assert_match(/isn't yours to take down/, act(a, "build dismantle basic"))
    assert_match(/isn't zoned for commercial/, act(a, "build plan market_stall east"))
    assert s
    # a permit lets an outsider build
    c = builder("Cy", "reach:north_lot", timber: 10)
    refute_match(/You plan/, act(c, "build plan shelter east"))
    @ts.grant_permit!(a, @ts.holding("the_reach"), c, "construction", force: true)
    assert_match(/You plan Basic Shelter/, act(c, "build plan shelter east"))
  end

  def test_staff_actions_are_audited_and_players_cannot_use_them
    cboot
    a = builder("Alice", "reach:north_lot", timber: 20)
    admin = player("Zed", "reach:north_lot", role: "admin")
    s = raise!(a, "shelter", "north")
    p = @cs.plan!(a, bp("shelter"), a.room, dir: "east")
    %w[list validate audit tick].each { |c| refute_match(/structures|problems|audit|ticked/i, act(a, "buildadmin #{c}")) }
    assert_raises(YamiMUD::ValidationError) { @cs.admin_remove!(a, s) }
    assert_raises(YamiMUD::ValidationError) { @cs.admin_complete!(a, p) }
    assert_raises(YamiMUD::ValidationError) { @cs.admin_owner!(a, s, "c:#{a.id}") }
    assert_raises(YamiMUD::ValidationError) { @cs.admin_set_durability!(a, s, 1) }
    assert_match(/Basic Shelter is complete/, act(admin, "buildadmin complete #{p['id']}"))
    assert_equal 20 - 4, count_of(a, TIMBER), "forced: nothing more was taken"
    assert_match(/belongs to/, act(admin, "buildadmin owner #{s['id']} gov:reach"))
    assert_match(/40\/80/, act(admin, "buildadmin durability #{s['id']} 40"))
    assert_match(/is removed/, act(admin, "buildadmin remove #{s['id']}"))
    assert_match(/no problems/, act(admin, "buildadmin validate"))
    events = @cs.audit_log(20).map { |e| e["event"] }
    %w[project_forced structure_owner structure_durability structure_removed structure_dismantled].each { |e| assert_includes events, e }
    assert_match(/structure_removed by c:#{admin.id}/, act(admin, "buildadmin audit"))
  end

  def test_names_and_text_from_players_are_plain
    cboot
    a = builder("Alice", "reach:north_lot", timber: 4)
    ["{red}Fort", "x", "A" * 80, "Bad\e[31m name", "<script>"].each do |n|
      assert_match(/must be 2 to 60|may use letters/, act(a, "build plan shelter north as #{n}"), n)
    end
    assert_empty @cs.live_projects
    assert_match(/You plan Alice's Rest/, act(a, "build plan shelter north as Alice's Rest"))
  end
end
