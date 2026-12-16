# frozen_string_literal: true

require_relative "support"
require_relative "studio_front_helpers"

# The Studio's Skills workspace (docs/SKILLS.md#studio): skills,
# techniques, trainers and the skill policy are records in the geography
# draft (checked, circular dependencies included, before anything is
# published; admins only); the tree, techniques and trainers; a skill's
# progression preview; the view in the real front end.
class TestSkillsStudio < Minitest::Test
  include IntegrationHelpers
  include StudioFrontHelpers

  PACKS = %w[example worldkit rpg resources equipment economy achievements skills].freeze

  def sk(path, params = {}) = http(:get, "/api/skills/#{path}#{params.empty? ? '' : "?#{URI.encode_www_form(params)}"}")

  def test_builders_read_the_tree_and_preview_progression
    boot_studio(PACKS)
    login("Bob")
    d = ok(sk("defs"))
    assert d["enabled"]
    assert_equal false, d["can_edit"]
    live = d["live"]
    assert_equal 8, live["categories"].size
    assert_includes live["roots"], "weapon_mastery"
    refute_includes live["roots"], "swordsmanship", "a branch, not a root"
    sw = live["skills"].find { |s| s["id"] == "swordsmanship" }
    assert_includes sw["children"], "quickdraw_swordsmanship"
    assert_includes live["techniques"].map { |t| t["id"] }, "burning_crescent"
    assert_includes live["trainers"].map { |t| t["id"] }, "village_swordsman"
    assert_equal %w[auto trainer book quest equipment script], d["modes"]
    p = ok(http(:post, "/api/skills/preview", { "skill" => "swordsmanship", "stats" => { "strength" => 50, "reflexes" => 50 } }))
    assert_equal %w[Novice Apprentice Adept Expert Master], p["steps"].map { |s| s["rank"] }
    assert_equal ["weapon_mastery"], p["ancestors"]
    assert_in_delta 1.2, p["experience_factor"], 1e-6
    adept = p["steps"].find { |s| s["rank"] == "Adept" }
    assert_in_delta (400 - 200) / 1.2, adept["experience"], 0.1
    assert_includes adept["techniques"].map { |t| t["id"] }, "crescent_strike"
    assert(adept["techniques"].any? { |t| t["id"] == "burning_crescent" && t["combination"] })
    assert_includes p["steps"].find { |s| s["rank"] == "Expert" }["specializations"], "defensive_swordsmanship"
    assert_includes p["trainers"].map { |t| t["id"] }, "guard_captain"
    assert_equal 404, http(:post, "/api/skills/preview", { "skill" => "basket_weaving_of_doom" })[0]
  end

  def test_skills_are_records_in_the_draft_with_cycles_refused_and_admins_only
    boot_studio(PACKS)
    login("Owner")
    ok(http(:post, "/api/record/create", { "type" => "statistic", "where" => "global", "id" => "kite_flying",
                                           "data" => { "name" => "Kite Flying", "scope" => "skill", "category" => "companion",
                                                       "skill" => { "parent" => "flying", "prereqs" => { "flying" => 10 },
                                                                    "unlocks" => [{ "id" => "loop_the_loop", "at" => "Adept", "mode" => "trainer" }] } } }))
    ok(http(:post, "/api/record/create", { "type" => "skill_trainer", "where" => "global", "id" => "kite_master",
                                           "data" => { "name" => "Kite master", "npcs" => ["skills:hermit"], "skills" => { "kite_flying" => { "max" => 300 } } } }))
    d = ok(sk("defs"))
    assert d["draft"]
    assert_includes d["draft"]["skills"].map { |s| s["id"] }, "kite_flying"
    refute_includes d["live"]["skills"].map { |s| s["id"] }, "kite_flying", "not live until published"
    assert_includes d["draft"]["techniques"].map { |t| t["id"] }, "loop_the_loop"
    assert_empty d["draft"]["new_problems"]
    # a cycle: flying now needs kite flying, which needs flying
    ok(http(:post, "/api/record/create", { "type" => "statistic", "where" => "global", "id" => "flying",
                                           "data" => { "scope" => "skill", "skill" => { "prereqs" => { "kite_flying" => 5 } } } }))
    d = ok(sk("defs"))
    assert(d["draft"]["new_problems"].any? { |p| p =~ /circular dependency/ }, d["draft"]["new_problems"].inspect)
    code, err = http(:post, "/api/record/create", { "type" => "skill_technique", "where" => "global", "id" => "bad", "data" => { "requires" => 5 } })
    assert_equal 422, code, err.to_s
    login("Bob")
    assert_equal 403, http(:post, "/api/record/create", { "type" => "skill_trainer", "where" => "global", "id" => "bobs", "data" => { "name" => "Bob" } })[0]
  end

  def test_the_view_renders_in_the_real_front_end
    boot_studio(PACKS)
    login("Owner")
    r = front([{ "name" => "skills", "wait" => 900, "code" => "await viewSkills();" },
               { "name" => "preview", "wait" => 900, "code" => "await viewSkills(); await skillPreview('swordsmanship');" },
               { "name" => "nav", "wait" => 300, "code" => "renderNav();" }])
    assert_match(/140 skills.*Combat.*Weapon Mastery.*Swordsmanship.*Quickdraw Swordsmanship.*Techniques.*Burning Crescent.*Trainers.*Village swordsman/m, step(r, "skills")["view"])
    assert_match(/Swordsmanship: progression.*branch of weapon_mastery.*Adept.*Crescent Strike \(book\).*Taught by/m, step(r, "preview")["view"])
    assert_match(/Character systems.*Skills/m, step(r, "nav")["nav"])
  end
end
