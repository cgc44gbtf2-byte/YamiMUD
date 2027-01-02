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
    #   statistic :mobility, scope: :profile, ...             # only for entities whose profile lists it
    #   stat_profile :mech, stats: { actuator_strength: 40, mobility: 20 }, resources: { hull: 500 },
    #                       caps: { mobility: [0, 200] }, progression: :upgrades
    #   stat_modifier :blessing, stat: :strength, op: :percent, value: 10, duration: 600
    #   stacking_policy :strongest_buff, mode: :highest, group_by: :source
    #   stat_policy order: %i[add percent mult override], rounding: :round, decimals: 0
    #   progression_rule { |entity, stat, amount, api| amount }  # number, or false to refuse
    #   starting_stats { |entity, api| { strength: 12 } }
    #   migrate_stats { |entity, data, from_version, api| data }  # legacy data into the current shape
    #   on_stat_change { |event| ... }                             # = on(:stat_changed)
    #
    # Resources (see docs/RESOURCES.md):
    #
    #   regen_policy :natural, rate: 0.5, delay: 5, rest: { sit: 2, sleep: 4 }, offline: true
    # (`rpg_resource`, since `resource` already declares gathering nodes)
    #
    #   rpg_resource :mana do
    #     name "Mana"; abbrev "MP"; max 100; start "full"; color "blue"
    #     regen :natural; capacity_policy :percent
    #     threshold :drained, below: "10%", restrict: %w[cast], message: "You are drained."
    #     cost :cast, 5
    #   end
    #   capacity_rule { |entity, resource, natural_max, api| natural_max }   # optional statistic links
    #   regen_rule { |entity, resource, per_second, api| per_second }
    #   cost_rule { |entity, resource, activity, amount, api| amount }
    #   regen_condition(:in_temple) { |entity, api| ... }                    # "condition:in_temple"
    #   on_resource_change { |event| ... }; on_resource_threshold { |event| ... }
    module PackDSL
      # Collects `key value` pairs from a block: name "x"; start 10; ...
      class AttrBuilder
        attr_reader :attrs

        def initialize = @attrs = {}

        def rank(name, threshold) = (@attrs["thresholds"] ||= []) << [name.to_s, threshold]

        # Resource blocks: thresholds, activity costs, recovery factors.
        def threshold(id, **spec)
          @attrs["thresholds"] = {} unless @attrs["thresholds"].is_a?(Hash)
          @attrs["thresholds"][id.to_s] = spec.to_h { |k, v| [k.to_s, v.is_a?(Symbol) ? v.to_s : v] }
        end

        def cost(activity, amount) = (@attrs["costs"] ||= {})[activity.to_s] = amount
        def rest(position, factor) = (@attrs["rest"] ||= {})[position.to_s] = factor
        def environment(key, factor) = (@attrs["environment"] ||= {})[key.to_s] = factor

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
      HOOK_KINDS = %i[progression starting migrate capacity regen cost skill_progression].freeze

      def rpg_hooks = (@rpg_hooks ||= HOOK_KINDS.to_h { |k| [k, []] }.merge(conditions: {}, skill_sources: {}, practice_events: {}, source_labels: {}))

      # How players see a modifier source of this pack's
      # (Presentation::Sources): the block gets the source, the modifier's
      # id, the entity and the api, and answers words (nil: the default).
      #   modifier_source_label(:my_blessings) { |source, mod_id, entity, api| "the Saint's blessing" }
      def modifier_source_label(prefix, &block)
        raise ContentError, "#{pack_name}: modifier_source_label needs a block" unless block

        rpg_hooks[:source_labels][prefix.to_s] = block
      end

      # Skills (docs/SKILLS.md). A skill is a statistic of scope
      # "skill"; its own fields go in "skill":
      #
      #   skill_category :combat, name: "Combat"
      #   rpg_skill :swordsmanship, name: "Swordsmanship", category: :combat, parent: :weapon_mastery do
      #     stats strength: 10; scaling strength: 0.2, reflexes: 0.2
      #     methods %w[trainer practice combat book]
      #     practice on: :combat_hit, xp: 5, when: { weapon_classes: %w[sword] }
      #     unlock :quick_slash, at: "Novice", action: :quick, mode: :auto
      #     passive at: "Adept", mods: [{ stat: :reflexes, op: :add, value: 2 }]
      #   end
      #   skill_technique :burning_crescent, skills: { swordsmanship: "Adept", fire_manipulation: "Adept" }, mode: :trainer
      #   skill_trainer :village_swordsman, npcs: %w[dojo:swordsman], skills: { swordsmanship: { max: 300, xp: 40, fee: { crowns: 10 } } }
      #   skill_policy ladder: :skill_ranks, temporary_progress: :accumulate
      #   skill_progression_rule { |entity, skill, amount, source, api| amount }
      #   skill_source(:blessings) { |entity, api| { "restoration" => 50 } }   # access while it says so
      #   practice_event(:spell_cast) { |payload, api| { actor:, target:, key:, success: true, attrs: {} } }
      class SkillBuilder < AttrBuilder
        def initialize
          super
          @skill = {}
        end

        def skill_attrs = @skill
        SKILL_ONLY = %w[parent requires methods auto start specialization exclusive multiplier cap mastery parent_share
                        temporary_progress instructor].freeze

        def method_missing(name, *args, **kw)
          n = name.to_s
          return @skill[n] = Skills.json(kw.empty? ? args.first : kw) if SKILL_ONLY.include?(n) && (args.size == 1 || !kw.empty?)

          kw.empty? ? super(name, *args) : (@attrs[n] = Skills.json(kw))
        end

        def respond_to_missing?(_name, _private = false) = true
        # (nil instead of a value: configure_rpg_skill takes the skill's
        # requirements away, all but those it names anew; 1.2.0)
        def prereq(skill, min)
          list = (@skill["prereqs"] ||= {})
          min.nil? ? list.delete(skill.to_s) : list[skill.to_s] = min
        end

        # (Object#methods otherwise: the acquisition methods a skill allows)
        def methods(*list) = list.empty? ? super() : (@skill["methods"] = Skills.json(list.flatten))
        def stats(**h) = @skill["stats"] = Skills.json(h)
        def scaling(**h) = @skill["scaling"] = Skills.json(h)
        def practice(**spec) = (@skill["practice"] ||= []) << Skills.json(spec)
        def unlock(id, **spec) = (@skill["unlocks"] ||= []) << Skills.json(spec.merge(id: id.to_s))
        def passive(**spec) = (@skill["passives"] ||= []) << Skills.json(spec)
        def grant(**spec) = (@skill["grants"] ||= []) << Skills.json(spec)
        def milestone(**spec) = (@skill["milestones"] ||= []) << Skills.json(spec)
      end

      SKILL_STAT_KEYS = %w[name abbrev description category min max ranks decimals order].freeze

      def rpg_skill(id, **attrs, &block) = skill_op(:define, id, attrs, block)
      def configure_rpg_skill(id, **attrs, &block) = skill_op(:configure, id, attrs, block)
      def remove_rpg_skill(id) = rpg_op(:statistic, :remove, id, {}, nil)

      def skill_category(id, **attrs) = rpg_op(:category, :define, id, attrs.merge(skill: true), nil)

      def skill_technique(id, **attrs) = rpg_ops << [:technique, :define, RPG.id!(id, "technique id"), Skills.json(attrs).freeze]
      def configure_skill_technique(id, **attrs) = rpg_ops << [:technique, :configure, RPG.id!(id, "technique id"), Skills.json(attrs).freeze]
      def remove_skill_technique(id) = rpg_ops << [:technique, :remove, RPG.id!(id, "technique id"), {}.freeze]
      def skill_trainer(id, **attrs) = rpg_ops << [:trainer, :define, RPG.id!(id, "trainer id"), Skills.json(attrs).freeze]
      def configure_skill_trainer(id, **attrs) = rpg_ops << [:trainer, :configure, RPG.id!(id, "trainer id"), Skills.json(attrs).freeze]
      def remove_skill_trainer(id) = rpg_ops << [:trainer, :remove, RPG.id!(id, "trainer id"), {}.freeze]
      def skill_policy(**attrs) = rpg_ops << [:skill_policy, :configure, nil, Skills.json(attrs).freeze]

      def skill_progression_rule(&block) = rpg_hook(:skill_progression, block)

      def skill_source(name, &block)
        raise ContentError, "#{pack_name}: skill_source needs a block" unless block

        rpg_hooks[:skill_sources][RPG.id!(name, "skill source")] = block
      end

      def practice_event(name, &block)
        raise ContentError, "#{pack_name}: practice_event needs a block" unless block

        rpg_hooks[:practice_events][name.to_s] = block
      end

      { statistic: :statistic, stat_category: :category, rank_ladder: :ladder, stat_modifier: :modifier,
        stacking_policy: :stacking, rpg_resource: :resource, regen_policy: :regen,
        stat_profile: :profile }.each do |name, kind|
        define_method(name) { |id, **attrs, &block| rpg_op(kind, :define, id, attrs, block) }
        define_method(:"configure_#{name}") { |id, **attrs, &block| rpg_op(kind, :configure, id, attrs, block) }
        define_method(:"remove_#{name}") { |id| rpg_op(kind, :remove, id, {}, nil) }
      end

      def rename_statistic(id, name, abbrev: nil, description: nil)
        rpg_op(:statistic, :configure, id, { name: name, abbrev: abbrev, description: description }.compact, nil)
      end

      def rename_stat_category(id, name) = rpg_op(:category, :configure, id, { name: name }, nil)

      def rename_rpg_resource(id, name, abbrev: nil, description: nil)
        rpg_op(:resource, :configure, id, { name: name, abbrev: abbrev, description: description }.compact, nil)
      end

      # Optional links between statistics and resources. Nothing is derived
      # unless a pack says so here.
      def capacity_rule(&block) = rpg_hook(:capacity, block)
      def regen_rule(&block) = rpg_hook(:regen, block)
      def cost_rule(&block) = rpg_hook(:cost, block)

      # A named condition for regen policies ("condition:<name>").
      def regen_condition(name, &block)
        raise ContentError, "#{pack_name}: regen_condition needs a block" unless block

        rpg_hooks[:conditions][RPG.id!(name, "condition")] = block
      end

      def on_resource_change(priority: 0, &block) = on(:resource_changed, priority: priority, &block)
      def on_resource_threshold(priority: 0, &block) = on(:resource_threshold, priority: priority, &block)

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

      def skill_op(verb, id, attrs, block)
        a = Skills.json(attrs)
        stat = a.slice(*SKILL_STAT_KEYS)
        skill = a.except(*SKILL_STAT_KEYS)
        if block
          b = SkillBuilder.new
          b.instance_eval(&block)
          b.attrs.each { |k, v| SKILL_STAT_KEYS.include?(k) ? stat[k] = Skills.json(v) : skill[k] = Skills.json(v) }
          skill.merge!(b.skill_attrs)
        end
        stat["scope"] = "skill" if verb == :define
        stat["start"] ||= 0 if verb == :define
        stat["skill"] = skill
        rpg_ops << [:statistic, verb, RPG.id!(id, "skill id"), stat.freeze]
      rescue ValidationError => e
        raise ContentError, "#{pack_name}: rpg_skill #{id}: #{e.message}"
      end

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
          v = v.to_h { |hk, hv| [hk.to_s, hv.is_a?(Symbol) ? hv.to_s : hv] } if v.is_a?(Hash)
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
