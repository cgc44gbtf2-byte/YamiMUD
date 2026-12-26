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

  # (1.0.23) a reload that can't happen says why at once, never silently later
  def test_reloading_says_what_happens
    boot
    a = archer("Aria", bow: "arena:crossbow", arrows: 0)
    e = assert_raises(ValidationError) { @c.act(a, "reload") }
    assert_equal "You have no bolts to load.", e.message
    q = @world.spawn("arena:bolt", into: a)
    @g.change_item(q) { |g| g["n"] = 3 }
    @c.act(a, "reload")
    run_for(5)
    assert(a.heard.any? { |l| l =~ %r{You load 1 into a crossbow \(1/1\)} }, a.heard.last(3).inspect)
    e = assert_raises(ValidationError) { @c.act(a, "reload") }
    assert_equal "A crossbow is already loaded (1/1).", e.message
    # a bow draws from the quiver: nothing to load, and it says so
    b = archer("Bryn", arrows: 7)
    e = assert_raises(ValidationError) { @c.act(b, "reload") }
    assert_equal "A short bow has no magazine: it fires straight from the arrows you carry (7 left). There is nothing to load.", e.message
    c = char("Cato")
    e = assert_raises(ValidationError) { @c.act(c, "reload") }
    assert_equal "You have nothing to reload.", e.message
    # the bolts go while it is being loaded: told when it would have
    # finished, and the reload is cancelled, not performed or completed
    a2 = archer("Dara", bow: "arena:crossbow", arrows: 0)
    q2 = @world.spawn("arena:bolt", into: a2)
    seen = []
    %i[combat_action_performed combat_action_completed combat_action_cancelled].each do |ev|
      @engine.events.subscribe(ev, owner: :reload_test) { |e| seen << [ev, e[:reason]] if e[:actor].equal?(a2) }
    end
    @c.act(a2, "reload")
    @world.destroy(q2)
    run_for(5)
    assert(a2.heard.any? { |l| l =~ /You have no bolts to load\./ }, a2.heard.last(3).inspect)
    assert_equal [[:combat_action_cancelled, :failed]], seen
  end

  # (1.0.23) a reload loads the weapon it began on: one swapped in meanwhile
  # is left alone, and the reload is cancelled
  def test_a_reload_is_for_the_weapon_it_began_on
    boot
    a = archer("Aria", bow: "arena:crossbow", arrows: 0)
    first = @c.wielded_weapons(a).first
    q = @world.spawn("arena:bolt", into: a)
    @g.change_item(q) { |g| g["n"] = 3 }
    other = @world.spawn("arena:crossbow", into: a)
    @c.act(a, "reload")
    @g.unequip(a, first)
    @g.equip(a, other, force: true)
    run_for(5)
    assert(a.heard.any? { |l| l =~ /You stop reloading: a crossbow is no longer in your hand\./ }, a.heard.last(3).inspect)
    assert_nil Gear::ItemData.get(other)["ld"], "the new one was not loaded"
    assert_nil Gear::ItemData.get(first)["ld"], "nor the one put away"
    assert_equal 3, a.items.select { |i| i.proto_id == "arena:bolt" }.sum { |i| Gear::ItemData.qty(i) }, "no bolts spent"
    # put back in hand before it finishes: it loads
    @g.unequip(a, other)
    @g.equip(a, first, force: true)
    @c.act(a, "reload")
    run_for(5)
    assert_equal ["arena:bolt", 1], Gear::ItemData.get(first)["ld"]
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

  # -- what a blow is called (1.0.x) ----------------------------------------------------

  # A bow's hit is told as the arrow it looses (the arena's short bow and
  # arrows), not by its profile's name ("Your shoot grazes ..."). A
  # weaponless attack with a projectile (the combat pack's firebolt) is
  # told by its projectile's name, never as a "shot", though the action
  # has a range: its burst in the caster's room names it.
  def test_shots_and_spells_are_named_from_their_content
    boot
    a = archer
    w = char("Wren")
    d = npc("arena:dummy")
    shoot(a, d)
    run_for(4)
    said = a.heard.join("\n")
    seen = w.heard.join("\n")
    blow = YamiMUD::Presentation::Narration.blow_words # (1.0.12: any narrated verb)
    avoid = YamiMUD::Presentation::Narration.avoid_words
    assert_match(/Your arrow #{blow}|(?:#{avoid}) your arrow/, said)
    assert_match(/Aria's arrow #{blow}|(?:#{avoid}) Aria's arrow/, seen)
    refute_match(/shoot/i, said + seen)
    @engine.shutdown!
    boot
    mage = char("Mage")
    set_stat(mage, :ability_output, 40)
    set_stat(mage, :energy_control, 40)
    w = char("Wren")
    d1 = npc("arena:dummy")
    d2 = npc("arena:dummy")
    [d1, d2].each { |x| @c.engage(mage, x) }
    @c.hold(mage)
    @c.act(mage, "firebolt", target: d1)
    run_for(6)
    said = mage.heard.join("\n")
    seen = w.heard.join("\n")
    assert_match(/Mage's firebolt #{blow}|Mage's firebolt/i, seen, "the burst in the room is the caster's firebolt")
    assert_match(/Your firebolt|firebolt/i, said)
    refute_match(/\bshot\b/, said + seen, "a spell is never a shot")
    prof = @c.attack_profile(mage, @c.action_def("firebolt"))
    act = Struct.new(:defn, :profile, :name).new(@c.action_def("firebolt"), prof, "Firebolt")
    assert_equal "firebolt", @c.strike_noun(act), "with the action's range in its profile"
    @engine.shutdown!

    # A spell whose projectile has a name of its own is told by it.
    pack("frostlance", <<~RUBY)
      projectile_type :frost, noun: "lance of frost", behavior: :direct, speed: 45, visibility: 95, sound: 40, pattern: :blast
      combat_action :frost_lance, name: "Frost lance", category: :special, kind: :attack, uses: :none, projectile: :frost,
                                  range: { rooms: 3, effective: 2 }, prep: 0.8, cooldown: 4,
                                  damage: [{ type: "cold", base: [6, 12], stat: { ability_output: 1.0 } }], costs: { energy: 5 }, order: 90
    RUBY
    boot(PACKS + %w[frostlance])
    mage = char("Mage")
    set_stat(mage, :ability_output, 40)
    w = char("Wren")
    d1 = npc("arena:dummy")
    d2 = npc("arena:dummy")
    [d1, d2].each { |x| @c.engage(mage, x) }
    @c.hold(mage)
    @c.act(mage, "frost_lance", target: d1)
    run_for(6)
    seen = w.heard.join("\n")
    assert_match(/Mage's lance of frost/, seen)
    refute_match(/\bshot\b|Mage's frost lance/, seen + mage.heard.join("\n"))
    @engine.shutdown!

    # A creature's natural ranged attack (the arena wolf, given a spit by a
    # pack) is no weapon either: its projectile names it, not "shot".
    pack("venom", <<~RUBY)
      configure_weapon_class :natural do # (a block replaces the profiles: the pack's own two, and a spit)
        profile :claw, damage: [2, 6], types: %w[slashing], interval: 1.5, reach: 0.5
        profile :bite, damage: [3, 7], types: %w[piercing], interval: 2.0, reach: 0.3
        profile :spit, damage: [2, 4], types: %w[piercing], range: [1, 12], interval: 2.0
      end
      projectile_type :venom, noun: "gob of venom", behavior: :direct, speed: 20, visibility: 90, sound: 20, pattern: :blast
      combat_action :spit, name: "Spit", category: :natural_attack, kind: :attack, uses: :natural, profile: "spit",
                           projectile: :venom, range: { rooms: 2 }, prep: 0.5, order: 91
    RUBY
    boot(PACKS + %w[venom])
    wolf = npc("arena:wolf")
    w = char("Wren")
    d1 = npc("arena:dummy")
    d2 = npc("arena:dummy")
    prof = @c.attack_profile(wolf, @c.action_def("spit"))
    assert_equal "natural", prof["source"]
    assert prof["range"], "a natural profile with a range"
    act = Struct.new(:defn, :profile, :name).new(@c.action_def("spit"), prof, "Spit")
    assert_equal "gob of venom", @c.strike_noun(act)
    [d1, d2].each { |x| @c.engage(wolf, x) }
    @c.hold(wolf)
    @c.act(wolf, "spit", target: d1)
    run_for(6)
    seen = w.heard.join("\n")
    assert_match(/wolf's gob of venom/, seen)
    refute_match(/\bshot\b/, seen)
  end

  # An area attack made in the room is seen for what it is and who made
  # it, by its target, its maker and onlookers; one arriving from another
  # room stays anonymous.
  def test_an_area_attack_names_its_maker_in_the_room_only
    boot
    caster = char("Mage")
    set_stat(caster, :strength, 40)
    watcher = char("Wren")
    d = npc("arena:dummy")
    d2 = npc("arena:dummy")
    @c.engage(caster, d)
    @c.engage(caster, d2)
    @c.hold(caster)
    @c.act(caster, "shockwave", target: d)
    run_for(4)
    mine = caster.heard.join("\n")
    seen = watcher.heard.join("\n")
    assert_match(/Your shockwave #{YamiMUD::Presentation::Narration.blow_words} (?:a )?(?:training )?dummy|dummy (?:dodges|blocks|parries|twists away from|turns aside) your shockwave|Your shockwave (?:misses|goes wide)|Your shockwave finds only air/i, mine)
    assert_match(/Mage's shockwave/i, seen, "onlookers see who made it (1.0.12: an ability by its name, Shockwave)")
    refute_match(/The attack/, seen + mine)
    # without the appearance system, combat's own rule: a hidden maker's
    # area attack isn't put to their name
    hidden_from = watcher.heard.size
    caster.set_flag("hidden")
    run_for(10)
    @c.act(caster, "shockwave", target: d2)
    run_for(4)
    later = watcher.heard[hidden_from..].join("\n")
    refute_match(/Mage's shockwave/, later)
    assert_match(/The attack/, later)
    @engine.shutdown!
    boot
    mage = char("Mage")
    set_stat(mage, :ability_output, 40)
    set_stat(mage, :energy_control, 40)
    far = char("Far", room_id: lane(2))
    center = npc("arena:dummy", room_id: lane(2))
    @c.engage(mage, center)
    @c.hold(mage)
    @c.act(mage, "firebolt", target: center)
    run_for(6)
    refute_match(/Mage/, far.heard.join("\n"), "a blow from another room doesn't name its maker")
  end
end
