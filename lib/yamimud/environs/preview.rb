# frozen_string_literal: true

module YamiMUD
  module Environs
    # What a place would do to somebody, worked out without anybody going
    # there (the Studio's preview): a body made of a list of item prototypes,
    # proficiencies and flags, in a room as it is or with other values.
    # Nothing is spawned and nothing in the world changes.
    class Preview
      # Stands for a person: answers what Body and Capabilities ask of one.
      class Figure
        attr_reader :skills, :flags

        def initialize(skills, flags)
          @skills = skills
          @flags = flags
        end

        def flag?(name) = @flags.include?(name.to_s)
        def [](_key) = nil
        def room = nil
        def id = "preview"
        def name = "somebody"
        def pn = "Somebody"
        def world = nil
        def aboard = nil
      end

      MAX_ITEMS = 40

      # environs: the live system; defs: a registry (the draft's), or the live one.
      def initialize(environs, defs: nil)
        @env = environs
        @defs = defs || environs.defs
      end

      # items: prototypes ({"gear" => ...} data); skills: {id => value}; values: attributes that differ from the room's.
      def run(room, items: [], skills: {}, flags: [], values: {})
        with_defs do
          place = altered(@env.truly(room), values)
          body = Figure.new(skills, flags)
          outfit, air = dress(body, items.first(MAX_ITEMS))
          @env.with_outfit(body, outfit) { report(place, body, outfit, air) }
        end
      end

      private

      # (always: a draft's room has the id of the live one, and what is
      # remembered of rooms must not mix the two)
      def with_defs(&) = @env.with_defs(@defs, &)

      # The place with other values. Another atmosphere brings its own; deep
      # water presses, unless the pressure is given.
      def altered(place, values)
        return place if values.empty?

        env = place.env.dup
        if (gas = @defs.atmosphere(values["atmosphere"]))
          env.merge!(gas["env"] || {})
          env["composition"] = gas["composition"]
        end
        env.merge!(values)
        if place.medium == "underwater" && values["water_depth"] && !values.key?("pressure") && !place.own.key?("pressure")
          env["pressure"] = (1.0 + (values["water_depth"].to_f * @env.policy("pressure_per_meter").to_f * env["gravity"].to_f)).round(2)
        end
        place.with(env: env.freeze, own: place.own.merge(values))
      end

      def dress(body, items)
        o = Body::Outfit.new(protects: Hash.new(0.0), blocks: Hash.new(0.0), breathes: [], grants: {}, immune: [], buoyancy: 0.0, swim: 1.0, air: [], parachute: false, tether: false, gravity: nil, ways: {})
        air = 0.0
        items.each do |data|
          h = data.dig("gear", "props", "environment") || data.dig("props", "environment")
          next unless h.is_a?(Hash)

          @env.wear(o, h, data["name"].to_s)
          air += h.dig("air", "seconds").to_f
          o.parachute ||= h["parachute"] == true
          o.tether ||= h["tether"] == true
          o.gravity = h["gravity"].to_f if h["gravity"]
        end
        @defs.traits.each { |t| @env.wear(o, t, t.name) if holds?(t["when"], body) }
        o.breathes = ["air"] if o.breathes.empty?
        [o, air]
      end

      # Of a trait's condition: flags and proficiencies; anything else does not hold here.
      def holds?(cond, body)
        return cond.all? { |c| holds?(c, body) } if cond.is_a?(Array)
        return false unless cond.is_a?(Hash)
        return Array(cond["any"]).any? { |c| holds?(c, body) } if cond["any"]
        return Array(cond["all"]).all? { |c| holds?(c, body) } if cond["all"]
        return body.flag?(cond["flag"]) if cond["flag"]
        return body.skills[cond["skill"].to_s].to_f >= cond["min"].to_f if cond["skill"]

        false
      end

      def report(place, body, outfit, air)
        place = @env.felt(body, place)
        breath = @env.breathing(body, place)
        breath = [:supply, 1.0, nil] if air.positive? && %i[none thin].include?(breath[0])
        needs = @env.needs_of(place)
        ways = @defs.capabilities.select { |c| @env.owned?(body, c, place.room) }
        rows = ways.map { |c| { "id" => c.id, "name" => c.name, "problem" => @env.problem(body, c, place) }.compact }
        go = needs.empty? || rows.any? { |r| needs.include?(r["id"]) && r["problem"].nil? }
        { "type" => place.type, "name" => @env.type_name(place), "medium" => place.medium,
          "readings" => @env.readings(place).map { |l, t, w| [l, ANSI.strip(t.to_s), w ? true : false] },
          "breathing" => breath[0].to_s, "air" => (air.round if breath[0] == :supply), "can_go" => go, "needs" => needs,
          "refusal" => (go ? nil : @env.refusal(body, place, needs)), "ways" => rows,
          "exposures" => exposures(place, body, breath), "outfit" => { "protects" => outfit.protects, "blocks" => outfit.blocks, "grants" => outfit.grants.keys, "breathes" => outfit.breathes } }.compact
      end

      def exposures(place, body, breath)
        @defs.exposures.filter_map do |x|
          f = @env.strength(body, x, place, breath)
          next unless f.positive?

          { "id" => x.id, "name" => x.name, "strength" => f.round(2), "severity" => Schema::SEVERITIES[@env.severity_of(x)] }.merge(times(x, f))
        end
      end

      # How long until each stage, for somebody with full, ordinary resources.
      def times(x, f)
        rpg = @env.engine.rpg
        held = (x["uses"] || {}).filter_map { |r, n| (d = rpg.enabled? && rpg.defs.resource(r)) && n.to_f.positive? ? d.max.to_f / (n.to_f * f) : nil }.min
        start = x["delay"].to_f + held.to_f
        rate = x["accumulate"] ? (x["accumulate"]["rate"] || 1).to_f * f : 1.0
        stages = Array(x["stages"]).map do |s|
          { "name" => s["name"], "after" => (start + (rate.positive? ? s["at"].to_f / rate : 0)).round, "takes" => s["consume"], "every" => s["every"], "weakens" => (s["mods"] ? true : nil) }.compact
        end
        { "holds" => held&.round, "stages" => stages, "harm_after" => stages.find { |s| s["takes"]&.key?(@env.policy("vital")) }&.[]("after") }.compact
      end
    end
  end
end
