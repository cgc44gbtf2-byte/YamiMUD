# frozen_string_literal: true

module YamiMUD
  module Mapping
    # What can be laid over the map (mixed into Mapping::System): for each
    # known room of an area a label, with a color and a pattern so that it
    # can be told apart without seeing colors.
    #
    # The values come from what the game already has: World#env, the
    # environment simulation, deposits the character has found, territories,
    # their own property. Depth, pressure, gravity, radiation and oxygen are
    # attributes builders may set; the engine only shows them.
    #
    # Overlays of what changes (weather, light, temperature, conditions) are
    # of the area the character is in: elsewhere they cannot know it.
    module Overlays
      Overlay = Struct.new(:id, :name, :live, :about, keyword_init: true)

      BUILTIN = [
        ["terrain", "Terrain", false, "what the ground is like"],
        ["layer", "Layers", false, "surface, underground, under water, indoors"],
        ["danger", "Safe and dangerous", false, "safe rooms and known dangers"],
        ["hazards", "Hazards", false, "known hazards of a place"],
        ["resources", "Resources", false, "deposits you have found"],
        ["weather", "Weather", true, "the weather in this area now"],
        ["light", "Light", true, "how light it is in this area now"],
        ["temperature", "Temperature", true, "how warm it is in this area now"],
        ["conditions", "Conditions", true, "flooded, burning and the like, in this area now"],
        ["elevation", "Elevation", false, "how high a place is"],
        ["water_depth", "Water depth", false, "how deep the water is"],
        ["current", "Currents", false, "currents of water or air"],
        ["pressure", "Pressure", false, "ambient pressure"],
        ["gravity", "Gravity", false, "gravity"],
        ["radiation", "Radiation", false, "radiation"],
        ["oxygen", "Oxygen", false, "breathable air"],
        ["territory", "Territories", false, "who holds the land"],
        ["borders", "Borders", false, "where one territory ends"],
        ["property", "Your property", false, "what you own or rent"],
        ["transport", "Public transport", false, "stops of the services you know"]
      ].map { |id, name, live, about| Overlay.new(id: id, name: name, live: live, about: about) }.freeze

      # Only where a game has environments (Environs, docs/ENVIRONMENTS.md).
      ENVIRONMENT = [
        ["survival", "What you can stand", false, "where you can get about and breathe, with what you have now"],
        ["environment", "Environments", false, "land, water, deep water, air, orbit, space"],
        ["air", "Air", false, "what there is to breathe"],
        ["wind", "Wind", true, "the wind in this area now"],
        ["waves", "Waves", true, "the sea in this area now"],
        ["landing", "Landing and docking", false, "docks, runways, landing pads, jump points, and where to fill up"],
        ["vessel", "Your vessel", false, "where the vessel you steer can go"]
      ].map { |id, name, live, about| Overlay.new(id: id, name: name, live: live, about: about) }.freeze
      LANDING = { "runway" => "runway", "landing_pad" => "landing pad", "dock" => "dock", "slipway" => "slipway", "hangar" => "hangar", "shipyard" => "shipyard",
                  "jump_point" => "jump point", "air_station" => "air station", "fuel_station" => "fuel", "charging_station" => "charging" }.freeze

      ATTRIBUTES = %w[elevation water_depth current pressure gravity radiation oxygen].freeze
      # [below this, label, color]
      SCALES = {
        "temperature" => [[-10, "freezing", "bwhite"], [5, "cold", "bcyan"], [18, "cool", "cyan"], [28, "warm", "yellow"], [40, "hot", "byellow"], [nil, "scorching", "bred"]],
        "light" => [[20, "dark", "blue"], [50, "dim", "bblue"], [nil, "bright", "byellow"]],
        "elevation" => [[0, "below the reference level", "blue"], [200, "lowland", "green"], [1000, "hills", "yellow"], [2500, "mountains", "white"], [nil, "high mountains", "bwhite"]],
        "water_depth" => [[1, "shallow", "bcyan"], [5, "deep", "cyan"], [50, "very deep", "bblue"], [nil, "abyss", "blue"]],
        "pressure" => [[0.5, "thin", "bcyan"], [2, "normal", "green"], [10, "high", "yellow"], [nil, "crushing", "bred"]],
        "gravity" => [[0.05, "weightless", "bcyan"], [0.7, "low", "cyan"], [1.3, "normal", "green"], [nil, "high", "bred"]],
        "radiation" => [[0.001, "none", "green"], [1, "low", "yellow"], [10, "high", "byellow"], [nil, "deadly", "bred"]],
        "wind" => [[5, "calm", "green"], [30, "breeze", "bcyan"], [60, "strong", "yellow"], [90, "gale", "byellow"], [nil, "hurricane", "bred"]],
        "waves" => [[0.3, "calm", "green"], [1.5, "light", "bcyan"], [4, "rough", "yellow"], [nil, "heavy", "bred"]],
        "oxygen" => [[1, "none", "bred"], [50, "thin", "yellow"], [90, "poor", "byellow"], [nil, "normal", "green"]]
      }.freeze
      CYCLE = %w[bcyan byellow bgreen bmagenta bred bblue yellow cyan magenta green].freeze
      # Territory colors go with who holds them, the pattern with how.
      STATES = { "contested" => ["bred", "crossed"], "occupied" => ["red", "crossed"], "restricted" => ["byellow", "outline"], "unclaimed" => ["white", "dotted"],
                 "abandoned" => ["dim", "dotted"], "protected" => ["bwhite", "outline"], "suspended" => ["dim", "dotted"] }.freeze
      SAME_STATE = { "pending" => "contested", "disputed" => "contested" }.freeze

      def overlays
        own = @defs.all("map_overlay")
        # (a pack's own overlay of the same name stays the pack's)
        BUILTIN + (@engine.environs.active? ? ENVIRONMENT.reject { |o| own.key?(o.id) } : []) + own.values.map { |d| Overlay.new(id: d.id, name: d.name, live: d["live"] ? true : false, about: d["description"].to_s) }
      end

      # {overlay:, name:, area:, legend: [{l: label, c: color, p: pattern}], rooms: {number => index}}
      def overlay_payload(char, area, id)
        ov = overlays.find { |o| o.id == id.to_s } or raise ValidationError, "There is no overlay called #{id}."
        out = { "overlay" => ov.id, "name" => ov.name, "area" => area.key, "legend" => [], "rooms" => {} }
        if ov.live && !char.room&.area.equal?(area)
          return out.merge("note" => "You can only know this about the area you are in.")
        end

        index = {}
        known_in(char, area).first(MAX_AREA_ROOMS).each_with_index do |r, i|
          Jobs.checkpoint if (i & 127).zero?
          label, color, pattern = overlay_value(char, r, ov.id)
          next if label.nil?

          n = index[label] ||= begin
            out["legend"] << { "l" => label, "c" => color || CYCLE[(out["legend"].size) % CYCLE.size], "p" => pattern || "solid" }
            out["legend"].size - 1
          end
          out["rooms"][@engine.room_num(r).to_s] = n
        end
        out
      end

      # [label, color, pattern] of a room in an overlay, or nil.
      def overlay_value(char, room, id)
        return nil if dim?(char, room)

        env = world.env(room)
        case id
        when "terrain" then (t = world.terrain_of(room)) && [t.name, t.color || "white"]
        when "layer" then (l = layer(layer_id(room))) && [l.name, l["color"]]
        when "danger" then danger_value(char, room)
        when "hazards" then (h = Array(env["hazards"])).empty? ? nil : [h.map { |x| x.tr("_", " ") }.join(", "), nil, "hatched"]
        when "resources" then resource_value(char, room)
        when "weather" then env["indoors"] ? nil : (w = @engine.environment&.weather(room)) && [w.to_s.tr("_", " ")]
        when "light" then scaled(id, @engine.environment&.light(room))
        when "temperature" then scaled(id, @engine.environment&.temperature(room))
        when "conditions" then (c = @engine.environment&.conditions(room)) && !c.empty? ? [c.keys.map { |x| x.tr("_", " ") }.join(", "), nil, "crossed"] : nil
        when "current" then env["current"] && [env["current"]]
        when "territory" then territory_value(char, room)
        when "borders" then border_value(room)
        when "property" then property_value(char, room)
        when "transport" then (s = services.find { |x| x.stops.include?(room.id) }) && known_services(char).any? { |h| h[:service].equal?(s) } ? [s.name] : nil
        else
          return scaled(id, conditions_of(room, id, env)) if ATTRIBUTES.include?(id)
          return environment_value(char, room, id) if @engine.environs.active? && ENVIRONMENT.any? { |o| o.id == id } && @defs.get("map_overlay", id).nil?

          defined_value(char, room, id)
        end
      end

      # What a place is like by its kind and its air as well (an orbit has no
      # oxygen, whether a builder wrote it down or not).
      def conditions_of(room, id, env)
        ev = @engine.environs
        return env[id] if !ev.active? || ev.ordinary?(room)

        v = ev.still(room)[id]
        id == "water_depth" || id == "elevation" ? env[id] || v : v
      end

      def environment_value(char, room, id)
        ev = @engine.environs
        place = ev.at(room)
        case id
        when "environment" then [ev.type_name(place), layer(layer_id(room))&.[]("color")]
        when "air" then air_value(ev, place)
        when "wind" then place.medium == "space" || place["indoors"] ? nil : scaled("wind", ev.wind(place)[1])
        when "waves" then place.medium == "water" ? scaled("waves", place.num("waves")) : nil
        when "landing" then (l = LANDING.select { |f, _| room.flag?(f) }.values).empty? ? nil : [l.join(", ")]
        when "survival" then survival_value(ev, char, room)
        when "vessel" then vessel_value(ev, char, room)
        end
      end

      def air_value(ev, place)
        what, share = ev.breath_of(place)
        return ["none", "bred", "crossed"] if what.nil?
        return ["water", "bblue", "hatched"] if what == "water"
        return ["poisonous", "bmagenta", "crossed"] if place.num("toxicity").positive?

        pct = share * 100
        return ["none", "bred", "crossed"] if pct < 1

        pct < ev.policy("oxygen_min") ? ["not enough", "byellow", "crossed"] : (pct < ev.policy("oxygen_thin") ? ["thin", "yellow", "hatched"] : ["good", "green", "solid"])
      end

      # By their own means, with what they wear now; as the routes see it.
      def survival_value(ev, char, room)
        return ["out of reach", "dim", "crossed"] if ev.route_problem(char, room)

        list = ev.dangers(char, room)
        list.empty? ? ["fine", "green", "solid"] : [list.join(", "), "bred", "hatched"]
      end

      def vessel_value(ev, char, room)
        vs = @engine.vehicles
        v = vs.enabled? && vs.operated_by(char, "steer")
        return nil unless v && ev.vessel?(v)

        mode = vs.defs.mode(vs.mode_into(v, room))
        why = room.flag?("no_vehicles") ? "vehicles cannot go there" : vs.mode_problem(v, mode, room)
        why ? [why, "bred", "crossed"] : ["open", "green", "solid"]
      end

      def scaled(id, value, scale = SCALES[id])
        return nil unless value.is_a?(Numeric)

        row = scale.find { |top, _, _| top.nil? || value < top }
        [row[1], row[2]]
      end

      def danger_value(char, room)
        list = dangers(char, room)
        return [list.join(", "), "bred", "crossed"] if list

        room.flag?("safe") ? ["safe", "bgreen", "solid"] : nil
      end

      def resource_value(char, room)
        ex = @engine.extraction
        return nil unless ex.active?

        list = ex.deposits_in(room).select { |d| ex.known?(char, d) }
        list.empty? ? nil : [list.map { |d| ANSI.strip(d.name.to_s) }.uniq.join(", ")]
      end

      # Who holds a place and how, as the "territory" command tells anyone:
      # its name, holder and state. Never who is there, nor how many.
      def territory_value(char, room)
        ts = @engine.territories
        return nil unless ts.active? && (h = ts.at(room).last)

        holder = h.controller ? ANSI.strip(ts.controller_name(h.controller).to_s) : nil
        state = SAME_STATE.fetch(h.state, h.state)
        special = if h.suspended? then "suspended"
                  elsif %w[contested occupied restricted abandoned].include?(state) then state
                  elsif holder.nil? then h.protected? ? "protected" : "unclaimed"
                  end
        color, pattern = STATES[special] || [holder_color(holder), h.protected? ? "outline" : "solid"]
        rel = holder && ts.standing_with(char, h)
        [[ANSI.strip(h.name), holder ? "held by #{holder}" : nil, special, rel == "hostile" ? "hostile to you" : nil].compact.join(", "), color, pattern]
      end

      # The same holder has the same color wherever it is seen.
      def holder_color(name) = CYCLE[name.to_s.sum % CYCLE.size]

      def border_value(room)
        ts = @engine.territories
        return nil unless ts.active? && (h = ts.at(room).last)

        out = room.exits.each_value.reject(&:concealed?).any? { |ex| (to = world.room(ex.to)) && !ts.at(to).last.equal?(h) }
        out ? ["border of #{ANSI.strip(h.name)}", holder_color(h.controller && ts.controller_name(h.controller)), "outline"] : nil
      end

      # One's own only: whose the others are is nobody's business.
      def property_value(char, room)
        ps = @engine.properties
        return nil unless ps.active? && (p = ps.at(room))
        return [ANSI.strip(p.name), "bgreen", "solid"] if ps.share_of(char, p).positive?

        roles = ps.roles_of(char, p)
        roles.include?("tenant") ? ["#{ANSI.strip(p.name)} (rented)", "bcyan", "hatched"] : nil
      end

      # A pack's or builder's own (map_overlay).
      def defined_value(char, room, id)
        d = @defs.get("map_overlay", id) or return nil
        v = if d.hook
              YamiMUD.best_effort("map_overlay #{id}") { Security::Guard.section("map_overlay #{id}") { d.hook.call(room, char) } }
            else
              world.env(room)[d["attribute"]]
            end
        return nil if v.nil? || v == false

        if d["ranges"] && v.is_a?(Numeric)
          r = d["ranges"].select { |x| x["from"].nil? || v >= x["from"] }.max_by { |x| x["from"] || -Float::INFINITY } or return nil
          return [r["label"], r["color"], d["patterns"]&.[](r["label"])]
        end
        label = ANSI.strip(Array(v).join(", "))[0, 60]
        [label, d["colors"]&.[](label), d["patterns"]&.[](label)]
      end
    end
  end
end
