# frozen_string_literal: true

module YamiMUD
  # A builder-defined template from which item or NPC instances are spawned.
  # Data is a plain JSON hash, editable online without any code.
  class Prototype
    KINDS = %w[item npc].freeze
    DATA_KEYS = %w[name description keywords flags props capacity key behaviors contents routine route reactions
                   speed value faction greeting mind dialogue mechanism resource stats].freeze
    ROUTINE_KEYS = %w[routine route reactions].freeze
    # Fields with a checked shape (see Prototype.check_field).
    CHECKED_KEYS = %w[speed value faction greeting mind dialogue mechanism resource stats].freeze
    NPC_KEYS = (ROUTINE_KEYS + %w[speed faction greeting mind dialogue stats]).freeze
    ITEM_KEYS = %w[value mechanism resource].freeze

    # speed:    seconds an NPC takes per step when walking (0.5-60)
    # value:    base price of an item in the world currency (0-1e9)
    # faction:  faction record id an NPC belongs to
    # greeting: what an NPC says when talked to
    def self.check_field(key, value)
      case key
      when "speed"
        v = Float(value, exception: false)
        raise ValidationError, "speed is seconds per step (0.5-60)" unless v && v >= 0.5 && v <= 60

        v
      when "value"
        v = Integer(value, exception: false) || Float(value, exception: false)&.round
        raise ValidationError, "value is a whole number from 0 to 1000000000" unless v && v >= 0 && v <= 1_000_000_000

        v
      when "faction"
        raise ValidationError, "faction is a faction record id" unless value.is_a?(String) && Attributes::ID.match?(value)

        value
      when "greeting"
        raise ValidationError, "greeting is text" unless value.is_a?(String)

        value[0, 1000]
      when "mind" then AI::Spec.check(value)
      when "dialogue"
        raise ValidationError, "dialogue is a dialogue id" unless value.is_a?(String) && Attributes::ID.match?(value)

        value
      # A content-pack definition id, or the data itself.
      when "mechanism"
        value.is_a?(String) && Attributes::ID.match?(value) ? value : Interact::Specs.mechanism(value)
      when "resource"
        value.is_a?(String) && Attributes::ID.match?(value) ? value : Interact::Specs.resource(value)
      # Statistic defaults of spawned NPCs: {"strength": 40, "intelligence": null}
      # (null: this kind of NPC lacks the statistic). Which ids exist and their
      # ranges are checked by the validator against the definitions in force.
      when "stats"
        raise ValidationError, 'stats is an object like {"strength": 40}' unless value.is_a?(Hash)
        raise ValidationError, "stats has more than 64 entries" if value.size > 64

        value.to_h do |k, v|
          raise ValidationError, "stats: #{k} is not a statistic id" unless RPG::ID.match?(k.to_s)

          [k.to_s, v.nil? ? nil : RPG.number(v, "stats.#{k}")]
        end
      end
    end

    attr_reader :id, :kind, :data

    def self.from_h(h) = new(id: h.fetch("id"), kind: h.fetch("kind"), data: h["data"] || {})

    def initialize(id:, kind:, data: {})
      raise ValidationError, "invalid prototype id #{id.inspect}" unless ID.ref?(id.to_s)
      raise ValidationError, "prototype kind must be one of #{KINDS.join(', ')}" unless KINDS.include?(kind.to_s)

      @id = id.to_s
      @kind = kind.to_s
      @data = Props.check!(data).slice(*DATA_KEYS)
      (ROUTINE_KEYS + CHECKED_KEYS).each do |k|
        next unless @data.key?(k)

        @data[k] = CHECKED_KEYS.include?(k) ? Prototype.check_field(k, @data[k]) : RoutineRunner.check_data(k, @data[k])
      rescue ValidationError => e
        Log.warn("prototype #{@id}: #{k}: #{e.message}; ignored")
        @data.delete(k)
      end
    end

    def area_key = id.split(":", 2).first
    def name = data["name"] || id

    def []=(key, value)
      raise ValidationError, "unknown prototype field '#{key}'" unless DATA_KEYS.include?(key.to_s)
      raise ValidationError, "#{key} applies to npc prototypes" if NPC_KEYS.include?(key.to_s) && kind != "npc"
      raise ValidationError, "#{key} applies to item prototypes" if ITEM_KEYS.include?(key.to_s) && kind != "item"

      key = key.to_s
      if value.nil?
        @data.delete(key)
        return
      end
      value = Props.check!(value)
      value = RoutineRunner.check_data(key, value) if ROUTINE_KEYS.include?(key)
      value = Prototype.check_field(key, value) if CHECKED_KEYS.include?(key)
      @data[key] = value
    end

    def [](key) = @data[key.to_s]
    def dig(*keys) = @data.dig(*keys.map(&:to_s))

    def instantiate(spawned_by: nil)
      common = {
        name: name, description: data["description"] || "", keywords: data["keywords"],
        flags: data["flags"] || [], props: Props.deep_copy(data["props"] || {})
      }
      case kind
      when "item"
        Item.new(id: ID.generate("i"), proto_id: id, capacity: data["capacity"].to_i, key: data["key"],
                 spawned_by: spawned_by, **common)
      when "npc"
        Mobile.new(id: ID.generate("n"), proto_id: id, behaviors: Array(data["behaviors"]),
                   spawned_by: spawned_by, **common)
      end
    end

    def to_h = { "id" => id, "kind" => kind, "data" => data }
  end
end
