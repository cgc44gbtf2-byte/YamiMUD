# frozen_string_literal: true

module YamiMUD
  module Companions
    # Content-pack DSL (mixed into Content::PackContext). Each kind has a
    # declaring method, configure_<kind> and remove_<kind>:
    #
    #   companion_category :beast, name: "Beasts", capacity: :combat, recovery: :beast_recovery
    #   companion_template :wolf_pup, category: :beast, proto: "companions:wolf_pup", growth: :predator do
    #     stats strength: [8, 14], speed: [12, 18]
    #     abilities %w[rending_bite guardian_instinct]
    #   end
    #   companion_bond :beast_bond, max: 100 do
    #     milestone 25, name: "Trusting", unlocks: { abilities: %w[guardian_instinct] }
    #   end
    #   companion_policy max_owned: 6, max_active: { combat: 1, mount: 1, summon: 3 }
    #
    # Hooks (trusted pack code; builders never run code):
    #   companion_growth_rule(:wild) { |companion, stat, level, api| gain }
    #   companion_condition(:full_moon) { |companion, actor, api| true/false }
    module PackDSL
      class Builder
        attr_reader :attrs

        def initialize = @attrs = {}

        def stats(**h) = (@attrs["stats"] ||= {}).merge!(Gear.json_value(h, "stats"))
        def per_level(**h) = (@attrs["per_level"] ||= {}).merge!(Gear.json_value(h, "per_level"))
        def milestone(points, **spec) = (@attrs["milestones"] ||= {})[points.to_s] = Gear.json_value(spec, "milestone")
        def gain(event, n) = (@attrs["gains"] ||= {})[event.to_s] = n
        def loss(event, n) = (@attrs["losses"] ||= {})[event.to_s] = n

        def method_missing(name, *args)
          return super if args.size != 1 || name.end_with?("=", "?", "!")

          @attrs[name.to_s] = Gear.json_value(args.first, name.to_s)
        end

        def respond_to_missing?(_name, _private = false) = true
      end

      HOOK_KINDS = %i[growth_rules conditions].freeze

      def companion_ops = (@companion_ops ||= [])
      def companion_hooks = (@companion_hooks ||= { growth_rules: {}, conditions: {} })

      KINDS.each do |kind, spec|
        dsl = spec[:dsl] or next

        define_method(dsl) { |id, **attrs, &block| companion_op(kind, :define, id, attrs, block) }
        define_method(:"configure_#{dsl}") { |id, **attrs, &block| companion_op(kind, :configure, id, attrs, block) }
        define_method(:"remove_#{dsl}") { |id| companion_op(kind, :remove, id, {}, nil) }
      end

      def companion_policy(**attrs) = companion_ops << [:policy, :configure, nil, Gear.json_value(attrs, "companion_policy").freeze]

      def companion_growth_rule(name, &block)
        raise ContentError, "#{pack_name}: companion_growth_rule needs a block" unless block

        companion_hooks[:growth_rules][Gear.id!(name, "growth rule")] = block
      end

      def companion_condition(name, &block)
        raise ContentError, "#{pack_name}: companion_condition needs a block" unless block

        companion_hooks[:conditions][Gear.id!(name, "companion condition")] = block
      end

      private

      def companion_op(kind, verb, id, attrs, block)
        a = Gear.json_value(attrs, kind.to_s)
        if block
          b = Builder.new
          b.instance_eval(&block)
          a = a.merge(b.attrs)
        end
        companion_ops << [kind, verb, Gear.id!(id, "#{kind} id"), a.freeze]
      rescue ValidationError => e
        raise ContentError, "#{pack_name}: #{KINDS[kind][:record]} #{id}: #{e.message}"
      end
    end
  end
end
