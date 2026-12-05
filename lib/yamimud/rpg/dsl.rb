# frozen_string_literal: true

module YamiMUD
  module RPG
    # Content-pack DSL for statistics (mixed into Content::PackContext).
    # Declarations are staged with the pack and merged in game.content_packs
    # order when it loads, so a later pack can rename, reconfigure or remove
    # what an earlier one defined:
    #
    #   stat_category :physical, name: "Physical", order: 1
    #   rank_ladder :letters do
    #     rank "E", 0
    #     rank "D", 100
    #   end
    #   statistic :strength do
    #     name "Strength"; abbrev "STR"; category :physical
    #     start 10; min 0; max 1000; ranks :letters
    #     description "Physical force."
    #   end
    #   rename_statistic :energy_control, "Chakra Control", abbrev: "CHC"
    #   stat_modifier :blessing, stat: :strength, op: :percent, value: 10, duration: 600
    #   stacking_policy :strongest_buff, mode: :highest, group_by: :source
    #   stat_policy order: %i[add percent mult override], rounding: :round, decimals: 0
    #   progression_rule { |entity, stat, amount, api| amount }  # number, or false to refuse
    #   starting_stats { |entity, api| { strength: 12 } }
    #   migrate_stats { |entity, data, from_version, api| data }  # legacy data into the current shape
    #   on_stat_change { |event| ... }                             # = on(:stat_changed)
    module PackDSL
      # Collects `key value` pairs from a block: name "x"; start 10; ...
      class AttrBuilder
        attr_reader :attrs

        def initialize = @attrs = {}

        def rank(name, threshold) = (@attrs["thresholds"] ||= []) << [name.to_s, threshold]

        def levels(start: 1, step: 10, max_level: 100, label: "Level %d")
          @attrs.merge!("kind" => "levels", "start" => start, "step" => step, "max_level" => max_level, "label" => label)
        end

        def method_missing(name, *args)
          return super unless args.size == 1 && !name.to_s.end_with?("=", "?", "!")

          @attrs[name.to_s] = args.first
        end

        def respond_to_missing?(_name, _private = false) = true
      end

      def rpg_ops = (@rpg_ops ||= [])
      def rpg_hooks = (@rpg_hooks ||= { progression: [], starting: [], migrate: [] })

      { statistic: :statistic, stat_category: :category, rank_ladder: :ladder, stat_modifier: :modifier,
        stacking_policy: :stacking }.each do |name, kind|
        define_method(name) { |id, **attrs, &block| rpg_op(kind, :define, id, attrs, block) }
        define_method(:"configure_#{name}") { |id, **attrs, &block| rpg_op(kind, :configure, id, attrs, block) }
        define_method(:"remove_#{name}") { |id| rpg_op(kind, :remove, id, {}, nil) }
      end

      def rename_statistic(id, name, abbrev: nil, description: nil)
        rpg_op(:statistic, :configure, id, { name: name, abbrev: abbrev, description: description }.compact, nil)
      end

      def rename_stat_category(id, name) = rpg_op(:category, :configure, id, { name: name }, nil)

      def stat_policy(**attrs) = rpg_ops << [:policy, :configure, nil, rpg_attrs(attrs)]

      # Switches the library on without declaring statistics here (a game
      # whose statistics are all made in the studio, or another pack's).
      def enable_statistics = rpg_ops << [:enable, :define, nil, {}]

      def modifier_source(id)
        rpg_ops << [:source, :define, RPG.id!(id, "modifier source"), {}]
      end

      def progression_rule(&block) = rpg_hook(:progression, block)
      def starting_stats(&block) = rpg_hook(:starting, block)
      def migrate_stats(&block) = rpg_hook(:migrate, block)
      def on_stat_change(priority: 0, &block) = on(:stat_changed, priority: priority, &block)
      def on_rank_change(priority: 0, &block) = on(:stat_rank_changed, priority: priority, &block)

      private

      def rpg_op(kind, verb, id, attrs, block)
        attrs = rpg_attrs(attrs)
        if block
          b = AttrBuilder.new
          b.instance_eval(&block)
          attrs = attrs.merge(rpg_attrs(b.attrs))
        end
        rpg_ops << [kind, verb, RPG.id!(id, "#{kind} id"), attrs.freeze]
      rescue ValidationError => e
        raise ContentError, "#{pack_name}: #{kind} #{id}: #{e.message}"
      end

      def rpg_attrs(attrs)
        attrs.to_h do |k, v|
          v = v.to_s if v.is_a?(Symbol)
          v = v.map { |x| x.is_a?(Symbol) ? x.to_s : x } if v.is_a?(Array)
          [k.to_s, v]
        end
      end

      def rpg_hook(kind, block)
        raise ContentError, "#{pack_name}: #{kind} hook needs a block" unless block

        rpg_hooks[kind] << block
      end
    end
  end
end
