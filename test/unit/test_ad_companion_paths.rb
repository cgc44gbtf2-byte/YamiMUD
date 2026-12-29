# frozen_string_literal: true

require "test_helper"
require "ashen_dominion_support"

# (1.0.13) Evolution paths (data/companion_paths.yml) and companion
# proficiencies (data/companion_proficiencies.yml), lib/companion_paths.rb:
# two ways to evolve, each a trade-off with its own look, passive,
# proficiency, modes and ultimate; and the companion's own proficiencies,
# practised by use, improving its own techniques.
class TestAdCompanionPaths < Minitest::Test
  include AshenDominionSupport

  PATHS = YAML.safe_load_file(File.join(YamiMUD::ROOT, "content", "ashen_dominion", "data", "companion_paths.yml"))
  PROFS = YAML.safe_load_file(File.join(YamiMUD::ROOT, "content", "ashen_dominion", "data", "companion_proficiencies.yml"))
  STATS = %w[strength durability speed reflexes perception intelligence ability_output energy_control].freeze

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
    ad_boot
    advance(1) # (the pack's hooks take the api from its one-second timer, as on a running server)
  end

  def teardown
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    super
  end

  def cs = @engine.companions
  def ev(name) = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval(name)
  def prof = ev("ADCompProf")
  def tech = ev("ADCompTech")
  def known(comp) = Array(cs.send(:cd, comp)["ab"])
  def plain(t) = YamiMUD::ANSI.strip(t.to_s)

  def all_companions
    civ = ad_data("companions").values.reduce({}, :merge)
    civ.merge(ad_data("companions_frontier")).merge(ad_data("encounters")["companions"])
  end

  def owner_with(cid, name = "Owner")
    civ = ad_data("companions").find { |_, list| list.key?(cid) }&.first
    c = ad_char(name, civ: civ || "iron_dominion", companion: civ ? cid : nil)
    comp = cs.companions_of(c).first
    comp = cs.grant!(c, "ad_#{cid}", source: "test") unless comp && cs.send(:cd, comp)["t"] == "ad_#{cid}"
    @world.move_actor(comp, c.room, silent: true) unless comp.room.equal?(c.room)
    [c, comp]
  end

  def ready(comp)
    d = cs.send(:cd, comp)
    d["lvl"] = 12
    d["bd"] = 60.0
    cs.auto_learn(comp)
  end

  # -- the data ------------------------------------------------------------------------------------------

  def test_every_companion_has_a_path_and_a_path_is_a_trade_off
    comps = all_companions
    assert_equal comps.keys.sort, PATHS["companions"].keys.sort
    used = PATHS["companions"].values.map { |c| c.dig("path", "path") }
    assert_equal PATHS["paths"].keys.sort, used.uniq.sort, "every path is someone's"
    names = []
    comps.each do |cid, c|
      own = cs.defs.template("ad_#{cid}_evolved")
      pc = PATHS["companions"][cid]
      path = cs.defs.template("ad_#{cid}_evolved_#{pc.dig('path', 'path')}")
      refute_nil path, cid
      own_stats = c["stats"].merge(c.dig("evolves", "stats"))
      path_stats = path["stats"].transform_keys(&:to_s)
      assert_equal own_stats.values.sum, STATS.sum { |s| path_stats[s].to_i }, "#{cid}: the same overall strength, shaped differently"
      refute_equal own_stats.slice(*STATS), path_stats.slice(*STATS), "#{cid}: but not the same"
      # nothing is taken below 4 (what was already lower stays as it was)
      STATS.each { |s| assert_operator path_stats[s].to_i, :>=, [own_stats[s].to_i, 4].min, "#{cid} #{s}" }
      refute_equal own["proto"], path["proto"], "#{cid}: each form its own look"
      [own["proto"], path["proto"], "ad_catalog:companion_#{cid}"].each { |pr| refute_nil @world.prototype(pr), pr }
      names << pc.dig("path", "to").downcase << pc.dig("path", "ultimate", 0).downcase
    end
    assert_equal names.size, names.uniq.size, "every form and ultimate its own name"
    PATHS["passives"].each_key do |id|
      a = cs.defs.ability(id)
      refute_nil a, id
      assert_equal 0, a["slots"].to_i, "a passive takes no slot"
      assert_nil a["learn"], "only by its path"
    end
  end

  # -- choosing ------------------------------------------------------------------------------------------

  def test_evolving_offers_both_in_words_and_asks_which
    c, comp = owner_with("bulwark_hound")
    ready(comp)
    out = plain(act(c, "companion evolve hound"))
    assert_match(/Bastion Hound — ready/, out)
    assert_match(/Ash Courser — ready/, out)
    assert_match(/Skirmisher: faster/, out, "the trade-off in words")
    assert_match(/Choose one/, out)
    refute_match(/ad_|_evolution|_evolved/, out, "never an id")
  end

  # Evolving is for good: a form it can't take is refused, never swapped
  # for the first one.
  def test_a_mistyped_form_is_refused
    c, comp = owner_with("bulwark_hound")
    ready(comp)
    out = plain(act(c, "companion evolve hound ash corser"))
    assert_match(/can't become that\. It could become: Bastion Hound, Ash Courser/, out)
    assert_equal "ad_bulwark_hound", cs.send(:cd, comp)["t"], "unchanged"
    assert_match(/evolves into Ash Courser/, plain(act(c, "companion evolve hound ash courser")))
  end

  # A companion that evolved before its form had a look of its own takes it
  # on at its owner's next login, unless renamed.
  def test_older_evolved_companions_take_on_their_look
    c, comp = owner_with("bulwark_hound")
    ready(comp)
    cs.evolve!(c, comp, "bastion")
    comp.proto_id = "ad_catalog:companion_bulwark_hound" # (as a 1.0.12 save)
    comp.name = "a bulwark hound"
    passives = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADCompanionPassives")
    passives.settle!(@api, comp)
    assert_equal "ad_catalog:cf_bulwark_hound_evolved", comp.proto_id
    assert_equal "a bastion hound", comp.name
    d, named = owner_with("bulwark_hound", "Namer")
    ready(named)
    cs.evolve!(d, named, "bastion")
    cs.send(:cd, named)["nm"] = "Biter"
    named.name = "Biter"
    named.proto_id = "ad_catalog:companion_bulwark_hound"
    passives.settle!(@api, named)
    assert_equal "Biter", named.name, "a name its owner gave it stays"
  end

  def test_a_path_form_has_its_own_look_passive_ultimate_and_modes
    c, comp = owner_with("bulwark_hound")
    ready(comp)
    cs.evolve!(c, comp, "courser")
    assert_equal "ad_bulwark_hound_evolved_skirmisher", cs.send(:cd, comp)["t"]
    assert_equal "an ash courser", comp.name, "its own look"
    assert_match(/rangy hound/, comp.description)
    assert_includes known(comp), "ad_cp_path_skirmisher"
    assert_includes known(comp), "ad_ct_bulwark_hound_path_ultimate"
    refute_includes known(comp), "ad_ct_bulwark_hound_ultimate", "not its own form's ultimate"
    own_evo = ad_data("companion_passives").dig("companions", "bulwark_hound", 1)
    refute_includes known(comp), own_evo, "nor its own form's passive"
    assert_includes cs.modes_for(comp), "scout", "the path's modes"
    # its own form, the other way
    d, other = owner_with("bulwark_hound", "Other")
    ready(other)
    cs.evolve!(d, other, "bastion")
    assert_equal "a bastion hound", other.name
    assert_includes known(other), "ad_ct_bulwark_hound_ultimate"
    assert_includes known(other), own_evo
    # the trade-off, in its statistics
    assert_operator @rpg.value(comp, "speed"), :>, @rpg.value(other, "speed")
    assert_operator @rpg.value(comp, "durability"), :<, @rpg.value(other, "durability")
  end

  def test_tactics_shows_the_path_ultimate_and_proficiencies_in_words
    c, comp = owner_with("echo_wisp")
    out = plain(act(c, "tactics"))
    assert_match(/Its proficiencies/, out)
    assert_match(/Aether Manipulation\s+Novice/, out)
    assert_match(/Regeneration\s+Novice/, out)
    refute_match(/Dreamcraft/, out, "a healer's second comes with evolving its own way")
    ready(comp)
    cs.evolve!(c, comp, "bellwarden")
    out = plain(act(c, "tactics"))
    assert_match(/Tolling Ward/, out, "its path's ultimate")
    assert_match(/Aegis\s+Novice/, out, "its path's proficiency")
    refute_match(/Dreamcraft/, out)
    refute_match(/ad_|_path|_evolved/, out)
  end

  # -- proficiencies -------------------------------------------------------------------------------------

  def test_access_by_category_role_and_form
    c, comp = owner_with("bulwark_hound")
    assert_equal %w[natural_weapons evasion hunting], prof.access(@api, comp)
    ready(comp)
    cs.evolve!(c, comp, "bastion")
    assert_equal %w[natural_weapons evasion hunting regeneration], prof.access(@api, comp), "its own way: the other one"
    _, drone = owner_with("porter_mech", "Medic")
    assert_equal %w[ballistics shield_generation repair_systems], prof.access(@api, drone)
    _, moth = owner_with("veilmoth", "Dreamer")
    assert_equal "aether_manipulation", prof.access(@api, moth).first
  end

  # The spec's own examples, each practised by companions built for it.
  def test_proficiencies_reflect_what_a_companion_is
    names = PROFS["proficiencies"].values.map { |p| p["name"] }
    ["Natural Weapons", "Hunting", "Tracking", "Evasion", "Venom Control", "Regeneration", "Aether Manipulation",
     "Target Acquisition", "Ballistics", "Electronic Warfare", "Reconnaissance", "Shield Generation", "Repair Systems",
     "Systems Overclocking"].each { |n| assert_includes names, n }
    assert_equal names.size, names.uniq.size
    machine = %w[target_acquisition ballistics electronic_warfare reconnaissance shield_generation repair_systems systems_overclocking]
    living = %w[natural_weapons hunting tracking evasion venom_control regeneration aether_manipulation dreamcraft onslaught]
    all_companions.each do |cid, c|
      path = PATHS["companions"][cid].dig("path", "path")
      mine = prof.own(cid, c).values + [prof.path_prof(path, c["category"])]
      assert_empty mine & (c["category"] == "construct" ? living : machine), "#{cid}: only what its body can do"
    end
    assert_equal "venom_control", prof.own("mire_strider", all_companions["mire_strider"])["trick"]
    assert_equal "tracking", prof.own("splice_hound", all_companions["splice_hound"])["trick"]
    assert_equal "systems_overclocking", prof.path_prof("vanguard", "construct")
  end

  def test_practice_marks_the_companion_for_saving
    _, comp = owner_with("bulwark_hound")
    seen = []
    world = @world
    orig = world.method(:mark_dirty)
    world.define_singleton_method(:mark_dirty) { |e| seen << e; orig.call(e) }
    prof.practise!(@api, comp, tech::TECH["ad_ct_bulwark_hound_strike"])
    assert_includes seen, comp
  ensure
    world&.singleton_class&.send(:remove_method, :mark_dirty)
  end

  def test_practice_by_use_raises_ranks_and_improves_its_techniques
    c, comp = owner_with("bulwark_hound")
    ready(comp)
    strike = tech::TECH["ad_ct_bulwark_hound_strike"].merge("id" => "ad_ct_bulwark_hound_strike")
    assert_in_delta 1.0, prof.damage_mult(@api, comp, strike), 0.001, "a Novice: as it was"
    # each use counts once, in each proficiency covering it
    room = @world.room("ad_wastes:old_highway")
    room.npcs.each { |n| @world.destroy(n) }
    @world.move_actor(c, room, silent: true)
    @world.move_actor(comp, room, silent: true)
    foe = @world.spawn("ad_catalog:sand_jackal", into: room)
    @rpg.ensure_stats(foe)
    @c.engage(comp, foe)
    @c.act(comp, "ad_ct_bulwark_hound_strike", target: foe)
    20.times { advance(0.25); @c.run_timeline(@t) } # (1.0.35: its use and its recovery)
    assert_equal 1, prof.xp_of(@api, comp)["natural_weapons"].to_i, "one use, one practice"
    assert_nil prof.xp_of(@api, comp)["evasion"], "only what covers it"
    c.heard.clear
    prof.xp_of(@api, comp)["natural_weapons"] = 19
    prof.practise!(@api, comp, strike)
    assert(c.heard.any? { |l| l.include?("is now Practised in Natural Weapons") }, "its owner hears of it")
    prof.xp_of(@api, comp)["natural_weapons"] = 300
    assert_in_delta 1.16, prof.damage_mult(@api, comp, strike), 0.001, "a Master: four ranks above Novice"
    # the owner's own skill changes nothing
    @api.rpg.apply_modifier(c, target: "stat", stat: "strength", op: "add", value: 50, source: "test", category: "companion", persistence: "transient")
    assert_in_delta 1.16, prof.damage_mult(@api, comp, strike), 0.001
  end

  def test_ranks_shorten_cooldowns_and_give_stamina_back
    c, comp = owner_with("bulwark_hound")
    ready(comp)
    cs.evolve!(c, comp, "courser") # (a skirmisher: fleetness)
    defend = "ad_ct_bulwark_hound_defend"
    d = @c.action_def(defend)
    @c.act(comp, defend)
    play(3)
    plain_cd = @c.cooldown_left(comp, d)
    xp = prof.xp_of(@api, comp)
    xp["evasion"] = 300
    xp["fleetness"] = 300
    play(30) # (its cooldown)
    @rpg.set_resource(comp, :stamina, 50)
    @c.act(comp, defend)
    play(3)
    assert_operator @c.cooldown_left(comp, d), :<, plain_cd - 2, "a Master of Evasion is ready sooner"
    cost = d["costs"]["stamina"].to_f
    assert_operator @rpg.resource_value(comp, :stamina), :>, 50 - cost + 1, "and a Fleetness master pays less"
  end

  def test_mending_heals_more_and_control_lasts_longer
    _, wisp = owner_with("echo_wisp")
    support = tech::TECH["ad_ct_echo_wisp_support"].merge("id" => "ad_ct_echo_wisp_support")
    prof.xp_of(@api, wisp)["regeneration"] = 140 # (Expert)
    assert_in_delta 1.15, prof.heal_mult(@api, wisp, support), 0.001
    _, fox = owner_with("seer_fox", "Fox")
    sig = tech::TECH["ad_ct_seer_fox_signature"].merge("id" => "ad_ct_seer_fox_signature")
    prof.xp_of(@api, fox)["dreamcraft"] = 300
    assert_in_delta 1.0, prof.control(@api, fox, sig), 0.001, "a second longer, at Master"
  end

  # -- keeping it --------------------------------------------------------------------------------------

  def test_proficiencies_and_forms_are_saved_and_older_path_forms_catch_up
    c, comp = owner_with("glowwing")
    ready(comp)
    cs.evolve!(c, comp, "lanternwing")
    prof.xp_of(@api, comp)["dreamcraft"] = 61
    d = cs.send(:cd, comp)
    d["ab"] -= %w[ad_cp_path_warden ad_ct_glowwing_path_ultimate] # (as if it had missed them)
    passives = ev("ADCompanionPassives")
    2.times { passives.settle!(@api, comp) }
    assert_includes known(comp), "ad_cp_path_warden"
    assert_includes known(comp), "ad_ct_glowwing_path_ultimate"
    assert_equal known(comp).size, known(comp).uniq.size
    ad_restart
    advance(1)
    c2 = ad_load("Owner")
    comp2 = cs.companions_of(c2).find { |x| cs.send(:cd, x)["t"].to_s.include?("glowwing") }
    refute_nil comp2
    assert_equal "ad_glowwing_evolved_warden", cs.send(:cd, comp2)["t"]
    assert_equal 61, prof.xp_of(@api, comp2)["dreamcraft"], "practice is kept"
    assert_equal "Adept", prof.rank_name(prof.rank(@api, comp2, "dreamcraft"))
  end

  def play(secs)
    stop = @t + secs
    while @t < stop
      advance(0.25)
      @c.run_timeline(@t)
    end
  end
end
