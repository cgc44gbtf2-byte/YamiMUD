# frozen_string_literal: true

# Builds Ashen Dominion's seed areas (content/ashen_dominion/world/*.json)
# from the pack's data files, so that the world is defined in one place
# (data/*.yml) and the JSON is never edited by hand.
#
#   ruby contrib/ashen_dominion/build_world.rb           # write the files
#   ruby contrib/ashen_dominion/build_world.rb --check   # exit 1 if they are stale
#
# Seed areas are copied into a server's data directory only once (the
# first boot that sees them); after that the world is the Studio's. See
# docs/games/ASHEN_DOMINION.md for how to roll out a changed world.

require "json"
require "yaml"
require "fileutils"
require "digest"

module AshenWorld
  ROOT = File.expand_path("../..", __dir__)
  PACK = File.join(ROOT, "content", "ashen_dominion")
  DATA = File.join(PACK, "data")
  OUT = File.join(PACK, "world")
  CATALOG = "ad_catalog"
  OPPOSITE = { "north" => "south", "south" => "north", "east" => "west", "west" => "east", "up" => "down", "down" => "up",
               "northeast" => "southwest", "southwest" => "northeast", "northwest" => "southeast",
               "southeast" => "northwest" }.freeze

  module_function

  def load(name) = YAML.safe_load_file(File.join(DATA, "#{name}.yml"), aliases: false)

  def data
    @data ||= begin
      enc = load("encounters")
      items = load("items").merge(enc["items"]) { |g, _, _| problem!("item group #{g} is defined twice") }
      items = items.merge(load("equipment_sets")["items"]) { |g, _, _| problem!("item group #{g} is defined twice") } # (1.0.12)
      items = items.merge(load("progression")["items"]) { |g, _, _| problem!("item group #{g} is defined twice") } # (1.0.13)
      {
        world: merged_world, creatures: merged_creatures(enc), items: items, heirlooms: load("heirlooms"),
        companions: load("companions").merge("frontier" => load("companions_frontier"), "rare" => enc["companions"]),
        vehicles: load("vehicles"), outfitting: load("outfitting"), proficiencies: load("proficiencies"), civs: load("civilizations"), settings: load("settings"),
        paths: load("companion_paths") # (1.0.13)
      }
    end
  end

  # creatures.yml with encounters.yml (1.0.10) merged in: new creatures,
  # the encounter fields of earlier ones (enhance), and their loot tables.
  def merged_creatures(enc = load("encounters"))
    base = load("creatures")
    # (1.0.13) the allies techniques summon (data/progression.yml)
    Hash(load("progression")["creatures"]).each do |id, c|
      problem!("creature #{id} is defined twice") if base["creatures"].key?(id)
      base["creatures"][id] = c
    end
    enc["creatures"].each do |id, c|
      problem!("creature #{id} is defined twice") if base["creatures"].key?(id)
      base["creatures"][id] = c
    end
    enc["enhance"].each do |id, extra|
      c = base["creatures"][id] or problem!("enhance #{id}: no such creature")
      base["creatures"][id] = c.merge(extra)
    end
    enc["loot"].each do |id, t|
      problem!("loot #{id} is defined twice") if base["loot"].key?(id)
      base["loot"][id] = t
    end
    base
  end

  # The authored rooms: world.yml's 75 and the 1.0.9 expansion's 125
  # (1.0.10 adds none: its encounters and quests live in these rooms).
  ROOMS = 200

  # world.yml with world_expansion.yml merged over it: new rooms and new
  # areas, the original rooms' new exits (links), and the expansion's
  # NPCs, shops, quests and dialogues. An expansion may add, never change.
  def merged_world
    base = load("world")
    exp = load("world_expansion")
    exp["areas"].each do |key, area|
      into = (base["areas"][key] ||= area.reject { |k, _| k == "rooms" }.merge("rooms" => {}))
      area["rooms"].each do |rk, r|
        problem!("#{key}:#{rk} is defined twice") if into["rooms"].key?(rk)
        into["rooms"][rk] = r
      end
    end
    Array(exp["links"]).each do |l|
      area, room = l["from"].split(":", 2)
      r = base.dig("areas", area, "rooms", room) or problem!("link from #{l['from']}: no such room")
      exits = (r["exits"] = Hash(r["exits"]).dup)
      problem!("link #{l['from']} #{l['dir']}: the room already has that exit") if exits.key?(l["dir"])
      exits[l["dir"]] = l.slice("hidden", "requires").empty? ? l["to"] : l.slice("hidden", "requires").merge("to" => l["to"])
    end
    %w[npcs shops quests dialogues].each do |k|
      Hash(exp[k]).each_key { |id| problem!("#{k} #{id} is defined twice") if Hash(base[k]).key?(id) }
      base[k] = Hash(base[k]).merge(Hash(exp[k]))
    end
    # (1.0.10) the campaign's givers and quests, and every NPC and creature
    # placed in existing rooms (placements; encounters.yml `place`)
    camp = load("campaigns")
    %w[npcs quests].each do |k|
      Hash(camp[k]).each_key { |id| problem!("#{k} #{id} is defined twice") if Hash(base[k]).key?(id) }
      base[k] = Hash(base[k]).merge(Hash(camp[k]))
    end
    # (1.0.12) the equipment sets' merchants, quest givers and quests
    sets = load("equipment_sets")
    %w[npcs shops quests].each do |k|
      Hash(sets[k]).each_key { |id| problem!("#{k} #{id} is defined twice") if Hash(base[k]).key?(id) }
      base[k] = Hash(base[k]).merge(Hash(sets[k]))
    end
    places = Hash(camp["placements"]).to_a + Hash(sets["placements"]).to_a
    load("encounters")["creatures"].each { |id, c| Array(c["place"]).each { |room| places << [room, [id]] } }
    places.each do |ref, npcs|
      area, room = ref.split(":", 2)
      r = base.dig("areas", area, "rooms", room) or problem!("placement in #{ref}: no such room")
      r["npcs"] = Array(r["npcs"]) + Array(npcs)
    end
    base
  end

  def currency = data[:settings]["currency"]

  def cat(id) = "#{CATALOG}:#{id}"

  # Every catalog item, by id.
  def items = data[:items].values.reduce({}, :merge)

  def problem!(msg) = raise(ArgumentError, "build_world: #{msg}")

  # -- rooms -------------------------------------------------------------------------------------
  def full_ref(area, ref) = ref.include?(":") ? ref : "#{area}:#{ref}"

  def rooms_of(area_key, area)
    area["rooms"].map do |key, r|
      props = {}
      props["danger"] = r["danger"] || 0
      props["aether"] = r["aether"] if r["aether"]
      props["hazards"] = r["hazards"] if r["hazards"]
      props["water_source"] = r["water"] if r["water"]
      props["fuel_price"] = r["fuel_price"] if r["fuel_price"]
      props["ad_home"] = true if r["home"]
      props["ad_capital"] = area["civ"] if area["civ"]
      attrs = { "terrain" => r["terrain"] }
      attrs["indoors"] = true if r["indoors"]
      attrs["size"] = r["size"] if r["size"]
      {
        "kind" => "room", "id" => "#{area_key}:#{key}", "name" => r["name"], "description" => r["description"].to_s.strip,
        "keywords" => [], "flags" => Array(r["flags"]), "props" => props, "exits" => [], "attrs" => attrs
      }
    end
  end

  # Exits from the data, plus the way back. Returns { room id => room }.
  def link!(rooms)
    by_id = rooms.to_h { |r| [r["id"], r] }
    data[:world]["areas"].each do |area_key, area|
      area["rooms"].each do |key, r|
        Hash(r["exits"]).each do |dir, spec|
          spec = { "to" => spec } if spec.is_a?(String)
          from = "#{area_key}:#{key}"
          to = full_ref(area_key, spec["to"])
          problem!("#{from} #{dir}: no room #{to}") unless by_id[to]
          flags = spec["hidden"] ? ["hidden"] : []
          add_exit(by_id, from, dir, to, flags, spec["requires"])
          add_exit(by_id, to, OPPOSITE.fetch(dir), from, flags) unless spec["oneway"]
        end
      end
    end
    by_id
  end

  def add_exit(by_id, from, dir, to, flags, requires = nil)
    exits = by_id[from]["exits"]
    if (old = exits.find { |e| e["direction"] == dir })
      problem!("#{from} has two exits #{dir} (#{old['to']}, #{to})") unless old["to"] == to
      return
    end
    exit = { "direction" => dir, "to" => to, "flags" => flags }
    exit["requires"] = Array(requires) if requires
    exits << exit
  end

  # -- prototypes --------------------------------------------------------------------------------
  def item_proto(id, it)
    gear = (it["gear"] || {}).dup
    gear["props"] = gear["props"].merge(it["props"] || {}) if gear["props"] && it["props"]
    data = { "name" => it["name"], "keywords" => it["keywords"], "description" => it["description"], "value" => it["value"].to_i, "gear" => gear }
    data["props"] = it["props"] if it["props"]
    data["flags"] = it["flags"] if it["flags"]
    data["writable"] = it["writable"] if it["writable"]
    data["capacity"] = it["capacity"] if it["capacity"]
    data["reveals"] = it["reveals"] if it["reveals"]
    { "id" => cat(id), "kind" => "item", "data" => data.compact }
  end

  def heirloom_proto(civ, id, h)
    gear = h["gear"].dup
    gear["tags"] = (Array(gear["tags"]) + ["heirloom", civ, "heirloom_#{h['kind']}"]).uniq
    gear["bind"] = { "mode" => "character", "on" => "acquire" }
    gear["no_trade"] = true
    gear["no_drop"] = true
    gear["no_destroy"] = true
    gear["unique"] = "owner"
    gear["rarity"] ||= "legendary"
    props = { "ad_heirloom" => { "civilization" => civ, "kind" => h["kind"] } }
    props["ad_flags"] = h["flags"] if h["flags"]
    { "id" => cat(id), "kind" => "item",
      "data" => { "name" => h["name"], "keywords" => h["keywords"], "description" => h["description"].to_s.strip, "value" => h["value"].to_i,
                  "gear" => gear, "props" => props } }
  end

  # (1.0.13) A companion's evolved forms, each with its own look: its own
  # evolution ("cf_<id>_evolved") and its path's ("cf_<id>_<path>"; a key
  # is at most 32 characters).
  def evolved_protos(id, c)
    pc = data[:paths]["companions"][id] or problem!("companion #{id}: no evolution path (companion_paths.yml)")
    own = c.merge("name" => c.dig("evolves", "to"), "description" => pc["look"])
    path = c.merge("name" => pc.dig("path", "to"), "description" => pc.dig("path", "look"))
    [companion_proto(id, own, "#{id}_evolved", prefix: "cf"), companion_proto(id, path, "#{id}_#{pc.dig('path', 'path')}", prefix: "cf")]
  end

  def companion_proto(id, c, as = id, prefix: "companion")
    anatomy = c["category"] == "construct" ? "machine" : "quadruped"
    natural = c["category"] == "construct" ? nil : "natural:bite"
    combat = { "behavior" => "defensive", "anatomy" => anatomy }
    combat["natural"] = natural if natural
    { "id" => cat("#{prefix}_#{as}"), "kind" => "npc",
      "data" => { "name" => "#{%w[a e i o u].include?(c['name'][0].downcase) ? 'an' : 'a'} #{c['name'].downcase}",
                  "keywords" => c["name"].downcase.split + [id.split("_").last], "description" => c["description"],
                  "resources" => { "health" => { "max" => 60 } }, "combat" => combat,
                  "layout" => c["category"] == "construct" ? "machine" : "quadruped",
                  "props" => { "ad_companion" => id } } }
  end

  # (1.0.10) Encounter sizes, tuned in headless simulation against
  # prepared characters (test_ashen_dominion_balance.rb): an elite is one
  # prepared character's fight or two's; a regional boss two to four's (an
  # advanced character alone, rarely); a world boss four to six's.
  # Health is the tier's times RANK_HEALTH; statistics the tier's plus RANK_STATS.
  RANK_HEALTH = { "elite" => 0.5, "boss" => 0.7, "world_boss" => 0.6 }.freeze
  RANK_STATS = { "elite" => -6, "boss" => -6, "world_boss" => -12 }.freeze

  def creature_proto(id, c)
    tier = data[:creatures]["tiers"][c["tier"]] or problem!("creature #{id}: no tier #{c['tier']}")
    stats = %w[strength speed durability reflexes perception energy_control ability_output intelligence]
            .to_h { |s| [s, [tier["stats"] + RANK_STATS.fetch(c["rank"].to_s, 0) + c.dig("stats", s).to_i, 1].max] }
    # (1.0.10) encounters: own behaviour, special abilities used in turn with
    # the basic attack, contribution-based rewards (lib/encounters.rb)
    aggressive = c.key?("aggressive") ? c["aggressive"] : (c["rank"] && !%w[defensive territorial cautious].include?(c["behavior"]))
    combat = { "behavior" => c["behavior"] || "aggressive", "aggressive" => aggressive ? true : false, "reward" => "ad_encounter" }
    combat["natural"] = "natural:#{c['natural']}" if c["natural"]
    combat["anatomy"] = c["anatomy"] if c["anatomy"]
    actions = (c["natural"] ? [c["natural"]] : []) + Array(c["abilities"])
    actions.unshift("attack") if !c["natural"] && !Array(c["abilities"]).empty?
    combat["actions"] = actions unless actions.empty?
    props = { "ad_kind" => c["kind"], "ad_rank" => c["rank"] || "normal", "ad_tier" => c["tier"] }
    props["boss"] = true if %w[boss world_boss].include?(c["rank"])
    props["ad_machine"] = true if c["kind"] == "machine" || c["machine"]
    props["ad_faction"] = c["faction"] if c["faction"]
    if c["summon"] # (1.0.13) a summoned ally: never placed, drops and rewards nothing
      props["ad_summon"] = true
      combat["reward"] = "ad_summon"
    end
    enc = c.slice("env", "resist", "phases", "spawn", "lore").reject { |_, v| v.nil? || v.empty? }
    props["ad_encounter"] = enc unless enc.empty?
    health = (tier["health"] * (c["health"] || RANK_HEALTH.fetch(c["rank"].to_s, 1)).to_f).round
    data = { "name" => c["name"], "keywords" => c["keywords"], "description" => c["description"], "stats" => stats,
             "resources" => { "health" => { "max" => health } }, "combat" => combat, "props" => props }
    data["loot"] = "ad_#{c['loot']}" if c["loot"]
    data["route"] = { "rooms" => c["route"]["rooms"], "interval" => c["route"]["interval"] || 90, "mode" => "pingpong" } if c["route"]
    data["equip"] = c["equip"].map { |i| cat(i) } if c["equip"]
    data["layout"] = c["layout"] || c["anatomy"] if c["layout"] || c["anatomy"] # (1.0.13: a machine is hit as one, dressed as a construct)
    data["flags"] = ["boss"] if props["boss"]
    { "id" => cat(id), "kind" => "npc", "data" => data }
  end

  def vehicle_proto(id, v)
    veh = { "category" => v["category"], "movement" => v["movement"], "power" => v["power"], "control" => v["control"],
            "damage" => v["damage"], "sensors" => v["sensors"] || "vehicle", "mass" => v["mass"], "cargo" => v["cargo"],
            "positions" => v["positions"], "price" => v["price"], "requires" => v["requires"] }.compact
    data = { "name" => v["name"], "keywords" => v["keywords"], "description" => v["description"], "stat_profile" => v["profile"],
             "layout" => v["layout"], "combat" => { "anatomy" => v["profile"] == "mech" ? "mech" : "ground_vehicle" }, "vehicle" => veh }
    data["equip"] = v["equip"].map { |i| cat(i) } if v["equip"]
    data["stats"] = v["stats"] if v["stats"]
    { "id" => cat(id), "kind" => "vehicle", "data" => data }
  end

  STATION_NAMES = { "forge" => "a roaring forge", "fabricator" => "a fabricator", "refinery" => "a refinery column",
                    "med_station" => "a medical station", "cyber_bench" => "a cybernetics bench",
                    "aether_infuser" => "an aether infuser" }.freeze

  def station_proto(type)
    { "id" => cat("station_#{type}"), "kind" => "item",
      "data" => { "name" => STATION_NAMES.fetch(type), "keywords" => type.split("_") + ["station"],
                  "description" => "A fixed crafting station (#{type.tr('_', ' ')}). 'recipes' shows what can be made here.",
                  "flags" => ["no_take"], "gear" => { "category" => "tool", "weight" => 500, "station" => { "type" => type } } } }
  end

  def service_proto(area_key, id, n)
    data = { "name" => n["name"], "keywords" => n["keywords"], "description" => n["description"] }
    data["dialogue"] = n["dialogue"] if n["dialogue"]
    data["flags"] = ((n["protected"] ? ["protected"] : []) + Array(n["flags"])).uniq
    data.delete("flags") if data["flags"].empty?
    data["props"] = { "ad_service" => n.slice("trainer", "bank", "storage", "stable", "mender", "shop", "vehicles", "companions").compact }
    if n["dummy"]
      data["resources"] = { "health" => { "max" => 500 } }
      data["combat"] = { "behavior" => "passive", "aggressive" => false }
      data["stats"] = { "durability" => 30, "reflexes" => 1, "speed" => 1 }
      data["props"]["no_practice"] = false
    end
    { "id" => "#{area_key}:#{id}", "kind" => "npc", "data" => data }
  end

  # -- records ---------------------------------------------------------------------------------------
  def shop_record(id, s, keeper, room)
    stock = Array(s["sells"]).to_h { |i| [cat(i), 20] }
    rec = { "name" => s["name"], "keeper" => keeper, "room" => room, "sells" => Array(s["sells"]).map { |i| cat(i) },
            "buys" => Array(s["buys"] || s["sells"]).map { |i| cat(i) }, "currency" => currency, "wallet" => 20_000,
            "stock" => stock, "max_stock" => 60, "restock_every" => 600, "restock_amount" => 5,
            "markup" => s["markup"] || 1.0, "markdown" => s["markdown"] || 0.4, "haggle" => 5,
            "discounts" => [{ "name" => "a good haggler", "requires" => ["flag:ad_bargainer"], "percent" => "10" }] }
    rec["pricing"] = s["pricing"] if s["pricing"]
    [id, rec]
  end

  def vehicle_shop_record(id, vehicles, keeper, room)
    rec = { "name" => "Vehicles for sale", "keeper" => keeper, "room" => room, "sells" => vehicles.map { |v| cat(v) },
            "buys" => [], "currency" => currency, "wallet" => 50_000, "stock" => vehicles.to_h { |v| [cat(v), 3] },
            "max_stock" => 5, "restock_every" => 3600, "restock_amount" => 1, "markup" => 1.0 }
    [id, rec]
  end

  # (1.0.10: "repeatable" was left out before, so no quest repeated in play)
  def quest_record(q, giver)
    { "name" => q["name"], "giver" => giver, "summary" => q["summary"], "objectives" => q["objectives"],
      "requires" => q["requires"], "rewards" => q["rewards"], "repeatable" => q["repeatable"] ? true : nil,
      "reset" => q["reset"], "branch" => q["branch"], "branch_lock" => q["branch_lock"] }.compact
  end

  # -- areas ------------------------------------------------------------------------------------------
  def build
    w = data[:world]
    all_rooms = w["areas"].flat_map { |k, a| rooms_of(k, a) }
    by_id = link!(all_rooms)
    problem!("expected #{ROOMS} rooms, the data has #{by_id.size}") unless by_id.size == ROOMS

    npc_area = {}
    out = {}
    w["areas"].each do |area_key, area|
      protos = []
      resets = []
      records = { "shop" => {}, "quest" => {}, "dialogue" => {} }
      used = {}
      area["rooms"].each do |key, r|
        room = "#{area_key}:#{key}"
        if r["station"]
          resets << { "id" => "station_#{key}", "type" => "item", "proto" => cat("station_#{r['station']}"), "room" => room, "limit" => 1 }
        end
        Array(r["items"]).each do |it|
          problem!("#{room}: unknown item #{it}") unless items[it]
          resets << { "id" => "#{it}_#{key}", "type" => "item", "proto" => cat(it), "room" => room, "limit" => 1 }
        end
        Array(r["npcs"]).each do |n|
          if (svc = w["npcs"][n])
            protos << service_proto(area_key, n, svc) unless used[n]
            used[n] = true
            proto = "#{area_key}:#{n}"
            npc_area[n] ||= area_key
            resets << { "id" => "#{n}_#{key}", "type" => "npc", "proto" => proto, "room" => room, "limit" => 1 }
            if svc["shop"]
              sid, rec = shop_record(svc["shop"], w["shops"].fetch(svc["shop"]), proto, room)
              records["shop"][sid] = rec
            end
            if svc["vehicles"]
              sid, rec = vehicle_shop_record("#{n}_vehicles", svc["vehicles"], proto, room)
              records["shop"][sid] = rec
            end
          elsif (cr = data[:creatures]["creatures"][n])
            # (1.0.10) named encounters are one of a kind, back after their respawn period
            limit = cr["rank"] ? 1 : 2
            reset = { "id" => "#{n}_#{key}", "type" => "npc", "proto" => cat(n), "room" => room, "limit" => limit }
            reset["respawn"] = cr["respawn"].to_i if cr["respawn"]
            resets << reset
          else
            problem!("#{room}: unknown npc #{n}")
          end
        end
      end
      Hash(w["quests"]).each do |qid, q|
        giver = q["giver"]
        next unless npc_area_for(w, giver) == area_key

        records["quest"][qid] = quest_record(q, "#{area_key}:#{giver}")
      end
      Hash(w["dialogues"]).each do |did, d|
        next unless w["npcs"].any? { |n, s| s["dialogue"] == did && npc_area_for(w, n) == area_key }

        records["dialogue"][did] = d
      end
      records.reject! { |_, v| v.empty? }
      env = area["env"] || {}
      out[area_key] = {
        "format" => 2, "key" => area_key, "name" => area["name"], "builders" => [], "reset_interval" => 600,
        "flags" => Array(area["flags"]), "props" => { "ad_civ" => area["civ"] }.compact, "env" => env,
        "rooms" => by_id.values.select { |r| r["id"].start_with?("#{area_key}:") },
        "prototypes" => protos, "resets" => resets, "records" => records
      }
    end
    out[CATALOG] = catalog
    out[NEWCOMERS] = newcomers(by_id)
    out[DUGOUT] = dugout
    out[OUTFITTERS] = outfitters(by_id)
    out[WORKS] = works(by_id)
    out
  end

  # (1.0.26) The newcomers' guides and training targets (data/newcomers.yml):
  # an area with no rooms of its own, placed in the capitals' rooms by its
  # resets. No expansion names it, so any world seeds it at its next start.
  NEWCOMERS = "ad_welcome"

  def newcomers(by_id)
    n = load("newcomers")
    protos = []
    resets = []
    place = lambda do |id, room|
      problem!("newcomers: no room #{room}") unless by_id[room]
      resets << { "id" => "#{id}_#{room.split(':').last}", "type" => "npc", "proto" => "#{NEWCOMERS}:#{id}", "room" => room, "limit" => 1 }
    end
    n["guides"].each do |id, g|
      protos << { "id" => "#{NEWCOMERS}:#{id}", "kind" => "npc",
                  "data" => { "name" => g["name"], "keywords" => g["keywords"], "description" => g["description"], "flags" => ["protected"],
                              "dialogue" => "ad_#{id}", "greeting" => g["greeting"], "props" => { "ad_service" => { "guide" => g["civ"] } } } }
      place.(id, g["room"])
    end
    rooms = load("assistance")["training"]["rooms"].values
    n["targets"].each do |id, t|
      combat = { "behavior" => t["strikes"] ? "defensive" : "passive", "aggressive" => false, "practice" => true, "anatomy" => "machine" }
      protos << { "id" => "#{NEWCOMERS}:#{id}", "kind" => "npc",
                  "data" => { "name" => t["name"], "keywords" => t["keywords"], "description" => t["description"], "stats" => t["stats"],
                              "resources" => { "health" => { "max" => 100_000 } }, "combat" => combat,
                              "props" => { "ad_training" => id } } }
      rooms.each { |r| place.(id, r) }
    end
    { "format" => 2, "key" => NEWCOMERS, "name" => n.dig("area", "name"), "builders" => [], "reset_interval" => 600, "flags" => [], "props" => {},
      "env" => {}, "rooms" => [], "prototypes" => protos, "resets" => resets, "records" => {} }
  end

  # -- the outfitters (1.0.36) -------------------------------------------------------------------------------
  OUTFITTERS = "ad_outfitters"

  def ammunition?(id) = !items.dig(id, "gear", "ammo").nil?

  # Every item a proficiency starts with: weapons, their ammunition,
  # armour, then the rest, each cheapest first.
  def starting_kit
    ids = data[:proficiencies].values.grep(Hash).flat_map(&:values).grep(Hash).flat_map { |p| Array(p["kit"]) }
                              .map { |s| s.split("*").first.delete_prefix("ad_catalog:") }.uniq
    ids.each { |i| problem!("outfitting: a kit has the unknown item #{i}") unless items[i] }
    ids.sort_by do |i|
      g = items[i]["gear"] || {}
      [if g["weapon"] then 0 elsif g["ammo"] then 1 elsif %w[armor shield].include?(g["category"].to_s) then 2 else 3 end, items[i]["value"].to_i, i]
    end
  end

  def outfitters(by_id)
    o = data[:outfitting]
    machines = o["vehicles"].map { |id, v| vehicle_proto(id, v).merge("id" => "#{OUTFITTERS}:#{id}") }
    protos = machines.dup
    resets = []
    shops = {}
    stock = starting_kit.to_h { |i| [cat(i), ammunition?(i) ? o["ammunition_stock"] : o["stock"]] }
    o["outfitters"].each do |id, n|
      [n["room"], n["delivery"]].each { |r| problem!("outfitting: no room #{r}") unless by_id[r] }
      protos << { "id" => "#{OUTFITTERS}:#{id}", "kind" => "npc",
                  "data" => { "name" => n["name"], "keywords" => n["keywords"], "description" => n["description"], "flags" => ["protected"],
                              "props" => { "ad_service" => { "shop" => id } } } }
      resets << { "id" => id, "type" => "npc", "proto" => "#{OUTFITTERS}:#{id}", "room" => n["room"], "limit" => 1 }
      shops[id] = { "name" => n["shop"], "keeper" => "#{OUTFITTERS}:#{id}", "room" => n["room"], "delivery" => n["delivery"],
                    "sells" => stock.keys + machines.map { |m| m["id"] }, "buys" => [], "currency" => currency, "wallet" => 20_000,
                    "stock" => stock, "max_stock" => 60, "restock_every" => 600, "restock_amount" => 5, "markup" => 1.0, "haggle" => 5,
                    "discounts" => [{ "name" => "a good haggler", "requires" => ["flag:ad_bargainer"], "percent" => "10" }] }
    end
    { "format" => 2, "key" => OUTFITTERS, "name" => o.dig("area", "name"), "builders" => [], "reset_interval" => 600, "flags" => [], "props" => {},
      "env" => {}, "rooms" => [], "prototypes" => protos, "resets" => resets, "records" => { "shop" => shops } }
  end

  # (1.0.33) A homestead's furnishings (data/homestead.yml), seeded the same way.
  DUGOUT = "ad_dugout"

  def dugout
    h = load("homestead")
    protos = h["items"].map do |id, it|
      p = item_proto(id, it)
      p["id"] = "#{DUGOUT}:#{id}"
      p["data"]["mechanism"] = it["mechanism"] if it["mechanism"]
      p
    end
    { "format" => 2, "key" => DUGOUT, "name" => h.dig("area", "name"), "builders" => [], "reset_interval" => 0, "flags" => [], "props" => {},
      "env" => {}, "rooms" => [], "prototypes" => protos, "resets" => [], "records" => {} }
  end

  # (1.3.0) The Sealed Works (data/works.yml), seeded the same way: rooms of
  # its own, and the hatch and the card that lead there, placed by resets.
  WORKS = "ad_works"

  def works(by_id)
    w = load("works")
    area = w["area"]
    place = ->(ref) { ref.include?(":") ? ref : "#{WORKS}:#{ref}" }
    rooms = w["rooms"].map do |id, r|
      exits = r["exits"].map do |dir, way|
        way = { "to" => way } unless way.is_a?(Hash)
        to = way["to"]
        problem!("works: #{id} #{dir} leads to #{to}, which is no room") unless by_id[place.(to)] || w["rooms"].key?(to)
        { "direction" => dir, "to" => place.(to), "flags" => Array(way["flags"]) }
      end
      { "kind" => "room", "id" => "#{WORKS}:#{id}", "name" => r["name"], "description" => r["description"].strip, "keywords" => [], "flags" => Array(r["flags"]),
        "props" => r["props"] || {}, "exits" => exits, "attrs" => { "terrain" => r["terrain"], "indoors" => true } }
    end
    protos = w["items"].map do |id, it|
      p = item_proto(id, it.merge("description" => it["description"].strip))
      p["id"] = "#{WORKS}:#{id}"
      p["data"]["mechanism"] = it["mechanism"] if it["mechanism"]
      p
    end
    resets = w["places"].map do |id, room|
      problem!("works: no room #{room}") unless by_id[room] || w["rooms"].key?(room.delete_prefix("#{WORKS}:"))
      { "id" => id, "type" => "item", "proto" => "#{WORKS}:#{id}", "room" => room, "limit" => 1 }
    end
    { "format" => 2, "key" => WORKS, "name" => area["name"], "builders" => [], "reset_interval" => 600, "flags" => [], "props" => {},
      "env" => {}, "rooms" => rooms, "prototypes" => protos, "resets" => resets, "records" => {} }
  end

  def npc_area_for(w, npc)
    w["areas"].each { |k, a| return k if a["rooms"].values.any? { |r| Array(r["npcs"]).include?(npc) } }
    nil
  end

  def catalog
    protos = []
    items.each { |id, it| protos << item_proto(id, it) }
    data[:heirlooms].each { |civ, hs| hs.each { |id, h| protos << heirloom_proto(civ, id, h) } }
    data[:companions].each_value { |cs| cs.each { |id, c| protos << companion_proto(id, c) << evolved_protos(id, c) } }
    protos.flatten!
    data[:creatures]["creatures"].each { |id, c| protos << creature_proto(id, c) }
    data[:vehicles].each { |id, v| protos << vehicle_proto(id, v) }
    STATION_NAMES.each_key { |t| protos << station_proto(t) }
    factions = data[:civs].to_h do |id, c|
      rivals = data[:civs].keys - [id]
      [c["faction"], { "name" => c["name"], "ranks" => ["Outsider:-1000", "Known:0", "Trusted:50", "Citizen:150", "Honoured:400", "Exalted:800"],
                       "rivals" => rivals }]
    end
    factions["dune_reavers"] = { "name" => "Dune Reavers", "ranks" => ["Prey:-1000", "Tolerated:0"], "rivals" => data[:civs].keys }
    { "format" => 2, "key" => CATALOG, "name" => "Ashen Dominion catalog (no rooms)", "builders" => [], "reset_interval" => 0,
      "flags" => [], "props" => {}, "env" => {}, "rooms" => [], "prototypes" => protos, "resets" => [],
      "records" => { "faction" => factions } }
  end

  def render(area) = "#{JSON.pretty_generate(area)}\n"

  # -- the expansion manifests ---------------------------------------------------------------------------------
  # What each release adds to a world seeded by an earlier one, as the
  # engine's seed expansion reads it (World::SeedExpansion; bin/yamimud
  # --expand-seeds): the current seeds minus the previous release's seeds
  # (seed_<release>.json, their ids, generated once from that release).
  # 1.0.9's manifest (world/expansions/1.0.9.json) is as 1.0.9 shipped it.
  # From 1.0.10 a manifest also carries repairs: definitions an earlier
  # release seeded (seed_digests.json) that changed since; a world gets the
  # new one only where it still has one of the old ones exactly.
  BASELINE = File.join(__dir__, "seed_1.0.12.json")
  DIGESTS = File.join(__dir__, "seed_digests.json")
  EXPANSION = "1.0.13"
  # (1.0.12) 1.0.11's manifest is as 1.0.11 shipped it: before, it was
  # regenerated, so 1.0.12's gems had been written into it, where a world
  # that had already applied 1.0.11 would never have received them.
  FIXED_MANIFESTS = %w[1.0.9 1.0.10 1.0.11 1.0.12].freeze

  def digest(obj) = Digest::SHA256.hexdigest(JSON.generate(sort_deep(obj)))

  def sort_deep(o)
    case o
    when Hash then o.keys.sort.to_h { |k| [k, sort_deep(o[k])] }
    when Array then o.map { |x| sort_deep(x) }
    else o
    end
  end

  def manifest(built = build)
    base = JSON.parse(File.read(BASELINE))["areas"]
    releases = JSON.parse(File.read(DIGESTS))["releases"]
    adds = {}
    new_areas = []
    built.each do |key, area|
      next if [NEWCOMERS, DUGOUT, OUTFITTERS, WORKS].include?(key) # (1.0.26, 1.0.33, 1.0.36, 1.3.0: every world seeds them by itself)

      old = base[key]
      unless old
        new_areas << key
        next
      end
      a = {}
      rooms = area["rooms"].map { |r| r["id"] } - old["rooms"].keys
      a["rooms"] = rooms unless rooms.empty?
      exits = area["rooms"].select { |r| old["rooms"].key?(r["id"]) }.flat_map do |r|
        r["exits"].reject { |e| old["rooms"][r["id"]].key?(e["direction"]) }.map { |e| { "room" => r["id"], "direction" => e["direction"] } }
      end
      changed = area["rooms"].select { |r| old["rooms"].key?(r["id"]) }.flat_map do |r|
        r["exits"].select { |e| (t = old["rooms"][r["id"]][e["direction"]]) && t != e["to"] }.map { |e| "#{r['id']} #{e['direction']}" }
      end
      problem!("#{EXPANSION} may only add exits: exits changed on #{changed.join(', ')}") unless changed.empty?
      a["exits"] = exits unless exits.empty?
      protos = area["prototypes"].map { |p| p["id"] } - old["prototypes"]
      a["prototypes"] = protos unless protos.empty?
      resets = area["resets"].map { |r| r["id"] } - old["resets"]
      a["resets"] = resets unless resets.empty?
      recs = Hash(area["records"]).to_h { |type, h| [type, h.keys - Array(old.dig("records", type))] }.reject { |_, v| v.empty? }
      a["records"] = recs unless recs.empty?
      rep = repairs(key, area, releases)
      a["repairs"] = rep unless rep.empty?
      adds[key] = a unless a.empty?
    end
    { "format" => 1, "pack" => "ashen_dominion", "name" => EXPANSION, "order" => 13,
      "description" => "The progression framework: weapons and kit for the new proficiencies (scattergun, bow, throwing knives " \
                       "and their ammunition, smithing, chemistry and artificing tools), codices, skill manuals and ancient data " \
                       "cores that teach techniques, research notes, the allies techniques summon, and every companion's two " \
                       "evolved forms (its own and its path's), each with a look of its own; and, for worlds that still hold " \
                       "them exactly as an earlier release seeded them, that release's later definitions.",
      "new_areas" => new_areas.sort, "additions" => adds }
  end

  # Definitions earlier releases seeded that changed since: id => the
  # digests they had in those releases (any of them may be replaced).
  def repairs(key, area, releases)
    out = {}
    { "prototypes" => area["prototypes"].to_h { |p| [p["id"], p] }, "resets" => area["resets"].to_h { |r| [r["id"], r] } }.each do |kind, now|
      now.each do |id, d|
        old = releases.values.filter_map { |rel| rel.dig(key, kind, id) }.uniq
        cur = digest(d)
        next if old.empty? || old.include?(cur) && old.last == cur && old.size == 1

        from = old - [cur]
        (out[kind] ||= {})[id] = from unless from.empty?
      end
    end
    Hash(area["records"]).each do |type, h|
      h.each do |rk, d|
        old = releases.values.filter_map { |rel| rel.dig(key, "records", type, rk) }.uniq
        from = old - [digest(d)]
        ((out["records"] ||= {})[type] ||= {})[rk] = from unless from.empty?
      end
    end
    out
  end

  def manifest_file = File.join(OUT, "expansions", "#{EXPANSION}.json")

  def run(check: false)
    stale = []
    built = build
    outputs = built.to_h { |key, area| [File.join(OUT, "#{key}.json"), render(area)] }
    outputs[manifest_file] = render(manifest(built))
    FIXED_MANIFESTS.each { |n| stale << "expansions/#{n} (missing)" unless File.exist?(File.join(OUT, "expansions", "#{n}.json")) }
    outputs.each do |file, text|
      if check
        stale << File.basename(file, ".json") unless File.exist?(file) && File.read(file) == text
      else
        FileUtils.mkdir_p(File.dirname(file))
        File.write(file, text)
      end
    end
    stale
  end
end

if $PROGRAM_NAME == __FILE__
  check = ARGV.include?("--check")
  stale = AshenWorld.run(check: check)
  if check
    if stale.empty?
      puts "Ashen Dominion world files are up to date."
    else
      warn "Stale world files (run contrib/ashen_dominion/build_world.rb): #{stale.join(', ')}"
      exit 1
    end
  else
    puts "Wrote #{AshenWorld.build.size} areas to #{AshenWorld::OUT}"
  end
end
