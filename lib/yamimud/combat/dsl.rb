# frozen_string_literal: true

module YamiMUD
  module Combat
    # Content-pack DSL for combat (mixed into Content::PackContext). Every
    # definition kind has a declaring method, configure_<kind> and
    # remove_<kind>:
    #
    #   combat_mode :hybrid, auto_attack: true, manual_defense: true
    #   range_band :melee, meters: 2, melee: true
    #   combat_action :attack do
    #     category :basic_attack; kind :attack; uses :weapon; auto true
    #     costs stamina: 1
    #   end
    #   combat_action :shoot do
    #     category :ranged_attack; kind :attack; uses :ranged; projectile :arrow
    #     range rooms: 5, effective: 3, falloff: 0.08
    #   end
    #   projectile_type :arrow, behavior: :direct, speed: 60, visibility: 40, sound: 30, recover: 0.5
    #   area_pattern :blast, shape: :radial, rooms: 3, depth: 1, falloff: 0.5
    #   hit_anatomy :humanoid do
    #     part :head, weight: 1, vital: true, covers: %w[head face]
    #     part :torso, weight: 4, covers: %w[chest]
    #   end
    #   injury_type :fracture, severity: :severe, types: %w[blunt], threshold: 25, restrict: %w[grapple]
    #   combat_state :stunned, priority: 50, duration: 2, restricts: %w[attack defense move]
    #   combat_behavior :cowardly, flee_at: 50, caution: 0.8
    #   death_policy :npc_death, outcome: :death, corpse: true, items: :corpse, decay: 600
    #   reward_policy :standard, distribution: :contribution, loot: true, purse: true
    #   combat_scenario :duel, sides: [{...}, {...}], battles: 1000
    #   combat_policy random: 0.5, mitigation: { mode: "multiplicative" }
    #
    # Hooks (content packs only: trusted Ruby). Each receives a context and
    # returns the (possibly changed) value; they cannot skip validation,
    # authorization or the transaction that applies the result:
    #   combat_formula(:accuracy)   { |chance, ctx, api| chance }
    #   combat_formula(:detection)  { |chance, ctx, api| chance }
    #   combat_formula(:defense)    { |chance, ctx, api| chance }
    #   combat_formula(:damage)     { |components, ctx, api| components }
    #   combat_formula(:mitigation) { |components, ctx, api| components }
    #   combat_formula(:timing)     { |seconds, ctx, api| seconds }
    #   combat_formula(:crit)       { |chance, ctx, api| chance }
    #   combat_formula(:cooldown)   { |seconds, ctx, api| seconds } # (1.0.38; ctx: actor, defn)
    #   combat_restriction { |attacker, target, ctx, api| nil | "reason" }   # extra PvP/area rules
    #   combat_action_check(:shadow_step) { |actor, act, api| nil | "reason" }
    #   combat_occupants { |combatant, api| [...] }   # crews and riders (future vehicles)
    #   on_combat_event(:attack_connected) { |e| ... }
    #   combat_presentation labels: {...}, terms: {...}, defaults: {...}, bosses: {...}   # (1.0.12)
    #   combat_rank { |entity, api| "world_boss" }                                    # (1.0.12)
    #   combat_boss_status { |entity, api| { phase: 2, label: "Enraged" } }           # (1.0.12)
    module PackDSL
      class CombatBuilder
        attr_reader :attrs

        def initialize = @attrs = {}

        def part(id, **spec) = (@attrs["parts"] ||= {})[id.to_s] = Gear.json_value(spec, "part")
        def component(type, **spec) = (@attrs["damage"] ||= []) << Gear.json_value(spec.merge(type: type.to_s), "damage")
        def side(**spec) = (@attrs["sides"] ||= []) << Gear.json_value(spec, "side")
        def message(key, text) = (@attrs["messages"] ||= {})[key.to_s] = text.to_s
        def mod(**spec) = (@attrs["mods"] ||= []) << Gear.json_value(spec, "mod")
        def path(*dirs) = (@attrs["paths"] ||= []) << dirs.flatten.map(&:to_s)

        def method_missing(name, *args, **kw)
          return super if name.end_with?("=", "?", "!")

          value = if !kw.empty? && args.empty? then kw
                  elsif args.size == 1 && kw.empty? then args.first
                  else return super
                  end
          @attrs[name.to_s] = Gear.json_value(value, name.to_s)
        end

        def respond_to_missing?(_name, _private = false) = true
      end

      FORMULAS = %i[accuracy detection defense damage mitigation timing crit flee cooldown].freeze

      def combat_ops = (@combat_ops ||= [])
      def combat_hooks = (@combat_hooks ||= { formulas: FORMULAS.to_h { |k| [k, []] }, restrictions: [], checks: {}, occupants: [],
                                              presentation: [], ranks: [], boss_status: [] })

      KINDS.each do |kind, spec|
        dsl = spec[:dsl] or next

        define_method(dsl) { |id, **attrs, &block| combat_op(kind, :define, id, attrs, block) }
        define_method(:"configure_#{dsl}") { |id, **attrs, &block| combat_op(kind, :configure, id, attrs, block) }
        define_method(:"remove_#{dsl}") { |id| combat_op(kind, :remove, id, {}, nil) }
      end

      def combat_policy(**attrs) = combat_ops << [:policy, :configure, nil, Gear.json_value(attrs, "combat_policy").freeze]

      def combat_formula(stage, &block)
        raise ContentError, "#{pack_name}: combat_formula needs a block" unless block
        raise ContentError, "#{pack_name}: combat_formula stages are #{FORMULAS.join(', ')}" unless FORMULAS.include?(stage.to_sym)

        combat_hooks[:formulas][stage.to_sym] << block
      end

      def combat_restriction(&block)
        raise ContentError, "#{pack_name}: combat_restriction needs a block" unless block

        combat_hooks[:restrictions] << block
      end

      def combat_action_check(action, &block)
        raise ContentError, "#{pack_name}: combat_action_check needs a block" unless block

        combat_hooks[:checks][Gear.id!(action, "combat action")] = block
      end

      # Extension point for vehicles and mounts later: who rides in a
      # combatant (occupant damage, crews). Returns a list of entities.
      def combat_occupants(&block)
        raise ContentError, "#{pack_name}: combat_occupants needs a block" unless block

        combat_hooks[:occupants] << block
      end

      def on_combat_event(name, priority: 0, &block) = on(:"combat_#{name}", priority: priority, &block)

      # (1.0.12) How this pack's combat reads (docs/PRESENTATION.md#packs-and-builders):
      #   combat_presentation labels: { technique: "ART", boss: "REGIONAL BOSS", categories: { heavy_attack: "technique" } },
      #                       terms: { party_damage: "Squad damage" }, defaults: { combat: "cinematic" },
      #                       bosses: { "zone:dragon" => { announce: "The sky darkens.", victory: "The dragon falls." } },
      #                       effects: { bleeding: "Losing blood" }
      def combat_presentation(**attrs)
        combat_hooks[:presentation] << ::YamiMUD::Presentation::CombatText.check_config!(Gear.json_value(attrs, "combat_presentation"),
                                                                                         "#{pack_name}: combat_presentation").freeze
      rescue ValidationError => e
        raise ContentError, e.message
      end

      # (1.0.12) Which creatures are elites and bosses: "elite", "boss",
      # "world_boss" or nil (the first hook to answer wins; else the
      # prototype's combat data, rank: boss).
      def combat_rank(&block)
        raise ContentError, "#{pack_name}: combat_rank needs a block" unless block

        combat_hooks[:ranks] << block
      end

      # (1.0.12) A boss's phase as its pack runs it: { phase: 2, label:
      # "Enraged", notes: ["Empowered by the sandstorm"] }. Only what the
      # encounter actually does: presentation never invents mechanics.
      def combat_boss_status(&block)
        raise ContentError, "#{pack_name}: combat_boss_status needs a block" unless block

        combat_hooks[:boss_status] << block
      end

      private

      def combat_op(kind, verb, id, attrs, block)
        a = Gear.json_value(attrs, kind.to_s)
        if block
          b = CombatBuilder.new
          b.instance_eval(&block)
          a = a.merge(b.attrs)
        end
        ::YamiMUD::Presentation::Narration.check_own!(a["messages"], "messages") if kind == :action
        combat_ops << [kind, verb, Gear.id!(id, "#{kind} id"), a.freeze]
      rescue ValidationError => e
        raise ContentError, "#{pack_name}: #{KINDS[kind][:record]} #{id}: #{e.message}"
      end
    end
  end
end
