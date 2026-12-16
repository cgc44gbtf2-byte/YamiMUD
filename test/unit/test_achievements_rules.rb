# frozen_string_literal: true

require_relative "../test_helper"

# Achievement definitions (1.0.0): what an achievement, a title, a record,
# a leaderboard, a season and the policy may say, how packs and records
# combine, and what is refused.
class TestAchievementsRules < Minitest::Test
  A = YamiMUD::Achievements
  R = A::Registry

  def build(ops = [], records = {}, hooks: {}) = R.build(ops.map { |op| ["pack", op] }, records, hooks: hooks)
  def op(kind, id, **attrs) = [kind, :define, id.to_s, YamiMUD::Gear.json_value(attrs, kind.to_s)]
  def problems(*ops, **kw) = build(ops, **kw).problems

  BASE = [[:record, :define, "kills", { "name" => "Kills", "source" => "kills" }]].freeze

  def test_nothing_declared_is_dormant
    r = R.empty
    assert r.empty?
    assert_empty r.problems
    assert_equal A::DEFAULT_POLICY, r.policy
    refute build([op(:category, :deeds, name: "Deeds")]).empty?
    refute build([], { "achievement_policy" => { "default" => { "page_size" => 5 } } }).empty?
    assert_equal 5, build([], { "achievement_policy" => { "default" => { "page_size" => 5 } } }).policy["page_size"]
  end

  def test_defaults_and_indexes
    r = build(BASE + [op(:achievement, :first, name: "First", criteria: { record: :kills }),
                      op(:achievement, :strong, name: "Strong", criteria: [{ stat: :might, min: 5 }]),
                      op(:title, :hero, name: "Hero"), op(:leaderboard, :top, name: "Top", source: { record: :kills }),
                      op(:leaderboard, :mighty, name: "Mighty", source: { stat: :might })])
    assert_empty r.problems
    a = r.achievement("first")
    assert_equal ["character", 0, [{ "record" => "kills" }]], [a["scope"], a["points"], a["criteria"]], "one criterion may be written alone"
    assert_equal %w[suffix honorary public character], r.title("hero").data.values_at("position", "kind", "visibility", "scope")
    assert_equal %w[character lifetime desc shared], r.leaderboard("top").data.values_at("subject", "period", "sort", "ties")
    assert_equal ["sum", "public"], r.record("kills").data.values_at("aggregate", "visibility")
    assert_equal [{ "kills" => ["first"] }, { "might" => ["strong"] }, { "kills" => ["top"] }, { "might" => ["mighty"] }],
                 [r.by_record, r.by_stat, r.boards_by_record, r.boards_by_stat]
    assert_equal({ "combat_character_defeated" => [["kills", :source, "kills"]] }, r.events, "only the events its records use are heard")
    assert_equal "First", r.find(:achievement, "fir").name
    assert r.frozen?
    assert_operator build(BASE).version, :>, r.version
  end

  def test_what_an_achievement_may_not_say
    bad = {
      "unknown record nothing" => { criteria: [{ record: :nothing }] },
      "exactly one of" => { criteria: [{ record: :kills, stat: :might }] },
      "unknown key" => { criteria: [{ record: :kills, atleast: 3 }] },
      "min must be a number" => { criteria: [{ record: :kills, min: "many" }] },
      "period is" => { criteria: [{ record: :kills, period: :yearly }] },
      "kind is natural or effective" => { criteria: [{ stat: :might, kind: :boosted }] },
      "at most 12" => { criteria: Array.new(13) { { record: :kills } } },
      "unknown achievement ghost" => { criteria: [{ achievements: %w[ghost] }] },
      "requires ghost, which is not an achievement" => { criteria: [{ record: :kills }], requires: %w[ghost] },
      "no achievement_condition hook" => { criteria: [{ hook: :luck }] },
      "unknown title crown" => { criteria: [{ title: :crown }] },
      "reward title crown is not defined" => { criteria: [{ record: :kills }], rewards: { titles: %w[crown] } },
      "no achievement_reward hook" => { criteria: [{ record: :kills }], rewards: { hooks: %w[fanfare] } },
      "rewards: unknown experience" => { criteria: [{ record: :kills }], rewards: { experience: 5 } },
      "must be a prototype id" => { criteria: [{ record: :kills }], rewards: { items: %w[sword] } },
      "positive whole numbers" => { criteria: [{ record: :kills }], rewards: { currency: { gold: -5 } } },
      "rewards.reputation is {id: amount}" => { criteria: [{ record: :kills }], rewards: { reputation: { guild: "lots" } } },
      "repeatable is {} or {max:, cooldown:}" => { criteria: [{ record: :kills }], repeatable: { often: true } },
      "a unique achievement can't be repeatable" => { criteria: [{ record: :kills }], unique: true, repeatable: {} },
      "season winter is not defined" => { criteria: [{ record: :kills }], season: "winter" },
      "unknown category nowhere" => { criteria: [{ record: :kills }], category: :nowhere },
      "it must be manual or review" => {},
      "unknown field surprise" => { criteria: [{ record: :kills }], surprise: true },
      "a repeatable achievement needs a record criterion" => { criteria: [{ stat: :might, min: 3 }], repeatable: {} }
    }
    bad.each do |why, attrs|
      r = build(BASE + [op(:achievement, :x, name: "X", **attrs)])
      assert(r.problems.any? { |p| p.include?(why) }, "#{why}: #{r.problems.inspect}")
      assert_nil r.achievement("x") unless ["unknown record nothing", "unknown achievement ghost", "requires ghost, which is not an achievement",
                                            "no achievement_condition hook", "unknown title crown", "reward title crown is not defined",
                                            "no achievement_reward hook", "season winter is not defined", "unknown category nowhere",
                                            "it must be manual or review", "unknown field surprise"].include?(why)
    end
    # requirements may not go round in a circle
    r = build(BASE + [op(:achievement, :a, name: "A", criteria: [{ record: :kills }], requires: %w[b]),
                      op(:achievement, :b, name: "B", criteria: [{ record: :kills }], requires: %w[a])])
    assert_equal 2, r.problems.count { |p| p.include?("lead back to itself") }
    assert_empty problems(*BASE, op(:achievement, :x, name: "X", manual: true))
    assert_empty problems(*BASE, op(:achievement, :x, name: "X", criteria: [{ hook: :luck }]), hooks: { conditions: { "luck" => -> {} } })
  end

  def test_what_titles_records_boards_and_seasons_may_not_say
    t = ->(**a) { problems(*BASE, op(:title, :x, name: "X", **a)).join("; ") }
    assert_match(/format needs %\{name\} and %\{title\}/, t.call(format: "%{title} only"))
    assert_match(/may not use colour codes/, t.call(text: "{red}Angry"))
    assert_match(/auto needs requires/, t.call(auto: true))
    assert_match(/effects: each needs a stat and a value/, t.call(effects: [{ stat: :might }]))
    assert_match(/position must be one of/, t.call(position: :sideways))
    assert_match(/kind must be one of/, t.call(kind: :wizard))
    assert_match(/unknown record nothing/, t.call(requires: [{ record: :nothing }]))
    assert_equal "", t.call(position: :prefix, kind: :rank, requires: [{ faction_rank: 50 }], auto: true, lapse: true, effects: [{ stat: :might, value: 2 }])

    r = ->(**a) { problems(op(:record, :x, name: "X", **a)).join("; ") }
    assert_match(/neither built in nor a record_source hook/, r.call(source: :telepathy))
    assert_match(/track: each needs an event/, r.call(track: [{ who: :actor }]))
    assert_match(/track: unknown key/, r.call(track: [{ event: :x, whenever: 1 }]))
    assert_match(/aggregate must be one of/, r.call(aggregate: :average))
    assert_match(/unknown category nowhere/, r.call(category: :nowhere))
    assert_equal "", r.call(track: { event: :thing_done, who: :actor, amount: 2, where: { kind: %w[a b] }, unique: :id })
    assert_equal "", problems(op(:record, :x, name: "X", source: :mine, events: %w[my_event]), hooks: { sources: { "mine" => -> {} } }).join

    b = ->(**a) { problems(*BASE, op(:record, :warpts, name: "W", faction: true), op(:leaderboard, :x, name: "X", **a)).join("; ") }
    assert_match(/needs a source/, b.call)
    assert_match(/exactly one of/, b.call(source: { record: :kills, stat: :might }))
    assert_match(/unknown record nothing/, b.call(source: { record: :nothing }))
    assert_match(/only a record's board has a period/, b.call(source: { stat: :might }, period: :weekly))
    assert_match(/only a regional record's board has a region/, b.call(source: { record: :kills }, region: "north"))
    assert_match(/a faction source ranks factions/, b.call(source: { faction: :members }))
    assert_match(/is not kept for factions/, b.call(source: { record: :kills }, subject: :faction))
    assert_match(/an account's board ranks a record or achievements/, b.call(source: { stat: :might }, subject: :account))
    assert_match(/no leaderboard_source hook/, b.call(source: { hook: :fame }))
    assert_match(/kind is natural or effective/, b.call(source: { stat: :might, kind: :buffed }))
    assert_equal "", b.call(source: { record: :warpts }, subject: :faction, period: :season, minimum: 5, min_participants: 2, ties: :earliest)

    s = ->(**a) { problems(op(:season, :x, name: "X", **a)).join("; ") }
    assert_match(/starts is a date like/, s.call(starts: "next week"))
    assert_match(/it ends before it starts/, s.call(starts: "2027-06-01", ends: "2027-03-01"))
    assert_equal "", s.call(starts: "2027-03-01", ends: "2027-06-01")

    pol = build([[:policy, :configure, nil, { "page_size" => 1, "frobnicate" => true, "announce" => "loudly" }]])
    assert_equal 3, pol.problems.size
    assert_equal A::DEFAULT_POLICY["page_size"], pol.policy["page_size"], "a bad setting keeps the default"
  end

  def test_packs_configure_and_records_override
    ops = BASE + [op(:achievement, :first, name: "First", points: 5, criteria: [{ record: :kills }]),
                  [:achievement, :configure, "first", { "points" => 10 }], [:achievement, :configure, "ghost", { "points" => 1 }],
                  op(:title, :hero, name: "Hero"), [:title, :remove, "hero", {}]]
    r = build(ops)
    assert_equal 10, r.achievement("first")["points"]
    assert_nil r.title("hero")
    assert_equal ["pack: configure_achievement ghost: nothing to configure"], r.problems
    assert_match(/declared twice/, build(BASE + BASE).problems.join)
    recs = { "achievement" => { "first" => { "points" => 50, "notes" => "raised" }, "extra" => { "name" => "Extra", "manual" => true } },
             "record_stat" => { "kills" => { "enabled" => false } } }
    r = build(ops, recs)
    assert_equal [50, "Extra", true], [r.achievement("first")["points"], r.achievement("extra").name, r.overridden["achievement:first"]]
    assert_nil r.record("kills"), "a record may switch a definition off"
    assert_includes r.problems, "achievement first: unknown record kills"
    # the Studio's record form applies the same rules
    assert_raises(YamiMUD::ValidationError) { A.check_record("achievement", { "name" => "X", "criteria" => [{ "wish" => 1 }] }) }
    assert_raises(YamiMUD::ValidationError) { A.check_record("title", { "name" => "X", "sparkle" => true }) }
    assert_raises(YamiMUD::ValidationError) { A.check_record("leaderboard", { "name" => "X", "source" => { "a" => 1 } }) }
    assert A.check_record("achievement", { "name" => "X", "criteria" => [{ "record" => "kills", "min" => 3 }], "notes" => "fine" })
    assert_equal %w[achievement achievement_category achievement_policy leaderboard ranking_season record_category record_stat title], A::RECORD_TYPES.keys.sort
  end
end
