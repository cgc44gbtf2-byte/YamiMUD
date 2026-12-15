# frozen_string_literal: true

require_relative "../test_helper"

# Warfare's definitions and rules without a world: the registry, ranks and
# their permissions, schedules, reward and consequence shapes, the consent
# rule of diplomacy and the pack DSL.
class TestWarfareRules < Minitest::Test
  W = YamiMUD::Warfare
  V = YamiMUD::ValidationError

  def reg(ops = [], records = {}) = W::Registry.build(ops.map { |op| ["pack", op] }, records)

  def test_an_empty_registry_is_dormant_but_knows_the_builtin_states
    r = W::Registry.empty
    assert r.empty?
    assert_equal %w[allied at_war ceasefire friendly hostile neutral non_aggression rival vassal], r.ids(:state).sort
    assert r.state("at_war")["war"]
    assert_equal "hostile", r.state("rival")["relation"]
  end

  def test_definitions_build_with_rule_defaults_and_report_problems
    r = reg([[:rule, :define, "raid", { "name" => "Raid", "max_hours" => 2 }],
             [:objective, :define, "post", { "name" => "Post", "room" => "a:b", "requires" => ["occupation"] }],
             [:objective, :define, "twin", { "name" => "Twin", "room" => "a:b" }],
             [:rule, :define, "bad", { "rewards" => { "winners" => "nothing" } }],
             [:state, :define, "truce", { "relation" => "neutral", "after" => "nowhere" }],
             [:relation, :define, "feud", { "a" => "x", "b" => "y", "state" => "at_war" }]])
    refute r.empty?
    raid = r.rule("raid")
    assert_equal 2.0, raid["max_hours"]
    assert_equal 1.0, raid["preparation_hours"], "the rule's defaults fill in"
    assert_equal({ "score" => 1000 }, raid["victory"])
    assert(r.problems.any? { |p| p.include?("share room a:b") })
    assert(r.problems.any? { |p| p.include?("unknown reward nothing") })
    assert(r.problems.any? { |p| p.include?("after nowhere") })
    assert(r.problems.any? { |p| p.include?("declared, not set") })
  end

  def test_records_add_change_and_disable
    r = reg([[:objective, :define, "post", { "name" => "Post", "room" => "a:b" }]],
            { "war_objective" => { "post" => { "points" => 9 }, "gone" => { "room" => "a:c", "enabled" => false } },
              "war_policy" => { "default" => { "tick" => 3 } } })
    assert_equal 9.0, r.objective("post")["points"]
    assert_equal "Post", r.objective("post").name, "a record changes a pack's definition, field by field"
    assert_nil r.objective("gone")
    assert_equal 3.0, r.policy["tick"]
    assert_equal W::DEFAULT_PROTECTION["new_faction_hours"], r.policy["protection"]["new_faction_hours"], "nested settings merge"
    assert(r.overridden.key?("war_objective:post"))
  end

  def test_policy_rejects_unknown_settings
    r = reg([[:policy, :configure, nil, { "tick" => 2, "teleport" => true }]])
    assert(r.problems.any? { |p| p.include?("unknown setting teleport") })
    assert_equal 2.0, r.policy["tick"]
  end

  def test_ranks_are_checked_and_ordered
    ranks = W.ranks!([{ "id" => "low", "level" => 1 }, { "id" => "high", "level" => 90, "permissions" => ["*"] }])
    assert_equal %w[high low], ranks.map { |x| x["id"] }
    assert_raises(V) { W.ranks!([{ "id" => "x", "permissions" => ["fly"] }]) }
    assert_raises(V) { W.ranks!([{ "id" => "x" }, { "id" => "x" }]) }
    assert_raises(V) { W.ranks!([]) }
    assert_raises(V) { W.ranks!([{ "id" => "x", "level" => 5000 }]) }
  end

  def test_names_and_schedules
    assert_equal "Iron Wolves", W.name!("  Iron   Wolves ")
    assert_raises(V) { W.name!("x") }
    assert_raises(V) { W.name!("<script>") }
    assert_equal "continuous", W.check_schedule!("continuous", "s")
    W.check_schedule!({ "windows" => [{ "days" => [6, 0], "from" => "18:00", "to" => "22:00" }] }, "s")
    assert_raises(V) { W.check_schedule!({ "windows" => [{ "from" => "25:00", "to" => "01:00" }] }, "s") }
    assert_raises(V) { W.check_schedule!({ "windows" => [{ "days" => [7], "from" => "01:00", "to" => "02:00" }] }, "s") }
  end

  def test_scheduled_windows_including_past_midnight
    sys = W::System.new(Object.new)
    rule = W::Def.new(:rule, "r", { "schedule" => { "windows" => [{ "days" => [6], "from" => "22:00", "to" => "02:00" }] } })
    sat = Time.utc(2026, 12, 19, 23, 0).to_f # a Saturday
    assert sys.in_window?(rule, sat)
    assert sys.in_window?(rule, sat + (2 * 3600)), "Sunday 01:00 belongs to Saturday's window"
    refute sys.in_window?(rule, sat + (4 * 3600))
    refute sys.in_window?(rule, sat - (2 * 3600))
    assert sys.in_window?(W::Def.new(:rule, "c", { "schedule" => "continuous" }), sat)
  end

  def test_reward_and_consequence_shapes
    W.check_reward_entries!([{ "type" => "currency", "amount" => 5, "who" => "top" }, { "type" => "item", "item" => "a:b" }], "e")
    assert_raises(V) { W.check_reward_entries!([{ "type" => "experience_loss" }], "e") }
    assert_raises(V) { W.check_reward_entries!([{ "type" => "item", "item" => "nonsense" }], "e") }
    assert_raises(V) { W.check_reward_entries!([{ "type" => "currency", "who" => "everyone" }], "e") }
    W.check_consequences!([{ "type" => "treasury_penalty", "percent" => 10, "on" => "losers" }], "c")
    assert_raises(V) { W.check_consequences!([{ "type" => "permadeath" }], "c") }
    assert_raises(V) { W.check_consequences!([{ "type" => "stability", "percent" => 150 }], "c") }
  end

  def test_improving_relations_needs_consent
    sys = W::System.new(Object.new)
    sys.instance_variable_set(:@defs, W::Registry.empty)
    assert sys.needs_consent?("hostile", "neutral"), "from hostile to neutral: both sides"
    assert sys.needs_consent?("neutral", "allied")
    assert sys.needs_consent?("rival", "ceasefire"), "a proposal state always"
    refute sys.needs_consent?("neutral", "rival"), "worse: one side"
    refute sys.needs_consent?("allied", "hostile")
  end

  def test_studio_record_checks
    assert_raises(V) { YamiMUD::Records.check("war_objective", { "room" => "a:b", "requires" => ["telepathy"] }) }
    assert_raises(V) { YamiMUD::Records.check("war_reward", { "entries" => [{ "type" => "nope" }] }) }
    YamiMUD::Records.check("war_objective", { "name" => "Half written" }) # (no room yet: a problem until it has one)
    YamiMUD::Records.check("war_relation", { "state" => "rival" })
  end

  class Pack
    include W::PackDSL
    def pack_name = "testpack"
  end

  def test_the_pack_dsl
    pk = Pack.new
    pk.war_objective(:post, name: "Post", room: "a:b", requires: %w[occupation])
    pk.configure_war_objective(:post, points: 4)
    pk.remove_war_objective(:old)
    pk.war_policy(tick: 4)
    pk.war_capture_formula(:steady) { |_o, _ctx, _api| 0.01 }
    assert_equal [:objective, :define, "post"], pk.warfare_ops.first.first(3)
    assert_equal 4, pk.warfare_ops.size
    assert pk.warfare_hooks[:capture_formulas]["steady"]
    assert_raises(YamiMUD::ContentError) { pk.war_tactic(:x) }
    r = W::Registry.build(pk.warfare_ops.map { |o| ["testpack", o] }, {}, hooks: pk.warfare_hooks)
    assert_equal 4.0, r.objective("post")["points"]
    assert_equal ["steady"], r.hooks[:capture_formulas].keys
  end
end
