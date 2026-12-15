# frozen_string_literal: true

module YamiMUD
  # A builder-defined template from which item or NPC instances are spawned.
  # Data is a plain JSON hash, editable online without any code.
  class Prototype
    KINDS = %w[item npc vehicle].freeze
    DATA_KEYS = %w[name description keywords flags props capacity key behaviors contents routine route reactions
                   speed value faction greeting mind dialogue mechanism resource stats resources gear
                   layout loot equip combat stat_profile vehicle appearance writable deposit reveals].freeze
    ROUTINE_KEYS = %w[routine route reactions].freeze
    # Fields with a checked shape (see Prototype.check_field).
    CHECKED_KEYS = %w[speed value faction greeting mind dialogue mechanism resource stats resources gear layout loot
                      equip combat stat_profile vehicle appearance writable deposit reveals].freeze
    NPC_KEYS = (ROUTINE_KEYS + %w[speed faction greeting mind dialogue]).freeze
    ITEM_KEYS = %w[value mechanism resource gear writable deposit reveals].freeze
    # Fields NPCs and vehicles share (statistics, resources, equipment, combat).
    BODY_KEYS = %w[stats resources layout loot equip combat stat_profile].freeze
    # Mount and vehicle data (docs/VEHICLES.md): NPC mounts and vehicles.
    VEHICLE_KEYS = %w[vehicle].freeze

    # speed:    seconds an NPC takes per step when walking (0.5-60)
    # value:    base price of an item in the world currency (0-1e9)
    # faction:  faction record id an NPC belongs to
    # greeting: what an NPC says when talked to
    def self.check_field(key, value)
      case key
      when "appearance" then Appearance.check_proto!(value) # (any kind: NPCs, vehicles, worn items)
      # Books, letters, scrolls, signs (docs/NOTES.md#documents).
      when "writable" then Notes.check_writable!(value)
      # An object that is a resource deposit, and a map or report that
      # reveals deposits (docs/EXTRACTION.md).
      when "deposit" then Extraction.check_object_deposit!(value)
      when "reveals" then Extraction.check_reveals!(value)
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
      # Equipment (docs/EQUIPMENT.md): an item prototype's equipment and
      # crafting data; an NPC's body layout, loot table and the items it
      # is spawned wearing.
      when "gear" then Gear.check_item!(value)
      # Combat (docs/COMBAT.md): an NPC's behavior, anatomy, natural
      # weapons, actions, death and reward policies, protection, scale.
      when "combat" then Combat.check_proto!(value)
      when "layout", "loot", "stat_profile" then Gear.id!(value, key)
      # A mount's or vehicle's data, checked in shape here (references when
      # definitions are validated).
      when "vehicle" then Vehicles.check_proto!(value)
      when "equip"
        list = Array(value).map { |r| r.to_s.downcase }
        bad = list.reject { |r| ID.ref?(r) }
        raise ValidationError, "equip lists item prototype ids (area:key): #{bad.join(', ')}" unless bad.empty?
        raise ValidationError, "equip lists at most 32 items" if list.size > 32

        list
      # Resources of spawned NPCs (Universal Resource System):
      # {"health": {"max": 200, "start": "full"}, "stamina": 50, "energy": null}
      # A number is the maximum; null: this kind of NPC lacks the resource.
      when "resources"
        raise ValidationError, 'resources is an object like {"health": {"max": 200}}' unless value.is_a?(Hash)
        raise ValidationError, "resources has more than 64 entries" if value.size > 64

        value.to_h do |k, v|
          raise ValidationError, "resources: #{k} is not a resource id" unless RPG::ID.match?(k.to_s)

          out = case v
                when nil then nil
                when Hash
                  bad = v.keys.map(&:to_s) - %w[max start]
                  raise ValidationError, "resources.#{k}: only max and start" unless bad.empty?

                  h = {}
                  h["max"] = RPG.number(v["max"] || v[:max], "resources.#{k}.max") if v.key?("max") || v.key?(:max)
                  raise ValidationError, "resources.#{k}.max must be positive" if h["max"] && !h["max"].positive?

                  st = (v["start"] || v[:start])&.to_s
                  if st
                    raise ValidationError, "resources.#{k}.start: full, N% or a number" unless st == "full" || st.match?(/\A\d+(\.\d+)?%\z/) || Float(st, exception: false)

                    h["start"] = st
                  end
                  h
                else
                  m = RPG.number(v, "resources.#{k}")
                  raise ValidationError, "resources.#{k} must be positive" unless m.positive?

                  m
                end
          [k.to_s, out]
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
      raise ValidationError, "#{key} applies to npc and vehicle prototypes" if BODY_KEYS.include?(key.to_s) && kind == "item"
      raise ValidationError, "#{key} applies to npc and vehicle prototypes" if VEHICLE_KEYS.include?(key.to_s) && kind == "item"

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
      when "vehicle"
        Vehicle.new(id: ID.generate("v"), proto_id: id, capacity: data["capacity"].to_i, spawned_by: spawned_by, **common)
      end
    end

    def to_h = { "id" => id, "kind" => kind, "data" => data }
  end
end
