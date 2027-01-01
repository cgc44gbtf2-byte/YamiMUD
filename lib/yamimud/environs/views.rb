# frozen_string_literal: true

module YamiMUD
  module Environs
    # Environments in words and for clients (mixed into System). Only what
    # matters is told: on a meadow nothing but its name and temperature.
    module Views
      def type_name(place) = @defs.type(place.type)&.name || @engine.mapping.layer(place.type).name

      # [[label, text, worry]] of what is not normal here.
      def readings(place, e = nil)
        out = []
        out << ["Temperature", "#{place.num('temperature').round} °C", place.num("temperature") < 0 || place.num("temperature") > 38]
        out << ["Depth", meters(place["water_depth"]), false] if place.water? && place["water_depth"]
        out << ["Altitude", meters(place.altitude), false] if place.medium == "air"
        out << ["Pressure", "#{place.num('pressure').round(2)} atm", place.num("pressure") < 0.6 || place.num("pressure") > 3] if (place.num("pressure") - 1).abs > 0.05
        out << ["Gravity", "#{place.num('gravity').round(2)} g#{(n = gravity_of(place)&.name) ? " (#{n.downcase})" : ''}", (place.num("gravity") - 1).abs > 0.5] if place.num("gravity") != 1.0
        what, share = breath_of(place)
        air = if what.nil? then ["none", true]
              elsif what == "water" then ["water", !e.nil? && !outfit(e).breathes.include?("water")]
              else [share >= 0.99 ? nil : "#{(share * 100).round}% of normal", share * 100 < policy("oxygen_thin").to_f]
              end
        gas = @defs.atmosphere(place["atmosphere"])
        out << ["Air", (air[0] == "none" && gas ? "none (#{gas.name.downcase})" : [gas&.name, air[0]].compact.join(", ")), air[1]] if place.medium != "underwater" && (air[0] || gas)
        out << ["Radiation", place.num("radiation").round(1).to_s, true] if place.num("radiation").positive?
        out << ["Poison in the #{place.medium == 'underwater' ? 'water' : 'air'}", "#{place.num('toxicity').round}%", true] if place.num("toxicity").positive?
        out << ["Corrosion", "#{place.num('corrosion').round}%", true] if place.num("corrosion").positive?
        out << ["Humidity", "#{place.num('humidity').round}%", false] if place["humidity"]
        dir, speed = wind(place)
        out << ["Wind", "#{speed.round} km/h#{" toward the #{dir}" if dir}", speed > 60] if speed.positive?
        dir, speed = current(place)
        out << ["Current", "#{speed.round(1)}#{" #{dir}" if dir}", speed >= policy("drift_from").to_f] if speed.positive?
        out << ["Waves", meters(place["waves"]), place.num("waves") >= 3] if place.water? && place.num("waves").positive?
        out << ["Salt", "#{place.num('salinity').round} g/kg", false] if place.water? && place["salinity"]
        out << ["Water", "cloudy (#{place.num('turbidity').round}%)", false] if place.water? && place.num("turbidity") >= 20
        out
      end

      def environment_text(e)
        place = place_of(e)
        lines = [Commands::Views.heading(e, type_name(place), ANSI.strip(place.room.name))]
        lines << "  {dim}(This area is older than the environments here and stays as it was: 'environment areas'.){x}" if ordinary?(place.room) && vehicles.staff?(e)
        width = 0
        rows = readings(place, e)
        width = rows.map { |l, *| l.size }.max.to_i + 1
        rows.each { |l, text, worry| lines << "  #{"#{l}:".ljust(width)} #{worry ? "{yellow}#{text}{x}" : text}" }
        how, _share, item = breathing(e, place)
        lines << case how
                 when :supply then "You breathe from #{item.name}: #{Mapping.seconds(air_left(item))} left."
                 when :none then "{red}You cannot breathe here.{x}"
                 when :thin then "{yellow}The air is thin.{x}"
                 end
        exposures_on(e, place).each { |x, f| lines << "{yellow}#{x.name}{x}#{stage_words(e, x, f)}" }
        (levels(e).keys - exposures_on(e, place).map { |x, _| x.id }).each { |id| (x = @defs.exposure(id)) && lines << "#{x.name} is wearing off#{stage_words(e, x, 0)}" }
        ways = usable(e, place)
        lines << "You can: #{ways.map { |c| (c['verb'] || c.name).downcase }.uniq.join(', ')}." unless ways.empty?
        lines.compact.join("\n")
      end

      def stage_words(e, x, f)
        t = @tracks[e]
        i = t&.stage&.[](x.id)
        s = i && Array(x["stages"])[i]
        parts = []
        parts << s["name"] if s && s["name"]
        parts << "level #{level(e, x.id).round} of #{(x.data.dig('accumulate', 'max') || 100).round}" if x["accumulate"] && level(e, x.id) >= 1
        parts << "strong" if f > 2
        parts.empty? ? "" : " (#{parts.join(', ')})"
      end

      def depth_text(e)
        place = place_of(e)
        case place.medium
        when "underwater" then "You are #{meters(place['water_depth'])} deep. The pressure is #{place.num('pressure').round(1)} atm.#{limit_words(e, place)}"
        when "water" then place["water_depth"] ? "The water is #{meters(place['water_depth'])} deep here. You are at the surface." : "You are at the surface."
        when "air" then "You are #{meters(place.altitude)} up in the air."
        when "space" then "There is no depth here, only distance."
        else place.altitude.zero? ? "You are on solid ground." : "You are on solid ground, #{meters(place.altitude)} above the sea."
        end
      end

      def limit_words(e, place)
        deepest = usable(e, place).filter_map { |c| depth_limit(e, c) }.max
        deepest ? " You can go down to #{meters(deepest)}." : ""
      end

      def water_text(e)
        place = place_of(e)
        return "There is no water here." unless place.water?

        rows = readings(place, e).select { |l, *| ["Temperature", "Depth", "Current", "Waves", "Salt", "Water", "Poison in the water"].include?(l) }
        b = buoyancy(e)
        floats = b.positive? ? "You float (#{b.round(1)})." : "You are too heavy to float (#{b.round(1)})."
        (rows.map { |l, t, w| "#{l}: #{w ? "{yellow}#{t}{x}" : t}" } + [floats]).join("\n")
      end

      # A vessel's own page: hull, compartments, life support.
      def vessel_text(v)
        h = hull_of(v)
        ls = support_of(v)
        out = v.room && at(v.room)
        lines = []
        lines << "Hull: #{h.name}#{", down to #{meters(h['max_depth'])}" if h['max_depth']}#{", up to #{meters(h['max_altitude'])}" if h['max_altitude']}. Outside: #{type_name(out)}#{" at #{meters(out['water_depth'])}" if out.medium == 'underwater'}#{" at #{meters(out.altitude)}" if out.medium == 'air'}." if h && out
        s = ship(v)
        words = []
        words << "at anchor" if s["anc"]
        words << "ballasted to #{s['bal']}%" if s["bal"]
        words << "leaning by #{listing(v).round} degrees" if listing(v) >= 3
        words << "sunk" if s["sunk"]
        words << "charging its drive" if s["jump"]
        lines << "It is #{words.join(', ')}." unless words.empty?
        lines << "{yellow}The safety limits are off.{x}" if s["ov"]
        pumps = h && h["pumps"].to_f.positive?
        lines << (s["pump"] == "off" ? "The pumps are off." : "{yellow}The pumps get no power from life support.{x}") if s["pump"] == "off" || (pumps && vehicles.powered?(v) && pump_rate(v).zero?)
        lines << "Lift: #{lift(v).round} (it #{lift(v).negative? ? 'sinks' : 'floats'})." if h && h["ballast"]
        if ls
          level, how = support_state(v)
          lines << "Life support: #{{ 'on' => level > 0.95 ? '{green}working{x}' : "{yellow}working at #{(level * 100).round}%{x}", 'reserve' => "{red}on its reserve, #{Mapping.seconds(reserve_left(v))} left{x}", 'off' => '{red}off{x}' }[how] || how}."
        end
        lines.concat(cell_lines(v)) if h || ls
        if (d = drive_of(v))
          left = s["cd"].to_f - wall
          lines << "Drive: #{d.name}#{left.positive? ? ", ready in #{Mapping.seconds(left)}" : ', ready'}."
        end
        lines
      end

      def cell_lines(v)
        rows = cells(v).filter_map do |k|
          c = cell(v, k)
          bits = []
          bits << "{red}breached{x}" if c["b"].to_f.positive?
          bits << "{red}#{c['w'].round}% under water{x}" if c["w"].to_f >= 1
          if sealed_hull?(v)
            p = cell_value(v, k, "p")
            o = cell_value(v, k, "o")
            bits << "#{'{yellow}' if p < 0.6}#{p.round(2)} atm{x}" if (p - nominal(v, "p")).abs >= 0.05
            bits << "#{'{yellow}' if o < 60}oxygen #{o.round}%{x}" if o < 95
            bits << "#{cell_value(v, k, 't').round} °C" if (cell_value(v, k, "t") - nominal(v, "t")).abs >= 5
          end
          bits.empty? ? nil : "  #{cell_name(v, k).delete_prefix('the ')}: #{bits.join(', ')}"
        end
        rows.empty? ? [] : ["Compartments:"] + rows
      end

      # -- GMCP: Char.Environment, and "environment" of Char.Vehicle ----------------------------------------------

      GMCP_VERSION = 1

      # Only what is so for this character now; nothing about other places.
      def payload(e)
        place = place_of(e) or return nil
        how, share, item = breathing(e, place)
        out = { "type" => place.type, "name" => type_name(place), "medium" => place.medium, "temperature" => place.num("temperature").round(1) }
        out["pressure"] = place.num("pressure").round(2) if (place.num("pressure") - 1).abs > 0.05
        out["gravity"] = place.num("gravity").round(2) if place.num("gravity") != 1.0
        out["oxygen"] = (breath_of(place)&.last.to_f * 100).round if place.medium != "underwater" && breath_of(place)&.last.to_f < 0.99
        out["radiation"] = place.num("radiation").round(2) if place.num("radiation").positive?
        out["toxicity"] = place.num("toxicity").round if place.num("toxicity").positive?
        out["corrosion"] = place.num("corrosion").round if place.num("corrosion").positive?
        out["depth"] = place.num("water_depth").round(1) if place.water? && place["water_depth"]
        out["altitude"] = place.altitude.round if place.medium == "air"
        out["atmosphere"] = place["atmosphere"] if place["atmosphere"]
        out["composition"] = place["composition"] if place["composition"]
        dir, n = current(place)
        out["current"] = [dir, n.round(1)] if n.positive?
        dir, n = wind(place)
        out["wind"] = [dir, n.round] if n.positive?
        out["waves"] = place.num("waves").round(1) if place.water? && place.num("waves").positive?
        out["breathing"] = how.to_s if how != :natural
        out["supply"] = { "name" => item.name, "seconds" => (air_left(item) / 5).round * 5, "of" => air_capacity(item).round } if item
        out["share"] = share.round(2) if how == :thin
        list = exposures_on(e, place).map do |x, f|
          { "id" => x.id, "name" => x.name, "strength" => f.round(1), "level" => level(e, x.id).round, "stage" => @tracks[e]&.stage&.[](x.id) }.compact
        end
        fading = levels(e).keys - list.map { |h| h["id"] }
        fading.each { |id| (x = @defs.exposure(id)) && list << { "id" => id, "name" => x.name, "level" => level(e, id).round, "fading" => true, "stage" => @tracks[e]&.stage&.[](id) }.compact }
        out["exposures"] = list unless list.empty?
        ways = capabilities_of(e).reject { |c| c["everyone"] && c["media"].nil? }
        out["ways"] = ways.map { |c| { "id" => c.id, "name" => c.name, "here" => problem(e, c, place).nil? } } unless ways.empty?
        out["gait"] = mine(e)["gait"] if mine(e)["gait"]
        out["stance"] = stance(e) if stance(e)
        out["warnings"] = readings(place, e).select { |r| r[2] }.map { |l, t, _| "#{l}: #{t}" }
        out.delete("warnings") if out["warnings"].empty?
        out
      end

      # A place of which there is nothing to say.
      def plain?(h) = h.nil? || ((h.keys - %w[type name medium temperature atmosphere composition wind humidity ways]).empty? && h["medium"] == "ground" && h["temperature"].between?(0, 38))

      def vessel_payload(v)
        return nil unless active? && vessel?(v)

        h = hull_of(v)
        out = {}
        out["hull"] = { "name" => h.name, "max_depth" => h["max_depth"], "max_altitude" => h["max_altitude"] }.compact if h
        if v.room
          p = at(v.room)
          out["outside"] = { "type" => p.type, "medium" => p.medium, "depth" => (p.num("water_depth") if p.water?), "altitude" => (p.altitude if p.medium == "air"), "pressure" => p.num("pressure").round(2) }.compact
        end
        if support_of(v)
          level, how = support_state(v)
          out["life_support"] = { "state" => how, "level" => (level * 100).round }
          out["life_support"]["reserve"] = reserve_left(v).round if how == "reserve"
        end
        s = ship(v)
        out["anchored"] = true if s["anc"]
        out["ballast"] = s["bal"] if s["bal"]
        out["sunk"] = true if s["sunk"]
        out["charging"] = true if s["jump"]
        out["flooding"] = flooding(v).round(1) if flooding(v) >= 0.5
        out["list"] = listing(v).round if listing(v) >= 2
        bad = cells(v).filter_map do |k|
          c = cell(v, k)
          next if c.empty?

          row = { "name" => cell_name(v, k).delete_prefix("the "), "breach" => (c["b"] if c["b"].to_f.positive?), "water" => (c["w"].round if c["w"].to_f >= 1) }
          row.merge!("pressure" => cell_value(v, k, "p").round(2), "oxygen" => cell_value(v, k, "o").round, "temperature" => cell_value(v, k, "t").round) if sealed_hull?(v)
          row.compact
        end
        out["compartments"] = bad unless bad.empty?
        g = support_of(v)&.dig("env", "gravity")
        out["gravity"] = g if g
        out["heading"] = heading(v) if heading(v)
        out["drive"] = drive_of(v).name if drive_of(v)
        out
      end

      def register_gmcp
        @engine.register_gmcp_package("Char.Environment", version: GMCP_VERSION, owner: :environs) { active? && config("gmcp", true) != false }
      end

      # Something about `e` may look different to its client.
      def mark(e)
        return unless e.is_a?(Character) && e.session

        @marked[e] = true
        return if @flushing

        @flushing = @engine.scheduler.after(0.3, owner: :environs, name: "environment protocol") do
          @flushing = nil
          flush
        end
      end

      def flush
        list = @marked.keys
        @marked.clear
        @sent.delete_if { |s, _| s.closed? } if @sent.size > 50
        list.each { |e| send_environment(e.session) if e.world && e.session }
      end

      def send_environment(session, force: false)
        e = session&.character or return
        return unless active? && config("gmcp", true) != false

        data = payload(e)
        data = { "type" => data&.[]("type"), "name" => data&.[]("name"), "medium" => data&.[]("medium"), "temperature" => data&.[]("temperature"), "plain" => true }.compact if plain?(data)
        return if !force && @sent[session] == data

        @sent[session] = data
        session.gmcp("Char.Environment", data)
      end
    end
  end
end
