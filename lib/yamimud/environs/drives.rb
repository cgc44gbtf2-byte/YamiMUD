# frozen_string_literal: true

module YamiMUD
  module Environs
    # Long ways at once (mixed into System): jump, warp, a gate opened by the
    # ship itself. Ordinary space travel is ordinary movement: sectors are
    # rooms, their exits have a duration, a route is a route.
    #
    # A vehicle_drive takes a vessel from a place of one of its `from` types to
    # a room its pilot knows with one of its `flags` and `to` types, no farther
    # than `range` (measured by `distance`). It charges first. Everything is checked again when it has,
    # and only then is anything spent, in the same moment as the jump; so what
    # breaks it off (damage, a fight, power failure, a restart, the pilot
    # leaving) costs nothing and leaves the vessel where it is.
    module Drives
      def jump_problem(v, e, d, dest)
        here = at(v.room)
        return "#{d.name} does not work here." if d["from"] && !d["from"].include?(here.type)
        return "#{v.name} is on the move." if vehicles.moving?(v)
        return "#{v.name} is docked." if vehicles.docked?(v)
        return "#{v.name} can't jump: #{vehicles.restriction(v, 'move')}." if vehicles.restriction(v, "move")
        return "#{v.name} is in a fight." if @engine.combat.enabled? && @engine.combat.engaged?(v)
        left = ship(v)["cd"].to_f - wall
        return "The drive is not ready yet (#{Mapping.seconds(left)})." if left.positive?
        if d["requires"] && e
          ok, why = Gear::Conditions.check(@engine, e, d["requires"])
          return "You need #{why}." unless ok
        end
        return nil unless dest
        return "You are there already." if dest.equal?(v.room)
        return "You do not know such a place." if e.is_a?(Character) && !@engine.mapping.known?(e, dest)
        why = jump_barrier(d, v.room, dest)
        return "#{d.name} cannot reach that place#{": #{why}" if why.is_a?(String)}." if why

        short = (d["cost"] || {}).find { |r, n| @engine.rpg.resource_value(v, r).to_f < n.to_f }
        short ? "#{v.name} has not enough #{@engine.rpg.defs.resource(short[0])&.name&.downcase || short[0]}: #{short[1].round} needed." : nil
      end

      def jump_target?(d, room, from, near = nil) = !jump_barrier(d, from, room, near)

      # What keeps a drive from taking a vessel from one room to another: nil
      # for nothing, true for a place it isn't made for, or why in words. A
      # limit that cannot be checked is not kept, so a distance that nobody
      # knows is too far. The list of places asks this as well as the jump, so
      # whatever depends on the place belongs here.
      def jump_barrier(d, from, room, near = nil)
        return true if room.flag?("vehicle_interior")

        flags = d["flags"] || %w[jump_point]
        return true unless flags.empty? || flags.any? { |f| room.flag?(f) }
        return true if d["to"] && !d["to"].include?(at(room).type)
        return "vehicles cannot go there" if room.flag?("no_vehicles") || room.flag?("no_entry") || world.restricted?(room, "no_teleport")

        if d["level"]
          here, there = [from, room].map { |r| world.zone_of(r, d["level"])&.key }
          word = d["level"].tr("_", " ")
          return "it is not known in which #{word} #{here ? 'it' : 'this place'} is" unless here && there
          return "it is in another #{word}" if here != there
        end
        d["range"] ? out_of_range(d, from, room, near) : nil
      end

      # How far is measured as the drive says (`distance`): map, the largest
      # difference of the coordinates on one map; exits, moves through exits;
      # map_or_any, as map, and what cannot be measured is near enough.
      def out_of_range(d, from, room, near)
        most = d["range"].to_f
        if d["distance"] == "exits"
          return (near || rooms_near(from, most)).key?(room) ? nil : "it is more than #{format('%g', most)} rooms away"
        end

        lost = [from, room].find { |r| !r.coords }
        if lost || world.room_space(from) != world.room_space(room)
          return nil if d["distance"] == "map_or_any"

          return "the distance is not known, because #{if lost then "#{lost.equal?(from) ? 'this place' : 'it'} has no position on the map" else 'it is on another map' end}"
        end
        far = from.coords.zip(room.coords).map { |a, b| (a - b).abs }.max
        far > most ? "it is #{far} rooms away, and the range is #{format('%g', most)}" : nil
      end

      # Every room within so many moves, and how many.
      def rooms_near(from, most)
        near = { from => 0 }.compare_by_identity
        todo = [from]
        while (r = todo.shift)
          next if near[r] + 1 > most

          r.exits.each_value do |x|
            to = world.room(x.to) or next
            near.key?(to) || (near[to] = near[r] + 1) && todo.push(to)
          end
        end
        near
      end

      # Where a pilot could go now: rooms they know.
      def jump_targets(v, e)
        d = drive_of(v) or return []
        near = rooms_near(v.room, d["range"].to_f) if d["range"] && d["distance"] == "exits"
        places_known(v, e).select { |r| jump_target?(d, r, v.room, near) }.sort_by(&:name).first(50)
      end

      def places_known(v, e)
        known = e.is_a?(Character) ? e.explored.filter_map { |id| world.room(id) } : world.areas.values.flat_map { |a| a.rooms.values }
        known.select { |r| !r.equal?(v.room) && (!e.is_a?(Character) || @engine.mapping.known?(e, r)) }
      end

      def jump(v, e, dest)
        d = drive_of(v) or raise ValidationError, "#{v.name} has no drive for that."
        raise ValidationError, "The drive is charging already." if ship(v)["jump"]

        why = jump_problem(v, e, d, dest) and raise ValidationError, why
        ev = publish(:drive_charging, vehicle: v, drive: d.id, to: dest, by: e)
        raise ValidationError, ev.cancel_reason || "The drive does not start." if ev.respond_to?(:cancelled?) && ev.cancelled?

        vehicles.stop_route(v)
        wait = [d["charge"].to_f, 0.1].max
        change_ship(v) { |s| s["jump"] = { "to" => dest.id, "by" => e&.name } }
        @jumps[v] = @engine.scheduler.after(wait, owner: v, name: "drive of #{v.id}") { YamiMUD.best_effort("drive of #{v.id}") { jump_now(v, e, d, dest) } }
        tell_ship(v, "#{d.name} is charging: #{Mapping.seconds(wait)}.")
        vehicles.mark(v)
        wait
      end

      def break_off(v, why = nil)
        return false unless ship(v)["jump"]

        @jumps.delete(v)&.cancel!
        change_ship(v) { |s| s.delete("jump") }
        tell_ship(v, "{yellow}The drive shuts down#{": #{why}" if why}.{x}")
        publish(:drive_stopped, vehicle: v, reason: why)
        vehicles.mark(v)
        true
      end

      def jump_now(v, e, d, dest)
        @jumps.delete(v)
        return unless v.world && ship(v)["jump"]

        change_ship(v) { |s| s.delete("jump") }
        gone = e && !vehicles.can?(e, v, "steer") && !vehicles.can?(e, v, "navigate") && "nobody is at the controls"
        why = gone || (world.room(dest.id).nil? && "that place is gone") || jump_problem(v, e, d, dest)
        if why
          tell_ship(v, "{yellow}The jump fails: #{why.to_s.sub(/\.\z/, '')}.{x}")
          publish(:drive_stopped, vehicle: v, reason: why)
          return
        end
        @engine.rpg.atomic(reason: :movement) { |x| d["cost"].each { |r, n| x.on(v).consume(r, n) } } if d["cost"] && !d["cost"].empty?
        from = v.room
        change_ship(v) { |s| s["cd"] = (wall + d["cooldown"].to_f).round(1) } if d["cooldown"].to_f.positive?
        from.broadcast("#{v.name.sub(/\A./, &:upcase)} vanishes.")
        vehicles.relocate(v, dest)
        dest.broadcast("#{v.name.sub(/\A./, &:upcase)} appears.")
        tell_ship(v, "{green}#{d['message'] || "You arrive at #{ANSI.strip(dest.name)}."}{x}")
        vehicles.history!(v, e || "system", "jumped to #{dest.id}")
        publish(:drive_jumped, vehicle: v, drive: d.id, from: from, to: dest, by: e)
        touch_ship(v)
      rescue RPG::InsufficientResource => err
        tell_ship(v, "{yellow}The jump fails: #{err.message}{x}")
      end
    end
  end
end
