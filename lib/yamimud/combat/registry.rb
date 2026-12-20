# frozen_string_literal: true

module YamiMUD
  module Combat
    # The merged, validated combat definitions in force: content packs'
    # declarations (define / configure / remove, in game.content_packs
    # order), then the builders' global records on top (enabled: false
    # removes). Immutable and versioned; invalid definitions are left out
    # and reported in #problems (as Gear::Registry).
    class Registry
      @versions = 0
      class << self
        def next_version = (@versions += 1)
        def build(ops, records = {}, hooks: {}) = new(ops, records, hooks)
        def empty = new([], {}, {})
      end

      ORDER = %i[band pattern projectile mode anatomy state injury behavior death reward action scenario].freeze
      RANGE_KEYS = %w[min effective max rooms distance falloff damage_falloff acquire].freeze
      COMPONENT_KEYS = %w[type base stat power pen bypass mult when name].freeze
      PART_KEYS = %w[name weight vital covers limb grip disable_at health required_for natural order].freeze

      attr_reader :version, :problems, :overridden, :hooks, :policy

      def initialize(ops, records, hooks)
        @problems = []
        @overridden = {}
        raw = KINDS.keys.to_h { |k| [k, {}] }
        policy = {}
        @origins = {} # (1.0.11) kind => {id => the pack that defined it}
        ops.each do |pack, (kind, verb, id, attrs)|
          (@origins[kind] ||= {})[id.to_s] = pack if verb == :define
          next unless KINDS.key?(kind)

          if kind == :policy
            policy = merge_policy(policy, attrs)
            next
          end
          apply_op(raw[kind], kind, verb, id, attrs, pack)
        end
        (records || {}).each do |type, recs|
          kind = KIND_BY_RECORD[type] or next
          next unless recs.is_a?(Hash)

          if kind == :policy
            policy = merge_policy(policy, (recs["default"] || {}).except("enabled", "notes"))
            next
          end
          recs.each { |id, data| apply_record(raw[kind], kind, id.to_s, data) }
        end
        @defs = {}
        ORDER.each { |kind| @defs[kind] = build_all(raw[kind], kind) }
        @policy = build_policy(policy)
        @hooks = hooks.freeze
        @version = self.class.next_version
        @empty = @defs.values.all?(&:empty?)
        @by_category = @defs[:action].values.group_by { |a| a["category"] }.freeze
        @bands = @defs[:band].values.sort_by { |b| [b["meters"].to_f, b.id] }.freeze
        freeze
      end

      def empty? = @empty
      def all(kind) = @defs.fetch(kind)
      def get(kind, id) = id && @defs.fetch(kind)[id.to_s]
      def ids(kind) = @defs.fetch(kind).keys

      KINDS.each_key do |kind|
        next if kind == :policy

        define_method(kind) { |id| @defs[kind][id.to_s] if id }
      end

      def actions_in(category) = @by_category[category.to_s] || []
      # Range bands from closest to farthest.
      def bands = @bands
      def band_index(id) = @bands.index { |b| b.id == id.to_s }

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
        { "version" => @version, "policy" => @policy, "problems" => @problems, "overridden" => @overridden }
          .merge(KINDS.keys.reject { |k| k == :policy }.to_h { |k| [KINDS[k][:record], @defs[k].values.map(&:to_h)] })
      end

      private

      def merge_policy(into, attrs)
        attrs.each_with_object(into.dup) do |(k, v), out|
          out[k.to_s] = out[k.to_s].is_a?(Hash) && v.is_a?(Hash) ? out[k.to_s].merge(v) : v
        end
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
        @defs[kind] = out
        spec = KINDS[kind][:fields]
        table.each do |id, attrs|
          Gear.id!(id, "id")
          data = {}
          attrs.each do |k, v|
            next if k == "origin"

            f = spec[k] or raise ValidationError, "unknown field #{k} (fields: #{spec.keys.join(', ')})"
            val = Gear.field(k, f, v)
            data[k] = val unless val.nil?
          end
          check_refs(kind, data)
          send(:"check_#{kind}", id, data) if respond_to?(:"check_#{kind}", true)
          out[id] = Def.new(kind, id, data, attrs["origin"])
        rescue ValidationError => e
          @problems << "#{KINDS[kind][:record]} #{id}: #{e.message}"
        end
        out.sort_by { |id, d| [d["order"] || 0, id] }.to_h.freeze
      end

      def check_refs(kind, data)
        KINDS[kind][:fields].each do |k, f|
          next unless f[:ref] && data[k]

          target = @defs[f[:ref]] || {}
          Array(data[k]).each do |r|
            next if target.key?(r) || f[:ref] == kind

            raise ValidationError, "#{k}: unknown #{KINDS[f[:ref]][:record]} #{r}"
          end
        end
      end

      def build_policy(attrs)
        out = DEFAULT_POLICY.dup
        spec = KINDS[:policy][:fields]
        attrs.each do |k, v|
          f = spec[k.to_s]
          unless f
            @problems << "combat_policy: unknown field #{k}"
            next
          end
          out[k.to_s] = Gear.field(k.to_s, f, v)
        rescue ValidationError => e
          @problems << "combat_policy: #{e.message}"
        end
        MERGED_POLICY.each do |k|
          base = DEFAULT_POLICY[k]
          out[k] = deep_merge(base, out[k] || {}) if base.is_a?(Hash)
        end
        check_policy_numbers(out)
        Gear.deep_freeze(out)
      end

      def deep_merge(a, b)
        a.merge(b) { |_, x, y| x.is_a?(Hash) && y.is_a?(Hash) ? deep_merge(x, y) : y }
      end

      # Every number of the policy must be finite and of sane size.
      def check_policy_numbers(h, path = "combat_policy")
        case h
        when Hash then h.each { |k, v| check_policy_numbers(v, "#{path}.#{k}") }
        when Array then h.each_with_index { |v, i| check_policy_numbers(v, "#{path}[#{i}]") }
        when Numeric
          @problems << "#{path}: not a finite number" unless h.to_f.finite?
          @problems << "#{path}: out of range" if h.to_f.abs > 1e9
        end
      end

      # -- per-kind checks ----------------------------------------------------------

      def check_anatomy(_id, data)
        parts = data["parts"] || {}
        raise ValidationError, "needs parts" if parts.empty?

        parts.each do |pid, p|
          Gear.id!(pid, "part")
          raise ValidationError, "parts.#{pid} must be an object" unless p.is_a?(Hash)

          bad = p.keys - PART_KEYS
          raise ValidationError, "parts.#{pid}: unknown fields #{bad.join(', ')}" unless bad.empty?
          raise ValidationError, "parts.#{pid}.weight must be positive" unless Gear.number(p["weight"] || 1, "weight").positive?

          Array(p["covers"]).each { |c| Gear.id!(c, "parts.#{pid}.covers") }
        end
      end

      def check_action(_id, data)
        Array(data["damage"]).each_with_index { |c, i| component!(c, "damage[#{i}]") }
        (data["costs"] || {}).each do |r, n|
          Gear.id!(r, "costs resource")
          raise ValidationError, "costs.#{r} cannot be negative" if Gear.number(n, "costs.#{r}").negative?
        end
        if (r = data["range"])
          bad = r.keys - RANGE_KEYS
          raise ValidationError, "range: unknown fields #{bad.join(', ')}" unless bad.empty?

          r.each { |k, v| raise ValidationError, "range.#{k} cannot be negative" if Gear.number(v, "range.#{k}").negative? }
        end
        %w[accuracy power stats].each { |k| weights!(data[k], k) if data[k] }
        raise ValidationError, "a defense action names its defense" if data["kind"] == "defense" && !data["defense"]
      end

      def component!(c, what)
        raise ValidationError, "#{what} must be an object" unless c.is_a?(Hash)

        bad = c.keys - COMPONENT_KEYS
        raise ValidationError, "#{what}: unknown fields #{bad.join(', ')}" unless bad.empty?
        raise ValidationError, "#{what}.type is required" unless c["type"]

        Gear.id!(c["type"], "#{what}.type")
        b = c["base"]
        if b.is_a?(Array)
          raise ValidationError, "#{what}.base must be [min, max]" unless b.size == 2
          lo, hi = b.map { |x| Gear.number(x, "#{what}.base") }
          raise ValidationError, "#{what}.base: min above max or negative" if lo.negative? || lo > hi
        elsif b
          raise ValidationError, "#{what}.base cannot be negative" if Gear.number(b, "#{what}.base").negative?
        end
        weights!(c["stat"], "#{what}.stat") if c["stat"]
      end

      def weights!(h, what)
        raise ValidationError, "#{what} must be an object of weights" unless h.is_a?(Hash)

        h.each { |k, v| Gear.id!(k, what) && Gear.number(v, "#{what}.#{k}") }
      end

      def check_state(id, data)
        Array(data["excludes"]).each { |s| raise ValidationError, "excludes itself" if s == id }
        Gear.check_mods!(data["mods"] || [], "mods")
      end

      def check_injury(_id, data)
        Gear.check_mods!(data["mods"] || [], "mods")
        raise ValidationError, "state: unknown combat_state #{data['state']}" if data["state"] && !@defs[:state].key?(data["state"])
        if (w = data["worsens"])
          raise ValidationError, "worsens needs into and seconds" unless w["into"] && w["seconds"]
        end
      end

      def check_death(_id, data)
        Gear.check_mods!(data["mods"] || [], "mods")
      end

      def check_projectile(_id, data)
        t = data["tracking"] || {}
        t.each { |k, v| raise ValidationError, "tracking.#{k} cannot be negative" if Gear.number(v, "tracking.#{k}").negative? }
      end

      def check_scenario(_id, data)
        raise ValidationError, "needs at least two sides" if Array(data["sides"]).size < 2
      end
    end
  end
end
