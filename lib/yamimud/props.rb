# frozen_string_literal: true

module YamiMUD
  # Free-form, JSON-safe property bags.
  #
  # Every entity carries a `props` hash that content packs use to store their
  # own data (statistics, quest flags, cooldowns, ...) without the engine
  # knowing what it means. Values are restricted to JSON types so they always
  # persist safely and can never smuggle Ruby objects into save files.
  module Props
    MAX_DEPTH = 16
    MAX_STRING = 65_536

    module_function

    def check!(value, depth = 0)
      raise ValidationError, "property nesting too deep" if depth > MAX_DEPTH

      case value
      when nil, true, false, Integer then value
      when String
        raise ValidationError, "property string too long" if value.length > MAX_STRING

        value
      when Float
        raise ValidationError, "property number must be finite" unless value.finite?

        value
      when Symbol then value.to_s
      when Array then value.map { |v| check!(v, depth + 1) }
      when Hash then value.each_with_object({}) { |(k, v), h| h[k.to_s] = check!(v, depth + 1) }
      else raise ValidationError, "unsupported property type: #{value.class}"
      end
    end

    # Parses builder-typed literals: JSON values (42, true, "text", [1,2],
    # {"a":1}) are decoded, anything else is taken as a plain string.
    def parse_literal(text)
      text = text.to_s.strip
      value = begin
        JSON.parse(text, max_nesting: MAX_DEPTH)
      rescue JSON::ParserError
        text
      end
      check!(value)
    end

    def deep_copy(value) = JSON.parse(JSON.generate(check!(value)))

    # Validates and deep-freezes a value for storage in an entity. Frozen
    # values cannot be mutated in place (`entity[:list] << x` raises), so
    # every change goes through a setter that marks the owner dirty.
    def stored(value) = deep_freeze(check!(value))

    def deep_freeze(value)
      case value
      when Array then value.each { |v| deep_freeze(v) }
      when Hash then value.each_value { |v| deep_freeze(v) }
      end
      value.freeze
    end
  end
end
