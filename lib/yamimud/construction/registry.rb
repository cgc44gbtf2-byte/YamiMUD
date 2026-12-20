# frozen_string_literal: true

module YamiMUD
  module Construction
    Def = Warfare::Def

    # The construction definitions in force: content packs' declarations in
    # load order, then builders' global records (which add, change or
    # disable). Immutable; every build has a version. Invalid definitions
    # are left out and reported in #problems.
    class Registry
      @versions = 0
      class << self
        def next_version = (@versions += 1)
        def build(ops, records = {}, hooks: {}) = new(ops, records, hooks)
        def empty = new([], {}, {})
      end

      ORDER = %i[category utility worker zone blueprint].freeze
      # Trusted pack code (builders never run code):
      #   functions     (structure, event, data, api) -> a building function of the pack's own
      #                 (events: completed, tick, damaged, repaired, ruined, upgraded, removed)
      #   requirements  (character, blueprint, site, api) -> nil, or "why not" (planning and starting)
      #   labor         (character, project, amount, api) -> the work one `build work` gives
      #   access        (character, structure, permission, api) -> true to allow (a pass, a badge, a spell)
      #   quality       (project, api) -> the finished structure's quality (0-100)
      HOOK_KINDS = %i[functions requirements labor access quality].freeze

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
        check_refs!
        @version = self.class.next_version
        @empty = !@declared
        freeze
      end

      def empty? = @empty
      def all(kind) = @defs.fetch(kind)
      def ids(kind) = @defs.fetch(kind).keys
      def get(kind, id) = id && @defs.fetch(kind)[id.to_s]
      def blueprint(id) = get(:blueprint, id)
      def category(id) = get(:category, id)
      def zone(id) = get(:zone, id)
      def utility(id) = get(:utility, id)
      def worker(id) = get(:worker, id)

      # (1.0.11) Content::Names: exact ids, namespaced ids (pack:id),
      # names; across packs the current context's, else Ambiguous.
      def find(kind, word)
        Content::Names.pick(@defs.fetch(kind), word, origins: origins_of(kind), what: kind.to_s)
      end

      def origin(kind, id) = origins_of(kind)[id.to_s]
      def origins_of(kind) = (@origins ||= {})[kind] || {}
      # Every kind with its definitions and their packs (content validation).
      def named_kinds = @defs.keys.to_h { |k| [k, [@defs.fetch(k), origins_of(k)]] }

      # The stages of a blueprint: its own, or one made of its top-level
      # materials, cost, time and work.
      def self.stages_of(bp, upgrade: false)
        return bp["upgrade_stages"] if upgrade && bp["upgrade_stages"].is_a?(Array) && !bp["upgrade_stages"].empty?
        return bp["stages"] if bp["stages"].is_a?(Array) && !bp["stages"].empty?

        s = { "id" => "construction", "name" => "Construction" }
        %w[materials cost seconds work tools requires].each { |k| s[k] = bp[k] if bp[k] }
        [s]
      end

      def to_h
        { "version" => @version, "policy" => @policy, "problems" => @problems, "overridden" => @overridden,
          "hooks" => @hooks.transform_values(&:keys) }
          .merge(KINDS.except(:policy).to_h { |k, v| [v[:record], @defs[k].values.map(&:to_h)] })
      end

      # -- shape checks (shared with Studio record validation) ----------------------------------

      def self.check_shape!(kind, d)
        case kind
        when :blueprint then check_blueprint!(d)
        when :zone
          Array(d["rooms"]).each { |r| raise ValidationError, "rooms: #{r} must be a room id like area:key" unless YamiMUD::ID.ref?(r.to_s) }
          bad = Array(d["owners"]).map(&:to_s) - OWNER_KINDS
          raise ValidationError, "owners: #{OWNER_KINDS.join(', ')} (not #{bad.join(', ')})" unless bad.empty?
        when :worker
          Construction.money!(d["wage"], "wage") if d["wage"]
          raise ValidationError, "equipment needs an item" if d["kind"].to_s == "equipment" && !d["item"]
        end
      end

      def self.check_blueprint!(d)
        c = Construction
        kind = (d["kind"] || "building").to_s
        c.materials!(d["materials"], "materials") if d["materials"]
        c.money!(d["cost"], "cost") if d["cost"]
        c.tools!(d["tools"], "tools") if d["tools"]
        c.stages!(d["stages"]) if d["stages"]
        c.stages!(d["upgrade_stages"], "upgrade_stages") if d["upgrade_stages"]
        raise ValidationError, "room_functions is {id: {name:, flags:, props:}}" if d["room_functions"] && !d["room_functions"].values.all?(Hash)
        if (s = d["site"])
          c.keys!(s, %w[terrain not_terrain indoors flags not_flags requires], "site")
        end
        if (o = d["ownership"])
          c.keys!(o, %w[owners on property_categories permit max_per_owner max_per_site majority], "ownership")
          bad = Array(o["owners"]).map(&:to_s) - OWNER_KINDS
          raise ValidationError, "ownership.owners: #{OWNER_KINDS.join(', ')} (not #{bad.join(', ')})" unless bad.empty?

          bad = Array(o["on"]).map(&:to_s) - PLACES
          raise ValidationError, "ownership.on: #{PLACES.join(', ')} (not #{bad.join(', ')})" unless bad.empty?
        end
        if (rooms = d["rooms"])
          c.rooms!(rooms)
          raise ValidationError, "a #{kind} makes no rooms" if %w[fixture barrier link].include?(kind) && !rooms.empty?
          raise ValidationError, "entrance #{d['entrance']} is not one of its rooms" if d["entrance"] && rooms.none? { |r| r["key"] == d["entrance"].to_s }
        end
        raise ValidationError, "a #{kind} needs rooms" if %w[building expansion].include?(kind) && Array(d["rooms"]).empty?

        Array(d["directions"]).each do |dir|
          n = Directions.normalize(dir.to_s)
          raise ValidationError, "directions: #{dir} is not a direction with a way back" unless n && Directions.reverse(n)
        end
        (d["resistances"] || {}).each { |k, v| c.num!(v, "resistances.#{k}", min: -100, max: 100) }
        if (dc = d["decay"])
          c.keys!(dc, %w[amount every weather conditions], "decay")
          c.num!(dc["amount"] || 0, "decay.amount", min: 0, max: 100_000_000)
          c.num!(dc["every"] || 24, "decay.every", min: 0.01, max: 8760)
        end
        c.charge!(d["maintenance"], "maintenance") if d["maintenance"]
        c.charge!(d["tax"], "tax") if d["tax"]
        if (r = d["repair"])
          c.keys!(r, %w[materials cost work], "repair")
          c.materials!(r["materials"], "repair.materials") if r["materials"]
          c.money!(r["cost"], "repair.cost") if r["cost"]
        end
        (d["functions"] || {}).each do |name, cfg|
          raise ValidationError, "functions: #{name} is not an id" unless ID.match?(name.to_s)
          raise ValidationError, "functions.#{name} is an object, a list or true" unless cfg == true || cfg.is_a?(Hash) || cfg.is_a?(Array)

          check_function!(name.to_s, cfg)
        end
        if (u = d["utilities"])
          c.keys!(u, %w[produces consumes stores requires priority], "utilities")
          %w[produces consumes stores].each do |k|
            (u[k] || {}).each { |id, n| c.num!(n, "utilities.#{k}.#{id}", min: 0, max: 1_000_000_000) }
          end
        end
        if (w = d["warfare"])
          c.keys!(w, %w[kind points value capture_seconds requires holds_territory garrison repair cooldown_seconds recover_seconds
                        depot capture supplies], "warfare")
          raise ValidationError, "warfare.kind: #{Warfare::OBJECTIVE_KINDS.join(', ')}" if w["kind"] && !Warfare::OBJECTIVE_KINDS.include?(w["kind"].to_s)
          raise ValidationError, "warfare.capture: none, transfer or destroy" if w["capture"] && !%w[none transfer destroy].include?(w["capture"].to_s)
        end
        if (a = d["access"])
          c.keys!(a, %w[roles], "access")
          (a["roles"] || {}).each do |role, perms|
            raise ValidationError, "access.roles: #{role} is not a role (#{ROLES.join(', ')})" unless ROLES.include?(role.to_s)

            bad = Array(perms).map(&:to_s) - PERMISSIONS
            raise ValidationError, "access.roles.#{role}: unknown permissions #{bad.join(', ')}" unless bad.empty?
          end
        end
        c.keys!(d["door"], %w[name locked], "door") if d["door"]
        c.fixtures!(d["fixtures"], "fixtures") if d["fixtures"]
      end

      def self.check_function!(name, cfg)
        c = Construction
        case name
        when "flags" then raise ValidationError, "functions.flags is a list of room flags" unless cfg.is_a?(Array) && cfg.all? { |f| ID.match?(f.to_s) }
        when "props" then raise ValidationError, "functions.props is {property: value}" unless cfg.is_a?(Hash)
        when "storage"
          raise ValidationError, "functions.storage is {capacity: n}" unless cfg.is_a?(Hash)

          c.num!(cfg["capacity"], "functions.storage.capacity", min: 1, max: 1_000_000)
        when "healing"
          raise ValidationError, "functions.healing is {amount:, every:, resource:}" unless cfg.is_a?(Hash)

          c.keys!(cfg, %w[amount every resource], "functions.healing")
          c.num!(cfg["amount"], "functions.healing.amount", min: 0.01, max: 1_000_000)
        when "production"
          raise ValidationError, "functions.production is {item:, count:, every:, max:, inputs:}" unless cfg.is_a?(Hash)

          c.keys!(cfg, %w[item count every max inputs], "functions.production")
          raise ValidationError, "functions.production.item must be a prototype id like area:key" unless YamiMUD::ID.ref?(cfg["item"].to_s)

          c.num!(cfg["every"], "functions.production.every", min: 1, max: 31_536_000)
          c.num!(cfg["count"] || 1, "functions.production.count", min: 1, max: 10_000)
          c.num!(cfg["max"] || 1, "functions.production.max", min: 1, max: 1_000_000)
          c.materials!(cfg["inputs"], "functions.production.inputs") if cfg["inputs"]
        when "housing"
          raise ValidationError, "functions.housing is {proto:, count:, respawn_seconds:}" unless cfg.is_a?(Hash)

          c.keys!(cfg, %w[proto count respawn_seconds room], "functions.housing")
          raise ValidationError, "functions.housing.proto must be a prototype id like area:key" unless YamiMUD::ID.ref?(cfg["proto"].to_s)

          c.num!(cfg["count"] || 1, "functions.housing.count", min: 1, max: 50)
        when "research"
          raise ValidationError, "functions.research is {level: n}" unless cfg.is_a?(Hash)
        when "facility"
          raise ValidationError, "functions.facility is {kind: level}" unless cfg.is_a?(Hash)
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
            @problems << "construction_policy: unknown setting #{k}"
            next
          end
          val = Construction.field(k, f, v)
          out[k] = k == "war" && val.is_a?(Hash) ? out[k].merge(val) : val
        rescue ValidationError => e
          @problems << "construction_policy.#{k}: #{e.message}"
        end
        out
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
            data[k.to_s] = v.nil? ? nil : Construction.field(k.to_s, f, v)
          end
          data = BLUEPRINT_DEFAULTS.merge(data.compact) if kind == :blueprint
          data["stages"] = Construction.stages!(data["stages"]) if data["stages"]
          data["upgrade_stages"] = Construction.stages!(data["upgrade_stages"], "upgrade_stages") if data["upgrade_stages"]
          data["directions"] = data["directions"].map { |d| Directions.normalize(d.to_s) } if data["directions"]
          Registry.check_shape!(kind, data)
          out[id.to_s] = Def.new(kind, id.to_s, data.compact)
        rescue ValidationError => e
          @problems << "#{KINDS[kind][:record]} #{id}: #{e.message}"
        end
      end

      def check_refs!
        rec = KINDS[:blueprint][:record]
        @defs[:blueprint].each_value do |b|
          @problems << "#{rec} #{b.id}: unknown category #{b['category']}" if b["category"] && !@defs[:category].key?(b["category"])
          Array(b["upgrades"]).each do |u|
            t = @defs[:blueprint][u.to_s]
            @problems << "#{rec} #{b.id}: upgrade #{u} is not a blueprint" unless t
            @problems << "#{rec} #{b.id}: upgrade #{u} is a #{t['kind']}, not a #{b['kind']}" if t && t["kind"] != b["kind"]
          end
          Array(b["expands"]).each { |x| @problems << "#{rec} #{b.id}: expands #{x}, which is not a blueprint" unless @defs[:blueprint].key?(x.to_s) }
          Array(b["workers"]).each { |x| @problems << "#{rec} #{b.id}: unknown worker #{x}" unless @defs[:worker].key?(x.to_s) }
          u = b["utilities"] || {}
          (%w[produces consumes stores].flat_map { |k| (u[k] || {}).keys } + Array(u["requires"])).uniq.each do |x|
            @problems << "#{rec} #{b.id}: unknown utility #{x}" unless @defs[:utility].key?(x.to_s)
          end
          (b["functions"] || {}).each_key do |fn|
            next if BUILTIN_FUNCTIONS.include?(fn) || @hooks[:functions].key?(fn)

            @problems << "#{rec} #{b.id}: function #{fn} has no construction_function hook"
          end
        end
        upgrade_cycles!
        @defs[:zone].each_value do |z|
          (Array(z["categories"]) + Array(z["deny_categories"])).each do |c|
            @problems << "construction_zone #{z.id}: unknown category #{c}" unless @defs[:category].key?(c.to_s)
          end
        end
      end

      # An upgrade path never leads back to where it began.
      def upgrade_cycles!
        @defs[:blueprint].each_value do |b|
          seen = {}
          queue = Array(b["upgrades"]).map(&:to_s)
          until queue.empty?
            id = queue.shift
            next if seen[id]

            seen[id] = true
            if id == b.id
              @problems << "construction_blueprint #{b.id}: its upgrades lead back to itself"
              break
            end
            queue.concat(Array(@defs[:blueprint][id]&.[]("upgrades")).map(&:to_s))
          end
        end
      end
    end
  end
end
