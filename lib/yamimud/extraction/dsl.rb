# frozen_string_literal: true

module YamiMUD
  module Extraction
    # Content-pack DSL (mixed into Content::PackContext). Each kind has a
    # declaring method, configure_<kind> and remove_<kind>:
    #
    #   extraction_category :ore, name: "Ore"
    #   extraction_quality :fine, name: "Fine", rank: 2, gear: :fine
    #   extraction_resource :iron_ore, name: "Iron ore", category: :ore, item: "mine:iron_ore",
    #                       tools: %w[pick], difficulty: 10, yield: [1, 3], purity: [40, 90]
    #   extraction_activity :mining, name: "Mining", command: :mine, categories: %w[ore stone],
    #                       tools: %w[pick], seconds: 6, costs: { stamina: 5 }, skill: :strength
    #   deposit_type :iron_vein, name: "Iron vein", kind: :nonrenewable, resources: { iron_ore: 1 },
    #                capacity: 200, quality: { common: 6, fine: 2 }
    #   deposit :hill_vein, type: :iron_vein, room: "mine:tunnel"
    #   extraction_machine :drill, name: "Drill", items: %w[mine:drill], rate: 30, storage: 200,
    #                      fuel: { item: "mine:coal", per_hour: 2, capacity: 20 }
    #   extraction_policy overflow: :drop, downtime_regen: true
    #
    # Hooks (trusted pack code; builders never run code):
    #   extraction_access_rule(:guild_claim) { |character, deposit, api| true, false or "why not" }
    #   extraction_formula(:mining) { |ctx, api| {"chance" => .., "amount" => ..} }  # ctx: values computed so far
    #   regen_rule(:spring_floods) { |deposit, room, api| a multiplier (0 stops) }
    #
    # Callbacks: every extraction event (docs/EXTRACTION.md#events) can be
    # subscribed to with `on :resource_extracted do |e| ... end`.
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

      HOOKS = { extraction_access_rule: :access_rules, extraction_formula: :formulas, regen_rule: :regen_rules }.freeze

      def extraction_ops = (@extraction_ops ||= [])
      def extraction_hooks = (@extraction_hooks ||= Registry::HOOK_KINDS.to_h { |k| [k, {}] })

      KINDS.each do |kind, spec|
        dsl = spec[:dsl] or next

        define_method(dsl) { |id, **attrs, &block| extraction_op(kind, :define, id, attrs, block) }
        define_method(:"configure_#{dsl}") { |id, **attrs, &block| extraction_op(kind, :configure, id, attrs, block) }
        define_method(:"remove_#{dsl}") { |id| extraction_op(kind, :remove, id, {}, nil) }
      end

      def extraction_policy(**attrs) = extraction_ops << [:policy, :configure, nil, Gear.json_value(attrs, "extraction_policy").freeze]

      HOOKS.each do |dsl, kind|
        define_method(dsl) do |name, &block|
          raise ContentError, "#{pack_name}: #{dsl} needs a block" unless block

          extraction_hooks[kind][Gear.id!(name, dsl.to_s.tr('_', ' '))] = block
        end
      end

      private

      def extraction_op(kind, verb, id, attrs, block)
        a = Gear.json_value(attrs, kind.to_s)
        if block
          b = Builder.new
          b.instance_eval(&block)
          a = a.merge(b.attrs)
        end
        extraction_ops << [kind, verb, Gear.id!(id, "#{kind} id"), a.freeze]
      rescue ValidationError => e
        raise ContentError, "#{pack_name}: #{KINDS[kind][:record]} #{id}: #{e.message}"
      end
    end
  end
end
