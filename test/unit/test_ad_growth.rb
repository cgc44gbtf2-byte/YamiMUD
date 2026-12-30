# frozen_string_literal: true

require_relative "../test_helper"
require "ashen_dominion_support"

# Statistics grow with use (1.0.32, data/growth.yml).
class TestADGrowth < Minitest::Test
  include AshenDominionSupport

  STATS_ALL = %w[strength speed durability reflexes perception energy_control ability_output intelligence].freeze

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(ROOT, "content"), @root)
    @t = 0
    ad_boot
    @c1 = prepare!(ad_char("Grower"))
    @g = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADGrowth")
    @api = @engine.api
  end

  def teardown
    @engine&.shutdown!
    super
  end

  def run_line(c, line)
    s = FakeSession.new(c, "player")
    @engine.dispatcher.dispatch(s, line)
    ANSI.strip(s.lines.join("\n"))
  end

  def grown(stat) = @rpg.block(@c1).progression(stat)
  def natural(stat) = @rpg.value(@c1, stat, :natural)

  # n marks, as time allows, with a new day every 200.
  def mark(stat, n, **kw)
    n.times do |i|
      forget_day(stat) if (i % 200).zero?
      @t += 20
      @g.mark!(@c1, stat, @api, 1.0, **kw)
    end
  end

  def forget_day(stat)
    s = @c1["ad"].dup
    return unless s.dig("growth", stat)

    s["growth"] = s["growth"].merge(stat => s["growth"][stat].merge("d" => 0))
    @c1["ad"] = s
  end

  def test_each_step_takes_longer_and_it_ends_at_ten
    was = natural("strength")
    mark("strength", 39)
    assert_equal was, natural("strength")
    @c1.heard.clear
    mark("strength", 1)
    assert_equal was + 1, natural("strength")
    assert(@c1.heard.any? { |l| l.include?("Your Strength has grown with use: it is now #{(was + 1).to_i}.") }, @c1.heard.inspect)
    mark("strength", 79)
    assert_equal 1, grown("strength")
    mark("strength", 1)
    assert_equal 2, grown("strength")
    mark("strength", 2400)
    assert_equal 10, grown("strength"), "never more than the limit"
    assert_equal was + 10, natural("strength")
  end

  def test_not_faster_than_its_pace_nor_past_a_days_worth
    @t += 60
    30.times { @g.mark!(@c1, "speed", @api) }
    assert_equal 1.0, @g.marks(@c1, "speed")["m"], "one in twenty seconds"
    400.times do
      @t += 20
      @g.mark!(@c1, "speed", @api)
    end
    assert_equal 240, @g.marks(@c1, "speed")["u"], "a day's worth"
  end

  def test_practice_builds_what_a_proficiency_leans_on
    @t += 60
    @rpg.practise!(@c1, @rpg.defs.skill("swordsmanship"), 2.0, key: "t:1", source: "combat_hit")
    assert_equal 1.0, @g.marks(@c1, "strength")["m"]
    assert_equal 0.5, @g.marks(@c1, "reflexes")["m"]
    assert_empty @g.marks(@c1, "intelligence")
  end

  def test_what_is_not_practice_builds_nothing
    %w[trainer:x instructor:y origin script branch:swordsmanship].each do |src|
      @t += 60
      @rpg.award_skill_xp(@c1, "swordsmanship", 5, source: src)
    end
    STATS_ALL.each { |s| assert_empty @g.marks(@c1, s), s }
  end

  # Growth only watches: practice is worth what the other rules make it.
  def test_practice_is_worth_the_same
    hook = @rpg.defs.hooks[:skill_progression].find { |h| h.source_location.first.end_with?("growth.rb") }
    refute_nil hook
    @t += 60
    assert_equal 3.25, hook.call(@c1, "swordsmanship", 3.25, "combat_hit", @api)
    assert_equal 1.0, @g.marks(@c1, "strength")["m"]
  end

  # Every proficiency builds something, and every statistic can be built.
  def test_nothing_is_left_out
    builds = @g::BUILDS
    assert_operator builds.size, :>=, 58
    builds.each { |k, v| refute_empty v, k }
    often = builds.values.flatten.tally
    STATS_ALL.each { |s| assert_operator often[s].to_i, :>=, 3, "#{s}: built by several (#{often})" }
  end

  def test_training_gives_the_first_steps_only
    mark("strength", 79, training: true)
    assert_equal 0, grown("strength"), "half as fast"
    mark("strength", 1, training: true)
    assert_equal 1, grown("strength")
    mark("strength", 1000, training: true)
    assert_equal 2, grown("strength"), "and no further"
    mark("strength", 125)
    assert_equal 3, grown("strength"), "real use goes on"
  end

  def test_a_real_bout_on_the_training_ground
    @world.place_character(@c1, @world.room("ad_kharn:drill_hall"))
    skill = @rpg.skill_value(@c1, "swordsmanship")
    run_line(@c1, "kill post")
    240.times do
      advance(0.25)
      @c.run_timeline
    end
    assert_operator STATS_ALL.sum { |s| @g.marks(@c1, s)["m"].to_f }, :>, 0, "it built something"
    assert_operator @rpg.skill_value(@c1, "swordsmanship"), :>, skill, "and practised the blade"
    STATS_ALL.each { |s| assert_operator @g.marks(@c1, s)["m"].to_f % 0.25, :==, 0 }
  end

  # An ordinary attack names no weapon of its own; the skills' "when" rules
  # see what it is made with all the same (they saw none before 1.0.32, so
  # only techniques gave a weapon's proficiency practice).
  def test_plain_blows_practise_the_weapon_in_hand
    @world.place_character(@c1, @world.room("ad_wastes:old_highway"))
    foe = @world.spawn("ad_catalog:ashmaw", into: @c1.room)
    gained = Hash.new(0.0)
    blows = []
    @engine.events.subscribe(:skill_experience_gained) { |e| gained[e[:skill]] += e[:amount] if e[:entity].equal?(@c1) && e[:source] == "combat_hit" }
    @engine.events.subscribe(:combat_attack_connected) { |e| blows << e[:act] if e[:outcome].attacker.equal?(@c1) }
    run_line(@c1, "autotech off")
    run_line(@c1, "kill ashmaw")
    400.times do
      break if gained["swordsmanship"].positive?

      advance(0.25)
      @c.run_timeline
      @rpg.set_resource(@c1, :health, @rpg.resource_max(@c1, :health))
      @rpg.set_resource(foe, :health, @rpg.resource_max(foe, :health)) if @c.send(:alive?, foe)
    end
    assert_nil blows.first.weapon
    assert_equal %w[sword], @rpg.combat_attrs(blows.first)["weapon_classes"]
    assert_operator gained["swordsmanship"], :>, 0
    assert_operator @g.marks(@c1, "strength")["m"].to_f, :>, 0
  end

  # These lost their direct practice when 1.0.13 gave them their techniques'.
  def test_doing_the_thing_itself_is_practice
    { "swordsmanship" => "combat_hit", "spearmanship" => "combat_hit", "unarmed_combat" => "combat_hit", "evasion" => "combat_defense",
      "medicine" => "treat", "mining" => "extract" }.each do |skill, on|
      assert_equal [on, "technique"], @rpg.defs.skill(skill).skill["practice"].map { |r| r["on"] }.uniq, skill
    end
  end

  # Targets practise a proficiency at half the pace, and only up to Adept.
  def test_practice_on_targets_is_half_as_fast_and_ends_at_adept
    rule = @rpg.defs.hooks[:skill_progression].find { |h| h.source_location.first.end_with?("training.rb") }
    worth = ->(source = "combat_hit") { rule.call(@c1, "swordsmanship", 4.0, source, @api) }
    @world.place_character(@c1, @world.room("ad_kharn:drill_hall"))
    assert_equal 4.0, worth.call, "not fighting a target"
    run_line(@c1, "kill post")
    assert(@c.opponents(@c1).to_a.all? { |o| @c.practice_target?(o) })
    assert_equal 2.0, worth.call
    assert_equal 2.0, worth.call("technique")
    assert_equal 4.0, worth.call("trainer:x"), "a lesson is a lesson"
    set = ->(v) { @rpg.progress(@c1, "swordsmanship", v - @rpg.skill_value(@c1, "swordsmanship"), reason: :test) }
    set.call(399)
    assert_in_delta 1.0, worth.call, 0.02
    set.call(400)
    @c1.heard.clear
    2.times { assert_equal false, worth.call }
    assert_equal 1, @c1.heard.grep(/Targets have taught you all they can of Swordsmanship/).size, "said once"
    # and a real opponent goes on
    run_line(@c1, "training stop")
    @world.place_character(@c1, @world.room("ad_wastes:old_highway"))
    assert_equal 4.0, worth.call
  end

  def test_a_companion_masters_its_abilities_on_targets_without_bond
    @world.place_character(@c1, @world.room("ad_kharn:drill_hall"))
    cs = @engine.companions
    comp = cs.companions_of(@c1).first
    a = cs.abilities(comp).find { |x| x["action"] && x["kind"] != "passive" }
    target = @c1.room.npcs.find { |n| n.props&.dig("ad_training") }
    bond = cs.bond(comp)
    act = Struct.new(:action, :targets)
    cs.practiced(comp, act.new(a["action"], [target]))
    assert_equal 1, cs.send(:cd, comp).dig("mu", a.id)
    assert_equal bond, cs.bond(comp)
  end

  Outcome = Struct.new(:defender, :attacker, :contact, :final, :prevented)

  def test_blows_from_creatures
    foe = @world.spawn("ad_catalog:ashmaw", into: @c1.room)
    hp = @rpg.resource_max(@c1, :health)
    @t += 60
    @g.struck(Outcome.new(@c1, foe, "hit", hp * 0.005, 0), @api)
    assert_empty @g.marks(@c1, "durability"), "a scratch"
    @g.struck(Outcome.new(@c1, foe, "hit", hp * 0.1, 0), @api)
    assert_equal 1.0, @g.marks(@c1, "durability")["m"]
    @g.struck(Outcome.new(@c1, foe, "dodged", 0, 0), @api)
    assert_equal 1.0, @g.marks(@c1, "reflexes")["m"]
    @t += 60
    @g.struck(Outcome.new(@c1, ad_char("Friend"), "hit", hp * 0.1, 0), @api)
    assert_equal 1.0, @g.marks(@c1, "durability")["m"], "not from another player"
  end

  def test_the_command
    mark("intelligence", 60)
    out = run_line(@c1, "growth")
    assert_match(/Intelligence\s+\d+\s+\+1 of 10\s+25%/, out)
  end
end
