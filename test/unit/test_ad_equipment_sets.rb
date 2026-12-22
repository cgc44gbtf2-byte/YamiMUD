# frozen_string_literal: true

require "test_helper"
require "ashen_dominion_support"

# (1.0.12) The equipment collection (data/equipment_sets.yml, lib/sets.rb):
# eighteen sets, their bonuses and full-set abilities, how each is had, and
# that nothing in them asks for a civilization.
class TestAdEquipmentSets < Minitest::Test
  include AshenDominionSupport

  DATA = YAML.safe_load_file(File.join(YamiMUD::ROOT, "content", "ashen_dominion", "data", "equipment_sets.yml"))
  CLASSIC = %w[bastion_warplate veilwalker meridian_fieldkit].freeze
  NEW = %w[iron_juggernaut ashsteel_duelist siegebreaker aetherweaver soulbinder ascendant_oracle ghost_circuit longshot nexus_engineer
           dune_reaper leviathan_carapace voidforged_regalia wasteland_sovereign phoenix_protocol relic_hunter].freeze
  STATS = %i[strength speed durability reflexes perception energy_control ability_output intelligence].freeze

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

  def plain(t) = ANSI.strip(t.to_s)
  def items = DATA["items"].values.reduce({}, :merge)

  # Strong enough and trained enough for any piece (requirements are real).
  def ready(c)
    STATS.each { |s| @rpg.set_base(c, s, 40) }
    %i[powered_armor_operation heavy_weapons swordsmanship energy_manipulation pistol_mastery sniper_mastery cybernetics engineering robotics]
      .each do |s|
        @rpg.learned_skill?(c, s.to_s) || @rpg.learn_skill(c, s.to_s, force: true)
        400.times { @rpg.skill_value(c, s.to_s).to_f >= 220 ? break : @rpg.award_skill_xp(c, s.to_s, 60) } # (as play raises it)
      end
    c
  end

  # Takes off whatever is worn first (the starting kit), unless keep.
  def wear(c, sid, n = nil, keep: false, only: nil)
    @g.worn_items(c).keys.each { |i| @g.unequip(c, i) } unless keep
    pieces = DATA.dig("sets", sid, "pieces")
    pieces = pieces.select { |p| only.include?(Array(p[0]).first) } if only
    pieces.first(n || pieces.size).map do |p|
      it = @world.spawn("ad_catalog:#{Array(p[0]).first}", into: c)
      @g.equip(c, it, force: true)
      it
    end
  end

  def effects(c) = @g.effects_for(c).map { |e| e["id"] }
  def hooks(stage) = @c.defs.hooks.dig(:formulas, stage)
  def ctx(att, tgt, profile = {}) = YamiMUD::Combat::Context.new(controller: att, combatant: att, target: tgt, profile: profile)

  def dealt(att, tgt, type: "slashing", profile: {})
    comps = [{ "type" => type, "category" => "physical", "raw" => 100.0, "pen" => 0.0 }]
    x = ctx(att, tgt, profile)
    hooks(:damage).reduce(comps) { |cs, h| h.call(cs, x, @api) }
  end

  def taken(att, tgt, raw = 100.0, type: "slashing")
    comps = [{ "type" => type, "category" => "physical", "raw" => raw, "final" => raw }]
    x = ctx(att, tgt)
    hooks(:mitigation).reduce(comps) { |cs, h| h.call(cs, x, @api) }.sum { |c| c["final"] }
  end

  def test_eighteen_sets_of_four_to_six_pieces_with_cumulative_bonuses
    ids = CLASSIC + NEW
    assert_equal 18, ids.size
    ids.each do |sid|
      s = @g.defs.set(sid)
      refute_nil s, sid
      assert_includes 4..6, s["pieces"].size, sid
      assert_equal "cumulative", s["mode"], sid
      assert_operator s["bonuses"].size, :>=, 2, "#{sid}: partial bonuses"
      s["pieces"].flat_map { |p| p["protos"] }.each { |r| refute_nil @world.prototype(r), "#{sid}: #{r}" }
    end
    NEW.each do |sid|
      s = @g.defs.set(sid)
      full = s["bonuses"][s["pieces"].size.to_s]
      assert(Array(full&.[]("effects")).any? { |e| e["id"].start_with?("ad_set_") }, "#{sid}: a full-set ability")
      refute_nil s["ascension"], "#{sid}: ascended bonuses"
    end
    # the three classic sets keep exactly what they gave
    assert_equal({ "2" => [["durability", 3]], "4" => [["strength", 3]] },
                 @g.defs.set("bastion_warplate")["bonuses"].transform_values { |b| b["mods"].map { |m| [m["stat"], m["value"]] } })
  end

  def test_requirements_are_statistics_and_proficiencies_never_a_civilization
    allowed = %w[stat skill all any]
    walk = lambda do |r|
      next [] unless r

      r.flat_map { |k, v| %w[all any].include?(k) ? v.flat_map { |x| walk.(x) } : ([k] - %w[min max of]) }
    end
    items.each do |id, it|
      keys = walk.(it.dig("gear", "requires"))
      assert_empty keys - allowed, "#{id}: #{keys.inspect}"
      refute it.dig("gear", "tags").to_a.any? { |t| ADLIB_CIVS.include?(t) }, "#{id} tagged with a civilization"
    end
    # a Meridian character wears the Iron Dominion's juggernaut plate
    vex = ready(ad_char("Vex", civ: "meridian_collective", profs: %w[pistol_mastery cybernetics]))
    wear(vex, "iron_juggernaut")
    assert @g.active_sets(vex).key?("iron_juggernaut")
    assert_includes effects(vex), "ad_set_unstoppable"
  end
  ADLIB_CIVS = %w[iron_dominion veiled_covenant meridian_collective].freeze

  def test_pieces_of_different_sets_mix_and_count_toward_panoply
    k = ready(ad_char("Kael"))
    wear(k, "iron_juggernaut", only: %w[juggernaut_helm juggernaut_greaves])
    wear(k, "ashsteel_duelist", only: %w[duelist_coat duelist_main_gauche], keep: true)
    wear(k, "dune_reaper", only: %w[reaper_mask reaper_claws], keep: true)
    act = @g.active_sets(k)
    %w[iron_juggernaut ashsteel_duelist dune_reaper].each { |s| assert_equal [2], act.dig(s, "thresholds"), s }
    assert_empty effects(k).grep(/\Aad_set_/), "no full-set ability from partial sets"
    res = @g.state(k).resonance || {}
    assert res.dig("ad_panoply", "active"), res.inspect
    assert_includes res.dig("ad_panoply", "thresholds"), "10"
  end

  def test_full_set_abilities_in_combat
    k = ready(ad_char("Kael"))
    foe = ready(ad_char("Foe", civ: "veiled_covenant", profs: %w[healing telekinesis]))
    base_taken = taken(foe, k)
    wear(k, "leviathan_carapace")
    assert_in_delta base_taken * 0.90, taken(foe, k), 0.01, "Abyssal Shell: 10% less"

    s = ready(ad_char("Sapper"))
    elite = @world.spawn("ad_catalog:drill_champion", into: @world.room("ad_kharn:drill_hall"))
    plain_hit = dealt(s, foe).first["raw"]
    plain_elite = dealt(s, elite).first["raw"] # (elites take less: data/balance.yml creature_ranks)
    wear(s, "siegebreaker")
    assert_in_delta plain_hit, dealt(s, foe).first["raw"], 0.01, "Breach: nothing extra against an ordinary foe"
    hit = dealt(s, elite).first
    assert_in_delta plain_elite * 1.20, hit["raw"], 0.01, "Breach against an elite"
    assert_in_delta 4.0, hit["pen"], 0.01

    w = ready(ad_char("Weaver", civ: "veiled_covenant", profs: %w[energy_manipulation healing]))
    wear(w, "aetherweaver")
    assert_in_delta 116.0, dealt(w, foe, type: "energy").first["raw"], 0.01
    assert_in_delta 100.0, dealt(w, foe, type: "slashing").first["raw"], 0.01, "only aether damage"

    v = ready(ad_char("Void"))
    wear(v, "voidforged_regalia")
    assert_in_delta 112.0, dealt(v, foe).first["raw"], 0.01
    assert_in_delta 110.0, taken(foe, v, type: "energy"), 0.01, "the void's price"

    ls = ready(ad_char("Scope", civ: "meridian_collective", profs: %w[sniper_mastery rifle_mastery]))
    wear(ls, "longshot")
    assert_in_delta 115.0, dealt(ls, foe, profile: { "class" => "sniper_rifle" }).first["raw"], 0.01
    assert_in_delta 100.0, dealt(ls, foe, profile: { "class" => "sword" }).first["raw"], 0.01
    crit = hooks(:crit).reduce(0.05) { |c, h| h.call(c, ctx(ls, foe, { "class" => "rifle" }), @api) }
    assert_in_delta 0.15, crit, 0.001
  end

  def test_reap_ghost_and_rebirth_are_conditional
    foe = ready(ad_char("Foe", civ: "veiled_covenant", profs: %w[healing telekinesis]))
    g = ready(ad_char("Ghost", civ: "meridian_collective", profs: %w[pistol_mastery hacking]))
    wear(g, "ghost_circuit")
    assert_in_delta 145.0, dealt(g, foe).first["raw"], 0.01, "an unhurt enemy"
    @rpg.consume(foe, :health, 1)
    assert_in_delta 100.0, dealt(g, foe).first["raw"], 0.01, "once hurt, no more"

    r = ready(ad_char("Reaper"))
    wear(r, "dune_reaper")
    assert_in_delta 100.0, dealt(r, foe).first["raw"], 0.01
    max = @rpg.resource_max(foe, :health)
    @rpg.consume(foe, :health, @rpg.resource_value(foe, :health) - (max * 0.2))
    assert_in_delta 130.0, dealt(r, foe).first["raw"], 0.01, "below 30%"

    ph = ready(ad_char("Phoenix"))
    wear(ph, "phoenix_protocol")
    hp = @rpg.resource_value(ph, :health)
    left = taken(foe, ph, hp * 3)
    assert_in_delta hp - 1, left, 0.01, "the killing blow leaves one"
    @rpg.consume(ph, :health, left)
    @engine.events.publish(:combat_damage_applied, outcome: Struct.new(:attacker).new(foe), target: ph, amount: left)
    assert_operator @rpg.resource_value(ph, :health), :>=, (@rpg.resource_max(ph, :health) * 0.35).floor
    assert_in_delta hp * 3, taken(foe, ph, hp * 3), 0.01, "then it cools down"
  end

  def test_an_ascended_set_strengthens_its_ability
    k = ready(ad_char("Kael"))
    pieces = wear(k, "leviathan_carapace")
    foe = ready(ad_char("Foe", civ: "veiled_covenant", profs: %w[healing telekinesis]))
    pieces.each { |it| @g.change_item(it) { |d| (d["enh"] ||= {})["refinement"] = 5; d["enh"]["ascension"] = 2 } }
    @g.refresh(k)
    assert_includes effects(k), "ad_set_shell_ascended"
    assert_in_delta 87.5, taken(foe, k), 0.01, "a quarter stronger: 12.5% less"
    assert_includes @g.active_sets(k).dig("leviathan_carapace", "ascension", "thresholds"), "paired"
  end

  def test_the_complete_set_shows
    k = ready(ad_char("Kael"))
    m = ad_char("Mira", civ: "veiled_covenant", profs: %w[healing telekinesis])
    room = @world.room("ad_wastes:old_highway")
    [k, m].each { |x| @world.place_character(x, room) }
    wear(k, "iron_juggernaut", 5)
    refute_match(/venting/, plain(act(m, "look")))
    wear(k, "iron_juggernaut")
    assert_match(/venting \S*\s*ash/, plain(act(m, "look")))
  end

  def test_merchants_ask_for_standing_piece_by_piece
    k = ad_char("Outsider", civ: "meridian_collective", profs: %w[pistol_mastery cybernetics])
    @world.place_character(k, @world.room("ad_kharn:rampart_walk"))
    @eco.issue(to: k, cur: "drams", amount: 50_000, source: "test", force: true)
    out = plain(act(k, "buy 1"))
    assert_match(/Trusted with the Iron Dominion/, out)
    assert_match(/Their quests raise it, whoever you are/, out)
    @engine.gameplay.factions.adjust(k, "iron_dominion", 60, reason: :test)
    out = plain(act(k, "buy 1"))
    assert(k.items.any? { |i| i.proto_id == "ad_catalog:juggernaut_helm" }, out)
    assert_match(/Citizen/, plain(act(k, "buy 3")), "the next tier waits")
  end

  def test_civilization_sets_have_every_route_and_universal_sets_every_kind_of_play
    shops = DATA["shops"].values.flat_map { |s| s["sells"] }
    rewards = DATA["quests"].values.flat_map { |q| Array(q.dig("rewards", "items")) }.map { |r| r.split(":").last }
    DATA["sets"].each do |sid, s|
      ids = s["pieces"].flat_map { |p| Array(p[0]) }
      next unless s["group"] == "civilization"

      ids.each { |i| assert_includes shops, i, "#{sid}: #{i} sold" }
      assert(ids.any? { |i| rewards.include?(i) }, "#{sid}: a faction quest reward")
      assert(ids.all? { |i| items.dig(i, "recipe", "region") }, "#{sid}: crafted in its region")
      assert(s["pieces"].all? { |p| DATA["standing"].key?(p[2]) }, "#{sid}: standing for each piece")
    end
    cre = YAML.safe_load_file(File.join(AD_DATA, "creatures.yml"))
    enc = YAML.safe_load_file(File.join(AD_DATA, "encounters.yml"))
    ranks = cre["creatures"].merge(enc["creatures"]).each_with_object(Hash.new { |h, k| h[k] = [] }) { |(_, c), h| h[c["loot"]] << (c["rank"] || "normal") }
    by = Hash.new { |h, k| h[k] = [] }
    DATA["loot"].each { |t, es| es.each { |e| by[e["set"]] |= ranks[t] if e["set"] } }
    assert_includes by["dune_reaper"], "elite"
    assert_includes by["voidforged_regalia"], "boss"
    assert_includes by["leviathan_carapace"], "world_boss"
    assert(items.slice(*%w[phoenix_visor phoenix_harness phoenix_core]).values.all? { |i| i["recipe"] }, "Phoenix Protocol: crafted")
    assert(%w[sovereign_boots sovereign_crown sovereign_standard].all? { |i| rewards.include?(i) }, "Wasteland Sovereign: the campaign")
    assert_equal 10, DATA.dig("relic_sites", "rooms").size, "Relic Hunter: exploration"
    # every loot addition resolves
    %w[waste_spoils leviathan_hoard storm_hoard].each do |t|
      drops = 20.times.flat_map { |n| @g.roll_loot("ad_#{t}", seed: n) }.map(&:proto)
      refute_empty drops & DATA["items"].values.reduce({}, :merge).keys.map { |i| "ad_catalog:#{i}" }, t
    end
    20.times { |n| assert(@g.roll_loot("ad_leviathan_hoard", seed: n).any? { |d| d.proto.start_with?("ad_catalog:leviathan_") }) }
  end

  def test_regional_recipes_are_made_only_in_their_capital
    k = ad_char("Smith")
    r = @g.defs.recipe("ad_juggernaut_helm")
    @world.place_character(k, @world.room("ad_meridian:fabrication_halls"))
    refute YamiMUD::Gear::Conditions.met?(@engine, k, r["environment"])
    @world.place_character(k, @world.room("ad_kharn:forge_ward"))
    assert YamiMUD::Gear::Conditions.met?(@engine, k, r["environment"])
    assert_nil @g.defs.recipe("ad_reaper_mask")["environment"], "universal recipes: any workshop"
  end

  def test_relic_sites_are_surveyed_by_exploring
    k = ad_char("Explorer")
    ciphers = -> { k.items.select { |i| i.proto_id == "ad_catalog:relic_cipher" }.sum { |i| YamiMUD::Gear::ItemData.qty(i) } }
    @world.place_character(k, @world.room("ad_ruins:observatory_dome"))
    @engine.events.publish(:actor_entered, actor: k, room: k.room)
    assert_equal 2, ciphers.()
    @engine.events.publish(:actor_entered, actor: k, room: k.room)
    assert_equal 2, ciphers.(), "not again until it has had time"
    k["ad"] = ad_state(k).merge("relic_surveys" => { k.room.id => Time.now.to_i - (21 * 3600) })
    @engine.events.publish(:actor_entered, actor: k, room: k.room)
    assert_equal 3, ciphers.()
  end

  def test_the_collection_and_inspection_name_things_in_words
    k = ad_char("Kael")
    all = plain(act(k, "gearsets"))
    (CLASSIC + NEW).each { |sid| assert_includes all, @g.defs.set(sid).name }
    one = plain(act(k, "gearsets leviathan"))
    assert_match(/dropped by the world boss/, one)
    assert_match(/Abyssal Shell/, one)
    sov = plain(act(k, "gearsets sovereign"))
    assert_match(/reward of the quest "The Sovereign's Crown"/, sov)
    [all, one, sov, plain(act(k, "gearsets ghost"))].each do |t|
      refute_match(/ad_catalog|ad_set|\b[a-z]+_[a-z_]+\b/, t)
    end
    helm = @world.spawn("ad_catalog:juggernaut_helm", into: k)
    card = plain(act(k, "inspect #{helm.keywords.first}"))
    assert_match(/Iron Juggernaut set/, card)
    assert_match(/6 pieces\s+Unstoppable/, card)
    sets = plain(act(k, "sets iron juggernaut"))
    assert_match(/a quarter\s+stronger/, sets)
  end

  def test_set_quests_reach_the_world
    q = @engine.gameplay.quests
    %w[ad_kharn:iron_weight_of_the_line ad_hollowmere:covenant_oracles_ascent ad_meridian:meridian_ghost_run
       ad_frontier:sovereign_last_banner ad_frontier:relic_first_survey].each { |id| refute_nil q.get(id), id }
    assert(@world.room("ad_kharn:rampart_walk").npcs.any? { |n| n.proto_id == "ad_kharn:panoply_warden" })
  end

  # -- (1.0.12 review) ---------------------------------------------------------------------------------------

  # The banner reaches a party ally who wears no set at all, against a
  # target that wears none either; not someone outside the party.
  def test_sovereigns_banner_reaches_allies_who_wear_no_set
    room = @world.room("ad_wastes:old_highway")
    lord = ready(ad_char("Lord"))
    ally = ad_char("Ally")
    stranger = ad_char("Stranger")
    foe = ad_char("Foe", civ: "veiled_covenant", profs: %w[healing telekinesis])
    [lord, ally, stranger, foe].each { |x| @world.place_character(x, room) }
    wear(lord, "wasteland_sovereign")
    assert_includes effects(lord), "ad_set_banner"
    party = @engine.parties.create(lord)
    @engine.parties.join!(party, ally, via: "test")
    assert_empty effects(ally).grep(/ad_set_/)
    assert_empty effects(foe).grep(/ad_set_/)
    assert_in_delta 108.0, dealt(ally, foe).first["raw"], 0.01, "an ally with no set"
    assert_in_delta 100.0, dealt(stranger, foe).first["raw"], 0.01, "not outside the party"
    assert_in_delta 95.0, taken(foe, ally), 0.01
    assert_in_delta 100.0, taken(foe, stranger), 0.01
  end

  # Rebirth's and Foresight's cooldowns are saved with the character: the
  # character is saved, the server shut down and started again on the same
  # files, the character loaded, and the cooldowns still hold.
  def test_rebirth_and_foresight_cooldowns_survive_a_restart
    foe = ready(ad_char("Foe", civ: "veiled_covenant", profs: %w[healing telekinesis]))
    ph = ready(ad_char("Phoenix"))
    wear(ph, "phoenix_protocol")
    hp = @rpg.resource_value(ph, :health)
    left = taken(foe, ph, hp * 3)
    assert_in_delta hp - 1, left, 0.01
    @rpg.consume(ph, :health, left)
    @engine.events.publish(:combat_damage_applied, outcome: Struct.new(:attacker).new(foe), target: ph, amount: left)
    assert_in_delta Time.now.to_f + 600, ad_state(ph).dig("set_cooldowns", "rebirth").to_f, 5
    o = ready(ad_char("Oracle", civ: "veiled_covenant", profs: %w[healing telekinesis]))
    wear(o, "ascendant_oracle")
    max = @rpg.resource_max(o, :health)
    @rpg.consume(o, :health, @rpg.resource_value(o, :health) - (max * 0.2))
    @engine.events.publish(:combat_damage_applied, outcome: Struct.new(:attacker).new(foe), target: o, amount: 1)
    assert_operator @rpg.resource_value(o, :health), :>, max * 0.4, "Foresight mends"
    [ph, o].each { |c| @engine.save_character(c) }

    # a real restart: a new engine on the same files
    @engine.shutdown!
    ad_boot
    ph = ready(ad_load("Phoenix"))
    o = ready(ad_load("Oracle"))
    foe = ready(ad_char("Foe2", civ: "veiled_covenant", profs: %w[healing telekinesis]))
    assert_includes effects(ph), "ad_set_rebirth", "the set came back worn"
    assert_includes effects(o), "ad_set_foresight"
    hp = @rpg.resource_value(ph, :health)
    assert_in_delta hp * 3, taken(foe, ph, hp * 3), 0.01, "Rebirth still cooling down after the restart"
    omax = @rpg.resource_max(o, :health)
    @rpg.consume(o, :health, @rpg.resource_value(o, :health) - (omax * 0.2))
    @engine.events.publish(:combat_damage_applied, outcome: Struct.new(:attacker).new(foe), target: o, amount: 1)
    assert_operator @rpg.resource_value(o, :health), :<, omax * 0.25, "Foresight still cooling down after the restart"
    # and ready once the time has passed
    ph["ad"] = ad_state(ph).merge("set_cooldowns" => { "rebirth" => Time.now.to_f - 1 })
    assert_in_delta hp - 1, taken(foe, ph, hp * 3), 0.01
  end

  # At 1 health (or less) Rebirth turns the whole blow aside and mends.
  def test_rebirth_works_at_one_health
    foe = ready(ad_char("Foe", civ: "veiled_covenant", profs: %w[healing telekinesis]))
    ph = ready(ad_char("Phoenix"))
    wear(ph, "phoenix_protocol")
    @rpg.consume(ph, :health, @rpg.resource_value(ph, :health) - 1)
    assert_in_delta 1.0, @rpg.resource_value(ph, :health), 0.01
    assert_in_delta 0.0, taken(foe, ph, 500), 0.01, "the lethal blow does nothing"
    assert_operator @rpg.resource_value(ph, :health), :>=, (@rpg.resource_max(ph, :health) * 0.35).floor, "and the core mends at once"
    assert_operator ad_state(ph).dig("set_cooldowns", "rebirth").to_f, :>, Time.now.to_f + 590
  end

  # Panoply counts set pieces only: refined gear outside the sets adds
  # nothing, and the earlier three sets' unchanged pieces count.
  def test_panoply_counts_set_pieces_only
    k = ready(ad_char("Kael"))
    @g.worn_items(k).keys.each { |i| @g.unequip(k, i) }
    %w[sand_goggles pilot_harness].each do |id|
      it = @world.spawn("ad_catalog:#{id}", into: k)
      @g.change_item(it) { |d| (d["enh"] ||= {})["refinement"] = 10 }
      @g.equip(k, it, force: true)
    end
    @g.refresh(k)
    assert_equal 0.0, (@g.state(k).resonance || {}).dig("ad_panoply", "points").to_f, "refined gear outside the sets adds nothing"
    classic = %w[ashsteel_longsword kite_barrier dominion_plate].map do |id|
      it = @world.spawn("ad_catalog:#{id}", into: k)
      @g.equip(k, it, force: true)
      it
    end
    refute(classic.any? { |i| @g.view(i).tags.include?("ad_set_piece") }, "the earlier sets' items are unchanged")
    @g.refresh(k)
    res = @g.state(k).resonance["ad_panoply"]
    assert res["active"], res.inspect
    assert_in_delta 6.0, res["points"].to_f, 0.01, "three original set pieces, two points each; the refined others nothing"
  end

  # Soul Tether heals by health actually lost: overkill on a weakened
  # enemy is not drunk back.
  def test_soul_tether_heals_by_health_actually_lost
    s = ready(ad_char("Binder", civ: "veiled_covenant", profs: %w[energy_manipulation healing]))
    wear(s, "soulbinder")
    foe = ready(ad_char("Foe", civ: "meridian_collective", profs: %w[pistol_mastery hacking]))
    @rpg.consume(s, :health, 60)
    @rpg.consume(foe, :health, @rpg.resource_value(foe, :health) - 10)
    blow = 300.0
    final = taken(s, foe, blow) # (notes the target's health before the blow)
    @rpg.consume(foe, :health, final, partial: true)
    before = @rpg.resource_value(s, :health)
    @engine.events.publish(:combat_damage_applied, outcome: Struct.new(:attacker).new(s), target: foe, amount: final)
    assert_in_delta 1.0, @rpg.resource_value(s, :health) - before, 0.01, "10% of the 10 it had, not of #{final.round}"
  end

  # Riposte answers a full parry or dodge, not a block or a partial defence.
  def test_riposte_answers_only_a_parry_or_a_dodge
    d = ready(ad_char("Duelist"))
    wear(d, "ashsteel_duelist")
    foe = ready(ad_char("Foe", civ: "veiled_covenant", profs: %w[healing telekinesis]))
    out = ->(kind) { YamiMUD::Combat::Resolution::Outcome.new(attacker: foe, defender: d, defense: kind) }
    { %w[block blocked] => false, %w[parry partial] => false, %w[dodge partial] => false,
      %w[parry parried] => true, %w[dodge dodged] => true }.each do |(kind, result), ready|
      @engine.events.publish(:combat_defense_succeeded, outcome: out.(kind), result: result)
      assert_in_delta(ready ? 140.0 : 100.0, dealt(d, foe).first["raw"], 0.01, "#{kind} -> #{result}")
    end
  end
end
