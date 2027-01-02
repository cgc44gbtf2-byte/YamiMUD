# frozen_string_literal: true

module YamiMUD
  module Mapping
    # What map definitions are made of (docs/MAPPING.md): map spaces, layers,
    # marker types, markers, overlays, transport services and extra levels of
    # the world's hierarchy. Content packs declare them (Mapping::PackDSL),
    # builders keep the same fields as records in the Studio. All of it is
    # data; only an overlay or a marker may carry a pack's block.
    module Schema
      # The layers of the world, from the highest to the lowest. A room is on
      # one: its own map_layer, its map space's, its terrain's, or what its
      # flags say (a vehicle's interior, an indoor room), else the surface.
      # `order` sorts them; it is not a coordinate.
      LAYERS = {
        "interdimensional" => { "name" => "Interdimensional", "order" => 80, "color" => "bmagenta" },
        "space" => { "name" => "Space", "order" => 70, "color" => "white" },
        "orbit" => { "name" => "Orbit", "order" => 60, "color" => "bcyan" },
        "atmosphere" => { "name" => "Atmosphere", "order" => 50, "color" => "cyan" },
        "building" => { "name" => "Building interior", "order" => 20, "color" => "yellow" },
        "vehicle" => { "name" => "Vehicle interior", "order" => 15, "color" => "bwhite" },
        "surface" => { "name" => "Surface", "order" => 10, "color" => "green" },
        "water_surface" => { "name" => "Water surface", "order" => 0, "color" => "bblue" },
        "underwater" => { "name" => "Underwater", "order" => -10, "color" => "blue" },
        "subterranean" => { "name" => "Underground", "order" => -20, "color" => "magenta" }
      }.freeze

      # Kinds of place a map can mark. `symbol` is one ASCII character for
      # text maps, `icon` the character of the web client; `flags` are room
      # flags that put the marker there by themselves.
      MARKERS = {
        "shop" => { "name" => "Shop", "symbol" => "$", "icon" => "$", "color" => "byellow", "flags" => %w[shop] },
        "bank" => { "name" => "Bank", "symbol" => "B", "icon" => "¤", "color" => "yellow", "flags" => %w[bank] },
        "storage" => { "name" => "Storage", "symbol" => "S", "icon" => "▤", "color" => "white", "flags" => %w[storage warehouse vault] },
        "trainer" => { "name" => "Trainer", "symbol" => "T", "icon" => "⚑", "color" => "bcyan", "flags" => %w[trainer] },
        "quest" => { "name" => "Quests", "symbol" => "!", "icon" => "!", "color" => "byellow" },
        "crafting" => { "name" => "Crafting station", "symbol" => "C", "icon" => "⚒", "color" => "bwhite", "flags" => %w[workshop crafting forge] },
        "medical" => { "name" => "Medical care", "symbol" => "+", "icon" => "✚", "color" => "bred", "flags" => %w[infirmary healer hospital] },
        "tavern" => { "name" => "Tavern or inn", "symbol" => "I", "icon" => "☕", "color" => "bgreen", "flags" => %w[inn tavern] },
        "garage" => { "name" => "Garage or stable", "symbol" => "G", "icon" => "▣", "color" => "white", "flags" => %w[garage hangar stable shipyard] },
        "fuel" => { "name" => "Fuel or charging station", "symbol" => "F", "icon" => "⛽", "color" => "white", "flags" => %w[fuel_station charging_station] },
        "dock" => { "name" => "Dock", "symbol" => "D", "icon" => "⚓", "color" => "bblue", "flags" => %w[dock harbor pier] },
        "transport" => { "name" => "Transport", "symbol" => "P", "icon" => "⇄", "color" => "bcyan", "flags" => %w[transport station] },
        "resource" => { "name" => "Resource deposit", "symbol" => "o", "icon" => "◆", "color" => "cyan" },
        "property" => { "name" => "Your property", "symbol" => "H", "icon" => "⌂", "color" => "bgreen" },
        "headquarters" => { "name" => "Faction headquarters", "symbol" => "Q", "icon" => "♜", "color" => "bmagenta", "flags" => %w[headquarters] },
        "settlement" => { "name" => "Settlement", "symbol" => "O", "icon" => "◉", "color" => "bwhite", "flags" => %w[settlement] },
        "elite" => { "name" => "Strong enemy", "symbol" => "e", "icon" => "▲", "color" => "red", "flags" => %w[elite_lair] },
        "boss" => { "name" => "World boss", "symbol" => "X", "icon" => "☠", "color" => "bred", "flags" => %w[boss_lair] },
        "dungeon" => { "name" => "Dungeon entrance", "symbol" => "V", "icon" => "⛩", "color" => "magenta", "flags" => %w[dungeon dungeon_entrance] },
        "ruins" => { "name" => "Ruins", "symbol" => "R", "icon" => "⁂", "color" => "dim", "flags" => %w[ruins] },
        "landmark" => { "name" => "Landmark", "symbol" => "*", "icon" => "★", "color" => "byellow", "flags" => %w[landmark] },
        "objective" => { "name" => "Objective", "symbol" => "J", "icon" => "◎", "color" => "bred" },
        "danger" => { "name" => "Danger", "symbol" => "x", "icon" => "⚠", "color" => "bred", "flags" => %w[dangerous] },
        "place" => { "name" => "Place", "symbol" => "*", "icon" => "•", "color" => "white" }
      }.freeze

      # The one kind only players make: their own marks.
      PERSONAL = { "name" => "Your marker", "symbol" => "M", "icon" => "⚐", "color" => "bmagenta" }.freeze

      COLORS = Terrain::COLORS
      PATTERNS = %w[solid hatched dotted crossed outline].freeze
      # Who is shown a marker: those who have been to its room, or everyone
      # (its room then counts as known, so it can be travelled to by a known way).
      SHOWN = %w[visited everyone].freeze
      TRANSPORT_KINDS = %w[ferry carriage train tram ship boat aircraft airship portal elevator launch docking caravan shuttle other].freeze
      ID = /\A[a-z][a-z0-9_]{0,31}\z/
      MAX_STOPS = 32
      MAX_COORD = 1_000_000

      # Records of the Studio, and the attributes of the pack DSL.
      RECORD_TYPES = {
        "map_space" => { "name" => :string, "layer" => :id, "scale" => :string, "bounds" => :json, "floors" => :hash, "env" => :hash,
                         "layers" => :list, "inside" => :id, "description" => :text, "notes" => :text },
        "map_layer" => { "name" => :string, "order" => :int, "color" => :id, "description" => :text, "notes" => :text },
        "map_marker_type" => { "name" => :string, "symbol" => :string, "icon" => :string, "color" => :id, "flags" => :list, "notes" => :text },
        "map_marker" => { "name" => :string, "kind" => :id, "room" => :ref, "shown" => :id, "requires" => :list_text,
                          "description" => :text, "enabled" => :bool, "notes" => :text },
        "map_overlay" => { "name" => :string, "attribute" => :id, "ranges" => :json, "colors" => :hash, "patterns" => :hash,
                           "description" => :text, "live" => :bool, "notes" => :text },
        "transport_service" => { "name" => :string, "kind" => :id, "exit" => :string, "stops" => :refs, "loop" => :bool, "every" => :num, "boarding" => :num,
                                 "offset" => :num, "duration" => :num, "capacity" => :int, "fare" => :int, "currency" => :id,
                                 "treasury" => :string, "requires" => :list_text, "exempt" => :list_text, "movement" => :list, "description" => :text,
                                 "enabled" => :bool, "notes" => :text }
      }.freeze
      KINDS = RECORD_TYPES.keys.freeze

      module_function

      # Checks one definition; returns its fields, normalised.
      def check_record(type, data)
        case type
        when "map_space" then space(data)
        when "map_layer" then color!(data)
        when "map_marker_type" then marker_type(data)
        when "map_marker" then marker(data)
        when "map_overlay" then overlay(data)
        when "transport_service" then transport(data)
        else data
        end
      end

      # The pack DSL's attributes (symbols and Ruby values) as a record.
      def from_dsl(type, id, attrs)
        raise ValidationError, "#{type}: '#{id}' is not an identifier" unless ID.match?(id.to_s)

        Records.check(type, Gear.json_value(attrs, "#{type} #{id}"))
      rescue ValidationError => e
        raise ContentError, "#{type} #{id}: #{e.message}"
      end

      def color!(d)
        raise ValidationError, "color must be one of #{COLORS.join(', ')}" if d["color"] && !COLORS.include?(d["color"])

        d
      end

      def space(d)
        d["bounds"] = bounds(d["bounds"]) if d["bounds"]
        d["env"] = environment(d["env"]) if d["env"]
        if d["floors"]
          d["floors"] = d["floors"].to_h do |k, v|
            z = Integer(k.to_s, exception: false) or raise ValidationError, "floors: '#{k}' is not a floor number"
            [z.to_s, v.to_s.strip[0, 40]]
          end
        end
        d
      end

      # What is so everywhere in a space unless a zone, area or room says
      # otherwise: {"gravity" => 0, "oxygen" => 0}.
      def environment(hash)
        hash.to_h do |k, v|
          key = k.to_s
          raise ValidationError, "env: '#{key}' is not an attribute that can be inherited (#{(Attributes::INHERITABLE - %w[map_space]).join(', ')})" if !Attributes.inheritable?(key) || key == "map_space"

          [key, Attributes.check(key, v)]
        end.compact
      end

      # [x0, y0, x1, y1] or [x0, y0, z0, x1, y1, z1] => {"x" => [a, b], "y" =>, "z" =>}
      def bounds(list)
        if list.is_a?(Hash)
          out = list.slice("x", "y", "z")
          ok = !out.empty? && out.values.all? { |v| v.is_a?(Array) && v.size == 2 && v.all?(Integer) && v[0] <= v[1] }
          raise ValidationError, "bounds are {\"x\": [from, to], \"y\": [from, to], \"z\": [from, to]}" unless ok

          return out
        end
        n = Array(list).map { |v| Integer(v.to_s, exception: false) }
        raise ValidationError, "bounds are [x0, y0, x1, y1] or [x0, y0, z0, x1, y1, z1]" if n.any?(&:nil?) || ![4, 6].include?(n.size)

        half = n.size / 2
        keys = %w[x y z].first(half)
        keys.each_with_index.to_h { |k, i| [k, [n[i], n[i + half]].minmax] }
      end

      def marker_type(d)
        %w[symbol icon].each do |k|
          v = d[k] or next
          raise ValidationError, "#{k} must be one printable character" unless v.size == 1 && v.match?(/[[:print:]]/) && !"{}".include?(v)
        end
        raise ValidationError, "symbol must be an ASCII character (the icon may be any)" if d["symbol"] && !d["symbol"].ascii_only?

        color!(d)
      end

      def marker(d)
        d["shown"] ||= "visited"
        raise ValidationError, "shown must be #{SHOWN.join(' or ')}" unless SHOWN.include?(d["shown"])

        d["kind"] ||= "place"
        World::Movement.check_requirements!(d["requires"]) if d["requires"]
        d
      end

      def overlay(d)
        d["colors"]&.each_value { |c| raise ValidationError, "colors: #{c} is not a color (#{COLORS.join(', ')})" unless COLORS.include?(c.to_s) }
        d["patterns"]&.each_value { |p| raise ValidationError, "patterns: #{p} is not a pattern (#{PATTERNS.join(', ')})" unless PATTERNS.include?(p.to_s) }
        if d["attribute"] && !Attributes.known?(d["attribute"])
          raise ValidationError, "attribute #{d['attribute']} does not exist (#{Attributes::SCHEMA.keys.join(', ')})"
        end
        if d["ranges"]
          ok = d["ranges"].is_a?(Array) && d["ranges"].all? do |r|
            r.is_a?(Hash) && r["label"].is_a?(String) && (r["from"].nil? || r["from"].is_a?(Numeric)) && (r["color"].nil? || COLORS.include?(r["color"]))
          end
          raise ValidationError, "ranges are a list like [{\"from\": 0, \"label\": \"calm\", \"color\": \"blue\"}]" unless ok
        end
        d
      end

      def transport(d)
        d["kind"] ||= "other"
        raise ValidationError, "kind must be one of #{TRANSPORT_KINDS.join(', ')}" unless TRANSPORT_KINDS.include?(d["kind"])

        d["exit"] = Directions.normalize((d["exit"] || d["kind"]).to_s.downcase)
        raise ValidationError, "exit '#{d['exit']}' is not a valid exit name" unless Directions.valid_name?(d["exit"])

        stops = Array(d["stops"])
        raise ValidationError, "stops needs at least two rooms" if stops.size < 2
        raise ValidationError, "at most #{MAX_STOPS} stops" if stops.size > MAX_STOPS

        %w[every boarding offset duration].each { |k| raise ValidationError, "#{k} cannot be negative" if d[k].to_f.negative? }
        %w[capacity fare].each { |k| raise ValidationError, "#{k} cannot be negative" if d[k].to_i.negative? }
        if d["every"].to_f.positive?
          raise ValidationError, "boarding (how long it can be boarded) must be shorter than every" if d["boarding"] && d["boarding"].to_f > d["every"].to_f
          raise ValidationError, "every must be at least 5 seconds" if d["every"].to_f < 5
        end
        raise ValidationError, "duration must be at most #{World::Movement::MAX_TRAVEL_SECONDS} seconds" if d["duration"].to_f > World::Movement::MAX_TRAVEL_SECONDS

        d["movement"] = Array(d["movement"]).map { |x| x.to_s.downcase }.uniq if d["movement"]
        raise ValidationError, "movement: foot, any, or movement modes of vehicles and mounts" if d["movement"]&.any? { |x| !ID.match?(x) }

        World::Movement.check_requirements!(d["requires"]) if d["requires"]
        d
      end
    end
  end
end
