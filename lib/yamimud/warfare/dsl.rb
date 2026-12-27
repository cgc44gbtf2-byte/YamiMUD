# frozen_string_literal: true

module YamiMUD
  module Warfare
    # Content-pack DSL (mixed into Content::PackContext). Each kind has a
    # declaring method, configure_<kind> and remove_<kind>:
    #
    #   war_faction_type :guild, name: "Guild", player: true, max_members: 50, cost: { amount: 100 }
    #   war_faction :wardens, name: "The Wardens", type: :guild, npc: true, hq: "front:keep"
    #   war_diplomacy_state :truce, name: "Truce", relation: :neutral, non_aggression: true, proposal: true,
    #                               hours: 24, after: :hostile
    #   war_relation :old_feud, a: :wardens, b: :reavers, state: :hostile
    #   war_rule :border_war, preparation_hours: 1, max_hours: 72, territories: %w[the_ford],
    #                         victory: { score: 500 }, rewards: { winners: :spoils }
    #   war_objective :ford_bridge, kind: :capture_point, room: "front:bridge", territory: :the_ford,
    #                               requires: %w[occupation], capture_seconds: 120, points: 5, value: 100
    #   war_reward :spoils, entries: [{ type: :currency, amount: 50, who: :contributors }]
    #   war_supply :rations, items: { "front:ration_crate" => 10 }, generated: { the_ford: 5 }
    #   war_policy tick: 10, protection: { new_faction_hours: 48 }
    #
    # Hooks (trusted pack code; builders never run code): see
    # Registry::HOOK_KINDS. Every warfare event (docs/WARFARE.md#events)
    # can be subscribed to with `on :war_declared do |e| ... end`.
    module PackDSL
      HOOKS = { war_capture_formula: :capture_formulas, war_contribution_formula: :contribution_formulas,
                war_victory_condition: :victory_conditions, war_protection: :protections, war_condition: :conditions,
                war_supply_rule: :supply_rules, war_participant: :participants, war_structure: :structures, war_tactic: :tactics }.freeze

      def warfare_ops = (@warfare_ops ||= [])
      def warfare_hooks = (@warfare_hooks ||= Registry::HOOK_KINDS.to_h { |k| [k, {}] })

      KINDS.each do |kind, spec|
        dsl = spec[:dsl] or next

        define_method(dsl) { |id, **attrs, &block| warfare_op(kind, :define, id, attrs, block) }
        define_method(:"configure_#{dsl}") { |id, **attrs, &block| warfare_op(kind, :configure, id, attrs, block) }
        define_method(:"remove_#{dsl}") { |id| warfare_op(kind, :remove, id, {}, nil) }
      end

      def war_policy(**attrs) = warfare_ops << [:policy, :configure, nil, Gear.json_value(attrs, "war_policy").freeze]

      HOOKS.each do |dsl, kind|
        define_method(dsl) do |name, &block|
          raise ContentError, "#{pack_name}: #{dsl} needs a block" unless block

          warfare_hooks[kind][Gear.id!(name, dsl.to_s.tr('_', ' '))] = block
        end
      end

      private

      def warfare_op(kind, verb, id, attrs, block)
        a = Gear.json_value(attrs, kind.to_s)
        if block
          b = Extraction::PackDSL::Builder.new
          b.instance_eval(&block)
          a = a.merge(b.attrs)
        end
        warfare_ops << [kind, verb, Gear.id!(id, "#{kind} id"), a.freeze]
      rescue ValidationError => e
        raise ContentError, "#{pack_name}: #{KINDS[kind][:record]} #{id}: #{e.message}"
      end
    end
  end
end
