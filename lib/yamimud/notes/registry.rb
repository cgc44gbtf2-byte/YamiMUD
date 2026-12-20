# frozen_string_literal: true

module YamiMUD
  module Notes
    # The notes definitions in force: content packs' declarations in load
    # order, then builders' global records (which add, change or disable).
    # Immutable; every build has a version. Invalid definitions are left
    # out and reported in #problems; an invalid policy setting falls back
    # to its default (and is reported).
    class Registry
      @versions = 0
      class << self
        def next_version = (@versions += 1)
        def build(ops, records = {}, hooks: {}) = new(ops, records, hooks)
        def empty = new([], {}, {})
      end

      ORDER = %i[category type folder material board].freeze
      HOOK_KINDS = %i[access_rules type_hooks filters].freeze
      NESTED = %w[documents].freeze

      attr_reader :version, :problems, :overridden, :hooks, :policy

      def initialize(ops, records, hooks)
        @problems = []
        @overridden = {}
        @declared = false
        raw = KINDS.keys.to_h { |k| [k, {}] }
        policy = {}
        @origins = {} # (1.0.11) kind => {id => the pack that defined it}
        ops.each do |pack, (kind, verb, id, attrs)|
          (@origins[kind] ||= {})[id.to_s] = pack if verb == :define
          next unless KINDS.key?(kind)

          @declared = true
          if kind == :policy
            policy.merge!(attrs) { |k, a, b| NESTED.include?(k) && a.is_a?(Hash) && b.is_a?(Hash) ? a.merge(b) : b }
            next
          end
          apply_op(raw[kind], kind, verb, id, attrs, pack)
        end
        (records || {}).each do |type, recs|
          kind = KIND_BY_RECORD[type] or next
          next unless recs.is_a?(Hash)

          if kind == :policy
            policy.merge!((recs["default"] || {}).except("notes"))
            @declared = true unless recs["default"].nil?
            next
          end
          recs.each { |id, data| apply_record(raw[kind], kind, id.to_s, data) }
        end
        @hooks = HOOK_KINDS.to_h { |k| [k, (hooks[k] || {}).freeze] }.freeze
        @defs = {}
        ORDER.each { |kind| @defs[kind] = build_all(raw[kind], kind) }
        @policy = build_policy(policy).freeze
        @version = self.class.next_version
        @empty = !@declared && @defs.values.all?(&:empty?)
        freeze
      end

      # Nothing declared at all (no pack or record mentions notes).
      def empty? = @empty
      def all(kind) = @defs.fetch(kind)
      def ids(kind) = @defs.fetch(kind).keys
      def board(id) = id && @defs[:board][id.to_s]
      def category(id) = id && @defs[:category][id.to_s]
      def type(id) = id && @defs[:type][id.to_s]
      def folder(id) = id && @defs[:folder][id.to_s]
      def material(id) = id && @defs[:material][id.to_s]

      # (1.0.11) Content::Names: exact ids, namespaced ids (pack:id),
      # names; across packs the current context's, else Ambiguous.
      def find(kind, word)
        Content::Names.pick(@defs.fetch(kind), word, origins: origins_of(kind), what: kind.to_s)
      end

      def origin(kind, id) = origins_of(kind)[id.to_s]
      def origins_of(kind) = (@origins ||= {})[kind] || {}
      # Every kind with its definitions and their packs (content validation).
      def named_kinds = @defs.keys.to_h { |k| [k, [@defs.fetch(k), origins_of(k)]] }

      def to_h
        { "version" => @version, "policy" => @policy, "problems" => @problems, "overridden" => @overridden,
          "hooks" => @hooks.transform_values(&:keys) }
          .merge(ORDER.to_h { |k| [KINDS[k][:record], @defs[k].values.map(&:to_h)] })
      end

      # Shape checks shared with Studio record validation.
      def self.check_shape!(kind, d)
        case kind
        when :board
          (d["access"] || {}).each do |perm, spec|
            raise ValidationError, "access: unknown permission #{perm} (#{PERMISSIONS.join(', ')})" unless PERMISSIONS.include?(perm.to_s)

            Notes.check_access_spec!(spec, "access.#{perm}")
          end
          Notes.check_access_spec!(d["requires"], "requires") if d["requires"]
          case d["scope"]
          when "area" then raise ValidationError, "an area board needs areas" if Array(d["areas"]).empty?
          when "room" then raise ValidationError, "a room board needs rooms" if Array(d["rooms"]).empty?
          when "object" then raise ValidationError, "a physical board needs objects (the prototypes that are it)" if Array(d["objects"]).empty?
          when "private"
            if Array(d["members"]).empty? && d.dig("access", "read").nil?
              raise ValidationError, "a private board needs members or an access.read"
            end
          end
          raise ValidationError, "members must be a list of character names" unless Array(d["members"]).all? { |m| m.is_a?(String) }
        when :material
          (d["consumes"] || {}).each do |ref, n|
            raise ValidationError, "consumes: #{ref} must be a prototype id like area:key" unless YamiMUD::ID.ref?(ref.to_s)
            raise ValidationError, "consumes.#{ref} must be 1 to 100" unless n.is_a?(Integer) && n.between?(1, 100)
          end
        when :policy
          check_policy!(d)
        end
      end

      def self.check_policy!(d)
        return unless (doc = d["documents"]).is_a?(Hash)

        %w[pages page_length max_pages].each do |k|
          next unless doc.key?(k)
          raise ValidationError, "documents.#{k} must be 1 to 100000" unless doc[k].is_a?(Integer) && doc[k].between?(1, 100_000)
        end
        %w[material copy_material].each do |k|
          raise ValidationError, "documents.#{k} must be a writing_material id" if doc[k] && !Gear::ID.match?(doc[k].to_s)
        end
      end

      private

      def build_policy(given)
        out = Gear.deep_copy(DEFAULT_POLICY)
        spec = KINDS[:policy][:fields]
        given.each do |k, v|
          f = spec[k]
          unless f
            @problems << "notes_policy: unknown setting #{k}"
            next
          end
          val = Notes.field(k, f, v)
          val = DEFAULT_POLICY[k].merge(val.transform_keys(&:to_s)) if NESTED.include?(k) && val.is_a?(Hash) && DEFAULT_POLICY[k].is_a?(Hash)
          self.class.check_policy!(k => val)
          out[k] = val
        rescue ValidationError => e
          @problems << "notes_policy #{k}: #{e.message}"
        end
        %w[material copy_material].each do |k|
          m = out.dig("documents", k)
          next unless m && !@defs[:material].key?(m.to_s)

          @problems << "notes_policy documents.#{k}: no writing_material #{m}"
          out["documents"][k] = nil
        end
        out
      end

      def apply_op(table, kind, verb, id, attrs, pack)
        name = "#{KINDS[kind][:record]} #{id}"
        case verb
        when :define
          if table.key?(id)
            @problems << "#{name}: already defined by #{table[id]['origin']} (configure it instead)"
          else
            table[id] = attrs.merge("origin" => pack)
          end
        when :configure
          if table.key?(id)
            table[id] = table[id].merge(attrs).merge("origin" => "#{table[id]['origin']}+#{pack}")
          else
            @problems << "#{name}: configured by #{pack} but not defined (packs load in game.content_packs order)"
          end
        when :remove
          @problems << "#{name}: removed by #{pack} but not defined" unless table.delete(id)
        end
      end

      def apply_record(table, kind, id, data)
        return unless data.is_a?(Hash)

        key = "#{KINDS[kind][:record]}:#{id}"
        if data["enabled"] == false
          @overridden[key] = "removed" if table.delete(id)
          return
        end
        @overridden[key] = table.key?(id) ? "changed" : "added"
        table[id] = (table[id] || {}).merge(data.except("enabled", "notes"))
                                     .merge("origin" => table.key?(id) ? "#{table[id]['origin']}+studio" : "studio")
      end

      def build_all(table, kind)
        out = {}
        spec = KINDS[kind][:fields]
        table.each do |id, attrs|
          Gear.id!(id, "id")
          data = {}
          attrs.each do |k, v|
            next if k == "origin"

            f = spec[k] or raise ValidationError, "unknown field #{k} (fields: #{spec.keys.join(', ')})"
            val = Notes.field(k, f, v)
            data[k] = val unless val.nil?
          end
          data = BOARD_DEFAULTS.merge(data) if kind == :board
          self.class.check_shape!(kind, data)
          check_refs!(kind, data)
          out[id] = Gear::Def.new(kind, id, data, attrs["origin"])
        rescue ValidationError => e
          @problems << "#{KINDS[kind][:record]} #{id}: #{e.message}"
        end
        out.sort_by { |id, d| [d["order"] || 0, id] }.to_h.freeze
      end

      def check_refs!(kind, d)
        case kind
        when :type
          raise ValidationError, "hook: no note_type_hook #{d['hook']}" if d["hook"] && !@hooks[:type_hooks].key?(d["hook"])
        when :board
          raise ValidationError, "category: no note_category #{d['category']}" if d["category"] && !@defs[:category].key?(d["category"])
          bad = Array(d["types"]).reject { |t| @defs[:type].key?(t) }
          raise ValidationError, "types: no note_type #{bad.join(', ')}" unless bad.empty?

          rules = rule_ids(d["requires"]) + (d["access"] || {}).values.flat_map { |s| rule_ids(s) }
          bad = rules.reject { |r| @hooks[:access_rules].key?(r) }
          raise ValidationError, "access rules: no board_access_rule #{bad.uniq.join(', ')}" unless bad.empty?
        end
      end

      def rule_ids(spec)
        return [] unless spec.is_a?(Hash)

        Array(spec["rules"]).map(&:to_s) + Array(spec["any"]).flat_map { |s| rule_ids(s) }
      end
    end
  end
end
