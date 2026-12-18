# frozen_string_literal: true

require_relative "../test_helper"
require "yaml"

# (1.0.10) Every elite, regional boss and world boss fought at its natural
# difficulty: the game's own prototypes (statistics, health, equipment,
# abilities, behaviour, phases, adds, resistances), nothing weakened, in
# the engine's headless combat simulation (Combat::Simulation, side
# "proto"), against prepared characters: statistics 22, 150 health, an
# ashsteel longsword and Dominion plate (what a player can buy or make; no
# abilities, companions or consumables, so real parties do better).
#
# The encounter sizes the game promises:
#   elites           two prepared characters win; alone, some are a fair
#                    fight and some are not (difficulty differs)
#   regional bosses  three win; two sometimes; one alone doesn't
#   world bosses     six win; three don't
class TestAshenDominionBalance < Minitest::Test
  PACKS = %w[example worldkit rpg resources equipment combat vehicles economy advancement appearance effects ranks skills
             skill_combat ascension companions parties notes extraction territory property warfare construction achievements
             ashen_dominion].freeze
  STATS = %w[strength speed durability reflexes perception energy_control ability_output intelligence].freeze

  def self.sim = @sim ||= YamiMUD::Combat::Simulation::Runner.new(nil, packs: PACKS)
  Minitest.after_run { @sim&.close }

  def creatures
    d = File.join(YamiMUD::ROOT, "content", "ashen_dominion", "data")
    YAML.load_file(File.join(d, "creatures.yml"))["creatures"].merge(YAML.load_file(File.join(d, "encounters.yml"))["creatures"])
  end

  def party(n) = { "name" => "party", "count" => n, "stats" => STATS.to_h { |s| [s, 22] }, "health" => 150,
                   "weapon" => "ad_catalog:ashsteel_longsword", "armor" => ["ad_catalog:dominion_plate"] }

  def wins(id, n, battles)
    r = self.class.sim.run({ "sides" => [party(n), { "name" => "foe", "proto" => "ad_catalog:#{id}" }], "limit" => 900 },
                           battles: battles, seed: 11)
    r["sides"]["party"]["wins"]
  end

  def ranked(rank) = creatures.select { |_, c| c["rank"] == rank }.keys

  def test_elites_are_a_pair_s_fight_and_differ_alone
    elites = ranked("elite")
    assert_operator elites.size, :>=, 48
    solo = {}
    elites.each do |id|
      assert_operator wins(id, 2, 3), :>=, 2, "two prepared characters beat #{id}"
      solo[id] = wins(id, 1, 2)
    end
    assert_operator solo.values.count(2), :>=, 5, "some elites are one prepared character's fight: #{solo}"
    assert_operator solo.values.count(0), :>=, 5, "some are not: #{solo}"
  end

  def test_regional_bosses_are_for_two_to_four
    bosses = ranked("boss")
    assert_operator bosses.size, :>=, 23
    bosses.each do |id|
      assert_operator wins(id, 3, 3), :>=, 2, "three prepared characters beat #{id}"
      assert_equal 0, wins(id, 1, 2), "one prepared character alone doesn't beat #{id}"
    end
  end

  def test_world_bosses_are_for_four_to_six
    ranked("world_boss").each do |id|
      assert_operator wins(id, 6, 3), :>=, 2, "six prepared characters beat #{id}"
      assert_equal 0, wins(id, 3, 2), "three don't beat #{id}"
    end
  end
end
