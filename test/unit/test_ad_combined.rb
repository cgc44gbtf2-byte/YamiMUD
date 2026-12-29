# frozen_string_literal: true

require "test_helper"
require "ashen_dominion_support"

# (1.0.13) Combined techniques (data/combined_techniques.yml): each needs two
# proficiencies at their own stages, rewards the hybrid with something
# neither gives alone, and is learned in one of many ways spread through
# the world: trainers, reputation with any civilization that teaches it,
# milestones, research, skill manuals, codices, data cores, story quests
# (with research as another way in), or usable with equipment.
class TestAdCombined < Minitest::Test
  include AshenDominionSupport

  STATS = %i[strength speed durability reflexes perception energy_control ability_output intelligence].freeze
  ROUTES = %w[trainer reputation milestone research manual codex_elite codex_boss codex_world relic equipment quest].freeze
  DATA = YAML.safe_load_file(File.join(YamiMUD::ROOT, "content", "ashen_dominion", "data", "combined_techniques.yml"))["techniques"]

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
    ad_boot
  end

  def teardown
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    super
  end

  def lib = @lib ||= (@rpg.defs.techniques.values.first && @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADLib"))
  def combined = lib::COMBINED
  def plain(t) = ANSI.strip(t.to_s)
  def strong(c) = STATS.each { |s| @rpg.set_base(c, s, 40) }.then { c }
  def stage_value(st) = [0, 200, 400, 650, 900, 1000][st - 1]

  def raise_to(c, pid, value)
    sid = lib.skill_of(pid)
    @rpg.learned_skill?(c, sid) || @rpg.learn_skill(c, sid, force: true)
    2000.times { @rpg.skill_value(c, sid, :natural).to_f >= value ? break : @rpg.award_skill_xp(c, sid, 60) }
    @rpg.auto_techniques(c)
  end

  # Brings every proficiency a combined technique needs to its stage.
  def ready_for(c, a, except: nil)
    a["combined"].each { |pid, st| raise_to(c, pid, stage_value(st)) unless pid == except }
    c
  end

  def first_with(route) = combined.values.find { |a| a["learn"].include?(route) }

  # -- the set ---------------------------------------------------------------------------------------

  def test_about_fifty_each_needing_two_proficiencies
    assert_operator combined.size, :>=, 48
    assert_operator combined.size, :<=, 56
    all_names = @rpg.defs.techniques.values.map(&:name)
    combined.each_value do |a|
      assert_operator a["combined"].size, :>=, 2, a["id"]
      a["combined"].each_key { |pid| assert lib::PROFS.key?(pid), "#{a['id']}: #{pid}" }
      t = @rpg.defs.techniques[a["id"]]
      refute_nil t, a["id"]
      assert_equal a["combined"].keys.map { |p| lib.skill_of(p) }.sort, t.skills.keys.sort, "#{a['id']} needs every proficiency"
      refute_nil @c.defs.action(a["id"].to_sym), a["id"]
      assert_equal 1, all_names.count(a["name"]), "#{a['name']}: its own name"
      refute_empty a["learn"], a["id"]
      assert_empty a["learn"] - ROUTES, a["id"]
    end
    # the spec's examples
    ["Inferno Blade", "Thunder Fist", "Gravitational Bastion", "Foresight Shot", "Phantom Veil", "Arc Overdrive", "Adaptive Physique",
     "Siege Protocol"].each { |n| assert(combined.values.any? { |a| a["name"] == n }, n) }
    # every category takes part, and pairs cross categories
    cats = combined.values.flat_map { |a| a["combined"].keys.map { |p| lib::PROFS.dig(p, "category") } }.uniq.sort
    assert_equal %w[melee production ranged supernatural survival tactical technology], cats
    crossing = combined.values.count { |a| a["combined"].keys.map { |p| lib::PROFS.dig(p, "category") }.uniq.size > 1 }
    assert_operator crossing, :>=, combined.size * 0.7, "mostly across categories"
  end

  def test_routes_are_spread_and_nothing_is_one_civilizations_alone
    counts = Hash.new(0)
    combined.each_value { |a| a["learn"].each { |r| counts[r] += 1 } }
    ROUTES.each { |r| assert_operator counts[r], :>=, 2, "#{r}: used" }
    counts.each { |r, n| assert_operator n, :<=, combined.size / 4, "#{r}: not most of them" }
    # a story quest is one civilization's: research is always another way in
    combined.each_value { |a| assert_includes a["learn"], "research", "#{a['id']}: another way in" if a["learn"].include?("quest") }
    combined.each_value do |a|
      a["combined"].each_key { |pid| refute_empty Hash(lib::PROFS.dig(pid, "trainers")), "#{pid}: trained somewhere" }
    end
  end

  def test_each_has_its_own_buildup_and_kind
    lines = combined.values.map { |a| a["line"] }
    assert lines.all?, "every combined technique has a build-up"
    assert_equal lines.size, lines.uniq.size
    lines.each do |l|
      refute_match(/%\{(?!attacker\}|attackers\}|own\}|target\}|targets\}|s\}|es\}|ies\})\w+\}/, l)
      refute_match(/y%\{ies\}/, l)
      assert_operator l.scan(/%\{attackers?\}/).size, :<=, 1, l
    end
    # (and none in the whole game reads "studyies")
    Dir[File.join(YamiMUD::ROOT, "content", "ashen_dominion", "data", "*.yml")].each { |f| refute_match(/y%\{ies\}/, File.read(f), f) }
    kinds = combined.keys.map { |id| @c.defs.action(id.to_sym)["presentation"]&.[]("kind") }
    assert_includes kinds, "combined"
    # an ultimate is a Grandmaster technique, not merely a long cooldown
    combined.each_value do |a|
      k = @c.defs.action(a["id"].to_sym)["presentation"]&.[]("kind")
      a["stage"] == 6 ? assert_equal("ultimate", k, a["name"]) : refute_equal("ultimate", k, a["name"])
    end
    assert_equal "combined", @c.defs.action(:ad_bastion_engine)["presentation"]["kind"]
    # no two techniques with names that read the same ("Life Ward" and "Lifeward")
    norm = @rpg.defs.techniques.values.map { |t| t.name.downcase.gsub(/[^a-z]/, "") }
    dupes = norm.tally.select { |_, n| n > 1 }.keys
    ad = @rpg.defs.techniques.values.select { |t| t.id.start_with?("ad_") }.map { |t| t.name.downcase.gsub(/[^a-z]/, "") }
    # (Steady Hands: 1.0.12's, beside the skills pack's own; strict validation
    # notes it and each pack's areas use their own)
    assert_empty((dupes & ad) - %w[steadyhands], "AD technique names that read like another's")
    assert_equal "COMBINED ART", ad_data("combat_presentation").dig("labels", "combined")
  end

  # A hybrid gets more per use for a longer wait: about a specialist's
  # damage per second, never more than the balanced envelope.
  def test_balance_rewards_hybrids_without_outclassing_specialists
    old = lib::PROFS.values.flat_map { |p| Array(p["abilities"]).reject { |a| a["stage"] } }
    flat = ->(a) { Array(a["damage"]).sum { |d| b = Array(d["base"]); b.sum.to_f / [b.size, 1].max } * (a["hits"] || 1).to_f }
    mult = ->(a) { a["mult"].to_f * (a["hits"] || 1).to_f }
    cap_flat = old.select { |a| a["damage"] }.map { |a| flat.(a) / [a["cooldown"].to_f, 1].max }.max
    cap_mult = old.select { |a| a["mult"] }.map { |a| mult.(a) / [a["cooldown"].to_f, 1].max }.max
    combined.each_value do |a|
      cd = [a["cooldown"].to_f, 3].max
      assert_operator flat.(a) / cd, :<=, cap_flat, a["name"] if a["damage"]
      assert_operator mult.(a) / cd, :<=, cap_mult * 1.05, a["name"] if a["mult"]
      assert_operator flat.(a), :<=, 200, "#{a['name']}: not a one-shot" if a["damage"]
      assert_operator a["cooldown"], :>=, 90, a["name"] if a["stage"] == 6 && (a["damage"] || a["mult"])
      assert_operator a["costs"].size, :>=, 1
    end
    # resources from both where they differ (an art with a weapon: energy and stamina)
    inferno = combined["ad_inferno_blade"]
    assert_equal %w[energy stamina], inferno["costs"].keys.sort
  end

  # -- requirements and routes ------------------------------------------------------------------------

  def test_both_proficiencies_at_their_stages_are_needed
    a = combined.values.find { |x| x["learn"] == ["milestone"] }
    c = strong(ad_char("Hybrid", profs: a["combined"].keys.first(2) + %w[mining tracking].first(4 - 2)))
    first, second = a["combined"].keys
    ready_for(c, a, except: second)
    refute known?(c, a["id"])
    status, why = @rpg.technique_status(c, a["id"])
    assert_equal :locked, status
    assert(why.any? { |w| w.include?(lib::PROFS.dig(second, "name") || second.split("_").map(&:capitalize).join(" ")) || w.include?(@rpg.defs.skill(lib.skill_of(second)).name) }, why.inspect)
    raise_to(c, second, stage_value(a["combined"][second]))
    assert known?(c, a["id"]), "#{a['name']}: by itself once both stages are reached"
    refute_nil first
  end

  def test_trainers_teach_trainer_and_reputation_combinations_anywhere_either_is_taught
    taught = @rpg.defs.trainers.values.to_h { |t| [t.id.to_s, Array(t.techniques).map(&:to_s)] }
    combined.each_value do |a|
      teaches = taught.select { |_, list| list.include?(a["id"]) }.keys
      if (a["learn"] & %w[trainer reputation]).any?
        refute_empty teaches, "#{a['id']}: some trainer"
      else
        assert_empty teaches, "#{a['id']}: not sold by trainers"
      end
    end
  end

  def test_reputation_with_any_teaching_civilization
    a = combined["ad_gravitational_bastion"]
    civs = a["combined"].keys.flat_map { |p| Hash(lib::PROFS.dig(p, "trainers")).keys }.uniq
    home = (ad_data("civilizations").keys - civs).first || ad_data("civilizations").keys.first
    c = strong(ad_char("Envoy", civ: home, profs: a["combined"].keys + %w[mining tracking]))
    ready_for(c, a)
    status, why = @rpg.technique_status(c, a["id"])
    assert_equal :locked, status
    assert(why.any? { |w| w.match?(/standing 400/) }, why.inspect)
    foreign = civs.find { |x| x != home }
    c.adjust_reputation(ad_data("civilizations")[foreign]["faction"], 400)
    assert_equal :available, @rpg.technique_status(c, a["id"]).first
  end

  def test_a_skill_manual_teaches_when_ready_and_waits_otherwise
    a = combined["ad_vipers_kiss"]
    c = strong(ad_char("Reader", profs: a["combined"].keys + %w[mining tracking]))
    @world.spawn("ad_catalog:manual_vipers_kiss", into: c)
    @g.inventory_changed(c)
    out = plain(act(c, "learn manual"))
    assert_match(/aren't ready/, out)
    assert(c.items.any? { |i| i.proto_id == "ad_catalog:manual_vipers_kiss" }, "kept")
    ready_for(c, a)
    act(c, "learn manual")
    assert known?(c, a["id"]), plain(c.heard.last(3).join("\n"))
    refute(c.items.any? { |i| i.proto_id == "ad_catalog:manual_vipers_kiss" }, "used up")
  end

  def test_equipment_route_is_usable_only_with_it_and_never_learned
    a = combined["ad_siege_protocol"]
    c = strong(ad_char("Gunner", profs: a["combined"].keys + %w[mining tracking]))
    ready_for(c, a)
    status, why = @rpg.technique_status(c, a["id"])
    assert_equal :locked, status
    m = plain(act(c, "mastery heavy weapons"))
    assert_includes m, "heavy gun in hand"
    refute_includes m, "heavy_gun"
    gun = @world.prototype_ids.find { |k| k.start_with?("ad_catalog:") && @world.prototype(k).data.dig("gear", "weapon", "class") == "heavy_gun" }
    refute_nil gun
    @g.worn_items(c).each_key { |i| @g.unequip(c, i) if @g.view(i).weapon }
    @g.equip(c, @world.spawn(gun, into: c), force: true)
    assert_equal :access, @rpg.technique_status(c, a["id"]).first, why.inspect
    refute known?(c, a["id"]), "used, never learned"
  end

  def test_a_story_quest_teaches_now_or_once_ready_and_research_is_another_way
    a = first_with("quest")
    c = strong(ad_char("Storied", profs: a["combined"].keys + %w[mining tracking]))
    @engine.events.publish(:quest_completed, actor: c, quest: "somewhere:#{a['quest']}", record: {}, rewards: {})
    refute known?(c, a["id"]), "not ready yet"
    assert_includes ad_state(c)["tech_quests"], a["quest"]
    ready_for(c, a)
    assert known?(c, a["id"]), "taught the moment they are ready"
    assert_equal "quest", ad_state(c).dig("techniques_via", a["id"])
    # without the quest, research
    d = strong(ad_char("Scholarly", profs: a["combined"].keys + %w[mining tracking]))
    ready_for(d, a)
    refute known?(d, a["id"])
    assert_includes plain(act(d, "research")), a["name"]
    words = plain(act(d, "mastery combined"))
    assert_match(/by completing #{Regexp.escape(ad_data('campaigns')['quests'][a['quest']]['name'])}/, words)
  end

  def test_codices_and_data_cores_hold_combinations_too
    a = combined["ad_arc_overdrive"]
    c = strong(ad_char("Delver", profs: a["combined"].keys + %w[mining tracking]))
    ready_for(c, a)
    # nothing else of the master's codex is open to them, so it teaches this
    open = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADTech").teachable(@api, c, "codex_boss", [5])
    assert_includes open.map { |x| x["id"] }, a["id"]
    @world.spawn("ad_catalog:codex_boss", into: c)
    @g.inventory_changed(c)
    act(c, "decipher codex")
    learned = open.min_by { |x| [x["stage"].to_i, -@rpg.skill_value(c, lib.skill_of(x["prof"])).to_f, x["name"]] }
    assert known?(c, learned["id"])
  end

  # -- presentation and use -----------------------------------------------------------------------------

  def test_mastery_shows_combinations_in_words
    a = combined["ad_inferno_blade"]
    c = strong(ad_char("Blade", profs: a["combined"].keys + %w[mining tracking]))
    m = plain(act(c, "mastery pyrokinesis"))
    assert_match(/Combined/, m)
    assert_match(/Inferno Blade.*Swordsmanship Adept and Pyrokinesis Adept/, m)
    o = plain(act(c, "mastery combined"))
    combined.each_value { |x| assert_includes o, x["name"] }
    refute_match(/#<|\bad_[a-z]|_mastery|_manipulation|heavy_gun/, o + m)
    ready_for(c, a)
    assert_match(/\[ \] Inferno Blade/, plain(act(c, "mastery combined")), "ready to learn")
  end

  def test_a_combination_runs_through_combat_with_both_effects
    a = combined["ad_inferno_blade"]
    c = strong(ad_char("Burner", profs: a["combined"].keys + %w[mining tracking]))
    ready_for(c, a)
    @rpg.learn_technique(c, a["id"], via: "trainer")
    sword = @world.prototype_ids.find { |k| k.start_with?("ad_catalog:") && @world.prototype(k).data.dig("gear", "weapon", "class") == "sword" }
    @g.worn_items(c).each_key { |i| @g.unequip(c, i) if @g.view(i).weapon }
    @g.equip(c, @world.spawn(sword, into: c), force: true)
    c["ad_newcomer_until"] = nil
    room = @world.room("ad_wastes:caravan_way")
    @world.place_character(c, room)
    foe = @world.spawn("ad_catalog:sand_jackal", into: room)
    @rpg.ensure_stats(foe)
    used = []
    @engine.events.subscribe(:technique_used) { |e| used << e[:technique] }
    hit = false
    6.times do
      break if hit

      @c.act(c, a["id"], target: foe)
      stop = @t + 4
      while (nx = @c.timeline.next_at) && nx <= stop
        @t = nx
        @c.run_timeline(@t)
      end
      @t = stop
      hit = @c.injuries(foe).any? { |i| i["type"].to_s.start_with?("ad_dot_fire") } || !@c.alive?(foe)
      foe = @world.spawn("ad_catalog:sand_jackal", into: room).tap { |f| @rpg.ensure_stats(f) } unless @c.alive?(foe)
    end
    assert_includes used, a["id"]
    assert hit, "the blade burns: #{plain(c.heard.last(8).join("\n"))}"
    said = plain(c.heard.join("\n"))
    assert_match(/^PREPARATION\n.+\nEXECUTION\n/, said, "(1.0.35) told by its stages")
    assert_match(/Inferno Blade/, said, "and by its name")
  end

  def test_one_transformation_includes_combined_forms
    arc = combined["ad_arc_overdrive"]
    phys = combined["ad_adaptive_physique"]
    c = strong(ad_char("Shifter", profs: %w[electrokinesis cybernetics biological_manipulation body_enhancement]))
    [arc, phys].each do |f|
      @rpg.apply_modifier(c, target: "stat", stat: :strength, op: "add", value: 1, source: "technique:#{f['id']}")
      @engine.events.publish(:technique_used, entity: c, technique: f["id"], action: f["id"], act: nil)
    end
    srcs = c.stats.modifiers.map(&:source)
    refute_includes srcs, "technique:#{arc['id']}"
    assert_includes srcs, "technique:#{phys['id']}"
  end
end
