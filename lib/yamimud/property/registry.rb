# frozen_string_literal: true

module YamiMUD
  module Property
    # The property definitions in force: content packs' declarations in
    # load order, then builders' global records (which add, change or
    # disable). Immutable; every build has a version. Invalid definitions
    # are left out and reported in #problems (an unknown type, a room in
    # two properties, too many rooms for the type, an unknown tier...).
    class Registry
      @versions = 0
      class << self
        def next_version = (@versions += 1)
        def build(ops, records = {}, hooks: {}) = new(ops, records, hooks)
        def empty = new([], {}, {})
      end

      ORDER = %i[furnishing lease service remodel tier type property].freeze
      HOOK_KINDS = %i[conditions access].freeze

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
            policy.merge!(attrs)
            next
          end
          apply_op(raw[kind], kind, verb, id, attrs, pack)
        end
        (records || {}).each do |type, recs|
          kind = KIND_BY_RECORD[type] or next
          next unless recs.is_a?(Hash)

          if kind == :policy
            unless recs["default"].nil?
              policy.merge!((recs["default"] || {}).except("notes", "enabled"))
              @declared = true
            end
            next
          end
          recs.each { |id, data| apply_record(raw[kind], kind, id.to_s, data) }
        end
        @hooks = HOOK_KINDS.to_h { |k| [k, (hooks[k] || {}).freeze] }.freeze
        @policy = build_policy(policy).freeze
        @defs = {}
        ORDER.each { |kind| @defs[kind] = build_all(raw[kind], kind) }
        check_overlaps!
        @defs.each_value(&:freeze)
        @version = self.class.next_version
        @empty = !@declared && @defs.values.all?(&:empty?)
        freeze
      end

      def empty? = @empty
      def all(kind) = @defs.fetch(kind)
      def ids(kind) = @defs.fetch(kind).keys
      def get(kind, id) = id && @defs.fetch(kind)[id.to_s]
      def type(id) = get(:type, id)
      def property(id) = get(:property, id)
      def tier(id) = get(:tier, id)

      # (1.0.11) Content::Names: exact ids, namespaced ids (pack:id),
      # names; across packs the current context's, else Ambiguous.
      def find(kind, word)
        Content::Names.pick(@defs.fetch(kind), word, origins: origins_of(kind), what: kind.to_s)
      end

      def origin(kind, id) = origins_of(kind)[id.to_s]
      def origins_of(kind) = (@origins ||= {})[kind] || {}
      # Every kind with its definitions and their packs (content validation).
      def named_kinds = @defs.keys.to_h { |k| [k, [@defs.fetch(k), origins_of(k)]] }

      # Tiers of a type, lowest first.
      def tiers_for(type)
        ids = Array(type&.[]("tiers"))
        list = ids.empty? ? [] : ids.filter_map { |i| tier(i) }
        list.sort_by { |t| [t["rank"].to_i, t.id] }
      end

      def to_h
        { "version" => @version, "policy" => @policy, "problems" => @problems, "overridden" => @overridden,
          "hooks" => @hooks.transform_values(&:keys) }
          .merge(KINDS.except(:policy).to_h { |k, v| [v[:record], @defs[k].values.map(&:to_h)] })
      end

      def self.check_shape!(kind, d)
        case kind
        when :type, :property
          Property.check_charge!(d["tax"], "tax") if d["tax"]
          Property.check_charge!(d["maintenance"], "maintenance") if d["maintenance"]
          Property.check_roles!(d["roles"], "roles") if d["roles"]
          raise ValidationError, "a property needs a type" if kind == :property && !d["type"]
          raise ValidationError, "a property needs rooms" if kind == :property && Array(d["rooms"]).empty?
        when :tier
          Property.money!(d["cost"], "cost") if d["cost"]
          Property.materials!(d["materials"], "materials") if d["materials"]
        when :remodel
          Property.money!(d["cost"], "cost") if d["cost"]
          Property.materials!(d["materials"], "materials") if d["materials"]
          raise ValidationError, "a remodel template needs an action" unless d["action"]
        when :furnishing
          raise ValidationError, "a furnishing category needs items or tags" if Array(d["items"]).empty? && Array(d["tags"]).empty?
        when :service
          raise ValidationError, "a property service needs an amount" unless d["amount"]
        end
      end

      private

      def build_policy(given)
        out = Gear.deep_copy(DEFAULT_POLICY)
        spec = KINDS[:policy][:fields]
        given.each do |k, v|
          f = spec[k]
          unless f
            @problems << "property_policy: unknown setting #{k}"
            next
          end
          out[k] = Property.field(k, f, v)
        rescue ValidationError => e
          @problems << "property_policy #{k}: #{e.message}"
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
            val = Property.field(k, f, v)
            data[k] = val unless val.nil?
          end
          data = TYPE_DEFAULTS.merge(data) if kind == :type
          self.class.check_shape!(kind, data)
          check_refs!(kind, data)
          out[id] = Gear::Def.new(kind, id, data, attrs["origin"])
        rescue ValidationError => e
          @problems << "#{KINDS[kind][:record]} #{id}: #{e.message}"
        end
        out.sort_by { |id, d| [d["order"] || 0, id] }.to_h
      end

      def refs!(list, kind, what)
        bad = Array(list).reject { |x| @defs[kind].key?(x.to_s) }
        raise ValidationError, "#{what}: no #{KINDS[kind][:record]} #{bad.join(', ')}" unless bad.empty?
      end

      def check_refs!(kind, d)
        case kind
        when :type
          refs!(d["tiers"], :tier, "tiers")
          refs!(d["furnishings"], :furnishing, "furnishings")
          refs!(d["remodels"], :remodel, "remodels")
          refs!(d["services"], :service, "services")
          refs!([d["lease"]].compact, :lease, "lease")
          access_hooks!(d)
        when :property
          t = @defs[:type][d["type"]] or raise ValidationError, "type: no property_type #{d['type']}"
          max = (d["max_rooms"] || t["max_rooms"]).to_i
          raise ValidationError, "#{Array(d['rooms']).size} rooms: a #{t.name} has at most #{max}" if Array(d["rooms"]).size > max
          raise ValidationError, "tier: #{d['tier']} isn't one of the #{t.name}'s tiers" if d["tier"] && !Array(t["tiers"]).include?(d["tier"])

          refs!(d["services"], :service, "services")
          area = Array(d["rooms"]).map { |r| r.split(":").first }.uniq
          raise ValidationError, "a property's rooms are in one area" if area.size > 1
          (Array(d["entrances"])).each do |e|
            raise ValidationError, "entrances: #{e} doesn't lead from one of its rooms" unless Array(d["rooms"]).include?(e.split(":")[0, 2].join(":"))
          end
          access_hooks!(d)
        end
      end

      ACCESS_BUILTIN = %w[key code guest].freeze

      def access_hooks!(d)
        bad = Array(d["access"]) - ACCESS_BUILTIN - @hooks[:access].keys
        raise ValidationError, "access: no property_access #{bad.join(', ')} (or key, code, guest)" unless bad.empty?
      end

      # A room belongs to at most one property.
      def check_overlaps!
        seen = {}
        drop = []
        @defs[:property].each_value do |d|
          clash = Array(d["rooms"]).find { |r| seen.key?(r) }
          if clash
            @problems << "property #{d.id}: #{clash} is already part of #{seen[clash]}"
            drop << d.id
            next
          end
          Array(d["rooms"]).each { |r| seen[r] = d.id }
        end
        @defs[:property] = @defs[:property].reject { |id, _| drop.include?(id) }
      end
    end
  end
end
