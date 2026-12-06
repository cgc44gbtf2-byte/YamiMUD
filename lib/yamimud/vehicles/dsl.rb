# frozen_string_literal: true

module YamiMUD
  module Vehicles
    # Content-pack DSL for mounts and vehicles (mixed into
    # Content::PackContext). Every definition kind has a declaring method,
    # configure_<kind> and remove_<kind>:
    #
    #   vehicle_scale :mech, rank: 4, size: 8, room_size: :large
    #   vehicle_category :mech, nature: :mechanical, scale: :mech, controller: :required
    #   movement_mode :walking_mech, terrains: %w[plains road street hills], medium: :ground
    #   movement_profile :biped_mech do
    #     mode :walking_mech, time: 3, cost: { reactor_energy: 2 }, accel: 0.5
    #   end
    #   crew_role :pilot, capabilities: %w[control pilot steer sensors], controls: true
    #   vehicle_interior :corvette do
    #     room :bridge, name: "Bridge", exits: { aft: :corridor }
    #     room :corridor, name: "Corridor", exits: { fore: :bridge }
    #     hatch :corridor
    #     station :pilot, :bridge
    #     bay :hangar, capacity: 2, max_scale: :starfighter
    #   end
    #   sensor_type :radar, detects: %w[mechanical], medium: :air, range: 6
    #   sensor_profile :eyes, sensors: { visual: { range: 2 } }
    #   control_policy :mech do
    #     stat :reflexes, responsiveness: 1.0, "controller.reflexes" => 0.25
    #   end
    #   damage_policy :mech do
    #     effect :left_arm, below: 40, disable: %w[left_arm], message: "The left arm seizes."
    #     occupants cockpit: 0.3, impact: 0.1
    #   end
    #   power_system :reactor, channels: %w[propulsion weapons shields sensors], resource: :reactor_energy
    #   vehicle_state :overheated, priority: 80, restricts: %w[attack], duration: 10
    #   vehicle_blueprint :scout_mech, chassis: "garage:mech_frame" do
    #     stage "Frame", seconds: 60, materials: { "armory:steel_ingot" => 20 }
    #   end
    #   mount_behavior :horse, temperament: :steady, tame: 0.4, foods: %w[hay apple]
    #   autonomy_profile :drone, modes: %w[manual autonomous remote], orders: %w[patrol follow return]
    #   vehicle_policy scale: { down: 0.3 }
    #
    # Hooks (trusted pack Ruby; they cannot skip validation or transactions):
    #   vehicle_requirement(:skill) { |actor, vehicle, value, op, number, api| true | false | "reason" }
    #   vehicle_formula(:move_time) { |seconds, vehicle, exit, api| seconds }
    #   vehicle_formula(:occupant_damage) { |amount, vehicle, occupant, outcome, api| amount }
    #   vehicle_formula(:cooperation) { |chance, mount, rider, api| chance }
    #   vehicle_formula(:sensor) { |strength, vehicle, target, sensor_type, api| strength }
    #   vehicle_formula(:fuel) { |factor, vehicle, api| factor }   # share of a step's cost actually paid
    #   on_vehicle_event(:moved) { |e| ... }
    module PackDSL
      class VehicleBuilder
        attr_reader :attrs

        def initialize = @attrs = {}

        def room(key, **spec) = (@attrs["rooms"] ||= {})[key.to_s] = Gear.json_value(spec, "room")
        def hatch(key) = @attrs["hatch"] = key.to_s
        def station(position, room) = (@attrs["stations"] ||= {})[position.to_s] = room.to_s
        def bay(room, **spec) = (@attrs["bays"] ||= {})[room.to_s] = Gear.json_value(spec, "bay")
        def mode(id, **spec) = (@attrs["modes"] ||= {})[id.to_s] = Gear.json_value(spec, "mode")
        def sensor(type, **spec) = (@attrs["sensors"] ||= {})[type.to_s] = Gear.json_value(spec, "sensor")
        def stat(id, weights = nil, **kw) = (@attrs["stats"] ||= {})[id.to_s] = Gear.json_value((weights || {}).merge(kw), "stat")
        def requires(capability, *list) = (@attrs["requires"] ||= {})[capability.to_s] = list.flatten.map(&:to_s)
        def stage(name, **spec) = (@attrs["stages"] ||= []) << Gear.json_value(spec.merge(name: name.to_s), "stage")
        def component(slot, proto) = (@attrs["components"] ||= {})[slot.to_s] = proto.to_s
        def mod(**spec) = (@attrs["mods"] ||= []) << Gear.json_value(spec, "mod")

        def effect(part, **spec)
          ((@attrs["parts"] ||= {})[part.to_s] ||= { "effects" => [] })["effects"] << Gear.json_value(spec, "effect")
        end

        def occupants(**spec) = (@attrs["occupants"] ||= {}).merge!(Gear.json_value(spec, "occupants"))
        def destroy(**spec) = (@attrs["destroy"] ||= {}).merge!(Gear.json_value(spec, "destroy"))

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

      FORMULAS = %i[move_time occupant_damage cooperation sensor fuel].freeze

      def vehicle_ops = (@vehicle_ops ||= [])
      def vehicle_hooks = (@vehicle_hooks ||= { formulas: FORMULAS.to_h { |k| [k, []] }, requirements: {} })

      KINDS.each do |kind, spec|
        dsl = spec[:dsl] or next
        next if kind == :policy

        define_method(dsl) { |id, **attrs, &block| vehicle_op(kind, :define, id, attrs, block) }
        define_method(:"configure_#{dsl}") { |id, **attrs, &block| vehicle_op(kind, :configure, id, attrs, block) }
        define_method(:"remove_#{dsl}") { |id| vehicle_op(kind, :remove, id, {}, nil) }
      end

      def vehicle_policy(**attrs) = vehicle_ops << [:policy, :configure, nil, Gear.json_value(attrs, "vehicle_policy").freeze]

      def vehicle_formula(stage, &block)
        raise ContentError, "#{pack_name}: vehicle_formula needs a block" unless block
        raise ContentError, "#{pack_name}: vehicle_formula stages are #{FORMULAS.join(', ')}" unless FORMULAS.include?(stage.to_sym)

        vehicle_hooks[:formulas][stage.to_sym] << block
      end

      # Answers requirements of a kind (e.g. "skill:piloting>=3" once a
      # skills system exists).
      def vehicle_requirement(kind, &block)
        raise ContentError, "#{pack_name}: vehicle_requirement needs a block" unless block

        vehicle_hooks[:requirements][Gear.id!(kind, "requirement kind")] = block
      end

      def on_vehicle_event(name, priority: 0, &block) = on(:"vehicle_#{name}", priority: priority, &block)

      private

      def vehicle_op(kind, verb, id, attrs, block)
        a = Gear.json_value(attrs, kind.to_s)
        if block
          b = VehicleBuilder.new
          b.instance_eval(&block)
          a = a.merge(b.attrs)
        end
        vehicle_ops << [kind, verb, Gear.id!(id, "#{kind} id"), a.freeze]
      rescue ValidationError => e
        raise ContentError, "#{pack_name}: #{KINDS[kind][:record]} #{id}: #{e.message}"
      end
    end
  end
end
