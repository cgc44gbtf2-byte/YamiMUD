# frozen_string_literal: true

module YamiMUD
  # Universal Equipment, Crafting and Item Set System (0.13.0).
  #
  # Every category, slot, material, quality and rarity level, damage type,
  # weapon class, set, discipline, recipe, station, enhancement, attachment
  # and loot table is a definition: declared by content packs (the DSL in
  # Gear::PackDSL) and refined by builders as global records in the World
  # Building Studio. The engine itself defines none of them; without a pack
  # declaring any, the system is dormant. See docs/EQUIPMENT.md.
  module Gear
    ID = /\A[a-z][a-z0-9_]{0,39}\z/
    MAX_ABS = 1e12

    # One definition, validated and frozen. Fields are read with d["field"].
    class Def
      attr_reader :kind, :id, :origin, :data

      def initialize(kind, id, data, origin)
        @kind = kind
        @id = -id.to_s
        @data = Gear.deep_freeze(data)
        @origin = origin
        freeze
      end

      def [](key) = @data[key.to_s]
      def fetch(key, default) = @data.fetch(key.to_s, default)
      def dig(*keys) = @data.dig(*keys.map(&:to_s))
      def name = @data["name"] || id.tr("_", " ").split.map(&:capitalize).join(" ")
      def to_h = @data.merge("id" => id, "origin" => origin)
      def inspect = "#<Gear::Def #{kind} #{id}>"
    end

    # Field types:
    #   string, text, num, int, bool, id, ids (list of ids), ref (a
    #   prototype id area:key), refs, hash (an object), list (an array),
    #   json (an object or an array), choice (one of :in)
    # options: min, max, in, ref (another kind: checked to exist), default
    COND = { type: :json }.freeze # a condition (see Gear::Conditions)

    KINDS = {
      category: { record: "item_category", dsl: :item_category, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "parent" => { type: :id, ref: :category },
        "stackable" => { type: :bool }, "stack_limit" => { type: :int, min: 1, max: 1_000_000 },
        "equippable" => { type: :bool }, "slots" => { type: :list }, "layer" => { type: :int, min: 0, max: 9 },
        "weight" => { type: :num, min: 0 }, "volume" => { type: :num, min: 0 }, "order" => { type: :int },
        "tags" => { type: :ids }, "salvage" => { type: :bool }, "broken" => { type: :choice, in: %w[disable partial destroy] }
      } },
      slot: { record: "equip_slot", dsl: :equip_slot, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "part" => { type: :id },
        "layers" => { type: :int, min: 1, max: 9 }, "hand" => { type: :bool }, "concealable" => { type: :bool },
        "order" => { type: :int },
        # Vehicle layouts: a hardpoint takes weapons; size and accepts limit
        # what fits (component kinds or item categories); channel is the power
        # channel what is installed there draws from.
        "hardpoint" => { type: :bool }, "size" => { type: :id }, "accepts" => { type: :ids }, "channel" => { type: :id }
      } },
      layout: { record: "body_layout", dsl: :body_layout, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "inherits" => { type: :id, ref: :layout },
        "slots" => { type: :hash }, "disabled" => { type: :ids }, "parts" => { type: :ids }
      } },
      damage: { record: "damage_type", dsl: :damage_type, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "category" => { type: :id },
        "color" => { type: :id }, "order" => { type: :int }
      } },
      material: { record: "material", dsl: :material, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "category" => { type: :id },
        "density" => { type: :num, min: 0 }, "weight" => { type: :num, min: 0, max: 1000 },
        "hardness" => { type: :num, min: 0, max: 1000 }, "flexibility" => { type: :num, min: 0, max: 1000 },
        "durability" => { type: :num, min: 0, max: 1000 }, "quality" => { type: :id, ref: :quality },
        "rarity" => { type: :id, ref: :rarity }, "value" => { type: :num, min: 0, max: 1_000_000 },
        "environment" => { type: :hash }, "damage" => { type: :hash }, "crafting" => { type: :ids },
        "item" => { type: :ref }, "props" => { type: :hash }, "tags" => { type: :ids }
      } },
      quality: { record: "quality_level", dsl: :quality_level, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "rank" => { type: :int, min: -100, max: 100 },
        "durability" => { type: :num, min: 0, max: 100 }, "value" => { type: :num, min: 0, max: 1000 },
        "power" => { type: :num, min: 0, max: 100 }, "capacity" => { type: :int, min: 0, max: 64 },
        "difficulty" => { type: :num, min: -1000, max: 1000 }, "adjective" => { type: :string },
        "weight" => { type: :num, min: 0 }, "color" => { type: :id }
      } },
      rarity: { record: "rarity_level", dsl: :rarity_level, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "rank" => { type: :int, min: -100, max: 100 },
        "value" => { type: :num, min: 0, max: 1_000_000 }, "weight" => { type: :num, min: 0 },
        "color" => { type: :id }, "capacity" => { type: :int, min: 0, max: 64 }, "power" => { type: :num, min: 0, max: 100 },
        "unique" => { type: :bool }
      } },
      condition: { record: "condition_state", dsl: :condition_state, fields: {
        "name" => { type: :string }, "below" => { type: :num, min: 0, max: 100 }, "factor" => { type: :num, min: 0, max: 10 },
        "functional" => { type: :bool }, "value" => { type: :num, min: 0, max: 10 }, "message" => { type: :string }
      } },
      encumbrance: { record: "encumbrance_state", dsl: :encumbrance_state, fields: {
        "name" => { type: :string }, "above" => { type: :num, min: 0, max: 10_000 }, "mods" => { type: :list },
        "move_cost" => { type: :num, min: 0, max: 100 }, "move_time" => { type: :num, min: 0, max: 100 },
        "move_delay" => { type: :num, min: 0, max: 60 }, "restrict" => { type: :ids }, "message" => { type: :string }
      } },
      weapon_class: { record: "weapon_class", dsl: :weapon_class, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "category" => { type: :id, ref: :category },
        "hands" => { type: :int, min: 0, max: 8 }, "natural" => { type: :bool }, "profiles" => { type: :hash },
        "damage" => { type: :ids, ref: :damage }, "order" => { type: :int }
      } },
      set: { record: "item_set", dsl: :item_set, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "pieces" => { type: :list },
        "min" => { type: :int, min: 1, max: 64 }, "max" => { type: :int, min: 1, max: 64 },
        "mode" => { type: :choice, in: %w[cumulative replace] }, "bonuses" => { type: :hash }, "requires" => COND,
        "min_quality" => { type: :id, ref: :quality }, "min_condition" => { type: :num, min: 0, max: 100 },
        "duplicates" => { type: :choice, in: %w[unique count] }, "exclusive" => { type: :ids, ref: :set },
        "stacking" => { type: :choice, in: %w[stack highest] },
        "ascension" => { type: :hash } # (1.0.0) bonuses for ascended pieces (docs/ASCENSION.md)
      } },
      discipline: { record: "craft_discipline", dsl: :craft_discipline, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "stations" => { type: :ids, ref: :station },
        "tools" => { type: :ids }, "order" => { type: :int }
      } },
      recipe: { record: "recipe", dsl: :recipe, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "discipline" => { type: :id, ref: :discipline },
        "inputs" => { type: :list }, "tools" => { type: :ids }, "station" => { type: :id, ref: :station },
        "environment" => COND, "requires" => COND, "costs" => { type: :hash }, "money" => { type: :hash },
        "duration" => { type: :num, min: 0, max: 604_800 }, "outputs" => { type: :list }, "byproducts" => { type: :list },
        "outcomes" => { type: :hash }, "complexity" => { type: :num, min: -1000, max: 1000 }, "substitutions" => { type: :hash },
        "discovery" => { type: :choice, in: %w[known learn] }, "unlock" => COND, "deterministic" => { type: :bool },
        "assemble" => { type: :bool }, "name_template" => { type: :string }, "quality" => { type: :id, ref: :quality },
        "tags" => { type: :ids }, "repair" => { type: :ids }
      } },
      station: { record: "station_type", dsl: :station_type, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "disciplines" => { type: :ids },
        "capacity" => { type: :int, min: 1, max: 100 }, "recipes" => { type: :ids }, "environment" => COND,
        "fuel" => { type: :hash }, "portable" => { type: :bool }
      } },
      # Advancement (0.23.0, docs/ADVANCEMENT.md): reusable tier schemas and
      # progression resources, built before the tracks that use them.
      adv_schema: { record: "advancement_schema", dsl: :advancement_schema, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "tiers" => { type: :list },
        "levels_per_tier" => { type: :int, min: 1, max: 1000 }, "max_level" => { type: :int, min: 1, max: 1000 }
      } },
      adv_resource: { record: "advancement_resource", dsl: :advancement_resource, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "capacity" => { type: :num, min: 0, max: 1e12 },
        "overflow" => { type: :choice, in: %w[refuse cap lose convert] }, "overflow_to" => { type: :id },
        "conversions" => { type: :hash }, "experience" => { type: :hash }, "sources" => { type: :ids },
        "transferable" => { type: :bool }, "requires" => COND, "salvage" => { type: :num, min: 0, max: 1 },
        "order" => { type: :int }
      } },
      # An enhancement is an advancement track: the 0.13 fields (one level
      # at a time, levels' modifiers, chance, failure) plus, all optional,
      # tiers (inline or a schema), formulas, progression resources,
      # equipment attribute scaling, eligibility, services, prerequisites,
      # transfer and lifecycle rules.
      enhancement: { record: "enhancement", dsl: :enhancement, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "kind" => { type: :id }, "applies" => { type: :ids },
        "requires" => COND, "materials" => { type: :list }, "costs" => { type: :hash }, "money" => { type: :hash },
        "duration" => { type: :num, min: 0, max: 604_800 }, "max_level" => { type: :int, min: 1, max: 1000 },
        "chance" => { type: :num, min: 0, max: 1 }, "chance_step" => { type: :num, min: -1, max: 1 },
        "levels" => { type: :list }, "on_failure" => { type: :choice, in: %w[none materials durability level_down destroy] },
        "reversible" => { type: :bool }, "rarity" => { type: :id, ref: :rarity }, "station" => { type: :id, ref: :station },
        "tools" => { type: :ids }, "durability_loss" => { type: :num, min: 0, max: 100 }, "uses_capacity" => { type: :bool },
        "schema" => { type: :id, ref: :adv_schema }, "tiers" => { type: :list }, "levels_per_tier" => { type: :int, min: 1, max: 1000 },
        "attributes" => { type: :list }, "resources" => { type: :hash }, "material_qty" => { type: :json },
        "chance_formula" => { type: :json }, "eligible" => { type: :hash }, "services" => { type: :ids },
        "service_required" => { type: :bool }, "prereq" => { type: :hash }, "transfer" => { type: :hash },
        "lifecycle" => { type: :hash }, "order" => { type: :int },
        # (1.0.0) an ascension track (docs/ASCENSION.md): its ascension tiers'
        # names, costs, requirements and bonuses, capacities and reversion
        "ascension" => { type: :hash }
      } },
      adv_service: { record: "advancement_service", dsl: :advancement_service, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "tracks" => { type: :ids, ref: :enhancement },
        "fee" => { type: :hash }, "materials" => { type: :list }, "requires" => COND, "performer" => COND,
        "npcs" => { type: :list }, "stations" => { type: :ids, ref: :station }, "chance_bonus" => { type: :num, min: -1, max: 1 },
        "max_level" => { type: :int, min: 1, max: 1000 }, "currency" => { type: :id },
        "specializations" => { type: :ids } # (1.0.0) specializations it applies (docs/ASCENSION.md)
      } },
      # (1.0.0) a specialization of ascended equipment (docs/ASCENSION.md)
      specialization: { record: "equipment_specialization", dsl: :specialization, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "group" => { type: :id },
        "applies" => { type: :ids, ref: :category }, "eligible" => { type: :hash }, "tracks" => { type: :ids, ref: :enhancement },
        "min_tier" => { type: :int, min: 0, max: 64 }, "requires" => COND, "item" => { type: :hash },
        "conflicts" => { type: :ids }, "uses" => { type: :int, min: 0, max: 16 }, "max_rank" => { type: :int, min: 1, max: 100 },
        "mods" => { type: :list }, "attributes" => { type: :list }, "effects" => { type: :list }, "unlocks" => { type: :ids },
        "looks" => { type: :ids }, "ranks" => { type: :list }, "materials" => { type: :list }, "money" => { type: :hash },
        "resources" => { type: :hash }, "services" => { type: :ids }, "service_required" => { type: :bool },
        "remove" => { type: :hash }, "replace" => { type: :hash }, "hook" => { type: :id }, "order" => { type: :int },
        "incompatible" => { type: :choice, in: %w[dormant remove] }
      } },
      attachment: { record: "attachment_type", dsl: :attachment_type, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "applies" => { type: :ids },
        "removal" => { type: :choice, in: %w[keep destroy chance] }, "keep_chance" => { type: :num, min: 0, max: 1 }
      } },
      component: { record: "component_type", dsl: :component_type, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "part" => { type: :id }, "for" => { type: :ids },
        "contributes" => { type: :ids }, "required" => { type: :bool }
      } },
      affix: { record: "item_affix", dsl: :item_affix, fields: {
        "name" => { type: :string }, "label" => { type: :string }, "description" => { type: :text },
        "mods" => { type: :list }, "applies" => { type: :ids }, "weight" => { type: :num, min: 0 },
        "min_rarity" => { type: :id, ref: :rarity }, "prefix" => { type: :bool }
      } },
      resonance: { record: "resonance_category", dsl: :resonance_category, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "applies" => { type: :ids, ref: :category },
        "points" => { type: :hash }, "slot_weights" => { type: :hash }, "default_weight" => { type: :num, min: 0, max: 100 },
        "combine" => { type: :choice, in: %w[sum max] }, "min_items" => { type: :int, min: 0, max: 64 },
        "max_points" => { type: :num, min: 0, max: 1e9 }, "thresholds" => { type: :hash }, "progressive" => { type: :hash },
        "mode" => { type: :choice, in: %w[cumulative replace] }, "requires" => COND,
        "stacking" => { type: :choice, in: %w[stack highest] }, "order" => { type: :int }
      } },
      # (1.0.0) equipment ranks: docs/ADVANCEMENT.md#equipment-ranks
      rank: { record: "equipment_rank", dsl: :equipment_rank, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "measures" => { type: :choice, in: %w[armor weapon] },
        "applies" => { type: :ids, ref: :category }, "exclude" => { type: :ids, ref: :category }, "holders" => { type: :ids },
        "factors" => { type: :hash }, "slot_weights" => { type: :hash }, "default_weight" => { type: :num, min: 0, max: 100 },
        "combine" => { type: :choice, in: %w[sum max] }, "aggregate" => { type: :choice, in: %w[sum average] },
        "ranks" => { type: :list }, "leaderboard" => { type: :bool }, "order" => { type: :int }
      } },
      loot: { record: "loot_table", dsl: :loot_table, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "rolls" => { type: :json },
        "entries" => { type: :list }, "guaranteed" => { type: :list }, "rarity" => { type: :hash },
        "quality" => { type: :json }, "affixes" => { type: :json }
      } },
      policy: { record: "gear_policy", dsl: nil, fields: {
        "default_layout" => { type: :id }, "carry_capacity" => { type: :num, min: 0 }, "carry_volume" => { type: :num, min: 0 },
        "encumbrance" => { type: :bool }, "requirement_failure" => { type: :choice, in: %w[disable unequip block] },
        "broken" => { type: :choice, in: %w[disable partial destroy] }, "broken_factor" => { type: :num, min: 0, max: 1 },
        "dual_wield" => { type: :bool }, "material_effects" => { type: :hash }, "repair_max_loss" => { type: :num, min: 0, max: 1 },
        "repair_price" => { type: :num, min: 0 }, "salvage_ratio" => { type: :num, min: 0, max: 10 },
        "allow_salvage_profit" => { type: :bool }, "craft_seed" => { type: :int }, "craft_score" => { type: :hash },
        "outcomes" => { type: :hash }, "interrupt" => { type: :hash }, "enhancement" => { type: :bool },
        "max_history" => { type: :int, min: 0, max: 256 }, "sell_bound" => { type: :bool },
        "abstract_production" => { type: :bool }, "max_concurrent_crafts" => { type: :int, min: 1, max: 100 },
        "stack_limit" => { type: :int, min: 1, max: 1_000_000 },
        "currency" => { type: :id }, "resonance" => { type: :bool },
        "ranks" => { type: :bool }, "rank_bonuses" => { type: :bool }, "rank_leaderboard_size" => { type: :int, min: 1, max: 100 },
        "rank_precision" => { type: :int, min: 0, max: 3 },
        "ascension" => { type: :bool }, "ascension_tier_name" => { type: :string }, "unascended_name" => { type: :string },
        "incompatible_specializations" => { type: :choice, in: %w[dormant remove] }
      } }
    }.freeze

    DEFAULT_POLICY = {
      "default_layout" => "humanoid", "carry_capacity" => 100.0, "carry_volume" => 0.0, "encumbrance" => true,
      "requirement_failure" => "disable", "broken" => "disable", "broken_factor" => 0.5, "dual_wield" => true,
      "material_effects" => { "weight" => "weight", "durability" => "durability", "value" => "value" },
      "repair_max_loss" => 0.0, "repair_price" => 0.1, "salvage_ratio" => 0.5, "allow_salvage_profit" => false,
      "craft_seed" => 0,
      "craft_score" => { "base" => 50, "material_quality" => 5, "tool_quality" => 5, "station_quality" => 5,
                         "complexity" => -1, "random" => 40 },
      "outcomes" => { "failure" => 0, "partial" => 20, "standard" => 35, "high" => 75, "exceptional" => 92 },
      "interrupt" => { "move" => "cancel", "logout" => "pause", "station_lost" => "cancel" },
      "enhancement" => true, "max_history" => 32, "sell_bound" => true, "abstract_production" => false,
      "max_concurrent_crafts" => 3, "stack_limit" => 999, "currency" => nil, "resonance" => true,
      "ranks" => true, "rank_bonuses" => false, "rank_leaderboard_size" => 10, "rank_precision" => 1,
      "ascension" => true, "ascension_tier_name" => "Ascension %{roman}", "unascended_name" => "Unascended",
      "incompatible_specializations" => "dormant"
    }.freeze

    OUTCOMES = %w[failure partial standard high exceptional].freeze
    KIND_BY_RECORD = KINDS.to_h { |k, v| [v[:record], k] }.freeze
    RECORD_TYPES = KINDS.to_h do |_k, v|
      fields = v[:fields].transform_values do |f|
        case f[:type]
        when :string, :choice then :string
        when :text then :text
        when :num then :num
        when :int then :int
        when :bool then :bool
        when :id then :id
        when :ids then :list
        when :ref then :ref
        when :hash then :hash
        else :json
        end
      end
      [v[:record], fields.merge("enabled" => :bool, "notes" => :text)]
    end.freeze

    module_function

    # Who wears and carries equipment: players and NPCs, and vehicles (their
    # components and hardpoint weapons).
    def holder?(x) = x.is_a?(Actor) || x.is_a?(Vehicle)

    # An advancement track with tiers, a schema, resources or attributes
    # (0.23.0) rather than a 0.13 enhancement.
    def new_style_track?(t) = !(t["tiers"] || t["schema"] || t["resources"] || t["attributes"] || t["ascension"]).nil?

    # (1.0.0) An ascension track (docs/ASCENSION.md): one with an
    # "ascension" field, or of kind "ascension" (an advancement track from
    # before ascension keeps working as one).
    def ascension_track?(t) = !t.nil? && (!t["ascension"].nil? || t["kind"] == "ascension")

    # Whether a track's levels take up the item's capacity (shared with
    # sockets): yes for 0.13 enhancements, no for advancement tracks,
    # unless uses_capacity says. An unknown (removed) track still counts.
    def capacity_track?(t)
      return true if t.nil?

      t["uses_capacity"].nil? ? !new_style_track?(t) : t["uses_capacity"] == true
    end

    def deep_freeze(o)
      case o
      when Hash then o.each_value { |v| deep_freeze(v) }.freeze
      when Array then o.each { |v| deep_freeze(v) }.freeze
      when String then o.frozen? ? o : -o
      else o
      end
    end

    def deep_copy(o)
      case o
      when Hash then o.to_h { |k, v| [k, deep_copy(v)] }
      when Array then o.map { |v| deep_copy(v) }
      else o
      end
    end

    def id!(v, what = "id")
      s = v.to_s
      raise ValidationError, "#{what} #{v.inspect} must be lowercase letters, digits and _ (start with a letter, at most 40)" unless ID.match?(s)

      s
    end

    def number(v, what)
      f = case v
          when Numeric then v.to_f
          when String then Float(v.strip, exception: false)
          end
      raise ValidationError, "#{what} must be a number" if f.nil? || !f.finite?
      raise ValidationError, "#{what} is out of range" if f.abs > MAX_ABS

      f
    end

    # Coerces one field (pack attrs and records alike).
    def field(name, spec, v)
      return nil if v.nil?

      case spec[:type]
      when :string then v.to_s.strip[0, 120]
      when :text then v.to_s[0, 4000]
      when :num, :int
        f = number(v, name)
        f = f.round if spec[:type] == :int
        raise ValidationError, "#{name} must be at least #{spec[:min]}" if spec[:min] && f < spec[:min]
        raise ValidationError, "#{name} must be at most #{spec[:max]}" if spec[:max] && f > spec[:max]

        spec[:type] == :int ? f.to_i : f
      when :bool
        return v if [true, false].include?(v)

        s = v.to_s.downcase
        return true if %w[yes true on 1].include?(s)
        return false if %w[no false off 0].include?(s)

        raise ValidationError, "#{name} must be yes or no"
      when :id then id!(v.is_a?(Symbol) ? v.to_s : v.to_s.downcase, name)
      when :ids
        list = v.is_a?(Array) ? v : v.to_s.split(/[\s,]+/)
        list.map { |x| id!(x.to_s.downcase, name) }.uniq.first(128)
      when :ref
        s = v.to_s.downcase
        raise ValidationError, "#{name} must be a prototype id like area:key" unless YamiMUD::ID.ref?(s)

        s
      when :refs
        Array(v).map { |x| field(name, { type: :ref }, x) }
      when :choice
        s = v.to_s
        raise ValidationError, "#{name} must be one of #{spec[:in].join(', ')}" unless spec[:in].include?(s)

        s
      when :hash
        raise ValidationError, "#{name} must be an object" unless v.is_a?(Hash)

        json_value(v, name)
      when :list
        raise ValidationError, "#{name} must be a list" unless v.is_a?(Array)
        raise ValidationError, "#{name}: at most 256 entries" if v.size > 256

        json_value(v, name)
      when :json
        raise ValidationError, "#{name} must be an object or a list" unless v.is_a?(Hash) || v.is_a?(Array) || v.is_a?(String)

        json_value(v, name)
      else raise ValidationError, "#{name}: bad field type"
      end
    end

    # Plain JSON data (strings for symbols), bounded.
    def json_value(v, name, depth = 0)
      raise ValidationError, "#{name} is nested too deeply" if depth > 12

      case v
      when Hash
        raise ValidationError, "#{name}: too many entries" if v.size > 512

        v.to_h { |k, x| [k.to_s, json_value(x, name, depth + 1)] }
      when Array
        raise ValidationError, "#{name}: too many entries" if v.size > 512

        v.map { |x| json_value(x, name, depth + 1) }
      when Symbol then v.to_s
      when String then v[0, 4000]
      when Integer, true, false, nil then v
      when Float
        raise ValidationError, "#{name}: not a finite number" unless v.finite?

        v
      when Numeric then v.to_f
      else raise ValidationError, "#{name}: #{v.class} is not plain data"
      end
    end

    # Studio record form checks (shape only; references are checked when
    # the draft is validated, against everything else in force).
    def check_record(type, rec)
      kind = KIND_BY_RECORD[type] or return rec
      spec = KINDS[kind][:fields]
      rec.each do |k, v|
        next if %w[enabled notes].include?(k)

        f = spec[k] or next
        field(k, f, v)
      end
      rec
    end
  end
end
