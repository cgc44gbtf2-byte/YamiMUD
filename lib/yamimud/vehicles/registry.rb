# frozen_string_literal: true

module YamiMUD
  module Vehicles
    # The merged, validated mount and vehicle definitions in force: content
    # packs' declarations (define / configure / remove, in
    # game.content_packs order), then builders' global records on top
    # (enabled: false removes). Immutable and versioned; invalid definitions
    # are left out and reported in #problems.
    class Registry
      @versions = 0
      class << self
        def next_version = (@versions += 1)
        def build(ops, records = {}, hooks: {}) = new(ops, records, hooks)
        def empty = new([], {}, {})
      end

      ORDER = %i[scale category mode movement role interior sensor sensors control state damage power blueprint behavior
                 autonomy].freeze
      MODE_KEYS = %w[time cost accel max].freeze
      ROOM_KEYS = %w[name description attrs exits flags doors].freeze
      EFFECT_KEYS = %w[below state disable mobility leak heat mods message sensors weapons].freeze
      STAGE_KEYS = %w[name seconds materials recipe station components].freeze

      attr_reader :version, :problems, :overridden, :hooks, :policy

      def initialize(ops, records, hooks)
        @problems = []
        @overridden = {}
        raw = KINDS.keys.to_h { |k| [k, {}] }
        policy = {}
        @origins = {} # kind => {id => the pack that defined it}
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
        @scales = @defs[:scale].values.sort_by { |s| [s["rank"].to_i, s.id] }.freeze
        freeze
      end

      def empty? = @empty
      def all(kind) = @defs.fetch(kind)
      def get(kind, id) = id && @defs.fetch(kind)[id.to_s]
      def ids(kind) = @defs.fetch(kind).keys
      def scales = @scales

      KINDS.each_key do |kind|
        next if kind == :policy

        define_method(kind) { |id| @defs[kind][id.to_s] if id }
      end

      # Content::Names: exact ids, namespaced ids (pack:id),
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
            @problems << "vehicle_policy: unknown field #{k}"
            next
          end
          out[k.to_s] = Gear.field(k.to_s, f, v)
        rescue ValidationError => e
          @problems << "vehicle_policy: #{e.message}"
        end
        MERGED_POLICY.each do |k|
          base = DEFAULT_POLICY[k]
          out[k] = base.merge(out[k] || {}) { |_, x, y| x.is_a?(Hash) && y.is_a?(Hash) ? x.merge(y) : y } if base.is_a?(Hash)
        end
        check_numbers(out)
        Gear.deep_freeze(out)
      end

      def check_numbers(h, path = "vehicle_policy")
        case h
        when Hash then h.each { |k, v| check_numbers(v, "#{path}.#{k}") }
        when Array then h.each_with_index { |v, i| check_numbers(v, "#{path}[#{i}]") }
        when Numeric
          @problems << "#{path}: not a finite number" unless h.to_f.finite?
          @problems << "#{path}: out of range" if h.to_f.abs > 1e9
        end
      end

      def weights!(h, what)
        raise ValidationError, "#{what} must be an object of weights" unless h.is_a?(Hash)

        h.each do |k, v|
          stat = k.to_s.delete_prefix("controller.").delete_prefix("combatant.")
          Gear.id!(stat, what)
          Gear.number(v, "#{what}.#{k}")
        end
      end

      def nonneg!(v, what)
        n = Gear.number(v, what)
        raise ValidationError, "#{what} cannot be negative" if n.negative?

        n
      end

      # -- per-kind checks ----------------------------------------------------------

      def check_mode(_id, data)
        Array(data["requires"]).each do |c|
          raise ValidationError, "requires: '#{c}' is not a condition (time:night, weather:!storm, light:>=30, ...)" unless Exit::CONDITION.match?(c.to_s)
        end
      end

      def check_movement(_id, data)
        modes = data["modes"] || {}
        raise ValidationError, "needs at least one movement mode" if modes.empty?

        modes.each do |m, spec|
          raise ValidationError, "modes: unknown movement_mode #{m}" unless @defs[:mode].key?(m)
          raise ValidationError, "modes.#{m} must be an object" unless spec.is_a?(Hash)

          bad = spec.keys - MODE_KEYS
          raise ValidationError, "modes.#{m}: unknown fields #{bad.join(', ')} (fields: #{MODE_KEYS.join(', ')})" unless bad.empty?

          t = nonneg!(spec["time"] || 3, "modes.#{m}.time")
          raise ValidationError, "modes.#{m}.time must be positive" unless t.positive?

          (spec["cost"] || {}).each { |r, n| Gear.id!(r, "modes.#{m}.cost") && nonneg!(n, "modes.#{m}.cost.#{r}") }
          a = spec["accel"]
          raise ValidationError, "modes.#{m}.accel is 0-1 (share of full speed gained per room)" if a && !Gear.number(a, "accel").between?(0, 1)
        end
        raise ValidationError, "default #{data['default']} is not one of its modes" if data["default"] && !modes.key?(data["default"])

        (data["stats"] || {}).each { |k, w| weights!({ k => w }, "stats") }
      end

      def check_role(_id, data)
        bad = Array(data["capabilities"]) - CAPABILITIES
        raise ValidationError, "capabilities: unknown #{bad.join(', ')} (known: #{CAPABILITIES.join(', ')})" unless bad.empty?

        Vehicles.check_requirements!(data["requires"], "requires") if data["requires"]
      end

      def check_interior(_id, data)
        rooms = data["rooms"] || {}
        raise ValidationError, "needs rooms" if rooms.empty?
        raise ValidationError, "at most 64 rooms" if rooms.size > 64

        rooms.each do |key, r|
          Gear.id!(key, "rooms")
          raise ValidationError, "rooms.#{key} must be an object" unless r.is_a?(Hash)

          bad = r.keys - ROOM_KEYS
          raise ValidationError, "rooms.#{key}: unknown fields #{bad.join(', ')}" unless bad.empty?

          Attributes.check_hash(r["attrs"] || {})
          (r["exits"] || {}).each do |dir, to|
            raise ValidationError, "rooms.#{key}.exits: #{dir} is not an exit name" unless Directions.valid_name?(dir)
            raise ValidationError, "rooms.#{key}.exits.#{dir}: no room #{to}" unless rooms.key?(to.to_s)
          end
          (r["doors"] || {}).each do |dir, spec|
            raise ValidationError, "rooms.#{key}.doors: no way #{dir}" unless (r["exits"] || {}).key?(dir)
            raise ValidationError, "rooms.#{key}.doors.#{dir} must be an object (name, closed)" unless spec.is_a?(Hash) && (spec.keys - %w[name closed]).empty?
          end
        end
        hatch = data["hatch"] || rooms.keys.first
        raise ValidationError, "hatch: no room #{hatch}" unless rooms.key?(hatch)

        (data["stations"] || {}).each do |pos, key|
          Gear.id!(pos, "stations")
          raise ValidationError, "stations.#{pos}: no room #{key}" unless rooms.key?(key.to_s)
        end
        (data["bays"] || {}).each do |key, b|
          raise ValidationError, "bays: no room #{key}" unless rooms.key?(key.to_s)
          raise ValidationError, "bays.#{key} must be an object (capacity, max_scale)" unless b.is_a?(Hash)

          c = b["capacity"]
          raise ValidationError, "bays.#{key}.capacity is 1-1000" unless c.is_a?(Integer) && c.between?(1, 1000)
          raise ValidationError, "bays.#{key}.max_scale: unknown vehicle_scale #{b['max_scale']}" if b["max_scale"] && !@defs[:scale].key?(b["max_scale"].to_s)
        end
      end

      def check_sensors(_id, data)
        (data["sensors"] || {}).each do |t, spec|
          raise ValidationError, "sensors: unknown sensor_type #{t}" unless @defs[:sensor].key?(t)
          raise ValidationError, "sensors.#{t} must be an object (range, acquisition)" unless spec.is_a?(Hash)

          spec.each { |k, v| nonneg!(v, "sensors.#{t}.#{k}") }
        end
      end

      def check_control(_id, data)
        (data["stats"] || {}).each { |stat, w| Gear.id!(stat, "stats") && weights!(w, "stats.#{stat}") }
        weights!(data["movement"], "movement") if data["movement"]
        (data["requires"] || {}).each do |cap, list|
          raise ValidationError, "requires: #{cap} is not a capability" unless CAPABILITIES.include?(cap)

          Vehicles.check_requirements!(list, "requires.#{cap}")
        end
        (data["cooperation"] || {}).each { |k, w| weights!({ k => w }, "cooperation") unless k == "base" }
        Vehicles.check_mounted!(data)
      end

      def check_state(id, data)
        raise ValidationError, "excludes itself" if Array(data["excludes"]).include?(id)

        Gear.check_mods!(data["mods"] || [], "mods")
        (data["drain"] || {}).each { |r, n| Gear.id!(r, "drain") && Gear.number(n, "drain.#{r}") }
        bad = Array(data["restricts"]) - CAPABILITIES - %w[all move attack power]
        raise ValidationError, "restricts: unknown #{bad.join(', ')}" unless bad.empty?
      end

      def check_damage(_id, data)
        (data["parts"] || {}).each do |part, spec|
          Gear.id!(part, "parts")
          effects = spec.is_a?(Hash) ? Array(spec["effects"]) : nil
          raise ValidationError, "parts.#{part} must be {effects: [...]}" unless effects

          effects.each_with_index do |e, i|
            raise ValidationError, "parts.#{part}.effects[#{i}] must be an object" unless e.is_a?(Hash)

            bad = e.keys - EFFECT_KEYS
            raise ValidationError, "parts.#{part}.effects[#{i}]: unknown fields #{bad.join(', ')}" unless bad.empty?

            b = Gear.number(e["below"] || 50, "below")
            raise ValidationError, "parts.#{part}.effects[#{i}].below is 0-100 (% condition)" unless b.between?(0, 100)
            raise ValidationError, "parts.#{part}.effects[#{i}].state: unknown vehicle_state #{e['state']}" if e["state"] && !@defs[:state].key?(e["state"].to_s)

            m = e["mobility"] && Gear.number(e["mobility"], "mobility")
            raise ValidationError, "parts.#{part}.effects[#{i}].mobility is 0-1 (share kept)" if m && !m.between?(0, 1)

            (e["leak"] || {}).each { |r, n| Gear.id!(r, "leak") && nonneg!(n, "leak.#{r}") }
            Gear.check_mods!(e["mods"], "mods") if e["mods"]
          end
        end
        (data["occupants"] || {}).each do |k, v|
          next if %w[resource cockpit_parts].include?(k)

          n = Gear.number(v, "occupants.#{k}")
          raise ValidationError, "occupants.#{k} is 0-1" unless n.between?(0, 1) || k == "impact_at"
        end
      end

      def check_power(_id, data)
        bad = Array(data["channels"]) - POWER_CHANNELS
        raise ValidationError, "channels: unknown #{bad.join(', ')} (known: #{POWER_CHANNELS.join(', ')})" unless bad.empty?

        total = 0.0
        (data["default"] || {}).each do |c, n|
          raise ValidationError, "default: #{c} is not one of its channels" unless Array(data["channels"]).include?(c)

          total += nonneg!(n, "default.#{c}")
        end
        raise ValidationError, "default allocation adds up to #{total.round}% (at most 100)" if total > 100.0001
      end

      def check_blueprint(_id, data)
        (data["components"] || {}).each do |slot, ref|
          Gear.id!(slot.to_s.split(".").first, "components")
          raise ValidationError, "components.#{slot} must be an item prototype id" unless YamiMUD::ID.ref?(ref.to_s)
        end
        stages = Array(data["stages"])
        raise ValidationError, "at most 20 stages" if stages.size > 20

        stages.each_with_index do |st, i|
          raise ValidationError, "stages[#{i}] must be an object" unless st.is_a?(Hash)

          bad = st.keys - STAGE_KEYS
          raise ValidationError, "stages[#{i}]: unknown fields #{bad.join(', ')}" unless bad.empty?

          s = nonneg!(st["seconds"] || 0, "stages[#{i}].seconds")
          raise ValidationError, "stages[#{i}].seconds is at most a week" if s > 604_800

          (st["materials"] || {}).each do |ref, n|
            raise ValidationError, "stages[#{i}].materials: #{ref} is not an item prototype id" unless YamiMUD::ID.ref?(ref.to_s)
            raise ValidationError, "stages[#{i}].materials.#{ref} is 1-10000" unless n.is_a?(Integer) && n.between?(1, 10_000)
          end
        end
        Vehicles.check_requirements!(data["requires"], "requires") if data["requires"]
      end

      def check_behavior(_id, data)
        %w[trust loyalty fear training].each do |k|
          (data[k] || {}).each { |kk, v| Gear.number(v, "#{k}.#{kk}") }
        end
      end

      def check_autonomy(_id, data)
        bad = Array(data["modes"]) - MODES
        raise ValidationError, "modes: unknown #{bad.join(', ')} (known: #{MODES.join(', ')})" unless bad.empty?

        bad = Array(data["orders"]) - ORDERS
        raise ValidationError, "orders: unknown #{bad.join(', ')} (known: #{ORDERS.join(', ')})" unless bad.empty?
      end
    end
  end
end
