# frozen_string_literal: true

module YamiMUD
  # Environments (1.1.5, docs/ENVIRONMENTS.md): what a place is like to be in
  # (land, water, the deep, air, orbit, space, a sealed ship), how one gets
  # about there, what it does to people without protection, and what hulls and
  # life support make of it.
  #
  # One framework for all of them, on top of what the engine has: a room's
  # attributes and their inheritance say what a place is like, its map layer
  # what kind of place it is, resources and combat states carry the effects,
  # equipment and skills protect, vehicles stay vehicles. Everything is a
  # definition of a content pack or a builder's record. Without definitions
  # the system is dormant: attributes are shown on maps and do nothing.
  module Environs
    # What definitions are made of. Packs declare them (Environs::PackDSL),
    # builders keep the same fields as global records in the Studio.
    module Schema
      # What surrounds one in a place.
      MEDIA = %w[ground water underwater air space].freeze
      # The mechanics a game can switch off one by one (config environments.*).
      SYSTEMS = %w[aquatic aviation space oxygen atmosphere gravity radiation pressure temperature buoyancy flooding
                   vehicle_damage life_support combat].freeze
      # How far an exposure may go: only words, also weaker statistics and
      # spent resources, also damage, also death.
      SEVERITIES = %w[warn penalty damage death].freeze
      SINKING = %w[event strand wreck destroy].freeze
      ID = /\A[a-z][a-z0-9_]{0,31}\z/
      MAX_STAGES = 12

      RECORD_TYPES = {
        "environment_type" => { "name" => :string, "description" => :text, "medium" => :id, "env" => :hash, "needs" => :list, "refuse" => :string,
                                "warning" => :string, "sealed" => :bool, "system" => :id, "order" => :int, "notes" => :text },
        "atmosphere" => { "name" => :string, "description" => :text, "composition" => :hash, "breath" => :id, "env" => :hash, "warning" => :string,
                          "order" => :int, "notes" => :text },
        "gravity_profile" => { "name" => :string, "description" => :text, "min" => :num, "max" => :num, "needs" => :list, "refuse" => :string,
                               "cost" => :num, "time" => :num, "melee" => :num, "recoil" => :num, "range" => :num, "falls" => :num,
                               "message" => :string, "order" => :int, "notes" => :text },
        "movement_capability" => { "name" => :string, "description" => :text, "verb" => :string, "media" => :list, "types" => :list, "terrains" => :list,
                                   "satisfies" => :list, "requires" => :json, "everyone" => :bool, "untrained" => :hash, "skill" => :id, "skill_speed" => :num,
                                   "cost" => :hash, "speed" => :num, "max_depth" => :num, "depth_skill" => :num, "max_altitude" => :num,
                                   "altitude_skill" => :num, "pressure" => :json, "gravity" => :json, "load" => :num, "lifts" => :bool, "glides" => :bool,
                                   "gait" => :bool, "system" => :id, "order" => :int, "notes" => :text },
        "exposure" => { "name" => :string, "description" => :text, "system" => :id, "when" => :hash, "measure" => :hash, "protect" => :id, "delay" => :num,
                        "uses" => :hash, "accumulate" => :hash, "stages" => :json, "severity" => :id, "message" => :string, "ends" => :string,
                        "enabled" => :bool, "order" => :int, "notes" => :text },
        "environment_trait" => { "name" => :string, "description" => :text, "when" => :json, "breathes" => :list, "grants" => :list, "protects" => :hash,
                                 "blocks" => :hash, "immune" => :list, "buoyancy" => :num, "swim" => :num, "order" => :int, "notes" => :text },
        "hull_profile" => { "name" => :string, "description" => :text, "media" => :list, "max_depth" => :num, "crush" => :num, "max_altitude" => :num,
                            "min_speed" => :num, "glides" => :bool, "hovers" => :bool, "vertical" => :bool, "draft" => :num, "max_waves" => :num, "max_wind" => :num, "sail" => :num,
                            "buoyancy" => :num, "leak" => :num, "breach_at" => :num, "pumps" => :num, "ballast" => :num, "list_at" => :num,
                            "sink_at" => :num, "sinks" => :id, "compartments" => :int, "sealed" => :bool, "shielding" => :hash, "anchor" => :bool,
                            "engine" => :bool, "turning" => :num, "order" => :int, "notes" => :text },
        "life_support_system" => { "name" => :string, "description" => :text, "resource" => :id, "per_person" => :num, "power" => :hash, "reserve" => :num,
                                   "env" => :hash, "protects" => :hash, "restores" => :num, "loses" => :num, "backup" => :bool, "order" => :int, "notes" => :text },
        "vehicle_drive" => { "name" => :string, "description" => :text, "kind" => :id, "from" => :list, "to" => :list, "flags" => :list, "level" => :id,
                             "range" => :num, "distance" => :id, "seconds" => :num, "charge" => :num, "cost" => :hash, "cooldown" => :num, "requires" => :json, "message" => :string,
                             "order" => :int, "notes" => :text },
        "combat_environment" => { "name" => :string, "description" => :text, "media" => :list, "types" => :list, "gravity" => :json, "accuracy" => :num,
                                  "damage" => :num, "time" => :num, "range" => :num, "weapons" => :json, "message" => :string, "order" => :int, "notes" => :text }
      }.freeze
      KINDS = RECORD_TYPES.keys.freeze
      # Declared by packs only.
      PACK_KINDS = %w[environment_policy environs_change].freeze

      # Numbers for the whole game (environment_policy in a pack; the
      # switches and intervals are in the configuration).
      POLICY = {
        # Air at the surface of a world, and what depth adds to it.
        "pressure_per_meter" => 0.1,
        # Below this share of normal oxygen air no longer keeps one alive;
        # below `thin` it is short.
        "oxygen_min" => 40, "oxygen_thin" => 75, "water_oxygen_min" => 20,
        # What the weather adds to wind (km/h) and waves (m) under the open sky.
        "weather" => { "storm" => { "wind" => 60, "waves" => 5 }, "rain" => { "wind" => 15, "waves" => 1 }, "snow" => { "wind" => 10 } },
        # Falling: seconds per room, and damage for each room fallen (at normal gravity).
        "fall_seconds" => 1.0, "fall_damage" => 12, "fall_max" => 100,
        "sink_seconds" => 4.0, "rise_seconds" => 3.0, "drift_seconds" => 15.0, "drift_from" => 3,
        # Buoyancy of a person, and what a unit of worn or carried weight takes from it.
        "buoyancy" => 5, "weight_sinks" => 0.15,
        # How much a wrong gravity costs without a gravity_profile for it.
        "gravity_cost" => 0.5,
        # Room flags that offer a way of moving: {"handholds" => ["zero_g"]}
        "room_grants" => {},
        "vital" => "health", "breath" => "breath", "stamina" => "stamina"
      }.freeze

      module_function

      def check_record(type, d)
        case type
        when "environment_type" then type_def(d)
        when "atmosphere" then atmosphere(d)
        when "gravity_profile" then gravity(d)
        when "movement_capability" then capability(d)
        when "exposure" then exposure(d)
        when "environment_trait" then trait(d)
        when "hull_profile" then hull(d)
        when "life_support_system" then life_support(d)
        when "vehicle_drive" then drive(d)
        when "combat_environment" then combat(d)
        else d
        end
      end

      # The pack DSL's attributes (symbols and Ruby values) as a record.
      def from_dsl(type, id, attrs)
        raise ValidationError, "'#{id}' is not an identifier" unless ID.match?(id.to_s)

        Records.check(type, Gear.json_value(attrs, "#{type} #{id}"))
      rescue ValidationError => e
        raise ContentError, "#{type} #{id}: #{e.message}"
      end

      def env!(d, key = "env")
        d[key] = Mapping::Schema.environment(d[key]) if d[key]
        d
      end

      def one_of!(d, key, list)
        raise ValidationError, "#{key} must be one of #{list.join(', ')}" if d[key] && !list.include?(d[key])
      end

      def some_of!(d, key, list)
        bad = Array(d[key]) - list
        raise ValidationError, "#{key}: unknown #{bad.join(', ')} (known: #{list.join(', ')})" unless bad.empty?
      end

      def not_negative!(d, *keys)
        keys.each { |k| raise ValidationError, "#{k} cannot be negative" if d[k].is_a?(Numeric) && d[k].negative? }
      end

      def numbers!(h, what, from: nil, to: nil)
        return if h.nil?
        raise ValidationError, "#{what} must be an object of numbers" unless h.is_a?(Hash)

        h.each do |k, v|
          raise ValidationError, "#{what}: '#{k}' is not an identifier" unless ID.match?(k.to_s)

          n = Gear.number(v, "#{what}.#{k}")
          raise ValidationError, "#{what}.#{k} must be #{from} to #{to}" if (from && n < from) || (to && n > to)
        end
      end

      # [from, to]: either may be nil.
      def range!(d, key)
        v = d[key] or return
        ok = v.is_a?(Array) && v.size == 2 && v.all? { |x| x.nil? || x.is_a?(Numeric) } && (v.include?(nil) || v[0] <= v[1])
        raise ValidationError, "#{key} is [from, to], e.g. [0, 4] or [null, 0.2]" unless ok
      end

      def type_def(d)
        one_of!(d, "medium", MEDIA)
        one_of!(d, "system", SYSTEMS)
        env!(d)
      end

      def atmosphere(d)
        numbers!(d["composition"], "composition", from: 0, to: 100)
        raise ValidationError, "composition adds up to more than 100 percent" if (d["composition"] || {}).values.sum(&:to_f) > 100.001

        env!(d)
      end

      def gravity(d)
        raise ValidationError, "needs min or max" unless d["min"] || d["max"]
        raise ValidationError, "min is more than max" if d["min"] && d["max"] && d["min"] > d["max"]

        not_negative!(d, "min", "max", "cost", "time", "melee", "recoil", "range", "falls")
        d
      end

      def capability(d)
        some_of!(d, "media", MEDIA)
        one_of!(d, "system", SYSTEMS)
        numbers!(d["cost"], "cost", from: 0, to: 10_000)
        numbers!(d["untrained"], "untrained", from: 0, to: 1000)
        some_of!({ "untrained" => (d["untrained"] || {}).keys }, "untrained", %w[speed cost depth altitude])
        range!(d, "pressure")
        range!(d, "gravity")
        raise ValidationError, "speed must be more than 0" if d["speed"] && !d["speed"].positive?

        not_negative!(d, "max_depth", "max_altitude", "load", "depth_skill", "altitude_skill")
        d
      end

      # {"temperature" => {"below" => 0}, "breathing" => false, "medium" => "underwater"}
      # breathing: do they get any breath? thin: too little? inhaled: from the
      # place itself, not from a tank. event: never by the place, only by what
      # happens ("decompression": coming up too fast).
      WHEN_KEYS = %w[breathing thin inhaled event medium types depth altitude].freeze
      COMPARE = %w[above below].freeze

      def when!(h, what = "when")
        raise ValidationError, "#{what} must be an object" unless h.is_a?(Hash)

        h.each do |k, v|
          next if WHEN_KEYS.include?(k)

          raise ValidationError, "#{what}: '#{k}' is not something a place has (#{(Attributes::SCHEMA.keys + WHEN_KEYS).join(', ')})" unless Attributes.known?(k)
          next unless v.is_a?(Hash)

          bad = v.keys - COMPARE
          raise ValidationError, "#{what}.#{k}: above and below, not #{bad.join(', ')}" unless bad.empty?

          v.each { |c, n| Gear.number(n, "#{what}.#{k}.#{c}") }
        end
      end

      def exposure(d)
        one_of!(d, "system", SYSTEMS)
        one_of!(d, "severity", SEVERITIES)
        when!(d["when"]) if d["when"]
        if (m = d["measure"])
          bad = m.keys - %w[attribute above below per max]
          raise ValidationError, "measure: unknown #{bad.join(', ')} (attribute, above or below, per, max)" unless bad.empty?
          raise ValidationError, "measure.attribute '#{m['attribute']}' is not something a place has" unless Attributes.known?(m["attribute"].to_s)
          raise ValidationError, "measure needs above or below" unless m.key?("above") ^ m.key?("below")

          (COMPARE + %w[per max]).each { |k| Gear.number(m[k], "measure.#{k}") if m[k] }
          raise ValidationError, "measure.per must be more than 0" if m["per"] && !m["per"].to_f.positive?
        end
        raise ValidationError, "needs when or measure" unless d["when"] || d["measure"]

        not_negative!(d, "delay")
        numbers!(d["uses"], "uses", from: 0, to: 10_000)
        numbers!(d["accumulate"], "accumulate", from: 0, to: 1_000_000)
        some_of!({ "accumulate" => (d["accumulate"] || {}).keys }, "accumulate", %w[rate fade max])
        d["stages"] = stages(d["stages"]) if d["stages"]
        d
      end

      STAGE_KEYS = %w[at message notice every consume restore mods state flag name].freeze

      def stages(list)
        raise ValidationError, "stages is a list, e.g. [{\"at\": 0, \"message\": \"You shiver.\", \"consume\": {\"health\": 2}}]" unless list.is_a?(Array)
        raise ValidationError, "at most #{MAX_STAGES} stages" if list.size > MAX_STAGES

        list.each_with_index.map do |s, i|
          raise ValidationError, "stages[#{i}] must be an object" unless s.is_a?(Hash)

          bad = s.keys - STAGE_KEYS
          raise ValidationError, "stages[#{i}]: unknown fields #{bad.join(', ')} (fields: #{STAGE_KEYS.join(', ')})" unless bad.empty?

          at = Gear.number(s["at"] || 0, "stages[#{i}].at")
          raise ValidationError, "stages[#{i}].at cannot be negative" if at.negative?

          numbers!(s["consume"], "stages[#{i}].consume", from: 0, to: 100_000)
          numbers!(s["restore"], "stages[#{i}].restore", from: 0, to: 100_000)
          Gear.check_mods!(s["mods"], "stages[#{i}].mods") if s["mods"]
          raise ValidationError, "stages[#{i}].state is a combat state's id" if s["state"] && !ID.match?(s["state"].to_s)

          s.merge("at" => at)
        end.sort_by { |s| s["at"] }
      end

      def trait(d)
        numbers!(d["protects"], "protects", from: 0, to: 1_000_000)
        numbers!(d["blocks"], "blocks", from: 0, to: 1)
        d
      end

      def hull(d)
        some_of!(d, "media", MEDIA)
        one_of!(d, "sinks", SINKING)
        numbers!(d["shielding"], "shielding", from: 0, to: 1)
        not_negative!(d, *RECORD_TYPES["hull_profile"].select { |_, t| t == :num }.keys)
        %w[breach_at list_at sink_at].each { |k| raise ValidationError, "#{k} is 0 to 100" if d[k] && d[k] > 100 }
        d
      end

      def life_support(d)
        numbers!(d["power"], "power", from: 0, to: 10_000)
        numbers!(d["protects"], "protects", from: 0, to: 1)
        not_negative!(d, "per_person", "reserve", "restores", "loses")
        env!(d)
      end

      DISTANCES = %w[map exits map_or_any].freeze

      def drive(d)
        numbers!(d["cost"], "cost", from: 0, to: 1_000_000)
        not_negative!(d, "range", "seconds", "charge", "cooldown")
        one_of!(d, "distance", DISTANCES)
        raise ValidationError, "distance says how range is measured: give a range too" if d["distance"] && !d["range"]
        raise ValidationError, "charge is at most an hour" if d["charge"].to_f > 3600

        d
      end

      RULE_KEYS = %w[classes categories damage tags projectiles vehicles accuracy factor range time forbid message].freeze

      def combat(d)
        some_of!(d, "media", MEDIA)
        range!(d, "gravity")
        not_negative!(d, "damage", "time", "range")
        Array(d["weapons"]).each_with_index do |r, i|
          raise ValidationError, "weapons[#{i}] must be an object" unless r.is_a?(Hash)

          bad = r.keys - RULE_KEYS
          raise ValidationError, "weapons[#{i}]: unknown fields #{bad.join(', ')} (fields: #{RULE_KEYS.join(', ')})" unless bad.empty?

          %w[accuracy factor range time].each { |k| Gear.number(r[k], "weapons[#{i}].#{k}") if r[k] }
        end
        d
      end

      # What an item, NPC or vehicle prototype says of itself: props
      # "environment" (an item's in its gear's props, where advancement,
      # sockets and the rest reach it). In props, because every version of the
      # engine keeps those.
      ITEM_KEYS = %w[protects blocks breathes grants air buoyancy swim weapon gravity immune drive parachute tether arc point_defense].freeze
      BODY_KEYS = %w[protects blocks breathes grants immune buoyancy swim exposed hull life_support drive].freeze

      def check_props!(h, kind, what = "props.environment")
        raise ValidationError, "#{what} must be an object" unless h.is_a?(Hash)

        known = kind == "item" ? ITEM_KEYS : BODY_KEYS
        bad = h.keys.map(&:to_s) - known
        raise ValidationError, "#{what}: unknown fields #{bad.join(', ')} (fields: #{known.join(', ')})" unless bad.empty?

        numbers!(h["protects"], "#{what}.protects", from: 0, to: 1_000_000)
        numbers!(h["blocks"], "#{what}.blocks", from: 0, to: 1)
        %w[breathes grants immune].each do |k|
          next unless h[k]
          raise ValidationError, "#{what}.#{k} is a list of ids" unless h[k].is_a?(Array) && h[k].all? { |x| ID.match?(x.to_s) }
        end
        if (a = h["air"])
          raise ValidationError, "#{what}.air is {\"seconds\": 600}" unless a.is_a?(Hash) && a["seconds"].is_a?(Numeric) && a["seconds"].positive?
        end
        if (w = h["weapon"])
          raise ValidationError, "#{what}.weapon.works is a list of media (#{MEDIA.join(', ')})" unless w.is_a?(Hash) && (Array(w["works"]) - MEDIA).empty?
        end
        raise ValidationError, "#{what}.arc is a list of #{CombatLink::ARCS.join(', ')}" if h["arc"] && !(Array(h["arc"]) - CombatLink::ARCS).empty?
        raise ValidationError, "#{what}.point_defense is 0 to 1" if h["point_defense"] && !(h["point_defense"].is_a?(Numeric) && h["point_defense"].between?(0, 1))
        %w[parachute tether].each { |k| raise ValidationError, "#{what}.#{k} is true or false" unless [nil, true, false].include?(h[k]) }
        %w[buoyancy swim gravity].each { |k| Gear.number(h[k], "#{what}.#{k}") if h[k] }
        %w[hull life_support drive].each { |k| raise ValidationError, "#{what}.#{k} is a definition's id" if h[k] && !ID.match?(h[k].to_s) }
        h
      end
    end

    RECORD_TYPES = Schema::RECORD_TYPES
    def self.check_record(type, data) = Schema.check_record(type, data)
  end
end
