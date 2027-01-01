# frozen_string_literal: true

module YamiMUD
  module Vehicles
    # Sensors and targeting (mixed into System).
    #
    # A vehicle senses through its sensor profile (a horse's eyes and ears)
    # and its working sensor components (radar, sonar, thermal...), each a
    # sensor type that detects some signatures within a range of rooms,
    # through walls or not. A search is bounded: breadth-first along exits,
    # at most the longest range or policy sensors.max_rooms rooms out.
    # Detection strength falls with distance and rises with the target's
    # scale (signature); concealment (room cover), countermeasures and ECM
    # lower it. Sensor damage and the sensors power channel scale strength,
    # never range. A pilot's Perception can only shorten a lock (through the
    # control policy's "perception" mapping); it never adds range.
    module Sensors
      Contact = Struct.new(:entity, :rooms, :direction, :sensor, :strength, keyword_init: true)

      def sensor_suite(v)
        out = {}
        if (prof = @defs.sensors(spec(v)&.[]("sensors")))
          (prof["sensors"] || {}).each { |t, s| out[t] = { "range" => s["range"].to_i, "acquisition" => (s["acquisition"] || 0.5).to_f } }
        end
        components(v).each do |_, _, d, f|
          s = d["sensor"] or next
          next unless f.positive? && @defs.sensor(s["type"])

          cur = out[s["type"]]
          rng = (s["range"] || @defs.sensor(s["type"])["range"]).to_i
          acq = (s["acquisition"] || @defs.sensor(s["type"])["acquisition"] || 0.5).to_f * f
          out[s["type"]] = { "range" => [cur&.[]("range").to_i, rng].max, "acquisition" => [cur&.[]("acquisition").to_f, acq].max }
        end
        out
      end

      # What a target shows: signature kinds and size.
      def signature_kinds(t)
        if controllable?(t) && !biological?(t)
          k = %w[mechanical visual]
          k += %w[thermal energy radar] if powered?(t)
          k
        elsif t.is_a?(Item)
          %w[visual]
        else
          %w[biological visual thermal]
        end
      end

      # What a contact is called on a reader's screen (0.22.2). Sensors
      # identify vehicles by type; people and creatures are shown as the
      # reader sees them at that distance ("Cy" only to someone who knows
      # her, a description to a stranger), and as a bare signature when
      # they can't be seen at all: a sensor finds them, it doesn't recognise
      # them.
      def contact_label(c, viewer)
        e = c.entity
        app = world.appearance
        return e.name unless viewer && app&.active? && e.is_a?(Actor) && !e.equal?(viewer)

        if app.perceives?(viewer, e, distance: c.rooms)
          ANSI.strip(app.display_name(e, viewer, distance: c.rooms))
        else
          signature_kinds(e).include?("biological") ? "a life sign" : "a contact"
        end
      end

      # A locked target named to the whole crew: as each sees them when it
      # shares the vehicle's room, otherwise by its signature (0.22.2).
      def lock_name(v, target)
        return target.name unless target.is_a?(Actor)
        return target.pn if target.room.equal?(v.room)

        signature_kinds(target).include?("biological") ? "a life sign" : "a contact"
      end

      # The contact a reader means by `spec` ("2.life", "red-haired",
      # "jeep"): matched against what their screen shows, never against a
      # name they don't know. Vehicles keep their names and keywords.
      def sensor_find(v, viewer, spec)
        n, word = Targeting.parse(spec)
        return nil if n == :all || n.to_i < 1 || word.to_s.empty?

        app = world.appearance
        hits = scan(v).select do |c|
          e = c.entity
          if viewer && app&.active? && e.is_a?(Actor) && !e.equal?(viewer)
            app.words_match?([contact_label(c, viewer)], word.downcase)
          else
            e.matches?(word)
          end
        end
        hits[n - 1]
      end

      # Contacts within the suite's ranges, nearest first.
      def scan(v, max: nil)
        suite = sensor_suite(v)
        return [] if suite.empty? || !v.room

        factor = (vd(v)["sen"] || 1.0).to_f
        factor *= channel_factor(v, "sensors") unless biological?(v) || channels(v).empty?
        reach = [suite.values.map { |s| s["range"] }.max.to_i, (max || policy("sensors")["max_rooms"]).to_i].min
        walls = suite.keys.any? { |t| @defs.sensor(t)&.[]("through_walls") }
        found = {}
        visit = [[v.room, 0, nil]]
        seen = { v.room.id => true }
        until visit.empty?
          room, depth, dir = visit.shift
          room.contents.each do |e|
            next if e.equal?(v) || occupants_of(v).include?(e) || !(e.is_a?(Actor) || controllable?(e))
            next if e.is_a?(Character) && @aboard[e] && !inside?(e, @aboard[e]) && @aboard[e].room.equal?(room) && found.key?(@aboard[e].id)

            best = nil
            suite.each do |t, s|
              st = @defs.sensor(t) or next
              next if depth > s["range"]
              next unless (Array(st["detects"]) & signature_kinds(e)).any? || Array(st["detects"]).include?("all")

              str = s["acquisition"] * (1.0 - (depth.to_f / (s["range"] + 1))) * factor
              str *= 1.0 + (policy("scale")["detect_per_rank"].to_f * (rank_of(e) - rank_of(v)))
              str *= 1.0 - (world.env(room)["cover"].to_f / 200.0)
              str *= @engine.environs.sensing(st, v.room, room)
              str *= 1.0 - stealth_of(e, st)
              str = formula(:sensor, str, v, e, t).to_f unless @defs.hooks.dig(:formulas, :sensor).to_a.empty?
              str = str.clamp(0.0, 1.0)
              best = [t, str] if str > 0.15 && (best.nil? || str > best[1])
            end
            next unless best

            found[e.id] = Contact.new(entity: e, rooms: depth, direction: dir, sensor: best[0], strength: best[1].round(3))
          end
          next if depth >= reach

          room.exits.each_value do |ex|
            next if ex.secret? || ex.hidden?
            next if ex.closed? && !walls

            to = world.room(ex.to) or next
            next if seen[to.id]

            seen[to.id] = true
            visit << [to, depth + 1, dir || ex.direction]
          end
        end
        found.values.sort_by { |c| [c.rooms, -c.strength] }
      end

      # Countermeasures and ECM of a target's working components.
      def stealth_of(e, sensor_def)
        return 0.0 unless controllable?(e)

        s = 0.0
        components(e).each do |_, _, d, f|
          next unless f.positive?

          countered = Array(sensor_def["countered_by"])
          s += d["ecm"].to_f * f if countered.empty? || countered.include?("ecm")
          s += d["countermeasure"].to_f * f if countered.include?("countermeasure")
        end
        s.clamp(0.0, 0.9)
      end

      # Locks a sensor contact: after the lock time (sensor type's lock /
      # (1 + the control policy's perception)), attacks at it are easier.
      def lockon(actor, v, target)
        raise ValidationError, "You can't work #{v.name}'s sensors from there." unless can?(actor, v, "sensors") || can?(actor, v, "gunner") || can?(actor, v, "control")
        if (why = restriction(v, "sensors"))
          raise ValidationError, "#{v.name}'s sensors are #{why}."
        end

        c = scan(v).find { |x| x.entity.equal?(target) } or raise ValidationError, "#{v.name}'s sensors don't show #{target.respond_to?(:pn) ? target.pn : target.name}."
        base = (@defs.sensor(c.sensor)&.[]("lock") || policy("sensors")["lock"]).to_f
        assist = mapped_value(v, "perception")
        seconds = (base / (1.0 + (assist / 50.0))).round(2)
        vd(v)["lk"] = { "t" => target.id, "ready" => (wall_now + seconds).round(2), "s" => c.sensor }
        dirty(v, soft: true)
        actor.send_text("Locking on to #{contact_label(c, actor)} (#{seconds}s)...") if actor.is_a?(Character)
        @engine.scheduler.after(seconds, owner: v, name: "lock #{v.id}") do
          lk = vd(v)["lk"]
          if lk && lk["t"] == target.id && target.world
            tell_occupants(v, "{bgreen}Target locked: #{lock_name(v, target)}.{x}", controller_too: true)
            publish(:locked, vehicle: v, target: target)
            mark(v)
          end
        end
        mark(v)
        seconds
      end

      def lock_target(v)
        lk = vd(v)["lk"] or return nil
        return nil if lk["ready"].to_f > wall_now

        world.find(lk["t"])
      end

      def locked_bonus(v, target)
        lk = vd(v)["lk"] or return 0.0
        return 0.0 unless lk["t"] == target.id && lk["ready"].to_f <= wall_now

        0.1
      end

      # Combat asks whether a machine can aim at what its people cannot see: in
      # the dark, in fog, in murky water. It can at a target it is locked on to,
      # while the sensor that found it still reaches it and works here.
      def locked_on?(v, target, rooms)
        return nil unless v.is_a?(Vehicle) && (lk = vd(v)["lk"]) && lk["t"] == target.id && lk["ready"].to_f <= wall_now

        s = sensor_suite(v)[lk["s"]] or return nil
        return nil if rooms > s["range"].to_i || restriction(v, "sensors")

        @engine.environs.sensing(@defs.sensor(lk["s"]), v.room, target.room).positive? ? true : nil
      end

      # A combat statistic as the vehicle's control policy defines it
      # (statistics of the vehicle and, if named, of its controller).
      def mapped_value(v, stat)
        m = control_policy(v)&.dig("stats", stat)
        return stat(v, stat) unless m

        c = controller(v)
        m.sum do |k, w|
          src = k.to_s.start_with?("controller.") ? c : v
          src ? stat(src, k.to_s.delete_prefix("controller.").delete_prefix("combatant.")) * w.to_f : 0.0
        end
      end
    end
  end
end
