# frozen_string_literal: true

require_relative "../test_helper"

# (1.2.0) The combat simulator makes its fighters once and uses them for
# every battle. A technique's weakening that was still running at the end of
# one stayed for good, for the clock starts anew with each: after a few
# hundred battles an opponent had 4 Reflexes instead of 20, and what was
# measured depended on what had been measured before.
class TestCombatSimulationReset < Minitest::Test
  PACKS = %w[example rpg resources equipment combat].freeze

  def setup
    super
    @sim = YamiMUD::Combat::Simulation::Runner.new(nil, packs: PACKS)
  end

  def teardown
    @sim&.close
    super
  end

  def test_every_battle_begins_with_whole_fighters
    side = { "stats" => { "strength" => 20, "reflexes" => 20 }, "weapon" => nil }.compact
    sc = { "rooms" => 0, "sides" => [side.merge("name" => "a"), side.merge("name" => "b")] }
    @sim.run(sc, battles: 1, seed: 1)
    engine = @sim.instance_variable_get(:@engine)
    f = @sim.instance_variable_get(:@pool).values.flatten.first
    rpg = engine.rpg
    gear = rpg.apply_modifier(f, stat: "strength", op: "add", value: 3, source: "equipment:x", category: "equipment")
    rpg.apply_modifier(f, stat: "reflexes", op: "percent", value: -80, source: "technique:x", category: "skill", duration: 600)
    rpg.apply_modifier(f, stat: "durability", op: "add", value: -5, source: "aura:x", category: "environment", duration: 30)
    assert_operator rpg.value(f, "reflexes"), :<, 10
    @sim.send(:reset, f)
    assert_equal 20, rpg.value(f, "reflexes").round
    assert_empty rpg.block(f).modifiers.select(&:expires_at)
    assert_equal 23, rpg.value(f, "strength").round, "what has no end is theirs"
    assert gear
    # the same seed gives the same battle, whatever was fought between
    one = @sim.run(sc, battles: 5, seed: 7)
    @sim.run(sc, battles: 3, seed: 99)
    assert_equal one.to_h.reject { |k, _| k.to_s.match?(/seconds|time|rate/) }, @sim.run(sc, battles: 5, seed: 7).to_h.reject { |k, _| k.to_s.match?(/seconds|time|rate/) }
  end
end
