# frozen_string_literal: true

require "test_helper"
require "ashen_dominion_support"

# (1.0.13) The progression framework alongside what was already there:
# equipment sets, transformations, a character's own passives, and their
# companion's passives and techniques. Each adds its own part, under its own
# source, and comes off on its own; none takes another's place.
class TestAdInteractions < Minitest::Test
  include AshenDominionSupport

  SETS = YAML.safe_load_file(File.join(YamiMUD::ROOT, "content", "ashen_dominion", "data", "equipment_sets.yml"))

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
    srand(7)
    ad_boot
    advance(1)
  end

  def teardown
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    super
  end

  def cs = @engine.companions
  def pack(name) = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval(name)

  def wear(c, sid, n)
    SETS.dig("sets", sid, "pieces").first(n).map do |p|
      it = @world.spawn("ad_catalog:#{Array(p[0]).first}", into: c)
      @g.equip(c, it, force: true)
      it
    end.tap { @g.inventory_changed(c) }
  end

  def mods(c, stat) = c.stats.modifiers.select { |m| m.stat.to_s == stat.to_s }
  def part(c, stat, prefix) = mods(c, stat).select { |m| m.source.to_s.start_with?(prefix) }.sum { |m| m.value.to_f }

  def use!(c, a) = @engine.events.publish(:technique_used, entity: c, technique: a["id"], action: a["id"], act: nil)

  def test_sets_transformations_and_both_kinds_of_passive_add_up_and_come_off_separately
    c = ad_char("Layered", civ: "iron_dominion", companion: "bulwark_hound")
    comp = cs.companions_of(c).first
    passives_before = Array(c["ad"]["passives"]).size
    advance(6) # (its companion's passives settle)
    natural = @rpg.value(c, :durability, :natural)

    pieces = wear(c, "iron_juggernaut", 2)
    advance(1)
    set = mods(c, :durability).reject { |m| m.source.to_s.start_with?("ad_") || m.source.to_s.start_with?("technique:") }.sum { |m| m.value.to_f }
    assert_operator set, :>=, 2, "the set's two-piece bonus"
    companion = part(c, :durability, "ad_companion_passive")
    assert_operator companion, :>, 0, "its companion's passive"

    forms = AD_FORMS.(pack("AD_TECH")).first(2)
    assert_equal 2, forms.size
    @rpg.apply_modifier(c, target: "stat", stat: :durability, op: "add", value: 3, source: "technique:#{forms[0]['id']}")
    use!(c, forms[0])
    pack("ADCompTech").boost!(@api, c, [["durability", 2]], "ad_comptech:#{comp.id}:defend")

    total = mods(c, :durability).sum { |m| m.value.to_f }
    assert_in_delta set + companion + 3 + 2, total, 0.01, "each adds its own part, none multiplies another"
    assert_equal passives_before, Array(c["ad"]["passives"]).size, "a companion's passives never take a character passive's place"

    # a second transformation replaces the first, and touches nothing else
    @rpg.apply_modifier(c, target: "stat", stat: :durability, op: "add", value: 4, source: "technique:#{forms[1]['id']}")
    use!(c, forms[1])
    assert_in_delta 0, part(c, :durability, "technique:#{forms[0]['id']}"), 0.01, "the first form ends"
    assert_in_delta 4, part(c, :durability, "technique:#{forms[1]['id']}"), 0.01
    assert_in_delta companion, part(c, :durability, "ad_companion_passive"), 0.01, "its companion's passive stays"

    # its companion away: its passive goes; the set stays
    cs.send(:cd, comp)["s"] = "stowed"
    pack("ADCompanionPassives").sweep!(@api, c)
    assert_in_delta 0, part(c, :durability, "ad_companion_passive"), 0.01, "apart, its passive goes"
    assert_operator mods(c, :durability).reject { |m| m.source.to_s.start_with?("ad_") || m.source.to_s.start_with?("technique:") }.sum { |m| m.value.to_f }, :>=, 2, "the set still counts"

    # the set off: only the set's part goes
    pieces.each { |p| @g.unequip(c, p) }
    @g.inventory_changed(c)
    advance(1)
    assert_in_delta 4 + 2, mods(c, :durability).sum { |m| m.value.to_f }, 0.01, "the transformation and the technique's boost remain"
    assert_equal natural, @rpg.value(c, :durability, :natural), "its natural value is never touched"
  end

  # Character passives are as creation made them; companions bring their
  # own, kept apart (their own data), and an owner's bonus from all of them
  # together stays under its cap however many there are.
  def test_character_and_companion_passives_stay_apart_and_capped
    c = ad_char("Keeper", civ: "veiled_covenant", companion: "echo_wisp")
    mine = Array(c["ad"]["passives"]).dup
    3.times { |i| cs.grant!(c, "ad_#{%w[bulwark_hound geode_hound sentinel_automaton][i]}", source: "test") rescue nil }
    cs.companions_of(c).each { |x| @world.move_actor(x, c.room, silent: true) unless x.room.equal?(c.room) }
    advance(12)
    assert_equal mine, Array(c["ad"]["passives"]), "a character's passives are unchanged"
    cap = ad_data("settings").dig("companion_passives", "owner_cap").to_f
    %i[durability strength perception energy_control reflexes intelligence speed ability_output].each do |st|
      assert_operator part(c, st, "ad_companion_passive"), :<=, cap, "#{st}: never past the cap"
    end
  end

  AD_FORMS = ->(tech) { tech.values.select { |a| a.dig("ad", "transform") } }
end
