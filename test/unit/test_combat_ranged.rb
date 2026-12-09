# frozen_string_literal: true

require "test_helper"
require_relative "../combat_support"

# Phase 3: cross-room targeting, range, line of sight and line of effect,
# projectiles (travel, collision, moving targets, homing, interception,
# deflection, expiry, ownership), ammunition, thrown weapons, area attacks
# and restrictions. The arena's shooting lane: yard - lane1 - lane2 -
# lane3 =gate= lane4 - lane5 =window= lane6, a nook north of lane2, a safe
# infirmary north of the yard.
class TestCombatRanged < Minitest::Test
  include CombatSupport

  def archer(name = "Aria", bow: "arena:short_bow", arrows: 10, room_id: "arena:yard")
    a = char(name, room_id: room_id)
    %i[perception speed reflexes].each { |s| set_stat(a, s, 30) }
    wield(a, bow)
    if arrows.positive?
      q = @world.spawn("arena:arrow", into: a)
      @g.change_item(q) { |g| g["n"] = arrows }
    end
    a
  end

  def arrows(e) = e.items.select { |i| i.proto_id == "arena:arrow" }.sum { |i| Gear::ItemData.qty(i) }
  def lane(n) = "arena:lane#{n}"

  def shoot(a, t)
    @c.engage(a, t) unless @c.hostile?(a, t)
    @c.hold(a)
    @c.hold(t)
    @c.act(a, "shoot", target: t)
  end

  # -- seeing and reaching ------------------------------------------------------------

  def test_scan_and_range_along_a_straight_line
    boot
    a = archer
    d2 = npc("arena:dummy", room_id: lane(2))
    d4 = npc("arena:dummy", room_id: lane(4))
    seen = @c.scan(a, "east").map { |n, r, who, _| [n, r.id, who.map(&:id)] }
    assert_includes seen, [2, lane(2), [d2.id]]
    assert_includes seen, [4, lane(4), [d4.id]]
    assert_equal 2, @c.distance_rooms(a, d2)
    err = assert_raises(ValidationError) { shoot(a, d4) }
    assert_match(/too far/, err.message, "a short bow reaches three rooms")
    @engine.shutdown!
    boot
    b = archer("Bo", bow: "arena:longbow")
    d4 = npc("arena:dummy", room_id: lane(4))
    assert shoot(b, d4), "a longbow reaches five"
  end

  def test_no_shooting_round_corners_or_through_a_window
    boot
    a = archer
    nook = npc("arena:dummy", room_id: "arena:nook")
    err = assert_raises(ValidationError) { shoot(a, nook) }
    assert_match(/can't see/, err.message, "the nook is reachable on foot, not by a straight shot")
    b = archer("Bo", bow: "arena:longbow", room_id: lane(2))
    behind = npc("arena:dummy", room_id: lane(6))
    seen = @c.scan(b, "east", 5).flat_map { |_, _, who, _| who }
    assert_includes seen, behind, "seen through the window (line of sight)"
    err = assert_raises(ValidationError) { shoot(b, behind) }
    assert_match(/window is in the way/, err.message, "but not reached (line of effect)")
  end

  def test_hidden_exits_reveal_nothing
    boot
    a = archer
    npc("arena:dummy", room_id: lane(1))
    room.get_exit("east").set_flag("secret")
    assert_empty @c.scan(a, "east"), "an undiscovered secret way shows nothing beyond it"
  end

  # -- projectiles ---------------------------------------------------------------------

  def test_an_arrow_travels_room_by_room_and_hits
    boot
    a = archer
    d = npc("arena:dummy", room_id: lane(2))
    watcher = char("Wat", room_id: lane(1))
    set_stat(watcher, :perception, 60)
    hp0 = hp(d)
    shoot(a, d)
    run_for(0.6) # execution (0.56 s at Speed 30), then 0.25 s a room
    p = @c.projectiles.first
    assert p, "a projectile in flight"
    assert_equal [a.id, a.id, "arena:yard"], p.values_at(:combatant, :controller, :origin)
    assert_equal 9, arrows(a), "the arrow left the quiver when the shot was committed"
    run_for(3)
    assert_empty @c.projectiles
    assert(watcher.heard.any? { |l| l.include?("whistles through the room from the west") }, "seen passing through")
    e = @c.history(a).last
    assert_equal 2, e["rooms"]
    assert e["projectile"]
    assert_operator hp(d), :<, hp0 if e["final"].to_f.positive?
    assert(a.heard.any? { |l| l.include?("You release an arrow toward the east") })
  end

  def test_a_door_shut_in_flight_stops_the_arrow
    boot
    a = archer("Aria", bow: "arena:longbow")
    d = npc("arena:dummy", room_id: lane(4))
    hp0 = hp(d)
    ended = []
    @engine.events.subscribe(:combat_projectile_expired) { |e| ended << e[:reason] }
    shoot(a, d)
    run_for(0.55)
    @world.room(lane(3)).get_exit("east").set_flag("closed")
    run_for(5)
    assert_equal hp0, hp(d), "the gate took it"
    assert_equal [:obstacle], ended, "checked again at the doorway, not at launch"
    assert_equal 0, @c.stats[:strikes].to_i
    assert_operator @world.room(lane(3)).get_exit("east").damage.to_i, :>, 0, "a door with durability is damaged"
  end

  def test_a_target_that_moves_away_is_missed_and_homing_follows
    boot
    a = archer
    d = npc("arena:dummy", room_id: lane(2))
    hp0 = hp(d)
    shoot(a, d)
    run_for(0.55)
    @world.move_actor(d, @world.room("arena:nook"), silent: true)
    run_for(4)
    assert_equal hp0, hp(d), "an ordinary arrow keeps its line and misses"
    @engine.shutdown!
    pack("seek", "configure_combat_action :shoot, projectile: :seeker\n")
    boot(PACKS + %w[seek])
    a = archer
    d = npc("arena:dummy", room_id: lane(2))
    shoot(a, d)
    run_for(0.55)
    @world.move_actor(d, @world.room(lane(3)), silent: true)
    run_for(6)
    assert_operator @c.stats[:strikes], :>=, 1, "the seeker turned to follow (within its tracking)"
    assert @c.history(a).any? { |e| e["target"] == d.id }
  end

  def test_projectiles_keep_their_launch_identity
    boot
    pilot = char("Pilot")
    a = archer("Gunner")
    @c.control(pilot, a)
    d = npc("arena:dummy", room_id: lane(2))
    @c.engage(pilot, d)
    @c.hold(a)
    @c.act(pilot, "shoot", target: d)
    run_for(0.6)
    p = @c.projectiles.first
    assert p
    assert_equal [pilot.id, a.id], p.values_at(:controller, :combatant)
    @c.release_control(pilot)
    @c.gone(pilot)
    wield(a, "armory:steel_sword") rescue nil # rubocop:disable Style/RescueModifier
    run_for(4)
    e = @c.history(a).last
    assert_equal pilot.id, e["controller"], "resolved for its launcher, though control ended"
    assert_equal a.id, e["combatant"]
  end

  def test_interception_deflection_and_expiry
    boot
    a = archer
    d = npc("arena:dummy", room_id: lane(1))
    g = char("Gil", room_id: lane(1))
    set_stat(g, :reflexes, 300)
    set_stat(g, :perception, 300)
    g.fighter = nil
    @c.fighter(g).guarding = d
    pack_random = @c.policy("random")
    assert pack_random
    20.times do
      break if @c.stats[:intercepts].to_i.positive?

      shoot(a, d) rescue nil # rubocop:disable Style/RescueModifier
      run_for(3)
    end
    assert_operator @c.stats[:intercepts].to_i, :>=, 1, "a guard steps in front of the arrow"
    @engine.shutdown!
    pack("short", "configure_projectile_type :arrow, lifetime: 0.3\n")
    boot(PACKS + %w[short])
    a = archer("Aria", bow: "arena:longbow")
    d = npc("arena:dummy", room_id: lane(4))
    expired = []
    @engine.events.subscribe(:combat_projectile_expired) { |e| expired << e[:reason] }
    shoot(a, d)
    run_for(5)
    assert_includes expired, :lifetime, "no projectile lives forever"
  end

  def test_out_of_ammunition_spends_nothing
    boot
    a = archer("Aria", arrows: 0)
    d = npc("arena:dummy", room_id: lane(1))
    st = sta(a)
    shoot(a, d)
    run_for(2)
    assert_equal st, sta(a), "no arrows: the shot is not committed, its stamina released"
    assert_empty @c.projectiles
    assert(a.heard.any? { |l| l =~ /no arrows/ })
  end

  def test_recovered_arrows_are_never_more_than_were_shot
    boot
    a = archer("Aria", arrows: 30)
    d = npc("arena:dummy", room_id: lane(1))
    @rpg.set_resource(d, :health, 60)
    20.times do
      break unless d.world && @c.alive?(d)

      shoot(a, d) rescue nil # rubocop:disable Style/RescueModifier
      run_for(3)
      @rpg.set_resource(d, :health, 60) if d.world
    end
    shot = 30 - arrows(a)
    lying = @world.room(lane(1)).items.select { |i| i.proto_id == "arena:arrow" }.sum { |i| Gear::ItemData.qty(i) }
    stuck = d.world ? arrows(d) : 0
    assert_operator shot, :>, 0
    assert_operator lying + stuck, :<=, shot
    assert_equal @c.stats[:ammo_recovered].to_i, lying + stuck
  end

  def test_a_thrown_knife_lands_where_it_ends
    boot
    a = char
    knife = @world.spawn("arena:throwing_knife", into: a)
    @g.equip(a, knife, force: true)
    d = npc("arena:dummy", room_id: lane(1))
    @c.engage(a, d)
    @c.hold(a)
    @c.hold(d)
    @c.act(a, "throw", target: d, item: knife)
    run_for(4)
    refute_equal a, knife.location, "it left the thrower's hand"
    assert_equal @world.room(lane(1)), knife.location, "and lies where it ended"
    refute knife.flag?("no_take")
    assert_equal 1, @world.each_entity.count { |e| e.equal?(knife) }
    refute Gear::ItemData.worn?(knife), "a thrown weapon isn't worn by anyone any more"
    assert_empty @g.worn_items(a)
  end

  def test_a_crippled_hand_lets_go_of_its_weapon
    boot
    a = char
    sword = @world.spawn("arena:javelin", into: a)
    @g.equip(a, sword, force: true)
    assert Gear::ItemData.worn?(sword)
    @c.apply_injury(a, @c.defs.all(:injury)["fracture"], part: "hands", type: "blunt")
    refute Gear::ItemData.worn?(sword), "the hand can't hold it"
    assert_equal a, sword.location, "it is kept"
    assert(a.heard.any? { |t| t.include?("no longer hold") }) if a.respond_to?(:heard)
  end

  # -- area attacks and restrictions ---------------------------------------------------

  def test_a_burst_covers_neighbouring_rooms_with_falloff_but_not_safe_ones
    boot
    caster = char("Mage")
    set_stat(caster, :ability_output, 40)
    set_stat(caster, :energy_control, 40)
    near = npc("arena:dummy", room_id: lane(1))
    center = npc("arena:dummy", room_id: lane(2))
    far = npc("arena:dummy", room_id: lane(3))
    @c.engage(caster, center)
    @c.engage(caster, near)
    @c.engage(caster, far)
    @c.hold(caster)
    @c.act(caster, "firebolt", target: center)
    run_for(6)
    hits = @c.history(caster, 20).select { |e| e["combatant"] == caster.id && e["final"].to_f.positive? }
    assert_operator hits.map { |e| e["target"] }.uniq.size, :>=, 2, "the burst reached more than the target"
    rooms = @c.pattern_rooms(@c.defs.pattern("blast"), room)
    refute(rooms.any? { |r, _| r.id == "arena:infirmary" }, "safe rooms are left out")
  end

  def test_cross_room_attacks_obey_pvp_and_safe_zones
    boot
    a = archer
    other = char("Bram", room_id: lane(2))
    err = assert_raises(ValidationError) { shoot(a, other) }
    assert_match(/players/, err.message)
    s = npc("arena:dummy", room_id: "arena:infirmary")
    err = assert_raises(ValidationError) { @c.engage(a, s) }
    assert_match(/safe/, err.message)
  end

  def test_an_npc_answers_an_attack_from_out_of_reach
    boot
    a = archer
    wolf = npc("arena:wolf", room_id: lane(2))
    shoot(a, wolf)
    @c.fighter(wolf).auto = true
    run_for(12)
    refute_equal lane(2), wolf.room&.id, "the wolf went after its attacker" if wolf.world
  end
end
