# frozen_string_literal: true

module YamiMUD
  module Companions
    # The companion definitions in force: content packs' declarations in
    # load order, then builders' global records (which add, change or
    # disable). Templates are resolved through their inheritance. Immutable;
    # every build has a version caches compare against. Invalid definitions
    # are left out and reported in #problems.
    class Registry
      @versions = 0
      class << self
        def next_version = (@versions += 1)
        def build(ops, records = {}, hooks: {}) = new(ops, records, hooks)
        def empty = new([], {}, {})
      end

      ORDER = %i[recovery care growth personality bond ability category storage rebirth template evolution fusion breeding summon sync
                 acquisition].freeze
      MOD_OPS = %w[add percent mult set].freeze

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
            policy.merge!(attrs)
            next
          end
          apply_op(raw[kind], kind, verb, id, attrs, pack)
        end
        (records || {}).each do |type, recs|
          kind = KIND_BY_RECORD[type] or next
          next unless recs.is_a?(Hash)

          if kind == :policy
            policy.merge!((recs["default"] || {}).except("notes"))
            next
          end
          recs.each { |id, data| apply_record(raw[kind], kind, id.to_s, data) }
        end
        @defs = {}
        ORDER.each do |kind|
          raw[kind] = resolve_templates(raw[kind]) if kind == :template
          @defs[kind] = build_all(raw[kind], kind)
        end
        @policy = DEFAULT_POLICY.merge(policy).freeze
        @hooks = hooks.freeze
        @version = self.class.next_version
        @empty = @defs.except(:policy).values.all?(&:empty?)
        freeze
      end

      def empty? = @empty
      def all(kind) = @defs.fetch(kind)
      def ids(kind) = @defs.fetch(kind).keys

      KINDS.each_key do |kind|
        next if kind == :policy

        define_method(kind) { |id| id && @defs[kind][id.to_s] }
      end

      # (1.0.11) Content::Names: exact ids, namespaced ids (pack:id),
      # names; across packs the current context's, else Ambiguous.
      def find(kind, word)
        Content::Names.pick(@defs.fetch(kind), word, origins: origins_of(kind), what: kind.to_s)
      end

      def origin(kind, id) = origins_of(kind)[id.to_s]
      def origins_of(kind) = (@origins ||= {})[kind] || {}
      # Every kind with its definitions and their packs (content validation).
      def named_kinds = @defs.keys.to_h { |k| [k, [@defs.fetch(k), origins_of(k)]] }

      # Evolutions open to a template (branching: several).
      def evolutions_from(template_id) = @defs[:evolution].values.select { |d| Array(d["from"]).include?(template_id.to_s) }

      def to_h
        { "version" => @version, "policy" => @policy, "problems" => @problems, "overridden" => @overridden }
          .merge(ORDER.to_h { |k| [KINDS[k][:record], @defs[k].values.map(&:to_h)] })
      end

      # Shape checks shared with Studio record validation.
      def self.check_shape!(kind, d)
        check_costs!(d["costs"], "costs") if d["costs"]
        case kind
        when :template
          (d["stats"] || {}).each { |s, v| check_range!(v, "stats.#{s}") }
          if (lv = d["levels"])
            raise ValidationError, "levels: an object {curve, max}" unless lv.is_a?(Hash)

            Gear::Formula.check!(lv["curve"], "levels.curve") if lv["curve"]
          end
        when :growth
          %w[per_level training cap affinity].each do |k|
            (d[k] || {}).each { |s, v| k == "per_level" ? check_range!(v, "#{k}.#{s}") : Gear.number(v, "#{k}.#{s}") }
          end
          if (dm = d["diminish"])
            raise ValidationError, "diminish: {above, factor}" unless dm.is_a?(Hash) && dm["above"] && dm["factor"]
          end
        when :bond
          (d["milestones"] || {}).each do |k, m|
            Gear.number(k, "milestones key")
            raise ValidationError, "milestones.#{k}: an object {name, unlocks}" unless m.is_a?(Hash)
          end
          %w[gains losses].each { |k| (d[k] || {}).each { |e, n| Gear.id!(e, k) && Gear.number(n, "#{k}.#{e}") } }
        when :ability
          check_mods!(d["mods"], "mods")
          raise ValidationError, "an active or cooperative ability needs an action" if %w[active cooperative].include?(d["kind"] || "active") && !d["action"]
        when :sync
          check_mods!(d["owner_mods"], "owner_mods")
          check_mods!(d["companion_mods"], "companion_mods")
        when :evolution, :rebirth, :fusion
          (d["mods"] || {}).each { |s, n| Gear.number(n, "mods.#{s}") }
        when :summon
          if (u = d["upkeep"])
            raise ValidationError, "upkeep: {resource, amount, every}" unless u.is_a?(Hash) && u["resource"] && u["amount"]
          end
        when :acquisition
          if (t = d["trust"])
            raise ValidationError, "trust: {gain, needed}" unless t.is_a?(Hash) && t["needed"]
          end
        when :storage
          (d["fee"] || {}).each { |c, n| Gear.id!(c, "fee") && Gear.number(n, "fee.#{c}") }
        end
        d
      end

      def self.check_range!(v, what)
        if v.is_a?(Array)
          raise ValidationError, "#{what}: [min, max]" unless v.size == 2
          lo, hi = v.map { |x| Gear.number(x, what) }
          raise ValidationError, "#{what}: min above max" if lo > hi
        else
          Gear.number(v, what)
        end
      end

      def self.check_costs!(c, what)
        raise ValidationError, "#{what}: an object {money, items, resources}" unless c.is_a?(Hash)

        bad = c.keys - %w[money items resources]
        raise ValidationError, "#{what}: unknown fields #{bad.join(', ')}" unless bad.empty?

        (c["money"] || {}).each { |cur, n| Gear.id!(cur, "#{what}.money") && Gear.number(n, "#{what}.money.#{cur}").positive? || raise(ValidationError, "#{what}.money: positive amounts") }
        Array(c["items"]).each do |i|
          raise ValidationError, "#{what}.items: [{proto, qty}]" unless i.is_a?(Hash) && i["proto"]

          Gear.field("#{what}.items.proto", { type: :ref }, i["proto"])
        end
        (c["resources"] || {}).each { |r, n| Gear.id!(r, "#{what}.resources") && Gear.number(n, "#{what}.resources.#{r}") }
      end

      def self.check_mods!(list, what)
        Array(list).each_with_index do |m, i|
          raise ValidationError, "#{what}[#{i}]: {stat|resource, op, value}" unless m.is_a?(Hash) && (m["stat"] || m["resource"]) && m.key?("value")
          raise ValidationError, "#{what}[#{i}].op: #{MOD_OPS.join(', ')}" if m["op"] && !MOD_OPS.include?(m["op"].to_s)

          Gear.number(m["value"], "#{what}[#{i}].value")
        end
      end

      private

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

      # Templates with their ancestry merged (stats, props and appearance
      # merged key by key; everything else the child's when it has it).
      def resolve_templates(table)
        out = {}
        resolve = lambda do |id, seen|
          return out[id] if out.key?(id)

          t = table[id] or return nil
          if (parent = t["inherits"])
            if seen.include?(parent.to_s)
              @problems << "companion_template #{id}: inherits in a loop (#{(seen + [parent]).join(' -> ')})"
              return nil
            end
            base = resolve.(parent.to_s, seen + [id])
            unless base
              @problems << "companion_template #{id}: inherits unknown companion_template #{parent}"
              return nil
            end
            merged = base.except("origin").merge(t)
            %w[stats props appearance levels].each do |k|
              merged[k] = (base[k] || {}).merge(t[k] || {}) if base[k].is_a?(Hash) && (t[k].nil? || t[k].is_a?(Hash))
            end
            out[id] = merged
          else
            out[id] = t
          end
        end
        table.each_key { |id| resolve.(id, []) }
        out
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
            val = Companions.field(k, f, v)
            data[k] = val unless val.nil?
          end
          check_refs(kind, data)
          self.class.check_shape!(kind, data)
          send(:"check_#{kind}", id, data) if respond_to?(:"check_#{kind}", true)
          out[id] = Gear::Def.new(kind, id, data, attrs["origin"])
        rescue ValidationError => e
          @problems << "#{KINDS[kind][:record]} #{id}: #{e.message}"
        end
        out.sort_by { |id, d| [d["order"] || 0, id] }.to_h.freeze
      end

      def check_refs(kind, data)
        KINDS[kind][:fields].each do |k, f|
          next unless f[:ref] && data[k]
          next if f[:ref] == kind && kind != :template

          Array(data[k]).each do |r|
            next if kind == :template && k == "inherits" # (resolved already)
            raise ValidationError, "#{k}: unknown #{KINDS[f[:ref]][:record]} #{r}" unless (@defs[f[:ref]] || {}).key?(r)
          end
        end
      end

      def check_template(_id, d)
        raise ValidationError, "needs a category" unless d["category"]
        raise ValidationError, "starting abilities must be among its abilities" unless (Array(d["starting"]) - Array(d["abilities"])).empty?
        raise ValidationError, "behavior #{d['behavior']} isn't among its modes" if d["behavior"] && d["modes"] && !d["modes"].include?(d["behavior"])
      end

      def check_evolution(id, d)
        raise ValidationError, "needs from and to" unless d["from"] && d["to"]
        raise ValidationError, "evolves into one of its own sources" if d["from"].include?(d["to"])

        _ = id
      end

      def check_fusion(_id, d)
        if (d["kind"] || "fusion") == "fusion"
          raise ValidationError, "fusion needs sources (the templates that may be fused) and a result" unless Array(d["sources"]).any? && d["result"]
        else
          raise ValidationError, "augmentation needs an item" unless d["item"]
        end
      end

      def check_breeding(_id, d)
        raise ValidationError, "needs templates (at least one)" unless Array(d["templates"]).any?
        raise ValidationError, "needs a result or a single template" unless d["result"] || Array(d["templates"]).size == 1
      end

      def check_summon(_id, d)
        raise ValidationError, "needs a template" unless d["template"]
        raise ValidationError, "a summon needs a duration or upkeep (or persistent: true)" unless d["duration"] || d["upkeep"] || d["persistent"]
      end
    end
  end
end
