# frozen_string_literal: true

module YamiMUD
  module Extraction
    # The extraction definitions in force: content packs' declarations in
    # load order, then builders' global records (which add, change or
    # disable). Immutable; every build has a version. Invalid definitions
    # are left out and reported in #problems; an invalid policy setting
    # falls back to its default (and is reported).
    class Registry
      @versions = 0
      class << self
        def next_version = (@versions += 1)
        def build(ops, records = {}, hooks: {}) = new(ops, records, hooks)
        def empty = new([], {}, {})
      end

      ORDER = %i[category quality resource activity deposit_type machine deposit].freeze
      AREA_DEPOSITS = "_area_deposits"
      HOOK_KINDS = %i[access_rules formulas regen_rules].freeze

      attr_reader :version, :problems, :overridden, :hooks, :policy, :qualities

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
        # Deposits builders placed in their areas' own records ("<area>.<id>",
        # in that area: a room of it, or the whole area).
        ((records || {})[AREA_DEPOSITS] || {}).each do |key, recs|
          next unless recs.is_a?(Hash)

          recs.each do |id, data|
            next unless data.is_a?(Hash) && data["enabled"] != false

            raw[:deposit]["#{key}.#{id}"] = data.except("enabled", "notes").merge("origin" => "area:#{key}", "_area" => key.to_s)
          end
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
        @qualities = @defs[:quality].values.sort_by { |q| [q["rank"].to_i, q.id] }.freeze
        @machine_by_item = @defs[:machine].values.each_with_object({}) { |m, h| Array(m["items"]).each { |i| h[i] = m } }.freeze
        # (outputs may name resources declared after them)
        @defs[:resource].each_value do |r|
          (Array(r["byproducts"]) + Array(r["rare"])).each do |o|
            next unless o["resource"] && !@defs[:resource].key?(o["resource"].to_s)

            @problems << "extraction_resource #{r.id}: byproducts/rare: no extraction_resource #{o['resource']}"
          end
        end
        @policy = build_policy(policy).freeze
        @version = self.class.next_version
        @empty = !@declared && @defs.values.all?(&:empty?)
        freeze
      end

      def empty? = @empty
      def all(kind) = @defs.fetch(kind)
      def ids(kind) = @defs.fetch(kind).keys
      def resource(id) = id && @defs[:resource][id.to_s]
      def category(id) = id && @defs[:category][id.to_s]
      def quality(id) = id && @defs[:quality][id.to_s]
      def activity(id) = id && @defs[:activity][id.to_s]
      def deposit_type(id) = id && @defs[:deposit_type][id.to_s]
      def deposit(id) = id && @defs[:deposit][id.to_s]
      def machine(id) = id && @defs[:machine][id.to_s]

      # The machine definition an item prototype makes.
      def machine_for(proto_id)
        return nil unless proto_id

        @machine_by_item[proto_id]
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

      def to_h
        { "version" => @version, "policy" => @policy, "problems" => @problems, "overridden" => @overridden,
          "hooks" => @hooks.transform_values(&:keys) }
          .merge(ORDER.to_h { |k| [KINDS[k][:record], @defs[k].values.map(&:to_h)] })
      end

      # -- shape checks (shared with Studio record validation) ----------------------------------

      # (1.0.9) object: true for an item prototype's deposit (where the
      # object is: no room or area of its own)
      def self.check_shape!(kind, d, object: false)
        case kind
        when :resource then check_resource!(d)
        when :activity then check_activity!(d)
        when :deposit_type, :deposit then check_deposit!(d, kind, object: object)
        when :machine then check_machine!(d)
        when :policy then nil
        end
      end

      def self.weights!(h, what)
        raise ValidationError, "#{what} is {id: weight}" unless h.is_a?(Hash)

        h.each do |k, w|
          raise ValidationError, "#{what}: #{k} is not an id" unless Gear::ID.match?(k.to_s)

          Extraction.num!(w, "#{what}.#{k}", min: 0, max: 1_000_000)
        end
        raise ValidationError, "#{what}: the weights add up to nothing" if !h.empty? && h.values.sum(&:to_f) <= 0
      end

      def self.outputs!(list, what)
        raise ValidationError, "#{what} must be a list" unless list.is_a?(Array)

        list.each_with_index do |o, i|
          w = "#{what}[#{i}]"
          Extraction.keys!(o, %w[item resource chance amount message], w)
          raise ValidationError, "#{w} needs an item or a resource" unless o["item"] || o["resource"]
          raise ValidationError, "#{w}.item must be a prototype id like area:key" if o["item"] && !YamiMUD::ID.ref?(o["item"].to_s)

          Extraction.num!(o["chance"], "#{w}.chance", min: 0, max: 1) if o.key?("chance")
          Extraction.range!(o["amount"], "#{w}.amount", min: 1, max: 10_000) if o.key?("amount")
        end
      end

      def self.check_resource!(d)
        Extraction.range!(d["purity"], "purity", min: 0, max: 100) if d.key?("purity")
        Extraction.range!(d["yield"], "yield", min: 0, max: 100_000) if d.key?("yield")
        (d["items"] || {}).each do |q, ref|
          raise ValidationError, "items: #{q} is not a quality id" unless Gear::ID.match?(q.to_s)
          raise ValidationError, "items.#{q} must be a prototype id like area:key" unless YamiMUD::ID.ref?(ref.to_s)
        end
        weights!(d["qualities"], "qualities") if d.key?("qualities")
        Extraction.check_environment!(d["environment"], "environment") if d["environment"]
        Extraction.check_regen!(d["regen"], "regen") if d["regen"]
        outputs!(d["byproducts"], "byproducts") if d.key?("byproducts")
        outputs!(d["rare"], "rare") if d.key?("rare")
        Array(d["hazards"]).each_with_index do |h, i|
          w = "hazards[#{i}]"
          Extraction.keys!(h, %w[chance on message room_message damage condition event interrupt], w)
          Extraction.num!(h["chance"], "#{w}.chance", min: 0, max: 1)
          raise ValidationError, "#{w}.on: #{HAZARD_ON.join(', ')}" if h["on"] && !HAZARD_ON.include?(h["on"].to_s)

          (h["damage"] || {}).each { |r, n| Extraction.num!(n, "#{w}.damage.#{r}", min: 0) }
          if (c = h["condition"])
            Extraction.keys!(c, %w[name intensity seconds scope], "#{w}.condition")
            raise ValidationError, "#{w}.condition needs a name" unless c["name"]
          end
        end
        if (c = d["contamination"])
          Extraction.keys!(c, %w[chance purity_loss item conditions message], "contamination")
          Extraction.num!(c["chance"], "contamination.chance", min: 0, max: 1) if c.key?("chance")
          Extraction.num!(c["purity_loss"], "contamination.purity_loss", min: 0, max: 100) if c.key?("purity_loss")
          raise ValidationError, "contamination.item must be a prototype id" if c["item"] && !YamiMUD::ID.ref?(c["item"].to_s)
          (c["conditions"] || {}).each { |n, m| Extraction.num!(m, "contamination.conditions.#{n}", min: 0, max: 1) }
        end
        if (p = d["processing"])
          Extraction.keys!(p, %w[refines_to recipe station note], "processing")
          raise ValidationError, "processing.refines_to must be a prototype id" if p["refines_to"] && !YamiMUD::ID.ref?(p["refines_to"].to_s)
        end
        raise ValidationError, "an extraction resource needs an item (the prototype it becomes)" unless d["item"]
      end

      def self.check_activity!(d)
        (d["costs"] || {}).each { |r, n| Extraction.num!(n, "costs.#{r}", min: 0, max: 1_000_000) }
        (d["consumes"] || {}).each do |ref, n|
          raise ValidationError, "consumes: #{ref} must be a prototype id like area:key" unless YamiMUD::ID.ref?(ref.to_s)

          Extraction.num!(n, "consumes.#{ref}", min: 1, max: 1000)
        end
        Extraction.range!(d["restores"], "restores", min: 0, max: 1_000_000) if d.key?("restores")
        if (a = d["advance"])
          Extraction.keys!(a, %w[stat amount], "advance")
          raise ValidationError, "advance needs a stat and an amount" unless a["stat"] && a["amount"]

          Extraction.num!(a["amount"], "advance.amount", min: 0, max: 1000)
        end
        raise ValidationError, "a restoring activity needs restores: [min, max]" if d["mode"] == "restore" && !d["restores"]
      end

      def self.check_deposit!(d, kind, object: false)
        weights!(d["resources"], "resources") if d.key?("resources")
        weights!(d["quality"], "quality") if d.key?("quality")
        Extraction.check_regen!(d["regen"], "regen") if d["regen"]
        Extraction.check_environment!(d["environment"], "environment") if d["environment"]
        Extraction.check_access!(d["access"], "access") if d["access"]
        if (disc = d["discovery"])
          Extraction.keys!(disc, DISCOVERY_KEYS, "discovery")
          Extraction.num!(disc["difficulty"], "discovery.difficulty", min: 0, max: 1000) if disc.key?("difficulty")
        end
        if (f = d["fee"])
          Extraction.keys!(f, FEE_KEYS, "fee")
          Extraction.num!(f["amount"], "fee.amount", min: 0)
          raise ValidationError, "fee.per: unit or cycle" if f["per"] && !%w[unit cycle].include?(f["per"].to_s)
        end
        Array(d["effects"]).each_with_index do |e, i|
          Extraction.keys!(e, EFFECT_KEYS, "effects[#{i}]")
          Extraction.num!(e["below"], "effects[#{i}].below", min: 0, max: 1)
          raise ValidationError, "effects[#{i}] needs a condition or a quality_decline" unless e["condition"] || e["quality_decline"]
          raise ValidationError, "effects[#{i}].scope: room or area" if e["scope"] && !%w[room area].include?(e["scope"].to_s)
        end
        if d["owner"] && !d["owner"].to_s.match?(/\A(c|npc|org):[A-Za-z0-9_:.=-]{1,80}\z/)
          raise ValidationError, "owner is c:<character id>, npc:<prototype> or org:<name>"
        end
        return unless kind == :deposit

        raise ValidationError, "a deposit is in a room or an area, not both" if d["room"] && d["area"]
        # (1.0.9: an object deposit is where its object is; requiring a room
        # here made every item deposit invalid, and it was dropped)
        raise ValidationError, "a deposit needs a room or an area" unless object || d["room"] || d["area"]
        raise ValidationError, "a deposit needs a type or resources" unless d["type"] || d["resources"]
      end

      def self.check_machine!(d)
        if (f = d["fuel"])
          Extraction.keys!(f, %w[item per_hour capacity], "fuel")
          raise ValidationError, "fuel.item must be a prototype id" unless YamiMUD::ID.ref?(f["item"].to_s)

          Extraction.num!(f["per_hour"], "fuel.per_hour", min: 0)
          Extraction.num!(f["capacity"], "fuel.capacity", min: 1) if f.key?("capacity")
        end
        if (c = d["cost"])
          Extraction.keys!(c, %w[amount currency], "cost")
          Extraction.num!(c["amount"], "cost.amount", min: 0)
        end
        if (i = d["install"])
          Extraction.keys!(i, %w[requires consumes categories message], "install")
          (i["consumes"] || {}).each do |ref, n|
            raise ValidationError, "install.consumes: #{ref} must be a prototype id" unless YamiMUD::ID.ref?(ref.to_s)

            Extraction.num!(n, "install.consumes.#{ref}", min: 1)
          end
        end
        (d["repair"] || {}).each do |ref, n|
          raise ValidationError, "repair: #{ref} must be a prototype id" unless YamiMUD::ID.ref?(ref.to_s)

          Extraction.num!(n, "repair.#{ref}", min: 1)
        end
        raise ValidationError, "a machine needs the prototypes that are it (items)" if Array(d["items"]).empty?
        raise ValidationError, "a machine needs a rate (units an hour)" unless d["rate"]
      end

      private

      def build_policy(given)
        out = Gear.deep_copy(DEFAULT_POLICY)
        spec = KINDS[:policy][:fields]
        given.each do |k, v|
          f = spec[k]
          unless f
            @problems << "extraction_policy: unknown setting #{k}"
            next
          end
          out[k] = Extraction.field(k, f, v)
        rescue ValidationError => e
          @problems << "extraction_policy #{k}: #{e.message}"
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
          area = attrs["_area"]
          area ? raise_bad_area_id!(id) : Gear.id!(id, "id")
          data = {}
          attrs.each do |k, v|
            next if %w[origin _area].include?(k)

            f = spec[k] or raise ValidationError, "unknown field #{k} (fields: #{spec.keys.join(', ')})"
            val = Extraction.field(k, f, v)
            data[k] = val unless val.nil?
          end
          data = ACTIVITY_DEFAULTS.merge(data) if kind == :activity
          if area
            data["area"] = area unless data["room"] || data["area"]
            if (data["room"] && data["room"].split(":").first != area) || (data["area"] && data["area"] != area)
              raise ValidationError, "a deposit in #{area}'s records is in #{area}"
            end
          end
          self.class.check_shape!(kind, data)
          check_refs!(kind, data)
          out[id] = Gear::Def.new(kind, id, data, attrs["origin"])
        rescue ValidationError => e
          @problems << "#{KINDS[kind][:record]} #{id}: #{e.message}"
        end
        out.sort_by { |id, d| [d["order"] || 0, id] }.to_h.freeze
      end

      def raise_bad_area_id!(id)
        raise ValidationError, "bad deposit id #{id}" unless id.match?(/\A[a-z0-9_]{1,40}\.[a-z][a-z0-9_]{0,39}\z/)
      end

      def quality_keys!(map, what)
        bad = (map || {}).keys.map(&:to_s).reject { |q| @defs[:quality].key?(q) }
        raise ValidationError, "#{what}: no extraction_quality #{bad.join(', ')}" unless bad.empty?
      end

      def check_refs!(kind, d)
        case kind
        when :resource
          raise ValidationError, "category: no extraction_category #{d['category']}" if d["category"] && !@defs[:category].key?(d["category"])

          quality_keys!(d["items"], "items")
          quality_keys!(d["qualities"], "qualities")
        when :activity
          bad = Array(d["resources"]).reject { |r| @defs[:resource].key?(r) }
          raise ValidationError, "resources: no extraction_resource #{bad.join(', ')}" unless bad.empty?

          bad = Array(d["categories"]).reject { |c| @defs[:category].key?(c) }
          raise ValidationError, "categories: no extraction_category #{bad.join(', ')}" unless bad.empty?
          raise ValidationError, "formula: no extraction_formula #{d['formula']}" if d["formula"] && !@hooks[:formulas].key?(d["formula"])
        when :deposit_type, :deposit
          if kind == :deposit && d["type"] && !@defs[:deposit_type].key?(d["type"])
            raise ValidationError, "type: no deposit_type #{d['type']}"
          end
          bad = (d["resources"] || {}).keys.reject { |r| @defs[:resource].key?(r) }
          raise ValidationError, "resources: no extraction_resource #{bad.join(', ')}" unless bad.empty?

          quality_keys!(d["quality"], "quality")
          rules = rule_ids(d["access"])
          bad = rules.reject { |r| @hooks[:access_rules].key?(r) }
          raise ValidationError, "access rules: no extraction_access_rule #{bad.uniq.join(', ')}" unless bad.empty?
          if (rule = d.dig("regen", "rule")) && !@hooks[:regen_rules].key?(rule.to_s)
            raise ValidationError, "regen.rule: no regen_rule #{rule}"
          end
          if kind == :deposit && d["type"].nil? && (d["resources"] || {}).empty?
            raise ValidationError, "a deposit without a type needs resources"
          end
        when :machine
          raise ValidationError, "activity: no extraction_activity #{d['activity']}" if d["activity"] && !@defs[:activity].key?(d["activity"])

          bad = Array(d["resources"]).reject { |r| @defs[:resource].key?(r) }
          raise ValidationError, "resources: no extraction_resource #{bad.join(', ')}" unless bad.empty?
        end
      end

      def rule_ids(spec)
        return [] unless spec.is_a?(Hash)

        Array(spec["rules"]).map(&:to_s) + Array(spec["any"]).flat_map { |s| rule_ids(s) }
      end
    end
  end
end
