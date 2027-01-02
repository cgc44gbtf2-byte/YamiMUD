# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../ashen_dominion_support"

# (1.0.10) Ashen Dominion's campaign and encounters: 125+ quests across
# the 200 rooms, 48+ elites, 23 regional bosses, five named world bosses
# (data/campaigns.yml, data/encounters.yml; lib/campaigns.rb,
# lib/encounters.rb). Every quest must be playable from what the world
# offers, every encounter placed where it belongs, and their mechanics
# must work in play.
class TestAshenDominionCampaign < Minitest::Test
  include AshenDominionSupport

  QUEST_TARGETS = { "ad_kharn" => 25, "ad_hollowmere" => 25, "ad_meridian" => 25, "ad_wastes" => 10, "ad_fields" => 10,
                    "ad_ruins" => 10, "ad_contested" => 5, "ad_caverns" => 10, "ad_frontier" => 5 }.freeze
  CAPITALS = %w[ad_kharn ad_hollowmere ad_meridian].freeze
  WORLD_BOSSES = %w[colossus_of_the_shifting_sands aetherite_devourer starfall_dreadnought hollow_sovereign buried_leviathan].freeze

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
  end

  def teardown
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    super
  end

  def enc = @enc ||= ad_data("encounters")
  def campaign = @campaign ||= ad_data("campaigns")
  def protos = @world.enum_for(:each_prototype).select { |p| p.id.start_with?("ad_catalog:") }
  def ranked(rank) = protos.select { |p| p["props"]&.[]("ad_rank") == rank }
  def resets_of(proto) = @world.areas.values.flat_map { |a| a.resets.select { |r| r["proto"] == proto } }
  def quests = @engine.gameplay.index.all("quest").select { |q| q["giver"].to_s.start_with?("ad_") }

  # The pack's own modules live in its context.
  def pack_const(name) = @engine.loader.loaded["ashen_dominion"].singleton_class.const_get(name)

  # -- the targets ---------------------------------------------------------------------------------

  def test_the_campaign_meets_every_target
    ad_boot
    rooms = @world.rooms.map(&:id).select { |id| id.start_with?("ad_") && !id.match?(/:s\d+_/) }
    assert_equal 200, rooms.count { |id| !id.start_with?("ad_works:") }, "the 200 rooms, no more"
    assert_equal 5, rooms.count { |id| id.start_with?("ad_works:") }, "and the Sealed Works (1.3.0)"
    by_area = quests.group_by { |q| q["giver"].split(":").first }.transform_values(&:size)
    QUEST_TARGETS.each { |area, n| assert_operator by_area[area].to_i, :>=, n, "#{area}: #{by_area[area]} quests" }
    assert_operator quests.size, :>=, 125
    rep = quests.select { |q| q["repeatable"] }
    assert_operator rep.size, :>=, 30
    rep.each { |q| assert_includes (1800..7200), q["reset"].to_i, "#{q.key}: reset #{q['reset']}" }
    elites = ranked("elite")
    assert_operator elites.size, :>=, 48
    assert_equal elites.size, elites.map(&:name).uniq.size, "every elite distinct"
    bosses = ranked("boss")
    assert_operator bosses.size, :>=, 23
    bosses.each { |b| assert_equal 5, b["props"]["ad_tier"], b.id }
    WORLD_BOSSES.each do |w|
      p = @world.prototype("ad_catalog:#{w}")
      assert p, w
      assert_equal "world_boss", p["props"]["ad_rank"]
      assert p["props"].dig("ad_encounter", "spawn"), "#{w}: spawn conditions"
      assert(p["props"].dig("ad_encounter", "lore") || w == "starfall_dreadnought", "#{w}: lore")
    end
    assert_equal({ "Colossus of the Shifting Sands" => true, "Aetherite Devourer" => true, "Starfall Dreadnought" => true,
                   "Hollow Sovereign" => true, "Buried Leviathan" => true },
                 WORLD_BOSSES.to_h { |w| [@world.prototype("ad_catalog:#{w}").name.sub(/\Athe /, ""), true] })
  end

  # Every encounter: placed once with a respawn period, never somewhere
  # it would harass newcomers or civilians, with its abilities, a reward
  # policy that counts every kind of contribution, and its own loot.
  def test_every_encounter_is_placed_and_equipped
    ad_boot
    abilities = enc["abilities"].keys
    (ranked("elite") + ranked("boss") + ranked("world_boss")).each do |p|
      rs = resets_of(p.id)
      refute_empty rs, "#{p.id} is placed"
      rs.each do |r|
        room = @world.room(r["room"])
        assert_equal 1, r["limit"], "#{p.id}: one of a kind"
        assert_includes (600..5400), r["respawn"].to_i, "#{p.id}: respawn #{r['respawn']}"
        aggressive = p["combat"]["aggressive"]
        refute(aggressive && room.flag?("safe"), "#{p.id} attacks in a safe room")
        refute(aggressive && CAPITALS.include?(room.area.key), "#{p.id} attacks inside a capital")
        refute(aggressive && room.props["danger"].to_i <= 2, "#{p.id} attacks newcomers in #{room.id} (danger #{room.props['danger']})")
        assert_operator room.props["danger"].to_i, :>=, 4, "#{p.id}: bosses far out" if p["props"]["boss"]
      end
      assert_equal "ad_encounter", p["combat"]["reward"]
      Array(p["combat"]["actions"]).each { |a| assert @c.action_def(a), "#{p.id}: action #{a}" }
      refute_empty Array(p["combat"]["actions"]) & abilities, "#{p.id}: a special ability" unless p.id.end_with?("wild_glowwing", "wild_salamander")
      assert @engine.gear.defs.get(:loot, p["loot"]), "#{p.id}: loot #{p['loot']}" if p["loot"]
      if (route = p.data["route"])
        rooms = route["rooms"].map { |id| @world.room(id) }
        rooms.each { |r| assert r, "#{p.id} route #{route}" }
        rooms.each_cons(2) { |a, b| assert(Array(a.exits.respond_to?(:values) ? a.exits.values : a.exits).any? { |x| x.to.to_s == b.id }, "#{p.id}: #{a.id} -> #{b.id}") }
        rooms.each { |r| refute r.flag?("safe"), "#{p.id} wanders into #{r.id}" }
      end
    end
    # capital-associated elites never attack first
    %w[drill_champion ashsteel_deserter range_warden rogue_courier_mech veilbreaker_heretic lantern_eater].each do |e|
      refute @world.prototype("ad_catalog:#{e}")["combat"]["aggressive"], e
    end
    # every regional and world boss: exclusive gear, a title and an achievement
    # (the bosses of 1.0.6-1.0.9 keep their own loot; their recognition is
    # test/unit/test_ashen_dominion_bosses.rb)
    enc["boss_titles"].select { |boss, _| enc["creatures"].key?(boss) }.each do |boss, title|
      table = enc.dig("creatures", boss, "loot")
      gear = Array(enc.dig("loot", table, "guaranteed")).map(&:first).select { |i| enc.dig("items", "boss_gear", i) }
      assert_equal 1, gear.size, "#{boss}: one exclusive piece in #{table}"
      assert @engine.achievements.defs.title("ad_#{title}"), "#{boss}: title #{title}"
      assert @engine.achievements.defs.achievement("ad_slay_#{boss}"), "#{boss}: achievement"
    end
    gear = enc["boss_gear"] || enc.dig("items", "boss_gear")
    owners = enc["loot"].values.flat_map { |t| Array(t["guaranteed"]).map(&:first) }.select { |i| gear.key?(i) }
    assert_equal owners.size, owners.uniq.size, "exclusive: each piece from one boss only"
    # rare companions come from bosses' drops
    enc["companions"].each do |id, c|
      token = c.dig("acquire", "egg") || c.dig("acquire", "kit")
      assert(enc["loot"].values.any? { |t| (Array(t["entries"]) + Array(t["guaranteed"])).any? { |e| e.first == token } }, "#{id}: #{token} drops")
      assert @engine.companions.defs.template("ad_#{id}"), id
    end
  end

  # Every quest can be done from what the world offers: its giver is
  # placed, its rooms exist, its enemies spawn, its items can be bought,
  # looted, crafted, dug or earned, its flags are set by something in
  # play, and what it requires is reachable.
  def test_every_quest_is_playable
    ad_boot
    placed = @world.areas.values.flat_map { |a| a.resets.map { |r| r["proto"] } }.to_set
    shops = @engine.gameplay.index.all("shop").flat_map { |s| Array(s["sells"]) }.to_set
    data_items = ad_data("items").values.reduce({}, :merge).merge(enc["items"].values.reduce({}, :merge))
                                 .merge(ad_data("equipment_sets")["items"].values.reduce({}, :merge)) # (1.0.12)
    crafted = data_items.select { |_, v| v["recipe"] }.keys.map { |i| "ad_catalog:#{i}" }.to_set
    tables = ad_data("creatures")["loot"].merge(enc["loot"])
    creatures = ad_data("creatures")["creatures"].merge(enc["creatures"])
    # (1.0.12: the loot tables as the game defines them, with the equipment
    # sets' additions; a set entry is any of its pieces)
    looted = creatures.select { |id, _| placed.include?("ad_catalog:#{id}") }.flat_map do |_, c|
      next [] unless tables[c["loot"]]

      t = @g.defs.loot("ad_#{c['loot']}")
      (Array(t["entries"]) + Array(t["guaranteed"])).flat_map do |e|
        e["set"] ? @g.defs.set(e["set"])["pieces"].flat_map { |pc| pc["protos"] } : [e["item"]].compact
      end
    end.to_set
    # (1.0.12) exploration: relic sites give relic ciphers
    sets = ad_data("equipment_sets")
    looted << "ad_catalog:relic_cipher" if sets.dig("relic_sites", "rooms").all? { |r| @world.room(r) }
    dug = @engine.extraction.defs.all(:resource).values.map { |r| r["item"] }.to_set
    rewarded = quests.flat_map { |q| Array(q.data.dig("rewards", "items")) }.to_set
    obtainable = shops | crafted | looted | dug | rewarded
    flags_given = quests.flat_map { |q| Array(q.data.dig("rewards", "flags")) }.to_set
    discovered = campaign.dig("flags", "discovered").map { |r| "ad_found_#{r.split(':', 2).last}" }
    blueprints = @engine.construction.defs.blueprints.keys.map(&:to_s) rescue []
    companions = @engine.companions.defs.templates.keys.map(&:to_s) rescue []
    vehicles = ad_data("vehicles").keys
    objectives = @engine.warfare.defs.objectives.keys.map(&:to_s) rescue []
    produced = lambda do |flag|
      case flag
      when /\Aad_crafted_(.+)/ then crafted.include?("ad_catalog:#{Regexp.last_match(1)}")
      when /\Aad_built_(.+)/ then blueprints.empty? || blueprints.include?(Regexp.last_match(1))
      when /\Aad_companion_evolved\z/ then true
      when /\Aad_companion_(.+)/ then companions.empty? || companions.include?("ad_#{Regexp.last_match(1)}")
      when "ad_vehicle_mech" then vehicles.any? { |v| v.end_with?("_mech") }
      when /\Aad_vehicle_(.+)/ then vehicles.include?(Regexp.last_match(1))
      when "ad_heirloom_advanced", "ad_prism_attuned" then true # (the heirloom track; the Prism Lock's align, lib/frontier.rb)
      when /\Aad_captured_(.+)/ then objectives.empty? || objectives.include?(Regexp.last_match(1))
      else flags_given.include?(flag) || discovered.include?(flag)
      end
    end
    quests.each do |q|
      assert placed.include?(q["giver"]), "#{q.key}: giver #{q['giver']} placed"
      Array(q["objectives"]).each do |o|
        kind, rest = o.split(":", 2)
        case kind
        when "visit" then assert @world.room(rest), "#{q.key}: #{o}"
        when "talk" then assert placed.include?(rest), "#{q.key}: #{o}"
        when "kill" then assert placed.include?(rest.split(":")[0, 2].join(":")), "#{q.key}: #{o} is placed"
        when "deliver", "collect" then assert obtainable.include?(rest.split(":")[0, 2].join(":")), "#{q.key}: #{o} can be had"
        when "flag" then assert produced.call(rest), "#{q.key}: #{o} is set by play"
        end
      end
      Array(q["requires"]).each do |r|
        r = r.delete_prefix("!")
        kind, ref = r.split(":", 2)
        assert(quests.any? { |x| x.id == ref }, "#{q.key}: requires #{r}") if kind == "quest"
        assert produced.call(ref), "#{q.key}: requires #{r}" if kind == "flag"
      end
      Array(q.data.dig("rewards", "items")).each { |i| assert @world.prototype(i), "#{q.key}: reward #{i}" }
    end
  end

  # Branches close each other; the finale opens for either; a repeatable
  # contract waits for its reset; a hidden quest appears once found.
  def test_branches_resets_and_hidden_quests_in_play
    ad_boot
    q = @engine.gameplay.quests
    c = ad_char("Oathtaker")
    get = ->(k) { q.get(k) }
    %w[kharn_first_patrol kharn_oath_muster kharn_oath_trenches].each { |k| c.quest_log["completed"][get.(k).key] = 1 }
    assert_nil q.refusal(c, get.("kharn_oath_hammer"))
    assert_nil q.refusal(c, get.("kharn_oath_shield"))
    refute_nil q.refusal(c, get.("kharn_oath_crown")), "the finale waits for an oath"
    @world.place_character(c, @world.room("ad_kharn:war_council"))
    marshal = @world.room("ad_kharn:war_council").npcs.find { |n| n.proto_id == "ad_kharn:war_marshal" }
    q.accept(c, get.("kharn_oath_hammer"), giver: marshal)
    boss = @world.spawn("ad_catalog:bastion_breaker", into: @world.room("ad_contested:broken_bastion"))
    q.note_kill(c, boss.proto_id)
    q.complete(c, get.("kharn_oath_hammer"), giver: marshal)
    assert c.flag?("ad_oath_sworn")
    assert_match(/you chose The Iron Oath: The Hammer instead/, q.refusal(c, get.("kharn_oath_shield")), "the shield is closed")
    assert_nil q.refusal(c, get.("kharn_oath_crown"))
    # a contract
    @world.place_character(c, @world.room("ad_kharn:ashsteel_foundry"))
    foreman = @world.room("ad_kharn:ashsteel_foundry").npcs.find { |n| n.proto_id == "ad_kharn:foundry_foreman" }
    contract = get.("kharn_iron_contract")
    q.accept(c, contract, giver: foreman)
    12.times { @world.spawn("ad_catalog:iron_ore", into: c) }
    have = c.items.select { |i| i.proto_id == "ad_catalog:iron_ore" }.sum { |i| YamiMUD::Gear::ItemData.qty(i) }
    assert_equal 12, have
    assert_operator c.items.count { |i| i.proto_id == "ad_catalog:iron_ore" }, :<, 12, "stacked"
    q.complete(c, contract, giver: foreman)
    assert_equal 2, c.items.select { |i| i.proto_id == "ad_catalog:iron_ore" }.sum { |i| YamiMUD::Gear::ItemData.qty(i) },
                 "exactly ten taken from a stack (1.0.9 counted a stack as one ore)"
    assert_match(/can be taken again in 30 minute/, q.refusal(c, contract))
    # a hidden quest: the archivist offers it only to someone who found the vault
    archivist_room = @world.room("ad_hollowmere:scriptorium")
    @world.place_character(c, archivist_room)
    arch = archivist_room.npcs.find { |n| n.proto_id == "ad_hollowmere:archivist" }
    refute(q.offered_by(c, arch).any? { |x| x.id == "hollow_cartographers_secret" })
    @world.move_actor(c, @world.room("ad_ruins:cartographers_vault"))
    assert c.flag?("ad_found_cartographers_vault")
    @world.place_character(c, archivist_room)
    assert(q.offered_by(c, arch).any? { |x| x.id == "hollow_cartographers_secret" })
  end

  # The campaign's flags come from play: crafting, building, companions,
  # vehicles, heirlooms, war objectives.
  def test_flags_are_set_by_what_happens
    ad_boot
    c = ad_char("Doer")
    item = @world.spawn("ad_catalog:rail_carbine", into: c)
    @engine.events.publish(:item_crafted, actor: c, recipe: "x", outcome: nil, items: [item], job: "j")
    assert c.flag?("ad_crafted_rail_carbine")
    @engine.events.publish(:companion_acquired, companion: nil, owner: c, template: "ad_glowwing", source: "tame")
    assert c.flag?("ad_companion_glowwing")
    @engine.events.publish(:companion_evolved, companion: nil, owner: c, from: "a", to: "b", evolution: "e")
    assert c.flag?("ad_companion_evolved")
    v = @world.spawn("ad_catalog:recon_mech", into: @world.room("ad_kharn:mech_gantry"))
    @engine.events.publish(:vehicle_bought, actor: c, vehicle: v, price: 1, currency: "drams")
    assert c.flag?("ad_vehicle_recon_mech")
    assert c.flag?("ad_vehicle_mech")
    heir = c.items.find { |i| i.props&.dig("ad_heirloom") }
    @engine.events.publish(:advancement_tier_reached, actor: c, item: heir, track: "t", tier: 1, name: "n", level: 2)
    assert c.flag?("ad_heirloom_advanced")
    @engine.events.publish(:construction_completed, project: "p", structure: "s", blueprint: "ad_watch_tower", kind: "new", owner: "c:#{c.id}", by: c.id)
    assert c.flag?("ad_built_ad_watch_tower")
  end

  # Abilities, environment, resistances, phases, drains, and the world
  # bosses' spawn conditions.
  def test_encounter_mechanics
    ad_boot
    golem = @world.spawn("ad_catalog:shardfall_golem", into: @world.room("ad_contested:shardfall_plateau"))
    @rpg.ensure_stats(golem)
    assert_in_delta 1.4, pack_const(:ADEncounters).taken(golem, "blunt"), 0.001
    assert_in_delta 0.5, pack_const(:ADEncounters).taken(golem, "energy"), 0.001
    scout = ad_char("Scout")
    @world.place_character(scout, golem.room)
    out = act(scout, "study golem")
    assert_match(/regional boss: two to four/, out)
    assert_match(/Vulnerable to blunt/, out)
    assert_match(/Shrugs off .*energy/, out)
    shade = @world.spawn("ad_catalog:obelisk_shade", into: @world.room("ad_ruins:obelisk_court"))
    env = @engine.environment
    env.set_time(env.calendar_for(shade.room).id, hour: 0)
    assert_in_delta 1.3, pack_const(:ADEncounters).dealt(@api, shade, shade.room), 0.001, "stronger at night"
    env.set_time(env.calendar_for(shade.room).id, hour: 12)
    assert_in_delta 0.8, pack_const(:ADEncounters).dealt(@api, shade, shade.room), 0.001, "weaker by day"
    # phases: once each, adds summoned, a temporary bonus, reset when whole again
    bb = @world.spawn("ad_catalog:bastion_breaker", into: @world.room("ad_contested:broken_bastion"))
    @rpg.ensure_stats(bb)
    max = @rpg.resource_max(bb, :health)
    str = @rpg.value(bb, "strength")
    @rpg.set_resource(bb, :health, max * 0.6)
    pack_const(:ADEncounters).phases!(@api, bb)
    adds = @world.npcs.select { |n| n["ad_summoned_by"] == bb.id }
    assert_equal 2, adds.size
    pack_const(:ADEncounters).phases!(@api, bb)
    assert_equal 2, @world.npcs.count { |n| n["ad_summoned_by"] == bb.id }, "once"
    @rpg.set_resource(bb, :health, max * 0.2)
    pack_const(:ADEncounters).phases!(@api, bb)
    assert_operator @rpg.value(bb, "strength"), :>, str, "enraged"
    @rpg.set_resource(bb, :health, max)
    pack_const(:ADEncounters).phases!(@api, bb)
    assert_nil bb["ad_phases_done"]
    assert_empty(@world.npcs.select { |n| n["ad_summoned_by"] == bb.id && n.world })
    assert_in_delta str, @rpg.value(bb, "strength"), 0.01
    # world bosses: players online, rivals, day phase
    sands = @world.room("ad_wastes:sinking_sands")
    colossus = @world.prototype("ad_catalog:colossus_of_the_shifting_sands")
    assert_match(/too few players/, pack_const(:ADEncounters).spawn_refusal(@api, colossus, sands))
    3.times { |i| ad_char("Online#{i}") }
    env.set_time(env.calendar_for(sands).id, hour: 0)
    @world.spawn("ad_catalog:ashmaw", into: sands) unless sands.npcs.any? { |n| n.proto_id == "ad_catalog:ashmaw" }
    assert_match(/rival/, pack_const(:ADEncounters).spawn_refusal(@api, colossus, sands))
    sands.npcs.select { |n| n.proto_id == "ad_catalog:ashmaw" }.each { |n| @world.destroy(n) }
    assert_nil pack_const(:ADEncounters).spawn_refusal(@api, colossus, sands)
    env.set_time(env.calendar_for(sands).id, hour: 12)
    if %w[sandstorm].include?(env.weather(sands).to_s)
      assert_nil pack_const(:ADEncounters).spawn_refusal(@api, colossus, sands)
    else
      assert_match(/waits for night or sandstorm/, pack_const(:ADEncounters).spawn_refusal(@api, colossus, sands))
    end
  end

  # Healers and defenders share a boss's reward: the ad_encounter policy
  # counts damage taken from it and support given to allies in the fight.
  # The boss is fought at its own strength (three prepared strikers, the
  # number it is made for), and the healer never strikes it: Shared Breath
  # (stamina) and Font of Life (wounds), used in the fight.
  def test_support_and_defence_are_recognised
    ad_boot
    room = @world.room("ad_caverns:geode_hall")
    strikers = %w[Striker Second Third].map { |n| prepare!(ad_char(n)) }
    healer = prepare!(ad_char("Healer", civ: "veiled_covenant", profs: %w[healing biological_manipulation]))
    assert known?(healer, "ad_shared_breath"), "a starting technique"
    (strikers + [healer]).each { |x| @world.place_character(x, room) }
    # one party: the healer's allies
    party = @engine.parties.create(strikers.first)
    (strikers.drop(1) + [healer]).each { |x| @engine.parties.join!(party, x, via: "test") }
    assert @c.ally?(healer, strikers.first)
    boss = room.npcs.find { |n| n.proto_id == "ad_catalog:crystal_tyrant" } || @world.spawn("ad_catalog:crystal_tyrant", into: room)
    @rpg.ensure_stats(boss)
    assert_equal @rpg.resource_max(boss, :health), @rpg.resource_value(boss, :health), "at full strength"
    got = []
    @engine.events.subscribe(:combat_reward_distributed) { |e| got << e if e[:victim].equal?(boss) }
    refute @c.note_support(healer, healer, 40), "healing oneself isn't support"
    # (an advanced healer: Font of Life, the healing proficiency's Adept technique, heals allies' wounds)
    @rpg.set_base(healer, :restoration, 500) # (the healing proficiency's skill, practised to Adept)
    @rpg.learn_technique(healer, "ad_font_of_life", force: true)
    harm_done = false
    last = nil
    used = 0
    until got.any? || @t > 900
      strikers.each do |x|
        next if @c.engaged?(x) || !boss.world || !@c.send(:alive?, x)

        # (a boss that moves off is followed, as players would)
        [x, healer].each { |y| @world.move_actor(y, boss.room) } unless x.room.equal?(boss.room)
        @c.engage(x, boss)
        @c.act(x, "attack", target: boss)
      end
      harm_done ||= strikers.any? { |x| @rpg.resource_value(x, :health).to_f < @rpg.resource_max(x, :health).to_f }
      if @c.engagement_of(boss) && (@t - (last ||= -100)) >= 5
        begin
          @c.act(healer, harm_done ? "ad_font_of_life" : "ad_shared_breath")
          used += 1
        rescue YamiMUD::ValidationError => e
          raise unless e.message.include?("isn't ready yet") # (as a player would, they try again shortly)
        end
        last = @t
      end
      run_for(2)
    end
    refute_empty got, "three prepared strikers bring the boss down"
    assert_operator used, :>=, 1
    e = got.first
    assert_includes e[:shares].keys, healer.id, "the healer shares without striking a blow: #{e[:contribution]}"
    assert_equal 0, e[:contribution][healer.id]["damage"].to_f
    assert_operator e[:contribution][healer.id]["support"], :>, 0, e[:contribution].inspect
    strikers.each { |x| assert_operator e[:contribution][x.id]["damage"].to_f, :>, 0 }
  end

  # (1.0.11) A buff refreshed on an ally who already has it is no new
  # support: the Bulwark of Kharn cast three times counts once.
  def test_refreshing_a_buff_is_support_once
    ad_boot
    room = @world.room("ad_wastes:old_highway")
    a, b = %w[Shield Ally].map { |n| prepare!(ad_char(n)) }
    [a, b].each { |x| @world.place_character(x, room) }
    party = @engine.parties.create(a)
    @engine.parties.join!(party, b, via: "test")
    foe = @world.spawn("ad_catalog:highway_bandit", into: room)
    @c.engage(b, foe)
    t = @rpg.technique!("ad_bulwark_of_kharn")
    act = Struct.new(:targets, :id).new([], "t1")
    3.times { @rpg.technique_effect(a, act, t, t.effects.first) }
    pts = @c.engagement_of(b).support[a]&.[](b)&.[]("aid").to_f
    assert_equal YamiMUD::RPG::SkillService::SUPPORT_EFFECT_POINTS.to_f, pts, "once, not three times"
  end
end
