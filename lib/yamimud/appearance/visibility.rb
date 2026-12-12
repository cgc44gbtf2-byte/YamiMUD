# frozen_string_literal: true

module YamiMUD
  module Appearance
    # What an observer can make out of an entity (mixed into
    # Appearance::System), from the systems that already know: the
    # environment (light, weather), entity flags (invisible, hidden, blind),
    # combat states (a state with the "blind" flag), vehicles (who is aboard
    # what, and how enclosed it is) and the observer's senses (entity flags
    # "sense_<id>", transformations' senses; what each sense allows is the
    # policy's "senses").
    #
    #   :full    seen properly
    #   :vague   a shape: dim light, distance, a windowed cabin
    #   :none    not perceived at all
    #
    # Every description, name, listing and client message asks here first,
    # so no command can show more than this allows.
    module Visibility
      LEVELS = { none: 0, vague: 1, full: 2 }.freeze

      def senses_of(e)
        list = entity_senses(e)
        live_list(e, "tf").each { |x| (d = @defs.transformation(x["tf"])) && list.concat(Array(d["senses"])) } if e.appearance_data?
        list.uniq
      end

      def sense_allows?(e, what) = senses_of(e).any? { |s| policy("senses").dig(s, what) == true }

      def blind?(e)
        return true if e.flag?("blind")

        c = @engine.combat
        return false unless c.enabled? && e.combat_data?

        c.states(e).each_key { |sid| return true if Array(c.defs.state(sid)&.[]("flags")).include?("blind") }
        false
      end

      def perception(observer, target, distance: 0)
        return :full if observer.nil? || observer.equal?(target)
        return :full if target.is_a?(Vehicle) && aboard_vehicle(observer).equal?(target) # (your own ride, dark or not)
        return :none if blind?(observer)

        if target.flag?("invisible") && !observer.flag?("see_invisible") && !sense_allows?(observer, "invisible")
          return :none
        end
        if (target.flag?("hidden") || combat_hidden?(target)) && !observer.flag?("see_hidden") && !spotted?(observer, target)
          return :none
        end

        room = observer.room
        level = :full
        env = world&.environment
        if room && env && target.room
          if dark_here?(target.room, observer) && !sense_allows?(observer, "dark")
            return :none
          end
          lvl = light_of(target.room)
          level = :vague if lvl < policy("dim_light").to_i && !observer.flag?("see_in_dark") && !sense_allows?(observer, "dark")
        end
        if distance.to_i.positive? # (a room away: a shape at best; not at all in rain, snow or fog, or further off)
          return :none if distance.to_i > 1

          w = env && target.room ? YamiMUD.best_effort("appearance: weather") { env.weather(target.room) } : nil
          return :none if %w[rain snow fog storm blizzard].include?(w.to_s) && !sense_allows?(observer, "dark")

          level = :vague
        end
        aboard = enclosure_level(observer, target)
        return :none if aboard == :none
        return :vague if aboard == :vague

        level
      end

      # The combat system's "hidden" state (an ambush, sneaking) hides too.
      def combat_hidden?(e)
        c = @engine.combat
        c.enabled? && e.combat_data? && c.has_state?(e, "hidden")
      end

      def aboard_vehicle(actor)
        vs = @engine.respond_to?(:vehicles) ? @engine.vehicles : nil
        vs&.enabled? ? vs.vehicle_of(actor) : nil
      end

      def perceives?(observer, target, distance: 0) = perception(observer, target, distance: distance) != :none

      # Environment#dark_for?, through the light memo below (0.28.0): the
      # environment's own check looks through every occupant's belongings
      # for a light, and perception asks it once per occupant, so a look in
      # a room of n NPCs cost n² (620 ms with 850 skeletons, measured).
      def dark_here?(room, viewer)
        return false if viewer&.flag?("see_in_dark")

        e = world.env(room)
        return false unless e.key?("lighting") || room.flag?("dark") || e.key?("calendar") || e.key?("climate")

        light_of(room) < World::Movement::DARK
      end

      # A room's light, remembered for a second (it moves with the clock
      # and the weather, not with every look); a room flagged dark or lit,
      # or someone carrying a light in or out, counts at once.
      def light_of(room)
        now = [Process.clock_gettime(Process::CLOCK_MONOTONIC).floor, room.flag?("dark"), room.contents.size]
        m = (@light_memo ||= {})
        hit = m[room.id]
        return hit[1] if hit && hit[0] == now

        m.clear if m.size > 10_000
        v = YamiMUD.best_effort("appearance: light") { world.environment.light(room) } || 100
        m[room.id] = [now, v]
        v
      end

      # Someone aboard a vehicle or mount, seen from outside it: as the
      # vehicle's enclosure allows ("open" mounts and open-top vehicles,
      # "windowed" cabins: a shape, "tinted"/"sealed": nothing, unless the
      # observer has a sense that sees into enclosed vehicles).
      def enclosure_level(observer, target)
        vs = @engine.vehicles
        return :full unless vs.enabled? && target.respond_to?(:aboard) && target.aboard

        v = world.find(target.aboard["v"]) or return :full
        return :full if vs.respond_to?(:inside?) && vs.inside?(target, v) && observer.room.equal?(target.room)
        return :full if observer.respond_to?(:aboard) && observer.aboard && observer.aboard["v"] == v.id

        case enclosure_of(v)
        when "sealed", "tinted" then sense_allows?(observer, "enclosed") ? :full : :none
        when "windowed" then sense_allows?(observer, "enclosed") ? :full : :vague
        else :full
        end
      end

      def enclosure_of(v)
        explicit = data_of(v)["enclosure"] || proto_look(v)["enclosure"]
        return explicit if explicit

        base_template(v)&.[]("enclosure") || (v.is_a?(Vehicle) ? "open" : "open")
      end

      # A hidden entity is spotted by a perception check (as disguises are
      # seen through), made once per observer and hiding (its "hidden_at").
      def spotted?(observer, target)
        key = [observer.id, target.id, target["hidden_at"].to_s, :hide]
        hit = @detections[key]
        return hit unless hit.nil?

        diff = (target["hide_difficulty"] || 50).to_f
        @detections[key] = roll_detect(observer, target, diff, kind: "hidden")
      end
    end
  end
end
