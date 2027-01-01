# frozen_string_literal: true

require "test_helper"
require "ashen_dominion_support"

# (1.0.13) The classless progression framework, phase 1 (data/proficiencies.yml,
# data/techniques.yml, lib/technique_gen.rb, lib/techniques.rb): 58
# proficiencies in seven categories, twelve techniques each over six mastery
# stages, and every way they are learned (starters, milestones, trainers,
# reputation with any civilization that teaches them, codices, ancient data
# cores, research), with the runtime effects the engine's own technique
# effects cannot express and the limits that stop them stacking or looping.
class TestAdProgression < Minitest::Test
  include AshenDominionSupport

  STAGES = %w[Novice Apprentice Adept Expert Master Grandmaster].freeze
  SPLIT = [3, 2, 2, 2, 2, 1].freeze
  STATS = %i[strength speed durability reflexes perception energy_control ability_output intelligence].freeze
  CATEGORIES = %w[melee ranged tactical supernatural technology survival production].freeze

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
  def tech_mod = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADTech")
  def profs = lib::PROFS
  def abilities(pid) = Array(profs.dig(pid, "abilities"))
  def plain(t) = ANSI.strip(t.to_s)

  # Strong enough for any stage's statistic requirement.
  def strong(c)
    STATS.each { |s| @rpg.set_base(c, s, 40) }
    c
  end

  # Raises a proficiency's skill to a natural value, as practice does.
  def raise_to(c, pid, value)
    sid = lib.skill_of(pid)
    @rpg.learned_skill?(c, sid) || @rpg.learn_skill(c, sid, force: true)
    2000.times { @rpg.skill_value(c, sid, :natural).to_f >= value ? break : @rpg.award_skill_xp(c, sid, 60) }
    @rpg.auto_techniques(c) if @rpg.respond_to?(:auto_techniques)
    @rpg.skill_value(c, sid, :natural).to_f
  end

  def stage_value(stage) = [0, 200, 400, 650, 900, 1000][STAGES.index(stage)]
  def first(pid, learn) = abilities(pid).find { |a| a["learn"].to_s == learn }

  # -- the roster ------------------------------------------------------------------------------------------

  def test_fifty_eight_proficiencies_in_seven_categories
    assert_equal 58, profs.size
    assert_equal CATEGORIES.sort, profs.values.map { |p| p["category"] }.uniq.sort
    names = profs.keys.map { |id| profs[id]["name"] || id }
    assert_equal names.size, names.uniq.size
    # the spec's names, under the ids characters already have
    { "spear_mastery" => "Spearmanship", "medicine" => "Battlefield Medicine", "biological_manipulation" => "Biomancy",
      "psychic_manipulation" => "Psionics", "salvaging" => "Scavenging" }.each do |id, name|
      assert_equal name, profs.dig(id, "name"), id
      refute_nil profs.dig(id, "formerly"), "#{id} remembers its old name"
    end
    assert profs.key?("mental_manipulation"), "Mental Manipulation is its own proficiency"
    profs.each { |id, p| refute_empty Hash(p["trainers"]), "#{id}: some civilization trains it" }
    # every category reads as a kind in combat headers (TECHNIQUE, AETHER ART, TECH...)
    kinds = ad_data("combat_presentation")["kinds"]
    CATEGORIES.each { |cat| assert kinds.key?(cat), "#{cat}: a header kind" }
  end

  def test_twelve_techniques_per_proficiency_three_two_two_two_two_one
    seen_ids = {}
    seen_names = {}
    profs.each do |pid, _p|
      list = abilities(pid)
      assert_equal 12, list.size, pid
      assert_equal SPLIT, STAGES.map { |s| list.count { |a| a["rank"] == s } }, "#{pid}: stages"
      assert_operator list.count { |a| a["starter"] }, :>=, 1, "#{pid}: something to start with"
      list.each do |a|
        refute seen_ids.key?(a["id"]), "#{a['id']} twice"
        refute seen_names.key?(a["name"]), "#{a['name']} twice"
        seen_ids[a["id"]] = seen_names[a["name"]] = true
        t = @rpg.defs.techniques[a["id"]]
        refute_nil t, "#{a['id']} is a technique"
        refute_nil @c.defs.action(a["id"].to_sym), "#{a['id']} has a combat action" if t.action
        refute_empty t.skills, "#{a['id']} needs its proficiency"
      end
    end
    assert_equal 696, seen_ids.size
  end

  # Not hundreds that differ only in damage: within a proficiency, no two
  # techniques of a stage share both their kind and their effects, and
  # noncombat proficiencies are mostly utility.
  def test_variety_and_noncombat_utility
    attack = %w[hit flurry heavy dot area reach counter cc debuff]
    profs.each do |pid, p|
      gen = abilities(pid).select { |a| a["archetype"] }
      keys = gen.map { |a| [a["rank"], a["archetype"], a["effects"], a["ad"]] }
      assert_equal keys.size, keys.uniq.size, "#{pid}: same kind twice at one stage"
      next unless %w[survival production].include?(p["category"])

      share = gen.count { |a| attack.include?(a["archetype"]) }.fdiv([gen.size, 1].max)
      assert_operator share, :<=, 0.34, "#{pid}: mostly utility, production, exploration or trade"
    end
  end

  # Balance envelope: the new techniques' damage per second stays within
  # what 1.0.12's balanced abilities deal, later stages are stronger but not
  # multiplicatively so, and no ultimate is a one-shot.
  def test_damage_stays_within_the_balanced_envelope
    flat = ->(a) { Array(a["damage"]).sum { |d| b = Array(d["base"]); b.sum.to_f / [b.size, 1].max } * (a["hits"] || 1).to_f }
    mult = ->(a) { a["mult"].to_f * (a["hits"] || 1).to_f }
    old = profs.values.flat_map { |p| Array(p["abilities"]).reject { |a| a["stage"] } }
    gen = profs.values.flat_map { |p| Array(p["abilities"]).select { |a| a["stage"] } }
    # (1.0.42: Aether Bolt, 23.5 to 45 every 4 seconds, set this limit. It
    # comes round every 6 now; the limit is the one it was.)
    cap_flat = 34.25 / 4
    assert_operator old.select { |a| a["damage"] }.map { |a| flat.(a) / [a["cooldown"].to_f, 1].max }.max, :<=, cap_flat
    cap_mult = old.select { |a| a["mult"] }.map { |a| mult.(a) / [a["cooldown"].to_f, 1].max }.max
    gen.each do |a|
      cd = [a["cooldown"].to_f, 3].max
      assert_operator flat.(a) / cd, :<=, cap_flat, a["name"] if a["damage"]
      assert_operator mult.(a) / cd, :<=, cap_mult * 1.05, a["name"] if a["mult"]
      assert_operator flat.(a), :<=, 200, "#{a['name']}: not a one-shot" if a["damage"]
      assert_operator a["cooldown"].to_i, :>=, 90, "#{a['name']}: an ultimate is rare" if a["stage"] == 6 && (a["damage"] || a["mult"])
    end
  end

  # A Grandmaster technique is unique, not just bigger: its attacks seldom
  # miss (ninety seconds is a long wait), and its summoned ally is its own.
  def test_grandmaster_techniques_are_their_own
    all = profs.values.flat_map { |p| Array(p["abilities"]) } + lib::COMBINED.values
    gm = all.select { |a| a["stage"] == 6 }
    gm.select { |a| a["damage"] || a["mult"] }.each { |a| assert_operator a["accuracy"].to_f, :>=, 0.25, a["name"] }
    # a Grandmaster flurry's many hits each lose armour: its total is raised
    # so it isn't a fraction of a single great blow (seen in a real fight)
    weapon = gm.select { |a| a["mult"] && a["mult"].to_f.positive? }
    single = weapon.reject { |a| a["hits"].to_i > 1 }.map { |a| a["mult"].to_f }.sort
    weapon.select { |a| a["hits"].to_i > 2 }.each do |a|
      assert_operator a["mult"].to_f * a["hits"].to_i, :>=, single[single.size / 2] * 0.85, "#{a['name']}: total of its hits"
    end
    lower = all.reject { |a| a["stage"] == 6 }.filter_map { |a| a.dig("ad", "summon", "kind") }
    gm.filter_map { |a| a.dig("ad", "summon", "kind") }.each { |k| refute_includes lower, k, "#{k}: a Grandmaster's own ally" }
  end

  def test_grandmaster_is_reachable
    c = strong(ad_char("Grand", profs: %w[swordsmanship engineering]))
    assert_operator raise_to(c, "swordsmanship", 1000), :>=, 1000
    assert_equal "Grandmaster", @rpg.rank(c, lib.skill_of("swordsmanship"), :natural)&.then { |r| r.respond_to?(:name) ? r.name : r.to_s }
    gm = abilities("swordsmanship").find { |a| a["rank"] == "Grandmaster" }
    refute_equal :locked, @rpg.technique_status(c, gm["id"]).first, "only how it is learned remains"
  end

  # -- learning --------------------------------------------------------------------------------------------

  def test_starters_and_milestones_come_by_themselves
    c = strong(ad_char("Rook", profs: %w[shotgun_mastery tracking]))
    %w[shotgun_mastery tracking].each do |pid|
      starters = abilities(pid).select { |a| a["starter"] }
      assert_equal 2, starters.size, pid
      starters.each { |a| assert known?(c, a["id"]), "#{pid}: #{a['name']} from the start" }
    end
    m = first("shotgun_mastery", "milestone")
    refute known?(c, m["id"])
    raise_to(c, "shotgun_mastery", stage_value(m["rank"]))
    assert known?(c, m["id"]), "#{m['name']} on reaching #{m['rank']}"
  end

  def test_trainers_teach_trainer_techniques_only
    taught = @rpg.defs.trainers.values.flat_map { |t| Array(t.techniques).map(&:to_s) }
    profs.each_key do |pid|
      abilities(pid).each do |a|
        next if a["starter"]

        case a["learn"].to_s
        when "trainer", "reputation", "" then assert_includes taught, a["id"], "#{a['id']} from a trainer"
        else refute_includes taught, a["id"], "#{a['id']} is not sold by trainers"
        end
      end
    end
  end

  # Reputation techniques need standing with ANY civilization that teaches
  # the proficiency: a foreigner is never locked out for good.
  def test_reputation_techniques_open_with_any_teaching_civilization
    pid, a = profs.each_key.lazy.map { |id| [id, first(id, "reputation")] }.find { |id, r| r && profs.dig(id, "trainers").size >= 2 }
    refute_nil a
    civs = profs.dig(pid, "trainers").keys
    home = (ad_data("civilizations").keys - civs).first || civs.first
    c = strong(ad_char("Wanderer", civ: home, profs: [pid, "mining"]))
    raise_to(c, pid, stage_value(a["rank"]))
    status, why = @rpg.technique_status(c, a["id"])
    assert_equal :locked, status
    assert(why.any? { |w| w.match?(/standing/i) }, why.inspect)
    refute(why.any? { |w| w.match?(/_dominion|_collective/) }, "names, not ids: #{why.inspect}")
    foreign = civs.find { |x| x != home }
    c.adjust_reputation(ad_data("civilizations")[foreign]["faction"], 400)
    assert_equal :available, @rpg.technique_status(c, a["id"]).first, "Honoured with #{foreign} is enough"
    assert @rpg.learn_technique(c, a["id"], via: "trainer")
    # once learned, it stays usable whatever happens to that standing
    c.adjust_reputation(ad_data("civilizations")[foreign]["faction"], -800)
    assert_equal :learned, @rpg.technique_status(c, a["id"]).first
    assert_empty @rpg.technique_status(c, a["id"]).last.reject { |w| w.include?("in hand") }, "nothing but equipment can stand in its way"
  end

  def test_a_codex_teaches_deterministically_and_waits_when_too_early
    pid = "pyrokinesis"
    want = first(pid, "codex_elite")
    refute_nil want
    c = strong(ad_char("Scholar", profs: [pid, "engineering"]))
    @world.spawn("ad_catalog:codex_elite", into: c)
    out = plain(act(c, "decipher codex"))
    assert_match(/nothing you are ready/, out)
    assert(c.items.any? { |i| i.proto_id == "ad_catalog:codex_elite" }, "kept for later")
    raise_to(c, pid, stage_value(want["rank"]))
    two = Array.new(2) do |k|
      d = strong(ad_char("Twin#{k}", profs: [pid, "engineering"]))
      raise_to(d, pid, stage_value(want["rank"]))
      @world.spawn("ad_catalog:codex_elite", into: d)
      act(d, "decipher codex")
      d
    end
    act(c, "decipher codex")
    assert known?(c, want["id"]), "#{want['name']} from the codex"
    refute(c.items.any? { |i| i.proto_id == "ad_catalog:codex_elite" }, "used up")
    two.each { |d| assert known?(d, want["id"]), "the same codex teaches the same thing" }
    assert_equal "codex_elite", ad_state(c).dig("techniques_via", want["id"])
    # 'mastery' in words: stage names, the category's name, how it was learned; no ids or objects
    m = plain(act(c, "mastery #{lib::PROFS.dig(pid, 'name') || 'Pyrokinesis'}"))
    assert_match(/\(Supernatural\) - Adept/, m)
    assert_includes m, "[x] #{want['name']}"
    assert_match(/#{Regexp.escape(want['name'])}.*\n\s+from a combat codex/, m)
    o = plain(act(c, "mastery"))
    refute_match(/#<|_mastery|_manipulation/, o + m)
    assert_match(/Pyrokinesis\s+Adept/, o)
    assert_match(/Not learned: .*Dual Wielding/, o)
  end

  def test_an_ancient_data_core_holds_a_master_technique
    c = strong(ad_char("Delver", profs: %w[geokinesis mining]))
    raise_to(c, "geokinesis", 900)
    relic = abilities("geokinesis").find { |a| a["learn"] == "relic" }
    refute_nil relic
    core = @world.spawn("ad_catalog:ancient_data_core", into: c)
    YamiMUD::Gear::ItemData.change(core) { |g| g["n"] = 2 } if @g.gear?(core)
    act(c, "decipher core")
    assert known?(c, relic["id"])
    left = c.items.select { |i| i.proto_id == "ad_catalog:ancient_data_core" }.sum { |i| YamiMUD::Gear::ItemData.qty(i) }
    assert_equal 1, left, "one of the stack used"
  end

  def test_relic_sites_sometimes_give_a_data_core_replayably
    sites = ad_data("equipment_sets").dig("relic_sites", "rooms")
    room = @world.room(sites.first)
    got = Array.new(2) do |k|
      d = ad_char("Surveyor#{k}", profs: %w[mining prospecting])
      @world.place_character(d, room)
      @engine.events.publish(:actor_entered, actor: d, room: room, from: nil, direction: nil)
      d.items.count { |i| i.proto_id == "ad_catalog:ancient_data_core" }
    end
    assert(got.all? { |n| n <= 1 })
    chance = ad_data("progression")["relic_core_chance"]
    assert_operator chance, :>, 0
    assert_operator chance, :<, 1
  end

  def test_research_needs_expert_a_workshop_drams_and_notes
    c = strong(ad_char("Tinker", profs: %w[engineering robotics]))
    assert_match(/nothing to research/, plain(act(c, "research")))
    raise_to(c, "engineering", 650)
    a = first("engineering", "research")
    # announcements say how, in the game's words (the technique's hint)
    refute(c.heard.any? { |l| l.include?("only as the game gives it") }, c.heard.grep(/open to you/).join("\n"))
    assert(c.heard.any? { |l| l.include?("#{a['name']} is open to you now (by research at a workshop") }, c.heard.grep(/open to you/).join("\n"))
    assert_equal "by research at a workshop ('research')", @rpg.defs.techniques[a["id"]].hint
    list = plain(act(c, "research"))
    assert_includes list, a["name"]
    out = plain(act(c, "research #{a['name']}"))
    assert_match(/at a /, out, "a workshop is needed")
    @world.place_character(c, @world.room("ad_meridian:fabrication_halls"))
    assert_includes @g.stations_near(c).map { |s| @g.station_data(s)["type"] }, "fabricator"
    cost = ad_data("settings").dig("techniques", "research", "drams")[a["stage"] - 1]
    notes = ad_data("settings").dig("techniques", "research", "materials")[a["stage"] - 1]
    n = @world.spawn("ad_catalog:research_notes", into: c)
    YamiMUD::Gear::ItemData.change(n) { |g| g["n"] = notes + 1 }
    @eco.issue(to: c, cur: "drams", amount: cost + 10, source: "test", force: true)
    before = drams(c)
    got = plain(act(c, "research #{a['name']}"))
    assert known?(c, a["id"]), got
    assert_equal before - cost, drams(c)
    assert_equal 1, c.items.select { |i| i.proto_id == "ad_catalog:research_notes" }.sum { |i| YamiMUD::Gear::ItemData.qty(i) }
  end

  def test_former_names_still_choose_a_proficiency
    c = YamiMUD::Character.new(id: "c-old", name: "Old", account_name: "old")
    step = ->(id) { @engine.content.all(:chargen_step).find { |d| d.id == id } }
    step.(:ad_civilization).call(:handle, nil, c, "1")
    out = step.(:ad_proficiencies).call(:handle, nil, c, profs.dig("medicine", "formerly"))
    assert_match(%r{Battlefield Medicine chosen: 1/4}, out)
  end

  # A character from 1.0.12 keeps every technique and skill they had.
  def test_existing_characters_keep_their_progress
    c = strong(ad_char("Veteran", profs: %w[swordsmanship medicine]))
    raise_to(c, "swordsmanship", 420)
    %w[ad_riving_cut].each { |t| @rpg.learn_technique(c, t, via: "script", force: true) if @rpg.defs.techniques[t] }
    known = @rpg.defs.techniques.keys.select { |t| known?(c, t) }
    value = @rpg.skill_value(c, "swordsmanship", :natural)
    ad_restart
    v = ad_load("Veteran")
    known.each { |t| assert known?(v, t), t }
    assert_in_delta value, @rpg.skill_value(v, "swordsmanship", :natural), 1e-6
    shipped = Dir[File.join(YamiMUD::ROOT, "test", "fixtures", "ad_packs", "ashen_dominion-1.0.12.tar.gz")]
    refute_empty shipped
  end

  # A copyover checks every pack (a bigger roster takes seconds), sliced
  # between packs so players keep being served and no single slice nears
  # the 10-second input limit. A failing pack still aborts it.
  def test_copyover_checks_every_pack_in_slices
    co = @engine.copyover
    skip "no copyover object in this harness" unless co
    checked = []
    loader = @engine.loader
    loader.singleton_class.prepend(Module.new { define_method(:check) { |n| checked << n; super(n) } })
    result = :pending
    @engine.jobs.start("copyover preflight", work: -> { co.preflight! }, done: ->(_r, err) { result = err || :ok })
    slices = 0
    longest = 0.0
    while result == :pending && slices < 500
      # (1.0.38: without the collector's time. A process that has run the
      # whole suite sweeps what a thousand tests left behind; a server has
      # no such heap, and it isn't the slice's doing.)
      t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      swept = GC.stat(:time)
      @engine.jobs.run
      longest = [longest, Process.clock_gettime(Process::CLOCK_MONOTONIC) - t - ((GC.stat(:time) - swept) / 1000.0)].max
      slices += 1
    end
    assert_equal :ok, result
    assert_equal loader.loaded.keys.sort, checked.sort, "every pack checked"
    assert_operator slices, :>=, loader.loaded.size, "a slice per pack at least"
    assert_operator longest, :<, 5.0, "no slice near the input limit"
    # a broken pack on disk still stops it
    File.write(File.join(loader.pack_dir("ashen_dominion"), "pack.rb"), "raise 'broken'\n", mode: "a")
    result = :pending
    @engine.jobs.start("copyover preflight", work: -> { co.preflight! }, done: ->(_r, err) { result = err || :ok })
    500.times { break unless result == :pending; @engine.jobs.run }
    assert_kind_of Exception, result
  end

  # -- runtime effects and their limits ---------------------------------------------------------------------

  def dot_technique = profs.values.flat_map { |p| Array(p["abilities"]) }.find { |a| a.dig("ad", "dot", "type") == "fire" }

  def test_damage_over_time_refreshes_and_never_stacks
    a = dot_technique
    refute_nil a
    c = strong(ad_char("Burner", profs: %w[pyrokinesis engineering]))
    foe = @world.spawn("ad_catalog:sand_jackal", into: c.room)
    @rpg.ensure_stats(foe)
    id = tech_mod.dot_id(a.dig("ad", "dot", "type"), a.dig("ad", "dot", "stage"))
    inj = @c.defs.injury(id.to_sym) || @c.defs.injury(id)
    refute_nil inj
    act_stub = Struct.new(:defn, :actor).new(Struct.new(:id).new(a["id"].to_sym), c)
    3.times { @engine.events.publish(:combat_damage_applied, act: act_stub, target: foe, amount: 10, outcome: :hit) }
    assert_equal 1, @c.injuries(foe).count { |i| i["type"].to_s == id }, "one burn, however often it lands"
    advance(10)
    @engine.events.publish(:combat_damage_applied, act: act_stub, target: foe, amount: 0, outcome: :miss)
    assert_empty(@c.injuries(foe).select { |i| i["type"].to_s == id }, "a miss applies nothing")
    @engine.events.publish(:combat_damage_applied, act: act_stub, target: foe, amount: 10, outcome: :hit)
    n = @c.injuries(foe).count { |i| i["type"].to_s == id }
    assert_equal 1, n, "one burn, however often it lands"
    # it ticks in its own words (the engine's bleed text)
    v = strong(ad_char("Victim", profs: %w[mining tracking]))
    @engine.events.publish(:combat_damage_applied, act: act_stub, target: v, amount: 10, outcome: :hit)
    stop = @t + 2.5
    while (nx = @c.timeline.next_at) && nx <= stop
      @t = nx
      @c.run_timeline(@t)
    end
    words = tech_mod::DOT[a.dig("ad", "dot", "type")][1]
    assert(v.heard.any? { |l| l.include?(words) }, "#{@c.injuries(v).inspect} #{v.heard.last(3).join(' | ')}")
    refute(v.heard.any? { |l| l.include?("You bleed.") }, "not a bleed's words") unless words == "You bleed."
  end

  # A creature tells no one of its burns: the one who set it burning is told
  # it took hold.
  def test_the_attacker_sees_their_damage_over_time_take_hold
    a = dot_technique
    c = strong(ad_char("Igniter", profs: %w[pyrokinesis engineering]))
    foe = @world.spawn("ad_catalog:sand_jackal", into: c.room)
    @rpg.ensure_stats(foe)
    stub = Struct.new(:defn, :actor).new(Struct.new(:id).new(a["id"].to_sym), c)
    @engine.events.publish(:combat_damage_applied, act: stub, target: foe, amount: 10, outcome: :hit)
    advance(0.1)
    assert(c.heard.any? { |l| l.match?(/You give Burning \(8s\) to/) }, c.heard.last(3).inspect)
  end

  # Elites and bosses shrug off a second stun or hold too soon after one.
  def test_bosses_have_a_window_of_control_immunity
    advance(1) # (the pack's hooks take the api from its one-second timer, as on a running server)
    room = @world.room("ad_wastes:old_highway")
    boss = @world.spawn("ad_catalog:ashmaw", into: room)
    @rpg.ensure_stats(boss)
    assert_equal "world_boss", boss.props["ad_rank"].to_s
    window = ad_data("settings").dig("techniques", "control_immunity", "world_boss")
    assert @c.set_state(boss, "stunned", duration: 2) != false
    assert @c.states(boss).key?("stunned"), "the first takes"
    @c.clear_state(boss, "stunned")
    @c.set_state(boss, "restrained", duration: 3)
    refute @c.states(boss).key?("restrained"), "shrugged off within the window"
    @t += window + 1
    @c.set_state(boss, "stunned", duration: 2)
    assert @c.states(boss).key?("stunned"), "after the window, control takes again"
    # ordinary creatures have no window
    jackal = @world.spawn("ad_catalog:sand_jackal", into: room)
    @rpg.ensure_stats(jackal)
    2.times do
      @c.set_state(jackal, "stunned", duration: 1)
      assert @c.states(jackal).key?("stunned")
      @c.clear_state(jackal, "stunned")
    end
  end

  # Short-lived state kept per entity survives garbage collection for as
  # long as the entity lives (a WeakMap lost its values: the control window,
  # timed protection, summon tracking and the sets' riposte all forgot).
  def test_per_entity_state_survives_garbage_collection
    c = strong(ad_char("Keeper", profs: %w[trading desert_survival]))
    use!(c, tech_with("protect"))
    sets = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADSets")
    sets.state(c)["probe"] = 1
    3.times { GC.start(full_mark: true, immediate_sweep: true) && Array.new(200_000) { {} } }
    refute_empty tech_mod.protection(@api, c), "timed protection"
    assert_equal 1, sets.state(c)["probe"], "the sets' combat state"
    [tech_mod::TIMED, tech_mod::SUMMONS, sets::STATE].each { |m| assert_match(/WeakKeyMap\z/, m.class.name, "Ruby 3.3's own, or the pack's before it") }
  end

  # Out of ammunition, in words: "rifle rounds", never "rifle_rounds"
  # (seen in a live three-player fight).
  def test_running_out_of_ammunition_reads_in_words
    c = strong(ad_char("Gunner", profs: %w[rifle_mastery mining]))
    @g.worn_items(c).each_key { |i| @g.unequip(c, i) if @g.view(i).weapon }
    @g.equip(c, @world.spawn("ad_catalog:rail_carbine", into: c), force: true)
    c.items.select { |i| @g.view(i).ammo }.each { |i| @world.destroy(i) }
    @g.inventory_changed(c)
    room = @world.room("ad_wastes:caravan_way")
    @world.place_character(c, room)
    foe = @world.spawn("ad_catalog:sand_jackal", into: room)
    @rpg.ensure_stats(foe)
    c["ad_newcomer_until"] = nil
    shot = abilities("rifle_mastery").find { |a| a["type"] == "shot" && known?(c, a["id"]) }
    refute_nil shot, "a rifle starter"
    said = begin
      @c.act(c, shot["id"], target: foe)
      12.times { advance(0.25) && @c.run_timeline(@t) }
      c.heard.join("\n")
    rescue YamiMUD::ValidationError => e
      e.message
    end
    assert_match(/You have no rifle rounds\./, said, said[-500..])
    refute_match(/rifle_round/, said)
  end

  def tech_with(key) = profs.values.flat_map { |p| Array(p["abilities"]) }.find { |a| a.dig("ad", key) }

  def use!(c, a)
    @engine.events.publish(:technique_used, entity: c, technique: a["id"], action: a["id"], act: nil)
  end

  def test_healing_over_time_is_capped
    a = tech_with("regen")
    c = strong(ad_char("Mender", profs: %w[healing medicine]))
    10.times { use!(c, a) }
    assert_operator tech_mod.timed(c)["regen"].size, :<=, ad_data("settings").dig("techniques", "regen_tick_cap")
  end

  def test_summons_are_limited_and_leave
    a = tech_with("summon")
    c = strong(ad_char("Caller", profs: %w[robotics engineering]))
    3.times { use!(c, a) }
    mine = @world.npcs.select { |n| n["ad_summoner"] == c.id && n.world }
    assert_equal 1, mine.size, "one at a time"
    advance(a.dig("ad", "summon", "duration").to_f + 1)
    assert_empty(@world.npcs.select { |n| n["ad_summoner"] == c.id && n.world }, "and it leaves")
    use!(c, a)
    @engine.events.publish(:character_logout, character: c)
    assert_empty(@world.npcs.select { |n| n["ad_summoner"] == c.id && n.world }, "with its caller")
  end

  def test_one_transformation_at_a_time
    forms = profs.values.flat_map { |p| Array(p["abilities"]) }.select { |a| a.dig("ad", "transform") }.first(2)
    assert_equal 2, forms.size
    c = strong(ad_char("Shifter", profs: %w[biological_manipulation body_enhancement]))
    forms.each do |f|
      @rpg.apply_modifier(c, target: "stat", stat: :strength, op: "add", value: 3, source: "technique:#{f['id']}")
      use!(c, f)
    end
    sources = c.stats.modifiers.map(&:source)
    refute_includes sources, "technique:#{forms[0]['id']}", "the first form ends"
    assert_includes sources, "technique:#{forms[1]['id']}"
  end

  def test_protection_and_discounts_last_their_time
    prot = tech_with("protect")
    trade = tech_with("discount")
    c = strong(ad_char("Trader", profs: %w[trading desert_survival]))
    use!(c, prot)
    refute_empty tech_mod.protection(@api, c)
    use!(c, trade)
    assert_operator tech_mod.discount(@api, c), :>, 0
    @t += [prot["ad"]["duration"], trade["ad"]["duration"]].max.to_f + 1
    assert_empty tech_mod.protection(@api, c)
    assert_equal 0.0, tech_mod.discount(@api, c)
  end
end
