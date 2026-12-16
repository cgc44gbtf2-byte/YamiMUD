# frozen_string_literal: true

module YamiMUD
  module Gear
    # Content-pack DSL for equipment and crafting (mixed into
    # Content::PackContext). Every definition kind has a declaring method,
    # configure_<kind> and remove_<kind>:
    #
    #   equip_slot :finger, name: "Finger", part: :hands
    #   body_layout :humanoid do
    #     slot :head; slot :finger, 2; slot :primary_hand; slot :secondary_hand
    #   end
    #   item_category :weapon, slots: [[:primary_hand], [:secondary_hand]]
    #   damage_type :slashing, category: :physical
    #   material :steel, weight: 1.0, hardness: 7, durability: 1.5, value: 3, item: "materials:steel_ingot"
    #   quality_level :fine, rank: 1, durability: 1.2, value: 1.5, capacity: 2
    #   rarity_level :rare, rank: 2, weight: 5, value: 4
    #   condition_state :worn, below: 50, factor: 0.9
    #   encumbrance_state :heavy, above: 75, move_cost: 2, mods: [{stat: :speed, op: :percent, value: -20}]
    #   weapon_class :spear do
    #     category :weapon; hands 2
    #     profile :thrust, damage: [4, 10], types: %w[piercing], reach: 2
    #     profile :throw, damage: [3, 8], types: %w[piercing], range: [2, 20], throwable: true
    #   end
    #   item_set :shadowstalker do
    #     piece "gear:shadow_hood", slot: :head
    #     piece %w[gear:shadow_gloves gear:shadow_wraps], name: "Hands"
    #     bonus 2, mods: [{stat: :perception, op: :add, value: 10}]
    #     bonus 6, unlocks: %w[shadow_step]
    #   end
    #   craft_discipline :blacksmithing, stations: %w[forge anvil]
    #   station_type :forge, disciplines: %w[blacksmithing], capacity: 2
    #   recipe :iron_sword do
    #     discipline :blacksmithing; station :forge; duration 30
    #     input item: "materials:iron_ingot", qty: 3
    #     input tag: :leather, qty: 1
    #     output item: "gear:iron_sword"
    #     outcome :exceptional, quality: 2
    #   end
    #   enhancement :sharpen do ... level mods: [...] end
    #   loot_table :bandit do rolls [1, 3]; entry item: "gear:dagger", weight: 5 end
    #   gear_policy carry_capacity: 120, salvage_ratio: 0.4
    #
    # Hooks (optional; statistics are linked only where a pack says so):
    #   carry_capacity_rule { |entity, capacity, api| capacity + api.rpg.value(entity, :strength).to_f * 5 }
    #   item_property_rule  { |view, item, api| view }            # adjust a computed item view
    #   craft_score_rule    { |actor, recipe, score, api| score }
    #   requirement_type(:race) { |entity, value, spec, api| true | false | "reason" }
    #   gear_condition(:moonlit) { |entity, api| ... }             # {"condition": "moonlit"}
    #   on_equip { |e| ... }; on_unequip { |e| ... }; on_set_change { |e| ... }; on_crafted { |e| ... }
    module PackDSL
      class GearBuilder
        attr_reader :attrs

        def initialize = @attrs = {}

        def slot(id, count = 1) = (@attrs["slots"] ||= {})[id.to_s] = count
        def profile(name, **spec) = (@attrs["profiles"] ||= {})[name.to_s] = Gear.json_value(spec, "profile")
        def piece(protos = nil, **opts)
          spec = Gear.json_value(opts, "piece")
          spec["protos"] = Array(protos).map(&:to_s) if protos
          (@attrs["pieces"] ||= []) << spec
        end
        def bonus(count, **spec) = (@attrs["bonuses"] ||= {})[count.to_s] = Gear.json_value(spec, "bonus")
        def input(**spec) = (@attrs["inputs"] ||= []) << Gear.json_value(spec, "input")
        def material_input(**spec) = (@attrs["materials"] ||= []) << Gear.json_value(spec, "material")
        def output(**spec) = (@attrs["outputs"] ||= []) << Gear.json_value(spec, "output")
        def byproduct(**spec) = (@attrs["byproducts"] ||= []) << Gear.json_value(spec, "byproduct")
        def outcome(name, **spec) = (@attrs["outcomes"] ||= {})[name.to_s] = Gear.json_value(spec, "outcome")
        def substitute(key, *alts) = (@attrs["substitutions"] ||= {})[key.to_s] = Gear.json_value(alts, "substitution")
        def entry(**spec) = (@attrs["entries"] ||= []) << Gear.json_value(spec, "entry")
        def guaranteed(**spec) = (@attrs["guaranteed"] ||= []) << Gear.json_value(spec, "entry")
        def level(**spec) = (@attrs["levels"] ||= []) << Gear.json_value(spec, "level")
        def resist(dtype, **spec) = ((@attrs["damage"] ||= {})[dtype.to_s] ||= {}).merge!(Gear.json_value(spec, "resist"))
        def mod(**spec) = (@attrs["mods"] ||= []) << Gear.json_value(spec, "mod")
        # advancement: tiers of a track or schema, attribute scaling,
        # resonance thresholds (docs/ADVANCEMENT.md)
        def tier(key, **spec)
          spec = { key: key.to_s, name: key.to_s.tr("_", " ").capitalize }.merge(spec)
          (@attrs["tiers"] ||= []) << Gear.json_value(spec, "tier")
        end
        def attribute(path, **spec) = (@attrs["attributes"] ||= []) << Gear.json_value(spec.merge(path: path.to_s), "attribute")
        def threshold(points, **spec) = (@attrs["thresholds"] ||= {})[points.to_s] = Gear.json_value(spec, "threshold")
        def resource_cost(res, formula) = (@attrs["resources"] ||= {})[res.to_s] = Gear.json_value(formula, "resource cost")
        # equipment ranks (1.0.0): rank :gold, min: 120, name: "Gold", color: "{byellow}", look: "...", effects: [...]
        def rank(id, min: 0, **spec) = (@attrs["ranks"] ||= []) << Gear.json_value(spec.merge(id: id.to_s, min: min), "rank")
        def factor(key, value) = (@attrs["factors"] ||= {})[key.to_s] = Gear.json_value(value, "factor")

        def method_missing(name, *args)
          return super if args.size != 1 || name.end_with?("=", "?", "!")

          @attrs[name.to_s] = Gear.json_value(args.first, name.to_s)
        end

        def respond_to_missing?(_name, _private = false) = true
      end

      # (1.0.0) ascension_track's block: the track's own fields (as in an
      # enhancement block) and its ascension tiers, capacity and reversion.
      class AscensionBuilder < GearBuilder
        def initialize(conf)
          super()
          @conf = conf
        end

        def ascension_tier(name = nil, **spec)
          spec = spec.merge(name: name.to_s) if name
          @conf["tiers"] << Gear.json_value(spec, "ascension tier")
        end

        def capacity(**spec) = @conf["capacity"] = Gear.json_value(spec, "capacity")
        def reversion(**spec) = @conf["reversion"] = Gear.json_value(spec, "reversion")
        def unascended(name) = @conf["unascended"] = name.to_s
      end

      HOOK_KINDS = %i[capacity property craft_score].freeze

      def gear_ops = (@gear_ops ||= [])
      def gear_hooks = (@gear_hooks ||= HOOK_KINDS.to_h { |k| [k, []] }.merge(requirements: {}, conditions: {}, formulas: {}, ascension: {}))

      KINDS.each do |kind, spec|
        dsl = spec[:dsl] or next

        define_method(dsl) { |id, **attrs, &block| gear_op(kind, :define, id, attrs, block) }
        define_method(:"configure_#{dsl}") { |id, **attrs, &block| gear_op(kind, :configure, id, attrs, block) }
        define_method(:"remove_#{dsl}") { |id| gear_op(kind, :remove, id, {}, nil) }
      end

      def gear_policy(**attrs) = gear_ops << [:policy, :configure, nil, Gear.json_value(attrs, "gear_policy").freeze]

      def carry_capacity_rule(&block) = gear_hook(:capacity, block)
      def item_property_rule(&block) = gear_hook(:property, block)
      def craft_score_rule(&block) = gear_hook(:craft_score, block)

      def requirement_type(name, &block)
        raise ContentError, "#{pack_name}: requirement_type needs a block" unless block

        gear_hooks[:requirements][Gear.id!(name, "requirement type")] = block
      end

      # A named formula for advancement costs, chances, quantities, scaling
      # or resonance points ({"type": "custom", "rule": "name"}): called with
      # the formula's variables (level:, tier:, tier_level:, current:,
      # quality:, rarity:, points:) and a context (item:, actor:, track:, api:).
      def advancement_formula(name, &block)
        raise ContentError, "#{pack_name}: advancement_formula needs a block" unless block

        gear_hooks[:formulas][Gear.id!(name, "formula")] = block
      end

      # (1.0.0) An ascension tier's or a specialization's "hook" (docs/ASCENSION.md):
      # called once the change is final with its kind (:ascended, :applied,
      # :removed) and {actor:, item:, track: | specialization:, tier: | rank:}.
      def ascension_hook(name, &block)
        raise ContentError, "#{pack_name}: ascension_hook needs a block" unless block

        gear_hooks[:ascension][Gear.id!(name, "ascension hook")] = block
      end

      # (1.0.0) An ascension track: an advancement track (an enhancement)
      # with ascension tiers, capacities and reversion (docs/ASCENSION.md).
      #   ascension_track :ascension, name: "Ascension" do
      #     applies %w[weapon armor]; service_required true; services %w[master_smithing]
      #     capacity attributes: 4, specialized: 0
      #     ascension_tier "Ascension I", money: { crowns: 500 }, capacity: { attributes: 1, specialized: 1 },
      #                    attributes: [{ path: "weapon.damage", op: :percent, value: 10 }], looks: %w[violet_haze]
      #     reversion allowed: true, materials: 0.5, money: 0.5, keep: { sockets: false }
      #   end
      def ascension_track(id, **attrs, &block)
        conf = { "tiers" => [] }
        b = AscensionBuilder.new(conf)
        b.instance_eval(&block) if block
        a = Gear.json_value(attrs, "ascension_track").merge(b.attrs)
        own = Gear.json_value(a.delete("ascension") || {}, "ascension")
        conf = own.merge(conf.reject { |k, v| v.respond_to?(:empty?) && v.empty? && own.key?(k) })
        conf.delete("tiers") if conf["tiers"].empty?
        a["kind"] ||= "ascension"
        a["ascension"] = conf
        gear_ops << [:enhancement, :define, Gear.id!(id, "ascension track id"), a.freeze]
      rescue ValidationError => e
        raise ContentError, "#{pack_name}: ascension_track #{id}: #{e.message}"
      end

      def gear_condition(name, &block)
        raise ContentError, "#{pack_name}: gear_condition needs a block" unless block

        gear_hooks[:conditions][Gear.id!(name, "condition")] = block
      end

      def on_equip(priority: 0, &block) = on(:item_equipped, priority: priority, &block)
      def on_unequip(priority: 0, &block) = on(:item_unequipped, priority: priority, &block)
      def on_set_change(priority: 0, &block) = on(:set_bonus_changed, priority: priority, &block)
      def on_crafted(priority: 0, &block) = on(:item_crafted, priority: priority, &block)

      private

      def gear_op(kind, verb, id, attrs, block)
        a = Gear.json_value(attrs, kind.to_s)
        if block
          b = GearBuilder.new
          b.instance_eval(&block)
          a = a.merge(b.attrs)
        end
        gear_ops << [kind, verb, Gear.id!(id, "#{kind} id"), a.freeze]
      rescue ValidationError => e
        raise ContentError, "#{pack_name}: #{KINDS[kind][:record]} #{id}: #{e.message}"
      end

      def gear_hook(kind, block)
        raise ContentError, "#{pack_name}: #{kind} hook needs a block" unless block

        gear_hooks[kind] << block
      end
    end
  end
end
