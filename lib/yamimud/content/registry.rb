# frozen_string_literal: true

module YamiMUD
  module Content
    # Stores every content definition by kind and id.
    #
    # The built-in kinds are only *names*: the engine has no races, classes,
    # stats or formulas. Content packs may add new kinds with `define_kind`.
    class Registry
      BUILTIN_KINDS = %i[
        race character_class trait skill ability transformation quest
        behavior chargen_step who_detail score_section help_topic help_details help_category presentation_theme message_template combat_narration
        web_theme web_client
        terrain climate calendar room_flag exit_condition exit_resolver movement_rule
        generator world_action record_type
        personality need activity occupation dialogue mechanism resource condition_type
        map_space map_layer map_marker_type map_marker map_overlay map_sketch transport_service world_level
        environment_type atmosphere gravity_profile movement_capability exposure environment_trait hull_profile life_support_system
        vehicle_drive combat_environment environment_policy environs_change
        condition condition_kind trigger timer
      ].freeze

      def initialize
        @kinds = {}
        BUILTIN_KINDS.each { |k| @kinds[k] = :core }
        @defs = Hash.new { |h, k| h[k] = {} }
      end

      def kinds = @kinds.keys
      def kind?(kind) = @kinds.key?(kind.to_sym)

      def define_kind(kind, owner:)
        kind = kind.to_sym
        raise ContentError, "invalid kind name #{kind}" unless kind.to_s.match?(/\A[a-z][a-z0-9_]{0,31}\z/)
        return if @kinds[kind] == owner

        raise ContentError, "kind :#{kind} is already defined by #{@kinds[kind]}" if @kinds.key?(kind)

        @kinds[kind] = owner
      end

      def add(definition)
        raise ContentError, "unknown content kind :#{definition.kind}" unless kind?(definition.kind)

        existing = @defs[definition.kind][definition.id]
        if existing
          raise ContentError,
                "#{definition} defined by both #{existing.pack} and #{definition.pack}"
        end

        @defs[definition.kind][definition.id] = definition
      end

      def get(kind, id) = @defs[kind.to_sym][id.to_s.to_sym]
      def fetch(kind, id) = get(kind, id) || raise(ContentError, "no #{kind} named #{id}")
      def all(kind) = @defs[kind.to_sym].values
      def ids(kind) = @defs[kind.to_sym].keys

      # One pack's definitions of some kinds, all at once replaced by others.
      def replace_definitions(pack, kinds, list)
        taken = list.find { |d| (x = @defs[d.kind][d.id]) && x.pack != pack }
        raise ContentError, "#{taken} is already defined by another pack" if taken

        kinds.each { |k| @defs[k].delete_if { |_, d| d.pack == pack } }
        list.each { |d| @defs[d.kind][d.id] = d }
      end

      def remove_pack(pack)
        @defs.each_value { |h| h.delete_if { |_, d| d.pack == pack } }
        @kinds.delete_if { |_, owner| owner == pack }
      end

      def count = @defs.values.sum(&:size)
    end
  end
end
