# frozen_string_literal: true

require "test_helper"
require "vehicle_support"

# Stabilization of combat and vehicles (0.15.1): randomized operation
# sequences with invariants checked after every step (no crash, no stale
# reference, no duplicate, consistent control and engagements, resources in
# bounds), and the edge cases those runs and reviews turned up.
#
# FUZZ_SEEDS=20 FUZZ_OPS=1000 rake test widens the randomized runs.
class TestStability < Minitest::Test
  include VehicleSupport

  SEEDS = (1..(ENV["FUZZ_SEEDS"] || 4).to_i).to_a.freeze
  STEPS = (ENV["FUZZ_OPS"] || 300).to_i

  def test_combat_survives_random_operations
    hits = SEEDS.sum do |seed|
      n = run_combat_fuzz(seed, STEPS)
      teardown_engine
      n
    end
    assert_operator hits, :>, 20, "the runs must actually fight"
  end

  def test_vehicles_survive_random_operations
    done = Hash.new(0)
    SEEDS.each do |seed|
      run_vehicle_fuzz(seed, STEPS).each { |op, n| done[op] += n }
      teardown_engine
    end
    %i[drive gun ram dock wreck reload fight_then_board kill_pilot flee].each do |op|
      assert_operator done[op], :>, 0, "the runs never managed to #{op}"
    end
  end

  def test_equipment_survives_random_operations
    done = Hash.new(0)
    crafted = 0
    SEEDS.each do |seed|
      ops, made = run_gear_fuzz(seed, STEPS)
      ops.each { |op, n| done[op] += n }
      crafted += made
      teardown_engine
    end
    %i[equip unequip give put take split socket salvage kill_npc kill_char quit reload].each do |op|
      assert_operator done[op], :>, 0, "the runs never managed to #{op}"
    end
    assert_operator crafted, :>, 0, "the runs must finish some crafting"
  end

  def test_world_building_survives_random_operations
    done = Hash.new(0)
    SEEDS.each do |seed|
      run_world_fuzz(seed, STEPS).each { |op, n| done[op] += n }
      teardown_engine
    end
    %i[dig link redit_delete draft_start draft_publish revision_rollback clone generate zdelete area_zone].each do |op|
      assert_operator done[op], :>, 0, "the runs never managed to #{op}"
    end
  end

  def teardown_engine
    @engine.shutdown! if @engine && @engine.state != :stopped
    @engine = nil
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0.0
  end

  # -- fights at random ------------------------------------------------------------------

  ARENA_ROOMS = %w[arena:yard arena:yard arena:yard arena:lane1 arena:lane2 arena:ring arena:infirmary].freeze
  COMBAT_OPS = %i[attack attack attack shoot throw flee disengage block parry dodge counter grapple escape defend stance surrender
           move kill destroy spawn save reload perform aim approach retreat heal assist wield].freeze

  def combat_invariant!
    @c.engagements.each do |e|
      e.actors.each do |a|
        assert a.world, "engagement #{e.id} holds a gone #{a.name}"
        assert_equal e, a.fighter&.engagement, "#{a.name} in #{e.id} but its fighter says #{a.fighter&.engagement&.id.inspect}"
      end
    end
    @world.each_entity do |x|
      f = x.respond_to?(:fighter) && x.fighter or next
      if f.engagement
        assert f.engagement.member?(x), "#{x.name}'s fighter points at #{f.engagement.id} which doesn't list it"
        assert @c.engagements.include?(f.engagement), "#{x.name} engaged in an ended engagement"
      end
      if f.current
        refute f.current.cancelled, "#{x.name} holds a cancelled act as current"
      end
      next unless @rpg.block(x)
      @rpg.block(x).resource_ids.each do |r|
        v = @rpg.resource_value(x, r).to_f
        mx = @rpg.resource_max(x, r).to_f
        assert v.finite? && v >= -0.001 && v <= mx + 0.001, "#{x.name} #{r} #{v}/#{mx}"
        assert_operator @rpg.block(x).reserved(r), :<=, mx + 0.001, "#{x.name} #{r} reserved too much"
      end
    end
    ids = @world.each_entity.map(&:id)
    assert_equal ids.size, ids.uniq.size
  end

  def run_combat_fuzz(seed, n)
    rng = Random.new(seed)
    boot
    people = %w[Aria Bram Cato].map { |n| char(n, room_id: ARENA_ROOMS.sample(random: rng)) }
    npcs = Array.new(5) { npc(%w[arena:sparrer arena:wolf arena:archer arena:coward arena:dummy].sample(random: rng), room_id: ARENA_ROOMS.sample(random: rng)) }
    all = -> { (people + npcs).select(&:world) }
    log = []
    hits = [0]
    @engine.events.subscribe(:combat_damage_applied, owner: :fz) { hits[0] += 1 }
    okc = Hash.new(0)
    n.times do |i|
      op = COMBAT_OPS.sample(random: rng)
      a = all.call.sample(random: rng)
      t = (all.call - [a]).sample(random: rng)
      log << "#{i} #{op} #{a&.name} #{t&.name}"
      begin
        case op
        when :attack then a && t && (rng.rand < 0.5 && !t.room.equal?(a.room) && @world.move_actor(a, t.room, silent: true)); a && t && (t.room.equal?(a.room) ? (@c.engage(a, t); @c.act(a, "attack", target: t)) : @c.act(a, "shoot", target: t))
        when :shoot then a && t && @c.act(a, "shoot", target: t)
        when :throw then a && t && @c.act(a, "throw", target: t)
        when :flee then a && @c.act(a, "flee")
        when :disengage then a && @c.act(a, "disengage")
        when :block, :parry, :dodge, :counter, :escape, :aim, :approach, :retreat then a && @c.act(a, op.to_s, target: t)
        when :grapple then a && t && @c.act(a, "grapple", target: t)
        when :defend, :stance then a && @c.set_stance(a, %w[dodge block parry none].sample(random: rng)) rescue nil
        when :surrender then a && @c.act(a, "surrender")
        when :perform then a && t && @c.act(a, %w[heavy quick kick punch bite].sample(random: rng), target: t)
        when :move then a && (dest = @world.room(a.room.exits.values.sample(random: rng)&.to.to_s)) && @world.move_actor(a, dest)
        when :kill then a && @rpg.consume(a, :health, 1000, partial: true, reason: :fuzz) && @c.check_defeat(a, by: t, act: nil)
        when :heal then a && @rpg.set_resource(a, :health, @rpg.resource_max(a, :health), reason: :fuzz)
        when :destroy then (x = npcs.select(&:world).sample(random: rng)) && @world.destroy(x)
        when :spawn then npcs << npc(%w[arena:sparrer arena:wolf arena:archer].sample(random: rng), room_id: ARENA_ROOMS.sample(random: rng))
        when :wield then a && wield(a, %w[armory:steel_sword arena:short_bow arena:throwing_knife arena:javelin].sample(random: rng))
        when :assist then a && t && @c.act(a, "assist", target: t) rescue nil
        when :save then @engine.save_all!
        when :reload
          @engine.save_all!; @engine.shutdown!; boot
          people = people.map { |c| char(c.name, room_id: (c.room&.id || "arena:yard")) }
          npcs = npcs.filter_map { |x| @world.find(x.id) }
          @engine.events.subscribe(:combat_damage_applied, owner: :fz) { hits[0] += 1 }
        end
        okc[op] += 1
      rescue ValidationError, RPG::InsufficientResource, CommandError, ArgumentError => e
        raise if e.is_a?(ArgumentError) && !e.message.match?(/unknown|missing|wrong number/)
        nil
      rescue StandardError => e
        flunk "#{e.class}: #{e.message}\n#{e.backtrace.first(8).join("\n")}\n--- last ops:\n#{log.last(8).join("\n")}"
      end
      run_for(rng.rand * 3)
      begin
        combat_invariant!
      rescue Minitest::Assertion => e
        flunk "#{e.message}\n--- last ops:\n#{log.last(10).join("\n")}"
      end
    end
    hits[0]
  end

  # -- vehicles, mounts and fights at random ----------------------------------------

  VEHICLE_OPS = %i[board leave pilot drive navigate power_on power_off gun ram wreck dock undock eject destroy spawn hurt_occ hurt_v save reload kill_pilot tow park unpark install flee attack_vehicle remote release order fight_then_board fight_then_board].freeze
  def vehicle_invariant!
    @v.vehicles.each do |v|
      assert v.world, "indexed vehicle gone #{v.id}"
      (@v.vd(v)["occ"] || {}).each do |pos, refs|
        refs.each do |r|
          o = @v.resolve(r)
          next unless o # offline character
          assert_equal v, @v.vehicle_of(o), "#{o.name} listed in #{v.name}/#{pos} but aboard #{@v.vehicle_of(o)&.name.inspect}"
          assert_equal pos, o.aboard && o.aboard["p"]
        end
      end
      if (c = @v.controller(v))
        assert c.world, "controller gone"
      end
    end
    @v.instance_variable_get(:@aboard).each do |o, v|
      assert o.world, "aboard map holds a gone occupant"
      assert v.world, "aboard map holds a gone vehicle"
      assert_includes @v.occupant_refs(v), @v.ref(o)
    end
    @v.vehicles.each do |v|
      if (k = @v.interior_key(v))
        assert @world.areas[k], "#{v.name} lost its interior #{k}"
      end
      if (d = @v.vd(v)["dock"])
        c = @v.vehicle(d)
        assert c, "#{v.name} docked in a gone carrier"
        assert_equal c, @v.vehicle_of_room(v.room), "#{v.name} docked but not in its carrier"
      end
      refute_includes @v.carriers(v), v
      if @c.enabled? && (cb = @c.controller_of(v, own: false))
        assert_equal cb, @v.controller(v), "combat control (#{cb.name}) and vehicle control (#{@v.controller(v)&.name.inspect}) disagree on #{v.name}"
      end
    end
    @world.each_entity do |e|
      next unless e.respond_to?(:aboard) && e.aboard && !e.is_a?(Character)
      assert @v.vehicle(e.aboard["v"]), "#{e.name} aboard a gone vehicle"
    end
    @world.players.each do |ch|
      next unless ch.aboard
      v = @v.vehicle(ch.aboard["v"])
      assert v && @v.vehicle_of(ch).equal?(v), "#{ch.name} has a stale aboard link"
    end
    @v.instance_variable_get(:@aboard).each_key do |o|
      next unless @v.shielded?(o)
      refute @c.engaged?(o), "#{o.name} is enclosed in a vehicle but still engaged as a person"
    end
    ids = @world.each_entity.map(&:id) rescue nil
    assert_equal ids.size, ids.uniq.size, "duplicate entity ids" if ids
  end
  def run_vehicle_fuzz(seed, n)
    rng = Random.new(seed)
    vboot
    people = %w[Aria Bram Cato Dana].map { |n| vchar(n, %w[yard garage mechbay runway].sample(random: rng)) }
    npcs = Array.new(4) { @world.spawn("arena:sparrer", into: mp(%w[yard garage mechbay runway].sample(random: rng))) }
    actors = -> { (people + npcs).select(&:world) }
    protos = %w[jeep motorcycle war_mech corvette starfighter drone horse tank]
    6.times { |i| vspawn(protos[i % protos.size], %w[yard garage mechbay runway].sample(random: rng)) }
    log = []
    okc = Hash.new(0)
    n.times do |i|
      op = VEHICLE_OPS.sample(random: rng)
      vs = @v.vehicles
      v = vs.sample(random: rng)
      a = actors.call.sample(random: rng)
      log << "#{i} #{op} #{v&.name} #{a&.name}"
      begin
        case op
        when :board then next unless v; (a.move_to(v.room) rescue @world.move_actor(a, v.room, silent: true)) if v&.room && !@v.vehicle_of(a); @v.set_owner(v, a) unless @v.own(v)["o"]; @v.share(v, @v.resolve(@v.own(v)["o"]) || a, a, "all") rescue nil; @v.board(a, v, by: :staff)
        when :pilot then v && @v.set_owner(v, a) && @v.board(a, v, want: "control")
        when :leave then @v.leave(a)
        when :drive then (x = @v.vehicle_of(a)) && @v.drive(x, %w[north south east west up down].sample(random: rng), by: a)
        when :navigate then v && @v.navigate(v, [mp(%w[yard garage road1 road2 field runway sky].sample(random: rng))])
        when :power_on then @v.power_on(v) if v && !@v.biological?(v)
        when :power_off then v && @v.power_off(v)
        when :gun then (x = @v.vehicle_of(a)) && @v.gun(a, (x.room.contents.select { |c| c.is_a?(Actor) || c.is_a?(Vehicle) } - [x, a]).sample(random: rng) || a)
        when :ram then (x = @v.vehicle_of(a)) && (t = (x.room.contents.select { |c| c.is_a?(Actor) || c.is_a?(Vehicle) } - [x, a] - @v.occupants_of(x)).sample(random: rng)) && @v.ram(a, x, t)
        when :wreck then @v.wreck!(v) if v && !@v.biological?(v)
        when :dock then (c = vs.find { |x| @v.interior_def(x) }) && @v.dock(v, c)
        when :undock then v && @v.undock(v)
        when :eject then @v.eject(a)
        when :destroy then @world.destroy(v) if v
        when :spawn then vspawn(protos.sample(random: rng), %w[yard garage mechbay runway].sample(random: rng))
        when :hurt_occ then (x = @v.vehicle_of(a)) && @v.occupant_damage(x, 500, Struct.new(:part).new("cockpit"), { act: nil, hit: i })
        when :hurt_v then v && (r = @v.vital_for(v) || "health") && @rpg.block(v)&.has_resource?(r) && @rpg.consume(v, r, 300, partial: true, reason: :fuzz) && @c.check_defeat(v, by: nil, act: nil)
        when :kill_pilot then @rpg.block(a)&.has_resource?("health") && @rpg.consume(a, :health, 500, partial: true, reason: :fuzz) && @c.check_defeat(a, by: nil, act: nil)
        when :save then @engine.save_all!
        when :tow then (x = @v.vehicle_of(a)) && v && @v.tow(a, x, v)
        when :park then @v.park(a, v) if v
        when :unpark then @v.unpark(a, v) if v
        when :install then (x = @v.vehicle_of(a)) && @v.install(a, x, @world.spawn("motorpool:machine_gun", into: a))
        when :flee then (x = @v.vehicle_of(a)) && @c.act(a, "flee", dir: %w[north south east west].sample(random: rng))
        when :fight_then_board then w = @world.spawn("arena:wolf", into: a.room); @c.engage(w, a); tick(1); v && v.room.equal?(a.room) && (@v.set_owner(v, a); @v.board(a, v, want: "control"))
        when :attack_vehicle then v && (t = (v.room.actors - @v.occupants_of(v)).sample(random: rng)) && @c.engage(t, v)
        when :remote then v && @v.set_owner(v, a) && @v.remote_control(a, v)
        when :release then @v.release_remote(a)
        when :order then v && @v.autonomy_def(v) && (@v.set_owner(v, a); @v.order(a, v, %w[follow patrol return hold].sample(random: rng), target: a, rooms: [mp("yard"), mp("road1")]))
        when :reload
          @engine.save_all!; @engine.shutdown!; vboot
          people = people.map { |c| x = Character.new(id: c.id, name: c.name, account_name: c.account_name); @world.place_character(x, @world.room(c.room&.id.to_s) || mp("yard")) rescue nil; @rpg.ensure_stats(x); @engine.events.publish(:character_login, character: x); x }
          npcs = npcs.filter_map { |x| @world.find(x.id) }
        end
        okc[op] += 1
      rescue ValidationError, RPG::InsufficientResource, YamiMUD::CommandError
        nil
      rescue StandardError => e
        flunk "#{e.class}: #{e.message}\n#{e.backtrace.first(8).join("\n")}\n--- last ops:\n#{log.last(8).join("\n")}"
      end
      tick(rng.rand * 3)
      begin
        vehicle_invariant!
      rescue Minitest::Assertion => e
        flunk "#{e.message}\n--- last ops:\n#{log.last(10).join("\n")}"
      end
    end
    okc
  end

  # -- edge cases ---------------------------------------------------------------------------

  def test_a_knocked_out_pilot_lets_go_and_a_dead_one_leaves
    vboot
    a = vchar("Aria", "mechbay")
    m = vspawn("war_mech", "mechbay", owner: a)
    @v.board(a, m, want: "control")
    @rpg.consume(a, :health, 1000, partial: true, reason: :test)
    @c.check_defeat(a, by: nil, act: nil)
    assert_nil @v.controller(m), "no one drives while defeated"
    assert_equal m, @v.vehicle_of(a), "the seat is kept"
    refute_equal m, @c.combatant_of(a)
    assert_raises(ValidationError) { @v.retake_control(a) }
    tick(200) # the death policy moves the body on
    assert_nil @v.vehicle_of(a)
    assert_nil a.aboard
    refute_includes @v.occupant_refs(m), @v.ref(a)
  end

  def test_retaking_the_controls_from_ones_own_seat
    vboot
    a = vchar("Aria", "garage")
    j = vspawn("jeep", "garage", owner: a)
    @v.board(a, j, want: "control")
    @v.release_control(a, j)
    assert_nil @v.controller(j)
    assert_match(/take the controls/, cmd(a, "pilot"))
    assert_equal a, @v.controller(j)
  end

  def test_a_wrecked_carrier_keeps_docked_crews_aboard_and_loses_nothing
    vboot
    a = vchar("Aria", "runway")
    b = vchar("Bram", "runway")
    ship = vspawn("corvette", "runway", owner: a)
    f = vspawn("starfighter", "runway", owner: b)
    @v.dock(f, ship)
    @world.move_actor(b, f.room, silent: true)
    @v.board(b, f, want: "control")
    crate = @world.spawn("motorpool:apple", into: @v.interior_room(ship, "cargo"))
    @v.wreck!(ship)
    assert_equal mp("runway"), f.room
    assert_nil @v.vd(f)["dock"]
    assert_equal f, @v.vehicle_of(b), "the fighter's pilot stays in the cockpit"
    assert_equal mp("runway"), b.room
    assert crate.world
    assert_equal mp("runway"), crate.location
  end

  def test_a_vehicle_breaks_off_a_melee_by_fleeing_with_everyone_aboard
    vboot
    a = vchar("Aria", "yard")
    b = vchar("Bram", "yard")
    j = vspawn("jeep", "yard", owner: a)
    @v.share(j, a, b, "board")
    @v.board(a, j, want: "control")
    @v.board(b, j)
    @v.power_on(j, by: a)
    wolf = @world.spawn("arena:wolf", into: mp("yard"))
    @c.engage(wolf, j)
    err = assert_raises(ValidationError) { @v.drive(j, "north", by: a) }
    assert_match(/flee/, err.message)
    # The flee may fail a roll: try until it works.
    10.times do
      break unless j.room.equal?(mp("yard"))

      @c.act(a, "flee") rescue nil # rubocop:disable Style/RescueModifier
      tick(4)
    end
    refute_equal mp("yard"), j.room
    assert_equal j.room, a.room
    assert_equal j.room, b.room
    assert_equal j, @v.vehicle_of(b)
  end

  def test_fleeing_only_through_exits_the_vehicle_can_take
    vboot
    a = vchar("Aria", "yard")
    tank = vspawn("tank", "yard", owner: a)
    @v.board(a, tank, want: "control")
    refute @c.exit_usable?(tank, mp("yard").get_exit("north")), "switched off: going nowhere"
    @v.power_on(tank, by: a)
    refute @c.exit_usable?(tank, mp("yard").get_exit("northwest")), "too narrow for a tank"
    assert @c.exit_usable?(tank, mp("yard").get_exit("north"))
  end

  def test_enclosed_occupants_are_out_of_reach_exposed_riders_are_not
    vboot
    a = vchar("Aria", "garage")
    b = vchar("Bram", "garage")
    j = vspawn("jeep", "garage", owner: a)
    @v.share(j, a, b, "all")
    @v.board(a, j, want: "control")
    @v.board(b, j, position: "passenger")
    w = @world.spawn("arena:sparrer", into: mp("garage"))
    assert_match(/from inside/, assert_raises(ValidationError) { @c.act(b, "attack", target: w) }.message)
    assert_match(/inside/, assert_raises(ValidationError) { @c.act(w, "attack", target: b) }.message)
    @c.engage(w, b) # fighting someone inside means fighting the vehicle
    assert @c.hostile?(w, j)
    refute @c.engaged?(b)
    # A gunner on the jeep's open mount, and a rider on a horse, are exposed.
    gunner = vchar("Cato", "garage")
    @v.share(j, a, gunner, "board")
    @v.board(gunner, j, position: "gunner")
    refute @v.shielded?(gunner)
    horse = vspawn("horse", "garage", owner: gunner)
    @v.leave(gunner)
    @v.board(gunner, horse, want: "control")
    refute @v.shielded?(gunner)
  end

  def test_an_area_attack_spares_those_inside_a_vehicle
    vboot
    a = vchar("Aria", "garage")
    j = vspawn("jeep", "garage", owner: a)
    @v.board(a, j, want: "control")
    bystander = @world.spawn("arena:sparrer", into: mp("garage"))
    pat = { "shape" => "room", "friendly_fire" => true, "targets" => 20 }
    act = Struct.new(:actor, :controller).new(@world.spawn("arena:wolf", into: mp("garage")), nil)
    act.controller = act.actor
    hit = @c.pattern_targets(act, pat, [[mp("garage"), 0]]).map(&:first)
    assert_includes hit, j
    assert_includes hit, bystander
    refute_includes hit, a
  end

  def test_boarding_mid_fight_hands_the_fight_to_the_vehicle
    vboot
    a = vchar("Aria", "garage")
    j = vspawn("jeep", "garage", owner: a)
    wolf = @world.spawn("arena:wolf", into: mp("garage"))
    @c.engage(wolf, a)
    @v.board(a, j, want: "control")
    refute @c.engaged?(a)
    assert @c.hostile?(wolf, j)
    hull = res(j, :hull)
    tick(15)
    assert_operator res(j, :hull), :<, hull, "the wolf now bites the jeep"
  end

  def test_remote_control_ends_with_the_session_and_the_restart
    vboot
    a = vchar("Aria", "yard")
    d = vspawn("drone", "yard", owner: a)
    @v.remote_control(a, d)
    @engine.events.publish(:character_leaving, character: a)
    assert_nil @v.vd(d)["rem"]
    refute_equal a, @v.controller(d)
    assert @v.thinks?(d), "back to its own autonomy"
    @v.remote_control(a, d)
    @engine.save_all!
    @engine.shutdown!
    vboot
    d2 = @v.vehicle(d.id)
    assert_nil @v.vd(d2)["rem"]
    assert_equal "autonomous", @v.mode(d2)
  end

  def test_an_npc_remote_operator_resumes_after_a_restart
    vboot
    op = @world.spawn("arena:sparrer", into: mp("yard"))
    d = vspawn("drone", "garage", owner: op)
    @v.remote_control(op, d)
    @engine.save_all!
    @engine.shutdown!
    vboot
    d2 = @v.vehicle(d.id)
    op2 = @world.find(op.id)
    assert_equal op2, @v.controller(d2)
    assert_equal d2, @v.vd_remote_of(op2)
  end

  def test_a_docked_mount_stays_put_and_undocks_if_moved
    vboot
    a = vchar("Aria", "runway")
    ship = vspawn("corvette", "runway", owner: a)
    horse = vspawn("horse", "runway", owner: a)
    @v.dock(horse, ship)
    assert @v.held?(horse), "its routines and AI leave it where it is"
    @world.move_actor(horse, mp("runway"), silent: true)
    assert_nil @v.vd(horse)["dock"]
  end

  def test_a_mount_that_dies_throws_its_rider
    vboot
    a = vchar("Aria", "paddock")
    h = vspawn("horse", "paddock", owner: a)
    @v.board(a, h, want: "control")
    @rpg.consume(h, :health, 1000, partial: true, reason: :test)
    @c.check_defeat(h, by: nil, act: nil)
    tick(3)
    assert_nil @v.vehicle_of(a)
    assert_nil a.aboard
    assert_equal a, @c.combatant_of(a)
    assert_equal mp("paddock"), a.room
  end

  def test_a_destroyed_mount_leaves_the_index
    vboot
    h = vspawn("horse", "stable")
    assert_equal h, @v.vehicle(h.id)
    @world.destroy(h)
    assert_nil @v.vehicle(h.id)
  end

  def test_a_vehicle_destroyed_on_the_move_frees_its_crew
    vboot
    a = vchar("Aria", "yard")
    bike = vspawn("motorcycle", "yard", owner: a)
    @v.board(a, bike, want: "control")
    @v.power_on(bike, by: a)
    @v.drive(bike, "north", by: a)
    @world.destroy(bike)
    tick(3)
    assert_equal mp("yard"), a.room
    assert_nil a.aboard
    refute @v.moving?(bike)
  end

  def test_remote_operators_who_are_npcs_get_no_client_updates
    vboot
    op = @world.spawn("arena:sparrer", into: mp("yard"))
    d = vspawn("drone", "yard", owner: op)
    @v.remote_control(op, d)
    @v.mark(d)
    @v.flush_protocols # must not try to reach a client
    assert_empty @v.audience(d)
  end

  def test_a_step_interrupted_by_a_restart_is_not_resumed_but_a_route_is
    vboot
    a = vchar("Aria", "yard")
    bike = vspawn("motorcycle", "yard", owner: a)
    jeep = vspawn("jeep", "garage", owner: a)
    @v.power_on(bike)
    @v.power_on(jeep)
    @v.drive(bike, "north")
    @v.set_movement_mode(jeep, "offroad")
    @v.navigate(jeep, [mp("field")])
    @engine.save_all!
    @engine.shutdown!
    vboot
    b2 = @v.vehicle(bike.id)
    j2 = @v.vehicle(jeep.id)
    assert_equal mp("yard"), b2.room
    refute @v.state?(b2, "moving")
    assert_equal 0.0, @v.vd(b2)["spd"].to_f
    tick(30)
    assert_equal mp("yard"), b2.room
    assert_equal mp("field"), j2.room, "the autopilot carries on"
  end

  def test_hits_after_a_restart_are_not_mistaken_for_old_ones
    hp_drop = lambda do
      dummy = @world.find(@dummy_id) || @world.spawn("arena:dummy", into: room)
      @dummy_id = dummy.id
      a = char("Aria")
      before = hp(dummy)
      @c.engage(a, dummy)
      @c.act(a, "attack", target: dummy)
      run_for(6)
      dropped = before - hp(dummy)
      @c.end_engagement(@c.engagement_of(dummy), :peace) if @c.engagement_of(dummy)
      @rpg.set_resource(dummy, :health, @rpg.resource_max(dummy, :health), reason: :test)
      dropped
    end
    pack("fixed", "combat_policy random: 0, crit: { enabled: false }\n")
    boot(PACKS + %w[fixed])
    first = hp_drop.call
    assert_operator first, :>, 0
    ops = @rpg.block(@world.find(@dummy_id)).instance_variable_get(:@ops).dup
    refute_empty ops
    @engine.save_all!
    @engine.shutdown!
    boot(PACKS + %w[fixed])
    dummy = @world.find(@dummy_id)
    assert dummy, "the dummy is saved with its area"
    assert_equal ops, @rpg.block(dummy).instance_variable_get(:@ops), "its operation ids are remembered"
    # The same fight again: the same act numbers, but this boot's operations.
    hits = 0
    @engine.events.subscribe(:combat_damage_applied, owner: :test) { |e| hits += 1 if e[:target].equal?(dummy) }
    dropped = hp_drop.call
    assert_operator hits, :>, 0
    assert_in_delta first, dropped, 0.01, "every hit lands after a restart, as before it (none is taken for an old one)"
  end

  def test_an_npc_knocked_out_before_a_restart_still_recovers
    pack("knock", "configure_death_policy :npc_death, outcome: :incapacitate, recovery: 60, health: 30, corpse: false\n")
    boot(PACKS + %w[knock])
    n = npc("arena:sparrer")
    @rpg.consume(n, :health, 1000, partial: true, reason: :test)
    @c.check_defeat(n, by: nil, act: nil)
    assert @c.helpless?(n)
    @engine.save_all!
    @engine.shutdown!
    boot(PACKS + %w[knock])
    n2 = @world.find(n.id)
    @c.start # resume against the test clocks (set after boot)
    assert @c.helpless?(n2)
    run_for(90)
    refute @c.helpless?(n2), "the recovery was rescheduled after the restart"
  end

  def test_bleeding_goes_on_after_a_restart
    boot
    n = npc("arena:sparrer")
    @c.apply_injury(n, @c.defs.injury("cut"), part: "torso", type: "slashing")
    run_for(5)
    mid = hp(n)
    assert_operator mid, :<, @rpg.resource_max(n, :health).to_f
    @engine.save_all!
    @engine.shutdown!
    boot
    n2 = @world.find(n.id)
    @c.start
    before = hp(n2)
    run_for(5)
    assert_operator hp(n2), :<, before, "each interval bleeds once, counted from the injury, after a restart too"
  end

  # -- equipment at random ------------------------------------------------------------

  GPACKS = %w[example worldkit rpg resources equipment combat].freeze
  PROTOS = %w[iron_ingot steel_ingot hide leather_strip cloth_bolt whetstone smith_hammer skinning_knife iron_dagger steel_sword
              war_hammer hunting_spear round_shield linen_shirt mail_hauberk leather_coat silver_ring ruby backpack field_kit
              sword_blade sword_guard sword_grip sword_pommel shadow_hood shadow_mask shadow_cloak shadow_gloves shadow_wraps
              shadow_boots shadow_blade recipe_dagger].freeze
  GEAR_OPS = %i[spawn spawn spawn give drop get put take equip equip equip unequip degrade repair enhance revert socket detach
           craft craft cancel split salvage destroy_item destroy_npc spawn_npc loot study move save reload bind kill_npc kill_char quit wait].freeze

  def gboot
    cfg = Config.deep_merge({ "game" => { "content_packs" => GPACKS, "start_room" => "sanctum:hall", "strict_content" => true } }, {})
    @engine = Engine.new(build_config(@root, cfg))
    @engine.scheduler.instance_variable_set(:@clock, -> { @t })
    @engine.boot!
    @g = @engine.gear
    @rpg = @engine.rpg
    @world = @engine.world
    @rpg.clock = -> { 1_800_000_000.0 + @t }
  end

  def tick_g(s)
    stop = @t + s
    while @t < stop
      @t = [@t + 0.5, stop].min
      @engine.completions.drain # what the game loop runs between units
      @engine.scheduler.run_due
    end
  end

  def gear_holders = @world.each_entity.select { |e| Gear.holder?(e) }

  def g_invariant!
    @world.each_entity do |e|
      next unless e.is_a?(Item)
      loc = e.location
      assert loc, "#{e.name} (#{e.id}) is nowhere"
      assert loc.respond_to?(:contents) && loc.contents.include?(e), "#{e.name} says it is in #{loc.respond_to?(:id) ? loc.id : loc} which doesn't hold it"
      n = 0; x = loc
      while x.respond_to?(:location) && x.location && (n += 1) < 50
        refute x.equal?(e), "#{e.name} contains itself"
        x = x.location
      end
      if (keys = Gear::ItemData.worn(e))
        assert Gear.holder?(loc), "#{e.name} worn but lying in #{loc.respond_to?(:id) ? loc.id : loc}"
        sk = @g.slot_keys(loc)
        keys.each { |k| assert sk.key?(k), "#{e.name} worn at #{k}, not a slot of #{loc.name} (#{sk.keys.join(',')})" }
      end
      q = Gear::ItemData.qty(e)
      assert q.is_a?(Integer) && q >= 1, "#{e.name} quantity #{q.inspect}"
      v = @g.view(e)
      assert q <= (v.stack_limit || 1) || !v.stackable, "#{e.name} stack #{q} over its limit #{v.stack_limit}" if v.respond_to?(:stack_limit)
      if (rsv = Gear::ItemData.reserved(e))
        owner = @g.carrier_of(e) || (e.location.is_a?(Actor) ? e.location : nil)
        assert owner && @g.reservation_live?(owner, rsv), "#{e.name} reserved by #{rsv}, a job #{owner&.name.inspect} doesn't have"
      end
    end
    gear_holders.each do |h|
      next unless h.respond_to?(:craft_data)
      Array(h.craft_data["jobs"]).each do |j|
        (j["items"] || {}).each_value do |ids|
          Array(ids).each do |iid|
            i = @world.find(iid.to_s)
            next unless i # consumed at completion
            assert_equal j["id"], Gear::ItemData.reserved(i), "job #{j['id']} lists #{i.name} which isn't reserved for it"
          end
        end
      end
      b = @rpg.block(h) or next
      worn = @g.worn_items(h)
      worn.each_key do |i|
        v = @g.view(i)
        next unless v.functional && @g.usable?(h, i) && Array(v.mods).any? { |m| m["stat"] && @rpg.defs.stat(m["stat"]) && (b.has?(m["stat"]) rescue false) }
        assert b.modifiers.any? { |m| m.source == "item:#{i.id}" }, "#{h.name} wears #{i.name} but has none of its modifiers"
      end
      b.modifiers.each do |m|
        next unless m.source.start_with?("item:")
        iid = m.source.delete_prefix("item:").split(":").first
        assert worn.keys.any? { |i| i.id == iid }, "#{h.name} keeps modifier #{m.id} from #{iid}, which it doesn't wear"
      end
    end
    ids = @world.each_entity.map(&:id)
    assert_equal ids.size, ids.uniq.size, "duplicate ids"
  end

  def run_gear_fuzz(seed, n)
    rng = Random.new(seed)
    gboot
    room = -> { @world.room(%w[armory:smithy armory:smithy armory:store].sample(random: rng)) }
    mk = ->(name) { c = Character.new(id: "c-#{name.downcase}", name: name, account_name: name.downcase); @world.place_character(c, room.call); @rpg.ensure_stats(c); c }
    people = %w[Tess Ulla Vik].map { |x| mk.(x) }
    npcs = Array.new(2) { @world.spawn(%w[armory:smith armory:bandit].sample(random: rng), into: room.call) }
    actors = -> { (people + npcs).select(&:world) }
    log = []
    okc = Hash.new(0)
    crafted = [0]
    watch = -> { @engine.events.subscribe(:item_crafted, owner: :gfz) { crafted[0] += 1 } }
    watch.()
    n.times do |i|
      op = GEAR_OPS.sample(random: rng)
      a = actors.call.sample(random: rng)
      b = (actors.call - [a]).sample(random: rng)
      mine = a ? a.items.to_a : []
      it = mine.sample(random: rng)
      log << "#{i} #{op} #{a&.name} #{it&.name}"
      begin
        case op
        when :spawn then a && (x = @world.spawn("armory:#{PROTOS.sample(random: rng)}", into: a)) && (@g.change_item(x) { |gd| gd["n"] = rng.rand(1..[@g.view(x).stack_limit.to_i, 1].max) } if @g.view(x).stackable rescue nil)
        when :give then a && b && it && b.room && @world.transfer(it, b, actor: a, reason: :give)
        when :drop then a && it && @world.transfer(it, a.room, actor: a, reason: :drop)
        when :get then a && (x = a.room.items.sample(random: rng)) && @world.transfer(x, a, actor: a, reason: :get)
        when :put then a && it && (bag = mine.find { |x| x.proto_id == "armory:backpack" && !x.equal?(it) }) && @world.transfer(it, bag, actor: a, reason: :put)
        when :take then a && (bag = mine.find { |x| x.proto_id == "armory:backpack" }) && (x = bag.contents.to_a.sample(random: rng)) && @world.transfer(x, a, actor: a, reason: :get)
        when :equip then a && (x = mine.select { |y| @g.view(y).equippable? }.sample(random: rng) || it) && @g.equip(a, x)
        when :unequip then a && (x = @g.worn_items(a).keys.sample(random: rng)) && @g.unequip(a, x)
        when :degrade then a && (x = @g.worn_items(a).keys.sample(random: rng) || it) && @g.degrade(x, rng.rand(1..200))
        when :repair then a && it && @g.repair(a, it)
        when :enhance then a && it && @g.enhance(a, it, %w[sharpen reinforce].sample(random: rng))
        when :revert then a && it && @g.revert_enhancement(a, it, "sharpen")
        when :socket then a && it && (gem = mine.find { |x| x.proto_id == "armory:ruby" && !x.equal?(it) }) && @g.attach(a, it, gem)
        when :detach then a && it && @g.detach(a, it, 0)
        when :craft
          if a && rng.rand < 0.6
            @world.move_actor(a, @world.room("armory:smithy"), silent: true) unless a.room&.id == "armory:smithy"
            2.times { @world.spawn("armory:iron_ingot", into: a) }
            @world.spawn("armory:smith_hammer", into: a)
            @world.spawn("armory:leather_strip", into: a)
          end
          a && @g.craft(a, %w[steel_ingot iron_dagger leather_strip steel_sword].sample(random: rng))
        when :cancel then a && (j = Array(a.craft_data["jobs"]).sample(random: rng)) && @g.cancel_job(a, j["id"])
        when :split then a && it && @g.view(it).stackable && Gear::ItemData.qty(it) > 1 && @g.split_stack(it, rng.rand(1...Gear::ItemData.qty(it)))
        when :salvage then a && it && @g.salvage(a, it)
        when :destroy_item then it && @world.destroy(it)
        when :destroy_npc then (x = npcs.select(&:world).sample(random: rng)) && @world.destroy(x)
        when :spawn_npc then npcs << @world.spawn(%w[armory:smith armory:bandit].sample(random: rng), into: room.call)
        when :loot then a && @g.generate_loot(%w[bandit_pockets armory_chest].sample(random: rng), into: a.room, seed: i)
        when :study then a && it && @g.study(a, it)
        when :move then a && @world.move_actor(a, room.call)
        when :bind then a && it && @g.rebind(it, mode: "character", to: a.name, by: a) rescue nil
        when :kill_npc then (x = npcs.select(&:world).sample(random: rng)) && @rpg.consume(x, :health, 10_000, partial: true, reason: :fuzz) && @engine.combat.check_defeat(x, by: a, act: nil)
        when :kill_char then (x = people.select(&:world).sample(random: rng)) && @rpg.consume(x, :health, 10_000, partial: true, reason: :fuzz) && @engine.combat.check_defeat(x, by: nil, act: nil)
        when :quit
          x = people.select(&:world).sample(random: rng)
          if x
            @engine.events.publish(:character_leaving, character: x)
            @engine.save_all!
            @world.extract_character(x)
            y = @engine.instance_variable_get(:@players).load(x.name)
            if y
              @world.place_character(y, @world.room(y.room_id.to_s) || room.call)
              @engine.events.publish(:character_login, character: y, session: nil)
              people[people.index(x)] = y
            end
          end
        when :wait then tick_g(30)
        when :save then @engine.save_all!
        when :reload
          @engine.save_all!
          where = lambda do |x|
            path = []
            l = x
            while (l = l.location) && path.size < 6
              path << "#{l.class.name.split('::').last}:#{l.respond_to?(:name) ? l.name : l}"
            end
            "#{x.name} (#{x.id}, gear #{x.gear.inspect}) in #{path.join(' < ')}"
          end
          desc = @world.each_entity.select { |x| x.is_a?(Item) }.to_h { |x| [x.id, where.(x)] }
          before = desc.keys.sort
          @engine.shutdown!; gboot
          people = people.map do |c|
            x = @engine.instance_variable_get(:@players).load(c.name)
            if x
              @world.place_character(x, @world.room(x.room_id.to_s) || room.call)
              @engine.events.publish(:character_login, character: x, session: nil)
              x
            else
              mk.(c.name)
            end
          end
          npcs = npcs.filter_map { |x| @world.find(x.id) }
          watch.()
          after = @world.each_entity.select { |x| x.is_a?(Item) }.map(&:id).sort
          assert_equal [], (before - after).map { |x| desc[x] }, "items lost in the restart"
          # (area resets may put back what was taken from the area: not new copies of anything)
          fresh = @world.each_entity.select { |x| x.is_a?(Item) && !before.include?(x.id) && !(x.location.is_a?(Room) && x.spawned_by) }
          assert_equal [], fresh.map { |x| where.(x) }, "items that weren't there before the restart"
        end
        okc[op] += 1
      rescue ValidationError, RPG::InsufficientResource, CommandError
        nil
      rescue StandardError => e
        flunk "#{e.class}: #{e.message}\n#{e.backtrace.first(8).join("\n")}\n--- last ops:\n#{log.last(8).join("\n")}"
      end
      tick_g(rng.rand * 8)
      begin
        g_invariant!
      rescue Minitest::Assertion => e
        flunk "#{e.message}\n--- last ops:\n#{log.last(10).join("\n")}"
      end
    end
    [okc, crafted[0]]
  end

  def test_a_full_save_includes_pending_equipment_wear
    boot
    a = char("Aria")
    sword = @world.spawn("armory:steel_sword", into: a)
    @g.equip(a, sword)
    before = @g.view(sword).durability.to_f
    @c.degrade(sword, 0.4, nil) # below the batching threshold: held in memory
    assert_in_delta before, @g.view(sword).durability.to_f, 0.001
    @engine.save_all!
    assert_in_delta before - 0.4, @g.view(sword).durability.to_f, 0.01, "flushed into the item before it is saved"
  end

  def test_materials_of_a_crafter_who_dies_are_freed_in_the_corpse
    boot
    smith = @world.spawn("armory:bandit", into: room("armory:smithy"))
    2.times { @world.spawn("armory:iron_ingot", into: smith) }
    @g.craft(smith, "steel_ingot")
    ingot = smith.items.find { |i| i.proto_id == "armory:iron_ingot" }
    assert Gear::ItemData.reserved(ingot)
    @rpg.consume(smith, :health, 10_000, partial: true, reason: :test)
    @c.check_defeat(smith, by: nil, act: nil)
    corpse = room("armory:smithy").items.find { |i| i.name.include?("corpse") }
    loot = corpse.items.find { |i| i.proto_id == "armory:iron_ingot" }
    assert loot, "the materials are in the corpse"
    assert_nil Gear::ItemData.reserved(loot), "and not reserved for a job that died with its crafter"
    a = char("Aria", room_id: "armory:smithy")
    @world.transfer(loot, a, actor: a, reason: :get)
    assert_equal a, loot.location
  end

  # -- world building at random ------------------------------------------------------

  WPACKS = %w[example worldkit].freeze
  DIRS = %w[north south east west up down northeast southwest].freeze
  WOPS = %i[acreate goto goto dig dig dig draft_publish draft_publish revision_rollback link unlink rset_name rset_flag rset_prop eset xedit redit_set redit_delete
            pcreate pset spawn purge reset_add reset_del reset_run draft_start draft_publish draft_discard draft_stop
            revision_save revision_rollback clone template generate bulk zcreate aedit walk walk save reload
            zcreate zreparent zdelete area_zone geo_start geo_publish geo_discard geo_rollback].freeze

  Acct = Struct.new(:name, :role)
  def wboot
    cfg = Config.deep_merge({ "game" => { "content_packs" => WPACKS, "start_room" => "sanctum:hall", "strict_content" => true },
                              "world" => { "background_rooms" => (ENV["BG"] || 4).to_i } }, {})
    @engine = Engine.new(build_config(@root, cfg))
    @engine.scheduler.instance_variable_set(:@clock, -> { @t })
    @engine.boot!
    @world = @engine.world
    @ws = @engine.workspace
  end

  def as(actor, line)
    out = []
    acct = Acct.new(actor.account_name.capitalize, "owner")
    @sess ||= Struct.new(:lines, :account, :character, :draft_area, :draft_cursor, :draft_geo) do
      def send_line(l) = lines << ANSI.strip(l.to_s)
      def push_handler(*) = nil
      def gmcp(*) = nil
    end.new([], acct, actor)
    @sess.lines = out
    @sess.character = actor
    sess = @sess
    verb, args = line.split(" ", 2)
    command = @engine.commands.lookup(verb, "owner") or return "no command #{verb}"
    ctx = Commands::Context.new(engine: @engine, session: sess, actor: actor, command: command, verb: verb, args: args.to_s)
    begin
      command.handler.call(ctx)
      [:ok, out.join("\n")]
    rescue CommandError, ValidationError => e
      [:err, e.message]
    end
  end

  def w_invariant!
    @world.areas.each do |key, area|
      area.rooms.each do |id, r|
        assert_equal id, r.id
        r.exits.each_value do |ex|
          next if ex.respond_to?(:dynamic?) && ex.dynamic?
          assert @world.room(ex.to), "#{id} #{ex.direction} leads to #{ex.to}, which doesn't exist"
        end
        assert_same r, @world.room(id), "#{id} in area #{key} but the world has #{@world.room(id).inspect}"
        assert_same area, r.area
      end
      assert(area.parent.nil? || @world.geography.key?(area.parent), "#{key}'s parent zone #{area.parent} doesn't exist")
    end
    @world.each_entity do |e|
      next unless e.is_a?(Actor) || (e.is_a?(Item) && e.location.is_a?(Room))
      r = e.is_a?(Actor) ? e.room : e.location
      next unless r
      assert_same r, @world.room(r.id), "#{e.name} is in #{r.id}, a room the world no longer has"
    end
    @ws.drafts.each do |key, d|
      d.area.rooms.each_value do |r|
        refute_same r, @world.room(r.id), "draft #{key}'s room #{r.id} is registered live" if @world.room(r.id)
      end
    end
    g = @world.geography
    g.zones.each_value do |z|
      seen = {}
      x = z
      while x&.parent
        refute seen[x.key], "zone #{z.key} is inside itself"
        seen[x.key] = true
        assert g[x.parent], "zone #{x.key}'s parent #{x.parent} doesn't exist"
        x = g[x.parent]
      end
    end
    ids = @world.each_entity.map(&:id)
    assert_equal ids.size, ids.uniq.size, "duplicate entity ids"
  end

  def snapshot_defs = @world.areas.to_h { |k, a| [k, JSON.parse(a.definition_json)] }

  def run_world_fuzz(seed, n)
    rng = Random.new(seed)
    wboot
    mk = lambda do |name|
      c = Character.new(id: "c-#{name.downcase}", name: name, account_name: name.downcase)
      @world.place_character(c, @world.room("sanctum:hall")); c
    end
    b = mk.("Bea")
    walkers = [mk.("Wren")]
    areas = []
    log = []
    okc = Hash.new(0)
    as(b, "acreate fz1 Fuzz One"); as(b, "rcreate fz1:start Start"); as(b, "goto fz1:start"); areas << "fz1"
    room_refs = -> { @world.areas.values.flat_map { |a| a.rooms.keys } }
    zones = -> { @world.geography.zones.keys.select { |k| k.start_with?("z") } }
    n.times do |i|
      op = WOPS.sample(random: rng)
      area = (areas.empty? ? "fz1" : areas.sample(random: rng))
      dir = DIRS.sample(random: rng)
      have = b.room ? b.room.exits.keys : []
      dir = have.sample(random: rng) if %i[unlink eset xedit].include?(op) && !have.empty? && rng.rand < 0.8
      line = case op
             when :acreate then k = "fz#{areas.size + 1}"; areas << k; "acreate #{k} Fuzz #{k}"
             when :goto then "goto #{room_refs.call.sample(random: rng)}"
             when :dig then rng.rand < 0.5 ? "dig #{dir}" : "dig #{dir} #{area}:r#{i} Room #{i}"
             when :link then "link #{dir} #{room_refs.call.sample(random: rng)}#{rng.rand < 0.3 ? ' oneway' : ''}"
             when :unlink then "unlink #{dir}#{rng.rand < 0.3 ? ' oneway' : ''}"
             when :rset_name then "rset name Room #{i}"
             when :rset_flag then "rset flag #{%w[dark safe indoors no_map].sample(random: rng)}"
             when :rset_prop then "rset prop x #{i}"
             when :eset then "eset #{dir} #{%w[door closed open locked unlocked hidden visible nodoor].sample(random: rng)}"
             when :xedit then "xedit #{dir} set #{['flags +secret', 'flags -secret', 'cost 3', 'expires 20', "targets #{room_refs.call.sample(random: rng)}", 'mode random', 'mode none', 'durability 5', 'requires time:night', 'requires none'].sample(random: rng)}"
             when :redit_set then "redit set #{['terrain forest', 'size large', 'lighting 30', 'coords 1 2', 'coords none', 'flags +dark'].sample(random: rng)}"
             when :redit_delete then "redit delete"
             when :pcreate then "pcreate #{%w[item npc].sample(random: rng)} #{area}:p#{i} thing #{i}"
             when :pset then "pset #{@world.areas[area]&.prototypes&.keys&.sample(random: rng)} name Thing #{i}"
             when :spawn then "spawn #{@world.areas.values.flat_map { |a| a.prototypes.keys }.sample(random: rng)}"
             when :purge then "purge all"
             when :reset_add then "reset add #{@world.areas[area]&.prototypes&.keys&.sample(random: rng)} #{rng.rand(1..3)}"
             when :reset_del then "reset del #{rng.rand(1..3)}"
             when :reset_run then "reset run"
             when :draft_start then "draft start #{area}"
             when :draft_publish then "draft publish #{area}#{rng.rand < 0.4 ? ' force' : ''}"
             when :draft_discard then "draft discard #{area}"
             when :draft_stop then "draft stop"
             when :revision_save then "revision save #{area}"
             when :revision_rollback then "revision rollback #{area} #{rng.rand(1..4)}#{rng.rand < 0.4 ? ' force' : ''}"
             when :clone then "clone room #{room_refs.call.sample(random: rng)} #{area}:c#{i}#{rng.rand < 0.5 ? ' exits' : ''}"
             when :template then rng.rand < 0.5 ? "template save t#{i % 3} room" : "template apply t#{rng.rand(3)}"
             when :generate then "generate #{%w[forest wilderness mountain ocean].sample(random: rng)} gen#{i} Gen #{i}"
             when :bulk then "bulk #{area} where terrain=forest set lighting 50"
             when :zcreate then "zcreate #{%w[universe world continent region].sample(random: rng)} z#{i} #{(zones.call + ['-']).sample(random: rng)} Zone #{i}"
             when :aedit then "aedit #{area} set #{['parent none', 'name Renamed', 'terrain plains'].sample(random: rng)}"
             when :zreparent then "zedit #{zones.call.sample(random: rng)} set parent #{(zones.call + ['none']).sample(random: rng)}"
             when :zdelete then "zdelete #{zones.call.sample(random: rng)}"
             when :area_zone then "aedit #{area} set parent #{(zones.call + ['none']).sample(random: rng)}"
             when :geo_start then "draft start geography"
             when :geo_publish then "draft publish geography#{rng.rand < 0.3 ? ' force' : ''}"
             when :geo_discard then "draft discard geography"
             when :geo_rollback then "revision rollback geography #{rng.rand(1..4)}"
             when :walk then nil
             when :save then nil
             when :reload then nil
             end
      log << "#{i} #{op} #{line}"
      begin
        case op
        when :walk
          (walkers + [b]).each do |w|
            ex = w.room&.exits&.values&.sample(random: rng)
            dest = ex && @world.room(ex.to)
            @world.move_actor(w, dest, silent: true) if dest
          end
        when :save then @engine.save_all!
        when :reload
          @engine.save_all!
          before = snapshot_defs
          drafts = @ws.drafts.transform_values { |d| JSON.parse(d.area.definition_json) }
          rb = b.room&.id
          @engine.shutdown!; wboot
          @sess = nil
          after = snapshot_defs
          assert_equal before.keys.sort, after.keys.sort, "areas differ after a restart"
          before.each { |k, d| assert_equal d, after[k], "area #{k} differs after a restart" }
          assert_equal drafts, @ws.drafts.transform_values { |d| JSON.parse(d.area.definition_json) }, "drafts differ after a restart"
          b = mk.("Bea"); @world.move_actor(b, @world.room(rb.to_s) || @world.room("sanctum:hall"), silent: true)
          walkers = [mk.("Wren")]
        else
          if op == :revision_rollback
            rev = line.split[3].to_i
            doc = @ws.revision_doc(area, rev)
          end
          st, _out = as(b, line)
          okc[op] += 1 if st == :ok
          if op == :revision_rollback && st == :ok && doc && !@ws.draft(area)
            live = JSON.parse(@world.areas[area].definition_json)
            # (exits to rooms that no longer exist are dropped by a forced rollback)
            want = JSON.parse(JSON.generate(doc))
            Array(want["rooms"]).each { |r| r["exits"] = Array(r["exits"]).select { |e| e["targets"] || @world.room(e["to"]) } }
            %w[rooms prototypes resets].each { |k| assert_equal want[k], live[k], "rollback of #{area} to #{rev}: #{k} differ" }
          end
        end
      rescue Minitest::Assertion
        raise
      rescue StandardError => e
        flunk "#{e.class}: #{e.message}\n#{e.backtrace.first(10).join("\n")}\n--- last ops:\n#{log.last(8).join("\n")}"
      end
      @t += rng.rand * 5
      @engine.scheduler.run_due
      @engine.completions.drain
      @engine.jobs.drain! if @engine.jobs.respond_to?(:drain!) && @engine.jobs.pending?
      begin
        w_invariant!
      rescue Minitest::Assertion => e
        flunk "#{e.message}\n--- last ops:\n#{log.last(10).join("\n")}"
      end
    end
    okc
  end

  def test_deleting_a_room_drops_the_exits_into_it_from_everywhere
    wboot
    b = Character.new(id: "c-bea", name: "Bea", account_name: "bea")
    @world.place_character(b, @world.room("sanctum:hall"))
    as(b, "acreate fz1 One")
    as(b, "rcreate fz1:a A")
    as(b, "goto fz1:a")
    as(b, "link west sanctum:hall") # both ways: sanctum:hall east... gains an exit into fz1:a
    back = @world.room("sanctum:hall").exits.values.find { |e| e.to == "fz1:a" }
    assert back, "the link made a way back"
    as(b, "goto sanctum:hall")
    assert_equal :ok, as(b, "redit fz1:a delete").first
    assert_nil @world.room("fz1:a")
    refute(@world.room("sanctum:hall").exits.values.any? { |e| e.to == "fz1:a" }, "no exit left leading nowhere")
    @engine.save_all!
    @engine.shutdown!
    wboot
    refute(@world.room("sanctum:hall").exits.values.any? { |e| e.to == "fz1:a" }, "and the change was saved")
  end

  def test_a_forced_rollback_drops_exits_to_rooms_gone_and_lost_zones
    wboot
    b = Character.new(id: "c-bea", name: "Bea", account_name: "bea")
    @world.place_character(b, @world.room("sanctum:hall"))
    as(b, "zcreate region zz - Zone")
    as(b, "acreate fz1 One")
    as(b, "aedit fz1 set parent zz")
    as(b, "acreate fz2 Two")
    as(b, "rcreate fz2:x X")
    as(b, "rcreate fz1:a A")
    as(b, "goto fz1:a")
    as(b, "link east fz2:x oneway")
    assert_equal :ok, as(b, "revision save fz1").first
    n = @ws.revisions("fz1").last["n"]
    as(b, "goto fz2:x")
    as(b, "redit delete")
    as(b, "zdelete zz")
    assert_nil @world.areas["fz1"].parent
    st, msg = as(b, "revision rollback fz1 #{n}")
    assert_equal :err, st, "an unforced rollback refuses: #{msg}"
    assert_equal :ok, as(b, "revision rollback fz1 #{n} force").first
    a = @world.room("fz1:a")
    refute(a.exits.values.any? { |e| e.to == "fz2:x" }, "the exit to the deleted room is dropped")
    assert_nil @world.areas["fz1"].parent, "the deleted zone isn't brought back as a parent"
  end

  def test_a_forced_geography_rollback_leaves_no_area_in_a_missing_zone
    wboot
    b = Character.new(id: "c-bea", name: "Bea", account_name: "bea")
    @world.place_character(b, @world.room("sanctum:hall"))
    as(b, "revision save geography")
    n = @ws.revisions("geography").last["n"]
    as(b, "zcreate region zz - Zone")
    as(b, "acreate fz1 One")
    as(b, "aedit fz1 set parent zz")
    assert_equal "zz", @world.areas["fz1"].parent
    as(b, "revision rollback geography #{n} force")
    refute @world.geography.key?("zz")
    assert_nil @world.areas["fz1"].parent
  end

  def test_a_shot_with_no_room_in_the_air_is_refused_before_anything_is_spent
    pack("cap", "combat_policy projectiles: { max_active: 1 }\n")
    boot(PACKS + %w[cap])
    aria, bram = %w[Aria Bram].map do |n|
      c = char(n, room_id: "arena:lane1")
      wield(c, "arena:short_bow")
      5.times { @world.spawn("arena:arrow", into: c) }
      c
    end
    dummy = npc("arena:dummy", room_id: "arena:lane3")
    arrows = ->(c) { c.items.select { |i| i.proto_id == "arena:arrow" }.sum { |i| Gear::ItemData.qty(i) } }
    @c.act(aria, "shoot", target: dummy)
    run_for(0.1) # Aria's arrow is committed (spent) and has the only place in the air
    before = [arrows.(bram), sta(bram)]
    err = assert_raises(ValidationError) { @c.act(bram, "shoot", target: dummy) }
    assert_match(/in the air/, err.message)
    assert_equal before, [arrows.(bram), sta(bram)], "nothing spent on a shot that can't fly"
    run_for(3)
    assert_equal 4, arrows.(aria)
    @c.act(bram, "shoot", target: dummy) # room again once Aria's arrow has landed
    run_for(3)
    assert_equal 4, arrows.(bram)
    assert_empty @c.instance_variable_get(:@launch_slots), "every claimed place is given back"
  end

  # A shot committed against someone in the same room (no projectile, so no
  # place in the air) whose target steps out before it is released: it
  # must not launch a projectile that never had a place.
  def test_a_shot_whose_target_leaves_after_commit_never_launches_past_the_limit
    pack("cap", "combat_policy projectiles: { max_active: 1 }\n")
    boot(PACKS + %w[cap])
    aria, bram = %w[Aria Bram].map do |n|
      c = char(n, room_id: "arena:lane1")
      wield(c, "arena:short_bow")
      5.times { @world.spawn("arena:arrow", into: c) }
      c
    end
    far = npc("arena:dummy", room_id: "arena:lane3")
    near = npc("arena:dummy", room_id: "arena:lane1")
    peak = 0
    @engine.events.subscribe(:combat_projectile_launched, owner: :test) do |_e|
      peak = [peak, @c.instance_variable_get(:@projectiles).size].max
    end
    @c.act(bram, "shoot", target: far)
    run_for(0.1) # Bram's arrow has the only place in the air
    act = @c.act(aria, "shoot", target: near) # same room: no projectile, allowed
    run_for(0.1) # committed
    @world.move_actor(near, room("arena:lane2"), silent: true)
    run_for(3)
    assert_operator peak, :<=, 1, "never more in the air than max_active"
    assert_empty @c.instance_variable_get(:@launch_slots)
    _ = act
  end
end
