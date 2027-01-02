# frozen_string_literal: true

require "test_helper"
require_relative "../skills_support"

# The classless skill framework (docs/SKILLS.md): skills as statistics of
# scope "skill", their hierarchy and validation, learning and progression,
# techniques, passives, temporary access, trainers, books, practice and
# its limits, persistence, commands and protocols.
class TestSkills < Minitest::Test
  include SkillsSupport

  # -- definitions ------------------------------------------------------------------------------

  def test_the_example_pack_defines_categories_skills_and_a_hierarchy
    sboot
    d = @rpg.defs
    assert_empty d.problems
    assert_equal 8, d.categories.values.count(&:skill)
    assert_operator d.skills.size, :>=, 130
    %w[weapon_mastery swordsmanship archery restoration stealth blacksmithing piloting teaching].each { |id| assert d.skill(id), id }
    assert_equal %w[one_handed_swordsmanship two_handed_swordsmanship dual_swordsmanship sword_and_shield quickdraw_swordsmanship
                    defensive_swordsmanship offensive_swordsmanship precision_swordsmanship].sort,
                 d.skill_children["swordsmanship"].sort
    assert_equal "fire_manipulation", d.skill("flame_projection").skill["parent"]
    assert_equal "elemental_magic", d.skill("fire_manipulation").skill["parent"]
    assert_equal %w[Novice Apprentice Adept Expert Master], d.ladder_for(d.skill("swordsmanship")).ranks.map(&:first)
    # skills are not on the statistics sheet, nor in Char.Stats
    a = pupil
    raise_skill(a, "weapon_mastery", 100)
    refute(@rpg.sheet(a).any? { |r| r["id"] == "weapon_mastery" })
    refute(@rpg.gmcp_payload(a)["categories"].any? { |c| c["id"] == "combat" })
    assert_equal 8, @rpg.sheet(a).size
  end

  def test_circular_and_missing_dependencies_and_unknown_ranks_are_refused
    pack("loop", <<~RUBY)
      skill_category :odd, name: "Odd"
      rpg_skill(:alpha, name: "Alpha", category: :odd) { prereq :beta, 10 }
      rpg_skill(:beta, name: "Beta", category: :odd) { parent :alpha }
      rpg_skill(:gamma, name: "Gamma", category: :odd) { parent :nowhere }
      rpg_skill(:delta, name: "Delta", category: :odd) { unlock :odd_trick, at: "Grandmaster" }
      skill_technique :odd_fx, skills: { swordsmanship: 1 }, effects: [{ restore: :health, state: :guarding }]
      skill_technique :odd_to, skills: { swordsmanship: 1 }, effects: [{ restore: :health, to: :everyone }]
    RUBY
    err = assert_raises(ContentError) { sboot(%w[loop]) }
    assert_match(/circular dependency/, err.message)
    assert_match(/gamma: skill parent nowhere is not a skill/, err.message)
    assert_match(/Delta has no rank Grandmaster/, err.message)
    assert_match(/odd_fx: effects\[0\] needs exactly one of restore, modifier, state/, err.message)
    assert_match(/odd_to: effects\[0\].to is one of self, target, allies/, err.message)
    sboot(%w[loop], "game" => { "strict_content" => false })
    d = @rpg.defs
    %w[alpha beta gamma delta].each { |id| refute d.skill(id), "#{id}: the pack is refused" }
    assert d.skill("swordsmanship"), "every other pack still loads"
    # the graph check itself drops a cycle and what depends on it, and keeps the rest
    problems = []
    mk = ->(id, sk) { RPG::Statistic.new(id: id, name: id, scope: "skill", skill: sk) }
    stats = { "a" => mk.("a", { "prereqs" => { "b" => 1 } }), "b" => mk.("b", { "parent" => "a" }),
              "c" => mk.("c", { "parent" => "b" }), "d" => mk.("d", {}), "e" => mk.("e", { "parent" => "nowhere" }),
              "f" => mk.("f", { "prereqs" => { "e" => 1 } }) }
    kept = RPG::Skills.check_graph!(stats, {}, problems)
    assert_equal %w[d], kept.keys, "the cycle, a missing parent, and what leans on them are left out"
    assert_match(/circular dependency a -> b -> a|circular dependency b -> a -> b/, problems.join)
  end

  # -- learning and progression ---------------------------------------------------------------------

  def test_learning_needs_prerequisites_and_statistics_and_parents_grant_no_branches
    sboot
    a = pupil(stats: { strength: 4 })
    problems = @rpg.skill_problems(a, "swordsmanship")
    assert(problems.any? { |p| p =~ /Weapon Mastery 50/ })
    assert(problems.any? { |p| p =~ /Strength 8/ })
    assert_raises(ValidationError) { @rpg.learn_skill(a, "swordsmanship", via: "trainer") }
    raise_skill(a, "weapon_mastery", 1000)
    @rpg.set_base(a, "strength", 40)
    assert_nil sv(a, "swordsmanship"), "a parent at its cap grants no branch"
    assert @rpg.learn_skill(a, "swordsmanship", via: "trainer")
    refute @rpg.learn_skill(a, "swordsmanship", via: "trainer"), "once"
    assert_nil sv(a, "one_handed_swordsmanship")
    refute @rpg.learned_skill?(a, "defensive_swordsmanship")
    # methods: a skill learned only some ways
    assert_includes @rpg.skill_problems(a, "defensive_swordsmanship", via: "practice").join, "can't be learned that way"
    # the eight statistics never move with skills
    before = %w[strength speed durability reflexes].map { |s| @rpg.value(a, s) }
    @rpg.award_skill_xp(a, "swordsmanship", 300)
    assert_equal before, %w[strength speed durability reflexes].map { |s| @rpg.value(a, s) }
  end

  def test_experience_scales_caps_ranks_events_and_milestones
    sboot
    a = pupil(stats: { strength: 50, reflexes: 50, perception: 0 })
    seen = watch(*RPG::Skills::EVENTS)
    raise_skill(a, "weapon_mastery", 60)
    @rpg.learn_skill(a, "swordsmanship", via: "trainer")
    # scaling strength 0.2, reflexes 0.2, perception 0.1, reference 100: x1.2
    assert_in_delta 120.0, @rpg.award_skill_xp(a, "swordsmanship", 100), 1e-6
    assert_equal "Novice", @rpg.skill_level(a, "swordsmanship")["rank"]
    @rpg.award_skill_xp(a, "swordsmanship", 100)
    l = @rpg.skill_level(a, "swordsmanship")
    assert_equal ["Apprentice", 2, 400.0], [l["rank"], l["rank_index"], l["next_at"]]
    assert_equal 1, seen[:skill_rank_advanced].size
    assert_equal %w[swordsmanship swordsmanship], seen[:skill_experience_gained].map { |e| e[:skill] }.last(2)
    gained = @rpg.award_skill_xp(a, "swordsmanship", 10_000)
    assert_in_delta 1000.0 - 240, gained, 1e-6, "never past the cap"
    assert_equal 1000.0, sv(a, "swordsmanship", :natural)
    assert_equal 0.0, @rpg.award_skill_xp(a, "swordsmanship", 50)
    assert(seen[:skill_mastery_achieved].any? { |e| e[:skill] == "swordsmanship" && e[:milestone] == "Sword Master" })
    assert @rpg.skill_mastered?(a, "swordsmanship")
    assert_includes a.heard.join("\n"), "Swordsmanship: Rank V - Master."
    # a pack's progression rule sees and may refuse
    assert(seen[:skill_learned].any? { |e| e[:skill] == "swordsmanship" && e[:via] == "trainer" })
  end

  def test_unlearned_skills_gain_nothing_and_auto_skills_begin_by_use
    sboot
    a = pupil
    assert_equal 0.0, @rpg.award_skill_xp(a, "shield_mastery", 50)
    refute @rpg.learned_skill?(a, "shield_mastery")
    assert_operator @rpg.award_skill_xp(a, "weapon_mastery", 20, practice: true), :>, 0, "weapon mastery is begun by use"
    assert @rpg.learned_skill?(a, "weapon_mastery")
  end

  # -- techniques -------------------------------------------------------------------------------------

  def test_unlocks_distinguish_access_from_learning_and_gate_combat_actions
    sboot
    a = pupil
    raise_skill(a, "weapon_mastery", 60)
    @rpg.learn_skill(a, "swordsmanship", via: "trainer")
    assert @rpg.technique_known?(a, "quick_slash"), "Novice: learned at once (auto)"
    assert_nil @rpg.technique_check(a, "quick_slash")
    assert_equal :locked, @rpg.technique_status(a, "sweeping_cut")[0]
    seen = watch(:technique_unlocked)
    @rpg.award_skill_xp(a, "swordsmanship", 200)
    assert_equal :available, @rpg.technique_status(a, "sweeping_cut")[0], "open, but from a trainer"
    refute @rpg.technique_known?(a, "sweeping_cut")
    assert(seen[:technique_unlocked].any? { |e| e[:technique] == "sweeping_cut" && !e[:learned] })
    err = assert_raises(ValidationError) { @rpg.learn_technique(a, "sweeping_cut", via: "book") }
    assert_match(/from a trainer/, err.message)
    # a combat action a technique names needs the technique; others never do
    assert_match(/haven't learned Crescent Strike/, @rpg.technique_check(a, "crescent_strike").to_s) if @rpg.technique_status(a, "crescent_strike")[0] == :available
    assert_match(/Crescent Strike needs Swordsmanship Rank III/, @rpg.technique_check(a, "crescent_strike"))
    assert_nil @rpg.technique_check(a, "attack")
    assert_nil @rpg.technique_check(a, "heavy")
  end

  def test_the_combat_action_a_technique_names_needs_it_through_the_real_action_path
    sboot
    a = pupil
    foe = @world.spawn("armory:bandit", into: yard)
    sword = @world.spawn("armory:steel_sword", into: a)
    @g.equip(a, sword, force: true)
    err = assert_raises(ValidationError) { @c.act(a, "crescent_strike", target: foe) }
    assert_match(/You can't: Crescent Strike needs Swordsmanship Rank III/, err.message)
    raise_skill(a, "weapon_mastery", 100)
    raise_skill(a, "swordsmanship", 450)
    err = assert_raises(ValidationError) { @c.act(a, "crescent_strike", target: foe) }
    assert_match(/haven't learned Crescent Strike \(from a book or scroll\)/, err.message)
    @rpg.learn_technique(a, "crescent_strike", via: "book")
    assert @c.act(a, "crescent_strike", target: foe)
    # an action no technique names, and NPCs, as before
    b = pupil("Bea")
    assert @c.act(b, "attack", target: foe)
    assert_nil @rpg.technique_check(foe, "crescent_strike")
  end

  def test_lent_skill_opens_techniques_for_use_but_never_teaches_them
    sboot
    a = pupil
    seen = watch(:technique_learned, :technique_unlocked)
    blade = @world.spawn("skx:riders_blade", into: a)
    # access lent to Swordsmanship (and Weapon Mastery) at Adept
    @rpg.grant_skill_access(a, "swordsmanship", source: "spirit", value: 450)
    refute @rpg.technique_known?(a, "quick_slash"), "an auto technique is not learned from lent skill"
    assert_empty a.stats.skill_state["k"]
    assert_equal :lent, @rpg.technique_status(a, "quick_slash")[0]
    assert_nil @rpg.technique_check(a, "quick_slash"), "usable while lent"
    assert_nil @rpg.technique_check(a, "crescent_strike")
    assert(seen[:technique_unlocked].any? { |e| e[:technique] == "quick_slash" && e[:mode] == "lent" && !e[:learned] })
    assert_empty seen[:technique_learned]
    err = assert_raises(ValidationError) { @rpg.learn_technique(a, "crescent_strike", via: "book") }
    assert_match(/only while your lent skill lasts/, err.message)
    manual = @world.spawn("skills:crescent_manual", into: a)
    assert_raises(ValidationError) { @rpg.use_skill_item(a, manual) }
    out = ANSI.strip(act(a, "techniques"))
    assert_match(/Quick Slash .*ready \(lent\)/, out, "(1.0.19) marked as lent in the table")
    assert_match(/\(lent\): while your lent skill lasts/, out, "and the mark explained")
    @rpg.revoke_skill_source(a, "spirit")
    assert_equal :locked, @rpg.technique_status(a, "quick_slash")[0], "gone with the loan"
    assert_match(/Quick Slash needs/, @rpg.technique_check(a, "quick_slash"))
    # a learned skill pushed over a threshold by lent value: still not learned from it
    raise_skill(a, "weapon_mastery", 100)
    raise_skill(a, "swordsmanship", 150)
    assert @rpg.technique_known?(a, "quick_slash"), "Novice of one's own: learned"
    @g.equip(a, blade, force: true)
    @rpg.grant_skill_access(a, "swordsmanship", source: "spirit", value: 300)
    assert_equal 450, sv(a, "swordsmanship")
    refute @rpg.technique_known?(a, "crescent_strike")
    assert_equal :lent, @rpg.technique_status(a, "sweeping_cut")[0], "Apprentice only with the loan"
    # nor after a restart
    @engine.save_character(a)
    @engine.shutdown!
    sboot
    b = @engine.players.load("Ann")
    @world.place_character(b, yard)
    @rpg.ensure_stats(b)
    assert_equal %w[basic_thrust quick_slash], b.stats.skill_state["k"].keys.sort
  end

  def test_practising_a_lent_skill_teaches_nothing_under_the_none_policy
    sboot
    a = pupil
    sword = @world.spawn("armory:steel_sword", into: a)
    foe = @world.spawn("armory:bandit", into: yard)
    @rpg.grant_skill_access(a, "weapon_mastery", source: "loan", value: 80)
    assert_equal 0.0, @rpg.award_skill_xp(a, "weapon_mastery", 20, practice: true), "a skill begun by use is not begun by lent use"
    hit(a, foe, sword, "lent-1")
    refute @rpg.learned_skill?(a, "weapon_mastery")
    assert_equal 0, sv(a, "weapon_mastery", :natural)
    @rpg.revoke_skill_source(a, "loan")
    assert_nil sv(a, "weapon_mastery")
    # one's own use still begins it
    t = 9000.0
    @rpg.define_singleton_method(:now) { t }
    hit(a, foe, sword, "own-1")
    assert @rpg.learned_skill?(a, "weapon_mastery")
  end

  def test_every_example_technique_is_an_executable_combat_action
    sboot
    assert_empty @rpg.technique_action_problems
    assert_empty @rpg.defs.techniques.values.reject(&:action).map(&:id)
    @rpg.defs.techniques.each_value { |t| assert @c.action_def(t.action), "#{t.id}: #{t.action}" }
    # a technique's action runs; its effects heal and protect
    a = pupil(stats: { ability_output: 20 })
    raise_skill(a, "restoration", 250)
    assert_equal :available, @rpg.technique_status(a, "restorative_pulse")[0]
    err = assert_raises(ValidationError) { @c.act(a, "restorative_pulse") }
    assert_match(/haven't learned Restorative Pulse/, err.message)
    @rpg.learn_technique(a, "restorative_pulse", via: "trainer")
    @rpg.set_resource(a, :health, 10)
    @rpg.set_resource(a, :energy, 100)
    seen = watch(:technique_used)
    v = sv(a, "restoration", :natural)
    @c.act(a, "restorative_pulse")
    run_for(3)
    healed = 6 + (250 * 0.02) + (@rpg.value(a, "ability_output").to_f * 0.2)
    gain = @rpg.resource_value(a, :health) - 10
    assert_operator gain, :>=, healed, "the pulse heals 6 + Restoration x 0.02 + Ability Output x 0.2"
    assert_operator gain, :<, healed + 3, "(and a little natural regeneration)"
    assert_equal ["restorative_pulse"], seen[:technique_used].map { |e| e[:technique] }
    assert_operator sv(a, "restoration", :natural), :>, v, "healing that healed is practice"
    # at full health: nothing healed, no practice
    @rpg.set_resource(a, :health, @rpg.resource_max(a, :health))
    v = sv(a, "restoration", :natural)
    run_for(10)
    @c.act(a, "restorative_pulse")
    run_for(3)
    assert_equal v, sv(a, "restoration", :natural)
    # a stance: a timed modifier and the guarding state
    raise_skill(a, "weapon_mastery", 100)
    raise_skill(a, "swordsmanship", 250)
    @rpg.learn_technique(a, "defensive_stance", via: "trainer")
    d = @rpg.value(a, "durability")
    @c.act(a, "defensive_stance")
    run_for(3)
    assert_equal d + 4, @rpg.value(a, "durability")
    assert @c.states(a).key?("guarding")
    run_for(14)
    @c.act(a, "defensive_stance")
    run_for(3)
    assert_equal d + 4, @rpg.value(a, "durability"), "refreshed, never stacked"
    run_for(25)
    assert_equal d, @rpg.value(a, "durability"), "and over when it runs out"
    # an attack technique hurts what it hits
    foe = @world.spawn("armory:bandit", into: yard)
    @world.spawn("armory:steel_sword", into: a).then { |s| @g.equip(a, s, force: true) }
    before = hp(foe)
    @c.act(a, "quick_slash", target: foe)
    run_for(5)
    assert_operator hp(foe), :<, before
  end

  def test_the_skills_pack_never_switches_combat_on_and_missing_actions_are_reported
    boot(%w[example worldkit rpg resources equipment economy skills], "game" => { "strict_content" => true })
    refute @engine.combat.enabled?, "no combat pack: no combat"
    assert @engine.rpg.skills?
    assert_empty @engine.rpg.technique_action_problems
    @engine.shutdown!
    boot(AdvancementSupport::APACKS + %w[skills], "game" => { "strict_content" => true })
    assert_includes @engine.rpg.technique_action_problems, "skill_technique quick_slash: no combat action quick_slash"
  end

  def test_a_technique_needs_its_equipment_to_be_used_whatever_its_mode
    sboot
    a = pupil
    raise_skill(a, "weapon_mastery", 100)
    raise_skill(a, "swordsmanship", 250)
    raise_skill(a, "shield_mastery", 250)
    assert_equal :available, @rpg.technique_status(a, "shield_bash")[0], "learning needs no shield"
    @rpg.learn_technique(a, "shield_bash", via: "trainer")
    assert @rpg.technique_known?(a, "shield_bash")
    foe = @world.spawn("armory:bandit", into: yard)
    status, why = @rpg.technique_status(a, "shield_bash")
    assert_equal :learned, status
    assert_match(/shield in hand/, why.join)
    err = assert_raises(ValidationError) { @c.act(a, "shield_bash", target: foe) }
    assert_match(/You can't: Shield Bash needs the right equipment \(shield in hand\)/, err.message)
    out = ANSI.strip(act(a, "techniques"))
    assert_match(/Shield Bash .*needs the right equipment \(shield in\s+hand\)/, out, "(1.0.19) in its row")
    shield = @world.spawn("armory:round_shield", into: a)
    @g.equip(a, shield, force: true)
    assert_nil @rpg.technique_check(a, "shield_bash")
    assert @c.act(a, "shield_bash", target: foe)
    # lent skill: usable only with the shield too
    b = pupil("Bea")
    @rpg.grant_skill_access(b, "swordsmanship", source: "spirit", value: 250)
    @rpg.grant_skill_access(b, "shield_mastery", source: "spirit", value: 250)
    assert_equal :lent, @rpg.technique_status(b, "shield_bash")[0]
    assert_match(/shield in hand/, @rpg.technique_check(b, "shield_bash"))
  end

  def test_combinations_need_every_skill_or_either_path_and_equipment_mode
    sboot
    a = pupil
    raise_skill(a, "weapon_mastery", 100)
    raise_skill(a, "swordsmanship", 450)
    status, why = @rpg.technique_status(a, "burning_crescent")
    assert_equal :locked, status
    assert_match(/Fire Manipulation Rank III/, why.join)
    raise_skill(a, "elemental_magic", 100)
    raise_skill(a, "fire_manipulation", 450)
    assert_equal :available, @rpg.technique_status(a, "burning_crescent")[0]
    # equipment mode: usable while a sword is in hand, never learned
    status, why = @rpg.technique_status(a, "flame_infused_blade")
    assert_equal :locked, status
    assert_match(/sword in hand/, why.join)
    sword = @world.spawn("armory:steel_sword", into: a)
    @g.equip(a, sword, force: true)
    assert_equal :access, @rpg.technique_status(a, "flame_infused_blade")[0]
    assert_nil @rpg.technique_check(a, "flame_blade")
    refute @rpg.technique_known?(a, "flame_infused_blade")
    @g.unequip(a, sword)
    assert_match(/sword in hand/, @rpg.technique_check(a, "flame_blade"))
    # OR: either skill path opens it
    b = pupil("Bea")
    raise_skill(b, "crossbow_mastery", 400)
    assert @rpg.technique_known?(b, "steady_hands"), "crossbow path (auto)"
    c = pupil("Cal")
    raise_skill(c, "archery", 200)
    refute @rpg.technique_known?(c, "steady_hands")
    # statistics as part of a combination
    raise_skill(c, "restoration", 250)
    @rpg.set_base(c, "energy_control", 10)
    assert_match(/Energy Control 20/, @rpg.technique_status(c, "restorative_pulse")[1].join)
  end

  # (1.0.13) A technique's hint says how it is learned in the game's words,
  # where the mode's own would say only "as the game gives it".
  def test_a_hint_says_how_a_technique_is_learned
    pack("hinted", <<~RUBY)
      skill_technique :hinted_cut, name: "Hinted Cut", skills: { swordsmanship: 10 }, mode: :script, hint: "from a codex"
      skill_technique :plain_cut, name: "Plain Cut", skills: { swordsmanship: 10 }, mode: :script
    RUBY
    sboot(%w[hinted])
    assert_equal "from a codex", @rpg.defs.techniques["hinted_cut"].hint
    assert_equal "from a codex", @rpg.defs.techniques["hinted_cut"].to_h["hint"]
    refute @rpg.defs.techniques["plain_cut"].to_h.key?("hint")
    a = pupil
    raise_skill(a, "weapon_mastery", 100)
    raise_skill(a, "swordsmanship", 20)
    @rpg.auto_techniques(a)
    assert_includes a.heard, "Hinted Cut is open to you now (from a codex)."
    assert_includes a.heard, "Plain Cut is open to you now (only as the game gives it)."
    err = assert_raises(ValidationError) { @rpg.learn_technique(a, "hinted_cut", via: "trainer") }
    assert_match(/is learned from a codex/, err.message)
    err = assert_raises(ValidationError) { @rpg.learn_technique(a, "plain_cut", via: "trainer") }
    assert_match(/only as the game gives it/, err.message)
  end

  # (1.0.13) learn_requires gates learning only: once learned, a technique
  # never asks it again (requires is asked every time it is used).
  def test_learn_requires_is_for_learning_only
    pack("gated", <<~RUBY)
      skill_technique :gated_cut, name: "Gated Cut", skills: { swordsmanship: 10 }, mode: :script,
                                  learn_requires: { flag: "gate_open" }, action: :quick_slash
    RUBY
    sboot(%w[gated])
    assert_equal({ "flag" => "gate_open" }, @rpg.defs.techniques["gated_cut"].learn_requires)
    a = pupil
    raise_skill(a, "weapon_mastery", 100)
    raise_skill(a, "swordsmanship", 20)
    status, why = @rpg.technique_status(a, "gated_cut")
    assert_equal :locked, status
    refute_empty why
    assert_raises(ValidationError) { @rpg.learn_technique(a, "gated_cut", via: "script") }
    a.set_flag("gate_open")
    assert_equal :available, @rpg.technique_status(a, "gated_cut").first
    assert @rpg.learn_technique(a, "gated_cut", via: "script")
    a.clear_flag("gate_open")
    assert_equal [:learned, []], @rpg.technique_status(a, "gated_cut"), "still usable"
    assert_nil @rpg.technique_check(a, "quick_slash")
    # a condition of the wrong shape is refused at load (as for requires)
    @engine.shutdown!
    pack("badgate", %(skill_technique :bad_gate, skills: { swordsmanship: 10 }, learn_requires: "nope"\n))
    assert_raises(ContentError) { sboot(%w[badgate]) }
  end

  # -- passives ---------------------------------------------------------------------------------------

  def test_passives_are_modifiers_at_thresholds_and_never_doubled
    sboot
    a = pupil(stats: { perception: 10, reflexes: 10 })
    raise_skill(a, "weapon_mastery", 100)
    raise_skill(a, "swordsmanship", 150)
    assert_equal 10, @rpg.value(a, "perception")
    raise_skill(a, "swordsmanship", 420)
    assert_equal 11, @rpg.value(a, "perception"), "Apprentice: +1"
    assert_equal 12, @rpg.value(a, "reflexes"), "Adept: +2"
    3.times { @rpg.refresh_skill_passives(a) }
    assert_equal 11, @rpg.value(a, "perception")
    mods = a.stats.modifiers.select { |m| m.source == "skill:swordsmanship" }
    assert_equal ["skill", "skill"], mods.map(&:category)
    # passives given as data effects (for systems that read them)
    raise_skill(a, "piloting", 450)
    assert_includes @rpg.skill_effects(a).map { |x| x["id"] }, "vehicle_handling"
    assert(a.stats.modifiers.none? { |m| m.source == "skill:piloting" }, "piloting changes no statistic of anyone")
  end

  # -- temporary access ---------------------------------------------------------------------------

  def test_equipment_lends_access_tracked_per_source_and_learned_skills_survive
    sboot
    a = pupil
    seen = watch(:skill_access_granted, :skill_access_removed)
    blade = @world.spawn("skx:riders_blade", into: a)
    assert_nil sv(a, "riding")
    @g.equip(a, blade, force: true)
    assert_equal 150, sv(a, "riding")
    assert_equal ["item:#{blade.id}"], @rpg.skill_sources(a, "riding")
    refute @rpg.learned_skill?(a, "riding")
    assert(seen[:skill_access_granted].any? { |e| e[:skill] == "riding" && e[:source] == "item:#{blade.id}" })
    # temporary access gains nothing permanent under the default policy
    assert_equal 0.0, @rpg.award_skill_xp(a, "riding", 40)
    # a second source; removing one leaves the other
    a.instance_variable_set(:@x, nil)
    @rpg.grant_skill_access(a, "riding", source: "stable_pass", value: 80)
    assert_equal 150, sv(a, "riding"), "the highest source counts"
    @g.unequip(a, blade)
    assert_equal 80, sv(a, "riding")
    assert(seen[:skill_access_removed].any? { |e| e[:source] == "item:#{blade.id}" })
    @rpg.grant_skill_access(a, "sailing", source: "harbour_pass", value: 20)
    @rpg.revoke_skill_source(a, "stable_pass")
    assert_nil sv(a, "riding")
    assert_equal 20, sv(a, "sailing"), "another source's grant stays"
    @rpg.revoke_skill_source(a, "harbour_pass")
    # access lent to a skill with passives: they last as long as it
    @rpg.set_base(a, "reflexes", 10)
    @rpg.grant_skill_access(a, "swordsmanship", source: "spirit", value: 450)
    assert_equal 12, @rpg.value(a, "reflexes"), "Adept's passive while lent"
    @rpg.revoke_skill_source(a, "spirit")
    assert_equal 10, @rpg.value(a, "reflexes"), "and gone with it"
    # learned, then lent: the loan ending leaves what was learned
    raise_skill(a, "riding", 60)
    @g.equip(a, blade, force: true)
    assert_equal 210, sv(a, "riding")
    @g.unequip(a, blade)
    assert_equal 60, sv(a, "riding")
    assert @rpg.learned_skill?(a, "riding")
  end

  def test_transformations_titles_and_pack_sources_and_timed_grants
    sboot
    a = pupil
    @engine.appearance.transform(a, "horse_form")
    assert_equal 120, sv(a, "riding")
    assert_includes @rpg.skill_sources(a, "riding"), "transformation:horse_form"
    @engine.appearance.untransform(a, "horse_form")
    assert_nil sv(a, "riding")
    a["blessed"] = true
    @rpg.refresh_skill_sources(a)
    assert_equal 75, sv(a, "restoration")
    a["blessed"] = nil
    @rpg.refresh_skill_sources(a)
    assert_nil sv(a, "restoration")
    @rpg.grant_skill_access(a, "flying", source: "potion", value: 30, duration: 60)
    assert_equal 30, sv(a, "flying")
    @t = (@t || Time.now.to_f)
    seen = watch(:skill_access_removed)
    @rpg.define_singleton_method(:now) { super() + 61 }
    @rpg.expire_grants(a)
    assert_nil sv(a, "flying")
    refute a.stats.skill_state["tg"].key?("potion"), "an expired grant is cleared"
    assert_equal [["flying", "potion"]], seen[:skill_access_removed].map { |e| [e[:skill], e[:source]] }
  end

  def test_temporary_progress_policies_accumulate_or_learn
    pack("acc", "skill_policy temporary_progress: :accumulate\n")
    sboot(%w[acc])
    a = pupil
    @rpg.grant_skill_access(a, "riding", source: "loan", value: 100)
    assert_operator @rpg.award_skill_xp(a, "riding", 40), :>, 0
    refute @rpg.learned_skill?(a, "riding")
    @rpg.revoke_skill_source(a, "loan")
    assert_nil sv(a, "riding"), "kept, but not usable without access"
    @rpg.learn_skill(a, "riding", force: true)
    assert_operator sv(a, "riding"), :>=, 40, "what was gained is there once learned"
    configure = "configure_rpg_skill(:sailing) { temporary_progress :learn }\n"
    pack("lrn", configure)
    @engine.shutdown!
    sboot(%w[acc lrn])
    b = pupil("Bea")
    @rpg.grant_skill_access(b, "sailing", source: "ship", value: 10)
    @rpg.award_skill_xp(b, "sailing", 5)
    assert @rpg.learned_skill?(b, "sailing")
  end

  # -- trainers, books, instructors ----------------------------------------------------------------

  def test_trainers_charge_teach_up_to_a_limit_and_change_nothing_on_refusal
    sboot
    a = pupil
    sw = npc_here("skills:swordsman")
    seen = watch(:training_completed)
    out = act(a, "train")
    assert_match(/Swordsmanship/, out)
    assert_match(/up to 300/, out)
    before = crowns(a)
    act(a, "train weapon mastery")
    assert @rpg.learned_skill?(a, "weapon_mastery")
    assert_equal before - 5, crowns(a)
    assert_equal 1, seen[:training_completed].size
    assert_equal sw, seen[:training_completed].first[:npc]
    # up to the teacher's limit
    raise_skill(a, "weapon_mastery", 299)
    @rpg.train(a, "weapon_mastery")
    assert_equal 300, sv(a, "weapon_mastery", :natural)
    err = assert_raises(ValidationError) { @rpg.train(a, "weapon_mastery") }
    assert_match(/all of Weapon Mastery they can/, err.message)
    # no money: nothing learned, nothing paid
    b = pupil("Bea")
    @eco.charge(b, "crowns", crowns(b), sink: "test", by: b)
    raise_skill(b, "weapon_mastery", 60)
    err = assert_raises(ValidationError) { @rpg.train(b, "swordsmanship") }
    refute @rpg.learned_skill?(b, "swordsmanship"), err.message
    assert_equal 0, crowns(b)
    # a technique from a trainer
    raise_skill(a, "swordsmanship", 250)
    act(a, "train sweeping cut")
    assert @rpg.technique_known?(a, "sweeping_cut")
  end

  def test_trainer_requirements_and_materials
    sboot
    a = pupil(stats: { durability: 5 })
    @world.move_actor(a, @world.room("skills:barracks"), silent: true)
    raise_skill(a, "weapon_mastery", 100)
    raise_skill(a, "swordsmanship", 250)
    err = assert_raises(ValidationError) { @rpg.train(a, "swordsmanship") }
    assert_match(/won't teach you/, err.message)
    @rpg.set_base(a, "durability", 30)
    err = assert_raises(ValidationError) { @rpg.train(a, "swordsmanship") }
    assert_match(/whetstone/i, err.message)
    give(a, "skills:whetstone", 2)
    @rpg.train(a, "swordsmanship")
    assert_equal 1, count(a, "skills:whetstone")
    assert_operator sv(a, "swordsmanship", :natural), :>, 250
  end

  def test_books_scrolls_training_posts_and_instructors
    sboot
    a = pupil
    primer = @world.spawn("skills:sword_primer", into: a)
    raise_skill(a, "weapon_mastery", 60)
    act(a, "learn primer")
    assert @rpg.learned_skill?(a, "swordsmanship")
    refute a.items.include?(primer), "used up"
    manual = @world.spawn("skills:crescent_manual", into: a)
    err = assert_raises(ValidationError) { @rpg.use_skill_item(a, manual) }
    assert_match(/aren't ready/, err.message)
    raise_skill(a, "swordsmanship", 420)
    @rpg.use_skill_item(a, manual)
    assert @rpg.technique_known?(a, "crescent_strike")
    assert_includes a.items, manual, "a manual is kept"
    # the post in the yard
    v = sv(a, "swordsmanship", :natural)
    f = @rpg.scaling_factor(a, @rpg.defs.skill("swordsmanship"))
    assert_match(/You practise Swordsmanship \(\+#{Regexp.escape((6 * f).round(1).to_s.sub(/\.0\z/, ''))}\)/, act(a, "practice swordsmanship"))
    assert_in_delta v + (6 * f), sv(a, "swordsmanship", :natural), 0.051
    assert_match(/learn nothing new/, act(a, "practice swordsmanship"), "a cooldown")
    # one player teaches another
    b = pupil("Bea")
    raise_skill(b, "weapon_mastery", 60)
    act(a, "teach bea swordsmanship")
    assert @rpg.learned_skill?(b, "swordsmanship")
    assert_in_delta 20 * @rpg.scaling_factor(b, @rpg.defs.skill("swordsmanship")), sv(b, "swordsmanship", :natural), 0.051
    assert_match(/recently/, act(a, "teach bea swordsmanship"))
    assert_match(/teach yourself|no ann here|There is no/, act(a, "teach ann swordsmanship"))
  end

  # -- practice and its limits ----------------------------------------------------------------------

  Act = Struct.new(:id, :defn, :actor, :targets, :weapon, :controller, :cancelled)
  Outcome = Struct.new(:attacker, :defender, :controller, :act, :defense)

  def hit(attacker, target, weapon, id)
    act = Act.new(id, { "kind" => "attack", "uses" => "weapon", "category" => "basic_attack" }, attacker, [target], weapon, attacker, false)
    @engine.events.publish(:combat_damage_applied, outcome: Outcome.new(attacker, target, attacker, act), target: target, amount: 3,
                                                   occupants: [], act: act, hit: true)
  end

  def test_practice_from_combat_with_its_limits
    sboot
    a = pupil
    raise_skill(a, "weapon_mastery", 60)
    @rpg.learn_skill(a, "swordsmanship", force: true)
    sword = @world.spawn("armory:steel_sword", into: a)
    foe = @world.spawn("armory:bandit", into: yard)
    t = 1000.0
    @rpg.define_singleton_method(:now) { t }
    v = -> { sv(a, "swordsmanship", :natural) }
    hit(a, foe, sword, "a1")
    first = v.()
    assert_operator first, :>, 0, "a real hit with a sword"
    hit(a, foe, sword, "a1")
    assert_equal first, v.(), "the same event twice: nothing"
    t += 0.5
    hit(a, foe, sword, "a2")
    assert_equal first, v.(), "within the cooldown"
    t += 3
    hit(a, foe, sword, "a3")
    second = v.() - first
    assert_operator second, :<, first, "the same target again: less"
    # oneself, an ally (own character), a target marked no_practice
    t += 3
    hit(a, a, sword, "a4")
    alt = Character.new(id: "c-alt", name: "Alt", account_name: "ann")
    @world.place_character(alt, yard)
    t += 3
    hit(a, alt, sword, "a5")
    dummy = @world.spawn("armory:bandit", into: yard)
    dummy["no_practice"] = true
    t += 3
    hit(a, dummy, sword, "a6")
    assert_in_delta first + second, v.(), 1e-6
    # no sword in hand: no swordsmanship
    t += 3
    other = @world.spawn("armory:bandit", into: yard)
    hit(a, other, nil, "a7")
    assert_in_delta first + second, v.(), 1e-6, "no sword, no swordsmanship"
    # an event seen before, later: still nothing
    t += 10
    before = v.()
    hit(a, foe, sword, "a1")
    assert_equal before, v.(), "the same event, however late: nothing"
    # the daily cap
    pd = a.stats.skill_state["pd"]["swordsmanship"]
    assert_equal (t / 86_400).floor, pd[0]
  end

  def test_daily_cap_and_recursion_guard_and_custom_events
    pack("cap", "skill_policy practice_daily: 25, practice_cooldown: 0, repeat_decay: 1\n")
    sboot(%w[cap])
    a = pupil
    raise_skill(a, "energy_manipulation", 10)
    f = @rpg.scaling_factor(a, @rpg.defs.skill("energy_manipulation"))
    10.times { |i| @engine.events.publish(:skx_meditated, actor: a, target: nil, n: i) }
    assert_in_delta 10 + (25 * f), sv(a, "energy_manipulation", :natural), 0.051, "25 a day (before multipliers)"
    # a reward that would award more practice gives nothing more
    b = pupil("Bea")
    raise_skill(b, "energy_manipulation", 10)
    hooked = 0
    @engine.events.subscribe(:skill_experience_gained, owner: :test) do |x|
      hooked += 1
      @engine.events.publish(:skx_meditated, actor: x[:entity], target: nil, n: "again#{hooked}") if hooked < 5
    end
    @engine.events.publish(:skx_meditated, actor: b, target: nil, n: "x")
    assert_in_delta 10 + (10 * f), sv(b, "energy_manipulation", :natural), 0.051
    assert_equal 1, hooked, "the reward's own practice event gave nothing"
    # oneself as the target: nothing
    @engine.events.publish(:skx_meditated, actor: b, target: b, n: "self")
    assert_in_delta 10 + (10 * f), sv(b, "energy_manipulation", :natural), 0.051
  end

  def test_practice_from_crafting_extraction_treatment_and_travel
    sboot
    a = pupil
    raise_skill(a, "blacksmithing", 10)
    @engine.events.publish(:item_crafted, actor: a, recipe: "steel_sword", outcome: :success, items: [], job: "j1")
    v = sv(a, "blacksmithing", :natural)
    assert_in_delta 10 + (6 * @rpg.scaling_factor(a, @rpg.defs.skill("blacksmithing"))), v, 0.051
    @engine.events.publish(:item_crafted, actor: a, recipe: "steel_sword", outcome: :success, items: [], job: "j1")
    assert_equal v, sv(a, "blacksmithing", :natural), "the same job: once"
    @engine.events.publish(:resource_extracted, character: a, deposit: "d1", resource: "iron", category: "ore", amount: 1)
    assert @rpg.learned_skill?(a, "mining"), "mining is begun by use"
    refute @rpg.learned_skill?(a, "logging"), "and only by mining"
    @engine.events.publish(:resource_extracted, character: a, deposit: "d2", resource: "oak", category: "wood", amount: 1)
    assert @rpg.learned_skill?(a, "logging")
    refute @rpg.learned_skill?(a, "fishing")
    # each craft raises its own skill
    { "steel_sword" => "weaponsmithing", "leather_strip" => "leatherworking" }.each { |r, s| @engine.events.publish(:item_crafted, actor: a, recipe: r, outcome: :success, items: [], job: "x#{r}"); assert @rpg.learned_skill?(a, s), s }
    refute @rpg.learned_skill?(a, "cooking")
    b = pupil("Bea")
    raise_skill(b, "medicine", 10)
    t = 5000.0
    @rpg.define_singleton_method(:now) { t }
    @engine.events.publish(:combat_injury_treated, entity: a, injury: { "id" => "i1" }, by: b)
    assert_operator sv(b, "medicine", :natural), :>, 10
    m = sv(b, "medicine", :natural)
    t += 100
    @engine.events.publish(:combat_injury_treated, entity: b, injury: { "id" => "i3" }, by: b)
    assert_equal m, sv(b, "medicine", :natural), "treating oneself teaches nothing"
  end

  # -- quests, achievements, dialogue -------------------------------------------------------------------

  def test_quests_and_achievements_grant_and_dialogue_reads_skills
    sboot
    a = pupil
    raise_skill(a, "weapon_mastery", 100)
    raise_skill(a, "swordsmanship", 700)
    refute @rpg.technique_known?(a, "phantom_cut")
    a.quest_log["completed"]["skills:the_phantom_blade"] = 1
    @engine.events.publish(:quest_completed, actor: a, quest: "skills:the_phantom_blade", record: {}, rewards: {})
    assert @rpg.technique_known?(a, "phantom_cut")
    assert @rpg.learned_skill?(a, "history")
    @engine.events.publish(:achievement_earned, character: a, subject: a.id, achievement: "first_victory")
    assert @rpg.learned_skill?(a, "monster_knowledge")
    dlg = @engine.gameplay.dialogue
    turn = Gameplay::Dialogue::Turn.new(player: a, npc: nil, dialogue: nil, node: nil, system: @engine.gameplay)
    assert dlg.met?(turn, "skill:swordsmanship>=700")
    refute dlg.met?(turn, "skill:swordsmanship>=701")
    assert dlg.met?(turn, "skill:history")
    refute dlg.met?(turn, "skill:archery")
    assert dlg.met?(turn, "!skill:archery")
    assert dlg.met?(turn, "knows:phantom_cut")
    refute dlg.met?(turn, "knows:sovereign_blade")
    ok, = Gear::Conditions.check(@engine, a, { "skill" => { "swordsmanship" => "Expert" } })
    assert ok
    ok, why = Gear::Conditions.check(@engine, a, { "skill" => "archery", "min" => 10 })
    refute ok
    assert_equal "Archery", why
    ok, = Gear::Conditions.check(@engine, a, { "knows" => "phantom_cut" })
    assert ok
  end

  # -- persistence ----------------------------------------------------------------------------------------

  def test_skills_techniques_and_grants_survive_a_restart_and_derived_access_is_rebuilt
    sboot
    a = pupil
    raise_skill(a, "weapon_mastery", 100)
    raise_skill(a, "swordsmanship", 420)
    @rpg.grant_skill_access(a, "flying", source: "wings", value: 40)
    blade = @world.spawn("skx:riders_blade", into: a)
    @g.equip(a, blade, force: true)
    assert_equal 150, sv(a, "riding")
    data = JSON.parse(JSON.generate(a.to_h))
    assert data.dig("stats", "sk", "s", "swordsmanship")
    refute data.dig("stats", "sk", "tg", "item:#{blade.id}"), "derived sources are not saved: they are worked out"
    @engine.save_character(a)
    @engine.shutdown!
    sboot
    b = @engine.players.load("Ann")
    @world.place_character(b, yard)
    @engine.events.publish(:character_login, character: b, session: nil)
    assert_equal 420, sv(b, "swordsmanship", :natural)
    assert @rpg.technique_known?(b, "quick_slash")
    assert_equal 40, sv(b, "flying")
    assert_equal 150, sv(b, "riding"), "the blade, still worn, lends it again"
    assert(b.stats.modifiers.any? { |m| m.source == "skill:swordsmanship" }, "passives back")
  end

  def test_a_skill_removed_by_a_content_update_comes_back_with_what_was_learned
    sboot
    a = pupil
    raise_skill(a, "weapon_mastery", 100)
    raise_skill(a, "sailing", 333)
    @engine.save_character(a)
    @engine.shutdown!
    pack("nosail", "remove_rpg_skill :sailing\n")
    sboot(%w[nosail])
    b = @engine.players.load("Ann")
    @world.place_character(b, yard)
    refute @rpg.defs.skill("sailing")
    assert_equal 100, sv(b, "weapon_mastery")
    @engine.save_character(b)
    @engine.shutdown!
    sboot
    c = @engine.players.load("Ann")
    @world.place_character(c, yard)
    assert_equal 333, sv(c, "sailing"), "kept while the definition was gone"
    assert @rpg.learned_skill?(c, "sailing")
  end

  # -- commands, presentation, GMCP ------------------------------------------------------------------------

  def test_commands_show_skills_cards_trees_and_techniques
    sboot
    a = pupil
    raise_skill(a, "weapon_mastery", 100)
    raise_skill(a, "swordsmanship", 650)
    raise_skill(a, "elemental_magic", 50)
    out = act(a, "skills")
    assert_match(/Swordsmanship/, out)
    assert_match(/Combat/, out)
    assert_match(/Energy and Magical/, out)
    out = act(a, "skills magic")
    refute_match(/Swordsmanship/, out)
    assert_match(/Elemental Magic/, out)
    card = act(a, "skill swordsmanship")
    assert_match(/Rank\s+IV - Expert/, card)
    assert_match(%r{Progress\s+650/900}, card)
    assert_match(/Source\s+Learned/, card)
    assert_match(/65%/, card)
    assert_match(/Quick Slash\s+learned/, card)
    assert_match(/Sweeping Cut\s+available \(from a trainer\)/, card)
    assert_match(/Sovereign Blade\s+locked/, card)
    assert_match(/Defensive Swordsmanship\s+open/, card)
    assert_match(/Sword accuracy\s+active/, card)
    assert_match(/Weapon Mastery/, act(a, "skill tree swordsmanship").then { |t| act(a, "skill tree") })
    assert_match(/One-Handed Swordsmanship/, act(a, "skill tree swordsmanship"))
    assert_match(/Strength 8/, act(a, "skill requirements swordsmanship"))
    assert_match(/Village swordsman/, act(a, "skill requirements swordsmanship"))
    assert_match(%r{650/900}, act(a, "skill progress"))
    out = ANSI.strip(act(a, "techniques"))
    assert_match(/Techniques.*\d+ known/, out, "(1.0.19) how many you know, in the header")
    assert_match(/^  Quick Slash /, out)
    assert_match(/'techniques all' for \d+ more/, out, "the rest counted")
    assert_match(/Locked/, act(a, "techniques all"))
    assert_match(/no spells|Spells/, act(a, "spells"))
    assert_match(/Masteries/, act(a, "masteries"))
    raise_skill(a, "swordsmanship", 1000)
    assert_match(/Mastered[\s\S]*Swordsmanship/, act(a, "masteries"))
    # a leaf skill, one not learned, one only lent
    assert_match(/Status\s+not learned/, act(a, "skill sailing"))
    raise_skill(a, "sailing", 10)
    assert_match(/Sailing/, act(a, "skill sailing"))
    @rpg.grant_skill_access(a, "flying", source: "wings", value: 30)
    assert_match(/Flying \(temporary\)/, act(a, "skills"))
    assert_match(/Source\s+wings/, act(a, "skill flying"))
  end

  def test_gmcp_char_skills
    sboot
    a = pupil
    raise_skill(a, "weapon_mastery", 100)
    pl = @rpg.skills_payload(a)
    s = pl["skills"].find { |x| x["id"] == "weapon_mastery" }
    assert_equal ["Weapon Mastery", "combat", 100, "Novice", true], s.values_at("name", "category", "value", "rank", "learned")
    assert(pl["techniques"].none? { |t| t["status"] == "locked" })
    sess = AdvancementSupport::FakeSession.new(a, "player")
    a.define_singleton_method(:session) { sess }
    @rpg.instance_variable_get(:@changed_skills)[a] = true
    @rpg.flush_skill_protocols
    assert_equal "Char.Skills", sess.gmcps.last&.first
    n = sess.gmcps.size
    @rpg.instance_variable_get(:@changed_skills)[a] = true
    @rpg.flush_skill_protocols
    assert_equal n, sess.gmcps.size, "unchanged: not sent again"
  end
end
