# frozen_string_literal: true

module YamiMUD
  # Interactive world: mechanisms (levers, switches, doors' winches,
  # furniture, structures) and resource nodes. Both are items whose
  # prototype carries data ("mechanism", "resource"); their state lives in
  # the item's properties, so it is saved with the room and survives
  # restarts and crashes like any other item.
  module Interact
    # Validation of prototype "mechanism" and "resource" data.
    module Specs
      EFFECT_KEYS = %w[exit do signal value condition name seconds intensity clear message room event action].freeze

      module_function

      # {"states": ["off","on"], "initial": "off",
      #  "actions": {"pull": {"from": ["off"], "to": "on", "message": "$n pulls $o.", "requires": ["item:a:key"]}},
      #  "effects": {"on": [{"exit": "town:gate/north", "do": "open"}, {"signal": "gate1", "value": "open"},
      #                     {"condition": "room:town:yard", "name": "flooded", "seconds": 60, "intensity": 40},
      #                     {"message": "Water rushes in.", "room": "town:yard"}, {"event": "sluice"},
      #                     {"action": "<world_action id>"}]},
      #  "channel": "gate1", "listen": {"open": "on", "close": "off"},
      #  "durability": 50, "repair": {"items": {"a:plank": 2}}, "debris": "a:rubble",
      #  "furniture": {"capacity": 2, "positions": ["sit", "rest", "sleep"]}}
      def mechanism(v)
        raise ValidationError, "mechanism must be a JSON object" unless v.is_a?(Hash)

        allowed = %w[states initial actions effects channel listen durability repair debris furniture notes]
        bad = v.keys.map(&:to_s) - allowed
        raise ValidationError, "mechanism has no field #{bad.first} (#{allowed.join(', ')})" unless bad.empty?

        states = Array(v["states"]).map { |s| id!("states", s) }
        states = %w[idle] if states.empty?
        out = { "states" => states, "initial" => v["initial"] ? id!("initial", v["initial"]) : states.first }
        raise ValidationError, "initial must be one of the states" unless states.include?(out["initial"])

        out["actions"] = (v["actions"] || {}).to_h do |verb, a|
          raise ValidationError, "action #{verb} must be an object" unless a.is_a?(Hash)

          act = { "from" => Array(a["from"]).map { |s| state!(states, s) }, "to" => a["to"] && state!(states, a["to"]) }
          act["message"] = a["message"].to_s[0, 300] if a["message"]
          act["requires"] = World::Movement.check_requirements!(a["requires"]) if a["requires"]
          [id!("action", verb), act.compact]
        end
        out["effects"] = (v["effects"] || {}).to_h do |state, list|
          raise ValidationError, "effects map a state to a list of effects" unless list.is_a?(Array) && list.size <= 16

          [state!(states, state), list.map { |e| effect!(e) }]
        end
        out["channel"] = id!("channel", v["channel"]) if v["channel"]
        out["listen"] = (v["listen"] || {}).to_h { |sig, st| [id!("listen", sig), state!(states, st)] } if v["listen"]
        if v["durability"]
          d = Integer(v["durability"].to_s, exception: false)
          raise ValidationError, "durability is a whole number 1-100000" unless d&.between?(1, 100_000)

          out["durability"] = d
        end
        out["repair"] = repair!(v["repair"]) if v["repair"]
        out["debris"] = ref!("debris", v["debris"]) if v["debris"]
        out["furniture"] = furniture!(v["furniture"]) if v["furniture"]
        out["notes"] = v["notes"].to_s[0, 500] if v["notes"]
        out
      end

      def effect!(e)
        raise ValidationError, "each effect is an object, e.g. {\"exit\": \"a:room/north\", \"do\": \"open\"}" unless e.is_a?(Hash)

        bad = e.keys.map(&:to_s) - EFFECT_KEYS
        raise ValidationError, "effect has no field #{bad.first}" unless bad.empty?

        out = e.transform_keys(&:to_s).transform_values { |x| x.is_a?(String) ? x[0, 300] : x }
        if out["exit"]
          room, dir = out["exit"].to_s.split("/", 2)
          raise ValidationError, "exit effects name room/direction" unless ID.ref?(room.to_s) && dir
          raise ValidationError, "exit do is open, close, lock, unlock or toggle" unless %w[open close lock unlock toggle].include?(out["do"])
        elsif out["condition"] || out["clear"]
          scope = (out["condition"] || out["clear"]).to_s
          raise ValidationError, "condition scopes are room:<id>, area:<key>, zone:<key> or here" unless scope == "here" || scope.match?(/\A(room|area|zone):[a-z0-9_:]+\z/)
          raise ValidationError, "condition effects need a name" unless Attributes::ID.match?(out["name"].to_s)
        elsif out["signal"] then id!("signal", out["signal"])
        elsif out["action"] then id!("action", out["action"])
        elsif out["event"] then id!("event", out["event"])
        elsif !out["message"]
          raise ValidationError, "an effect needs exit, signal, condition, clear, message, event or action"
        end
        Props.check!(out)
      end

      def repair!(v)
        raise ValidationError, "repair is {\"items\": {\"area:proto\": n}}" unless v.is_a?(Hash)

        items = (v["items"] || {}).to_h do |ref, n|
          i = Integer(n.to_s, exception: false)
          raise ValidationError, "repair items: counts are 1-100" unless i&.between?(1, 100)

          [ref!("repair", ref), i]
        end
        { "items" => items, "requires" => v["requires"] ? World::Movement.check_requirements!(v["requires"]) : nil }.compact
      end

      def furniture!(v)
        raise ValidationError, "furniture is {\"capacity\": 2, \"positions\": [\"sit\", \"rest\"]}" unless v.is_a?(Hash)

        positions = Array(v["positions"] || %w[sit]).map { |p| id!("positions", p) }
        bad = positions - %w[sit rest sleep stand lean]
        raise ValidationError, "positions are sit, rest, sleep, stand, lean" unless bad.empty?

        cap = Integer((v["capacity"] || 1).to_s, exception: false)
        raise ValidationError, "capacity is 1-100" unless cap&.between?(1, 100)

        { "capacity" => cap, "positions" => positions }
      end

      # {"yields": "a:ore", "amount": 1, "quantity": 10, "max": 10,
      #  "requires": ["item:a:pick", "season:!winter"],
      #  "regen": {"amount": 1, "every": 300}, "seasons": {"winter": 0, "summer": 1.5},
      #  "time": 30, "message": "$n chips at $o.", "depleted": "The vein is exhausted."}
      def resource(v)
        raise ValidationError, "resource must be a JSON object" unless v.is_a?(Hash)

        allowed = %w[yields amount quantity max requires regen seasons time message depleted notes]
        bad = v.keys.map(&:to_s) - allowed
        raise ValidationError, "resource has no field #{bad.first} (#{allowed.join(', ')})" unless bad.empty?

        out = { "yields" => ref!("yields", v["yields"]) }
        out["amount"] = int!("amount", v["amount"] || 1, 1, 100)
        out["max"] = int!("max", v["max"] || v["quantity"] || 10, 1, 1_000_000)
        out["quantity"] = int!("quantity", v["quantity"] || out["max"], 0, out["max"])
        out["requires"] = World::Movement.check_requirements!(v["requires"]) if v["requires"]
        if v["regen"]
          r = v["regen"]
          raise ValidationError, "regen is {\"amount\": 1, \"every\": 300}" unless r.is_a?(Hash)

          out["regen"] = { "amount" => int!("regen amount", r["amount"] || 1, 1, 1_000_000),
                           "every" => num!("regen every", r["every"] || 300, 1, 31_536_000) }
        end
        out["seasons"] = (v["seasons"] || {}).to_h { |s, f| [id!("seasons", s), num!("season factor", f, 0, 100)] } if v["seasons"]
        out["time"] = num!("time", v["time"], 0, 1440) if v["time"]
        out["message"] = v["message"].to_s[0, 300] if v["message"]
        out["depleted"] = v["depleted"].to_s[0, 300] if v["depleted"]
        out["notes"] = v["notes"].to_s[0, 500] if v["notes"]
        out
      end

      def id!(what, v)
        s = v.to_s.downcase
        raise ValidationError, "#{what}: '#{v}' is not an identifier" unless Attributes::ID.match?(s)

        s
      end

      def ref!(what, v)
        s = v.to_s.downcase
        raise ValidationError, "#{what}: '#{v}' is not a prototype id like area:key" unless ID.ref?(s)

        s
      end

      def state!(states, s)
        s = s.to_s.downcase
        raise ValidationError, "'#{s}' is not one of the states #{states.join(', ')}" unless states.include?(s)

        s
      end

      def int!(what, v, min, max)
        i = Integer(v.to_s, exception: false)
        raise ValidationError, "#{what} is a whole number #{min}-#{max}" unless i&.between?(min, max)

        i
      end

      def num!(what, v, min, max)
        f = Float(v.to_s, exception: false)
        raise ValidationError, "#{what} is a number #{min}-#{max}" unless f&.between?(min, max)

        f == f.to_i ? f.to_i : f
      end
    end
  end
end
