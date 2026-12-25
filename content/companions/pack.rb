# frozen_string_literal: true

# Companions, pets and summons (docs/COMPANIONS.md): an example set of
# every kind of definition. A wolf that is tamed, grows, bonds, evolves
# along branches, is reborn and ascends; a warhorse bought and ridden; an
# owl familiar; summoned fire sprites and skeletons; clay golems and scout
# drones built at a workshop (golems fuse, drones take plating); a
# sellsword on wages; a rescued villager; drakes that hatch from eggs and
# breed. A game renames, removes or adds with configure_/remove_ or Studio
# records. The eight default statistics are used throughout; there is no
# luck.
#
# Load after the packs it uses (rpg, resources, equipment, combat; vehicles
# for the warhorse as a mount; economy for prices), e.g.
#   game.content_packs: [example, worldkit, rpg, resources, equipment, combat, appearance, vehicles, economy, companions]

help_topic :companions, summary: "Pets, familiars, summons, mounts and hirelings.",
                        commands: [["companions", "yours"], ["companion status <name>", "one in detail"],
                                   ["tame <creature>", "bring something it likes; it takes a few tries"], ["capture <creature>", "weakened, with a net"],
                                   ["companion buy <kind>", "where they are sold ('companion offers' first)"], ["companion summon <summon>", "call one"],
                                   ["companion <name> follow | stay", "where it goes"], ["companion <name> behavior <mode>", "how it fights"],
                                   ["companion <name> attack <target>", "send it in ('with <ability>' to choose how)"],
                                   ["feed <companion> <food>", "keep it fed"], ["companion <name> evolve [<form>]", "evolve it"]],
                        examples: [["tame wolf", "try to tame a wolf"], ["companion rex behavior protective", "keep Rex close"], ["companion rex attack bandit", "send Rex in"]],
                        text: <<~TEXT
  Behaviours: passive, defensive, aggressive, protective, support,
  autonomous, manual, guard, scout, patrol.

  Looking after one: feed, tend, train <statistic>, equip, inventory,
  abilities, bond. Growing: evolve, rebirth, ascend, synchronize, fuse,
  augment, breed. Keeping: store and retrieve at a stable, dismiss, give,
  release. Rebirth, ascension, fusion and release ask for 'confirm'.
TEXT

companion_policy limbo: "companions:limbo", max_owned: 8,
                 max_active: { combat: 2, mount: 1, familiar: 1, summon: 3, construct: 2, hireling: 2 },
                 kill_xp: 12, bond_time: 1.0

# -- combat actions companion abilities use -------------------------------------------------

combat_action :rending_bite, name: "Rending bite", category: :special, kind: :attack, uses: :natural, profile: "bite",
                             mult: 1.5, prep: 0.4, cooldown: 6, order: 60
combat_action :flanking_strike, name: "Flanking strike", category: :special, kind: :attack, uses: :natural, profile: "claw",
                                mult: 1.8, prep: 0.3, cooldown: 10, order: 61

# -- categories ------------------------------------------------------------------------------

companion_category :beast, name: "Beasts", capacity: :combat, recovery: :beast_rest, storage: %w[stable], breedable: true, order: 1
companion_category :mount, name: "Mounts", capacity: :mount, recovery: :beast_rest, storage: %w[stable], breedable: true, order: 2
companion_category :familiar, name: "Familiars", capacity: :familiar, recovery: :familiar_recall, telepathic: true,
                              transferable: false, breedable: false, order: 3
companion_category :summon, name: "Summons", capacity: :summon, recovery: :unravel, temporary: true, transferable: false,
                            breedable: false, order: 4
companion_category :construct, name: "Constructs", capacity: :construct, recovery: :rebuild, storage: %w[workshop],
                               breedable: false, order: 5
companion_category :hireling, name: "Hirelings", capacity: :hireling, recovery: :laid_up, breedable: false, order: 6

# -- personalities ----------------------------------------------------------------------------

companion_personality :loyal, name: "Loyal", obey: 0.1, assist: true, description: "Does as it is told, and stays close."
companion_personality :bold, name: "Bold", obey: 0.0, combat_behavior: :aggressive, assist: true
companion_personality :timid, name: "Timid", obey: -0.05, combat_behavior: :cowardly, assist: false
companion_personality :greedy, name: "Greedy", obey: -0.1, foods: %w[companions:honeycake]
companion_personality :curious, name: "Curious", obey: -0.05, follow: false,
                                   description: "Wanders off to look at things: it does not follow until told to."
companion_personality :steadfast, name: "Steadfast", obey: 0.15, combat_behavior: :protective

# -- growth -----------------------------------------------------------------------------------

companion_growth :predator, name: "Predator", mode: :random, train_limit: 20 do
  per_level strength: [0.4, 1.0], speed: [0.5, 1.2], durability: [0.3, 0.8], reflexes: [0.4, 1.0], perception: [0.5, 1.2],
            intelligence: [0.1, 0.3]
  affinity speed: 1.2, perception: 1.1
  training strength: 0.6, speed: 0.6, perception: 0.5, durability: 0.4
  diminish above: 5, factor: 0.85
  cap strength: 200, speed: 220, perception: 220
end
companion_growth :steed, name: "Steed", mode: :fixed, train_limit: 15 do
  per_level strength: 1.0, speed: 0.8, durability: 0.8
  training speed: 0.5, durability: 0.5
end
companion_growth :arcane, name: "Arcane", mode: :fixed do
  per_level energy_control: 0.8, ability_output: 0.7, intelligence: 0.6, perception: 0.4
  training energy_control: 0.4, intelligence: 0.4
end
companion_growth :construct, name: "Construct", mode: :fixed do
  per_level strength: 0.8, durability: 1.2
end
companion_growth :soldier, name: "Soldier", mode: :random do
  per_level strength: [0.3, 0.8], durability: [0.3, 0.8], reflexes: [0.3, 0.7]
  training strength: 0.4, reflexes: 0.4
end

# -- care ---------------------------------------------------------------------------------------

companion_care :hunger, name: "Hunger", max: 100, decay: 4, foods: %w[companions:raw_meat companions:honeycake], tags: %w[meat],
                        restore: 40, low: 25, obey: -0.2, bond_loss: 0.5, offline: 0.25
companion_care :fodder, name: "Fodder", max: 100, decay: 3, foods: %w[companions:oats], restore: 50, low: 20, obey: -0.15,
                        bond_loss: 0.3, offline: 0.25
companion_care :maintenance, name: "Maintenance", max: 100, decay: 2, foods: %w[companions:oil_flask], restore: 60, low: 20,
                             obey: -0.3, offline: 0.0, npcs: %w[companions:tinker], costs: { money: { crowns: 5 } }

# -- bond ---------------------------------------------------------------------------------------

companion_bond :beast_bond, name: "Beast bond", max: 100, obey: 0.2 do
  milestone 10, name: "Familiar", unlocks: { modes: %w[aggressive] }, message: "It no longer flinches at your voice."
  milestone 25, name: "Trusting", unlocks: { abilities: %w[flanking_strike] }
  milestone 50, name: "Loyal", unlocks: { sync: true, mods: [{ stat: "perception", value: 2 }] }
  milestone 80, name: "Soulbound", unlocks: { mods: [{ stat: "reflexes", value: 2 }] }
  gain :feed, 1
  gain :favorite, 2
  gain :train, 0.5
  gain :battle, 0.2
  gain :victory, 0.5
  gain :time, 0.5
  gain :command, 0.02
  loss :defeat, 3
end
companion_bond :construct_link, name: "Attunement", max: 100, obey: 0.1 do
  milestone 30, name: "Attuned", unlocks: { mods: [{ stat: "reflexes", value: 1 }] }
  gain :time, 1
  gain :train, 0.5
  gain :victory, 0.3
end
companion_bond :loyalty, name: "Loyalty", max: 100, obey: 0.3 do
  milestone 40, name: "Sworn", unlocks: { modes: %w[autonomous] }
  gain :victory, 1
  gain :time, 0.2
  loss :defeat, 5
end

# -- abilities ----------------------------------------------------------------------------------

companion_ability :rending_bite, name: "Rending bite", kind: :active, action: :rending_bite,
                                 learn: { level: 3, auto: true },
                                 mastery: [{ uses: 10, name: "Practised", mods: [{ stat: "strength", value: 1 }] },
                                           { uses: 50, name: "Mastered", mods: [{ stat: "strength", value: 3 }] }]
companion_ability :flanking_strike, name: "Flanking strike", kind: :cooperative, action: :flanking_strike, slots: 1,
                                    description: "Strikes while its owner holds the enemy's attention (owner beside it)."
companion_ability :thick_fur, name: "Thick fur", kind: :passive, slots: 0, mods: [{ stat: "durability", value: 2 }]
companion_ability :keen_nose, name: "Keen nose", kind: :passive, mods: [{ stat: "perception", value: 3 }], learn: { level: 5 }
companion_ability :shadow_veil, name: "Shadow veil", kind: :passive, mods: [{ stat: "reflexes", value: 3 }]
companion_ability :arcane_spark, name: "Arcane spark", kind: :active, action: :firebolt, learn: { level: 2, auto: true }
companion_ability :stone_fists, name: "Stone fists", kind: :active, action: :punch
companion_ability :trample, name: "Trample", kind: :active, action: :kick, learn: { level: 4, auto: true }

# -- templates (inheritance: a dire wolf is a wolf pup, changed) ------------------------------------

companion_template :wolf_pup, name: "Wolf", category: :beast, proto: "companions:wolf_cub", growth: :predator, bond: :beast_bond,
                              behavior: :defensive, ability_slots: 4, rebirth: :beast_rebirth, ascension: :beast_ascension,
                              recovery: :beast_rest, layout: :quadruped, transferable: true do
  stats strength: [8, 12], speed: [12, 16], durability: [8, 12], reflexes: [10, 14], perception: [14, 18],
        energy_control: 2, ability_output: 4, intelligence: [4, 6]
  species %w[companions:wolf_cub]
  personalities %w[loyal bold timid curious greedy]
  abilities %w[rending_bite thick_fur keen_nose]
  starting %w[thick_fur]
  care %w[hunger]
  appearance({ template: "wolf" })
  props({ stage: "pup" })
end
companion_template :dire_wolf, name: "Dire wolf", inherits: :wolf_pup, proto: "companions:dire_wolf" do
  stats strength: [16, 20], durability: [14, 18]
  props({ stage: "dire" })
end
companion_template :shadow_wolf, name: "Shadow wolf", inherits: :wolf_pup, proto: "companions:shadow_wolf" do
  stats reflexes: [16, 20], speed: [16, 20]
  abilities %w[rending_bite thick_fur keen_nose shadow_veil]
  props({ stage: "shadow" })
end
companion_template :spirit_wolf, name: "Spirit wolf", inherits: :dire_wolf, proto: "companions:spirit_wolf" do
  stats energy_control: 12, ability_output: 14
  props({ stage: "spirit" })
end
companion_template :warhorse, name: "Warhorse", category: :mount, proto: "companions:warhorse", growth: :steed, bond: :beast_bond,
                              behavior: :passive, layout: :steed, ability_slots: 2 do
  stats strength: 24, speed: 22, durability: 20, reflexes: 10, perception: 10, energy_control: 1, ability_output: 1, intelligence: 4
  abilities %w[trample]
  care %w[fodder]
  mount({ bond: { min: 5 } })
  modes %w[passive defensive guard]
end
companion_template :owl_familiar, name: "Owl familiar", category: :familiar, proto: "companions:owl", growth: :arcane,
                                  bond: :beast_bond, behavior: :support, bind: true do
  stats strength: 2, speed: 18, durability: 4, reflexes: 16, perception: 24, energy_control: 14, ability_output: 10, intelligence: 16
  abilities %w[arcane_spark keen_nose]
  starting %w[keen_nose]
  modes %w[passive support scout autonomous]
end
companion_template :fire_sprite, name: "Fire sprite", category: :summon, proto: "companions:fire_sprite", behavior: :aggressive do
  stats strength: 6, speed: 20, durability: 6, reflexes: 18, perception: 12, energy_control: 16, ability_output: 18, intelligence: 6
  starting %w[arcane_spark]
  abilities %w[arcane_spark]
end
companion_template :skeleton_warrior, name: "Skeleton warrior", category: :summon, proto: "companions:skeleton", behavior: :protective do
  stats strength: 14, speed: 8, durability: 14, reflexes: 8, perception: 6, energy_control: 0, ability_output: 0, intelligence: 1
end
companion_template :clay_golem, name: "Clay golem", category: :construct, proto: "companions:clay_golem", growth: :construct,
                                bond: :construct_link, behavior: :protective, layout: :machine do
  stats strength: 20, speed: 6, durability: 24, reflexes: 4, perception: 6, energy_control: 0, ability_output: 0, intelligence: 2
  starting %w[stone_fists]
  abilities %w[stone_fists]
  care %w[maintenance]
end
companion_template :iron_golem, name: "Iron golem", inherits: :clay_golem, proto: "companions:iron_golem" do
  stats strength: 32, durability: 38
end
companion_template :scout_drone, name: "Scout drone", category: :construct, proto: "companions:scout_drone", growth: :construct,
                                 bond: :construct_link, behavior: :passive, layout: :machine do
  stats strength: 2, speed: 24, durability: 6, reflexes: 18, perception: 26, energy_control: 4, ability_output: 2, intelligence: 10
  care %w[maintenance]
  modes %w[passive scout patrol guard]
end
companion_template :sellsword, name: "Sellsword", category: :hireling, proto: "companions:sellsword", growth: :soldier,
                               bond: :loyalty, behavior: :protective, transferable: false do
  stats strength: 16, speed: 12, durability: 16, reflexes: 14, perception: 12, energy_control: 2, ability_output: 2, intelligence: 10
  species %w[companions:sellsword]
  personalities %w[steadfast greedy bold]
end
companion_template :villager, name: "Grateful villager", category: :hireling, proto: "companions:captive", bond: :loyalty,
                              behavior: :passive do
  stats strength: 8, speed: 10, durability: 8, reflexes: 8, perception: 10, energy_control: 1, ability_output: 1, intelligence: 10
  species %w[companions:captive]
  modes %w[passive defensive]
end
companion_template :drakeling, name: "Drakeling", category: :beast, proto: "companions:drakeling", growth: :predator,
                               bond: :beast_bond, behavior: :defensive, layout: :quadruped do
  stats strength: [10, 14], speed: [8, 12], durability: [12, 16], reflexes: [8, 12], perception: [10, 14],
        energy_control: [6, 10], ability_output: [8, 12], intelligence: [6, 8]
  abilities %w[rending_bite arcane_spark thick_fur]
  care %w[hunger]
  personalities %w[bold greedy curious]
end

# -- acquisition --------------------------------------------------------------------------------------

companion_acquisition :tame_wolf, name: "Taming a wolf", method: :tame, templates: %w[wolf_pup], targets: %w[companions:wolf_cub],
                                  bait: %w[companions:raw_meat], chance: 0.6, skill: { perception: 0.005 }, duration: 4,
                                  trust: { gain: 1, needed: 3 }, interrupt: %w[move combat damage],
                                  failure: { trust_loss: 1, message: "The cub snaps at your hand and backs away." }
companion_acquisition :net_wolf, name: "Netting a wolf", method: :capture, templates: %w[wolf_pup], targets: %w[companions:wolf_cub],
                                 tools: %w[companions:snare_net], target_requires: { health_below: 50 }, chance: 0.7,
                                 failure: { hostile: true, message: "The cub tears free of the net!" }
companion_acquisition :hatch_drake, name: "Hatching a drake", method: :hatch, templates: %w[drakeling], egg: "companions:drake_egg",
                                    incubation: 300
companion_acquisition :buy_warhorse, name: "Buying a warhorse", method: :purchase, templates: %w[warhorse],
                                     npcs: %w[companions:stablemaster], costs: { money: { crowns: 250 } }
companion_acquisition :build_golem, name: "Building a clay golem", method: :craft, templates: %w[clay_golem], station: "workshop",
                                    costs: { items: [{ proto: "companions:clay_lump", qty: 3 }] }
companion_acquisition :build_drone, name: "Assembling a scout drone", method: :manufacture, templates: %w[scout_drone],
                                    station: "workshop", costs: { items: [{ proto: "companions:drone_kit", qty: 1 }] }
companion_acquisition :hire_sellsword, name: "Hiring a sellsword", method: :contract, templates: %w[sellsword],
                                       targets: %w[companions:sellsword], costs: { money: { crowns: 50 } },
                                       wage: { currency: "crowns", amount: 10, every: 3600 }
companion_acquisition :rescue_captive, name: "A rescue", method: :rescue, templates: %w[villager], targets: %w[companions:captive],
                                       target_requires: { not: { flag: "chained" } }
companion_acquisition :bind_owl, name: "Binding a familiar", method: :quest, templates: %w[owl_familiar]

# -- evolution (branching; the shadow form can be undone) ---------------------------------------------

companion_evolution :dire_growth, name: "Dire growth", from: %w[wolf_pup], to: :dire_wolf, requires: { level: 10 },
                                  mods: { strength: 2 }
companion_evolution :shadow_turn, name: "Turning to shadow", from: %w[wolf_pup], to: :shadow_wolf, reversible: true,
                                  requires: { all: [{ level: 10 }, { bond: 40 }] },
                                  costs: { items: [{ proto: "companions:shadow_essence", qty: 1 }] }, grants: %w[shadow_veil]
companion_evolution :spirit_awakening, name: "Spirit awakening", from: %w[dire_wolf], to: :spirit_wolf,
                                       requires: { all: [{ level: 25 }, { bond_milestone: "80" }] }, mods: { energy_control: 4 }

companion_rebirth :beast_rebirth, name: "Rebirth", kind: :rebirth, requires: { level: 30 }, retain: 0.5, growth_bonus: 0.1, max: 3,
                                  costs: { money: { crowns: 500 } }, mods: { durability: 1 }
companion_rebirth :beast_ascension, name: "Ascension", kind: :ascension, requires: { all: [{ level: 40 }, { rebirths: 1 }] }, max: 3,
                                    mods: { strength: 3, durability: 3, reflexes: 2 }

# -- fusion, augmentation, breeding ------------------------------------------------------------------

companion_fusion :golem_fusion, name: "Golem fusion", kind: :fusion, sources: %w[clay_golem], result: :iron_golem,
                                chance: 0.9, failure: :keep, inherit: { stats: 0.5, abilities: true, bond: 0.5 }
companion_fusion :drone_plating, name: "Armour plating", kind: :augmentation, sources: %w[scout_drone clay_golem iron_golem],
                                 item: "companions:plating_kit", max: 2, mods: { durability: 3 }
companion_breeding :wolf_litter, name: "A wolf litter", templates: %w[wolf_pup dire_wolf shadow_wolf], result: :wolf_pup,
                                 cooldown: 3600, max_generation: 5, inherit: { stats: 0.25, abilities: 1 },
                                 mutation: { chance: 0.1, stats: %w[speed], amount: 1 }
companion_breeding :drake_clutch, name: "A drake clutch", templates: %w[drakeling], result: :drakeling, egg: "companions:drake_egg",
                                  incubation: 600, cooldown: 7200, max_generation: 3, inherit: { stats: 0.2 }

# -- summons and synchronization --------------------------------------------------------------------------

companion_summon :fire_sprite, name: "Fire sprite", template: :fire_sprite, duration: 120, max: 2,
                               costs: { resources: { energy: 10 } }, upkeep: { resource: "energy", amount: 2, every: 10 }
companion_summon :raise_skeleton, name: "Raise skeleton", template: :skeleton_warrior, duration: 300, max: 1,
                                  costs: { resources: { energy: 15 } }, requires: { not: { room_flag: "consecrated" } }
companion_sync :beast_sync, name: "Hunter's bond", templates: %w[wolf_pup dire_wolf shadow_wolf spirit_wolf], bond: 50, duration: 60,
                            cooldown: 300, costs: { resources: { energy: 5 } }, senses: %w[keen_scent], share_damage: 0.25,
                            owner_mods: [{ stat: "perception", value: 5 }], companion_mods: [{ stat: "strength", value: 3 }]
companion_sync :familiar_link, name: "Familiar link", templates: %w[owl_familiar], duration: 120, cooldown: 120,
                               senses: %w[sense_magic], owner_mods: [{ stat: "energy_control", value: 5 }]

# -- defeat, recovery, storage -------------------------------------------------------------------------------

companion_recovery :beast_rest, name: "Licking its wounds", outcome: :injury, delay: 120, health: 50, bond_loss: 1
companion_recovery :familiar_recall, name: "Back to the aether", outcome: :dismiss, health: 100
companion_recovery :unravel, name: "Unravelled", outcome: :terminate
companion_recovery :rebuild, name: "Wrecked", outcome: :reconstruct, npcs: %w[companions:tinker], costs: { money: { crowns: 20 } },
                             health: 100
companion_recovery :laid_up, name: "Laid up", outcome: :incapacitate, delay: 60, health: 40

companion_storage :stable, name: "the Kennels and Stables", rooms: %w[companions:stable], npcs: %w[companions:stablemaster],
                           hold: "companions:pens", categories: %w[beast mount], capacity: 30, fee: { crowns: 2 }, care: 0.5
companion_storage :workshop, name: "the Workshop", rooms: %w[companions:workshop], hold: "companions:pens",
                             categories: %w[construct], capacity: 10, care: 0.0
