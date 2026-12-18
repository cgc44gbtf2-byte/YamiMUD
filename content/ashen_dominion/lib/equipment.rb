# frozen_string_literal: true

# Equipment, crafting and heirloom growth (data/items.yml, heirlooms.yml).
#
# Built on the equipment system (docs/EQUIPMENT.md) and advancement
# (docs/ADVANCEMENT.md): materials, an implant slot, stations and
# disciplines for this setting, recipes from the item catalog, three
# civilization item sets, and Legacy, the resource heirlooms grow with.
# Requirements are classless: statistics and skills, never a civilization.

ITEMS = ADLib.load("items").freeze

# -- materials -------------------------------------------------------------------------------
material :ashsteel, name: "Ashsteel", description: "Iron folded with aetherite ash: dark, hard and springy.", category: :metal,
                    density: 7.2, weight: 0.95, hardness: 8, flexibility: 4, durability: 1.8, value: 4,
                    damage: { fire: { resist: 0.1 } }
material :spirealloy, name: "Spirealloy", description: "A light Collective alloy rolled from scrap and copper.", category: :metal,
                      density: 4.5, weight: 0.6, hardness: 6, flexibility: 5, durability: 1.4, value: 3.5,
                      damage: { lightning: { resist: 0.1 } }
material :whisperglass, name: "Whisperglass", description: "Desert glass charged with aether until it hums.", category: :mineral,
                        density: 2.5, weight: 0.8, hardness: 7, flexibility: 1, durability: 1.0, value: 5,
                        damage: { energy: { resist: 0.15 }, psychic: { resist: 0.1 } }
material :veilsilk, name: "Veilsilk", description: "Moth-silk woven with aether.", category: :organic,
                    density: 0.3, weight: 0.3, hardness: 1, flexibility: 9, durability: 1.0, value: 6,
                    damage: { energy: { resist: 0.1 } }
material :aetherite, name: "Aetherite", description: "Blue crystal of living aether.", category: :mineral,
                     density: 2.4, weight: 0.8, hardness: 7, flexibility: 0, durability: 0.9, value: 15, rarity: :rare,
                     damage: { energy: { resist: 0.2 } }
material :biomass, name: "Cultured tissue", description: "Living, grown material.", category: :organic,
                   density: 1.0, weight: 0.5, hardness: 1, flexibility: 8, durability: 0.8, value: 2

# -- implants ------------------------------------------------------------------------------------
# Implants sit in two implant slots every humanoid has (the body layout
# is redeclared with every slot it had, plus these).
equip_slot :implant, name: "Implant", part: :core, order: 150
configure_body_layout :humanoid do
  %i[head face neck shoulders chest back waist arms wrists hands legs feet primary_hand secondary_hand].each { |s| slot s }
  slot :finger, 2
  slot :accessory, 2
  slot :implant, 2
end
item_category :implant, name: "Implants", equippable: true, slots: [[:implant]], layer: 1, order: 30

# -- crafting: stations and disciplines ----------------------------------------------------------
craft_discipline :fabrication, name: "Fabrication", stations: %w[fabricator]
craft_discipline :robotics, name: "Robotics", stations: %w[fabricator]
craft_discipline :cybernetics, name: "Cybernetics", stations: %w[cyber_bench]
craft_discipline :refining, name: "Refining", stations: %w[refinery]
craft_discipline :aether_infusion, name: "Aether infusion", stations: %w[aether_infuser]
configure_craft_discipline :medicine, stations: %w[workbench alchemy_lab med_station]
configure_craft_discipline :weaponsmithing, stations: %w[forge anvil], tools: %w[hammer]
configure_craft_discipline :armorsmithing, stations: %w[forge anvil], tools: %w[hammer]

station_type :fabricator, name: "Fabricator", disciplines: %w[fabrication robotics], capacity: 2
station_type :cyber_bench, name: "Cybernetics bench", disciplines: %w[cybernetics], capacity: 1
station_type :refinery, name: "Refinery", disciplines: %w[refining], capacity: 3
station_type :aether_infuser, name: "Aether infuser", disciplines: %w[aether_infusion], capacity: 1
station_type :med_station, name: "Medical station", disciplines: %w[medicine], capacity: 2

# Proficiency makes better work (the crafting score; docs/EQUIPMENT.md).
AD_CRAFT_SKILL = { "fabrication" => "manufacturing", "robotics" => "robotics", "cybernetics" => "cybernetics",
                   "refining" => "manufacturing", "aether_infusion" => "energy_manipulation", "medicine" => "medicine",
                   "weaponsmithing" => "engineering", "armorsmithing" => "engineering" }.freeze
craft_score_rule do |actor, recipe, score, api|
  ADHooks.remember(api)
  skill = AD_CRAFT_SKILL[recipe.respond_to?(:[]) ? recipe["discipline"].to_s : ""]
  next score unless skill && actor.is_a?(YamiMUD::Character)

  score + api.rpg.skill_value(actor, skill).to_f / 25.0
rescue StandardError
  score
end

# -- recipes from the catalog -------------------------------------------------------------------
ITEMS.each_value do |group|
  group.each do |id, item|
    r = item["recipe"] or next

    recipe :"ad_#{id}", name: item["name"].sub(/\A(an?|the|a set of|a pair of|a suit of) /, "").then { |n| n[0].upcase + n[1..] } do
      discipline r["discipline"].to_sym
      station r["station"].to_sym
      duration r["seconds"] || 20
      Array(r["inputs"]).each { |proto, qty| input item: "ad_catalog:#{proto}", qty: qty }
      output item: "ad_catalog:#{id}", qty: r["count"] || 1
    end
  end
end

# -- item sets -------------------------------------------------------------------------------------
item_set :bastion_warplate do
  name "Bastion Warplate"
  description "The panoply of a Kharn rampart-warden."
  mode :cumulative
  piece "ad_catalog:ashsteel_longsword", name: "Blade"
  piece %w[ad_catalog:kite_barrier ad_catalog:energy_bulwark], name: "Shield"
  piece %w[ad_catalog:dominion_plate ad_catalog:vanguard_powersuit], name: "Plate"
  piece "ad_catalog:kharn_dustcloak", name: "Cloak"
  bonus 2, mods: [{ stat: :durability, op: :add, value: 3 }]
  bonus 4, mods: [{ stat: :strength, op: :add, value: 3 }]
end
item_set :veilwalker do
  name "Veilwalker"
  description "What a Covenant pilgrim wears into the deep desert."
  mode :cumulative
  piece "ad_catalog:covenant_veilwrap", name: "Veil"
  piece "ad_catalog:focus_crystal", name: "Focus"
  piece "ad_catalog:aether_ward_suit", name: "Ward"
  piece "ad_catalog:glassfang_spear", name: "Spear"
  bonus 2, mods: [{ stat: :energy_control, op: :add, value: 2 }]
  bonus 4, mods: [{ stat: :ability_output, op: :add, value: 3 }]
end
item_set :meridian_fieldkit do
  name "Meridian Field Kit"
  description "Standard issue for a Collective field operative."
  mode :cumulative
  piece "ad_catalog:meridian_coolsuit", name: "Coolsuit"
  piece "ad_catalog:composite_vest", name: "Vest"
  piece %w[ad_catalog:meridian_sidearm ad_catalog:arc_pistol], name: "Sidearm"
  piece %w[ad_catalog:optic_implant ad_catalog:reflex_implant], name: "Implant"
  bonus 2, mods: [{ stat: :reflexes, op: :add, value: 2 }]
  bonus 4, mods: [{ stat: :perception, op: :add, value: 3 }]
end

# -- Legacy: how heirlooms grow --------------------------------------------------------------------
# Earned by deeds (bosses, quests, achievements, extraction, crafting,
# trade and companions: settings.yml legacy:) and spent on Lineage, the
# heirloom's own track. Its tiers also need milestones (settings
# legacy.milestones): growth comes from accomplishment, not only payment.
advancement_resource :legacy, name: "Legacy", description: "The weight of your deeds. Your heirloom grows with it.",
                              capacity: 100_000, overflow: :lose, order: 10

LINEAGE_TIERS = (ADLib.setting(:legacy, :tiers) || []).freeze

enhancement :lineage, name: "Lineage", description: "An heirloom remembers what its bearer has done, and grows." do
  kind :refinement
  eligible({ tags: %w[heirloom] })
  max_level(LINEAGE_TIERS.map { |t| t["max"] }.max || 12)
  tiers(LINEAGE_TIERS.map do |t|
    { "key" => t["key"], "name" => t["name"], "description" => t["description"], "min" => t["min"], "max" => t["max"],
      "resources" => { "legacy" => { "type" => "linear", "base" => t["base"], "per" => t["per"] } },
      "requires" => t["milestone"] ? { "ad_milestone" => t["milestone"] } : nil, "scale" => t["scale"] }.compact
  end)
  attribute "weapon.damage", op: :percent, value: 3
  attribute "armor.protection.*", op: :percent, value: 3
  attribute "shield.block", op: :percent, value: 3
  attribute "vehicle.power", op: :percent, value: 4
  level mods: [{ stat: :durability, op: :add, value: 1 }]
  transfer({ allowed: false })
  lifecycle({ on_break: :keep, on_transform: :keep })
end

# Milestones gate Lineage's tiers (data: settings legacy.milestones).
requirement_type :ad_milestone do |entity, value, _spec, api|
  ADLegacy.milestone?(entity, value.to_s, api) || "the #{value} milestone (see 'legacy')"
end

resonance_category :lineage, name: "Lineage", description: "An heirloom and the gear of its civilization, worn together." do
  applies %w[weapon armor shield jewelry accessory implant component]
  points({ per_level: 1, per_tier: 3, tracks: { lineage: 2 } })
  combine :sum
  min_items 1
  threshold 8, name: "Remembered", mods: [{ stat: :perception, op: :add, value: 1 }]
  threshold 20, name: "Honoured", mods: [{ stat: :durability, op: :add, value: 2 }]
  threshold 40, name: "Legendary", mods: [{ stat: :ability_output, op: :add, value: 2 }, { stat: :strength, op: :add, value: 2 }]
end

module ADLegacy
  module_function

  def award(entity, api, amount, why)
    return 0 unless entity.is_a?(YamiMUD::Character) && amount.to_f.positive?

    got = api.gear.award_resource(entity, "legacy", amount.to_f, source: "deeds:#{why}")
    entity.send_text("{bgreen}+#{amount.to_i} Legacy ({x}#{why}{bgreen}).{x}") if entity.session
    got
  rescue StandardError => e
    YamiMUD::Log.warn("[ashen_dominion] legacy #{entity.name}: #{e.message}")
    0
  end

  # The milestones a character has reached (settings legacy.milestones):
  # each is a set of minimums over achievement records and points.
  def progress(entity, api)
    ach = api.achievements
    doc = ach.subject("c:#{entity.id}")
    {
      "achievement_points" => doc ? ach.points_of(doc).to_i : 0,
      "boss_kills" => record(api, entity, "ad_bosses"),
      "rooms_discovered" => record(api, entity, "ad_rooms"),
      "items_crafted" => record(api, entity, "ad_crafted"),
      "resources_gathered" => record(api, entity, "ad_gathered"),
      "world_bosses" => Array(entity["ad_world_bosses"]).size
    }
  rescue StandardError
    {}
  end

  def record(api, entity, id)
    api.achievements.record_value(entity, id).to_i
  rescue StandardError
    0
  end

  def milestone?(entity, key, api)
    need = ADLib.setting(:legacy, :milestones, key) or return false
    have = progress(entity, api)
    need.all? { |k, min| have[k].to_i >= min.to_i }
  end
end
