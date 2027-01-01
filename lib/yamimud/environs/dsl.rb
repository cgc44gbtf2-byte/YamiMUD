# frozen_string_literal: true

module YamiMUD
  module Environs
    # Content-pack DSL for environments (mixed into Content::PackContext;
    # docs/ENVIRONMENTS.md):
    #
    #   environment_type :underwater, medium: :underwater, needs: %w[dive], env: { temperature: 8 }
    #   atmosphere :marsh_gas, name: "Marsh gas", env: { oxygen: 60, toxicity: 30 }
    #   gravity_profile :low, min: 0.05, max: 0.6, cost: 0.6, falls: 0.3
    #   movement_capability :dive, media: %w[underwater], skill: :diving, max_depth: 10, depth_skill: 0.1
    #   exposure :cold, system: :temperature, protect: :cold, measure: { attribute: :temperature, below: 0, per: 10 },
    #            delay: 20, stages: [{ at: 0, message: "You shiver." }]
    #   environment_trait :gills, when: { flag: "gills" }, breathes: %w[water], grants: %w[swim dive]
    #   hull_profile :submarine, media: %w[water underwater], max_depth: 300, crush: 4
    #   life_support_system :standard, resource: :oxygen, per_person: 0.05
    #   vehicle_drive :jump, from: %w[space], to: %w[space], range: 5, charge: 20, cost: { reactor_energy: 60 }
    #   combat_environment :underwater, media: %w[underwater], weapons: [{ classes: %w[pistol], forbid: true }]
    #   environment_policy oxygen_min: 30
    #
    # configure_<kind> changes, remove_<kind> takes away what an earlier pack
    # declared. An item, NPC or vehicle says what it is in its props:
    # "environment": {"protects": {"cold": 30}, "breathes": ["water"]}.
    module PackDSL
      Schema::KINDS.each do |type|
        define_method(type) do |id, **attrs, &block|
          attrs = attrs.merge(environs_block(block)) if block
          define(type.to_sym, id, **Schema.from_dsl(type, id, attrs).transform_keys(&:to_sym))
        end

        define_method(:"configure_#{type}") { |id, **attrs| environs_change(type, id, values: Gear.json_value(attrs, "#{type} #{id}")) }
        define_method(:"remove_#{type}") { |id| environs_change(type, id, remove: true) }
      end

      def environment_policy(**attrs)
        bad = attrs.keys.map(&:to_s) - Schema::POLICY.keys
        raise ContentError, "environment_policy: unknown #{bad.join(', ')} (known: #{Schema::POLICY.keys.join(', ')})" unless bad.empty?

        define(:environment_policy, "policy_#{@environs_policies = @environs_policies.to_i + 1}_#{pack_name}"[0, 32], values: Gear.json_value(attrs, "environment_policy"))
      end

      private

      def environs_change(type, id, **how)
        @environs_changes = @environs_changes.to_i + 1
        define(:environs_change, "change_#{@environs_changes}_#{pack_name}"[0, 32], type: type, target: id.to_s, **how)
      end

      def environs_block(block)
        b = Vehicles::PackDSL::VehicleBuilder.new
        b.instance_eval(&block)
        b.attrs.transform_keys(&:to_sym)
      end
    end
  end
end
