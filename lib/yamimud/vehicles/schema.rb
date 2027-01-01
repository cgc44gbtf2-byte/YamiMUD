# frozen_string_literal: true

module YamiMUD
  # Universal Mount, Vehicle and Mechanical Entity System (0.15.0).
  #
  # One framework for everything that can be ridden, driven, piloted,
  # crewed, remotely operated or left to run itself: horses and griffins,
  # wagons and motorcycles, tanks, boats and submarines, aircraft, mechs and
  # exoskeletons, drones, starfighters and capital ships. The engine defines
  # no kind of vehicle: categories, scales, movement modes and profiles,
  # crew roles, interiors, sensors, control, damage and power policies,
  # operational states, blueprints, mount behaviours and autonomy profiles
  # are definitions declared by content packs (Vehicles::PackDSL) and
  # refined by builders as global records. Without a pack declaring them
  # the system is dormant. See docs/VEHICLES.md.
  module Vehicles
    Def = Gear::Def

    NATURES = %w[biological mechanical supernatural hybrid].freeze
    MEDIA = %w[ground water underwater air space any].freeze
    # What an occupant position may do. Commands check capabilities, never
    # vehicle kinds.
    CAPABILITIES = %w[control steer drive pilot ride gunner sensors engineer navigate command medical passenger
                      operate remote cargo comms dock eject].freeze
    POWER_CHANNELS = %w[propulsion weapons shields sensors life_support systems].freeze
    MODES = %w[manual assisted autonomous remote].freeze
    ORDERS = %w[hold follow escort patrol guard pursue return wander].freeze

    KINDS = {
      category: { record: "vehicle_category", dsl: :vehicle_category, fields: {
        "name" => { type: :string }, "description" => { type: :text },
        "nature" => { type: :choice, in: NATURES }, "scale" => { type: :id, ref: :scale },
        "controller" => { type: :choice, in: %w[required optional none] }, "autonomous" => { type: :bool },
        "noun" => { type: :string }, "verbs" => { type: :hash }, "order" => { type: :int }
      } },
      scale: { record: "vehicle_scale", dsl: :vehicle_scale, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "rank" => { type: :int, min: 0, max: 30 },
        "size" => { type: :num, min: 0.01, max: 1_000_000 }, "room_size" => { type: :choice, in: Attributes::SIZES },
        "signature" => { type: :num, min: 0, max: 1000 }, "order" => { type: :int }
      } },
      mode: { record: "movement_mode", dsl: :movement_mode, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "verb" => { type: :string },
        "terrains" => { type: :ids }, "deny" => { type: :ids }, "terrain_flags" => { type: :ids },
        "indoors" => { type: :bool }, "requires" => { type: :list }, "medium" => { type: :choice, in: MEDIA },
        "speed" => { type: :num, min: 0.01, max: 1000 }, "weather" => { type: :hash }, "order" => { type: :int }
      } },
      movement: { record: "movement_profile", dsl: :movement_profile, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "modes" => { type: :hash },
        "default" => { type: :id, ref: :mode }, "stats" => { type: :hash }
      } },
      role: { record: "crew_role", dsl: :crew_role, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "capabilities" => { type: :ids },
        "commands" => { type: :ids }, "visible" => { type: :bool }, "controls" => { type: :bool },
        "requires" => { type: :list }, "order" => { type: :int }
      } },
      interior: { record: "vehicle_interior", dsl: :vehicle_interior, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "rooms" => { type: :hash },
        "hatch" => { type: :id }, "stations" => { type: :hash }, "bays" => { type: :hash }
      } },
      sensor: { record: "sensor_type", dsl: :sensor_type, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "detects" => { type: :ids },
        "medium" => { type: :choice, in: MEDIA }, "range" => { type: :int, min: 0, max: 100 },
        "acquisition" => { type: :num, min: 0, max: 1 }, "lock" => { type: :num, min: 0, max: 600 },
        "through_walls" => { type: :bool }, "countered_by" => { type: :ids }, "order" => { type: :int }
      } },
      sensors: { record: "sensor_profile", dsl: :sensor_profile, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "sensors" => { type: :hash }
      } },
      control: { record: "control_policy", dsl: :control_policy, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "stats" => { type: :hash },
        "movement" => { type: :hash }, "requires" => { type: :hash }, "assisted" => { type: :hash },
        "cooperation" => { type: :hash }, "rider_weapons" => { type: :bool },
        "mounted_combat" => { type: :choice, in: %w[auto rider mount] }, "mounted_modes" => { type: :list },
        "mounted_switch_delay" => { type: :num, min: 0, max: 30 }
      } },
      damage: { record: "damage_policy", dsl: :damage_policy, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "parts" => { type: :hash },
        "occupants" => { type: :hash }, "destroy" => { type: :hash }, "collision" => { type: :hash }
      } },
      power: { record: "power_system", dsl: :power_system, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "channels" => { type: :ids },
        "default" => { type: :hash }, "resource" => { type: :id }, "heat" => { type: :id },
        "overheat" => { type: :num, min: 0, max: 100 }, "shutdown" => { type: :num, min: 0, max: 100 },
        "base" => { type: :num, min: 0, max: 1_000_000 }
      } },
      state: { record: "vehicle_state", dsl: :vehicle_state, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "priority" => { type: :int, min: 0, max: 1000 },
        "restricts" => { type: :ids }, "mods" => { type: :list }, "drain" => { type: :hash },
        "duration" => { type: :num, min: 0, max: 86_400 }, "then" => { type: :id }, "operational" => { type: :bool },
        "moving" => { type: :bool }, "airborne" => { type: :bool }, "excludes" => { type: :ids },
        "message" => { type: :string }, "order" => { type: :int }
      } },
      blueprint: { record: "vehicle_blueprint", dsl: :vehicle_blueprint, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "chassis" => { type: :ref },
        "components" => { type: :hash }, "stages" => { type: :list }, "station" => { type: :id },
        "requires" => { type: :list }
      } },
      behavior: { record: "mount_behavior", dsl: :mount_behavior, fields: {
        "name" => { type: :string }, "description" => { type: :text },
        "temperament" => { type: :choice, in: %w[calm steady nervous wild aggressive] },
        "tame" => { type: :num, min: 0, max: 1 }, "trust" => { type: :hash }, "loyalty" => { type: :hash },
        "fear" => { type: :hash }, "foods" => { type: :ids }, "hunger" => { type: :id }, "fatigue" => { type: :id },
        "refuse" => { type: :num, min: 0, max: 1 }, "independent" => { type: :bool }, "fights" => { type: :bool },
        "flee_at" => { type: :num, min: 0, max: 100 }, "recognizes" => { type: :bool }, "training" => { type: :hash }
      } },
      autonomy: { record: "autonomy_profile", dsl: :autonomy_profile, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "modes" => { type: :ids },
        "orders" => { type: :ids }, "aggression" => { type: :num, min: 0, max: 1 },
        "return_at" => { type: :num, min: 0, max: 100 }, "resource" => { type: :id },
        "interval" => { type: :num, min: 0.5, max: 600 }, "range" => { type: :int, min: 0, max: 50 },
        "weapons" => { type: :bool }
      } },
      policy: { record: "vehicle_policy", dsl: :vehicle_policy, fields: {
        "scale" => { type: :hash }, "occupants" => { type: :hash }, "movement" => { type: :hash },
        "route" => { type: :hash }, "history" => { type: :int, min: 0, max: 1000 }, "control" => { type: :hash },
        "boarding" => { type: :hash }, "eject" => { type: :hash }, "power" => { type: :hash },
        "vital" => { type: :id }, "sensors" => { type: :hash }, "commands" => { type: :hash },
        "autonomy" => { type: :hash }, "behavior" => { type: :hash }, "interior_prefix" => { type: :id },
        "protocol_interval" => { type: :num, min: 0.1, max: 60 }, "collision" => { type: :hash },
        "channels" => { type: :hash }, "registration" => { type: :hash }, "rent" => { type: :hash },
        "storage" => { type: :hash }, "economy" => { type: :hash }
      } }
    }.freeze

    DEFAULT_POLICY = {
      # Physical scale counts only through these numbers. A weapon of a
      # smaller scale rank does `down` times its damage per rank of
      # difference (never below `min_factor`: no absolute immunity unless
      # `immune_ranks` says so), a bigger one `up` per rank; a bigger target
      # is easier to hit and to detect, a smaller one easier to hide.
      "scale" => { "down" => 0.35, "up" => 1.0, "min_factor" => 0.01, "immune_ranks" => 0, "hit_per_rank" => 0.04,
                   "hit_max" => 0.25, "detect_per_rank" => 0.08, "conceal_per_rank" => 0.08, "default" => "human" },
      # Vehicle damage reaches occupants only through these rules.
      "occupants" => { "penetration" => 0.0, "cockpit" => 0.25, "impact" => 0.1, "impact_at" => 0.2,
                       "exposed" => 1.0, "protection" => 0.8, "fire" => 0.0, "decompression" => 0.0,
                       "resource" => "health" },
      "movement" => { "time" => 3.0, "min_seconds" => 0.3, "max_seconds" => 60.0, "accel" => 0.34, "min_speed" => 0.25,
                      "load" => 0.5, "condition" => 0.5, "messages" => true },
      "route" => { "max_nodes" => 5000, "max_length" => 200 },
      "history" => 50,
      # On restart or reconnection: restore control to whoever was at the
      # controls, or release it. Link-dead pilots: hold (stay at the
      # controls), release, or autopilot (hand over to autonomy if any).
      "control" => { "restore" => "restore", "linkdead" => "hold", "release_on_logout" => true },
      "boarding" => { "seconds" => 0.0 },
      "eject" => { "damage" => 5.0 },
      "power" => { "tick" => 2.0 },
      "shield" => { "resource" => "shield", "share" => 1.0, "regen" => 0.02, "wait" => 10.0, "energy" => 0.2 },
      "vital" => "hull",
      "sensors" => { "max_rooms" => 12, "lock" => 2.0, "acquire_ref" => 0.5 },
      "commands" => {},
      "autonomy" => { "interval" => 3.0, "max_active" => 5000 },
      "behavior" => { "interval" => 30.0, "trust_ref" => 50.0 },
      "interior_prefix" => "vint",
      "protocol_interval" => 0.5,
      "collision" => { "damage" => 1.0, "mass_ref" => 1000.0, "self" => 0.5 },
      "channels" => { "max" => 4 },
      "registration" => { "prefix" => "V" },
      "rent" => { "max_days" => 30 },
      "storage" => { "fee" => 0 },
      "economy" => { "sell_factor" => 0.5 }
    }.freeze
    MERGED_POLICY = %w[scale occupants movement route control boarding eject power shield sensors autonomy behavior collision
                       channels registration rent storage economy].freeze

    KIND_BY_RECORD = KINDS.to_h { |k, v| [v[:record], k] }.freeze
    RECORD_TYPES = KINDS.to_h do |_k, v|
      fields = v[:fields].transform_values do |f|
        case f[:type]
        when :string, :choice then :string
        when :text then :text
        when :num then :num
        when :int then :int
        when :bool then :bool
        when :id then :id
        when :ids then :list
        when :hash then :hash
        when :ref then :string
        else :json
        end
      end
      [v[:record], fields.merge("enabled" => :bool, "notes" => :text)]
    end.freeze

    # A position on a mount or vehicle: "pilot", "gunner_left", "rear seat".
    POSITION_KEYS = %w[role seats room exposed protection restraint eject requires visible weapons commands name order].freeze

    # What a prototype says of a mount or vehicle ("vehicle" field).
    PROTO_FIELDS = {
      "category" => { type: :id }, "scale" => { type: :id }, "nature" => { type: :choice, in: NATURES },
      "mass" => { type: :num, min: 0, max: 1e12 }, "size" => { type: :choice, in: Attributes::SIZES },
      "positions" => { type: :hash }, "interior" => { type: :id }, "movement" => { type: :id },
      "sensors" => { type: :id }, "power" => { type: :id }, "control" => { type: :id }, "damage" => { type: :id },
      "autonomy" => { type: :id }, "behavior" => { type: :id }, "cargo" => { type: :num, min: 0, max: 1e12 },
      "state" => { type: :id }, "requires" => { type: :hash }, "commands" => { type: :ids }, "tow" => { type: :bool },
      "towable" => { type: :bool }, "dockable" => { type: :bool }, "vital" => { type: :id },
      "price" => { type: :num, min: 0, max: 1e12 }, "rent" => { type: :num, min: 0, max: 1e12 },
      "noun" => { type: :string }, "max_channels" => { type: :int, min: 1, max: 32 }
    }.freeze

    # A component's vehicle data (item "gear" field "vehicle").
    COMPONENT_KEYS = %w[kind mass power draw heat cooling cargo thrust sensor channel fits size capabilities movement
                        protection life_support shield countermeasure ecm fuel tank interface].freeze
    # Equipment slots that are hardpoints say so (gear slot fields).
    SIZES = %w[tiny small medium large huge capital].freeze

    module_function

    def check_record(type, rec)
      kind = KIND_BY_RECORD[type] or return rec
      spec = KINDS[kind][:fields]
      rec.each do |k, v|
        next if %w[enabled notes].include?(k)

        f = spec[k] or next
        Gear.field(k, f, v)
      end
      check_mounted!(rec) if kind == :control
      rec
    end

    MOUNTED_MODES = %w[auto rider mount].freeze

    # Mounted combat (living mounts): which modes riders may choose
    # (mounted_modes), the one they start in (mounted_combat), and the
    # older rider_weapons switch (false: mount only). Packs and Studio
    # records alike.
    def check_mounted!(data)
      modes = data["mounted_modes"]
      if modes
        list = Array(modes).map(&:to_s)
        bad = list - MOUNTED_MODES
        raise ValidationError, "mounted_modes: #{bad.join(', ')} is not a mode (#{MOUNTED_MODES.join(', ')})" unless bad.empty?
        raise ValidationError, "mounted_modes must name at least one mode" if list.empty?
        raise ValidationError, "mounted_modes: #{list.join(', ')} repeats a mode" if list.uniq.size != list.size
      end
      d = data["mounted_combat"]
      if d && modes && !Array(modes).map(&:to_s).include?(d.to_s)
        raise ValidationError, "mounted_combat: #{d} is not one of its mounted_modes (#{Array(modes).join(', ')})"
      end
      return unless data["rider_weapons"] == false && ((modes && Array(modes).map(&:to_s) != %w[mount]) || (d && d.to_s != "mount"))

      raise ValidationError, "rider_weapons false means riders always fight through the mount: use mounted_modes [\"mount\"] instead"
    end

    def check_proto!(h, what = "vehicle")
      raise ValidationError, "#{what} must be an object" unless h.is_a?(Hash)

      out = h.each_with_object({}) do |(k, v), o|
        f = PROTO_FIELDS[k.to_s] or raise ValidationError, "#{what}: unknown field #{k} (fields: #{PROTO_FIELDS.keys.join(', ')})"
        val = Gear.field("#{what}.#{k}", f, v)
        o[k.to_s] = val unless val.nil?
      end
      (out["positions"] || {}).each { |pid, p| check_position!(pid, p, "#{what}.positions.#{pid}") }
      raise ValidationError, "#{what}: at most 64 positions" if (out["positions"] || {}).size > 64

      (out["requires"] || {}).each do |cap, list|
        raise ValidationError, "#{what}.requires: #{cap} is not a capability (#{CAPABILITIES.join(', ')})" unless CAPABILITIES.include?(cap.to_s)

        check_requirements!(list, "#{what}.requires.#{cap}")
      end
      out
    end

    def check_position!(pid, p, what)
      Gear.id!(pid, what)
      raise ValidationError, "#{what} must be an object" unless p.is_a?(Hash)

      bad = p.keys - POSITION_KEYS
      raise ValidationError, "#{what}: unknown fields #{bad.join(', ')} (fields: #{POSITION_KEYS.join(', ')})" unless bad.empty?

      Gear.id!(p["role"], "#{what}.role") if p["role"]
      n = p["seats"] || 1
      raise ValidationError, "#{what}.seats is 1-100" unless n.is_a?(Integer) && n.between?(1, 100)

      pr = p["protection"]
      raise ValidationError, "#{what}.protection is 0-1" if pr && !Gear.number(pr, "protection").between?(0, 1)

      Array(p["weapons"]).each { |s| Gear.id!(s.to_s.split(".").first, "#{what}.weapons") }
      check_requirements!(p["requires"], "#{what}.requires") if p["requires"]
      p
    end

    # Requirements are data: "stat:reflexes>=20", "flag:licensed",
    # "item:area:key", "faction:guild>=10", "quest:flight_school",
    # "proficiency:piloting>=3" (a statistic, until a skills system
    # answers), "interface:neural", "resource:stamina>=10", "nature:x".
    REQUIREMENT = /\A(?<kind>stat|flag|item|faction|quest|proficiency|skill|interface|resource|license|role|nature|condition):(?<value>[a-z0-9_:]{1,64})(?:(?<op>>=|<=|>|<|=)(?<num>-?\d+(?:\.\d+)?))?\z/

    def check_requirements!(list, what)
      raise ValidationError, "#{what} must be a list" unless list.is_a?(Array)
      raise ValidationError, "#{what}: at most 16 requirements" if list.size > 16

      list.each do |r|
        raise ValidationError, "#{what}: '#{r}' must look like stat:reflexes>=20, flag:x, item:area:key, faction:x>=10, quest:x, proficiency:x>=3" unless REQUIREMENT.match?(r.to_s)
      end
      list.map(&:to_s)
    end

    def check_component!(c, what = "gear.vehicle")
      raise ValidationError, "#{what} must be an object" unless c.is_a?(Hash)

      bad = c.keys.map(&:to_s) - COMPONENT_KEYS
      raise ValidationError, "#{what}: unknown fields #{bad.join(', ')} (fields: #{COMPONENT_KEYS.join(', ')})" unless bad.empty?

      %w[mass power draw heat cooling cargo thrust protection shield countermeasure ecm fuel].each do |k|
        next unless c[k]

        n = Gear.number(c[k], "#{what}.#{k}")
        raise ValidationError, "#{what}.#{k} cannot be negative" if n.negative?
      end
      Gear.id!(c["kind"], "#{what}.kind") if c["kind"]
      Gear.id!(c["channel"], "#{what}.channel") if c["channel"]
      Gear.id!(c["tank"], "#{what}.tank") if c["tank"]
      raise ValidationError, "#{what}.size must be one of #{SIZES.join(', ')}" if c["size"] && !SIZES.include?(c["size"].to_s)

      c
    end

    def num(v, lo = -1e12, hi = 1e12)
      f = v.to_f
      f = 0.0 unless f.finite?
      f.clamp(lo, hi)
    end
  end
end
