# frozen_string_literal: true

module YamiMUD
  module RPG
    # One modifier on one statistic of one entity. Immutable; replacing it
    # means applying another with the same id.
    #
    #   id          unique per entity (default "<definition|category>:<source>:<stat>",
    #               so the same source applying the same thing twice replaces, never doubles)
    #   stat        statistic id
    #   source      who or what applied it ("item:n-12", "spell:haste", "admin:alice")
    #   category    source category (equipment, passive, temporary, permanent, ...)
    #   op          add | percent | mult | override
    #   value       the number
    #   stacking    stacking policy id
    #   priority    order within one operation (lower first); override: highest wins
    #   expires_at  wall-clock epoch seconds, or nil
    #   persistence permanent | persistent | session | transient
    #   definition  the modifier definition it came from, if any
    class Modifier
      ATTRS = %i[id stat target source category op value stacking priority expires_at duration persistence applied_at
                 definition lineage].freeze
      attr_reader(*ATTRS)

      TOKEN = /\A[A-Za-z0-9_:.@\-]{1,100}\z/
      MAX_MULT = 1_000_000.0

      def self.check_value(op, value)
        case op
        when "percent"
          raise ValidationError, "a percentage cannot be below -100" if value < -100
        when "mult"
          raise ValidationError, "a multiplier must be from 0 to #{MAX_MULT.to_i}" unless value.between?(0, MAX_MULT)
        end
        value
      end

      def self.token(v, name)
        s = v.to_s
        raise ValidationError, "#{name} must be 1-100 characters of letters, digits and _ : . @ -" unless TOKEN.match?(s)

        s
      end

      # Builds a checked modifier from an API call or command. Missing
      # attributes come from the named definition, then from defaults.
      def self.build(spec, defs, now:, lineage: nil)
        s = spec.to_h.transform_keys(&:to_s)
        d = nil
        if s["definition"]
          d = defs.modifiers[s["definition"].to_s] or raise ValidationError, "no modifier definition #{s['definition']}"
        end
        # Shared strings (the definitions' own), not one copy per modifier:
        # a world may hold hundreds of thousands of modifiers.
        target = RPG.check_choice(s["target"] || s["to"] || d&.target || "stat", MODIFIER_TARGETS, "target")
        target = MODIFIER_TARGETS[MODIFIER_TARGETS.index(target)]
        ref = (s["stat"] || s["resource"] || d&.stat).to_s
        stat = if target == "stat"
                 defs.stat(ref)&.id or raise ValidationError, "unknown statistic #{ref.inspect}"
               else
                 defs.resource(ref)&.id or raise ValidationError, "unknown resource #{ref.inspect}"
               end
        op = OPS[OPS.index(RPG.check_choice(s["op"] || d&.op || "add", OPS, "op"))]
        value = RPG.number(s.key?("value") ? s["value"] : d&.value, "value")
        check_value(op, value)
        category = (s["category"] || d&.category || "temporary").to_s
        raise ValidationError, "unknown source category #{category}" unless defs.sources.key?(category)

        category = -category
        source = -token(s["source"] || category, "source")
        stacking = (s["stacking"] || d&.stacking || defs.policy.default_stacking).to_s
        raise ValidationError, "unknown stacking policy #{stacking}" unless defs.stacking.key?(stacking)

        stacking = -stacking

        duration = s.key?("duration") ? s["duration"] : d&.duration
        duration = duration.nil? ? nil : RPG.number(duration, "duration")
        if duration && !duration.between?(0, MAX_DURATION)
          raise ValidationError, "duration must be 0-#{MAX_DURATION.to_i} seconds"
        end

        expires_at = s["expires_at"].nil? ? nil : RPG.number(s["expires_at"], "expires_at")
        expires_at ||= now + duration if duration
        default_persistence = d&.persistence || (expires_at ? "persistent" : "permanent")
        persistence = PERSISTENCE[PERSISTENCE.index(RPG.check_choice(s["persistence"] || default_persistence, PERSISTENCE, "persistence"))]
        priority = Integer(s["priority"] || d&.priority || 0, exception: false)
        raise ValidationError, "priority must be a whole number from -1000 to 1000" unless priority&.between?(-1000, 1000)

        id = token(s["id"] || default_id(d&.id, category, source, stat, target), "id")
        new(id: id, stat: stat, target: target, source: source, category: category, op: op, value: value, stacking: stacking,
            priority: priority, expires_at: expires_at, duration: duration, persistence: persistence,
            applied_at: now, definition: d&.id, lineage: persistence == "session" ? lineage : nil)
      end

      def self.default_id(definition, category, source, stat, target)
        base = "#{definition || category}:#{source}:#{stat}"
        target == "stat" ? base : "#{base}.#{target}"
      end

      # A stored modifier (from a save file). Lenient: nil when unusable.
      def self.from_h(h)
        return nil unless h.is_a?(Hash) && ID.match?(h["stat"].to_s)

        target = MODIFIER_TARGETS.include?(h["to"]) ? MODIFIER_TARGETS[MODIFIER_TARGETS.index(h["to"])] : "stat"
        id = h["id"] || default_id(h["def"], h["cat"], h["src"], h["stat"], target)
        op = h["op"].to_s
        value = Float(h["val"], exception: false)
        return nil unless TOKEN.match?(id.to_s) && OPS.include?(op) && value&.finite?

        exp = h["exp"] && Float(h["exp"], exception: false)
        per = PERSISTENCE.include?(h["per"]) ? h["per"] : (exp ? "persistent" : "permanent")
        new(id: id, stat: -h["stat"].to_s, target: target, source: -h["src"].to_s, category: -h["cat"].to_s, op: -op, value: value,
            stacking: -(h["stack"] || "stack").to_s, priority: h["pri"].to_i, expires_at: exp,
            duration: h["dur"] && h["dur"].to_f, persistence: per, applied_at: h["at"].to_f,
            definition: h["def"], lineage: h["ln"])
      end

      def initialize(id:, stat:, source:, target: "stat", category:, op:, value:, stacking:, priority:, expires_at:, duration:,
                     persistence:, applied_at:, definition:, lineage:)
        @id = -id.to_s
        @stat = -stat.to_s
        @target = target
        @key = target == "stat" ? @stat : -"#{target}:#{@stat}"
        @source = -source.to_s
        @category = category
        @op = op
        @value = value
        @stacking = stacking
        @priority = priority
        @expires_at = expires_at
        @duration = duration
        @persistence = persistence
        @applied_at = applied_at
        @definition = definition
        @lineage = lineage
        freeze
      end

      # What it applies to: the statistic id, or "max:health", "regen:health", "decay:health".
      attr_reader :key

      def expired?(now) = expires_at && expires_at <= now
      def saved? = persistence != "transient"
      def remaining(now) = expires_at && [expires_at - now, 0].max

      def with(**changes) = Modifier.new(**ATTRS.to_h { |a| [a, send(a)] }.merge(changes))

      # The saved form; defaults are left out (an id derived from its parts,
      # stacking "stack", priority 0, the persistence its expiry implies).
      def to_h
        h = { "stat" => stat, "src" => source, "cat" => category, "op" => op, "val" => value,
              "at" => applied_at.round(3) }
        h["to"] = target unless target == "stat"
        h["id"] = id unless id == Modifier.default_id(definition, category, source, stat, target)
        h["stack"] = stacking unless stacking == "stack"
        h["pri"] = priority unless priority.zero?
        h["exp"] = expires_at if expires_at
        h["dur"] = duration if duration
        h["per"] = persistence unless persistence == (expires_at ? "persistent" : "permanent")
        h["def"] = definition if definition
        h["ln"] = lineage if lineage
        h
      end

      # For displays and the studio.
      def describe(now = Time.now.to_f)
        { "id" => id, "stat" => stat, "target" => (target unless target == "stat"), "source" => source, "category" => category, "op" => op, "value" => value,
          "stacking" => stacking, "priority" => priority, "persistence" => persistence, "definition" => definition,
          "expires_in" => remaining(now)&.round(1) }.compact
      end

      def ==(other) = other.is_a?(Modifier) && other.to_h == to_h
      alias eql? ==
      def hash = to_h.hash
    end
  end
end
