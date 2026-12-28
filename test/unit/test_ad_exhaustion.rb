# frozen_string_literal: true

require_relative "../test_helper"
require "ashen_dominion_support"

# Exhaustion (1.0.31): out of stamina, a player's techniques are weaker,
# whatever they cost, until a fifth of it is back.
class TestADExhaustion < Minitest::Test
  include AshenDominionSupport

  Ctx = Struct.new(:act, :combatant, :target)

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(ROOT, "content"), @root)
    @t = 0
    ad_boot
    @hero = prepare!(ad_char("Tired"))
    @world.place_character(@hero, @world.room("ad_wastes:old_highway"))
    @foe = @world.spawn("ad_catalog:ashmaw", into: @hero.room)
    @rpg.ensure_stats(@foe)
    @ex = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADExhaustion")
  end

  def teardown
    @engine&.shutdown!
    super
  end

  def stamina(pct, who = @hero) = @rpg.set_resource(who, :stamina, @rpg.resource_max(who, :stamina) * pct / 100.0)
  def tired?(who = @hero) = @c.states(who).key?("exhausted")

  # An action of this kind, begun now.
  def begun(id, who = @hero)
    d = @c.defs.get(:action, id) or flunk("no action #{id}")
    now = @c.clock_now
    Struct.new(:actor, :defn, :prep_end, :data).new(who, d, now, { timing: { prep: 0.0 } })
  end

  def technique(cost)
    @c.defs.all(:action).values.find do |d|
      @rpg.technique_actions.key?(d.id) && d["kind"].to_s == "attack" && d["users"].to_s != "npcs" && (d["costs"] || {}).keys.map(&:to_s) == [cost]
    end.id
  end

  def test_it_begins_when_stamina_runs_out_and_ends_at_a_fifth
    stamina(100)
    refute tired?
    stamina(6)
    refute tired?, "not before it has run out"
    @hero.heard.clear
    stamina(4)
    assert tired?
    assert(@hero.heard.any? { |l| l.include?("You are exhausted: your techniques hit softer and miss more") }, @hero.heard.inspect)
    assert_equal "debuff", @c.state_kind(@c.defs.state("exhausted")), "score lists it with what weakens you"
    @hero.heard.clear
    stamina(3)
    stamina(12)
    assert tired?, "a little back is not enough"
    assert_empty @hero.heard.grep(/exhausted/), "told once"
    stamina(20)
    refute tired?
    assert(@hero.heard.any? { |l| l.include?("You catch your breath.") })
    stamina(12)
    refute tired?, "and not again until it runs out"
  end

  # Nothing touches the stamina: time alone brings it back.
  def test_it_ends_by_itself
    stamina(0)
    assert tired?
    # (the server looks every tenth of a second)
    60.times { advance(1); @rpg.fire_thresholds }
    assert_operator @rpg.resource_value(@hero, :stamina), :>, 20
    refute tired?
  end

  def test_techniques_are_weaker_whatever_they_cost
    comps = [{ "type" => "slashing", "raw" => 100.0 }]
    %w[stamina energy].each do |cost|
      id = technique(cost)
      stamina(100)
      advance(1)
      ctx = Ctx.new(begun(id), @hero, @foe)
      fresh = [@c.formula(:accuracy, 0.8, ctx), @c.formula(:damage, comps.map(&:dup), ctx).sum { |c| c["raw"] }]
      stamina(0)
      advance(0.1)
      ctx = Ctx.new(begun(id), @hero, @foe)
      assert tired?
      worn = [@c.formula(:accuracy, 0.8, ctx), @c.formula(:damage, comps.map(&:dup), ctx).sum { |c| c["raw"] }]
      assert_in_delta fresh[0] * 0.9, worn[0], 1e-6, "#{id} (#{cost}) hits less"
      assert_in_delta fresh[1] * 0.8, worn[1], 1e-6, "#{id} (#{cost}) hits softer"
    end
  end

  def test_what_it_leaves_alone
    stamina(0)
    advance(0.1)
    api = @engine.api
    assert @ex.weakens?(begun(technique("energy")), api)
    %w[attack kick].each { |id| refute @ex.weakens?(begun(id), api), "#{id} is no technique" }
    refute @ex.weakens?(begun(technique("energy"), @foe), api), "creatures are as they were"
    # the technique that spent the last of it began before
    stamina(100)
    last = begun(technique("stamina"))
    stamina(0)
    refute @ex.weakens?(last, api), "it lands in full"
  end

  def test_a_real_energy_technique_still_works
    stamina(0)
    advance(0.1)
    id = technique("energy")
    @rpg.technique_actions[id].each do |t|
      t.skills.each_key { |s| @rpg.learn_skill(@hero, s, via: "test", force: true) unless @rpg.learned_skill?(@hero, s); @rpg.award_skill_xp(@hero, s, 1000, source: "test") }
      @rpg.learn_technique(@hero, t.id, via: "test", force: true)
    end
    why = @rpg.technique_check(@hero, id)
    skip "needs its weapon: #{why}" if why.to_s.include?("equipment")
    assert_nil why
    @c.engage(@hero, @foe)
    a = @c.act(@hero, id, target: @foe, by: :player)
    refute_nil a, "weaker, not blocked"
    assert @ex.weakens?(a, @engine.api), "a real action, as the fight makes it"
  end

  def test_a_save_made_tired_is_put_right_at_login
    stamina(0)
    assert tired?
    stamina(100)
    @c.set_state(@hero, "exhausted", source: "test") # (as an old save would bring it)
    @engine.events.publish(:character_login, character: @hero, session: @hero.session)
    refute tired?
  end
end
