# frozen_string_literal: true

module YamiMUD
  module Parties
    # Content-pack DSL (mixed into Content::PackContext). Each kind has a
    # declaring method, configure_<kind> and remove_<kind>:
    #
    #   party_role :defender, name: "Defender", abbrev: "DEF", color: "{cyan}"
    #   party_reward :renown, kind: :reputation, target: :adventurers_guild, amount: 2
    #   party_policy max_size: 8, visibility: :public, rewards: { method: :equal }, loot: { method: :need_greed }
    #
    # Hooks (trusted pack code; builders never run code):
    #   party_distribution(:by_damage) { |members, ctx, api| { char_id => weight } }
    #   party_formula(:victim_level) { |victim, recipients, ctx, api| amount }
    #   party_loot_rule(:by_role) { |items, members, ctx, api| { item => character } }
    #   party_requirement(:sworn) { |character, party, ctx, api| true or "why not" }
    #   party_comm_rule(:no_ghosts) { |speaker, listener, kind, api| nil or "why not" }
    #
    # Callbacks: every party event (docs/PARTIES.md#events) can be
    # subscribed to with `on :party_member_joined do |e| ... end`.
    module PackDSL
      class Builder
        attr_reader :attrs

        def initialize = @attrs = {}

        def method_missing(name, *args)
          return super if args.size != 1 || name.end_with?("=", "?", "!")

          @attrs[name.to_s] = Gear.json_value(args.first, name.to_s)
        end

        def respond_to_missing?(_name, _private = false) = true
      end

      HOOKS = { party_distribution: :distributions, party_formula: :formulas, party_loot_rule: :loot_rules,
                party_requirement: :requirements, party_comm_rule: :comm_rules }.freeze

      def party_ops = (@party_ops ||= [])
      def party_hooks = (@party_hooks ||= Registry::HOOK_KINDS.to_h { |k| [k, {}] })

      KINDS.each do |kind, spec|
        dsl = spec[:dsl] or next

        define_method(dsl) { |id, **attrs, &block| party_op(kind, :define, id, attrs, block) }
        define_method(:"configure_#{dsl}") { |id, **attrs, &block| party_op(kind, :configure, id, attrs, block) }
        define_method(:"remove_#{dsl}") { |id| party_op(kind, :remove, id, {}, nil) }
      end

      def party_policy(**attrs) = party_ops << [:policy, :configure, nil, Gear.json_value(attrs, "party_policy").freeze]

      HOOKS.each do |dsl, kind|
        define_method(dsl) do |name, &block|
          raise ContentError, "#{pack_name}: #{dsl} needs a block" unless block

          party_hooks[kind][Gear.id!(name, dsl.to_s.tr('_', ' '))] = block
        end
      end

      private

      def party_op(kind, verb, id, attrs, block)
        a = Gear.json_value(attrs, kind.to_s)
        if block
          b = Builder.new
          b.instance_eval(&block)
          a = a.merge(b.attrs)
        end
        party_ops << [kind, verb, Gear.id!(id, "#{kind} id"), a.freeze]
      rescue ValidationError => e
        raise ContentError, "#{pack_name}: #{KINDS[kind][:record]} #{id}: #{e.message}"
      end
    end
  end
end
