# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Content-pack DSL (mixed into Content::PackContext). Each kind has a
    # declaring method, configure_<kind> and remove_<kind>:
    #
    #   appearance_attribute :hair_color, type: :choice, part: :head, options: %w[black brown silver],
    #                        short: "{value}-haired", phrase: "{value} hair", short_rank: 20
    #   appearance_attribute :height, type: :number, unit: "cm", min: 50, max: 300,
    #                        bands: [[150, "short"], [185, nil], [999, "tall"]], short_rank: 10
    #   appearance_template :human do
    #     applies %w[character npc]
    #     noun_attribute :presentation
    #     attribute :height, required: true, default: 170
    #     feature :right_hand, :none
    #     rule when: { facial_hair: "full beard" }, forbid: %w[...], message: "..."
    #   end
    #   body_feature :wings, part: :back, phrase: "Leathery wings fold against {his} back.", visible: :always
    #   disguise_template :mask, kind: :mask, identity: true, conceals: %w[facial_features], adjectives: %w[masked]
    #   appearance_transformation :vampire, overrides: { complexion: "deathly pale" }, effects: ["{His} eyes gleam red."]
    #   appearance_mod :haircut, choose: :hair_style, cost: { currency: "crowns", amount: 15 }
    #   visible_condition :bleeding, source: :bleeding, text: "{He} {is} bleeding."
    #   appearance_policy recognition: :introductions
    #
    # Hooks (trusted pack code; builders never run code):
    #   appearance_validator { |entity, attrs, api| nil or "why it is refused" }
    #   appearance_condition(:frostbitten) { |entity, api| "Frost rimes {his} skin." or nil }
    #   detection_rule { |observer, target, chance, info, api| chance }   # adjust a detection chance
    module PackDSL
      class TemplateBuilder
        attr_reader :attrs

        def initialize = @attrs = {}

        def attribute(id, **opts) = ((@attrs["attributes"] ||= {})[id.to_s] ||= {}).merge!(Gear.json_value(opts, "attribute"))
        def disable(*ids) = ids.flatten.each { |id| attribute(id, enabled: false) }
        def feature(part, id) = (@attrs["features"] ||= {})[part.to_s] = id.to_s
        def rule(**spec) = (@attrs["rules"] ||= []) << Gear.json_value(spec, "rule")
        def option(value, label: nil, short: nil) = (@attrs["options"] ||= []) << { "value" => value.to_s, "label" => label, "short" => short }.compact
        def band(limit, word) = (@attrs["bands"] ||= []) << [limit, word]
        def effect(text) = (@attrs["effects"] ||= []) << text.to_s
        # appearance scores and effect styles (docs/EFFECTS.md)
        def threshold(points, *effects) = (@attrs["thresholds"] ||= {})[points.to_s] = effects.flatten.map(&:to_s)
        def style(id, **texts) = (@attrs["styles"] ||= {})[id.to_s] = Gear.json_value(texts, "style")
        def set(id, value) = (@attrs["set"] ||= {})[id.to_s] = Gear.json_value(value, "set")
        def override(id, value) = (@attrs["overrides"] ||= {})[id.to_s] = Gear.json_value(value, "override")

        def method_missing(name, *args)
          return super if args.size != 1 || name.end_with?("=", "?", "!")

          @attrs[name.to_s] = Gear.json_value(args.first, name.to_s)
        end

        def respond_to_missing?(_name, _private = false) = true
      end

      HOOK_KINDS = %i[validators detection effect_owners].freeze

      def appearance_ops = (@appearance_ops ||= [])
      def appearance_hooks = (@appearance_hooks ||= HOOK_KINDS.to_h { |k| [k, []] }.merge(conditions: {}, effect_conditions: {}, effect_roles: {}))

      KINDS.each do |kind, spec|
        dsl = spec[:dsl] or next

        define_method(dsl) { |id, **attrs, &block| appearance_op(kind, :define, id, attrs, block) }
        define_method(:"configure_#{dsl}") { |id, **attrs, &block| appearance_op(kind, :configure, id, attrs, block) }
        define_method(:"remove_#{dsl}") { |id| appearance_op(kind, :remove, id, {}, nil) }
      end

      def appearance_policy(**attrs) = appearance_ops << [:policy, :configure, nil, Gear.json_value(attrs, "appearance_policy").freeze]

      def appearance_validator(&block) = appearance_hook(:validators, block)
      def detection_rule(&block) = appearance_hook(:detection, block)

      # A trusted predicate for equipment effects ({"predicate": "moonlit_blade"}):
      # called with the item, its wearer (or nil) and the API; truthy is met.
      def effect_condition(name, &block)
        raise ContentError, "#{pack_name}: effect_condition needs a block" unless block

        appearance_hooks[:effect_conditions][Gear.id!(name, "effect condition")] = block
      end

      # A role entities can have, for effects' `entities` (0.25.0): a pet or
      # familiar system names its own (effect_role(:familiar) { |e, api| ... }).
      def effect_role(name, &block)
        raise ContentError, "#{pack_name}: effect_role needs a block" unless block

        appearance_hooks[:effect_roles][Gear.id!(name, "effect role")] = block
      end

      # Who owns an entity, for customizing its effects and seeing its
      # scores (0.25.0): effect_owner { |entity, actor, api| true/false }.
      def effect_owner(&block) = appearance_hook(:effect_owners, block)

      def appearance_condition(name, &block)
        raise ContentError, "#{pack_name}: appearance_condition needs a block" unless block

        appearance_hooks[:conditions][Gear.id!(name, "appearance condition")] = block
      end

      private

      def appearance_op(kind, verb, id, attrs, block)
        a = Gear.json_value(attrs, kind.to_s)
        if block
          b = TemplateBuilder.new
          b.instance_eval(&block)
          a = a.merge(b.attrs)
        end
        appearance_ops << [kind, verb, Gear.id!(id, "#{kind} id"), a.freeze]
      rescue ValidationError => e
        raise ContentError, "#{pack_name}: #{KINDS[kind][:record]} #{id}: #{e.message}"
      end

      def appearance_hook(kind, block)
        raise ContentError, "#{pack_name}: #{kind} hook needs a block" unless block

        appearance_hooks[kind] << block
      end
    end
  end
end
