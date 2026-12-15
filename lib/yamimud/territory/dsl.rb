# frozen_string_literal: true

module YamiMUD
  module Territory
    # Content-pack DSL (mixed into Content::PackContext). Each kind has a
    # declaring method, configure_<kind> and remove_<kind>:
    #
    #   territory_type :settlement, name: "Settlement", level: 3, foundable: true, contiguous: true, max_rooms: 40,
    #                  parents: %w[province], cost: { amount: 100 }, establish: 3600,
    #                  upkeep: { amount: 10, every: 24, grace: 24, failures: { influence: -10, abandon_after: 4 } },
    #                  policies: { extraction: :members, entry: :public }
    #   territory :old_vale, type: :province, name: "The Old Vale", areas: %w[vale], controller: "faction:vale_guard"
    #   territory_alliance :river_pact, members: %w[faction:vale_guard org:ferrymen]
    #   territory_policy sweep: 60, member_standing: 200
    #
    # Hooks (trusted pack code; builders never run code):
    #   territory_condition(:night_pass) { |character, territory, topic, api| true, false or "why not" }
    #   territory_membership(:guild) { |character, guild_id, api| false, true or a rank name }
    #   territory_rule(:market_day) { |territory, event, api| {"prosperity" => 2} }
    #   territory_upkeep_rule(:tithe) { |territory, due, api| due (changed), or false to waive this period }
    #
    # Callbacks: every territory event (docs/TERRITORY.md#events) can be
    # subscribed to with `on :territory_claimed do |e| ... end`.
    module PackDSL
      HOOKS = { territory_condition: :conditions, territory_membership: :memberships, territory_rule: :rules,
                territory_upkeep_rule: :upkeep_rules }.freeze

      def territory_ops = (@territory_ops ||= [])
      def territory_hooks = (@territory_hooks ||= Registry::HOOK_KINDS.to_h { |k| [k, {}] })

      KINDS.each do |kind, spec|
        dsl = spec[:dsl] or next

        define_method(dsl) { |id, **attrs, &block| territory_op(kind, :define, id, attrs, block) }
        define_method(:"configure_#{dsl}") { |id, **attrs, &block| territory_op(kind, :configure, id, attrs, block) }
        define_method(:"remove_#{dsl}") { |id| territory_op(kind, :remove, id, {}, nil) }
      end

      def territory_policy(**attrs) = territory_ops << [:policy, :configure, nil, Gear.json_value(attrs, "territory_policy").freeze]

      HOOKS.each do |dsl, kind|
        define_method(dsl) do |name, &block|
          raise ContentError, "#{pack_name}: #{dsl} needs a block" unless block

          territory_hooks[kind][kind == :memberships ? controller_kind!(name) : Gear.id!(name, dsl.to_s.tr('_', ' '))] = block
        end
      end

      private

      def controller_kind!(name)
        s = name.to_s
        raise ContentError, "#{pack_name}: territory_membership names a controller kind (lowercase letters)" unless s.match?(/\A[a-z]{1,16}\z/)

        s
      end

      def territory_op(kind, verb, id, attrs, block)
        a = Gear.json_value(attrs, kind.to_s)
        if block
          b = Extraction::PackDSL::Builder.new
          b.instance_eval(&block)
          a = a.merge(b.attrs)
        end
        territory_ops << [kind, verb, Gear.id!(id, "#{kind} id"), a.freeze]
      rescue ValidationError => e
        raise ContentError, "#{pack_name}: #{KINDS[kind][:record]} #{id}: #{e.message}"
      end
    end
  end
end
