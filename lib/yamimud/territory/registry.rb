# frozen_string_literal: true

module YamiMUD
  module Territory
    # The territory definitions in force: content packs' declarations in
    # load order, then builders' global records (which add, change or
    # disable). Immutable; every build has a version. Invalid definitions
    # are left out and reported in #problems (a circular hierarchy, two
    # territories of one level sharing a room, an unknown type...).
    class Registry
      @versions = 0
      class << self
        def next_version = (@versions += 1)
        def build(ops, records = {}, hooks: {}) = new(ops, records, hooks)
        def empty = new([], {}, {})
      end

      ORDER = %i[type alliance territory].freeze
      HOOK_KINDS = %i[conditions memberships rules upkeep_rules].freeze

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
        check_hierarchy!
        check_overlaps!
        @version = self.class.next_version
        @empty = !@declared && @defs.values.all?(&:empty?)
        freeze
      end

      def empty? = @empty
      def all(kind) = @defs.fetch(kind)
      def ids(kind) = @defs.fetch(kind).keys
      def type(id) = id && @defs[:type][id.to_s]
      def territory(id) = id && @defs[:territory][id.to_s]
      def alliance(id) = id && @defs[:alliance][id.to_s]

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
        when :type, :territory
          Territory.money!(d["cost"], "cost") if d["cost"]
          Territory.money!(d["expand_cost"], "expand_cost") if d["expand_cost"]
          Territory.materials!(d["materials"], "materials") if d["materials"]
          Territory.check_upkeep!(d["upkeep"], "upkeep") if d["upkeep"]
          Territory.check_policies!(d["policies"], "policies") if d["policies"]
          Territory.check_stats!(d["stats"], "stats") if d["stats"]
          Territory.check_rules!(d["rules"], "rules") if d["rules"]
          bad = Array(d["controllers"]).reject { |c| c.to_s.match?(/\A[a-z]{1,16}\z/) }
          raise ValidationError, "controllers are kinds (c, faction, org, alliance...): #{bad.join(', ')}" unless bad.empty?
          if kind == :territory && d["seat"] && Array(d["rooms"]).any? && !Array(d["rooms"]).include?(d["seat"]) &&
             !Array(d["areas"]).include?(d["seat"].split(":").first)
            raise ValidationError, "seat must be one of its rooms"
          end
          raise ValidationError, "a territory needs a type" if kind == :territory && !d["type"]
        when :alliance
          raise ValidationError, "an alliance needs members" if Array(d["members"]).empty?
        end
      end

      private

      def build_policy(given)
        out = Gear.deep_copy(DEFAULT_POLICY)
        spec = KINDS[:policy][:fields]
        given.each do |k, v|
          f = spec[k]
          unless f
            @problems << "territory_policy: unknown setting #{k}"
            next
          end
          val = Territory.field(k, f, v)
          Territory.check_policies!(val, "defaults") if k == "defaults"
          if k == "activity_topics"
            val.each { |a, t| raise ValidationError, "activity_topics.#{a}: #{t} is not a topic" unless TOPICS.include?(t.to_s) }
          end
          out[k] = k == "defaults" ? out[k].merge(val) : val
        rescue ValidationError => e
          @problems << "territory_policy #{k}: #{e.message}"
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
            val = Territory.field(k, f, v)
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

      def known_controller?(ref)
        kind = ref.to_s.split(":", 2).first
        BUILTIN_CONTROLLERS.include?(kind) || @hooks[:memberships].key?(kind)
      end

      def check_refs!(kind, d)
        case kind
        when :type
          # (parents are checked once every type is built: check_hierarchy!)
          rule_hooks!(d)
          if (r = d.dig("upkeep", "rule")) && !@hooks[:upkeep_rules].key?(r.to_s)
            raise ValidationError, "upkeep.rule: no territory_upkeep_rule #{r}"
          end
        when :territory
          t = @defs[:type][d["type"]] or raise ValidationError, "type: no territory_type #{d['type']}"
          raise ValidationError, "controller: no membership for #{d['controller'].split(':').first}" if d["controller"] && !known_controller?(d["controller"])
          if d["controller"] && t["controllers"] && !Array(t["controllers"]).include?(d["controller"].split(":").first)
            raise ValidationError, "controller: a #{t.name} is held by #{t['controllers'].join(', ')}"
          end
          if d["rooms"].to_a.empty? && d["areas"].to_a.empty? && d["zones"].to_a.empty?
            raise ValidationError, "a territory needs rooms, areas or zones"
          end
          rule_hooks!(d)
        when :alliance
          bad = Array(d["members"]).reject { |m| known_controller?(m) }
          raise ValidationError, "members: no membership for #{bad.join(', ')}" unless bad.empty?
        end
      end

      def rule_hooks!(d)
        bad = Array(d["rules"]).filter_map { |r| r["rule"] }.reject { |r| @hooks[:rules].key?(r.to_s) }
        raise ValidationError, "rules: no territory_rule #{bad.join(', ')}" unless bad.empty?
      end

      # Parents exist, are of an allowed type and a lower level, and no
      # chain of parents comes back to where it started.
      def check_hierarchy!
        terr = @defs[:territory]
        @defs[:type].each_value do |t|
          bad = Array(t["parents"]).reject { |p| @defs[:type].key?(p) }
          @problems << "territory_type #{t.id}: parents: no territory_type #{bad.join(', ')}" unless bad.empty?
        end
        drop = []
        terr.each_value do |d|
          next unless d["parent"]

          par = terr[d["parent"]]
          unless par
            @problems << "territory #{d.id}: parent: no territory #{d['parent']}"
            drop << d.id
            next
          end
          t = @defs[:type][d["type"]]
          pt = @defs[:type][par["type"]]
          if t && pt && t["level"].to_i <= pt["level"].to_i
            @problems << "territory #{d.id}: a #{t.name} (level #{t['level']}) can't be inside a #{pt.name} (level #{pt['level']})"
            drop << d.id
          end
          if t && pt && !Array(t["parents"]).empty? && !Array(t["parents"]).include?(pt.id)
            @problems << "territory #{d.id}: a #{t.name} is inside #{t['parents'].join(' or ')}, not a #{pt.name}"
            drop << d.id
          end
          seen = { d.id => true }
          cur = par
          while cur
            if seen[cur.id]
              @problems << "territory #{d.id}: its parents go round in a circle"
              drop << d.id
              break
            end
            seen[cur.id] = true
            cur = cur["parent"] && terr[cur["parent"]]
          end
        end
        drop.uniq.each { |id| terr.delete(id) }
        @defs[:territory] = terr.freeze
        @defs[:type] = @defs[:type].freeze
        @defs[:alliance] = @defs[:alliance].freeze
      end

      # Two territories of the same level never hold the same room, area
      # or zone (the later one is left out).
      def check_overlaps!
        terr = @defs[:territory]
        seen = {}
        drop = []
        terr.each_value do |d|
          level = @defs[:type][d["type"]]&.[]("level").to_i
          keys = Array(d["rooms"]).map { |r| "r:#{r}" } + Array(d["areas"]).map { |a| "a:#{a}" } + Array(d["zones"]).map { |z| "z:#{z}" }
          clash = keys.find { |k| seen.key?([level, k]) }
          # (a room of an area another territory of this level has whole)
          clash ||= Array(d["rooms"]).map { |r| "a:#{r.split(':').first}" }.find { |k| seen.key?([level, k]) }
          clash ||= Array(d["areas"]).find { |a| seen.keys.any? { |(l, k)| l == level && k.start_with?("r:#{a}:") } }&.then { |a| "a:#{a}" }
          if clash
            other = seen[[level, clash]] || seen.find { |(l, k), _| l == level && k.start_with?("r:#{clash.delete_prefix('a:')}:") }&.last
            @problems << "territory #{d.id}: overlaps #{other} at level #{level} (#{clash.sub(/\A[raz]:/, '')})"
            drop << d.id
            next
          end
          keys.each { |k| seen[[level, k]] = d.id }
        end
        @defs[:territory] = terr.reject { |id, _| drop.include?(id) }.freeze
      end
    end
  end
end
