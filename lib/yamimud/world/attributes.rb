# frozen_string_literal: true

module YamiMUD
  # Schema of environmental and physical attributes. Rooms may set any of
  # them; zones and areas may set the inheritable ones, which flow down the
  # geographical hierarchy (see World::Inheritance).
  #
  # The engine gives these values no gameplay meaning beyond what it needs
  # itself (lighting for darkness, capacity for room limits, terrain for
  # movement cost and map symbols). Content packs read them through
  # `world.env(room)` and may add their own data in props.
  module Attributes
    SIZES = %w[tiny small medium large huge vast].freeze

    SCHEMA = {
      "terrain" => { type: :id, inherit: true, doc: "terrain id (see terrain definitions)" },
      "climate" => { type: :id, inherit: true, doc: "climate id driving weather" },
      "calendar" => { type: :id, inherit: true, doc: "calendar id driving time of day and seasons" },
      "lighting" => { type: :int, range: 0..100, inherit: true, doc: "fixed light level (0 dark .. 100 bright); unset = from time and weather" },
      "indoors" => { type: :bool, inherit: true, doc: "sheltered from sky and weather" },
      "temperature" => { type: :num, range: -273..1000, inherit: true, doc: "base temperature" },
      "elevation" => { type: :num, range: -100_000..100_000, inherit: true, doc: "height above reference level" },
      "size" => { type: :enum, values: SIZES, inherit: false, doc: "physical size" },
      "capacity" => { type: :int, range: 0..100_000, inherit: false, doc: "maximum occupants (players and NPCs); 0 = unlimited" },
      "visibility" => { type: :int, range: 0..100, inherit: true, doc: "how far one can see (0 none .. 100 clear)" },
      "cover" => { type: :int, range: 0..100, inherit: true, doc: "concealment offered" },
      "hazards" => { type: :list, inherit: :union, doc: "hazard ids present (data for content packs)" },
      "resources" => { type: :counts, inherit: false, doc: "resource id => amount" },
      "owner" => { type: :string, inherit: true, doc: "in-world owner (organisation, player, ...)" }
    }.freeze

    INHERITABLE = SCHEMA.select { |_, s| s[:inherit] }.keys.freeze
    ID = /\A[a-z][a-z0-9_]{0,31}\z/
    MAX_LIST = 32
    MAX_STRING = 80

    module_function

    def known?(key) = SCHEMA.key?(key.to_s)
    def inheritable?(key) = INHERITABLE.include?(key.to_s)

    # Validates and normalises one value; nil means "unset".
    def check(key, value)
      spec = SCHEMA[key.to_s] or raise ValidationError, "unknown attribute '#{key}' (known: #{SCHEMA.keys.join(', ')})"
      return nil if value.nil? || value == ""

      case spec[:type]
      when :id
        v = value.to_s.downcase
        raise ValidationError, "#{key} must be an identifier like 'forest'" unless ID.match?(v)

        v
      when :string
        v = value.to_s.strip
        raise ValidationError, "#{key} is too long" if v.size > MAX_STRING

        v
      when :bool
        return value if [true, false].include?(value)

        { "true" => true, "yes" => true, "on" => true, "1" => true,
          "false" => false, "no" => false, "off" => false, "0" => false }.fetch(value.to_s.downcase) do
          raise ValidationError, "#{key} must be yes or no"
        end
      when :int, :num
        n = spec[:type] == :int ? Integer(value.to_s, exception: false) : Float(value.to_s, exception: false)
        raise ValidationError, "#{key} must be a number" unless n

        n = n.to_i if spec[:type] == :num && n == n.to_i
        raise ValidationError, "#{key} must be within #{spec[:range]}" unless spec[:range].cover?(n)

        n
      when :enum
        v = value.to_s.downcase
        raise ValidationError, "#{key} must be one of #{spec[:values].join(', ')}" unless spec[:values].include?(v)

        v
      when :list
        list = value.is_a?(Array) ? value : value.to_s.split(/[\s,]+/)
        list = list.map { |x| x.to_s.downcase }.reject(&:empty?).uniq
        raise ValidationError, "#{key}: at most #{MAX_LIST} entries" if list.size > MAX_LIST
        raise ValidationError, "#{key} entries must be identifiers" unless list.all? { |x| ID.match?(x) }

        list.sort.freeze
      when :counts
        h = value.is_a?(Hash) ? value : value.to_s.split(/[\s,]+/).to_h { |pair| pair.split("=", 2) }
        out = h.to_h do |k, v|
          raise ValidationError, "#{key}: '#{k}' is not an identifier" unless ID.match?(k.to_s)

          n = Integer(v.to_s, exception: false) or raise ValidationError, "#{key}: #{k} needs a whole number"
          [k.to_s, n]
        end
        raise ValidationError, "#{key}: at most #{MAX_LIST} entries" if out.size > MAX_LIST

        out.freeze
      end
    end

    # Validates a whole attribute hash; `inheritable_only` for zones/areas.
    def check_hash(hash, inheritable_only: false)
      (hash || {}).each_with_object({}) do |(k, v), out|
        k = k.to_s
        raise ValidationError, "'#{k}' cannot be set on a zone or area (not inherited)" if inheritable_only && !inheritable?(k)

        value = check(k, v)
        out[k] = value unless value.nil?
      end
    end

    # Restrictions and room flags share one identifier format.
    def check_flags(list)
      Array(list).map(&:to_s).each do |f|
        raise ValidationError, "'#{f}' is not a valid flag" unless ID.match?(f)
      end.uniq.sort
    end

    # Rules: world-level settings for content packs (pvp, magic level, ...).
    def check_rules(hash)
      (hash || {}).to_h do |k, v|
        raise ValidationError, "rule '#{k}' is not an identifier" unless ID.match?(k.to_s)
        raise ValidationError, "rule #{k} must be a string, number or yes/no" unless [String, Integer, Float, TrueClass, FalseClass].any? { |c| v.is_a?(c) }

        [k.to_s, v.is_a?(String) ? v[0, MAX_STRING] : v]
      end
    end

    def parse_rule_value(text)
      case text.to_s.downcase
      when "true", "yes", "on" then true
      when "false", "no", "off" then false
      else Integer(text, exception: false) || Float(text, exception: false) || text.to_s
      end
    end
  end
end
