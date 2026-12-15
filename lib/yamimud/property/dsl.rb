# frozen_string_literal: true

module YamiMUD
  module Property
    # Content-pack DSL (mixed into Content::PackContext). Each kind has a
    # declaring method, configure_<kind> and remove_<kind>:
    #
    #   property_type :house, name: "House", category: :residential, max_rooms: 4, storage: 80, furnishing: 12,
    #                 price: 500, rent: 20, tiers: %w[basic improved], furnishings: %w[furniture lighting],
    #                 remodels: %w[rename_room extension], lease: :monthly,
    #                 tax: { rate: 1, every: 24, grace: 48, to: :territory },
    #                 maintenance: { amount: 2, every: 24, grace: 48, failures: { condition: -10, list_after: 6 } }
    #   property :rose_cottage, type: :house, name: "Rose Cottage", rooms: %w[estates:cottage estates:cottage_loft], listed: true
    #   property_tier :improved, name: "Improved", rank: 2, cost: { amount: 200 }, storage: 40, furnishing: 4, value: 1.3
    #   furnishing_category :furniture, name: "Furniture", tags: %w[furniture], slots: 1
    #   lease_template :monthly, period: 720, deposit: 1, grace: 48, renew: true, sublease: false
    #   property_service :insurance, kind: :insurance, amount: 3, every: 24, covers: 500
    #   remodel_template :extension, action: :extension, cost: { amount: 300 }, materials: { "estates:plank" => 10 }, seconds: 3600
    #   property_policy fee: 2, buy_at: :property, key: "estates:key", recovery_room: "estates:lost_property"
    #
    # Hooks (trusted pack code; builders never run code):
    #   property_condition(:id) { |character, property, permission, api| true, false or "why not" }
    #   property_access(:retina) { |character, property, api| true when this mechanism lets them in }
    #
    # Callbacks: every property event (docs/PROPERTY.md#events) can be
    # subscribed to with `on :property_purchased do |e| ... end`.
    module PackDSL
      HOOKS = { property_condition: :conditions, property_access: :access }.freeze

      def property_ops = (@property_ops ||= [])
      def property_hooks = (@property_hooks ||= Registry::HOOK_KINDS.to_h { |k| [k, {}] })

      KINDS.each do |kind, spec|
        dsl = spec[:dsl] or next

        define_method(dsl) { |id, **attrs, &block| property_op(kind, :define, id, attrs, block) }
        define_method(:"configure_#{dsl}") { |id, **attrs, &block| property_op(kind, :configure, id, attrs, block) }
        define_method(:"remove_#{dsl}") { |id| property_op(kind, :remove, id, {}, nil) }
      end

      def property_policy(**attrs) = property_ops << [:policy, :configure, nil, Gear.json_value(attrs, "property_policy").freeze]

      HOOKS.each do |dsl, kind|
        define_method(dsl) do |name, &block|
          raise ContentError, "#{pack_name}: #{dsl} needs a block" unless block

          property_hooks[kind][Gear.id!(name, dsl.to_s.tr('_', ' '))] = block
        end
      end

      private

      def property_op(kind, verb, id, attrs, block)
        a = Gear.json_value(attrs, kind.to_s)
        if block
          b = Extraction::PackDSL::Builder.new
          b.instance_eval(&block)
          a = a.merge(b.attrs)
        end
        property_ops << [kind, verb, Gear.id!(id, "#{kind} id"), a.freeze]
      rescue ValidationError => e
        raise ContentError, "#{pack_name}: #{KINDS[kind][:record]} #{id}: #{e.message}"
      end
    end
  end
end
