# frozen_string_literal: true

# Universal Combat and Projectile System: the default definitions.
#
# Add "combat" to game.content_packs after "rpg", "resources" and
# "equipment". Everything here is an example a game may rename,
# reconfigure or remove from its own pack (listed after this one) or in
# the World Building Studio: the engine defines no action, formula,
# projectile, anatomy, injury, behavior or death policy of its own.
#
# The reference formulas are combat_policy numbers (see docs/COMBAT.md);
# change them here or in the Studio, or replace a stage with
# combat_formula hooks.
#
# The seed area "arena" (world/arena.json) has a yard, a shooting lane of
# six rooms with a gate and a window, a safe infirmary, a duelling ring,
# training NPCs and ranged weapons with ammunition.

# Modifier sources combat applies (injuries, states, death penalties).
help_topic :fighting, summary: "How fights work: attacking, defending, ranged, fleeing.",
                      commands: [["attack <who>", "start a fight; your basic attacks then happen on their own"], ["consider <who>", "size them up first"],
                                 ["defend dodge | block | parry", "how you defend"], ["dodge | block | parry", "react to an incoming blow, then 'counter'"],
                                 ["shoot | aim | throw | fire", "across rooms in sight"], ["flee <dir>", "run"], ["surrender", "give up"],
                                 ["combat", "your fight ('combat actions' for every action)"], ["perform <action>", "use one"], ["injuries", "your wounds"]],
                      examples: [["defend parry", "parry what comes"], ["shoot bandit", "across the room"], ["flee north", "get out"]],
                      text: <<~TEXT
  Safe rooms allow no fighting. Players fight each other only by consent
  ('duel', 'spar') or where the room allows it.
TEXT

modifier_source :injury
modifier_source :state
modifier_source :penalty

# NPCs fight with Health (players already have it).
configure_rpg_resource :health, npcs: true
configure_rpg_resource :stamina, npcs: true

# -- modes (all share one resolution framework) ---------------------------------------
combat_mode :hybrid, name: "Hybrid", auto_attack: true, auto_defense: false, manual_defense: true,
                     default_stance: :dodge, order: 1,
                     description: "Basic attacks are automatic; defenses, special attacks and abilities are chosen."
combat_mode :automatic, name: "Automatic", auto_attack: true, auto_defense: true, order: 2,
                        description: "Traditional MUD combat: attacks and defenses happen on their own."
combat_mode :manual, name: "Manual", auto_attack: false, auto_defense: false, manual_defense: true,
                     default_stance: :none, order: 3,
                     description: "Every attack and defense is chosen."
combat_mode :turn_based, name: "Turn-based", turn_based: true, auto_attack: false, auto_defense: true,
                         turn_seconds: 20, actions_per_turn: 1, initiative: { reflexes: 0.5, speed: 0.5 }, order: 4,
                         description: "Initiative order, one action per turn."
combat_mode :realtime, name: "Real-time", auto_attack: false, auto_defense: true, order: 5,
                       description: "Actions are chosen; timing, reactions and recovery decide."

# Everyone acts on the same two-second beat; an action takes whole
# rounds (docs/COMBAT.md#rounds-1035). A game chooses it with
# combat_policy default_mode: "rounds" (or a server with combat.mode).
combat_mode :rounds, name: "Rounds", rounds: true, round_seconds: 2, auto_attack: true, auto_defense: false, manual_defense: true,
                     default_stance: :dodge, queue_limit: 1, order: 6,
                     description: "Simultaneous rounds: actions are prepared, executed and recovered from in whole rounds."

# -- range bands within a room ------------------------------------------------------------
{ grapple: 0.5, close: 1, melee: 2, extended: 4, short: 15, medium: 40, long: 150 }.each_with_index do |(id, m), i|
  range_band id, meters: m, melee: m <= 4, order: i
end

# -- projectiles -------------------------------------------------------------------------
projectile_type :arrow, noun: "arrow", behavior: :direct, speed: 60, visibility: 35, sound: 30,
                        recover: 0.5, break: 0.2, embed: 0.2, deflect: true, on_miss: :miss
projectile_type :bolt, noun: "bolt", behavior: :direct, speed: 90, visibility: 30, sound: 25, recover: 0.4, break: 0.3
projectile_type :bullet, noun: "bullet", behavior: :direct, speed: 400, visibility: 5, sound: 100, recover: 0
projectile_type :thrown, noun: "thrown weapon", behavior: :direct, speed: 20, visibility: 70, sound: 20
projectile_type :javelin, noun: "javelin", behavior: :arcing, speed: 25, visibility: 75, sound: 20
projectile_type :firebolt, noun: "firebolt", behavior: :direct, speed: 30, visibility: 95, sound: 60, pattern: :blast
projectile_type :seeker, noun: "seeking dart", behavior: :homing, speed: 20, visibility: 50, sound: 40,
                         tracking: { rooms: 3, seconds: 6, turns: 2 }
projectile_type :beam, noun: "beam", behavior: :instant, visibility: 100, sound: 50

# -- area patterns ----------------------------------------------------------------------------
area_pattern :blast, shape: :radial, rooms: 5, depth: 1, falloff: 0.5, targets: 12
area_pattern :room, shape: :room, rooms: 1, targets: 20
area_pattern :cone, shape: :cone, rooms: 6, depth: 2, falloff: 0.3, targets: 12
area_pattern :line, shape: :line, rooms: 4, targets: 10, falloff: 0.1

# -- actions -------------------------------------------------------------------------------------
combat_action :attack, name: "Attack", category: :basic_attack, kind: :attack, uses: :weapon, auto: true,
                       costs: { stamina: 1 }, order: 1
combat_action :heavy, name: "Heavy attack", preparation_rounds: 1, category: :heavy_attack, kind: :attack, uses: :weapon, prep: 0.8,
                      mult: 1.6, flat_accuracy: -0.1, stagger: 0.25, costs: { stamina: 6 }, cooldown: 4, order: 2
combat_action :quick, name: "Quick attack", category: :quick_attack, kind: :attack, uses: :weapon, exec: 0.25,
                      recovery: 0.35, mult: 0.6, flat_accuracy: 0.05, costs: { stamina: 2 }, order: 3
combat_action :punch, name: "Punch", category: :unarmed_attack, kind: :attack, uses: :unarmed, costs: { stamina: 1 }, order: 4
combat_action :kick, name: "Kick", category: :unarmed_attack, kind: :attack, uses: :unarmed, mult: 1.3, prep: 0.3,
                     costs: { stamina: 3 }, order: 5
combat_action :bite, name: "Bite", category: :natural_attack, kind: :attack, uses: :natural, profile: "bite", order: 6
combat_action :claw, name: "Claw", category: :natural_attack, kind: :attack, uses: :natural, profile: "claw", order: 7
combat_action :shoot, name: "Shoot", category: :ranged_attack, kind: :attack, uses: :ranged, projectile: :arrow,
                      costs: { stamina: 1 }, order: 8
combat_action :throw, name: "Throw", category: :throw, kind: :attack, uses: :throw, projectile: :thrown, prep: 0.3,
                      costs: { stamina: 2 }, order: 9
combat_action :aim, name: "Aim", preparation_rounds: 0, category: :aim, kind: :utility, prep: 1.5, aim: 0.2, order: 10
combat_action :reload, name: "Reload", preparation_rounds: 1, category: :reload, kind: :utility, prep: 2.0, interruptible: true, order: 11
combat_action :block, name: "Block", category: :block, kind: :defense, defense: :block, exec: 0.1, recovery: 0.2, window: 1.5, reaction: true, order: 12
combat_action :parry, name: "Parry", category: :parry, kind: :defense, defense: :parry, exec: 0.1, recovery: 0.2, window: 1.2, reaction: true, order: 13
combat_action :dodge, name: "Dodge", category: :dodge, kind: :defense, defense: :dodge, exec: 0.1, recovery: 0.2, window: 1.2, reaction: true, order: 14
combat_action :counter, name: "Counterattack", category: :counter, kind: :attack, uses: :weapon, exec: 0.2, recovery: 0.4,
                        mult: 1.2, flat_accuracy: 0.1, costs: { stamina: 2 }, reaction: true, order: 15
combat_action :intercept, name: "Intercept", category: :intercept, kind: :defense, defense: :intercept, order: 16
combat_action :guard, name: "Guard", category: :defend, kind: :defense, defense: :guard, sets_state: :guarding, order: 17
combat_action :take_cover, name: "Take cover", preparation_rounds: 0, category: :take_cover, kind: :utility, prep: 0.5, order: 18
combat_action :grapple, name: "Grapple", preparation_rounds: 0, category: :grapple, kind: :utility, grapple: :start, prep: 0.4,
                        costs: { stamina: 4 }, cooldown: 3, order: 19
combat_action :escape, name: "Escape", preparation_rounds: 0, category: :escape, kind: :utility, grapple: :escape, prep: 0.5,
                       costs: { stamina: 3 }, order: 20
combat_action :release, name: "Release", category: :escape, kind: :utility, grapple: :release, order: 21
combat_action :approach, name: "Approach", category: :reposition, kind: :move, move: -1, exec: 0.5, order: 22
combat_action :retreat, name: "Retreat", category: :reposition, kind: :move, move: 1, exec: 0.6,
                        costs: { stamina: 2 }, order: 23
combat_action :flee, name: "Flee", preparation_rounds: 0, category: :flee, kind: :utility, prep: 0.8, order: 24
combat_action :disengage, name: "Disengage", preparation_rounds: 0, category: :disengage, kind: :utility, prep: 1.0, order: 25
combat_action :surrender, name: "Surrender", category: :surrender, kind: :utility, order: 26
combat_action :firebolt, name: "Firebolt", category: :special, kind: :attack, uses: :none, projectile: :firebolt,
                         range: { rooms: 3, effective: 2 }, prep: 1.0, cooldown: 6,
                         damage: [{ type: "fire", base: [6, 12], stat: { ability_output: 1.0, energy_control: 0.3 } }],
                         accuracy: { energy_control: 0.7, perception: 0.3 }, costs: { energy: 15 }, order: 30
combat_action :shockwave, name: "Shockwave", category: :special, kind: :attack, uses: :none, pattern: :room, prep: 1.2,
                          damage: [{ type: "blunt", base: [3, 6], stat: { ability_output: 1.0 } }], cooldown: 10,
                          costs: { energy: 20 }, order: 31

# -- anatomy ------------------------------------------------------------------------------------
hit_anatomy :humanoid, name: "Humanoid" do
  part :head, weight: 1, vital: true, covers: %w[head face]
  part :neck, weight: 0.4, vital: true, covers: %w[neck]
  part :torso, weight: 4, covers: %w[chest waist shoulders]
  part :back, weight: 1.5, covers: %w[back]
  part :arms, weight: 2, limb: true, grip: true, covers: %w[arms wrists], required_for: %w[grapple]
  part :hands, weight: 0.8, limb: true, grip: true, covers: %w[hands primary_hand secondary_hand]
  part :legs, weight: 2.5, limb: true, covers: %w[legs], required_for: %w[reposition flee]
  part :feet, weight: 0.8, limb: true, covers: %w[feet]
end
hit_anatomy :quadruped, name: "Quadruped" do
  part :head, weight: 1.5, vital: true, covers: %w[head]
  part :body, weight: 5, covers: %w[back chest]
  part :legs, weight: 3, limb: true, covers: %w[legs feet], required_for: %w[flee reposition]
  part :tail, weight: 0.5, covers: %w[tail]
end

# -- injuries -------------------------------------------------------------------------------------
injury_type :bruise, severity: :minor, categories: %w[physical], types: %w[blunt], threshold: 8, heal: 300, order: 1
injury_type :cut, severity: :minor, types: %w[slashing piercing], threshold: 8, heal: 300,
                  bleed: { rate: 1, interval: 4, seconds: 12 }, order: 2
injury_type :deep_wound, severity: :severe, types: %w[slashing piercing], threshold: 25, heal: 3600,
                         bleed: { rate: 2, interval: 3, seconds: 30 }, mods: [{ stat: :speed, op: :percent, value: -10 }], order: 3
injury_type :fracture, severity: :severe, types: %w[blunt], parts: %w[arms legs hands feet], threshold: 25, heal: 7200,
                       disable: true, mods: [{ stat: :strength, op: :percent, value: -15 }], order: 4
injury_type :concussion, severity: :severe, types: %w[blunt], parts: %w[head], threshold: 20, heal: 1800,
                         state: :stunned, mods: [{ stat: :perception, op: :percent, value: -20 }], order: 5
injury_type :burn, severity: :moderate, types: %w[fire], threshold: 12, heal: 1200,
                   mods: [{ stat: :reflexes, op: :percent, value: -5 }], order: 6
injury_type :mortal_wound, severity: :critical, categories: %w[physical], threshold: 45, heal: 14_400,
                           bleed: { rate: 3, interval: 3, seconds: 60 }, worsens: { into: "mortal_wound", seconds: 600 }, order: 7

# -- states ---------------------------------------------------------------------------------------
combat_state :staggered, priority: 30, duration: 1.5, restricts: %w[heavy_attack counter], message: "You stagger!",
                         ends: "You regain your footing."
combat_state :stunned, priority: 60, duration: 2.5, restricts: %w[all], message: "You are stunned!", ends: "Your head clears."
combat_state :restrained, priority: 50, restricts: %w[reposition flee heavy_attack ranged_attack throw]
combat_state :guarding, priority: 10, duration: 10
combat_state :in_cover, priority: 10, duration: 30
combat_state :surrendered, priority: 40, duration: 30, restricts: %w[basic_attack heavy_attack quick_attack special ranged_attack throw]
combat_state :incapacitated, priority: 90, helpless: true, restricts: %w[all]
combat_state :unconscious, priority: 95, helpless: true, restricts: %w[all], excludes: %w[guarding in_cover]
combat_state :hidden, priority: 5, duration: 60

# -- NPC behaviors -----------------------------------------------------------------------------------
combat_behavior :balanced, aggression: 0.5, caution: 0.5, flee_at: 10, target: :threat, defend: :auto, alert: true
combat_behavior :aggressive, aggression: 0.9, caution: 0.1, flee_at: 0, target: :weakest, defend: :auto, pursue: 3, alert: true
combat_behavior :defensive, aggression: 0.3, caution: 0.8, flee_at: 15, target: :attacker, defend: :parry
combat_behavior :opportunistic, aggression: 0.6, caution: 0.6, flee_at: 25, target: :weakest
combat_behavior :protective, aggression: 0.6, caution: 0.4, flee_at: 5, protect: true, target: :threat, alert: true
combat_behavior :cautious, aggression: 0.3, caution: 0.9, flee_at: 40, cover: true, ranged: true
combat_behavior :cowardly, aggression: 0.1, caution: 1.0, flee_at: 60, surrender_at: 20
combat_behavior :berserk, aggression: 1.0, caution: 0.0, berserk: true, target: :nearest, defend: :none, pursue: 5
combat_behavior :territorial, aggression: 0.7, caution: 0.4, flee_at: 10, territorial: 1, pursue: 1
combat_behavior :tactical, aggression: 0.6, caution: 0.6, flee_at: 20, ranged: true, cover: true, target: :threat, reload: true

# -- defeat and death -----------------------------------------------------------------------------------
death_policy :player_defeat, outcome: :death, corpse: false, items: :keep, respawn: :start, delay: 10, health: 50,
                             penalty: { stamina: 50 }, recovery: 60, message: "You are struck down!"
death_policy :npc_death, outcome: :death, corpse: true, items: :corpse, decay: 600
death_policy :duel_defeat, outcome: :surrender, rewards: false, message: "You yield the duel."
death_policy :spar_defeat, outcome: :incapacitate, recovery: 5, health: 30, rewards: false, message: "You are beaten in the spar."

reward_policy :standard, distribution: :contribution, min_share: 10, purse: true, loot: true, lock: 120, quest: true

# -- simulation scenarios (combatsim / the Studio's Combat Simulator) ------------------------------
# Each side: stats ({all: n} for every statistic, then overrides), weapon,
# armor, shield, ammo {proto, count}, health, behavior, count, rooms (start
# that many rooms east), moving (keeps changing room). See docs/COMBAT.md.
sword = "armory:steel_sword"
base = { stats: { all: 20 }, weapon: sword }
combat_scenario :equal_duel, name: "Equal fighters", battles: 1000, seed: 1,
                             sides: [base.merge(name: "A"), base.merge(name: "B")]
%i[strength speed durability reflexes perception].each_with_index do |st, i|
  combat_scenario :"#{st}_focus", name: "#{st.to_s.capitalize}-focused against equal", battles: 1000, seed: 10 + i,
                                  sides: [base.merge(name: st.to_s.capitalize, stats: { all: 20, st => 40 }), base.merge(name: "Equal")]
end
combat_scenario :strength_vs_speed, name: "Strength against Speed", battles: 1000, seed: 2,
                                    sides: [base.merge(name: "Strong", stats: { all: 20, strength: 40, speed: 10 }),
                                            base.merge(name: "Fast", stats: { all: 20, speed: 40, strength: 10 })]
combat_scenario :weapons, name: "Sword against war hammer", battles: 1000, seed: 3,
                          sides: [base.merge(name: "Sword"), base.merge(name: "Hammer", weapon: "armory:war_hammer")]
combat_scenario :armor, name: "Mail against leather", battles: 1000, seed: 4,
                        sides: [base.merge(name: "Mail", armor: ["armory:mail_hauberk"]),
                                base.merge(name: "Leather", armor: ["armory:leather_coat"])]
combat_scenario :armed_vs_unarmed, name: "Armed against unarmed", battles: 1000, seed: 5,
                                   sides: [base.merge(name: "Armed"), { name: "Unarmed", stats: { all: 20 } }]
combat_scenario :melee_vs_ranged, name: "Swordsman against archer two rooms away", battles: 500, seed: 6, rooms: 2,
                                  sides: [base.merge(name: "Swordsman", behavior: "aggressive"),
                                          { name: "Archer", stats: { all: 20 }, weapon: "arena:short_bow", rooms: 2,
                                            ammo: { proto: "arena:arrow", count: 40 }, behavior: "tactical" }]
combat_scenario :full_vs_partial_set, name: "Complete set against partial set", battles: 1000, seed: 7,
                                      sides: [base.merge(name: "Complete", weapon: "armory:shadow_blade",
                                                         armor: %w[armory:shadow_hood armory:shadow_mask armory:shadow_cloak armory:shadow_gloves armory:shadow_boots]),
                                              base.merge(name: "Partial", weapon: "armory:shadow_blade",
                                                         armor: %w[armory:shadow_hood armory:shadow_mask])]
combat_scenario :one_vs_group, name: "One strong fighter against three", battles: 500, seed: 8,
                               sides: [base.merge(name: "Champion", stats: { all: 40 }, health: 200),
                                       base.merge(name: "Group", count: 3)]
combat_scenario :moving_target, name: "Archer against a moving target", battles: 500, seed: 9, rooms: 3,
                                sides: [{ name: "Archer", stats: { all: 20 }, weapon: "arena:longbow", ammo: { proto: "arena:arrow", count: 60 },
                                          behavior: "tactical" },
                                        base.merge(name: "Runner", rooms: 2, moving: true, behavior: "aggressive")]
combat_scenario :obstructed, name: "Archers in cover against archers in the open", battles: 500, seed: 15, rooms: 1,
                             room: { cover: 30 },
                             sides: [{ name: "Covered", stats: { all: 20 }, weapon: "arena:short_bow", ammo: { proto: "arena:arrow", count: 40 },
                                       behavior: "cautious", cover: true },
                                     { name: "Open", stats: { all: 20 }, weapon: "arena:short_bow", ammo: { proto: "arena:arrow", count: 40 },
                                       rooms: 1, behavior: "aggressive" }]

# -- what the states mean, on their help pages -------------------------------------------------------
help_details :state,
             staggered: "You lost your balance. You cannot use heavy attacks or counters, but you can still defend yourself and make light attacks. It ends by itself after a moment, when you have your balance back.",
             stunned: "You cannot do anything: no attacks, no techniques and no defense. It lasts only a few seconds and ends by itself. Someone on your side can protect you until you can act again.",
             restrained: "Someone or something is holding you. You cannot walk away, flee, throw, shoot or use heavy weapons, but light attacks still work. Use 'escape' to get free. Each try costs stamina.",
             guarding: "You are protecting yourself or the person next to you, and you take less damage while it lasts. It ends after a few seconds, so use it again if you still need it.",
             in_cover: "You are behind something solid. You are much harder to hit from a distance, but not by someone next to you. You lose it when you move away, and it ends by itself after a while.",
             surrendered: "You gave up the fight. Your opponents no longer treat you as an enemy, and you cannot attack anyone for half a minute. After that you can fight again, and others can attack you again too.",
             incapacitated: "You are down and cannot do anything, not even defend yourself. It ends when someone treats you or after some time. What else happens depends on the kind of fight.",
             unconscious: "You do not see or hear what happens around you, and you cannot act or defend yourself. It ends when someone treats you or when you wake up by yourself after a while. Until then you need others to protect you.",
             hidden: "Nobody has noticed you. Nobody can aim at you, and your first attack is a surprise. It ends when you attack or after about a minute. Someone with high Perception may find you sooner."
