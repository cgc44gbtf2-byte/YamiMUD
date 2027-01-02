# frozen_string_literal: true

# Universal Equipment, Crafting and Item Set System: the default definitions.
#
# Add "equipment" to game.content_packs to use them. Everything here is an
# example a game may rename, reconfigure or remove from its own pack (listed
# after this one) or in the World Building Studio; the engine defines none
# of it. It deals no damage and resolves no attacks: weapons, armor and
# damage types are data for a later combat system. See docs/EQUIPMENT.md.
#
# The seed area "armory" (world/armory.json) has example items, a forge and
# the Shadowstalker set, made from these definitions.

# -- slots and bodies --------------------------------------------------------------
help_topic :equipment, summary: "Wearing, inspecting, repairing and salvaging gear.",
                       commands: [["equipment", "what you wear (also 'eq')"], ["wear | wield | hold <item>", "put it on, or in hand"], ["remove <item>", "take it off"],
                                  ["inspect <item>", "an item's details"], ["compare <item>", "against what you wear"], ["sets", "the sets you are collecting"],
                                  ["repair <item>", "mend it (a smith repairs for a fee)"], ["salvage <item>", "break down what you no longer need"]],
                       examples: [["compare helm", "is it better?"], ["repair sword", "before it breaks"]],
                       text: <<~TEXT
  Items wear out and can be repaired. Heavy loads slow you down.
  See also: help crafting.
TEXT
help_topic :crafting, summary: "Recipes, stations and crafting jobs.",
                      commands: [["recipes", "what you can make"], ["recipes learn <scroll>", "learn one"], ["craft <recipe> [count]", "start making it"],
                                 ["crafting", "your jobs"], ["craft cancel", "stop one (the materials come back)"],
                                 ["enhance | socket | detach <item>", "improve an item"], ["appraise <item>", "what it is worth"]],
                      examples: [["craft rope 3", "three coils of rope"], ["crafting", "how long they'll take"]],
                      text: <<~TEXT
  Crafting needs the right station and tools; you can keep playing while a
  job runs.
TEXT

{
  head: "Head", face: "Face", neck: "Neck", shoulders: "Shoulders", chest: "Chest", back: "Back",
  waist: "Waist", arms: "Arms", wrists: "Wrists", hands: "Hands", legs: "Legs", feet: "Feet",
  finger: "Finger", accessory: "Accessory"
}.each_with_index do |(id, name), i|
  layers = %i[chest legs feet hands head arms].include?(id) ? 3 : 1
  equip_slot id, name: name, part: id, layers: layers, order: i * 10
end
equip_slot :primary_hand, name: "Primary hand", part: :hands, hand: true, order: 200
equip_slot :secondary_hand, name: "Secondary hand", part: :hands, hand: true, order: 210
equip_slot :tail, name: "Tail", part: :tail, order: 300
equip_slot :core, name: "Core", part: :core, order: 310

body_layout :humanoid do
  name "Humanoid"
  description "Two arms, two legs, a head: the usual."
  %i[head face neck shoulders chest back waist arms wrists hands legs feet primary_hand secondary_hand].each { |s| slot s }
  slot :finger, 2
  slot :accessory, 2
end
body_layout :quadruped do
  name "Four-legged creature"
  %i[head neck back legs feet].each { |s| slot s }
  slot :tail
end
body_layout :machine do
  name "Construct"
  slot :head
  slot :chest
  slot :core
  slot :primary_hand
  slot :secondary_hand
  slot :accessory, 4
end
body_layout :many_armed, inherits: :humanoid, name: "Four-armed humanoid", slots: { primary_hand: 2, secondary_hand: 2, finger: 4 }

# -- categories ---------------------------------------------------------------------
item_category :weapon, name: "Weapons", equippable: true, slots: [[:primary_hand], [:secondary_hand]], layer: 1, order: 1
item_category :armor, name: "Armor", equippable: true, layer: 2, order: 2
item_category :shield, name: "Shields", equippable: true, slots: [[:secondary_hand], [:primary_hand]], layer: 1, order: 3
item_category :accessory, name: "Accessories", equippable: true, slots: [[:accessory]], layer: 1, order: 4
item_category :clothing, name: "Clothing", equippable: true, layer: 1, order: 5
item_category :tool, name: "Tools", order: 6
item_category :consumable, name: "Consumables", stackable: true, stack_limit: 50, order: 7
item_category :material, name: "Crafting materials", stackable: true, stack_limit: 200, order: 8
item_category :component, name: "Components", order: 9
item_category :ammunition, name: "Ammunition", stackable: true, stack_limit: 100, order: 10
item_category :container, name: "Containers", order: 11
item_category :quest, name: "Quest items", salvage: false, order: 12
item_category :misc, name: "Miscellaneous", order: 13
item_category :jewelry, parent: :accessory, name: "Jewelry", slots: [[:finger], [:neck]], order: 14
item_category :gem, parent: :component, name: "Gems", stackable: true, stack_limit: 20, order: 15
item_category :recipe_scroll, parent: :misc, name: "Recipes", order: 16

# -- damage types (data for the later combat system) -------------------------------------
{ blunt: :physical, slashing: :physical, piercing: :physical, fire: :elemental, cold: :elemental,
  lightning: :elemental, poison: :chemical, acid: :chemical, psychic: :mental, spiritual: :mental,
  energy: :energy, explosive: :physical }.each_with_index do |(id, cat), i|
  damage_type id, category: cat, order: i
end

# -- quality and rarity (independent of each other) ------------------------------------
[[:crude, -3, 0.6, 0.3, 0.8, 0], [:poor, -2, 0.8, 0.6, 0.9, 0], [:standard, 0, 1.0, 1.0, 1.0, 1],
 [:fine, 1, 1.2, 1.5, 1.05, 2], [:superior, 2, 1.4, 2.2, 1.1, 2], [:exceptional, 3, 1.6, 3.5, 1.15, 3],
 [:masterwork, 4, 1.8, 6.0, 1.2, 4], [:perfect, 5, 2.0, 10.0, 1.25, 5]].each do |id, rank, dur, val, power, cap|
  quality_level id, rank: rank, durability: dur, value: val, power: power, capacity: cap, adjective: id.to_s,
                    weight: [8 - rank.abs * 2, 1].max
end
[[:common, 0, 1.0, 100, :white], [:uncommon, 1, 1.5, 40, :green], [:rare, 2, 3.0, 12, :blue],
 [:epic, 3, 6.0, 4, :magenta], [:legendary, 4, 15.0, 1, :yellow], [:mythic, 5, 40.0, 0.2, :red],
 [:unique, 6, 100.0, 0, :cyan]].each do |id, rank, val, weight, color|
  rarity_level id, rank: rank, value: val, weight: weight, color: color, unique: id == :unique
end

# -- condition and encumbrance --------------------------------------------------------
condition_state :broken, below: 0, factor: 0.0, functional: false, value: 0.2, message: "It is broken."
condition_state :critical, below: 15, factor: 0.6, value: 0.4
condition_state :damaged, below: 40, factor: 0.8, value: 0.6
condition_state :worn, below: 70, factor: 0.95, value: 0.8
condition_state :good, below: 95, factor: 1.0, value: 0.95
condition_state :pristine, below: 100, factor: 1.0, value: 1.0

# Encumbrance: penalties are statistic modifiers (when the statistics pack
# is used) and movement costs; nothing ties capacity to Strength unless a
# game's pack adds a carry_capacity_rule.
encumbrance_state :light, name: "Lightly encumbered", above: 50, move_cost: 1.25
encumbrance_state :moderate, name: "Moderately encumbered", above: 75, move_cost: 1.5,
                             mods: [{ stat: :speed, op: :percent, value: -10 }]
encumbrance_state :heavy, name: "Heavily encumbered", above: 100, move_cost: 2, move_time: 1.5,
                          mods: [{ stat: :speed, op: :percent, value: -25 }, { stat: :reflexes, op: :percent, value: -15 }]
encumbrance_state :overburdened, name: "Overburdened", above: 150, restrict: %w[move],
                                 message: "You are carrying far too much to move."

# -- materials ------------------------------------------------------------------------
material :wood, category: :organic, density: 0.6, weight: 0.8, hardness: 2, flexibility: 4, durability: 0.8, value: 0.5
material :leather, category: :organic, density: 0.9, weight: 0.7, hardness: 2, flexibility: 7, durability: 0.9, value: 1.0,
                   item: "armory:leather_strip"
material :cloth, category: :organic, density: 0.3, weight: 0.4, hardness: 1, flexibility: 9, durability: 0.6, value: 0.6,
                 item: "armory:cloth_bolt"
material :bone, category: :organic, density: 1.8, weight: 0.9, hardness: 4, flexibility: 2, durability: 0.8, value: 0.7
material :stone, category: :mineral, density: 2.6, weight: 1.6, hardness: 6, flexibility: 0, durability: 1.2, value: 0.3
material :iron, category: :metal, density: 7.8, weight: 1.0, hardness: 5, flexibility: 2, durability: 1.0, value: 1.0,
                item: "armory:iron_ingot"
material :steel, category: :metal, density: 7.9, weight: 1.0, hardness: 7, flexibility: 3, durability: 1.5, value: 2.5,
                 quality: :standard, item: "armory:steel_ingot"
material :silver, category: :metal, density: 10.5, weight: 1.2, hardness: 3, flexibility: 3, durability: 0.8, value: 8,
                  damage: { spiritual: { resist: 0.1, penetration: 0.2 } }
material :gold, category: :metal, density: 19.3, weight: 1.6, hardness: 2, flexibility: 4, durability: 0.6, value: 30
material :crystal, category: :mineral, density: 2.7, weight: 0.9, hardness: 8, flexibility: 0, durability: 0.7, value: 12,
                   damage: { energy: { resist: 0.15 } }
material :starmetal, name: "Star-metal", description: "Iron that fell from the sky, light and stubborn.", category: :metal,
                     density: 5.0, weight: 0.6, hardness: 9, flexibility: 4, durability: 2.5, value: 40, rarity: :rare,
                     damage: { fire: { resist: 0.2 }, energy: { resist: 0.1 } }

# -- weapons (attack profiles: data for the later combat system) ---------------------------
weapon_class :sword, category: :weapon, hands: 1, damage: %w[slashing piercing] do
  profile :slash, damage: [4, 9], types: %w[slashing], interval: 2.0, execution: 0.4, recovery: 0.6, reach: 1, parry: 3
  profile :thrust, damage: [3, 8], types: %w[piercing], interval: 1.8, execution: 0.3, recovery: 0.5, reach: 1, penetration: 2
end
weapon_class :dagger, category: :weapon, hands: 1, damage: %w[piercing slashing] do
  profile :stab, damage: [2, 5], types: %w[piercing], interval: 1.2, execution: 0.2, recovery: 0.3, reach: 0.5, penetration: 3
  profile :throw, damage: [2, 4], types: %w[piercing], range: [1, 10], throwable: true, interval: 1.5
end
weapon_class :axe, category: :weapon, hands: 1, damage: %w[slashing] do
  profile :chop, damage: [5, 10], types: %w[slashing], interval: 2.4, execution: 0.5, recovery: 0.8, reach: 1
end
weapon_class :mace, category: :weapon, hands: 1, damage: %w[blunt] do
  profile :bash, damage: [5, 9], types: %w[blunt], interval: 2.4, execution: 0.5, recovery: 0.7, reach: 1, penetration: 1
end
weapon_class :hammer, category: :weapon, hands: 2, damage: %w[blunt] do
  profile :smash, damage: [8, 16], types: %w[blunt], interval: 3.2, execution: 0.8, recovery: 1.2, reach: 1.2
end
weapon_class :spear, category: :weapon, hands: 2, damage: %w[piercing] do
  profile :thrust, damage: [4, 10], types: %w[piercing], interval: 2.2, reach: 2.5, penetration: 2
  profile :sweep, damage: [3, 7], types: %w[blunt], interval: 2.6, reach: 2.5
  profile :throw, damage: [5, 11], types: %w[piercing], range: [2, 20], throwable: true, interval: 3.0
end
weapon_class :polearm, category: :weapon, hands: 2, damage: %w[slashing piercing] do
  profile :hew, damage: [7, 14], types: %w[slashing], interval: 3.0, reach: 3
end
weapon_class :staff, category: :weapon, hands: 2, damage: %w[blunt] do
  profile :strike, damage: [3, 7], types: %w[blunt], interval: 2.0, reach: 1.8, parry: 4
end
weapon_class :whip, category: :weapon, hands: 1, damage: %w[slashing] do
  profile :lash, damage: [2, 6], types: %w[slashing], interval: 1.8, reach: 3
end
weapon_class :bow, category: :weapon, hands: 2, damage: %w[piercing] do
  profile :shoot, damage: [4, 10], types: %w[piercing], range: [3, 60], interval: 2.0, ammo: { type: "arrow", per_shot: 1 }
end
weapon_class :crossbow, category: :weapon, hands: 2, damage: %w[piercing] do
  profile :shoot, damage: [6, 12], types: %w[piercing], range: [3, 50], interval: 3.5, reload: 3, capacity: 1,
                  ammo: { type: "bolt", per_shot: 1 }, penetration: 4
end
weapon_class :firearm, category: :weapon, hands: 1, damage: %w[piercing explosive] do
  profile :fire, noun: "shot", damage: [8, 14], types: %w[piercing], range: [1, 40], interval: 1.0, reload: 4, capacity: 6,
                 ammo: { type: "round", per_shot: 1 }, penetration: 5
end
weapon_class :thrown, category: :weapon, hands: 1, damage: %w[piercing]
weapon_class :fist, category: :weapon, hands: 1, damage: %w[blunt] do
  profile :punch, damage: [1, 4], types: %w[blunt], interval: 1.0, reach: 0.5
end
weapon_class :natural, natural: true, hands: 0, damage: %w[slashing piercing blunt] do
  profile :claw, damage: [2, 6], types: %w[slashing], interval: 1.5, reach: 0.5
  profile :bite, damage: [3, 7], types: %w[piercing], interval: 2.0, reach: 0.3
end
weapon_class :energy, category: :weapon, hands: 1, damage: %w[energy] do
  profile :beam, noun: "beam", damage: [6, 12], types: %w[energy], range: [1, 30], interval: 1.5
end

# -- sets ---------------------------------------------------------------------------
item_set :shadowstalker do
  name "Shadowstalker"
  description "Garb of those who walk unseen."
  mode :cumulative
  piece "armory:shadow_hood", slot: :head, name: "Hood"
  piece "armory:shadow_mask", slot: :face, name: "Mask"
  piece "armory:shadow_cloak", name: "Cloak"
  piece %w[armory:shadow_gloves armory:shadow_wraps], name: "Hands"
  piece "armory:shadow_boots", name: "Boots"
  piece "armory:shadow_blade", name: "Blade"
  bonus 2, mods: [{ stat: :perception, op: :add, value: 10 }]
  bonus 3, mods: [{ stat: :speed, op: :add, value: 15 }]
  bonus 4, mods: [{ stat: :reflexes, op: :add, value: 20 }]
  bonus 5, mods: [{ stat: :energy_control, op: :percent, value: 10 }]
  bonus 6, unlocks: %w[shadow_step], effects: [{ id: "shadow_step", kind: "custom", description: "A future special effect." }]
end

# -- crafting -------------------------------------------------------------------------
craft_discipline :blacksmithing, stations: %w[forge anvil], tools: %w[hammer]
craft_discipline :weaponsmithing, stations: %w[forge anvil], tools: %w[hammer]
craft_discipline :armorsmithing, stations: %w[forge anvil], tools: %w[hammer]
craft_discipline :leatherworking, stations: %w[workbench], tools: %w[knife]
craft_discipline :tailoring, stations: %w[loom workbench], tools: %w[needle]
craft_discipline :woodworking, stations: %w[workbench], tools: %w[saw]
craft_discipline :alchemy, stations: %w[alchemy_lab]
craft_discipline :enchanting, stations: %w[enchanting_table]
craft_discipline :jewelcrafting, stations: %w[workbench]
craft_discipline :engineering, stations: %w[workbench]
craft_discipline :cooking, stations: %w[cooking_fire]
craft_discipline :medicine, stations: %w[workbench alchemy_lab]
craft_discipline :artificing, stations: %w[enchanting_table workbench]

station_type :forge, disciplines: %w[blacksmithing weaponsmithing armorsmithing], capacity: 2
station_type :anvil, disciplines: %w[blacksmithing weaponsmithing armorsmithing], capacity: 1
station_type :furnace, disciplines: %w[blacksmithing], capacity: 4
station_type :workbench, disciplines: %w[leatherworking woodworking jewelcrafting engineering], capacity: 2
station_type :alchemy_lab, name: "Alchemy laboratory", disciplines: %w[alchemy medicine], capacity: 1
station_type :cooking_fire, name: "Cooking fire", disciplines: %w[cooking], capacity: 3
station_type :loom, disciplines: %w[tailoring], capacity: 1
station_type :enchanting_table, name: "Enchanting table", disciplines: %w[enchanting artificing], capacity: 1
station_type :field_kit, name: "Portable crafting kit", disciplines: %w[leatherworking cooking medicine], capacity: 1, portable: true

component_type :blade, part: :blade, for: %w[weapon]
component_type :guard, part: :guard, for: %w[weapon]
component_type :grip, part: :grip, for: %w[weapon]
component_type :pommel, part: :pommel, for: %w[weapon]
component_type :plates, part: :plates, for: %w[armor]
component_type :lining, part: :lining, for: %w[armor]

recipe :steel_ingot do
  discipline :blacksmithing; station :forge; duration 10
  input item: "armory:iron_ingot", qty: 2
  output item: "armory:steel_ingot"
end
recipe :iron_dagger do
  discipline :weaponsmithing; station :forge; tools %w[hammer]; duration 20; complexity 5
  input item: "armory:iron_ingot", qty: 1
  input tag: :leather, qty: 1, name: "leather"
  output item: "armory:iron_dagger"
  byproduct item: "armory:slag", chance: 0.5
end
recipe :steel_sword do
  discipline :weaponsmithing; station :forge; tools %w[hammer]; duration 60; complexity 20
  input item: "armory:steel_ingot", qty: 3
  input tag: :leather, qty: 1, name: "leather"
  output item: "armory:steel_sword"
  outcome :exceptional, quality: 2, message: "The blade sings as it cools."
end
recipe :assembled_sword do
  name "Sword (from components)"
  discipline :weaponsmithing; station :anvil; tools %w[hammer]; duration 30; assemble true
  name_template "{blade.material} sword"
  input tag: :blade, part: :blade
  input tag: :guard, part: :guard
  input tag: :grip, part: :grip
  input tag: :pommel, part: :pommel
  output item: "armory:built_sword"
end
recipe :leather_strip do
  discipline :leatherworking; station :workbench; tools %w[knife]; duration 5
  input item: "armory:hide", qty: 1
  output item: "armory:leather_strip", qty: 3
end
recipe :repair_metal do
  name "Metal repair"
  discipline :blacksmithing; station :anvil; tools %w[hammer]
  repair %w[weapon armor shield]
  input item: "armory:iron_ingot", qty: 1
end

enhancement :sharpen do
  kind :refinement; applies %w[weapon]; max_level 5; chance 0.95; chance_step(-0.15)
  on_failure :durability; durability_loss 10; reversible true
  material_input item: "armory:whetstone", qty: 1
  level mods: [{ stat: :strength, op: :add, value: 1 }]
  level mods: [{ stat: :strength, op: :add, value: 1 }]
  level mods: [{ stat: :strength, op: :add, value: 2 }]
  level mods: [{ stat: :strength, op: :add, value: 2 }]
  level mods: [{ stat: :strength, op: :add, value: 3 }]
end
enhancement :reinforce do
  kind :reinforcement; applies %w[armor shield]; max_level 3; chance 0.9
  on_failure :materials
  material_input item: "armory:iron_ingot", qty: 1
  level mods: [{ stat: :durability, op: :add, value: 2 }]
  level mods: [{ stat: :durability, op: :add, value: 2 }]
  level mods: [{ stat: :durability, op: :add, value: 3 }]
end

attachment_type :gem, name: "Gem socket", applies: %w[weapon armor jewelry], removal: :keep
attachment_type :rune, name: "Rune", applies: %w[weapon armor], removal: :destroy
attachment_type :sigil, applies: %w[armor shield accessory], removal: :chance, keep_chance: 0.5

item_affix :of_strength, label: "of Strength", mods: [{ stat: :strength, op: :add, value: 3 }], applies: %w[weapon armor jewelry], weight: 10
item_affix :of_swiftness, label: "of Swiftness", mods: [{ stat: :speed, op: :add, value: 3 }], applies: %w[armor jewelry], weight: 10
item_affix :keen, label: "Keen", mods: [{ stat: :perception, op: :add, value: 2 }], applies: %w[weapon], weight: 8, prefix: true
item_affix :vital, label: "Vital", mods: [{ resource: :health, op: :add, value: 15 }], applies: %w[armor jewelry], weight: 6,
                   min_rarity: :uncommon, prefix: true

loot_table :bandit_pockets do
  rolls [1, 2]
  quality %w[crude standard]
  entry item: "armory:iron_dagger", weight: 3
  entry item: "armory:hide", weight: 4, qty: [1, 2]
  entry nothing: true, weight: 5
end
loot_table :armory_chest do
  rolls [2, 4]
  rarity common: 70, uncommon: 20, rare: 8, epic: 2
  quality %w[poor superior]
  affixes [0, 1]
  guaranteed item: "armory:iron_ingot", qty: [1, 3]
  entry item: "armory:steel_sword", weight: 2, materials: %w[iron steel]
  entry item: "armory:iron_dagger", weight: 4
  entry table: :bandit_pockets, weight: 3
  entry set: :shadowstalker, weight: 1
end

help_details :topic,
             crafting: "What you make can turn out better or worse, depending on your skill, your tools and the quality of the materials. 'recipes' shows what you know and what is missing.",
             equipment: "What you wear decides how you fight as much as your statistics do, so look at a new find with 'compare' before you put it on. Pieces of a set are worth more together."
