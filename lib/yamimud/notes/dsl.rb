# frozen_string_literal: true

module YamiMUD
  module Notes
    # Content-pack DSL (mixed into Content::PackContext). Each kind has a
    # declaring method, configure_<kind> and remove_<kind>:
    #
    #   note_category :announcements, name: "Announcements", order: 1
    #   note_board :general, name: "General", category: :community, class: :ooc
    #   note_board :town, name: "Town notice board", scope: :object, objects: %w[notes:notice_board], class: :ic
    #   note_type :bounty, name: "Bounty", fields: %w[reward target], expires_days: 14, hook: :bounties
    #   journal_folder :research, name: "Research notes"
    #   writing_material :ink, name: "Quill and ink", tools: %w[notes:quill], consumes: { "notes:ink" => 1 }
    #   notes_policy max_length: 8000, cooldown: 20, letters: true
    #
    # Hooks (trusted pack code; builders never run code):
    #   board_access_rule(:guild_member) { |character, board, action, api| true, false or "why not" }
    #   note_type_hook(:bounties) { |event, note, board, api| ... }   # posted, edited, deleted, expired
    #   note_filter(:no_links) { |text, author, board, api| nil, or "why not" }
    #
    # Callbacks: every notes event (docs/NOTES.md#events) can be subscribed
    # to with `on :note_posted do |e| ... end`.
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

      HOOKS = { board_access_rule: :access_rules, note_type_hook: :type_hooks, note_filter: :filters }.freeze

      def notes_ops = (@notes_ops ||= [])
      def notes_hooks = (@notes_hooks ||= Registry::HOOK_KINDS.to_h { |k| [k, {}] })

      KINDS.each do |kind, spec|
        dsl = spec[:dsl] or next

        define_method(dsl) { |id, **attrs, &block| notes_op(kind, :define, id, attrs, block) }
        define_method(:"configure_#{dsl}") { |id, **attrs, &block| notes_op(kind, :configure, id, attrs, block) }
        define_method(:"remove_#{dsl}") { |id| notes_op(kind, :remove, id, {}, nil) }
      end

      def notes_policy(**attrs) = notes_ops << [:policy, :configure, nil, Gear.json_value(attrs, "notes_policy").freeze]

      HOOKS.each do |dsl, kind|
        define_method(dsl) do |name, &block|
          raise ContentError, "#{pack_name}: #{dsl} needs a block" unless block

          notes_hooks[kind][Gear.id!(name, dsl.to_s.tr('_', ' '))] = block
        end
      end

      private

      def notes_op(kind, verb, id, attrs, block)
        a = Gear.json_value(attrs, kind.to_s)
        if block
          b = Builder.new
          b.instance_eval(&block)
          a = a.merge(b.attrs)
        end
        notes_ops << [kind, verb, Gear.id!(id, "#{kind} id"), a.freeze]
      rescue ValidationError => e
        raise ContentError, "#{pack_name}: #{KINDS[kind][:record]} #{id}: #{e.message}"
      end
    end
  end
end
