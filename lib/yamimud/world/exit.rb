# frozen_string_literal: true

module YamiMUD
  # A one-way connection from a room to a target room id. Two-way passages
  # are two exits (unless flagged one_way, which only tells validation that
  # no way back is intended).
  #
  # Kinds of exit, all plain data editable online:
  #
  #   door/closed/locked  a door; `key` names the item prototype that locks it
  #   hidden              not listed, but usable by anyone who knows it
  #   secret              not listed and not usable until discovered (search)
  #   one_way             no return exit expected
  #   conditional         `requires`: conditions, e.g. "time:night",
  #                       "season:!winter", "item:keep:badge", "flag:flying",
  #                       "role:builder", "weather:clear", "light:>=30",
  #                       "condition:<content-defined id>", "state:flooded"
  #                       (an environmental condition, see Environment)
  #   temporary           `expires_at` (unix time): removed when it passes
  #
  # Combat (line of sight and line of effect, see docs/COMBAT.md):
  #   window              a closed door that can be seen through (projectiles stop)
  #   barrier             a transparent barrier: seen through, nothing passes
  #   opaque              blocks sight even when open (curtain, smoke vent)
  #   nofire              passable on foot, but no projectile goes through
  #   low                 a low wall: blocks direct projectiles, not arcing ones
  #   destructible        `durability`; damage beyond it destroys a door,
  #                       which then stays open until repaired
  #   dynamic             `targets` + `mode` (random | hourly | daily |
  #                       resolver:<content id>) choose the destination
  #
  # Vehicles (docs/VEHICLES.md): `vehicle` restricts what may drive, fly or
  # ride through: {"max_scale": "light_vehicle", "max_mass": 3500,
  # "modes": ["wheeled"], "deny_modes": ["flying"], "categories": ["horse"]}.
  #
  # `cost` and `duration` add to the destination terrain's movement cost and
  # travel time. `leave_msg` / `arrive_msg` replace the default messages.
  class Exit
    FLAGS = %w[door closed locked hidden secret one_way destroyed window barrier opaque nofire low].freeze
    MODES = %w[random hourly daily].freeze
    CONDITION = /\A(?<kind>time|season|weather|item|flag|role|light|condition|terrain|rule|state):(?<neg>!)?(?<value>[a-z0-9_:<>=.]{1,64})\z/
    MAX_REQUIRES = 8
    MAX_TARGETS = 16

    attr_accessor :direction, :to, :description, :door_name, :key, :cost, :duration, :expires_at,
                  :durability, :damage, :mode, :leave_msg, :arrive_msg
    attr_reader :flags, :requires, :targets, :vehicle
    # What the room is told when a temporary exit ends (nil: the usual words,
    # "": nothing). Not saved.
    attr_accessor :parting

    VEHICLE_KEYS = %w[max_scale max_mass modes deny_modes categories].freeze

    def vehicle=(h)
      if h.nil? || h == {} || h == ""
        @vehicle = nil
        return
      end
      raise ValidationError, "vehicle must be an object (#{VEHICLE_KEYS.join(', ')})" unless h.is_a?(Hash)

      out = {}
      h.each do |k, v|
        k = k.to_s
        raise ValidationError, "vehicle: unknown field #{k} (#{VEHICLE_KEYS.join(', ')})" unless VEHICLE_KEYS.include?(k)

        out[k] = case k
                 when "max_mass"
                   f = Float(v.to_s, exception: false)
                   raise ValidationError, "vehicle.max_mass must be a positive number" unless f&.positive?

                   f
                 when "max_scale"
                   raise ValidationError, "vehicle.max_scale is a vehicle scale id" unless ID.key?(v.to_s)

                   v.to_s
                 else
                   list = Array(v).map(&:to_s)
                   raise ValidationError, "vehicle.#{k} lists ids" unless list.all? { |x| ID.key?(x) } && list.size <= 32

                   list
                 end
      end
      @vehicle = out.freeze
    end

    def self.from_h(h)
      ex = new(direction: h.fetch("direction"), to: h.fetch("to"), description: h["description"] || "",
               door_name: h["door_name"], key: h["key"], flags: h["flags"] || [])
      ex.requires = h["asks"] || h["requires"] if h["asks"] || h["requires"]
      if ex.requires.include?(LATER)
        Log.warn("exit #{h['direction']} to #{h['to']}: what it asked for was lost when a release before 1.3.0 saved it; it stays shut until a builder sets 'requires' again")
      end
      ex.cost = h["cost"]
      ex.duration = h["duration"]
      ex.expires_at = h["expires_at"]
      ex.durability = h["durability"]
      ex.damage = h["damage"].to_i if h["damage"]
      ex.targets = h["targets"] if h["targets"]
      ex.mode = h["mode"]
      ex.leave_msg = h["leave_msg"]
      ex.arrive_msg = h["arrive_msg"]
      begin
        ex.vehicle = h["vehicle"] if h["vehicle"]
      rescue ValidationError => e
        Log.warn("exit #{h['direction']}: #{e.message}; vehicle restrictions ignored")
      end
      ex
    end

    def initialize(direction:, to:, description: "", door_name: nil, key: nil, flags: [])
      @direction = direction.to_s
      @to = to.to_s
      @description = description.to_s
      @door_name = door_name
      @key = key
      @flags = Set.new(Array(flags).map(&:to_s) & FLAGS)
      @requires = [].freeze
      @targets = [].freeze
      @damage = 0
    end

    def flag?(f) = @flags.include?(f.to_s)

    def set_flag(f)
      raise ValidationError, "unknown exit flag '#{f}' (valid: #{FLAGS.join(', ')})" unless FLAGS.include?(f.to_s)

      @flags.add(f.to_s)
    end

    def clear_flag(f) = @flags.delete(f.to_s)

    def requires=(list)
      # (a combined condition, "item:a:card and skill:b>=20", is one entry)
      list = [list] if list.is_a?(String) && Conditions::Expression.compound?(list)
      list = list.is_a?(Array) ? list : list.to_s.split(/[\s,]+/)
      list = list.map { |c| c.to_s.downcase.strip }.reject(&:empty?).uniq
      raise ValidationError, "at most #{MAX_REQUIRES} conditions" if list.size > MAX_REQUIRES

      list.each { |c| Conditions.check!(c) if Exit.combined?(c) }
      bad = list.reject { |c| Exit.plain(c) || Exit.combined?(c) }
      unless bad.empty?
        raise ValidationError, "bad condition #{bad.join(', ')}: use kind:value with kind one of " \
                               "time, season, weather, item, flag, role, light, condition, terrain, rule, state (prefix value with ! to negate)"
      end
      @requires = list.freeze
    end

    def targets=(list)
      list = list.is_a?(Array) ? list : list.to_s.split(/[\s,]+/)
      list = list.map { |t| t.to_s.downcase }.reject(&:empty?).uniq
      raise ValidationError, "at most #{MAX_TARGETS} targets" if list.size > MAX_TARGETS
      raise ValidationError, "targets must be room ids (area:key)" unless list.all? { |t| ID.ref?(t) }

      @targets = list.freeze
    end

    # Releases before 1.3.0 refuse a world with a condition they can't read.
    # So that one can still be rolled back, such conditions are saved apart
    # ("asks"), and among the others stands one that nobody meets there: the
    # way is shut in the older release, not open.
    LATER = "flag:needs_yamimud_1_3"

    # One plain kind:value of the exits' own kinds (its match), or nil.
    def self.plain(text)
      m = CONDITION.match(text.to_s) or return nil
      m[:kind] == "item" && m[:value].match?(/[<>=]/) ? nil : m
    end

    # Anything else that docs/CONDITIONS.md knows: several of them together,
    # or a kind exits did not have.
    def self.combined?(text)
      plain(text).nil? && (Conditions::Expression.compound?(text) || !Conditions.kind(text[/\A[a-z_]+/].to_s).nil?)
    end

    def self.check_mode(mode)
      return nil if mode.nil? || mode == ""

      m = mode.to_s.downcase
      return m if MODES.include?(m) || m.match?(/\Aresolver:[a-z][a-z0-9_]{0,31}\z/)

      raise ValidationError, "mode must be #{MODES.join(', ')} or resolver:<id>"
    end

    def door? = flag?("door")
    def destroyed? = flag?("destroyed")
    def closed? = door? && flag?("closed") && !destroyed?
    def locked? = door? && flag?("locked") && !destroyed?
    def hidden? = flag?("hidden")
    def secret? = flag?("secret")
    def one_way? = flag?("one_way")
    def concealed? = hidden? || secret?
    def destructible? = durability.to_i.positive?
    def dynamic? = !@targets.empty?
    def conditional? = !@requires.empty?
    def temporary? = !expires_at.nil?
    def expired?(now = nil) = !expires_at.nil? && (now || Time.now.to_f) >= expires_at.to_f
    def name = door_name || "door"

    # Short labels for builders (stat, exit lists).
    def traits
      t = flags.to_a.sort
      t << "conditional" if conditional?
      t << "temporary" if temporary?
      t << "destructible" if destructible?
      t << "dynamic" if dynamic?
      t
    end

    def to_h
      h = { "direction" => direction, "to" => to, "flags" => flags.to_a.sort }
      h["description"] = description unless description.empty?
      { "door_name" => door_name, "key" => key, "cost" => cost, "duration" => duration,
        "expires_at" => expires_at, "durability" => durability, "mode" => mode,
        "leave_msg" => leave_msg, "arrive_msg" => arrive_msg }.each { |k, v| h[k] = v unless v.nil? }
      h["damage"] = damage if damage.to_i.positive?
      later = requires.reject { |c| Exit.plain(c) }
      h["requires"] = later.empty? ? requires : (requires - later) + [LATER] unless requires.empty?
      h["asks"] = requires unless later.empty?
      h["targets"] = targets unless targets.empty?
      h["vehicle"] = vehicle if vehicle
      h
    end
  end
end
