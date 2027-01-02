# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../ashen_dominion_support"

# (1.0.36) Basic attacks beside techniques: every round by themselves, as
# many as the weapon and Speed allow, whatever technique is under way.
class TestADBasicAttacks < Minitest::Test
  include AshenDominionSupport

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(ROOT, "content"), @root)
    @t = 0
    ad_boot
    @done = Hash.new { |h, k| h[k] = [] }.compare_by_identity
    @engine.events.subscribe(:combat_action_started) { |e| @done[e[:actor]] << [@c.clock_now, e[:act].defn.id, e[:act]] }
  end

  def pair(speed: 10, name: "Yami", foe: "ashmaw", profs: %w[swordsmanship engineering])
    c = prepare!(ad_char(name, profs: profs))
    road = @world.room("ad_wastes:old_highway")
    road.npcs.dup.each { |n| @world.destroy(n) }
    @engine.companions.companions_of(c).each { |x| x.move_to(@world.room("ad_kharn:muster_yard")) }
    @world.place_character(c, road)
    @rpg.set_base(c, "speed", speed)
    [c, @world.spawn("ad_catalog:#{foe}", into: road)]
  end

  def rounds(n, *who)
    (n * 8).times do
      advance(0.25)
      @c.run_timeline
      who.each { |c| @rpg.set_resource(c, :health, @rpg.resource_max(c, :health)) if c.world && @c.alive?(c) }
    end
  end

  def blows(c, id = "attack") = @done[c].select { |_, x, _| x == id }

  def line(c, text)
    s = FakeSession.new(c, "player")
    @engine.dispatcher.dispatch(s, text)
    ANSI.strip(s.lines.join("\n"))
  end

  def test_they_go_on_whatever_technique_is_under_way
    c, foe = pair
    line(c, "kill ashmaw")
    rounds(1, c, foe)
    line(c, "alias rc riving cut")
    line(c, "rc")
    rounds(9, c, foe)
    assert_equal 1, blows(c, "ad_riving_cut").size, "typed by its shortcut alone, in the middle of a fight"
    by_round = blows(c).group_by { |t, _, _| ((t - c.fighter.engagement.started) / 2).round }
    assert_equal (0..9).to_a, (by_round.keys & (0..9).to_a).sort, "one or more every round"
    t = blows(c, "ad_riving_cut").first.last.data[:begins]
    assert(blows(c).any? { |at, _, _| (at - t).abs < 0.01 }, "in its own round too")
    assert(blows(c).any? { |at, _, _| (at - t - 2).abs < 0.01 }, "and while recovering from it")
  end

  def test_speed_decides_how_many
    counts = [10, 60, 140].map.with_index do |sp, i|
      c, foe = pair(speed: sp, name: "Quick#{('a'.ord + i).chr}")
      line(c, "kill ashmaw")
      rounds(20, c, foe)
      n = blows(c).size
      @c.leave(c, reason: :left)
      n
    end
    assert_equal counts.sort, counts
    assert_in_delta 21, counts[0], 5, "about one a round to begin with"
    assert_operator counts[1], :>=, counts[0] * 1.4
    assert_operator counts[2], :>=, counts[0] * 2.2
  end

  # Fewer, weightier blows for the same damage a second as they had before rounds.
  def test_they_are_worth_what_they_were
    c, foe = pair(speed: 40)
    @c.engage(c, foe)
    d = @c.rounds_def(c.fighter.engagement)
    a = @c.basic_plan(c)
    n, worth = @c.basic_rate(a, d, @c.basics_def(d))
    classic = @c.classic_timing(a)
    assert_in_delta 2.0 / (classic[:exec] + classic[:recovery] + classic[:prep] + 0.1), n * worth, 0.001
    assert_match(/Basic attacks: \d\.\d a round \(Speed and your weapon\)/, line(c, "combat"))
  end

  def test_attack_typed_costs_no_round_and_adds_no_blow
    c, foe = pair
    d, other = pair(name: "Still")
    @world.place_character(c, @world.room("ad_wastes:old_highway"))
    foe = @world.spawn("ad_catalog:ashmaw", into: c.room) unless foe.world
    line(c, "kill ashmaw")
    40.times do
      line(c, "attack ashmaw")
      advance(0.25)
      @c.run_timeline
      @rpg.set_resource(c, :health, @rpg.resource_max(c, :health))
    end
    assert_operator blows(c).size, :<=, 8, "five rounds"
    assert_nil c.fighter.current, "nothing holds a technique up"
    refute_nil d
    refute_nil other
  end

  def test_a_slow_gun_is_brought_to_bear_between_shots
    c, foe = pair(profs: %w[heavy_weapons engineering])
    gun = c.items.find { |i| @g.gear?(i) && @g.view(i).weapon&.[]("class") == "heavy_gun" }
    @g.worn_items(c).keys.select { |i| @g.view(i).weapon }.each { |i| @g.unequip(c, i) }
    @g.equip(c, gun, force: true)
    line(c, "kill ashmaw")
    rounds(10, c, foe)
    assert_includes 4..9, blows(c, "shoot").size, "less than one a round"
    assert_match(/You bring your thresher cannon to bear/, ANSI.strip(c.heard.join("\n")))
  end

  def test_what_is_typed_while_stumbling_waits_for_the_round
    c, foe = pair
    @c.hold(foe)
    line(c, "kill ashmaw")
    rounds(1, c, foe)
    advance(0.5)
    @c.run_timeline
    @c.set_state(c, "staggered", duration: 0.8)
    out = line(c, "riving cut")
    refute_match(/can't/, out)
    rounds(1, c, foe)
    assert_equal 1, blows(c, "ad_riving_cut").size
  end
end
