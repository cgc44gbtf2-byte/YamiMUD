# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../ashen_dominion_support"
require_relative "../../contrib/ashen_dominion/build_world"

# Ashen Dominion (docs/games/ASHEN_DOMINION.md): the game built as a content
# pack on the engine. World, creation, proficiencies, passives, abilities,
# heirlooms, companions, survival, combat, economy, extraction, territory,
# construction, achievements, persistence.
class TestAshenDominion < Minitest::Test
  include AshenDominionSupport

  # (1.0.9: 200 authored rooms in nine areas; ORIGINAL is the 1.0.6 world)
  AREAS = { "ad_kharn" => 25, "ad_hollowmere" => 25, "ad_meridian" => 25, "ad_wastes" => 30, "ad_fields" => 20, "ad_ruins" => 20,
            "ad_contested" => 15, "ad_caverns" => 20, "ad_frontier" => 20 }.freeze
  ORIGINAL = { "ad_kharn" => 15, "ad_hollowmere" => 15, "ad_meridian" => 15, "ad_wastes" => 10, "ad_fields" => 8, "ad_ruins" => 6,
               "ad_contested" => 6 }.freeze
  CAPITALS = %w[ad_kharn ad_hollowmere ad_meridian].freeze

  def ad_rooms = @world.rooms.select { |r| AREAS.key?(r.id.split(":").first) }

  # Steps between every room and the nearest capital room (all exits,
  # hidden ones too).
  def distances
    dist = {}
    queue = ad_rooms.select { |r| CAPITALS.include?(r.id.split(":").first) }
    queue.each { |r| dist[r.id] = 0 }
    until queue.empty?
      r = queue.shift
      r.exits.each_value do |e|
        to = @world.room(e.to) or next
        next if dist.key?(to.id)

        dist[to.id] = dist[r.id] + 1
        queue << to
      end
    end
    dist
  end

  # -- the world ------------------------------------------------------------------------------------------

  def test_the_world_is_200_rooms_in_nine_areas_all_reachable_with_every_exit_two_way
    ad_boot
    rooms = ad_rooms
    assert_equal 200, rooms.size
    AREAS.each { |area, n| assert_equal n, rooms.count { |r| r.id.start_with?("#{area}:") }, area }
    opposite = AshenWorld::OPPOSITE
    rooms.each do |r|
      refute_empty r.exits.values, "#{r.id} has no exits"
      r.exits.each_value do |e|
        to = @world.room(e.to)
        assert to, "#{r.id} #{e.direction} leads to a missing room #{e.to}"
        back = to.exits[opposite[e.direction]]
        assert back && back.to == r.id, "#{r.id} #{e.direction} -> #{e.to} has no way back"
      end
    end
    d = distances
    assert_equal 200, d.size, "every room reachable from a capital: missing #{(rooms.map(&:id) - d.keys).join(', ')}"
    # the original 75 rooms keep their identifiers (world.yml is unchanged)
    original = YAML.safe_load_file(File.join(AshenWorld::DATA, "world.yml"))["areas"]
    assert_equal ORIGINAL, original.transform_values { |a| a["rooms"].size }
    original.each { |area, a| a["rooms"].each_key { |k| assert @world.room("#{area}:#{k}"), "#{area}:#{k} kept" } }
    # the new areas connect: Concord at the crossroads, the caverns from the
    # waste and the fields
    { "ad_wastes:crossroads" => "ad_frontier:frontier_gate", "ad_wastes:sinkhole_rim" => "ad_caverns:sinkhole_floor",
      "ad_fields:deep_vein" => "ad_caverns:shaft_landing" }.each do |a, b|
      assert(@world.room(a).exits.values.any? { |e| e.to == b }, "#{a} connects to #{b}")
    end
    # the homestead rows' directions stay free of authored exits
    ad_data("settlements")["trailheads"].values.flatten.each do |th|
      refute @world.room(th["room"]).exits.key?(th["direction"]), "#{th['room']} #{th['direction']} is the homestead row's"
    end
    # the capitals connect to the waste, and the waste to every outer area
    { "ad_kharn:gate" => "ad_wastes:caravan_way", "ad_hollowmere:veilgate_descent" => "ad_wastes:windbreak_canyon",
      "ad_meridian:transit_gate" => "ad_wastes:glassfields", "ad_fields:drillers_camp" => "ad_wastes:sunscar_ridge",
      "ad_ruins:shattered_causeway" => "ad_wastes:sunscar_ridge", "ad_contested:redline_outpost" => "ad_wastes:shardwind_basin",
      "ad_contested:cinder_pass" => "ad_fields:scrappers_graveyard" }.each do |a, b|
      assert(@world.room(a).exits.values.any? { |e| e.to == b }, "#{a} connects to #{b}")
    end
    # one hidden discovery: the way into the heart vault
    assert(@world.room("ad_ruins:wardens_gate").exits.values.find { |e| e.to == "ad_ruins:heart_vault" }.hidden?)
  end

  def test_capitals_are_protected_and_danger_rises_with_distance
    ad_boot
    CAPITALS.each do |a|
      assert_includes @world.areas[a].flags, "nopvp", a
      rooms = ad_rooms.select { |r| r.id.start_with?("#{a}:") }
      unsafe = rooms.reject { |r| r.flag?("safe") }.map(&:id)
      assert_operator unsafe.size, :<=, 1, "only a training hall may allow fighting (against posts): #{unsafe}"
      rooms.each { |r| assert_equal 0, r.props["danger"].to_i, r.id }
      assert(rooms.any? { |r| r.props["ad_home"] }, "#{a} has a home to wake in")
      assert(rooms.any? { |r| r.props["water_source"] }, "#{a} has water")
    end
    # (1.0.9) Concord Crossing is as protected as a capital
    assert_includes @world.areas["ad_frontier"].flags, "nopvp"
    ad_rooms.select { |r| r.id.start_with?("ad_frontier:") }.each { |r| assert r.flag?("safe"), r.id }
    d = distances
    # havens (safe rooms: the Concord, shelters, camps) stand apart from the gradient
    by_danger = ad_rooms.reject { |r| CAPITALS.include?(r.id.split(":").first) || r.flag?("safe") }.group_by { |r| r.props["danger"].to_i }
    means = by_danger.transform_values { |rs| rs.sum { |r| d[r.id] }.to_f / rs.size }
    means.keys.sort.each_cons(2) { |lo, hi| assert_operator means[hi], :>=, means[lo], "danger #{hi} is no nearer than danger #{lo}" }
    assert_equal [5], by_danger.keys.select { |k| k >= 5 }
    # what lives in the room matches its danger: bosses only far out
    bosses = @world.enum_for(:each_prototype).select { |p| p.id.start_with?("ad_catalog:") && p["props"]&.[]("boss") }
    # (1.0.6: three bosses and Ashmaw; 1.0.9: four regional bosses and the
    # Starfall Dreadnought; 1.0.10: sixteen regional and four world bosses)
    assert_equal 29, bosses.size
    @world.areas.each_value do |area|
      area.resets.each do |rs|
        next unless rs["type"] == "npc" && bosses.any? { |b| b.id == rs["proto"] }

        assert_operator @world.room(rs["room"]).props["danger"].to_i, :>=, 4, "#{rs['proto']} in #{rs['room']}"
      end
    end
  end

  def test_the_generated_world_files_match_the_data
    assert_empty AshenWorld.run(check: true), "run contrib/ashen_dominion/build_world.rb"
    built = AshenWorld.build
    assert_equal (AREAS.keys + %w[ad_catalog ad_dugout ad_outfitters ad_welcome ad_works]).sort, built.keys.sort
    assert_empty built["ad_catalog"]["rooms"], "the catalog has no rooms"
  end

  def test_every_shop_quest_dialogue_and_service_resolves
    ad_boot
    idx = @engine.gameplay.index
    ad_shops = idx.all("shop").select { |s| s["room"].to_s.start_with?("ad_") }
    assert_operator ad_shops.size, :>=, 15
    ad_shops.each do |s|
      key = s["name"]
      assert @world.room(s["room"]), "#{key}: room"
      assert @world.prototype(s["keeper"]), "#{key}: keeper"
      Array(s["sells"]).each { |p| assert @world.prototype(p), "#{key} sells #{p}" }
      assert(@world.room(s["room"]).contents.any? { |m| m.respond_to?(:proto_id) && m.proto_id == s["keeper"] }, "#{key}: keeper present")
    end
    quests = idx.all("quest").select { |q| q["giver"].to_s.start_with?("ad_") }
    assert_equal 160, quests.size # (1.0.9: 25 more; 1.0.10: 104 more, tests in test_ashen_dominion_campaign.rb; 1.0.12: 21 set quests)
    quests.each { |q| assert @world.prototype(q["giver"]), q["name"] }
    trainers = ad_data("civilizations").values.flat_map { |c| c["trainers"].map { |t| "#{c['area']}:#{t}" } }
    trainers.each { |t| assert @world.prototype(t), t }
    assert_equal 13, trainers.size
  end

  # -- character creation --------------------------------------------------------------------------------

  def step(id) = @engine.content.all(:chargen_step).find { |d| d.id == id }

  def test_creation_steps_choose_civilization_proficiencies_statistics_companion_and_heirloom
    ad_boot
    assert_equal %i[ad_civilization ad_proficiencies ad_statistics ad_companion ad_heirloom ad_confirm],
                 @engine.content.all(:chargen_step).sort_by { |d| d[:order] }.map(&:id)
    c = Character.new(id: "c-new", name: "Nadia", account_name: "nadia")
    assert_match(/Iron Dominion.*Veiled Covenant.*Meridian Collective/m, step(:ad_civilization).call(:prompt, nil, c))
    assert_kind_of String, step(:ad_civilization).call(:handle, nil, c, "7")
    assert_equal true, step(:ad_civilization).call(:handle, nil, c, "veiled")
    assert_equal "veiled_covenant", c["ad"]["civ"]
    assert_equal "ad_hollowmere:hall_of_whispers", c.room_id
    assert_equal "ad_hollowmere:meditation_cells", c["home"]

    prompt = step(:ad_proficiencies).call(:prompt, nil, c)
    assert_match(/Telekinesis\*/, prompt, "the civilization's specialties are marked, not restricted")
    assert_match(/Heavy Weapons/, prompt, "every proficiency is offered to every civilization")
    # (1.0.12) four, all different, any civilization's
    assert_match(%r{0/4}, prompt)
    assert_kind_of String, step(:ad_proficiencies).call(:handle, nil, c, "telekinesis telekinesis heavy weapons mining")
    assert_match(%r{1/4}, step(:ad_proficiencies).call(:handle, nil, c, "telekinesis"), "one at a time")
    assert_nil c["ad"]["proficiencies"], "not final until four are chosen"
    assert_match(/already chosen/, step(:ad_proficiencies).call(:handle, nil, c, "telekinesis"))
    assert_equal true, step(:ad_proficiencies).call(:handle, nil, c, "telekinesis, heavy weapons, mining, hacking")
    assert_equal %w[telekinesis heavy_weapons mining hacking], c["ad"]["proficiencies"]

    assert_match(/Spread 20 points/, step(:ad_statistics).call(:prompt, nil, c))
    assert_match(/exactly 20/, step(:ad_statistics).call(:handle, nil, c, "strength 5"))
    assert_match(/at most 10/i, step(:ad_statistics).call(:handle, nil, c, "strength 15 speed 5"))
    assert_match(/luck/, step(:ad_statistics).call(:handle, nil, c, "luck 20"), "there is no Luck")
    assert_equal true, step(:ad_statistics).call(:handle, nil, c, "auto")
    assert_equal 20, c["ad"]["stats"].values.sum
    assert(c["ad"]["stats"].values.all? { |v| v <= 10 })

    assert_match(/Veilmoth/, step(:ad_companion).call(:prompt, nil, c))
    refute_match(/Bulwark Hound/, step(:ad_companion).call(:prompt, nil, c), "another civilization's companions are bought later")
    assert_equal true, step(:ad_companion).call(:handle, nil, c, "3")
    assert_equal "grafted_stalker", c["ad"]["companion"]
    assert_equal true, step(:ad_heirloom).call(:handle, nil, c, "mindstone circlet")
    assert_equal "mindstone_circlet", c["ad"]["heirloom"]
    summary = step(:ad_confirm).call(:prompt, nil, c)
    %w[Telekinesis Heavy\ Weapons Mining Hacking].each { |pr| assert_match(/#{pr}/, summary) }
    assert_match(%r{4/4}, summary)
    assert_kind_of String, step(:ad_confirm).call(:handle, nil, c, "maybe")
    assert_equal true, step(:ad_confirm).call(:handle, nil, c, "yes")
  end

  def test_each_civilization_starts_in_its_capital_with_what_it_chose
    ad_boot
    civs = ad_data("civilizations")
    civs.each_with_index do |(civ, cdef), i|
      c = ad_char("Hero#{%w[a b c][i]}", civ: civ, profs: cdef["specialties"].first(2), companion: cdef["companions"][i],
                                         heirloom: cdef["heirlooms"][i])
      st = ad_state(c)
      assert ADLibProbe.done?(st), "#{civ}: setup complete (#{st['done']})"
      assert_equal cdef["start"], c.room.id
      assert_equal cdef["home"], c["home"]
      assert_equal 150, c.standing(cdef["faction"])
      (civs.values - [cdef]).each { |o| assert_equal 0, c.standing(o["faction"]) }
      skills = cdef["specialties"].first(2).map { |p| ad_data("proficiencies").values.find { |g| g.is_a?(Hash) && g[p] }[p]["reuse"] || p }
      skills.each { |s| assert_equal 120, @rpg.skill_value(c, s, :natural).to_i, "#{civ}: #{s}" }
      assert_equal 150, drams(c)
      assert(c.items.any? { |it| it.proto_id == "ad_catalog:#{cdef['heirlooms'][i]}" }, "#{civ}: heirloom")
      assert(c.items.any? { |it| it.proto_id == cdef["suit"] }, "#{civ}: its environment suit")
      assert(@g.worn_items(c).keys.any? { |it| it.proto_id == cdef["suit"] }, "#{civ}: suit worn")
      comps = @engine.companions.companions_of(c)
      assert_equal ["ad_#{cdef['companions'][i]}"], comps.map { |x| @engine.companions.template_of(x).id.to_s }
      assert_equal 4, Array(st["abilities"]).size
      assert ADPassiveProbe.valid?(st["passive"], cdef["specialties"].first(2)), "#{civ}: #{st['passive']}"
      assert_operator c["ad_newcomer_until"].to_f, :>, Time.now.to_f
    end
  end

  # Readers of the pack's data for assertions (the pack's own modules live
  # in its evaluation context).
  module ADLibProbe
    def self.done?(st) = Array(st["done"]).include?("complete")
  end

  module ADPassiveProbe
    PASSIVES = YAML.safe_load_file(File.join(AshenDominionSupport::AD_DATA, "passives.yml"))

    def self.find(id) = PASSIVES.values.flatten.find { |p| p["id"] == id }

    def self.valid?(id, profs)
      p = find(id) or return false
      p["any"] || (Array(p["proficiencies"]) & profs).any?
    end
  end

  # A sandstorm blinds whoever stands in it; who is made in one starts with
  # the same abilities as anybody else, and is blinded no less for it.
  def test_the_weather_has_no_say_in_the_first_abilities
    ad_boot
    %w[clear sandstorm].each do |sky|
      @engine.environment.define_singleton_method(:weather) { |*_| sky }
      c = ad_char("In#{sky}", profs: %w[sniper_mastery hacking], stats: { "perception" => 3, "durability" => 9, "strength" => 8 })
      assert_includes ad_state(c)["abilities"], "ad_marked_target", "#{sky}: it asks for a Perception of 12"
      next if sky == "clear" || Array(ad_state(c)["passives"]).include?("sandwalker")

      @g.worn_items(c).each_key.to_a.each { |i| @g.unequip(c, i) }
      assert(@rpg.block(c).modifiers("perception").any? { |m| m.id.to_s.start_with?("ad_env.sandblind") }, "without a suit the storm blinds them")
    end
  end

  def test_starting_abilities_are_four_and_follow_statistics_and_proficiencies
    ad_boot
    # strong statistics: all four from the two proficiencies
    a = ad_char("Brawn", profs: %w[swordsmanship heavy_weapons],
                         stats: { "strength" => 6, "reflexes" => 4, "durability" => 6, "speed" => 0, "perception" => 4 })
    assert_equal %w[ad_riving_cut ad_duelists_feint ad_shrapnel_volley ad_braced_fire].sort, ad_state(a)["abilities"].sort
    # weak in what a proficiency asks: general abilities make up the four
    b = ad_char("Frail", profs: %w[sniper_mastery hacking], stats: { "durability" => 10, "strength" => 10 })
    abilities = ad_state(b)["abilities"]
    assert_equal 4, abilities.size
    starters = ad_data("proficiencies")["ranged"]["sniper_mastery"]["abilities"] + ad_data("proficiencies")["technology"]["hacking"]["abilities"]
    # (chosen from the character's own statistics and passives: what an
    # heirloom, a companion or the weather adds or takes is another matter)
    own = lambda do |st|
      block = @rpg.block(b)
      mods = block.modifiers(st).select { |m| m.id.to_s.start_with?("ad_passive.") }
      YamiMUD::RPG::Calculator.effective(@rpg.defs.stat(st), block.natural(st), mods, @rpg.defs)
    end
    starters.select { |x| x["starter"] }.each do |x|
      met = Hash(x["requires"]).all? { |st, min| own.(st) >= min }
      assert_equal met, abilities.include?(x["id"]), "#{x['id']}: learned exactly when its statistics are met"
    end
    assert(abilities.any? { |t| %w[ad_second_wind ad_brace ad_desert_sprint ad_field_dressing ad_sand_toss].include?(t) })
    abilities.each { |t| assert known?(b, t), t }
    # nothing the bundled Swordsmanship would add on its own
    refute known?(a, "quick_slash"), "taught by trainers here: the four are this game's"
  end

  def test_every_proficiency_is_a_skill_with_abilities_taught_by_some_trainer
    ad_boot
    # (1.0.13: 58 in seven categories, each with twelve techniques)
    profs = ad_data("proficiencies").reject { |k, _| k == "general" }.values.reduce({}, :merge)
    assert_equal 58, profs.size
    lib = ADLibOf.(@engine)
    trainers = @rpg.defs.trainers.values.select { |t| t.id.to_s.end_with?("_trainers") }
    assert_equal 4, trainers.size # (the three capitals' and, 1.0.9, the Concord's)
    taught = trainers.flat_map { |t| t.skills.keys.map(&:to_s) }
    profs.each do |id, p|
      skill = p["reuse"] || id
      st = @rpg.defs.stat(skill)
      assert st&.skill?, "#{id} is a skill"
      assert_includes %w[ad_melee ad_ranged ad_tactical ad_supernatural ad_technology ad_survival ad_production], st.category, id
      assert_includes taught, skill, "#{id} is taught somewhere"
      abilities = Array(lib::PROFS.dig(id, "abilities"))
      assert_equal 2, abilities.count { |a| a["starter"] }, id
      assert_equal 12, abilities.size, id
      abilities.each do |a|
        t = @rpg.defs.techniques[a["id"]]
        assert t, a["id"]
        assert @c.action_def(t.action), "#{a['id']} has a combat action"
      end
    end
    assert_empty @rpg.technique_action_problems
  end

  def test_outsiders_train_only_with_standing
    ad_boot
    c = ad_char("Outsider", civ: "meridian_collective", profs: %w[pistol_mastery salvaging])
    trainer = @rpg.defs.trainers["iron_dominion_trainers"]
    ok, = YamiMUD::Gear::Conditions.check(@engine, c, trainer.requires)
    refute ok, "a stranger to the Dominion"
    c.adjust_reputation("iron_dominion", 60)
    ok, = YamiMUD::Gear::Conditions.check(@engine, c, trainer.requires)
    assert ok, "trusted enough"
    own = @rpg.defs.trainers["meridian_collective_trainers"]
    assert YamiMUD::Gear::Conditions.check(@engine, c, own.requires)[0], "one's own instructors"
  end

  # -- passives ------------------------------------------------------------------------------------------

  def test_passive_rarities_follow_the_configured_weights_and_pools
    passives = ad_data("passives")
    creation = ad_data("settings")["creation"]
    assert_equal({ "common" => 50, "rare" => 35, "legendary" => 15 }, creation["passive_rarity"])
    assert_equal 2, creation["starting_passives"]
    passives["legendary"].each { |p| assert p["unique"], "#{p['id']}: a legendary passive changes how something works" }
    passives["common"].each { |p| refute p["unique"], p["id"] }
    ad_boot
    rarity = passives.flat_map { |r, list| list.map { |p| [p["id"], r] } }.to_h
    counts = Hash.new(0)
    n = 300
    profs = %w[desert_survival hacking mining telekinesis]
    n.times do |i|
      c = ad_char("Dist#{i}", profs: profs)
      ids = ad_state(c)["passives"]
      assert_equal 2, ids.size
      assert_equal 2, ids.uniq.size, "two different passives"
      assert_equal ids.first, ad_state(c)["passive"]
      ids.each do |id|
        assert ADPassiveProbe.valid?(id, profs), "#{id}: from the pool those proficiencies open"
        counts[rarity[id]] += 1
      end
    end
    # each passive's own roll: 50/35/15 (these four proficiencies open every rarity)
    assert_in_delta 0.50, counts["common"].to_f / (2 * n), 0.06
    assert_in_delta 0.35, counts["rare"].to_f / (2 * n), 0.06
    assert_in_delta 0.15, counts["legendary"].to_f / (2 * n), 0.045
  end

  def test_passive_modifiers_apply_once_and_setup_never_gives_twice
    ad_boot
    c = ad_char("Twice", profs: %w[swordsmanship shield_mastery])
    st = ad_state(c)
    mods = c.stats.modifiers.select { |m| m.source == "ad_passive" }
    assert_equal st["passives"].sum { |id| Array(ADPassiveProbe.find(id)["mods"]).size }, mods.size, "each passive's modifiers, once"
    items = c.items.size
    purse = drams(c)
    # a second login (or a crash half-way and a retry) gives nothing again
    @engine.events.publish(:character_login, character: c)
    assert_equal items, c.items.size
    assert_equal purse, drams(c)
    assert_equal 1, @engine.companions.companions_of(c).size
    # a step that had failed is retried, and only it
    c["ad"] = c["ad"].merge("done" => c["ad"]["done"] - %w[purse complete])
    @engine.events.publish(:character_login, character: c)
    assert_equal purse + 150, drams(c)
    assert_equal items, c.items.size
  end

  # -- heirlooms -----------------------------------------------------------------------------------------

  def test_eighteen_heirlooms_bound_for_life
    data = ad_data("heirlooms")
    assert_equal 18, data.values.sum(&:size)
    data.each_value { |h| assert_equal 6, h.size }
    kinds = data.values.flat_map { |h| h.values.map { |x| x["kind"] } }.uniq.sort
    assert_equal %w[armor artifact biological mechanical vehicle weapon], kinds
    ad_boot
    a = ad_char("Keeper", heirloom: "kharn_greatblade")
    b = ad_char("Taker", heirloom: "bastion_aegis")
    blade = a.items.find { |i| i.proto_id == "ad_catalog:kharn_greatblade" }
    v = @g.view(blade)
    assert v.bind, "bound"
    assert v.no_trade
    assert v.no_drop
    assert v.no_destroy
    @g.unequip(a, blade) rescue nil
    act(a, "give greatblade to taker")
    assert_equal a, blade.location
    act(a, "drop greatblade")
    assert_equal a, blade.location
    assert_raises(ValidationError) { @g.salvage(a, blade) }
    assert_includes v.tags, "heirloom"
    refute(b.items.any? { |i| i.proto_id == "ad_catalog:kharn_greatblade" })
    # every heirloom prototype is bound the same way
    data.each do |civ, hs|
      hs.each_key do |id|
        p = @world.prototype("ad_catalog:#{id}")
        assert_equal({ "mode" => "character", "on" => "acquire" }, p["gear"]["bind"], id)
        assert_includes p["gear"]["tags"], civ
      end
    end
  end

  def test_heirlooms_grow_with_legacy_and_milestones
    ad_boot
    c = ad_char("Heir", heirloom: "kharn_greatblade")
    blade = c.items.find { |i| i.proto_id == "ad_catalog:kharn_greatblade" }
    assert_equal 0, @g.enhancement_level(blade, "lineage")
    t = @g.defs.enhancement("lineage")
    assert_operator @g.advancement_quote(c, blade, t)["resources"]["legacy"].to_f, :>, 0, "growth is paid in Legacy"
    @g.award_resource(c, "legacy", 500, source: "deeds:test")
    3.times { @g.advance(c, blade, "lineage") }
    assert_equal 3, @g.enhancement_level(blade, "lineage")
    # the Kindled tier asks a milestone: deeds, not only Legacy
    err = assert_raises(ValidationError) { @g.advance(c, blade, "lineage") }
    assert_match(/milestone/, err.message)
    out = act(c, "heirloom")
    assert_match(/Lineage\s+level 3 \(Dormant/, out)
    assert_match(/Next tier Kindled/, out)
    # bosses, quests, achievements give Legacy
    before = @g.resource_balance(c, "legacy")
    @engine.events.publish(:quest_completed, actor: c, quest: "x")
    assert_operator @g.resource_balance(c, "legacy"), :>, before
  end

  # -- companions ---------------------------------------------------------------------------------------

  def test_eighteen_companions_balanced_and_each_can_be_had
    data = ad_data("companions")
    assert_equal 18, data.values.sum(&:size)
    data.each_value do |list|
      assert_equal 6, list.size
      assert_equal 6, list.values.map { |c| c["role"] }.uniq.size, "no two of a civilization share a role"
      list.each { |id, c| assert_equal 100, c["stats"].values.sum, "#{id}: the same statistic budget" }
    end
    kinds = data.values.flat_map { |l| l.values.map { |c| c["kind"] } }.uniq
    ["desert wildlife", "combat drone", "reconnaissance drone", "mechanical construct", "genetically modified creature",
     "utility companion", "supernaturally enhanced creature"].each { |k| assert_includes kinds, k }
    ad_boot
    cs = @engine.companions
    data.each do |civ, list|
      list.each_key do |id|
        t = cs.defs.template("ad_#{id}")
        assert t, id
        assert cs.defs.template("ad_#{id}_evolved"), "#{id} evolves"
        assert cs.defs.acquisition("ad_buy_#{id}"), "#{id} can be bought"
      end
      owner = ad_char("Tamer#{civ[0, 4].capitalize}", civ: civ, companion: list.keys.last)
      x = cs.companions_of(owner).first
      assert x
      assert_equal "ad_#{list.keys.last}", cs.template_of(x).id.to_s
      assert_equal owner.room, x.room
    end
  end

  # -- survival -----------------------------------------------------------------------------------------

  def per_second(c, res) = @rpg.block(c).resource_row(res.to_s)["regen"]["per_second"].to_f
  def weather!(room, state)
    env = @engine.environment
    env.weather(room)
    env.set_weather(env.weather_scope(room), state)
  end

  def test_water_drains_outdoors_faster_in_storms_and_slower_under_cover
    ad_boot
    c = ad_char("Thirsty", civ: "meridian_collective", profs: %w[pistol_mastery salvaging])
    @rpg.remove_modifiers(c, source: "ad_passive") # (whatever was rolled: the plain rates)
    c["ad"] = c["ad"].merge("passive" => "keen_eyed")
    @world.place_character(c, @world.room("ad_meridian:condenser_tower"))
    @engine.events.publish(:actor_entered, actor: c, room: c.room, from: nil, direction: nil)
    indoors = -per_second(c, :hydration)
    assert_operator indoors, :>, 0, "water is lost even indoors"
    @world.move(c, @world.room("ad_wastes:glassfields")) rescue @world.place_character(c, @world.room("ad_wastes:glassfields"))
    @engine.events.publish(:actor_entered, actor: c, room: c.room, from: nil, direction: nil)
    weather!(c.room, "clear")
    outdoors = -per_second(c, :hydration)
    assert_operator outdoors, :>, indoors, "outdoors costs more than indoors"
    weather!(c.room, "sandstorm")
    storm = -per_second(c, :hydration)
    assert_operator storm, :>, outdoors, "a sandstorm costs more"
    out = act(c, "survival")
    assert_match(/sandstorm/, out)
    # a shelter halves it
    act(c, "shelter")
    assert_operator(-per_second(c, :hydration), :<, outdoors)
    # offline: nothing is lost (the policy does not count time away)
    assert_equal false, @rpg.defs.instance_variable_get(:@regens)["ad_thirst"].to_h["offline"]
  end

  def test_drinking_filling_eating
    ad_boot
    c = ad_char("Drinker")
    @rpg.set_resource(c, :hydration, 20)
    act(c, "drink")
    assert_in_delta 45, @rpg.resource_value(c, :hydration), 1
    canteen = c.items.find { |i| i.proto_id == "ad_catalog:canteen" }
    3.times { act(c, "drink canteen") }
    assert_equal 0, canteen["ad_charges"].to_i
    assert_match(/empty/, act(c, "drink canteen"))
    @world.place_character(c, @world.room("ad_kharn:water_citadel"))
    act(c, "fill canteen")
    assert_equal 4, canteen["ad_charges"].to_i
    @rpg.set_resource(c, :health, 50)
    act(c, "eat ration")
    assert_operator @rpg.resource_value(c, :health), :>, 50
  end

  def test_aether_builds_up_in_the_fissures_and_protection_and_thresholds_matter
    ad_boot
    c = ad_char("Miner", civ: "meridian_collective", profs: %w[mining prospecting])
    @world.place_character(c, @world.room("ad_fields:aetherite_fissures"))
    @engine.events.publish(:actor_entered, actor: c, room: c.room, from: nil, direction: nil)
    bare = per_second(c, :aether_exposure)
    assert_operator bare, :>, 0, "aether builds up near the crystal"
    suit = @world.spawn("ad_catalog:aether_ward_suit", into: c)
    @g.equip(c, suit, force: true)
    assert_operator per_second(c, :aether_exposure), :<, bare, "a ward suit protects"
    @rpg.set_resource(c, :aether_exposure, 90)
    assert(c.stats.modifiers.any? { |m| m.source == "ad_cond_saturated" }, "saturation weakens")
    act(c, "eat capsule") if c.items.any? { |i| i.proto_id == "ad_catalog:purge_capsule" }
    @rpg.set_resource(c, :aether_exposure, 10)
    refute(c.stats.modifiers.any? { |m| m.source.start_with?("ad_cond_") }, "and the penalty lifts with it")
  end

  # -- combat ---------------------------------------------------------------------------------------------

  def test_abilities_run_through_the_combat_system
    ad_boot
    c = ad_char("Fighter", profs: %w[swordsmanship engineering],
                           stats: { "strength" => 6, "reflexes" => 6, "intelligence" => 4, "durability" => 4 })
    @world.place_character(c, @world.room("ad_wastes:caravan_way"))
    foe = @world.spawn("ad_catalog:sand_jackal", into: @world.room("ad_wastes:caravan_way"))
    @rpg.ensure_stats(foe)
    before = @rpg.resource_value(foe, :health)
    seen = watch(:technique_used, :combat_action_declared)
    @c.act(c, "ad_riving_cut", target: foe)
    run_for(6)
    assert(seen[:combat_action_declared].any? { |e| e[:act]&.defn&.id.to_s == "ad_riving_cut" },
           "Riving Cut ran through the combat system")
    assert(c.heard.any? { |l| l.match?(/your slash|slash/i) }, "and was resolved: hit or dodged")
    assert_operator before.to_f, :>, 0
    # a heal is a technique effect after its action
    @rpg.set_resource(c, :health, 30)
    run_for(20)
    @c.act(c, "ad_field_repair")
    run_for(5)
    assert(seen[:technique_used].any? { |e| e[:technique] == "ad_field_repair" })
    # an ability not learned is refused
    assert_raises(ValidationError) { @c.act(c, "ad_hijack", target: foe) }
  end

  def test_players_are_protected_new_and_after_defeat_and_respawn_at_home
    ad_boot
    a = ad_char("Raider", civ: "iron_dominion")
    b = ad_char("Victim", civ: "meridian_collective")
    field = @world.room("ad_fields:drillers_camp")
    [a, b].each { |x| @world.place_character(x, field) }
    assert @c.pvp_allowed?(field), "the fields are open to PvP"
    a["ad_newcomer_until"] = nil
    err = assert_raises(ValidationError) { @c.act(a, "attack", target: b) }
    assert_match(/protection/, err.message)
    b["ad_newcomer_until"] = nil
    @c.act(a, "attack", target: b)
    # capitals: never
    k = @world.room("ad_kharn:muster_yard")
    [a, b].each { |x| @world.place_character(x, k) }
    assert_raises(ValidationError) { @c.act(a, "attack", target: b) }
    assert_equal "home", @c.defs.get(:death, "player_defeat")["respawn"].to_s
  end

  def test_bosses_give_legacy_and_reaver_kills_please_every_civilization
    ad_boot
    c = ad_char("Slayer")
    boss = @world.spawn("ad_catalog:brood_matriarch", into: @world.room("ad_fields:biolume_sinks"))
    reaver = @world.spawn("ad_catalog:reaver_raider", into: @world.room("ad_wastes:shardwind_basin"))
    before = @g.resource_balance(c, "legacy")
    @engine.events.publish(:combat_reward_distributed, victim: boss, defeat: "d1", shares: { c.id => 1.0 }, given: {}, damage: {})
    # (1.0.11) the boss's Legacy, and the Legacy of its achievement (the Brood Matriarch had none before)
    ach = @engine.achievements.defs.achievement("ad_slay_brood_matriarch")
    assert @engine.achievements.earned?(c, "ad_slay_brood_matriarch")
    extra = ach["points"].to_i * ad_data("settings").dig("legacy", "achievement_point").to_i
    assert_equal before + ad_data("settings").dig("legacy", "boss") + extra, @g.resource_balance(c, "legacy")
    stand = ad_data("civilizations").values.to_h { |x| [x["faction"], c.standing(x["faction"])] }
    @engine.events.publish(:combat_reward_distributed, victim: reaver, defeat: "d2", shares: { c.id => 1.0 }, given: {}, damage: {})
    stand.each { |f, v| assert_equal v + 1, c.standing(f), f }
  end

  # -- economy, vehicles, extraction ----------------------------------------------------------------------------

  def test_shops_trade_in_drams_and_dealers_sell_vehicles
    ad_boot
    c = ad_char("Buyer", civ: "meridian_collective", profs: %w[trading vehicle_operation])
    @eco.issue(to: c, cur: "drams", amount: 5000, source: "test", force: true)
    @world.place_character(c, @world.room("ad_meridian:condenser_tower"))
    before = drams(c)
    act(c, "buy water")
    assert_operator drams(c), :<, before
    assert_operator c.items.count { |i| i.proto_id == "ad_catalog:water_cell" }, :>=, 1
    @world.place_character(c, @world.room("ad_meridian:hangar_deck"))
    out = act(c, "vehicle buy sand bike")
    assert(@world.room("ad_meridian:hangar_deck").contents.any? { |v| v.respond_to?(:proto_id) && v.proto_id == "ad_catalog:sand_bike" }, out)
    # regional prices: the frontier is dear in water
    eco = @engine.economy.defs
    assert eco.region("frontier"), "the frontier region"
    assert_equal 5, ad_data("settings").dig("economy", "sales_tax", "iron_dominion")
  end

  def test_extraction_yields_resources_and_condensing_makes_water
    ad_boot
    c = ad_char("Digger", civ: "meridian_collective", profs: %w[mining prospecting])
    room = @world.room("ad_fields:iron_teeth_quarry")
    @world.place_character(c, room)
    pick = c.items.find { |i| i.proto_id == "ad_catalog:prospector_pick" }
    assert pick, "a miner's kit"
    @g.equip(c, pick, force: true) rescue nil
    act(c, "mine x3")
    40.times { advance(2) }
    assert_operator c.items.select { |i| i.proto_id == "ad_catalog:iron_ore" }.sum { |i| Gear::ItemData.qty(i) }, :>=, 1
    assert @engine.extraction.defs.activity("condensing")
    %w[aetherite ore_iron ore_copper silicon carbon_composites biological_materials alloy_scrap electronic_components ancient_fragments water]
      .each { |r| assert @engine.extraction.defs.resource(r), r }
  end

  # -- territory, construction, warfare ---------------------------------------------------------------------

  def test_capitals_cannot_be_claimed_and_the_reach_holds_the_war
    ad_boot
    t = @engine.territories
    %w[iron_dominion_capital veiled_covenant_capital meridian_collective_capital].each do |id|
      ter = t.defs.territory(id)
      assert ter, id
      assert_equal "ad_capital", ter["type"].to_s
    end
    cap = t.defs.type("ad_capital")
    assert_equal "none", cap["policies"]["pvp"].to_s
    assert_equal "none", cap["policies"]["claims"].to_s
    w = @engine.warfare
    %w[shardfall_beacon aqueduct_valves pumping_station thornwall_keep].each { |o| assert w.defs.objective(o), o }
    rule = w.defs.rule("aetherite_war")
    assert_equal %w[shardfall aqueduct thornwall signal_heights reach_depot reach_ground], rule["territories"]
    ad_data("world")["areas"].keys.first(3).each do |capital|
      refute(w.defs.all(:objective).values.any? { |o| o["room"].to_s.start_with?("#{capital}:") }, "no objective in #{capital}")
    end
  end

  def test_construction_builds_in_the_waste_and_never_in_a_capital
    ad_boot
    cdefs = @engine.construction.defs
    data = ad_data("construction")
    data["blueprints"].each_key { |b| assert cdefs.blueprint("ad_#{b}"), b }
    zones = data["zones"].values.flat_map { |z| z["rooms"] }
    zones.each { |r| assert @world.room(r), r }
    refute(zones.any? { |r| r.start_with?("ad_kharn:", "ad_hollowmere:", "ad_meridian:") }, "no zone in a capital")
    %w[residential commercial industrial defensive infrastructure].each do |cat|
      assert(data["blueprints"].values.any? { |b| b["category"] == cat }, cat)
    end
  end

  # -- achievements ---------------------------------------------------------------------------------------------

  def test_achievements_titles_and_leaderboards
    ad_boot
    a = @engine.achievements
    data = ad_data("achievements")
    data["achievements"].each_key { |id| assert a.defs.achievement("ad_#{id}"), id }
    data["titles"].each_key { |id| assert a.defs.title("ad_#{id}"), id }
    data["leaderboards"].each_key { |id| assert a.defs.get(:leaderboard, id), id }
    cats = data["achievements"].values.map { |x| x["category"] }.uniq.sort
    assert_equal %w[combat companions crafting economy exploration extraction territory], cats
    assert(data["achievements"].values.any? { |x| x["first"] }, "a world-first")
    c = ad_char("Wanderer")
    act(c, "south")
    act(c, "north")
    a.check!(c)
    assert_operator a.record_value(c, "ad_rooms").to_i, :>=, 1
  end

  # -- persistence -------------------------------------------------------------------------------------------------

  def test_a_character_survives_restart_copyover_and_reload
    ad_boot
    c = ad_char("Lasting", civ: "veiled_covenant", profs: %w[telekinesis healing])
    passive = ad_state(c)["passive"]
    abilities = ad_state(c)["abilities"]
    heir = ad_state(c)["heirloom_item"]
    @g.award_resource(c, "legacy", 100, source: "deeds:test")
    legacy = @g.resource_balance(c, "legacy").to_i
    @engine.save_character(c)
    ad_restart
    b = ad_load("Lasting")
    assert_equal passive, ad_state(b)["passive"]
    assert_equal abilities, ad_state(b)["abilities"]
    abilities.each { |t| assert known?(b, t), t }
    assert_equal 120, @rpg.skill_value(b, "telekinesis", :natural).to_i
    assert(b.items.any? { |i| i.id == heir }, "the same heirloom")
    assert_equal legacy, @g.resource_balance(b, "legacy").to_i
    assert_equal 150, b.standing("veiled_covenant")
    assert_equal 1, @engine.companions.companions_of(b).size, "no second companion after a restart"
    @engine.save_character(b)
    ad_restart(hot: true)
    d = ad_load("Lasting")
    assert_equal passive, ad_state(d)["passive"]
    assert_equal 1, @engine.companions.companions_of(d).size, "nor after a copyover"
    # reloading the pack keeps everything and its definitions
    @engine.loader.reload("ashen_dominion")
    assert @rpg.defs.techniques["ad_kinetic_lance"]
    assert known?(d, abilities.first)
    assert @engine.commands.lookup("survival", "player")
  end

  # The pack's own ADLib (its constants live in the pack's context).
  ADLibOf = lambda do |engine|
    engine.rpg.defs.techniques.values.first # (definitions loaded)
    engine.combat.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADLib")
  end
end
