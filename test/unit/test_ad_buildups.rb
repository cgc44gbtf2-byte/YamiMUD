# frozen_string_literal: true

require_relative "../test_helper"
require "yaml"

# 1.0.12: every Ashen Dominion technique has its own build-up line, told
# under its heading, so a technique is never announced by its name alone.
class TestAdBuildups < Minitest::Test
  ROOT = File.expand_path("../../content/ashen_dominion/data", __dir__)

  # (1.0.13: the seven categories, and the roster's techniques in
  # techniques.yml, whose build-ups are in technique_buildups.yml)
  def abilities
    p = YAML.safe_load_file(File.join(ROOT, "proficiencies.yml"))
    t = YAML.safe_load_file(File.join(ROOT, "techniques.yml"))
    p.reject { |k, _| k == "general" }.values.flat_map { |c| c.values.flat_map { |x| x["abilities"] || [] } } + p["general"] +
      t.values.flat_map { |c| c.values.flat_map { |x| x["techniques"].map { |r| { "id" => r[0] } } } }
  end

  def presentation
    pres = YAML.safe_load_file(File.join(ROOT, "combat_presentation.yml"))["abilities"]
    more = YAML.safe_load_file(File.join(ROOT, "technique_buildups.yml")).transform_values { |l| { "activate" => l } }
    more.merge(pres)
  end

  def test_every_technique_has_its_own_buildup
    pres = presentation
    missing = abilities.map { |a| a["id"] }.reject { |id| pres.dig(id, "activate") }
    assert_empty missing, "techniques with no build-up line"
    lines = abilities.map { |a| Array(pres.dig(a["id"], "activate")).first }
    assert_equal lines.size, lines.uniq.size, "each build-up is its own"
    lines.each { |l| refute_match(/%\{(?!attacker|attackers|own|target|targets|s|es|ies)\w+\}/, l) }
  end

  def test_every_companion_technique_has_its_own_buildup
    pres = YAML.safe_load_file(File.join(ROOT, "combat_presentation.yml"))["abilities"]
    comps = YAML.safe_load_file(File.join(ROOT, "companions.yml")).values.flat_map(&:values) +
            YAML.safe_load_file(File.join(ROOT, "companions_frontier.yml")).values +
            YAML.safe_load_file(File.join(ROOT, "encounters.yml"))["companions"].values
    missing = comps.map { |c| c["abilities"].first }.reject { |id| pres.dig(id, "activate") }
    assert_empty missing
    assert_operator comps.size, :>=, 28
  end

  def test_a_name_is_said_once
    pres = presentation
    pres.each do |id, m|
      Array(m["activate"]).each { |l| assert_operator l.scan(/%\{attackers?\}/).size, :<=, 1, "#{id}: #{l}" }
    end
  end

  def test_fallback_buildup_for_any_other_technique
    n = YamiMUD::Presentation::Narration
    narr = n.new(nil)
    narr.define_singleton_method(:best) { |*_| nil }
    f = n::Facts.new(attacker: "Oda", attackers: "Oda's", ability: "Strange Art", category: "unarmed_attack",
                     hits: 1, area: false, kind: "attack", seed: 1, mode: "standard")
    line = narr.activation(f)
    refute_nil line
    assert_includes line, "Oda"
    f.hits = 4
    assert_match(/flurry|rhythm/, narr.activation(f))
  end
end
