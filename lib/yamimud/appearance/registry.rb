# frozen_string_literal: true

module YamiMUD
  module Appearance
    # The definitions in force: content packs' declarations in load order,
    # then the builders' global records (which add, change or disable).
    # Immutable; every build has a new version that caches compare against.
    # Invalid definitions are left out and reported in #problems.
    class Registry
      @versions = 0
      class << self
        def next_version = (@versions += 1)
        def build(ops, records = {}, hooks: {}) = new(ops, records, hooks)
        def empty = new([], {}, {})
      end

      ORDER = %i[attribute feature template disguise transformation modification condition effect_category effect score].freeze
      PRONOUNS = {
        "he" => { "he" => "he", "him" => "him", "his" => "his", "himself" => "himself", "plural" => false },
        "she" => { "he" => "she", "him" => "her", "his" => "her", "himself" => "herself", "plural" => false },
        "they" => { "he" => "they", "him" => "them", "his" => "their", "himself" => "themselves", "plural" => true },
        "it" => { "he" => "it", "him" => "it", "his" => "its", "himself" => "itself", "plural" => false }
      }.freeze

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
            policy.merge!((recs["default"] || {}).except("enabled", "notes"))
            next
          end
          recs.each { |id, data| apply_record(raw[kind], kind, id.to_s, data) }
        end
        @defs = {}
        ORDER.each { |kind| @defs[kind] = build_all(raw[kind], kind) }
        @templates = resolve_templates
        @policy = build_policy(policy)
        @hooks = hooks.freeze
        @version = self.class.next_version
        @empty = @defs.values.all?(&:empty?)
        freeze
      end

      def empty? = @empty
      def all(kind) = @defs.fetch(kind)
      def get(kind, id) = id && @defs.fetch(kind)[id.to_s]
      def ids(kind) = @defs.fetch(kind).keys

      KINDS.each_key do |kind|
        next if kind == :policy

        define_method(kind) { |id| id && @defs[kind][id.to_s] }
      end

      # A template with its ancestry merged: {"id", "attrs" => {attr id =>
      # merged spec}, "features", "rules", and every other field}. nil if
      # unknown.
      def template_view(id) = id && @templates[id.to_s]

      def pronoun_set(key) = PRONOUNS[key.to_s] || PRONOUNS["they"]

      # Resolves a word (id, name, prefix) within a kind.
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
          "templates" => @templates }
          .merge(ORDER.to_h { |k| [KINDS[k][:record], @defs[k].values.map(&:to_h)] })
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
            val = Appearance.field(k, f, v)
            data[k] = val unless val.nil?
          end
          check_refs(kind, data)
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
          next if f[:ref] == kind # (self references: checked by the kind)

          Array(data[k]).each do |r|
            raise ValidationError, "#{k}: unknown #{KINDS[f[:ref]][:record]} #{r}" unless (@defs[f[:ref]] || {}).key?(r)
          end
        end
      end

      def attr!(id, what)
        raise ValidationError, "#{what}: unknown appearance_attribute #{id}" unless @defs[:attribute].key?(id.to_s)
      end

      def feature!(id, what)
        return if id.to_s == "none"
        raise ValidationError, "#{what}: unknown body_feature #{id}" unless @defs[:feature].key?(id.to_s)
      end

      # -- per-kind checks -----------------------------------------------------------------------

      def check_effect_category(_id, d) = Effects.check_texts!(d)
      def check_effect(id, d) = Effects.check_effect!(id, d, @defs)
      def check_score(_id, d) = Effects.check_score!(d, @defs)

      def check_attribute(_id, d)
        type = d["type"] ||= "text"
        if type == "choice"
          raise ValidationError, "a choice attribute needs options" if Array(d["options"]).empty?

          d["options"] = d["options"].map do |o|
            o.is_a?(Hash) ? o.slice("value", "label", "short").transform_values(&:to_s) : { "value" => o.to_s }
          end
          d["options"].each { |o| raise ValidationError, "an option needs a value" if o["value"].to_s.strip.empty? }
        end
        if type == "number"
          raise ValidationError, "min must be at most max" if d["min"] && d["max"] && d["min"] > d["max"]

          Array(d["bands"]).each do |b|
            raise ValidationError, "bands are [upper limit, word] pairs" unless b.is_a?(Array) && b.size == 2 && b[0].is_a?(Numeric)
          end
        end
        d["section"] ||= type == "marks" ? "marks" : "lead"
        d["editable"] ||= "creation"
        d["group"] ||= "general"
      end

      def check_feature(_id, d)
        d["visible"] ||= "covered"
        d["kind"] ||= "natural"
        raise ValidationError, "a feature needs the part it is on" if d["part"].to_s.empty?
      end

      def check_template(id, d)
        # (an attribute removed since, by a pack or a record: the template
        # keeps working without it)
        gone = (d["attributes"] || {}).keys.reject { |aid| @defs[:attribute].key?(aid) } + Array(d["only"]).reject { |aid| @defs[:attribute].key?(aid) }
        unless gone.empty?
          @problems << "appearance_template #{id}: no appearance_attribute #{gone.uniq.join(', ')} (left out)"
          d["attributes"] = (d["attributes"] || {}).except(*gone) if d["attributes"]
          d["only"] = d["only"] - gone if d["only"]
        end
        (d["attributes"] || {}).each do |aid, o|
          raise ValidationError, "attributes.#{aid} must be an object" unless o.is_a?(Hash)

          bad = o.keys - %w[required default options min max editable enabled bands]
          raise ValidationError, "attributes.#{aid}: unknown keys #{bad.join(', ')}" unless bad.empty?
        end
        Array(d["only"]).each { |aid| attr!(aid, "only") }
        (d["features"] || {}).each_value { |f| feature!(f, "features") }
        d["noun_attribute"] && attr!(d["noun_attribute"], "noun_attribute")
        Array(d["rules"]).each_with_index do |r, i|
          raise ValidationError, "rules[#{i}] must be an object" unless r.is_a?(Hash)

          bad = r.keys - %w[when require forbid message]
          raise ValidationError, "rules[#{i}]: unknown keys #{bad.join(', ')}" unless bad.empty?
          (r["when"] || {}).each_key { |aid| attr!(aid, "rules[#{i}].when") }
          Array(r["require"]).each { |aid| attr!(aid, "rules[#{i}].require") }
          (r["forbid"].is_a?(Hash) ? r["forbid"].keys : Array(r["forbid"])).each { |aid| attr!(aid, "rules[#{i}].forbid") }
        end
        raise ValidationError, "inherits itself" if d["inherits"] == id
      end

      def check_disguise(_id, d)
        (d["overrides"] || {}).each_key { |aid| attr!(aid, "overrides") }
        Array(d["conceals"]).each { |aid| attr!(aid, "conceals") unless %w[identity voice noun].include?(aid) }
        d["kind"] ||= "other"
      end

      def check_transformation(_id, d)
        (d["overrides"] || {}).each_key { |aid| attr!(aid, "overrides") }
        Array(d["conceals"]).each { |aid| attr!(aid, "conceals") }
        (d["features"] || {}).each_value { |f| feature!(f, "features") }
        d["conflict"] ||= "replace"
        Array(d["effects"]).each { |e| raise ValidationError, "effects are sentences" unless e.is_a?(String) }
      end

      def check_modification(_id, d)
        (d["set"] || {}).each_key { |aid| attr!(aid, "set") }
        d["choose"] && attr!(d["choose"], "choose")
        if (m = d["add_mark"])
          attr!(m["attribute"], "add_mark.attribute")
          raise ValidationError, "add_mark needs text" if m["text"].to_s.strip.empty?
          raise ValidationError, "add_mark.attribute must be a marks attribute" unless @defs[:attribute][m["attribute"]]["type"] == "marks"
        end
        d["remove_mark"] && attr!(d["remove_mark"], "remove_mark")
        (d["features"] || {}).each_value { |f| feature!(f, "features") }
        if (c = d["cost"])
          raise ValidationError, "cost is {currency:, amount:}" unless c["amount"].is_a?(Numeric) && c["amount"] >= 0 && c["currency"]
        end
        if d["set"].nil? && d["choose"].nil? && d["add_mark"].nil? && d["remove_mark"].nil? && d["features"].nil? && d["transformation"].nil?
          raise ValidationError, "a modification must change something (set, choose, add_mark, remove_mark, features or transformation)"
        end
        d["permission"] ||= "play"
        d["permanent"] = true if d["permanent"].nil? && d["duration"].nil?
      end

      def check_condition(_id, d)
        raise ValidationError, "a visible condition needs text" if d["text"].to_s.strip.empty?
        raise ValidationError, "a visible condition needs a source" unless d["source"]
      end

      # -- templates ---------------------------------------------------------------------------

      def resolve_templates
        out = {}
        @defs[:template].each_key do |id|
          chain = []
          cur = id
          while cur && (t = @defs[:template][cur])
            if chain.include?(cur)
              @problems << "appearance_template #{id}: inherits in a loop (#{(chain + [cur]).join(' > ')})"
              break
            end
            chain.unshift(cur)
            cur = t["inherits"]
          end
          merged = {}
          attrs = {}
          features = {}
          rules = []
          chain.each do |tid|
            t = @defs[:template][tid].data
            t.each do |k, v|
              case k
              when "attributes" then v.each { |aid, o| attrs[aid] = (attrs[aid] || {}).merge(o) }
              when "features" then features.merge!(v)
              when "rules" then rules.concat(v)
              else merged[k] = v
              end
            end
          end
          ids = merged["only"] ? Array(merged["only"]) : @defs[:attribute].keys
          resolved = {}
          ids.each do |aid|
            a = @defs[:attribute][aid] or next
            o = attrs[aid] || {}
            next if o["enabled"] == false

            spec = a.data.merge(o.except("enabled"))
            if spec["options"] && o["options"]
              spec["options"] = o["options"].map { |x| x.is_a?(Hash) ? x.transform_values(&:to_s) : { "value" => x.to_s } }
            end
            resolved[aid] = spec
          end
          out[id] = Gear.deep_freeze(merged.except("inherits").merge("id" => id, "attrs" => resolved, "features" => features,
                                                                      "rules" => rules))
        end
        out.freeze
      end

      def build_policy(attrs)
        out = DEFAULT_POLICY.dup
        spec = KINDS[:policy][:fields]
        attrs.each do |k, v|
          f = spec[k.to_s]
          unless f
            @problems << "appearance_policy: unknown field #{k}"
            next
          end
          out[k.to_s] = Gear.field(k.to_s, f, v)
        rescue ValidationError => e
          @problems << "appearance_policy: #{e.message}"
        end
        %w[detect layer_names senses].each { |k| out[k] = DEFAULT_POLICY[k].merge(out[k] || {}) }
        %w[default_template npc_template mount_template vehicle_template].each do |k|
          next if out[k].nil? || @defs[:template].key?(out[k])

          @problems << "appearance_policy: #{k}: unknown appearance_template #{out[k]}"
          out[k] = nil
        end
        Gear.deep_freeze(out)
      end
    end
  end
end
