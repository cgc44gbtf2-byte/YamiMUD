# frozen_string_literal: true

module YamiMUD
  module Warfare
    # One definition (a faction type, a war rule, an objective...).
    class Def
      attr_reader :id, :kind, :data

      def initialize(kind, id, data)
        @kind = kind
        @id = id
        @data = data.freeze
        freeze
      end

      def [](k) = @data[k.to_s]
      def dig(k, *rest) = rest.empty? ? @data[k.to_s] : @data[k.to_s]&.dig(*rest.map(&:to_s))
      def fetch(k, default = nil) = @data.fetch(k.to_s, default)
      def name = (@data["name"] || @id.tr('_', ' ').capitalize).to_s
      def to_h = { "id" => @id }.merge(@data)
    end

    # The warfare definitions in force: content packs' declarations in load
    # order, then builders' global records (which add, change or disable).
    # Immutable; every build has a version. Invalid definitions are left
    # out and reported in #problems.
    class Registry
      @versions = 0
      class << self
        def next_version = (@versions += 1)
        def build(ops, records = {}, hooks: {}) = new(ops, records, hooks)
        def empty = new([], {}, {})
      end

      ORDER = %i[state faction_type faction rule objective reward supply relation].freeze
      # Trusted pack code (builders never run code):
      #   capture_formulas      (objective, context, api) -> progress per second (or nil for the default)
      #   contribution_formulas (kind, amount, context, api) -> points
      #   victory_conditions    (war, api) -> side id that has won, :draw, or nil
      #   protections           (attacker, defender, what, api) -> nil or "why not"
      #   conditions            (character, faction, what, api) -> true, false or "why not" (recruitment, creation)
      #   supply_rules          (faction, objective, need, api) -> need (changed) or false to waive it
      #   structures            (objective, event, data, api) -> extension point for player construction
      #   participants          (character, what, api) -> nil or "why not" (1.0.26: who counts at objectives)
      #   tactics               (npc, unit, api) -> a room to move to, :retreat, :hold or nil
      HOOK_KINDS = %i[capture_formulas contribution_formulas victory_conditions protections conditions supply_rules structures
                      participants tactics].freeze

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
          apply(raw[kind], kind, verb, id, attrs, pack)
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
          recs.each do |id, data|
            next unless data.is_a?(Hash)

            @declared = true
            if data["enabled"] == false
              raw[kind].delete(id.to_s)
            else
              @overridden["#{type}:#{id}"] = true if raw[kind].key?(id.to_s)
              raw[kind][id.to_s] = (raw[kind][id.to_s] || {}).merge(data.except("enabled", "notes"))
            end
          end
        end
        @hooks = HOOK_KINDS.to_h { |k| [k, (hooks[k] || {}).freeze] }.freeze
        @policy = build_policy(policy).freeze
        @defs = {}
        ORDER.each { |kind| @defs[kind] = build_all(raw[kind], kind) }
        merge_builtin_states!
        check_refs!
        @version = self.class.next_version
        @empty = !@declared
        freeze
      end

      def empty? = @empty
      def all(kind) = @defs.fetch(kind)
      def ids(kind) = @defs.fetch(kind).keys
      def get(kind, id) = id && @defs.fetch(kind)[id.to_s]
      def state(id) = get(:state, id)
      def rule(id) = get(:rule, id)
      def objective(id) = get(:objective, id)
      def faction_type(id) = get(:faction_type, id)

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
          .merge(KINDS.except(:policy).to_h { |k, v| [v[:record], @defs[k].values.map(&:to_h)] })
      end

      # -- shape checks (shared with Studio record validation) ----------------------------------

      def self.check_shape!(kind, d)
        case kind
        when :faction_type
          Warfare.money!(d["cost"], "cost") if d["cost"]
          Warfare.ranks!(d["ranks"]) if d["ranks"]
        when :faction
          Warfare.ranks!(d["ranks"]) if d["ranks"]
          Warfare.name!(d["name"]) if d["name"]
        when :state
          raise ValidationError, "relation is allied, neutral or hostile" if d["relation"] && !%w[allied neutral hostile].include?(d["relation"].to_s)
        when :relation
          raise ValidationError, "a relation needs a, b and state" unless d["a"] && d["b"] && d["state"]
          raise ValidationError, "a relation is between two different factions" if d["a"] == d["b"]
        when :rule
          Warfare.check_schedule!(d["schedule"], "schedule") if d.key?("schedule")
          Warfare.check_consequences!(d["consequences"], "consequences") if d["consequences"]
          if (dc = d["declare"])
            Warfare.keys!(dc, %w[cost requires min_members cooldown_hours from max_active treasury], "declare")
            Warfare.money!(dc["cost"], "declare.cost") if dc["cost"]
          end
          Warfare.keys!(d["participation"], %w[min_attackers min_defenders allies max_allies online], "participation") if d["participation"]
          Warfare.keys!(d["victory"], %w[score objectives territories hold_minutes condition], "victory") if d["victory"]
          Warfare.keys!(d["surrender"], %w[allowed after_hours cost], "surrender") if d["surrender"]
          Warfare.keys!(d["pvp"], %w[enabled zone], "pvp") if d["pvp"]
          Warfare.keys!(d["rewards"], %w[winners losers participants contributors top], "rewards") if d["rewards"]
          Warfare.keys!(d["peace"], %w[state hours], "peace") if d["peace"]
          Warfare.keys!(d["capture"], %w[formula presence defenders structures supply influence stability duration], "capture") if d["capture"]
          Warfare.keys!(d["contribution"], %w[weights min_score min_minutes formula], "contribution") if d["contribution"]
        when :objective
          raise ValidationError, "an objective needs a room" unless d["room"]
          bad = Array(d["requires"]).map(&:to_s).reject { |r| REQUIREMENTS.include?(r) || r.start_with?("custom:") }
          raise ValidationError, "requires: #{REQUIREMENTS.join(', ')} or custom:<hook> (not #{bad.join(', ')})" unless bad.empty?
          Warfare.materials!(d["repair"], "repair") if d["repair"]
          if (g = d["garrison"])
            Warfare.keys!(g, %w[proto count respawn_seconds supply amount], "garrison")
            raise ValidationError, "garrison.proto must be a prototype id like area:key" unless YamiMUD::ID.ref?(g["proto"].to_s)
          end
          raise ValidationError, "supplies is {supply: amount}" if d["supplies"] && !d["supplies"].is_a?(Hash)
          raise ValidationError, "exit is a direction out of the objective's room" if d["exit"] && !d["exit"].to_s.match?(/\A[a-z]{1,20}\z/)
        when :reward
          Warfare.check_reward_entries!(d["entries"] || [], "entries")
        when :supply
          raise ValidationError, "items is {prototype: units}" if d["items"] && !d["items"].is_a?(Hash)
          raise ValidationError, "generated is {territory tag or id: units per hour}" if d["generated"] && !d["generated"].is_a?(Hash)
        end
      end

      private

      def apply(raw, kind, verb, id, attrs, pack)
        case verb
        when :define
          @overridden["#{KINDS[kind][:record]}:#{id}"] = pack if raw.key?(id)
          raw[id] = attrs.dup
        when :configure
          if raw.key?(id)
            raw[id] = raw[id].merge(attrs)
          else
            @problems << "#{pack}: configure_#{KINDS[kind][:dsl]} #{id}: nothing to configure"
          end
        when :remove then raw.delete(id)
        end
      end

      def build_policy(given)
        out = Gear.deep_copy(DEFAULT_POLICY)
        spec = KINDS[:policy][:fields]
        given.each do |k, v|
          f = spec[k]
          unless f
            @problems << "war_policy: unknown setting #{k}"
            next
          end
          val = Warfare.field(k, f, v)
          out[k] = %w[protection contribution npc logistics].include?(k) && val.is_a?(Hash) ? deep_merge(out[k], val) : val
        rescue ValidationError => e
          @problems << "war_policy.#{k}: #{e.message}"
        end
        out
      end

      def deep_merge(a, b)
        a.merge(b) { |_, x, y| x.is_a?(Hash) && y.is_a?(Hash) ? deep_merge(x, y) : y }
      end

      def build_all(raw, kind)
        spec = KINDS[kind][:fields]
        raw.each_with_object({}) do |(id, attrs), out|
          data = {}
          attrs.each do |k, v|
            f = spec[k.to_s]
            unless f
              @problems << "#{KINDS[kind][:record]} #{id}: unknown field #{k}"
              next
            end
            data[k.to_s] = v.nil? ? nil : Warfare.field(k.to_s, f, v)
          end
          data = RULE_DEFAULTS.merge(data) { |_, a, b| a.is_a?(Hash) && b.is_a?(Hash) ? a.merge(b) : b } if kind == :rule
          data["ranks"] = Warfare.ranks!(data["ranks"]) if data["ranks"]
          Registry.check_shape!(kind, data)
          out[id.to_s] = Def.new(kind, id.to_s, data.compact)
        rescue ValidationError => e
          @problems << "#{KINDS[kind][:record]} #{id}: #{e.message}"
        end
      end

      # Built-in states are always there; packs and records configure them
      # or add their own.
      def merge_builtin_states!
        given = @defs[:state]
        @defs[:state] = DIPLOMATIC_STATES.each_with_object({}) do |(id, base), out|
          out[id] = Def.new(:state, id, base.merge(given[id]&.data || {}))
        end
        given.each { |id, d| @defs[:state][id] ||= d }
      end

      def check_refs!
        @defs[:faction].each_value do |f|
          @problems << "war_faction #{f.id}: unknown type #{f['type']}" if f["type"] && !@defs[:faction_type].key?(f["type"])
        end
        @defs[:state].each_value do |s|
          @problems << "war_diplomacy_state #{s.id}: after #{s['after']} is not a state" if s["after"] && !@defs[:state].key?(s["after"])
        end
        @defs[:rule].each_value do |r|
          (r["rewards"] || {}).each_value do |rid|
            @problems << "war_rule #{r.id}: unknown reward #{rid}" unless @defs[:reward].key?(rid.to_s)
          end
          Array(r["objectives"]).each { |o| @problems << "war_rule #{r.id}: unknown objective #{o}" unless @defs[:objective].key?(o.to_s) }
          ps = r.dig("peace", "state")
          @problems << "war_rule #{r.id}: peace state #{ps} is not a state" if ps && !@defs[:state].key?(ps.to_s)
        end
        @defs[:relation].each_value do |rel|
          @problems << "war_relation #{rel.id}: unknown state #{rel['state']}" unless @defs[:state].key?(rel["state"].to_s)
          @problems << "war_relation #{rel.id}: a war is declared, not set" if @defs[:state][rel["state"].to_s]&.[]("war")
        end
        seen = {}
        @defs[:objective].each_value do |o|
          (seen[o["room"]] ||= []) << o.id
        end
        seen.each { |room, ids| @problems << "war_objective: #{ids.join(', ')} share room #{room}" if ids.size > 1 }
      end
    end
  end
end
