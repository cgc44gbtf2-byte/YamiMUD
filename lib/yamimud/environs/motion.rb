# frozen_string_literal: true

module YamiMUD
  module Environs
    # What moves people when they do not (mixed into System): falling, sinking,
    # rising and drifting; and what they can do about it (swim, dive, surface,
    # float, sink).
    #
    # It goes through the world's own exits, one room at a time, and never
    # where one may not go: a closed way, a private place or a room nobody
    # enters stops it. It costs no stamina and is nobody's step, so tolls are
    # not taken.
    module Motion
      STANCES = %w[float sink rise].freeze

      def stance(e) = mine(e)["stance"]

      def set_stance(e, what)
        return if stance(e) == what

        change_mine(e) { |h| what ? h["stance"] = what : h.delete("stance") }
        changed(e)
      end

      # Aboard something: it carries them.
      def carried?(e) = !seat(e).nil?

      # A way of moving that keeps one up where there is no ground.
      def held_up?(e, place)
        return true if outfit(e).tether && place.medium != "water"

        capabilities_of(e).any? { |c| c["lifts"] && problem(e, c, place).nil? }
      end

      # [what, direction, seconds a room takes, the exit], or nil.
      def moved_by?(e, place)
        return nil if place.nil? || place.cell || carried?(e) || world.travelling?(e)

        case place.medium
        when "air"
          return nil if !on?("aviation") || held_up?(e, place)

          glide = capabilities_of(e).any? { |c| c["glides"] && problem(e, c, place).nil? }
          pull(e, place, glide ? "glide" : "fall", "down", policy("fall_seconds").to_f * (glide ? 4 : 1))
        when "underwater", "water"
          on?("aquatic") ? by_water(e, place) : nil
        end
      end

      def by_water(e, place)
        s = stance(e)
        return pull(e, place, "sink", "down", policy("sink_seconds").to_f) if s == "sink"
        return pull(e, place, "rise", "up", policy("rise_seconds").to_f / 3.0) if s == "rise" && place.medium == "underwater"

        helpless = s == "float" || !held_up?(e, place)
        return nil unless helpless

        if on?("buoyancy")
          b = buoyancy(e)
          up = place.medium == "underwater" && b.positive? && pull(e, place, "rise", "up", policy("rise_seconds").to_f)
          return up if up

          down = b.negative? && pull(e, place, "sink", "down", policy("sink_seconds").to_f)
          return down if down
        end
        dir, strength = current(place)
        dir && strength >= policy("drift_from").to_f ? pull(e, place, "drift", dir, policy("drift_seconds").to_f / [strength / 3.0, 1.0].max) : nil
      end

      def pull(e, place, what, dir, seconds)
        ex = place.room.get_exit(dir)
        return nil if ex.nil? || ex.closed? || ex.dynamic? || ex.expired? || ex.secret? || ex.hidden?

        to = world.room(ex.to)
        return nil if to.nil? || to.flag?("no_entry")
        return nil if %w[rise drift].include?(what) && !at(to).water?
        return nil if what == "sink" && at(to).medium != "underwater"
        return nil if e.is_a?(Character) && @engine.mapping.closed?(e, to)

        [what, dir, seconds, to]
      end

      WORDS = {
        "fall" => ["You fall!", "$n falls."], "glide" => ["You glide down.", "$n glides down."], "sink" => ["You sink.", "$n sinks."],
        "rise" => ["You rise.", "$n rises."], "drift" => ["The current carries you along.", "$n drifts away."]
      }.freeze

      def move_by_itself(e, place, dt)
        t = @tracks[e] or return
        how = moved_by?(e, place)
        return t.beat.delete("move") if how.nil?

        what, dir, seconds, to = how
        t.beat["move"] = 0.0 if t.beat["how"] != what
        t.beat["how"] = what
        t.beat["move"] = t.beat["move"].to_f + dt
        return if t.beat["move"] < seconds

        t.beat["move"] = 0.0
        fallen = what == "fall" ? t.beat["fallen"].to_i + 1 : 0
        ev = publish(:environment_moving, entity: e, how: what, from: place.room, to: to)
        return if ev.respond_to?(:cancelled?) && ev.cancelled?

        say(e, WORDS[what][0])
        world.move_actor(e, to, direction: dir, leave_msg: WORDS[what][1].sub(/[.]\z/, "."))
        t.beat["fallen"] = fallen
        e.send_text(Commands::Views.arrival(to, e, engine: @engine)) if e.is_a?(Character)
        # (down on the ground, or into the water)
        land_hard(e, t, fallen) if what == "fall" && at(to).medium != "air"
      end

      def land_hard(e, t, rooms)
        t.beat.delete("fallen")
        place = at(e.room)
        g = gravity_of(place)
        n = policy("fall_damage").to_f * rooms * place.num("gravity") * (g && g["falls"] || 1.0).to_f
        n *= 0.3 if place.water?
        n *= 0.05 if outfit(e).parachute
        n = [n, policy("fall_max").to_f].min
        publish(:environment_landed, entity: e, rooms: rooms, damage: n)
        how_far = Schema::SEVERITIES.index(config("severity", "death").to_s) || 3
        return say(e, outfit(e).parachute ? "Your parachute lets you down gently." : "You land safely.") if n < 1 || how_far < 2 || outfit(e).parachute

        rpg = @engine.rpg
        vital = @engine.combat.enabled? ? @engine.combat.vital_id(e) : policy("vital")
        return unless rpg.resources? && rpg.block(e)&.has_resource?(vital)

        n = [n, rpg.resource_value(e, vital).to_f - 1.0].min if how_far < 3
        return unless n.positive?

        say(e, place.water? ? "{red}You hit the water hard.{x}" : "{red}You hit the ground hard.{x}")
        rpg.consume(e, vital, n, partial: true, reason: :environment)
        return unless @engine.combat.enabled? && rpg.resource_value(e, vital).to_f <= 0

        clear_exposures(e)
        @engine.combat.check_defeat(e, by: nil, act: nil)
      end

      # -- in the water, by one's own will ------------------------------------------------------------------

      # The way down (or up) from here through water: an exit's direction.
      def water_way(e, dir)
        from = place_of(e)
        ways = e.room.exits.each_value.select { |x| !x.hidden? && !x.dynamic? && (!x.secret? || world.discovered?(e, e.room, x)) }
        ways.sort_by { |x| x.direction == dir ? 0 : 1 }.find { |x| (to = world.room(x.to)) && way_goes?(from, at(to), dir) }&.direction
      end

      def way_goes?(from, to, dir)
        return false unless to.water? || dir == "up"

        dir == "down" ? to.medium == "underwater" && (from.medium == "water" || to.num("water_depth") > from.num("water_depth")) : to.medium != "underwater" || to.num("water_depth") < from.num("water_depth")
      end

      # Did it get deeper or shallower too fast? (exposure "decompression" of a pack)
      def came_up(e, from, to)
        return unless on?("pressure") && @defs.exposure("decompression") && from && to

        a = at(from)
        b = at(to)
        drop = a["pressure"].to_f - b["pressure"].to_f
        return unless drop > 1.0 && b.medium != "air"

        x = @defs.exposure("decompression")
        o = outfit(e)
        return if o.immune.include?(x.id)

        n = (drop - 1.0) * (x.data.dig("accumulate", "rate") || 1).to_f * (1.0 - o.blocks["pressure"]) * (stance(e) == "rise" ? 2.0 : 0.5)
        return unless n >= 1

        change_mine(e) { |h| (h["levels"] ||= {})["decompression"] = [(h["levels"]["decompression"].to_f + n), (x.data.dig("accumulate", "max") || 100).to_f].min.round(2) }
      end
    end
  end
end
