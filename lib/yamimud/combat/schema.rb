# frozen_string_literal: true

module YamiMUD
  # Universal Combat and Projectile System (0.14.0).
  #
  # Every combat mode, action, range band, projectile type, area pattern,
  # anatomy, injury, state, NPC behavior, death and reward policy, and
  # simulation scenario is a definition: declared by content packs (the DSL
  # in Combat::PackDSL) and refined by builders as global records in the
  # World Building Studio. The engine defines none of them, and the
  # reference formulas are policy data (combat_policy), so a game changes
  # how combat works without changing the engine. Without a pack declaring
  # combat definitions the system is dormant. See docs/COMBAT.md.
  module Combat
    Def = Gear::Def
    COND = { type: :json }.freeze # a condition (Gear::Conditions)

    KINDS = {
      mode: { record: "combat_mode", dsl: :combat_mode, fields: {
        "name" => { type: :string }, "description" => { type: :text },
        "auto_attack" => { type: :bool }, "auto_defense" => { type: :bool }, "manual_defense" => { type: :bool },
        "turn_based" => { type: :bool }, "turn_seconds" => { type: :num, min: 0.5, max: 600 },
        "actions_per_turn" => { type: :int, min: 1, max: 10 }, "initiative" => { type: :hash }, "order" => { type: :int },
        "default_stance" => { type: :choice, in: %w[dodge block parry none] },
        # (1.0.35) round-based combat (Combat::Rounds): everyone acts on the
        # same beat, and an action takes whole rounds
        "rounds" => { type: :bool }, "round_seconds" => { type: :num, min: 0.5, max: 30 },
        "queue_limit" => { type: :int, min: 1, max: 5 }, "queue_full" => { type: :choice, in: %w[replace refuse] },
        "reactions" => { type: :bool }, "reactions_per_round" => { type: :int, min: 0, max: 5 },
        "reaction_stages" => { type: :list }, "reaction_bonus" => { type: :num, min: 0, max: 1 }, "reaction_costs" => { type: :hash },
        "interruptions" => { type: :bool }, "show_round_headers" => { type: :bool }, "max_prep" => { type: :int, min: 1, max: 10 }, "technique_recovery" => { type: :int, min: 0, max: 5 }, "basic_attacks" => { type: :hash },
        "tempo" => { type: :hash }, "round_stats" => { type: :hash }, "weapons" => { type: :hash }, "weapon_worth" => { type: :hash }, "resist" => { type: :hash },
        "npc_counter" => { type: :num, min: 0, max: 1 }, "npc_flee" => { type: :num, min: 0, max: 1 }, "npc_tactics" => { type: :num, min: 0, max: 1 }, "defense_span" => { type: :num, min: 0, max: 10 }
      } },
      band: { record: "range_band", dsl: :range_band, fields: {
        "name" => { type: :string }, "meters" => { type: :num, min: 0, max: 100_000 }, "order" => { type: :int },
        "melee" => { type: :bool }
      } },
      projectile: { record: "projectile_type", dsl: :projectile_type, fields: {
        "name" => { type: :string }, "noun" => { type: :string }, "description" => { type: :text },
        "behavior" => { type: :choice, in: %w[instant direct arcing homing piercing area ricochet continuous returning] },
        "speed" => { type: :num, min: 0.1, max: 1_000_000 }, "room_time" => { type: :num, min: 0, max: 60 },
        "visibility" => { type: :num, min: 0, max: 100 }, "sound" => { type: :num, min: 0, max: 100 },
        "pierce" => { type: :int, min: 0, max: 20 }, "pattern" => { type: :id, ref: :pattern },
        "tracking" => { type: :hash }, "lifetime" => { type: :num, min: 0.1, max: 600 },
        "recover" => { type: :num, min: 0, max: 1 }, "break" => { type: :num, min: 0, max: 1 },
        "embed" => { type: :num, min: 0, max: 1 }, "intercept" => { type: :bool }, "detectable" => { type: :bool },
        "deflect" => { type: :bool }, "ricochet" => { type: :hash }, "duration" => { type: :num, min: 0, max: 60 },
        "returns" => { type: :bool }, "on_miss" => { type: :choice, in: %w[miss continue expire strike_other area] },
        "messages" => { type: :hash }, "order" => { type: :int }
      } },
      pattern: { record: "area_pattern", dsl: :area_pattern, fields: {
        "name" => { type: :string }, "description" => { type: :text },
        "shape" => { type: :choice, in: %w[single targets room adjacent line cone radial custom] },
        "rooms" => { type: :int, min: 1, max: 100 }, "targets" => { type: :int, min: 1, max: 1000 },
        "depth" => { type: :int, min: 0, max: 20 }, "falloff" => { type: :num, min: 0, max: 1 },
        "friendly_fire" => { type: :bool }, "through_doors" => { type: :bool }, "paths" => { type: :list },
        "delay" => { type: :num, min: 0, max: 60 }, "persist" => { type: :num, min: 0, max: 600 },
        "interval" => { type: :num, min: 0.5, max: 60 }, "order" => { type: :int }
      } },
      anatomy: { record: "hit_anatomy", dsl: :hit_anatomy, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "parts" => { type: :hash }
      } },
      injury: { record: "injury_type", dsl: :injury_type, fields: {
        "name" => { type: :string }, "description" => { type: :text },
        "severity" => { type: :choice, in: %w[minor moderate severe critical] },
        "types" => { type: :ids }, "categories" => { type: :ids }, "parts" => { type: :ids },
        "threshold" => { type: :num, min: 0, max: 1000 }, "mods" => { type: :list }, "restrict" => { type: :ids },
        "bleed" => { type: :hash }, "disable" => { type: :bool }, "heal" => { type: :num, min: 0, max: 31_536_000 },
        "persistent" => { type: :bool }, "worsens" => { type: :hash }, "state" => { type: :id },
        "message" => { type: :string }, "order" => { type: :int }
      } },
      state: { record: "combat_state", dsl: :combat_state, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "priority" => { type: :int, min: 0, max: 100 },
        "duration" => { type: :num, min: 0, max: 86_400 }, "restricts" => { type: :ids }, "excludes" => { type: :ids },
        "mods" => { type: :list }, "flags" => { type: :ids }, "message" => { type: :string },
        "ends" => { type: :string }, "helpless" => { type: :bool },
        # (1.0.12) presentation only: transform (a transformation, announced
        # and named in narration); presentation: { kind: buff|debuff|
        # transformation, phrase: "Wreathed in flame", announce: "..." }
        "transform" => { type: :bool }, "presentation" => { type: :hash }, "order" => { type: :int }
      } },
      behavior: { record: "combat_behavior", dsl: :combat_behavior, fields: {
        "name" => { type: :string }, "description" => { type: :text },
        "aggression" => { type: :num, min: 0, max: 1 }, "caution" => { type: :num, min: 0, max: 1 },
        "flee_at" => { type: :num, min: 0, max: 100 }, "surrender_at" => { type: :num, min: 0, max: 100 },
        "protect" => { type: :bool }, "ranged" => { type: :bool }, "cover" => { type: :bool },
        "pursue" => { type: :int, min: 0, max: 20 }, "alert" => { type: :bool }, "berserk" => { type: :bool },
        "territorial" => { type: :int, min: 0, max: 20 }, "reload" => { type: :bool }, "dodge" => { type: :bool },
        "target" => { type: :choice, in: %w[threat nearest weakest strongest attacker random] },
        "defend" => { type: :choice, in: %w[auto dodge block parry none] },
        "think" => { type: :num, min: 0.2, max: 30 }, "order" => { type: :int }
      } },
      death: { record: "death_policy", dsl: :death_policy, fields: {
        "name" => { type: :string }, "description" => { type: :text },
        "outcome" => { type: :choice, in: %w[death incapacitate unconscious surrender] },
        "corpse" => { type: :bool }, "items" => { type: :choice, in: %w[keep corpse drop] },
        "currency" => { type: :choice, in: %w[keep corpse drop] },
        "respawn" => { type: :choice, in: %w[none start home room] }, "room" => { type: :string },
        "delay" => { type: :num, min: 0, max: 86_400 }, "health" => { type: :num, min: 0, max: 100 },
        "penalty" => { type: :hash }, "mods" => { type: :list }, "recovery" => { type: :num, min: 0, max: 86_400 },
        "permanent" => { type: :bool }, "decay" => { type: :num, min: 0, max: 604_800 }, "lethal" => { type: :bool },
        "rewards" => { type: :bool }, "message" => { type: :string }
      } },
      reward: { record: "reward_policy", dsl: :reward_policy, fields: {
        "name" => { type: :string }, "description" => { type: :text },
        "distribution" => { type: :choice, in: %w[contribution equal killer] },
        "min_share" => { type: :num, min: 0, max: 100 }, "purse" => { type: :bool }, "mint" => { type: :hash },
        "loot" => { type: :bool }, "lock" => { type: :num, min: 0, max: 86_400 }, "faction" => { type: :hash },
        "quest" => { type: :bool }, "players_only" => { type: :bool },
        # (1.0.10) what counts as contribution: {"damage": 1, "taken": 0, "support": 0}
        # damage done to the victim, damage taken from it (defence), support given
        # to allies in the fight (healing, protection); defaults keep damage only
        "contribution" => { type: :hash }
      } },
      scenario: { record: "combat_scenario", dsl: :combat_scenario, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "sides" => { type: :list },
        "battles" => { type: :int, min: 1, max: 1_000_000 }, "seed" => { type: :int }, "rooms" => { type: :int, min: 0, max: 10 },
        "room" => { type: :hash }, "limit" => { type: :num, min: 1, max: 86_400 }, "mode" => { type: :id },
        "notes" => { type: :text }
      } },
      action: { record: "combat_action", dsl: :combat_action, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "category" => { type: :id },
        "kind" => { type: :choice, in: %w[attack defense move utility] },
        "uses" => { type: :choice, in: %w[weapon natural unarmed ranged throw none] }, "profile" => { type: :string },
        "mounted" => { type: :choice, in: %w[rider mount active] },
        "damage" => { type: :list }, "accuracy" => { type: :hash }, "power" => { type: :hash },
        "prep" => { type: :num, min: 0, max: 60 }, "exec" => { type: :num, min: 0, max: 60 },
        "recovery" => { type: :num, min: 0, max: 60 }, "cooldown" => { type: :num, min: 0, max: 3600 },
        "interruptible" => { type: :bool }, "priority" => { type: :int, min: -100, max: 100 },
        "costs" => { type: :hash }, "refund" => { type: :choice, in: %w[none full prep] },
        "reach" => { type: :id, ref: :band }, "min_band" => { type: :id, ref: :band }, "range" => { type: :hash },
        "projectile" => { type: :id, ref: :projectile }, "pattern" => { type: :id, ref: :pattern },
        "hits" => { type: :int, min: 1, max: 20 }, "targets" => { type: :int, min: 1, max: 100 },
        "defense" => { type: :choice, in: %w[dodge block parry counter intercept guard cover] },
        "window" => { type: :num, min: 0, max: 10 }, "states" => { type: :ids }, "sets_state" => { type: :id },
        "move" => { type: :int, min: -6, max: 6 }, "grapple" => { type: :choice, in: %w[start maintain escape release] },
        "requires" => COND, "effects" => { type: :list }, "messages" => { type: :hash },
        "auto" => { type: :bool }, "flat_accuracy" => { type: :num, min: -1, max: 1 },
        "crit" => { type: :num, min: -1, max: 1 }, "stagger" => { type: :num, min: 0, max: 1 },
        "aim" => { type: :num, min: 0, max: 1 }, "nonlethal" => { type: :bool }, "stats" => { type: :hash },
        "mult" => { type: :num, min: 0, max: 100 },
        # (1.0.11) who may use it: anyone (default), or only non-player
        # combatants (a creature's special attack)
        "users" => { type: :choice, in: %w[any npcs] },
        # (1.0.12) presentation only: { kind: technique|spell|tech|ultimate|
        # ability|defense|basic } (its header), noun: what narration calls
        # it ("Ren's Drone Strike peppers..."), never how it resolves
        "presentation" => { type: :hash },
        "order" => { type: :int },
        # (1.0.16) short words players may type for it (Combat::Shortcuts)
        "aliases" => { type: :list }, "does" => { type: :list }, # (1.0.36: what scripts add to it, in words, for its help page)
        # (1.0.16) automatic use (Combat::AutoTech): allowed (default),
        # permission (an ultimate: only with 'autotech ultimates on'), never
        "automation" => { type: :choice, in: %w[allowed permission never] },
        # whom it is for when used automatically: enemy, ally (or yourself),
        # self (only), area (its own targeting); inferred from kind if unset
        "auto_target" => { type: :choice, in: %w[enemy ally self area] },
        # (1.0.35) in a rounds mode (docs/COMBAT.md#rounds-1035)
        "preparation_rounds" => { type: :int, min: 0, max: 10 }, "execution_rounds" => { type: :int, min: 1, max: 10 },
        "recovery_rounds" => { type: :int, min: 0, max: 10 }, "reaction" => { type: :bool },
        "cooldown_from" => { type: :choice, in: %w[preparation execution completion] },
        "pay" => { type: :choice, in: %w[preparation execution] }, "movement" => { type: :choice, in: %w[free hold cancel] },
        "on_lost" => { type: :choice, in: %w[cancel miss] }, "interrupt_resist" => { type: :num, min: 0, max: 1 },
        "interrupted_by" => { type: :list }, "discipline" => { type: :choice, in: %w[physical energy technical] },
        "preparation_stat" => { type: :id }, "stages" => { type: :hash }, "round_worth" => { type: :num, min: 0, max: 10 },
        "round_gain" => { type: :num, min: 0, max: 100 }
      } },
      policy: { record: "combat_policy", dsl: nil, fields: {
        "default_mode" => { type: :id }, "modes" => { type: :ids }, "random" => { type: :num, min: 0, max: 1 },
        "stat_ref" => { type: :num, min: 1, max: 100_000 }, "timing" => { type: :hash }, "accuracy" => { type: :hash },
        "detection" => { type: :hash }, "defense" => { type: :hash }, "damage" => { type: :hash },
        "damage_stats" => { type: :hash }, "mitigation" => { type: :hash }, "crit" => { type: :hash },
        "range_model" => { type: :choice, in: %w[rooms physical hybrid] }, "room_size" => { type: :hash },
        "default_room_size" => { type: :string }, "max_rooms" => { type: :int, min: 1, max: 50 },
        "default_band" => { type: :id }, "ranged_band" => { type: :id }, "projectiles" => { type: :hash }, "area" => { type: :hash },
        "queue" => { type: :int, min: 1, max: 10 }, "simultaneous" => { type: :bool }, "pvp" => { type: :bool },
        "safe_flag" => { type: :id }, "friendly_fire" => { type: :bool }, "logout" => { type: :choice, in: %w[block allow] },
        "logout_seconds" => { type: :num, min: 0, max: 600 }, "linkdead" => { type: :choice, in: %w[defend flee fight] },
        "anatomy" => { type: :id }, "injuries" => { type: :bool }, "death" => { type: :hash }, "reward" => { type: :id },
        "threat" => { type: :hash }, "log" => { type: :hash }, "flee" => { type: :hash }, "grapple" => { type: :hash },
        "wear" => { type: :hash }, "engage_timeout" => { type: :num, min: 5, max: 3600 }, "weather" => { type: :hash },
        "dark" => { type: :num, min: 0, max: 1 }, "elevation" => { type: :hash }, "cover" => { type: :hash },
        "npc_ammo" => { type: :choice, in: %w[carried supplied] }, "basic_action" => { type: :id }, "unarmed" => { type: :string }, "npc_health" => { type: :bool },
        "equip_lock" => { type: :num, min: 0, max: 60 }, "max_damage" => { type: :num, min: 1, max: 1e9 },
        "flood" => { type: :hash }, "awareness" => { type: :hash }, "movement" => { type: :hash },
        "scale" => { type: :hash }, "vital" => { type: :id }
      } }
    }.freeze

    # The reference formulas. Every number is a policy value: packs and
    # builders change them (combat_policy) without code. Hooks (packs
    # only) can replace any stage (Combat::PackDSL).
    DEFAULT_POLICY = {
      "default_mode" => "hybrid", "modes" => [], "random" => 1.0, "stat_ref" => 20.0,
      # Seconds; Speed scales execution and movement, Reflexes the start of
      # a reaction: factor = 2 * ref / (ref + stat), clamped.
      # Statistic keys are the combatant's ("speed") unless they name the
      # controller ("controller.reflexes"): a pilot's own statistics count
      # only where a game's policy says so.
      # factor = (2 ref / (ref + stat)) ** curve: 1 at ref; curve 0.35 keeps a
      # doubled statistic from doubling the pace of attacks.
      "timing" => { "prep" => 0.0, "exec" => 0.6, "recovery" => 0.8, "reaction" => 0.25, "factor_min" => 0.35,
                    "factor_max" => 2.5, "curve" => 0.35, "min_gap" => 0.1, "turn_seconds" => 6.0,
                    "exec_stats" => { "speed" => 1.0 }, "recovery_stats" => { "speed" => 0.5, "strength" => 0.5 },
                    "reaction_stats" => { "reflexes" => 1.0 }, "control_latency" => 0.0 },
      # Contests are ratios a / (a + d) of weighted statistics, never one
      # statistic alone; base shifts the even contest.
      "accuracy" => { "base" => 0.8, "attack" => { "perception" => 0.6, "speed" => 0.2, "reflexes" => 0.2 },
                      "evade" => { "reflexes" => 0.5, "speed" => 0.25, "perception" => 0.25 }, "spread" => 0.6, "min" => 0.05, "max" => 0.97,
                      "per_room" => 0.08, "moving" => 0.15, "aim" => 0.15 },
      "detection" => { "base" => 0.85, "engaged" => 0.15, "weights" => { "perception" => 1.0 },
                       "stealth" => { "reflexes" => 0.0 }, "per_room" => 0.1, "min" => 0.02, "max" => 0.99 },
      "defense" => {
        "dodge" => { "base" => 0.3, "weights" => { "reflexes" => 0.6, "speed" => 0.4 }, "against" => { "perception" => 0.8, "speed" => 0.2 }, "exec" => 0.25 },
        "block" => { "base" => 0.45, "weights" => { "strength" => 0.6, "reflexes" => 0.4 }, "against" => { "strength" => 1.0 }, "exec" => 0.15 },
        "parry" => { "base" => 0.3, "weights" => { "reflexes" => 0.6, "speed" => 0.2, "strength" => 0.2 }, "against" => { "strength" => 0.6, "speed" => 0.4 }, "exec" => 0.15 },
        "intercept" => { "base" => 0.25, "weights" => { "reflexes" => 0.5, "perception" => 0.5 }, "against" => { "speed" => 1.0 }, "exec" => 0.25 },
        # lead: seconds of warning an engaged defender has from watching the
        # opponent (wind-up) beyond the attack's execution itself.
        "lead" => 0.3, "partial" => 0.5, "partial_band" => 0.15, "max" => 0.9, "extra_attack" => 0.12, "limit" => 3, "per_seconds" => 2.0,
        "costs" => { "dodge" => { "stamina" => 2 }, "block" => { "stamina" => 1 }, "parry" => { "stamina" => 1 } },
        "counter_window" => 1.0, "counter_chain" => 1, "guard" => 0.15, "auto" => %w[parry block dodge]
      },
      "damage" => { "rounding" => "round", "min" => 0, "minimum_hit" => 1, "glancing" => 0.5, "partial" => 0.5,
                    "unarmed" => [1, 3], "falloff" => 0.1, "position" => {}, "flat" => 0 },
      # Which statistics add to damage of a damage-type category, as
      # weight * stat / (stat + ref): saturating, never exponential.
      "damage_stats" => { "physical" => { "strength" => 1.5 }, "energy" => { "ability_output" => 1.0, "energy_control" => 0.25 },
                          "elemental" => { "ability_output" => 1.0 }, "mental" => { "ability_output" => 0.8, "intelligence" => 0.2 },
                          "chemical" => {} },
      "mitigation" => { "mode" => "subtractive", "durability" => 0.5, "durability_categories" => %w[physical],
                        "durability_stats" => { "durability" => 1.0 },
                        "layers" => 0.5, "max" => 0.9, "shield" => 1.0, "cover" => 0.5 },
      "crit" => { "enabled" => true, "base" => 0.05, "attack" => { "perception" => 0.5, "intelligence" => 0.5 },
                  "defend" => { "reflexes" => 0.5, "perception" => 0.5 }, "multiplier" => 1.5, "max" => 0.35,
                  "fumble" => 0.02, "exceptional_defense" => 0.05 },
      "range_model" => "rooms", "max_rooms" => 10, "default_room_size" => "medium",
      "room_size" => { "tiny" => 3, "small" => 6, "medium" => 12, "large" => 25, "huge" => 50, "vast" => 120 },
      "default_band" => "melee", "ranged_band" => "short",
      "projectiles" => { "max_active" => 5000, "max_life" => 30, "max_rooms" => 12, "per_actor" => 8, "room_time" => 0.25 },
      "area" => { "max_rooms" => 25, "max_targets" => 50, "max_persist" => 5 },
      "queue" => 3, "simultaneous" => true, "pvp" => false, "safe_flag" => "safe", "friendly_fire" => false,
      "logout" => "block", "logout_seconds" => 15, "linkdead" => "defend",
      "anatomy" => "humanoid", "injuries" => true,
      "death" => { "player" => "player_defeat", "npc" => "npc_death", "duel" => "duel_defeat", "spar" => "spar_defeat" },
      "reward" => "standard",
      "threat" => { "enabled" => true, "damage" => 1.0, "decay" => 0.05, "taunt" => 1.0, "switch" => 1.2 },
      "log" => { "engagement" => 50, "retained" => 200, "detail" => true },
      "flee" => { "base" => 0.5, "weights" => { "speed" => 1.0 }, "against" => { "speed" => 1.0 }, "delay" => 1.0,
                  "costs" => { "stamina" => 5 } },
      "grapple" => { "attack" => { "strength" => 0.6, "speed" => 0.2, "reflexes" => 0.2 },
                     "defend" => { "strength" => 0.5, "speed" => 0.3, "reflexes" => 0.2 }, "base" => 0.45,
                     "maintain" => { "stamina" => 2 }, "interval" => 3.0, "max_seconds" => 30, "escape" => 0.35 },
      "wear" => { "weapon" => 0.5, "armor" => 0.05, "shield" => 0.2, "projectile" => 0.1, "types" => {}, "flush" => 1.0 },
      "engage_timeout" => 30.0,
      "weather" => { "fog" => 0.5, "rain" => 0.15, "storm" => 0.3, "snow" => 0.2, "blizzard" => 0.5 },
      "dark" => 0.5, "elevation" => { "per_meter" => 0.005, "max" => 0.15 },
      "cover" => { "room" => 0.5, "take" => 40, "max" => 0.75 },
      "npc_ammo" => "carried", "basic_action" => "attack", "unarmed" => "fist:punch", "npc_health" => true, "equip_lock" => 1.0,
      "max_damage" => 1_000_000.0,
      "flood" => { "per_second" => 6, "burst" => 10 },
      "awareness" => { "hear" => 2, "see" => 4 },
      "movement" => { "step" => 0.8, "weights" => { "speed" => 1.0 } },
      # Physical scale (Combatant.scale): hitting something bigger is easier,
      # by `hit` per doubling. 0 turns scale off.
      "scale" => { "hit" => 0.08, "max" => 0.3 },
      "vital" => "health"
    }.freeze

    MERGED_POLICY = %w[timing accuracy detection defense damage damage_stats mitigation crit room_size projectiles area
                       death threat log flee grapple wear weather elevation cover flood awareness movement scale].freeze

    KIND_BY_RECORD = KINDS.to_h { |k, v| [v[:record], k] }.freeze
    RECORD_TYPES = KINDS.to_h do |_k, v|
      fields = v[:fields].transform_values do |f|
        case f[:type]
        when :string, :choice then :string
        when :text then :text
        when :num then :num
        when :int then :int
        when :bool then :bool
        when :id then :id
        when :ids then :list
        when :hash then :hash
        else :json
        end
      end
      [v[:record], fields.merge("enabled" => :bool, "notes" => :text)]
    end.freeze

    # What an NPC prototype may say about its combat ("combat" field).
    PROTO_FIELDS = {
      "behavior" => { type: :id }, "anatomy" => { type: :id }, "death" => { type: :id }, "reward" => { type: :id },
      "natural" => { type: :string }, "actions" => { type: :ids }, "protected" => { type: :bool },
      "aggressive" => { type: :bool }, "hostile" => { type: :ids }, "mode" => { type: :id },
      "assist" => { type: :ids }, "allies" => { type: :ids }, "scale" => { type: :num, min: 0.01, max: 100_000 },
      "immune" => { type: :ids }, "sensor_rooms" => { type: :int, min: 0, max: 50 },
      "practice" => { type: :bool } # (1.0.26) a target to train on
    }.freeze

    module_function

    def check_record(type, rec)
      kind = KIND_BY_RECORD[type] or return rec
      ::YamiMUD::Presentation::Narration.check_own!(rec["messages"], "messages") if rec.is_a?(Hash)
      spec = KINDS[kind][:fields]
      rec.each do |k, v|
        next if %w[enabled notes].include?(k)

        f = spec[k] or next
        Gear.field(k, f, v)
      end
      rec
    end

    def check_proto!(h, what = "combat")
      raise ValidationError, "#{what} must be an object" unless h.is_a?(Hash)

      h.each_with_object({}) do |(k, v), out|
        f = PROTO_FIELDS[k.to_s] or raise ValidationError, "#{what}: unknown field #{k} (fields: #{PROTO_FIELDS.keys.join(', ')})"
        out[k.to_s] = Gear.field("#{what}.#{k}", f, v)
      end
    end

    # A finite number within bounds (all formulas pass through this).
    def num(v, lo = -MAX, hi = MAX)
      f = v.to_f
      f = 0.0 unless f.finite?
      f.clamp(lo, hi)
    end
    MAX = 1e12
  end
end
