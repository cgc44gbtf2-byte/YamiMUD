# frozen_string_literal: true

module YamiMUD
  # Builder-authored data records: shops, quests, factions, world events and
  # templates. They are validated data; the engine runs world events, shops,
  # factions and quests itself (see Gameplay) and exposes all records to
  # content packs (api.records). Content packs may declare further record
  # types:
  #
  #   record_type :bounty do
  #     fields target: :ref, reward: :int, notes: :text
  #   end
  #
  # Records live in an area (id "area:key") or a zone, or globally.
  module Records
    FIELD_TYPES = %i[string text id ref list bool int num enum hash refs json actions].freeze

    BUILTIN = {
      "shop" => { "name" => :string, "keeper" => :ref, "room" => :ref, "sells" => :refs, "buys" => :list,
                  "markup" => :num, "markdown" => :num, "hours" => :string, "currency" => :id,
                  "faction" => :id, "min_standing" => :int, "stock" => :hash, "unlimited" => :bool,
                  "max_stock" => :int, "restock_every" => :num, "restock_amount" => :int, "wallet" => :int,
                  "delivery" => :ref, # (vehicles bought here wait in that room)
                  "budget" => :int, "dynamic" => :bool, "elasticity" => :num, "repairs" => :bool,
                  "repair_markup" => :num, "appraises" => :bool, "crafts" => :list, "craft_fee" => :int,
                  # 0.20 economy (docs/ECONOMY.md, Merchants)
                  "kind" => :string, "owner" => :string, "treasury" => :string, "refuse" => :list, "requires" => :list_text,
                  "wholesale" => :hash, "discounts" => :json, "pricing" => :string, "price_min" => :num, "price_max" => :num,
                  "sensitivity" => :num, "max_move" => :num, "target" => :int, "instances" => :bool, "max_instances" => :int,
                  "buyback" => :int, "haggle" => :num, "tax_exempt" => :bool, "consignment" => :num, "orders" => :bool,
                  "notes" => :text },
      "quest" => { "name" => :string, "giver" => :ref, "summary" => :text, "steps" => :list_text,
                   "objectives" => :list_text, "requires" => :list_text, "rewards" => :hash, "repeatable" => :bool,
                   "reset" => :num, "branch" => :id, "branch_lock" => :id, "notes" => :text },
      "faction" => { "name" => :string, "description" => :text, "home" => :id, "allies" => :list,
                     "rivals" => :list, "ranks" => :list_text, "notes" => :text },
      "event" => { "name" => :string, "schedule" => :string, "scope" => :id, "action" => :id,
                   "message" => :text, "params" => :hash, "enabled" => :bool },
      "template" => { "kind" => :id, "data" => :hash, "notes" => :text },
      "condition_type" => { "name" => :string, "interval" => :num, "decay" => :num, "spread" => :num, "spread_loss" => :num,
                            "min_spread" => :num, "grows_with" => :list, "suppressed_by" => :list, "interaction" => :num,
                            "blocked_by" => :list, "recovery" => :id, "recovery_seconds" => :num, "danger" => :num,
                            "notes" => :text },
      "dialogue" => { "name" => :string, "start" => :id, "nodes" => :hash, "notes" => :text, "layout" => :hash },
      # (1.3.0) docs/CONDITIONS.md, docs/TRIGGERS.md, docs/TIMERS.md
      "condition" => { "name" => :string, "when" => :text, "message" => :text, "hidden" => :bool, "notes" => :text },
      "trigger" => { "name" => :string, "target" => :string, "on" => :id, "match" => :hash, "who" => :string, "if" => :text,
                     "require" => :text, "deny" => :text, "do" => :actions, "priority" => :int, "chance" => :num,
                     "cooldown" => :num, "limit" => :int, "per" => :string, "enabled" => :bool, "owner" => :string, "notes" => :text },
      "timer" => { "name" => :string, "target" => :string, "after" => :num, "every" => :num, "times" => :int, "jitter" => :num,
                   "start" => :string, "if" => :text, "do" => :actions, "downtime" => :string, "catch_up" => :int,
                   "enabled" => :bool, "owner" => :string, "notes" => :text }
    }.freeze

    MAX_TEXT = 4000
    MAX_STRING = 120
    MAX_LIST = 64
    @custom = {}

    class << self
      # Content packs' record types (replaced on every content load).
      def custom=(types)
        @custom = types.to_h { |name, fields| [name.to_s, fields.to_h { |k, v| [k.to_s, v.to_sym] }] }.freeze
      end

      def types = BUILTIN.merge(RPG::RECORD_TYPES).merge(Gear::RECORD_TYPES).merge(Combat::RECORD_TYPES).merge(Vehicles::RECORD_TYPES).merge(Economy::RECORD_TYPES).merge(Appearance::RECORD_TYPES).merge(Companions::RECORD_TYPES).merge(Parties::RECORD_TYPES).merge(Notes::RECORD_TYPES).merge(Extraction::RECORD_TYPES).merge(Territory::RECORD_TYPES).merge(Property::RECORD_TYPES).merge(Warfare::RECORD_TYPES).merge(Construction::RECORD_TYPES).merge(Achievements::RECORD_TYPES).merge(Presentation::RECORD_TYPES).merge(Mapping::Schema::RECORD_TYPES).merge(Environs::RECORD_TYPES).merge(@custom)
      def type?(type) = types.key?(type.to_s)
      def fields(type) = types.fetch(type.to_s) { raise ValidationError, "unknown record type '#{type}' (#{types.keys.join(', ')})" }

      def check(type, data)
        spec = fields(type)
        raise ValidationError, "record must be an object" unless data.is_a?(Hash)

        out = data.each_with_object({}) do |(k, v), o|
          ftype = spec[k.to_s] or raise ValidationError, "#{type} has no field '#{k}' (fields: #{spec.keys.join(', ')})"
          value = field(ftype, k, v)
          o[k.to_s] = value unless value.nil?
        end
        return RPG.check_record(type.to_s, out) if RPG::RECORD_TYPES.key?(type.to_s)
        return Gear.check_record(type.to_s, out) if Gear::RECORD_TYPES.key?(type.to_s)
        return Combat.check_record(type.to_s, out) if Combat::RECORD_TYPES.key?(type.to_s)
        return Vehicles.check_record(type.to_s, out) if Vehicles::RECORD_TYPES.key?(type.to_s)
        return Economy.check_record(type.to_s, out) if Economy::RECORD_TYPES.key?(type.to_s)
        return Appearance.check_record(type.to_s, out) if Appearance::RECORD_TYPES.key?(type.to_s)
        return Presentation.check_record(type.to_s, out) if Presentation::RECORD_TYPES.key?(type.to_s)
        return Companions.check_record(type.to_s, out) if Companions::RECORD_TYPES.key?(type.to_s)
        return Parties.check_record(type.to_s, out) if Parties::RECORD_TYPES.key?(type.to_s)
        return Notes.check_record(type.to_s, out) if Notes::RECORD_TYPES.key?(type.to_s)
        return Extraction.check_record(type.to_s, out) if Extraction::RECORD_TYPES.key?(type.to_s)
        return Territory.check_record(type.to_s, out) if Territory::RECORD_TYPES.key?(type.to_s)
        return Property.check_record(type.to_s, out) if Property::RECORD_TYPES.key?(type.to_s)
        return Warfare.check_record(type.to_s, out) if Warfare::RECORD_TYPES.key?(type.to_s)
        return Construction.check_record(type.to_s, out) if Construction::RECORD_TYPES.key?(type.to_s)
        return Achievements.check_record(type.to_s, out) if Achievements::RECORD_TYPES.key?(type.to_s)
        return Mapping::Schema.check_record(type.to_s, out) if Mapping::Schema::RECORD_TYPES.key?(type.to_s)
        return Environs.check_record(type.to_s, out) if Environs::RECORD_TYPES.key?(type.to_s)

        BUILTIN.key?(type.to_s) ? Gameplay::Rules.check_record(type.to_s, out) : out
      end

      # Coerces builder input (a string) or stored JSON into a field value.
      def field(ftype, name, v)
        return nil if v.nil? || v == ""

        case ftype
        when :string then v.to_s.strip[0, MAX_STRING]
        when :text then v.to_s[0, MAX_TEXT]
        when :id
          s = v.to_s.downcase
          raise ValidationError, "#{name} must be an identifier" unless Attributes::ID.match?(s)

          s
        when :ref
          s = v.to_s.downcase
          raise ValidationError, "#{name} must be an id like area:key" unless ID.ref?(s) || ID.key?(s)

          s
        when :refs, :list
          list = v.is_a?(Array) ? v : v.to_s.split(/[\s,]+/)
          list = list.map { |x| x.to_s.downcase }.reject(&:empty?).uniq.first(MAX_LIST)
          bad = list.reject { |x| ftype == :refs ? ID.ref?(x) : Attributes::ID.match?(x) || ID.ref?(x) }
          raise ValidationError, "#{name}: invalid entries #{bad.join(', ')}" unless bad.empty?

          list
        when :list_text
          list = v.is_a?(Array) ? v : v.to_s.split("|")
          long = name.to_s == "requires" && list.find { |x| x.to_s.strip.length > Conditions::Expression::MAX_LENGTH }
          raise ValidationError, "#{name}: a condition is longer than #{Conditions::Expression::MAX_LENGTH} characters" if long

          # (a condition cut short would ask something else)
          list.map { |x| x.to_s.strip[0, name.to_s == "requires" ? Conditions::Expression::MAX_LENGTH : MAX_STRING] }.reject(&:empty?).first(MAX_LIST)
        when :actions # what triggers and timers do: kept as text, one each
          Triggers::Actions.parse(v, area: :any).map { |h| Triggers::Actions.write(h) }
        when :bool then Attributes.check("indoors", v) # same yes/no parsing
        when :int
          Integer(v.to_s, exception: false) || raise(ValidationError, "#{name} must be a whole number")
        when :num
          Float(v.to_s, exception: false)&.then { |f| f == f.to_i ? f.to_i : f } ||
            raise(ValidationError, "#{name} must be a number")
        when :hash
          h = v.is_a?(Hash) ? v : parse_json(name, v)
          Props.check!(h)
        when :json # an object or a list (equipment definitions)
          j = v.is_a?(String) ? parse_any_json(name, v) : v
          raise ValidationError, "#{name} must be a JSON object or list" unless j.is_a?(Hash) || j.is_a?(Array)

          Gear.json_value(j, name)
        else raise ValidationError, "#{name}: unsupported field type #{ftype}"
        end
      end

      def parse_any_json(name, text)
        JSON.parse(text.to_s, max_nesting: 16)
      rescue JSON::ParserError
        raise ValidationError, "#{name} must be JSON, e.g. [{\"item\": \"area:key\"}]"
      end

      def parse_json(name, text)
        h = JSON.parse(text.to_s, max_nesting: 16)
        raise ValidationError, "#{name} must be a JSON object" unless h.is_a?(Hash)

        h
      rescue JSON::ParserError
        raise ValidationError, "#{name} must be a JSON object, e.g. {\"gold\": 10}"
      end

      # { type => { id => record } } from storage. Unknown types are kept
      # verbatim (a pack that defined them may be temporarily disabled).
      def check_all(h)
        h.to_h do |type, recs|
          recs = recs.is_a?(Hash) ? recs : {}
          [type.to_s, type?(type) ? recs.to_h { |id, r| [id.to_s, safe_check(type, id, r)] } : recs]
        end
      end

      def safe_check(type, id, rec)
        check(type, rec)
      rescue ValidationError => e
        Log.warn("record #{type}/#{id}: #{e.message}; kept unvalidated")
        rec
      end
    end
  end

  # Terrain types. Defined by content packs (with optional hooks):
  #
  #   terrain :forest do
  #     name "Forest"; symbol "f"; color "green"
  #     movement_cost 2; travel_time 1.5
  #     lighting -20; visibility 50; cover 40; temperature -2
  #     hazards :thorns; requires :none
  #   end
  #
  # or by builders as data (tedit), which cannot carry hooks.
  module Terrain
    FIELDS = {
      "name" => :string, "symbol" => :symbol, "color" => :id, "movement_cost" => :num, "travel_time" => :num,
      "lighting" => :int, "visibility" => :int, "cover" => :int, "temperature" => :num, "indoors" => :bool,
      "hazards" => :list, "requires" => :list, "flags" => :list, "description" => :text,
      "layer" => :layer # (the map layer of rooms of this terrain: docs/MAPPING.md)
    }.freeze
    DEFAULT = { "name" => "Default", "symbol" => ".", "movement_cost" => 1, "travel_time" => 0 }.freeze
    COLORS = %w[red green yellow blue magenta cyan white black bred bgreen byellow bblue bmagenta bcyan bwhite dim].freeze

    Info = Struct.new(:id, :name, :symbol, :color, :movement_cost, :travel_time, :lighting, :visibility, :cover,
                      :temperature, :indoors, :hazards, :requires, :flags, :description, :layer, :definition,
                      keyword_init: true)

    module_function

    def check_data(id, data)
      raise ValidationError, "terrain id must be an identifier" unless Attributes::ID.match?(id.to_s)

      (data || {}).each_with_object({}) do |(k, v), out|
        type = FIELDS[k.to_s] or raise ValidationError, "terrain has no field '#{k}' (fields: #{FIELDS.keys.join(', ')})"
        out[k.to_s] = coerce(type, k, v) unless v.nil? || v == ""
      end
    end

    def coerce(type, name, v)
      case type
      when :symbol
        s = v.to_s
        raise ValidationError, "symbol must be one printable character" unless s.size == 1 && s.match?(/[[:print:]]/) && s != "{"

        s
      when :layer
        s = v.to_s.downcase
        raise ValidationError, "layer must be an identifier" unless Attributes::ID.match?(s)

        s
      when :id
        s = v.to_s.downcase
        raise ValidationError, "color must be one of #{COLORS.join(', ')}" unless COLORS.include?(s)

        s
      when :int then Integer(v.to_s, exception: false)&.clamp(-100, 100) || raise(ValidationError, "#{name} must be a whole number")
      when :num
        f = Float(v.to_s, exception: false) or raise ValidationError, "#{name} must be a number"
        raise ValidationError, "#{name} cannot be negative" if f.negative? && %w[movement_cost travel_time].include?(name.to_s)

        f == f.to_i ? f.to_i : f
      when :bool then Attributes.check("indoors", v)
      else Records.field(type, name, v)
      end
    end

    # Merged view of a terrain id: DSL definition first, builder data next.
    def info(id, content:, geography:)
      id = id.to_s
      defn = content&.get(:terrain, id)
      data = if defn
               check_data(id, defn.attributes.transform_keys(&:to_s).slice(*FIELDS.keys))
             else
               geography&.terrains&.[](id)
             end
      return nil if data.nil? && id != "default"

      d = DEFAULT.merge(data || {})
      Info.new(id: id, name: d["name"] || id.capitalize, symbol: d["symbol"] || ".", color: d["color"],
               movement_cost: d["movement_cost"] || 1, travel_time: d["travel_time"] || 0,
               lighting: d["lighting"], visibility: d["visibility"], cover: d["cover"],
               temperature: d["temperature"], indoors: d["indoors"], hazards: d["hazards"] || [],
               requires: d["requires"] || [], flags: d["flags"] || [], description: d["description"], layer: d["layer"],
               definition: defn).freeze
    end
  end
end
