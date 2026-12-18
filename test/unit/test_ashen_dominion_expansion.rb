# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../ashen_dominion_support"
require_relative "../../contrib/ashen_dominion/build_world"

# Ashen Dominion's 1.0.9 expansion (data/world_expansion.yml, lib/frontier.rb;
# docs/games/ASHEN_DOMINION.md#the-expanded-world): the new content is all
# there, all placed and all usable: NPCs, enemies, quests, items, recipes,
# deposits, machines, companions, vehicles, achievements, the Prism Lock,
# Concord Crossing's protection, its trainer, properties and boards, and the
# encounter sizes the balance intends.
class TestAshenDominionExpansion < Minitest::Test
  include AshenDominionSupport

  EXP = YAML.safe_load_file(File.join(AshenWorld::DATA, "world_expansion.yml"))

  def creatures = ad_data("creatures")["creatures"]
  def new_creatures = creatures.slice(*creatures.keys.drop_while { |k| k != "scrap_vulture" })
  def item_groups = ad_data("items")
  def new_equipment = %w[frontier_supplies frontier_weapons frontier_armor frontier_gadgets].flat_map { |g| item_groups[g].keys }

  def placed?(proto) = @world.areas.values.any? { |a| a.resets.any? { |r| r["proto"] == proto } }

  def test_the_expansion_adds_what_it_promises_and_places_it
    ad_boot
    # 20 service NPCs, each placed somewhere
    assert_operator EXP["npcs"].size, :>=, 20
    EXP["npcs"].each_key do |n|
      assert(@world.areas.values.any? { |a| a.resets.any? { |r| r["proto"].to_s.end_with?(":#{n}") } }, "#{n} is placed")
    end
    # 20 enemy kinds, 10 elites, 4 regional bosses, 1 world boss; every one placed
    ranks = new_creatures.reject { |id, _| id.start_with?("wild_") }.group_by { |_, c| c["rank"] || "normal" }.transform_values(&:size)
    assert_equal({ "normal" => 20, "elite" => 10, "boss" => 4, "world_boss" => 1 }, ranks)
    new_creatures.each_key { |id| assert placed?("ad_catalog:#{id}"), "#{id} is placed" }
    # encounter sizes follow the tiers: normal 1-3 (one player), elites 4,
    # regional bosses 5 (two or three), the world boss 6 (four to six)
    new_creatures.each do |id, c|
      want = { nil => (1..3), "elite" => (4..4), "boss" => (5..5), "world_boss" => (6..6) }[c["rank"]]
      assert_includes want, c["tier"], id
    end
    # 25 quests whose givers stand in the world and whose objectives are real
    assert_equal 25, EXP["quests"].size
    idx = @engine.gameplay.index
    EXP["quests"].each do |qid, q|
      rec = idx.get("quest", qid)
      assert rec, qid
      assert placed?(rec["giver"]), "#{qid}: giver placed"
      q["objectives"].each do |o|
        kind, *ref = o.split(":")
        case kind
        when "visit" then assert @world.room(ref.first(2).join(":")), o
        when "kill", "deliver", "collect", "talk" then assert @world.prototype(ref.first(2).join(":")), o
        when "flag" then assert_equal "ad_prism_attuned", ref.first
        end
      end
    end
    # 40 equipment and consumable items (41 with the lantern every new
    # character carries), at least 20 with recipes the crafting system knows
    assert_equal 41, new_equipment.size
    new_equipment.each { |i| assert @world.prototype("ad_catalog:#{i}"), i }
    recipes = new_equipment.select { |i| item_groups.values.find { |g| g[i] }[i]["recipe"] }
    assert_operator recipes.size, :>=, 20
    recipes.each { |i| assert @g.defs.recipe("ad_#{i}"), "recipe ad_#{i}" }
    # every new item is sold, crafted or dropped somewhere: none is a placeholder
    sold = EXP["shops"].values.flat_map { |s| s["sells"] }
    dropped = ad_data("creatures")["loot"].values.flat_map { |t| Array(t["guaranteed"]).map(&:first) + Array(t["entries"]).map(&:first) }
    (new_equipment + item_groups["frontier_materials"].keys).each do |i|
      assert(sold.include?(i) || dropped.include?(i) || recipes.include?(i), "#{i} can be had")
    end
    # 10+ deposits in the new ground, in rooms that exist
    ex = @engine.extraction.defs
    new_deposits = ex.all(:deposit).values.select { |d| d["room"].to_s.match?(/ad_caverns:|ad_fields:(crystal|blighted|abandoned|pumpjack|aquifer|silicon_dunes|copper_terr)|ad_wastes:(starliner|salvage_heaps)|ad_ruins:sealed|ad_wastes:fallen/) }
    assert_operator new_deposits.size, :>=, 10
    new_deposits.each { |d| assert @world.room(d["room"]), d["id"] }
    %w[ad_mining_drill ad_water_pump ad_salvage_harvester].each { |m| assert ex.machine(m), m }
    # 6 frontier companions, 4 vehicles, 10 achievements, 5 titles
    frontier = ad_data("companions_frontier")
    assert_equal 6, frontier.size
    assert_equal %w[hatch manufacture purchase quest tame], frontier.values.map { |c| c["acquire"]["method"] }.uniq.sort
    frontier.each_key { |id| assert @engine.companions.defs.template("ad_#{id}"), id }
    %w[scout_buggy cargo_hauler tunnel_crawler salvage_walker].each do |v|
      assert @world.prototype("ad_catalog:#{v}"), v
      assert(idx.all("shop").any? { |s| Array(s["sells"]).include?("ad_catalog:#{v}") }, "#{v} is sold")
    end
    ach = ad_data("achievements")
    %w[under_the_sand friend_of_concord spoken_in_light bossbane starfall bounty_hunter contractor errands_of_three_nations voidstone_miner
       tamer_of_the_deep].each { |a| assert ach["achievements"][a], a }
    %w[the_caver concord_friend bossbane skybreaker bounty_hunter].each { |t| assert ach["titles"][t], t }
    # more blueprints than before (the homestead's own, 1.0.7) and the new zones
    assert @engine.construction.defs.zone("ad_palm_lots")
    assert @engine.construction.defs.zone("ad_reach_lines")
  end

  # The Prism Lock: wrong colours burn; the right order lets everyone
  # standing there (and only them) pass.
  def test_the_prism_lock_is_solved_with_the_tablets_colours
    ad_boot
    a = ad_char("Solver")
    b = ad_char("Friend")
    c = ad_char("Latecomer")
    lock = @world.room("ad_ruins:prism_lock")
    [a, b].each { |x| @world.place_character(x, lock) }
    @world.place_character(c, @world.room("ad_ruins:wardens_gate"))
    assert_match(/curtain of white fire/i, act(a, "east"))
    assert_equal lock, a.room
    # the tablets say what to do
    @world.place_character(c, @world.room("ad_ruins:obelisk_court"))
    assert_match(/Sun,\s+then the Eye, then the Serpent/, act(c, "read tablet"))
    @world.place_character(c, @world.room("ad_ruins:lexicon_stacks"))
    assert_match(/Eye: violet/, act(c, "read lexicon"))
    before = @rpg.resource_value(a, :health)
    act(a, "align green violet amber")
    assert_operator @rpg.resource_value(a, :health), :<, before
    refute a.flag?("ad_prism_attuned")
    act(a, "align amber violet green")
    assert a.flag?("ad_prism_attuned")
    assert b.flag?("ad_prism_attuned"), "everyone standing there"
    refute c.flag?("ad_prism_attuned"), "not someone elsewhere"
    act(a, "east")
    assert_equal "ad_ruins:throne_of_ammar", a.room.id
    @world.place_character(c, lock)
    act(c, "east")
    assert_equal lock, c.room, "the way is open only to the attuned"
  end

  # Concord Crossing: no fighting anywhere in it; its trainer teaches
  # anyone; its bank, warehouse, boards and estate clerk work.
  def test_concord_crossing_is_neutral_protected_and_serves_everyone
    ad_boot
    a = ad_char("Kharnite", civ: "iron_dominion")
    b = ad_char("Meridian", civ: "meridian_collective")
    [a, b].each { |x| x["ad_newcomer_until"] = nil }
    @world.rooms.select { |r| r.id.start_with?("ad_frontier:") }.each do |room|
      [a, b].each { |x| @world.place_character(x, room) }
      assert_raises(ValidationError, room.id) { @c.act(a, "attack", target: b) }
    end
    t = @engine.territories.defs.territory("concord_crossing")
    assert_equal "ad_neutral", t["type"].to_s
    assert @engine.economy.defs.bank("concord_bank")
    assert @engine.economy.defs.warehouse("concord_common")
    # the frontier instructor teaches without standing (up to Apprentice)
    tr = @rpg.defs.trainers.values.find { |x| x.id.to_s == "frontier_trainers" }
    assert tr
    assert_nil tr["requires"], "no standing needed"
    assert(tr.skills.values.all? { |s| s["max"].to_i <= 200 })
    # boards
    @world.place_character(a, @world.room("ad_frontier:recruitment_hall"))
    assert_match(/recruitment board/i, act(a, "look board"))
    # property: four homes, listed, with their estate clerks
    %w[ad_officers_terrace ad_quiet_house ad_spire_apartment ad_lodging_house].each do |id|
      prop = @engine.properties.defs.property(id)
      assert prop, id
      prop["rooms"].each { |r| assert @world.room(r), r }
    end
  end

  # Every new character carries a lantern: at night outdoors (and in the
  # caverns) it is what lets them see, and so target, what they fight.
  def test_new_characters_carry_light
    ad_boot
    c = ad_char("Lamp")
    lantern = c.items.find { |i| i.proto_id == "ad_catalog:glow_lantern" }
    assert lantern, "in the kit"
    room = @world.room("ad_wastes:old_highway")
    env = @world.environment
    # Midnight on the room's own calendar: by day the light is already full
    # (light is capped at 100), so only the night shows the lantern's effect.
    env.set_time(env.calendar_for(room).id, hour: 0)
    @world.place_character(c, room)
    with = env.light(room)
    @world.destroy(lantern)
    without = env.light(room)
    assert_operator without, :<, 40, "the waste is dark at midnight"
    assert_operator with, :>=, without + 40, "a carried lantern lights the room"
  end

  # Mechanized extraction: a water pump over the pumpjack aquifer fills its
  # tank while it has fuel.
  def test_a_water_pump_draws_groundwater
    ad_boot
    c = ad_char("Pumper", civ: "meridian_collective", profs: %w[mining prospecting])
    @world.place_character(c, @world.room("ad_fields:pumpjack_field"))
    @world.spawn("ad_catalog:water_pump", into: c)
    3.times { @world.spawn("ad_catalog:fuel_cell", into: c) }
    @g.inventory_changed(c) if @g.enabled?
    act(c, "drop pump")
    assert_match(/install a portable water pump on the pumpjack aquifer/, act(c, "machine install pump"))
    act(c, "machine refuel pump")
    assert_match(/starts up/, act(c, "machine start pump"))
    300.times { advance(10) }
    act(c, "machine collect pump")
    water = c.items.select { |i| i.proto_id == "ad_catalog:condensed_water" }.sum { |i| Gear::ItemData.qty(i) }
    assert_operator water, :>, 0, "the pump drew water"
  end

  # Frontier companions: bought at the menagerie, hatched from an egg, and
  # granted for "A Spark in the Ruins".
  def test_frontier_companions_can_be_had
    ad_boot
    c = ad_char("Keeper", civ: "veiled_covenant")
    @eco.issue(to: c, cur: "drams", amount: 5000, source: "test", force: true)
    co = @engine.companions
    before = co.companions_of(c).size
    co.grant!(c, "ad_sentinel_core", source: "quest")
    assert_equal before + 1, co.companions_of(c).size
    acq = co.defs.acquisition("ad_buy_dune_strider")
    assert_equal %w[ad_frontier:menagerie_keeper], acq["npcs"]
    assert_equal "ad_catalog:raptor_egg", co.defs.acquisition("ad_hatch_ridge_raptor")["egg"]
    assert_equal %w[ad_catalog:wild_glowwing], co.defs.acquisition("ad_tame_glowwing")["targets"]
    assert @world.prototype("ad_catalog:wild_glowwing")
    refute @world.prototype("ad_catalog:wild_glowwing")["combat"]["aggressive"], "a tame target never attacks first"
  end
end
