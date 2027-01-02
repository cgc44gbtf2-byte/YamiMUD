# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../environs_support"

# (1.1.5) Fighting under water, in space and between vessels: which weapons
# work, how far and how well; firing arcs, sonar, torpedoes and what stops
# them. The rules are the same in all six modes of combat.
class TestEnvironsCombat < Minitest::Test
  include EnvironsSupport

  MODES = JSON.parse(JSON.generate(File.read(File.join(YamiMUD::ROOT, "content/combat/pack.rb")).scan(/^combat_mode :(\w+)/).flatten)).freeze

  def boot_fight(*packs, **o)
    pack("calm", "combat_policy random: 0, crit: { enabled: false }\n")
    environs_boot(*packs, more: %w[calm], **o)
    fair_weather!(phase: "day") # (what one sees at night is a test of its own)
  end

  def fighter(name, at, weapon = nil)
    c = walker(name, at)
    %i[strength speed durability reflexes perception].each { |s| @rpg.set_base(c, s, 20) }
    arm(c, weapon) if weapon
    c
  end

  # Holds it: returns the weapon.
  def arm(c, proto)
    i = @world.spawn(proto, into: c)
    @engine.gear.equip(c, i, force: true)
    (@arms ||= {})[c] = i
  end

  def fight!(a, b)
    @c.engage(a, b, quiet: true) unless @c.hostile?(a, b)
  end

  def fight_on(seconds)
    ((seconds / 0.1).ceil).times do
      @t += 0.1
      @c.run_timeline
      @engine.jobs.run
      @engine.scheduler.run_due
    end
  end

  # Both can stay under water for this test.
  def fish!(*all) = all.each { |c| c.set_flag("gills").then { @env.changed(c) } }

  def test_a_bow_does_not_shoot_under_water_and_a_harpoon_gun_does
    boot_fight("aquatic")
    a = fighter("Aria", "saltmere:reef", "arena:short_bow")
    s = @world.spawn("saltmere:shark", into: rm("saltmere:reef"))
    fish!(a)
    @c.engage(a, s, quiet: true)
    e = assert_raises(YamiMUD::ValidationError) { @c.act(a, "shoot", target: s) }
    assert_match(/does not shoot under water/, e.message)
    b = fighter("Bram", "saltmere:reef", "saltmere:harpoon_gun")
    fish!(b)
    fight!(b, s)
    before = health(s)
    assert @c.act(b, "shoot", target: s)
    fight_on(8)
    assert_operator health(s), :<, before
  end

  def test_blades_are_slow_and_weak_under_water_and_spears_are_not
    boot_fight("aquatic")
    dry = fighter("Aria", "saltmere:quay", "armory:steel_sword")
    prof = { "item" => @arms[dry].id, "types" => ["slashing"], "damage" => [] }
    assert_nil @env.hinder(dry, prof, nil)
    @world.move_actor(dry, rm("saltmere:reef"), silent: true)
    h = @env.hinder(dry, prof, nil)
    assert_operator h[:factor], :<, 0.7
    assert_operator h[:time], :>, 1.2
    spear = @world.spawn("saltmere:trident", into: dry)
    k = @env.hinder(dry, { "item" => spear.id, "types" => ["piercing"], "damage" => [] }, nil)
    assert_equal 1.0, k[:factor], "it is made for this"
    fish!(dry)
    assert_nil @env.hinder(dry, { "item" => spear.id, "types" => ["piercing"], "damage" => [] }, nil), "and so are they"
  end

  MODES.each do |mode|
    define_method("test_the_rules_hold_in_#{mode}") do
      boot_fight("aquatic", config: { "combat" => { "mode" => mode } })
      a = fighter("Aria", "saltmere:reef", "armory:steel_sword")
      s = @world.spawn("saltmere:shark", into: rm("saltmere:reef"))
      fish!(a)
      seen = []
      @engine.environs.define_singleton_method(:combat_formula) { |stage, value, ctx| super(stage, value, ctx).tap { seen << stage } }
      @c.engage(a, s, quiet: true)
      assert_equal mode, @c.engagement_of(a).mode.then { |m| m.respond_to?(:id) ? m.id : m }.to_s
      @c.act(a, "strike", target: s) rescue @c.act(a, @c.policy("basic_action"), target: s)
      fight_on(12)
      assert_includes seen, :damage
      assert_includes seen, :accuracy
    end
  end

  def test_in_space_shots_go_farther_and_recoil_throws_one_about
    boot_fight("space")
    a = fighter("Aria", "starport:high_orbit", "starport:bolt_pistol")
    prof = { "item" => @arms[a].id, "types" => ["energy"], "damage" => [], "range" => { "rooms" => 1 } }
    act = Struct.new(:actor, :profile).new(a, prof)
    assert_operator @env.shot_rooms(act, 1), :>, 1
    assert_equal 1.0, @env.hinder(a, prof, nil)[:hit], "it has no recoil"
    gun = prof.merge("item" => nil)
    assert_operator @env.hinder(a, gun, nil)[:hit], :<, 1.0
    @engine.gear.equip(a, @world.spawn("starport:thruster_pack", into: a))
    assert_equal 1.0, @env.hinder(a, gun, nil)[:hit], "thrusters hold one steady"
    fist = { "item" => nil, "types" => ["blunt"], "damage" => [] }
    @world.move_actor(a, rm("starport:crater"), silent: true)
    assert_operator @env.hinder(a, fist, nil)[:factor], :<, 1.0
  end

  # -- ship against ship -------------------------------------------------------------------------------------------

  def two_submarines
    boot_fight("aquatic")
    a = walker("Aria", "saltmere:quay")
    b = walker("Bram", "saltmere:quay")
    x = vessel("saltmere:submarine", "saltmere:deep", a, at_pos: "gunner")
    y = vessel("saltmere:submarine", "saltmere:wreck_deck", b, at_pos: "captain")
    [x, y].each { |v| @vs.power_on(v) }
    [a, b, x, y]
  end

  def test_torpedoes_go_where_the_bow_points
    a, b, x, y = two_submarines
    cap = walker("Cora", "saltmere:quay")
    inside(cap, x, "control")
    @vs.board(cap, x, position: "captain")
    assert_match(/can't attack other players/, assert_raises(YamiMUD::ValidationError) { @vs.gun(a, y) }.message, "someone is aboard")
    @vs.leave(b, reason: :left, out: false, silent: true)
    @world.move_actor(b, rm("saltmere:quay"), silent: true)
    @env.ship_moved(x, "north")
    e = assert_raises(YamiMUD::ValidationError) { @vs.gun(a, y) }
    assert_match(/cannot be aimed west.*heads north/, e.message)
    assert_match(/You turn/, type(cap, "heading west", wait: 4))
    assert_equal "west", @env.heading(x)
    before = @rpg.resource_value(y, "hull").to_f
    @vs.components(y).each { |i, *| @world.destroy(i) if i.proto_id == "saltmere:decoy_launcher" }
    assert @vs.gun(a, y)
    fight_on(30)
    assert_operator @rpg.resource_value(y, "hull").to_f, :<, before, a.heard.last(5).join("\n")
    assert_match(/torpedo/i, said(a) + said(cap))
  end

  # A shield takes the blow while power feeds it: then the hull, its parts
  # and the crew feel nothing of it. It fills again, for energy.
  def test_a_shield_takes_damage_before_the_hull
    boot_fight("space")
    a = walker("Aria", "starport:concourse")
    y = vessel("starport:shuttle", "starport:low_orbit", a)
    @vs.power_on(y)
    val = ->(id) { @rpg.resource_value(y, id).to_f }
    full = val.call("shield")
    hull = val.call("hull")
    assert_operator full, :>, 20
    assert_equal [[y, "shield", 20.0]], @vs.share_damage(y, 20.0, nil)
    strike = lambda { |n|
      shares = @vs.share_damage(y, n, nil)
      @rpg.atomic(reason: :damage) do |t|
        rest = n - Array(shares).sum { |e, id, k| t.on(e).consume(id, k); k }
        t.on(y).consume("hull", rest, partial: true) if rest.positive?
      end
      @engine.events.publish(:combat_damage_applied, outcome: nil, target: y, amount: n)
    }
    hits = []
    @engine.events.subscribe(:vehicle_shield_hit, owner: :test) { |e| hits << e.data.slice(:amount, :left) }
    strike.call(20.0)
    assert_in_delta full - 20, val.call("shield"), 0.1
    assert_in_delta hull, val.call("hull"), 0.01
    strike.call(full)
    assert_in_delta 0, val.call("shield"), 0.01
    assert_in_delta hull - 20, val.call("hull"), 0.1
    assert_equal 2, hits.size
    # it waits, then fills, and that costs energy
    energy = val.call("reactor_energy")
    @vs.power_tick(y, 2.0)
    assert_in_delta 0, val.call("shield"), 0.01
    pump(14, step: 1)
    assert_operator val.call("shield"), :>, 1
    assert_operator energy, :>=, val.call("reactor_energy")
    # without power it holds nothing
    @vs.power_off(y)
    assert_nil @vs.share_damage(y, 10.0, nil)
  end

  # At night nobody sees the other boat: the sonar does, once it is locked on.
  def test_a_lock_aims_in_the_dark
    a, b, x, y = two_submarines
    cap = walker("Cora", "saltmere:quay")
    inside(cap, x, "control")
    @vs.board(cap, x, position: "captain")
    @vs.leave(b, reason: :left, out: false, silent: true)
    @world.move_actor(b, rm("saltmere:quay"), silent: true)
    @env.ship_moved(x, "west")
    fair_weather!(phase: "night")
    refute @c.visible_in?(cap, y, 1)
    e = assert_raises(YamiMUD::ValidationError) { @vs.gun(a, y) }
    assert_match(/can't see .*lockon/, e.message)
    @vs.lockon(a, x, y)
    refute @c.visible_in?(cap, y, 1), "it takes a moment"
    fight_on(6)
    assert @c.visible_in?(cap, y, 1)
    refute @c.visible_in?(cap, y, 40), "no farther than the sensor reaches"
    assert_match(/has no part called rudder \(hull, engine, superstructure\)/, type(a, "gun submarine at rudder"))
    assert_match(/open fire on .*, aiming for the engine/, type(a, "gun submarine at engine"))
    aimed = []
    @engine.events.subscribe(:combat_damage_applied, owner: :test) { |e| aimed << e[:outcome].part }
    @vs.components(y).each { |i, *| @world.destroy(i) if i.proto_id == "saltmere:decoy_launcher" }
    fight_on(30)
    assert_includes aimed, "engine"
    @world.move_actor(b, y.room, silent: true)
    refute @c.visible_in?(b, x, 1), "only for the boat that is locked on"
  end

  def test_decoys_and_lasers_stop_some_of_what_comes
    _a, _b, x, y = two_submarines
    hits = (1..200).count do |i|
      @t += 3
      @env.shot_down?({ seed: i * 7919, noun: "torpedo" }, y)
    end
    assert_includes 60..140, hits, "about half"
    refute @env.shot_down?({ seed: 1, noun: "torpedo" }, walker("Dana", "saltmere:quay")), "people have none"
    @vs.power_off(y)
    assert_equal(0, (1..50).count { |i| @t += 3; @env.shot_down?({ seed: i, noun: "torpedo" }, y) })
    assert x.world
  end

  def test_sonar_hears_only_in_water
    _a, _b, x, y = two_submarines
    assert(@vs.scan(x).any? { |c| c.entity.equal?(y) })
    plane = @world.spawn("motorpool:jeep", into: rm("saltmere:heron_beach"))
    refute(@vs.scan(x).any? { |c| c.entity.equal?(plane) })
    radar = @vs.defs.sensor("radar")
    assert_equal 0.0, @env.sensing(radar, rm("saltmere:open_sea"), rm("saltmere:deep"))
    assert_equal 1.0, @env.sensing(radar, rm("saltmere:open_sea"), rm("saltmere:quay"))
  end

  def test_a_damaged_hull_takes_in_water
    boot_fight("aquatic")
    v = vessel("saltmere:submarine", "saltmere:deep")
    seen = []
    @engine.events.subscribe(:hull_breached, owner: self) { |e| seen << e[:compartment] }
    @rpg.consume(v, "hull", 500, partial: true, reason: :test)
    @engine.events.publish(:combat_damage_applied, target: v)
    assert_equal 1, seen.size
    @rpg.consume(v, "hull", 100, partial: true, reason: :test)
    @engine.events.publish(:combat_damage_applied, target: v)
    assert_equal 2, seen.uniq.size, "the worse the hull, the more holes"
    pump(30, step: 1)
    assert_operator @env.flooding(v), :>, 0
  end

  def test_who_may_do_what_aboard
    a, _b, x, = two_submarines
    c = walker("Cora", "saltmere:quay")
    inside(c, x, "quarters")
    %w[anchor\ down pumps\ off bulkheads\ close lifesupport\ off heading\ west ballast\ 50].each do |line|
      assert_match(/not for you to do/, type(c, line), line)
    end
    assert_match(/not for you to do/, type(a, "heading west"), "a gunner does not steer")
    inside(c, x, "engine_room")
    @vs.board(c, x, position: "engineer")
    assert_match(/pumps are off/, type(c, "pumps off"))
    assert_match(/tanks are 50% full/, type(c, "ballast 50"))
    assert_match(/not for you to do/, type(c, "heading west"))
  end
end
