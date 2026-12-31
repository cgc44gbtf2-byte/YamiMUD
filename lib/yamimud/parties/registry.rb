# frozen_string_literal: true

module YamiMUD
  module Parties
    # The party definitions in force: content packs' declarations in load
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

      ORDER = %i[role reward].freeze
      HOOK_KINDS = %i[distributions formulas loot_rules requirements comm_rules].freeze
      NESTED = %w[comm permissions rewards loot instances].freeze
      PROXIMITY = %w[room rooms area universe any].freeze
      RANGES = %w[room area universe any].freeze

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
            merge_policy!(policy, attrs)
            next
          end
          apply_op(raw[kind], kind, verb, id, attrs, pack)
        end
        (records || {}).each do |type, recs|
          kind = KIND_BY_RECORD[type] or next
          next unless recs.is_a?(Hash)

          if kind == :policy
            merge_policy!(policy, (recs["default"] || {}).except("notes"))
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

      # Nothing declared at all (no pack or record mentions parties).
      def empty? = @empty
      def all(kind) = @defs.fetch(kind)
      def ids(kind) = @defs.fetch(kind).keys
      def role(id) = id && @defs[:role][id.to_s]
      def reward(id) = id && @defs[:reward][id.to_s]

      # (1.0.11) Content::Names: exact ids, namespaced ids (pack:id),
      # names; across packs the current context's, else Ambiguous.
      def find(kind, word)
        Content::Names.pick(@defs.fetch(kind), word, origins: origins_of(kind), what: kind.to_s, also: ->(d, w) { d["abbrev"].to_s.downcase == w }, loose: ->(d, w) { d.name.downcase.include?(w) })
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
        when :reward
          if %w[currency stat resource reputation].include?(d["kind"]) && d["target"].to_s.empty?
            raise ValidationError, "a #{d['kind']} reward needs a target (which #{d['kind']})"
          end
          raise ValidationError, "a custom reward needs a rule (party_formula)" if d["kind"] == "custom" && d["rule"].to_s.empty?
        when :policy
          check_policy!(d)
        end
      end

      def self.check_policy!(d)
        if (c = d["comm"]).is_a?(Hash)
          raise ValidationError, "comm.range: one of #{RANGES.join(', ')}" if c["range"] && !RANGES.include?(c["range"].to_s)
          raise ValidationError, "comm.instances: same or any" if c["instances"] && !%w[same any].include?(c["instances"].to_s)
          raise ValidationError, "comm.block_flags must be a list" if c["block_flags"] && !c["block_flags"].is_a?(Array)
        end
        (d["permissions"] || {}).each do |k, v|
          raise ValidationError, "permissions: unknown permission #{k} (#{PERMISSIONS.join(', ')})" unless PERMISSIONS.include?(k.to_s)
          raise ValidationError, "permissions.#{k}: one of #{POSITIONS.join(', ')}" unless POSITIONS.include?(v.to_s)
        end
        if (r = d["rewards"]).is_a?(Hash)
          raise ValidationError, "rewards.method: one of #{REWARD_METHODS.join(', ')}" if r["method"] && !REWARD_METHODS.include?(r["method"].to_s)
          bad = Array(r["methods"]).map(&:to_s) - REWARD_METHODS
          raise ValidationError, "rewards.methods: unknown #{bad.join(', ')}" unless bad.empty?
          raise ValidationError, "rewards.proximity: one of #{PROXIMITY.join(', ')}" if r["proximity"] && !PROXIMITY.include?(r["proximity"].to_s)
          raise ValidationError, "rewards.fallen must be true or false" if r.key?("fallen") && ![true, false].include?(r["fallen"])

          %w[base min_contribution level_penalty heal_cap].each do |k|
            raise ValidationError, "rewards.#{k} must be a number from 0 to 1000" if r.key?(k) && !(r[k].is_a?(Numeric) && r[k].between?(0, 1000))
          end
        end
        if (l = d["loot"]).is_a?(Hash)
          raise ValidationError, "loot.method: one of #{LOOT_METHODS.join(', ')}" if l["method"] && !LOOT_METHODS.include?(l["method"].to_s)
          bad = Array(l["methods"]).map(&:to_s) - LOOT_METHODS
          raise ValidationError, "loot.methods: unknown #{bad.join(', ')}" unless bad.empty?
          %w[lock_seconds roll_seconds].each do |k|
            raise ValidationError, "loot.#{k} must be 0 to 86400 seconds" if l.key?(k) && !(l[k].is_a?(Numeric) && l[k].between?(0, 86_400))
          end
        end
        return unless (i = d["instances"]).is_a?(Hash) && i["replacement"]
        return if %w[leader assistant never].include?(i["replacement"].to_s)

        raise ValidationError, "instances.replacement: leader, assistant or never"
      end

      private

      def merge_policy!(into, attrs)
        attrs.each do |k, v|
          into[k] = NESTED.include?(k) && v.is_a?(Hash) && into[k].is_a?(Hash) ? into[k].merge(v) : v
        end
      end

      # Defaults, then what packs and records set, field by field: a bad
      # setting is reported and its default kept (the party system keeps
      # working while a builder fixes it).
      def build_policy(given)
        out = Gear.deep_copy(DEFAULT_POLICY)
        spec = KINDS[:policy][:fields]
        given.each do |k, v|
          f = spec[k]
          unless f
            @problems << "party_policy: unknown setting #{k}"
            next
          end
          val = Parties.field(k, f, v)
          val = DEFAULT_POLICY[k].merge(val.transform_keys(&:to_s)) if NESTED.include?(k) && val.is_a?(Hash) && DEFAULT_POLICY[k].is_a?(Hash)
          self.class.check_policy!(k => val)
          out[k] = val
        rescue ValidationError => e
          @problems << "party_policy #{k}: #{e.message}"
        end
        check_policy_refs(out)
        out
      end

      def check_policy_refs(pol)
        r = pol["rewards"]
        if r["rule"] && !@hooks[:distributions].key?(r["rule"].to_s)
          @problems << "party_policy rewards.rule: no party_distribution #{r['rule']}"
          r["rule"] = nil
        end
        l = pol["loot"]
        if l["rule"] && !@hooks[:loot_rules].key?(l["rule"].to_s)
          @problems << "party_policy loot.rule: no party_loot_rule #{l['rule']}"
          l["rule"] = nil
        end
        bad = Array(pol.dig("comm", "rules")).map(&:to_s).reject { |x| @hooks[:comm_rules].key?(x) }
        @problems << "party_policy comm.rules: no party_comm_rule #{bad.join(', ')}" unless bad.empty?
        r["method"] = "weighted" if r["method"] == "custom" && r["rule"].nil?
        l["method"] = "free_for_all" if l["method"] == "custom" && l["rule"].nil?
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
            val = Parties.field(k, f, v)
            data[k] = val unless val.nil?
          end
          self.class.check_shape!(kind, data)
          if kind == :reward && data["rule"] && !@hooks[:formulas].key?(data["rule"])
            raise ValidationError, "rule: no party_formula #{data['rule']}"
          end
          if kind == :role && data["color"] && !data["color"].match?(/\A\{[a-z]+\}\z/)
            raise ValidationError, "color: a colour tag such as {cyan}"
          end
          out[id] = Gear::Def.new(kind, id, data, attrs["origin"])
        rescue ValidationError => e
          @problems << "#{KINDS[kind][:record]} #{id}: #{e.message}"
        end
        out.sort_by { |id, d| [d["order"] || 0, id] }.to_h.freeze
      end
    end
  end
end
