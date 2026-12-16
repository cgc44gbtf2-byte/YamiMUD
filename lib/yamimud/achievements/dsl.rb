# frozen_string_literal: true

module YamiMUD
  module Achievements
    # Content-pack DSL (mixed into Content::PackContext). Each kind has a
    # declaring method, configure_<kind> and remove_<kind>:
    #
    #   record_category :combat, name: "Combat"
    #   record_stat :foes_felled, name: "Foes felled", category: :combat, source: :kills
    #   achievement_category :deeds, name: "Deeds"
    #   achievement :first_blood, name: "First Blood", category: :deeds, points: 5,
    #               criteria: [{ record: :foes_felled, min: 1 }], rewards: { titles: %w[blooded] }
    #   title :blooded, text: "the Blooded", position: :suffix, kind: :feat, rarity: :common
    #   leaderboard :slayers, name: "Slayers", source: { record: :foes_felled }, period: :weekly
    #   ranking_season :thaw, name: "The Thaw", starts: "2027-03-01", ends: "2027-06-01"
    #   achievement_policy page_size: 10
    #
    # Hooks (trusted pack code; builders never run code): see
    # Registry::HOOK_KINDS. Every event (docs/ACHIEVEMENTS.md#events) can be
    # subscribed to with `on`.
    module PackDSL
      HOOKS = { record_source: :sources, achievement_condition: :conditions, achievement_reward: :rewards,
                leaderboard_source: :boards }.freeze

      def achievement_ops = (@achievement_ops ||= [])
      def achievement_hooks = (@achievement_hooks ||= Registry::HOOK_KINDS.to_h { |k| [k, {}] })

      KINDS.each do |kind, spec|
        dsl = spec[:dsl] or next

        define_method(dsl) { |id, **attrs| achievement_op(kind, :define, id, attrs) }
        define_method(:"configure_#{dsl}") { |id, **attrs| achievement_op(kind, :configure, id, attrs) }
        define_method(:"remove_#{dsl}") { |id| achievement_op(kind, :remove, id, {}) }
      end

      def achievement_policy(**attrs)
        achievement_ops << [:policy, :configure, nil, Gear.json_value(attrs, "achievement_policy").freeze]
      end

      HOOKS.each do |dsl, kind|
        define_method(dsl) do |name, &block|
          raise ContentError, "#{pack_name}: #{dsl} needs a block" unless block

          achievement_hooks[kind][Gear.id!(name, dsl.to_s.tr("_", " "))] = block
        end
      end

      private

      def achievement_op(kind, verb, id, attrs)
        a = Gear.json_value(attrs, kind.to_s)
        if kind == :achievement # (shorthand: repeatable: true, season: true)
          a = a.merge("repeatable" => {}) if a["repeatable"] == true
          a = a.except("repeatable") if a["repeatable"] == false
          a = a.merge("season" => "any") if a["season"] == true
          a = a.except("season") if a["season"] == false
        end
        achievement_ops << [kind, verb, Gear.id!(id, "#{kind} id"), a.freeze]
      rescue ValidationError => e
        raise ContentError, "#{pack_name}: #{KINDS[kind][:record]} #{id}: #{e.message}"
      end
    end
  end
end
