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
      "owner" => { type: :string, inherit: true, doc: "in-world owner (organisation, player, ...)" },
      # Maps (docs/MAPPING.md)
      "map_space" => { type: :id, inherit: true, doc: "map space the room is in (its own coordinates, bounds and floors)" },
      "map_layer" => { type: :id, inherit: true, doc: "environmental layer (surface, underwater, subterranean, orbit, ...)" },
      # Told and shown on maps. They do something to people and vehicles only
      # with environment definitions (docs/ENVIRONMENTS.md).
      "water_depth" => { type: :num, range: 0..100_000, inherit: true, doc: "depth of the water here, or how deep below its surface this is" },
      "current" => { type: :string, inherit: true, doc: "current of the water or air, e.g. 'north 2'" },
      "pressure" => { type: :num, range: 0..1_000_000, inherit: true, doc: "ambient pressure (1 = one atmosphere)" },
      "gravity" => { type: :num, range: 0..1000, inherit: true, doc: "gravity (1 = that of the Earth, 0 = weightless)" },
      "radiation" => { type: :num, range: 0..1_000_000, inherit: true, doc: "radiation level" },
      "oxygen" => { type: :num, range: 0..100, inherit: true, doc: "breathable oxygen in percent (100 = normal air)" },
      "atmosphere" => { type: :id, inherit: true, doc: "atmosphere definition (what the air is made of)" },
      "humidity" => { type: :num, range: 0..100, inherit: true, doc: "humidity in percent" },
      "wind" => { type: :string, inherit: true, doc: "wind, e.g. 'west 40' (from where it pushes to, km/h)" },
      "toxicity" => { type: :num, range: 0..100, inherit: true, doc: "poison in the air or water (0 none .. 100)" },
      "corrosion" => { type: :num, range: 0..100, inherit: true, doc: "how strongly it eats at things (0 none .. 100)" },
      "salinity" => { type: :num, range: 0..400, inherit: true, doc: "salt in the water (35 = the sea)" },
      "waves" => { type: :num, range: 0..20, inherit: true, doc: "height of the waves in meters" },
      "turbidity" => { type: :num, range: 0..100, inherit: true, doc: "how cloudy the water is (0 clear .. 100)" }
    }.freeze

    # Attributes that came with 1.1.4. They are saved beside the others, in a
    # part of the document that earlier versions pass over, so that a game can
    # go back to one (docs/MAPPING.md, "Upgrading").
    MAPPING = %w[map_space map_layer water_depth current pressure gravity radiation oxygen].freeze
    # Those that came with 1.1.5. 1.1.4 refuses a document that has them among
    # its own, so they are saved in the copy (COPY) alone.
    ENVIRONMENT = %w[atmosphere humidity wind toxicity corrosion salinity waves turbidity].freeze
    NEWER = (MAPPING + ENVIRONMENT).freeze
    INHERITABLE = SCHEMA.select { |_, s| s[:inherit] }.keys.freeze
    ID = /\A[a-z][a-z0-9_]{0,31}\z/
    MAX_LIST = 32
    MAX_STRING = 80

    module_function

    def known?(key) = SCHEMA.key?(key.to_s)
    def inheritable?(key) = INHERITABLE.include?(key.to_s)

    # [the attributes every version knows, those of 1.1.4, the copy of all
    # newer ones], for saving.
    def split(hash)
      return [hash, nil, nil] if hash.none? { |k, _| NEWER.include?(k) }

      own = hash.slice(*MAPPING)
      [hash.except(*NEWER), own.empty? ? nil : own, hash.slice(*NEWER)]
    end

    # Versions before 1.1.4 leave out "map" and "env_map" when they save a
    # room, area or zone. What was in them is therefore kept a second time
    # among its props, which every version keeps, under this name (1.1.5). It
    # is taken out again when read: builders and packs never see it.
    COPY = "map_attrs"

    # The attributes of a saved room ("attrs" and "map"), area or zone ("env"
    # and "env_map"). What 1.1.4 knows counts from the copy only where the
    # original is missing.
    def read(doc, older, newer)
      kept = copied(doc["props"].is_a?(Hash) ? doc["props"][COPY] : nil)
      own = doc[newer].is_a?(Hash) ? doc[newer].merge(kept&.slice(*ENVIRONMENT) || {}) : kept
      own ? (doc[older] || {}).merge(own) : doc[older] || {}
    end

    # (someone may have edited it as an ordinary property meanwhile: what is
    # not valid is left out, and the rest of the world loads)
    def copied(copy)
      return nil unless copy.is_a?(Hash)

      copy.select do |k, v|
        NEWER.include?(k) && !check(k, v).nil?
      rescue ValidationError => e
        Log.warn("#{COPY}: #{e.message}; left out")
        false
      end
    end

    # A document's props without the copy, and with it for saving.
    def bare(props) = props.is_a?(Hash) && props.key?(COPY) ? props.except(COPY) : props || {}
    def with_copy(props, newer) = newer ? props.merge(COPY => newer) : props

    # A whole area or geography document to be read. An earlier version than
    # 1.1.4 leaves none of the originals in it. So where one is left, 1.1.4 or
    # later saved the document, and an entry with only the copy is one whose
    # attributes were taken away since (1.1.4 does not know of the copies).
    def settled(doc)
      return doc unless doc.is_a?(Hash)

      parts = { "rooms" => "map", "zones" => "env_map" }.filter_map { |k, newer| [k, newer, doc[k]] if doc[k].is_a?(Array) }
      return doc unless doc["env_map"].is_a?(Hash) || parts.any? { |_, newer, l| l.any? { |x| x.is_a?(Hash) && x[newer].is_a?(Hash) } }

      parts.reduce(settle(doc, "env_map")) do |d, (k, newer, l)|
        l.any? { |x| outdated?(x, newer) } ? d.merge(k => l.map { |x| settle(x, newer) }) : d
      end
    end

    def outdated?(doc, newer)
      copy = doc.is_a?(Hash) && !doc[newer].is_a?(Hash) && doc["props"].is_a?(Hash) && doc["props"][COPY]
      copy.is_a?(Hash) && MAPPING.any? { |k| copy.key?(k) }
    end

    def settle(doc, newer)
      return doc unless outdated?(doc, newer)

      rest = doc["props"][COPY].slice(*ENVIRONMENT)
      doc.merge("props" => rest.empty? ? bare(doc["props"]) : doc["props"].merge(COPY => rest))
    end

    # Was it saved without the copy (by 1.1.4)?
    def uncopied?(doc, newer) = doc[newer].is_a?(Hash) && !(doc["props"].is_a?(Hash) && doc["props"].key?(COPY))

    # The fields in which two saved documents differ. Of the copy only what
    # is nowhere else counts, as "environment".
    def changed_fields(one, other)
      list = (one.keys | other.keys).reject { |k| k == "props" ? bare(one[k]) == bare(other[k]) : one[k] == other[k] }
      a, b = [one, other].map { |d| (c = d["props"].is_a?(Hash) && d["props"][COPY]).is_a?(Hash) ? c.slice(*ENVIRONMENT) : {} }
      a == b ? list : list + ["environment"]
    end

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
