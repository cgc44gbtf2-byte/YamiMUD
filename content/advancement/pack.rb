# frozen_string_literal: true

# Equipment advancement (docs/ADVANCEMENT.md): an example set of tracks,
# tiers, progression resources, services and resonance, built on the
# equipment pack's armory. Every name and number here is content: a game
# renames, removes or replaces it with configure_/remove_ or Studio records.
#
# Load after equipment (and vehicles, for the augmentation track):
#   game.content_packs: [example, worldkit, rpg, resources, equipment, combat, vehicles, economy, advancement]

help_topic :advancement, summary: "Refining, ascending and attuning your equipment.",
                         commands: [["enhance inspect <item>", "its advancement and what it can take"],
                                    ["enhance preview <item> <track>", "what the next level would change ('requirements' for what it needs)"],
                                    ["enhance <item> <track>", "do it ('at <smith>' for a service)"],
                                    ["enhance transfer <track> from <item> to <item>", "move progress between items"],
                                    ["resonance", "what your equipped items add up to"], ["advancement", "your advanced items and essence"],
                                    ["advancement absorb <shard>", "take in a shard's essence"]],
                         examples: [["enhance preview sword refine", "what refining would do"], ["enhance sword refine at smith", "have the smith do it"]]

# -- progression resources ----------------------------------------------------------------

advancement_resource :essence, name: "Essence", description: "Distilled power, spent to refine and ascend equipment.",
                               capacity: 1000, overflow: :refuse, conversions: { ember: 0.5 }, salvage: 0.8, order: 1
advancement_resource :ember, name: "Ember", description: "The heat of machines, for augmentation.",
                             capacity: 300, overflow: :lose, order: 2

# -- a reusable tier schema ------------------------------------------------------------------

advancement_schema :three_tiers, name: "Novice, Adept, Master", levels_per_tier: 5, max_level: 15 do
  tier :novice, description: "Honest work at any anvil."
  tier :adept, description: "Steel and essence.", materials: [{ item: "armory:steel_ingot", qty: 1 }],
               resources: { essence: { type: :linear, base: 10, per: 4 } }, scale: 1.5
  tier :master, description: "Only a master smith goes this far.", services: %w[master_smithing],
                resources: { essence: { type: :exponential, base: 40, factor: 1.25, round: true } },
                chance: { type: :linear, base: 1.3, per: -0.05, min: 0.3, max: 1 }, on_failure: :level_down, scale: 2
end

# -- tracks (an enhancement is a track) -------------------------------------------------------

enhancement :refinement, name: "Refinement", description: "Truer edges, tighter rings, a better balance." do
  kind :refinement; schema :three_tiers; applies %w[weapon armor shield]
  material_input item: "armory:iron_ingot", qty: 1
  material_qty({ type: :stepped, base: 1, add: 1, every: 5 })      # 1 ingot, 2 from level 6, 3 from 11
  attribute "weapon.damage", op: :percent, value: 4                   # +4% damage a level (scaled by tier)
  attribute "armor.protection.*", op: :percent, value: 4              # only the protection it already has
  attribute "durability", op: :percent, value: 2
  transfer({ allowed: true, compatible: :same_category, level_loss: 0.2, resources: true, resource_loss: 0.1, bound: :same_owner })
  lifecycle({ on_break: :keep, salvage_refund: 0.25 })
end

enhancement :ascension, name: "Ascension", description: "A refined piece awakened by a master." do
  kind :ascension; applies %w[weapon armor jewelry]; max_level 3; service_required true; services %w[master_smithing]
  prereq({ refinement: 5 })
  resource_cost :essence, { type: :table, values: [100, 250, 600] }
  attribute "weapon.damage", op: :mult, value: 1.1
  attribute "armor.protection.*", op: :mult, value: 1.1
  level mods: [{ stat: :strength, op: :add, value: 1 }]
  level mods: [{ stat: :strength, op: :add, value: 1 }]
  level mods: [{ stat: :strength, op: :add, value: 2 }]
  chance 0.9; on_failure :none
  lifecycle({ on_transform: :keep })
end

# Vehicle and mech components: the vehicle's own properties improve (its
# reactor's power, its armor's protection), never the pilot's.
enhancement :augmentation, name: "Augmentation", description: "Tuned reactors, denser plating, hotter lasers." do
  kind :augmentation; eligible({ vehicle: true }); max_level 5
  resource_cost :ember, { type: :linear, base: 5, per: 5 }
  attribute "vehicle.power", op: :percent, value: 10
  attribute "vehicle.thrust", op: :percent, value: 8
  attribute "vehicle.protection", op: :add, value: 0.02
  attribute "weapon.damage", op: :percent, value: 5
end

# -- services ---------------------------------------------------------------------------------

advancement_service :master_smithing, name: "Master smithing", description: "The forgehall's master works on your piece.",
                                      tracks: %w[refinement ascension], npcs: %w[forgehall:master_smith], stations: %w[runeforge],
                                      performer: { stat: :strength, min: 60 }, chance_bonus: 0.05
station_type :runeforge, name: "Runeforge", disciplines: %w[blacksmithing]

# -- resonance --------------------------------------------------------------------------------

resonance_category :attunement, name: "Attunement", description: "Advanced equipment worn together hums as one." do
  applies %w[weapon armor shield jewelry]
  points({ per_level: 1, per_tier: 2, quality: { fine: 1, superior: 2, exceptional: 3, masterwork: 4, perfect: 5 },
           tracks: { ascension: 3 } })
  slot_weights({ primary_hand: 1, secondary_hand: 1, chest: 1.5 })   # a two-handed weapon counts both hands
  combine :sum; min_items 2
  threshold 10, name: "Faint hum", mods: [{ stat: :strength, op: :add, value: 1 }]
  threshold 25, name: "Steady hum", mods: [{ stat: :reflexes, op: :add, value: 2 }],
                per_item: { if: { categories: %w[weapon] }, mods: [{ stat: :speed, op: :add, value: 1 }] }
  threshold 50, name: "Resonance", unlocks: %w[resonant_strike],
                effects: [{ kind: :triggered, on: :attack, id: :resonant_echo, chance: 0.1 }]
  progressive({ every: 20, mods: [{ stat: :durability, op: :add, value: 1 }], max_steps: 5 })
end

help_details :topic,
             advancement: "Every item keeps its own history, and what you put into it stays with it. Look before you pay: each step shows what it needs and what it gives, and nothing is spent until you confirm. 'help resonance' and 'help ascension' go further."
