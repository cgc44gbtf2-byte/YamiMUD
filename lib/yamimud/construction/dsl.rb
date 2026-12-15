# frozen_string_literal: true

module YamiMUD
  module Construction
    # Content-pack DSL (mixed into Content::PackContext). Each kind has a
    # declaring method, configure_<kind> and remove_<kind>:
    #
    #   construction_category :residential, name: "Residential"
    #   construction_utility :power, name: "Power", unit: "kW"
    #   construction_worker :mason, name: "Mason", kind: :npc, rate: 6, wage: { amount: 4 }
    #   construction_zone :homesteads, areas: %w[frontier], categories: %w[residential], wilderness: true
    #   construction_blueprint :cottage, name: "Cottage", category: :residential,
    #                          stages: [{ id: :frame, materials: { "frontier:timber" => 6 }, work: 4 }],
    #                          rooms: [{ key: "room", name: "A cottage" }], durability: 200,
    #                          upgrades: %w[stone_house]
    #   construction_policy max_structures_per_owner: 6
    #
    # Hooks (trusted pack code; builders never run code): see
    # Registry::HOOK_KINDS. Every construction event
    # (docs/CONSTRUCTION.md#events) can be subscribed to with `on`.
    module PackDSL
      HOOKS = { construction_function: :functions, construction_requirement: :requirements, construction_labor: :labor,
                construction_access: :access, construction_quality: :quality }.freeze

      def construction_ops = (@construction_ops ||= [])
      def construction_hooks = (@construction_hooks ||= Registry::HOOK_KINDS.to_h { |k| [k, {}] })

      KINDS.each do |kind, spec|
        dsl = spec[:dsl] or next

        define_method(dsl) { |id, **attrs, &block| construction_op(kind, :define, id, attrs, block) }
        define_method(:"configure_#{dsl}") { |id, **attrs, &block| construction_op(kind, :configure, id, attrs, block) }
        define_method(:"remove_#{dsl}") { |id| construction_op(kind, :remove, id, {}, nil) }
      end

      def construction_policy(**attrs)
        construction_ops << [:policy, :configure, nil, Gear.json_value(attrs, "construction_policy").freeze]
      end

      HOOKS.each do |dsl, kind|
        define_method(dsl) do |name, &block|
          raise ContentError, "#{pack_name}: #{dsl} needs a block" unless block

          construction_hooks[kind][Gear.id!(name, dsl.to_s.tr("_", " "))] = block
        end
      end

      private

      def construction_op(kind, verb, id, attrs, block)
        a = Gear.json_value(attrs, kind.to_s)
        if block
          b = Extraction::PackDSL::Builder.new
          b.instance_eval(&block)
          a = a.merge(b.attrs)
        end
        construction_ops << [kind, verb, Gear.id!(id, "#{kind} id"), a.freeze]
      rescue ValidationError => e
        raise ContentError, "#{pack_name}: #{KINDS[kind][:record]} #{id}: #{e.message}"
      end
    end
  end
end
