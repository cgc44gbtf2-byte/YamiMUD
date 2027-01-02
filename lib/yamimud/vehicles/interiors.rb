# frozen_string_literal: true

module YamiMUD
  module Vehicles
    # Interiors, docking and nested transport (mixed into System).
    #
    # A vehicle with an interior template (a tank's crew compartment and
    # turret, a ship's bridge, engineering, hold, sick bay and quarters)
    # gets its own small area of real rooms when it is made. Those rooms
    # never move: their "outside" is wherever the vehicle is now, looked up
    # through the vehicle, so a ship crossing a hundred sectors relocates
    # nothing but itself. People inside walk its exits, talk, fight and
    # work its stations while it travels; leaving is through its hatch, to
    # the room the vehicle is in.
    #
    # Hangars and bays are interior rooms that hold docked vehicles (up to a
    # count and a scale); a docked vehicle is simply in that room, so
    # nesting needs nothing more, and containment cycles (a ship docking
    # inside itself, or inside something it carries) are refused by walking
    # the chain of carriers.
    module Interiors
      def interior_def(v) = @defs.interior(spec(v)&.[]("interior"))
      def interior_key(v) = vd(v)["int"]
      def interior_of(v) = (k = interior_key(v)) && world.areas[k]
      def interior_rooms(v) = interior_of(v)&.rooms&.values || []
      def interior_room(v, key) = (k = interior_key(v)) && world.room("#{k}:#{key}")

      def interior_room_for(v, pos)
        key = position(v, pos)&.[]("room") || interior_def(v)&.dig("stations", pos.to_s)
        key && interior_room(v, key)
      end

      def hatch_room(v)
        d = interior_def(v) or return nil
        interior_room(v, d["hatch"] || d["rooms"].keys.first)
      end

      # The vehicle whose interior a room belongs to, or nil.
      def vehicle_of_room(room)
        key = room&.area&.key or return nil
        id = @interiors[key] or return nil
        vehicle(id)
      end

      def inside?(actor, v) = !v.nil? && (r = actor.room) && r.area && r.area.key == interior_key(v)

      # Where the vehicle is (for those inside: "outside").
      def exterior_room(v) = v.room

      # -- making and unmaking interiors --------------------------------------------------------

      # Builds the interior rooms from the template (once per vehicle).
      def prepare(v)
        rpg.ensure_stats(v) if rpg.enabled?
        build_interior(v) if interior_def(v) && !interior_of(v)
        vd(v)["thr"] ||= 0.6 unless biological?(v)
        if (st = spec(v)["state"]) && states(v).empty?
          set_state(v, st, quiet: true)
        elsif states(v).empty? && !biological?(v) && @defs.state("powered_off")
          set_state(v, "powered_off", quiet: true)
        end
        dirty(v)
        v
      end

      def build_interior(v)
        d = interior_def(v) or return nil
        key = "#{policy('interior_prefix')}_#{v.id.split('-', 2).last.to_s.downcase.gsub(/[^a-z0-9_]/, '')}"[0, 32]
        raise ValidationError, "interior #{key} already exists" if world.areas.key?(key)

        area = world.create_area(key, "#{v.name} (interior)")
        area.flags << "vehicle_interior" if area.flags.respond_to?(:<<)
        area.props = (area.props || {}).merge("vehicle" => v.id) if area.respond_to?(:props=)
        d["rooms"].each do |rkey, r|
          room = world.create_room(area, rkey, r["name"] || rkey.tr("_", " ").capitalize, description: r["description"].to_s)
          (r["attrs"] || {}).each { |k, val| room.set_attr(k, val) }
          room.set_attr("indoors", true) unless (r["attrs"] || {}).key?("indoors")
          Array(r["flags"]).each { |f| room.set_flag(f) }
          room.set_flag("vehicle_interior")
        end
        d["rooms"].each do |rkey, r|
          from = world.room("#{key}:#{rkey}")
          (r["exits"] || {}).each { |dir, to| world.link(from, dir, "#{key}:#{to}") }
        end
        # Doors aboard: {"fore": {"name": "bulkhead", "closed": true}}, on both sides of the way.
        d["rooms"].each do |rkey, r|
          from = world.room("#{key}:#{rkey}")
          (r["doors"] || {}).each do |dir, spec|
            ex = from.get_exit(dir) or next
            [ex, world.reverse_exit(from, ex) || world.room(ex.to)&.exits&.each_value&.find { |b| b.to == from.id }].compact.each do |side|
              side.set_flag("door")
              side.set_flag("closed") if spec["closed"] != false
              side.door_name = (spec["name"] || "bulkhead").to_s
            end
          end
        end
        vd(v)["int"] = key
        @interiors[key] = v.id
        dirty(v)
        @stats[:interiors] += 1
        area
      end

      # The vehicle is gone or wrecked beyond use: everyone and everything
      # inside goes out to where it is (or stays in the wreck's room).
      def dispose_interior(v, target: nil)
        key = interior_key(v) or return
        target ||= v.room || world.room(@engine.config["game.start_room"].to_s)
        rooms = interior_of(v)&.rooms&.values || []
        # Docked vehicles first, with everyone aboard them; then people;
        # then whatever lies about (nothing is lost with the rooms).
        rooms.each do |room|
          room.contents.grep(Vehicle).each do |e|
            vd(e).delete("dock")
            stop_route(e)
            target ? relocate(e, target) : world.destroy(e)
          end
        end
        rooms.each do |room|
          room.contents.dup.each do |e|
            if e.is_a?(Actor)
              leave(e, reason: :evacuated, out: false, silent: true) if @aboard[e]
              world.move_actor(e, target, silent: true) if target
              e.send_text("{yellow}You are put out of #{v.name}.{x}") if e.is_a?(Character)
            elsif e.is_a?(Item) && target
              refused_then(-> { world.transfer(e, target) }) { e.move_to(target) }
            end
          end
        end
        world.delete_area(key, target: target)
        @interiors.delete(key)
        vd(v).delete("int")
        dirty(v)
      end

      # -- entering and leaving -----------------------------------------------------------------

      # Into the hatch room of a vehicle with an interior.
      def enter_interior(actor, v)
        reachable!(actor, v)
        hatch = hatch_room(v) or raise ValidationError, "#{v.name} has no way in."
        check_access!(actor, v, "board")
        raise ValidationError, "#{v.name} is wrecked." if destroyed?(v) && !staff?(actor) && !@engine.environs.open_wreck?(v)
        raise ValidationError, "#{v.name}'s hatch is sealed." if state?(v, "sealed") && !owner?(actor, v)

        @engine.environs.check_hatch!(actor, v, :in, force: staff?(actor))

        ev = events.publish(:vehicle_boarding, actor: actor, vehicle: v, position: nil)
        raise ValidationError, (ev.cancel_reason || "You can't board #{v.name}.") if ev.cancelled?

        actor.room&.broadcast("#{actor.pn} boards #{v.name}.", except: actor)
        world.move_actor(actor, hatch, silent: true)
        hatch.broadcast("#{actor.pn} comes aboard.", except: actor)
        actor.send_text(Commands::Views.arrival(hatch, actor, engine: @engine)) if actor.is_a?(Character)
        publish(:entered, actor: actor, vehicle: v)
        hatch
      end

      # Out through the hatch (or from anywhere inside, for staff and
      # emergencies).
      def exit_interior(actor, force: false)
        v = vehicle_of_room(actor.room) or raise ValidationError, "You aren't inside anything."
        unless force || actor.room.equal?(hatch_room(v))
          raise ValidationError, "The way out is through the #{hatch_room(v)&.name || 'hatch'}."
        end
        out = exterior_room(v) or raise ValidationError, "There is nowhere to go out to."
        if docked_in_space?(v) && !force
          raise ValidationError, "There is nothing out there but #{world.terrain_of(out).name.downcase}."
        end
        @engine.environs.check_hatch!(actor, v, :out, force: force)
        leave(actor, reason: :exited, out: false, silent: true) if @aboard[actor]
        actor.room.broadcast("#{actor.pn} leaves #{v.name}.", except: actor)
        world.move_actor(actor, out, silent: true)
        out.broadcast("#{actor.pn} comes out of #{v.name}.", except: actor)
        actor.send_text(Commands::Views.arrival(out, actor, engine: @engine)) if actor.is_a?(Character)
        publish(:exited, actor: actor, vehicle: v)
        out
      end

      # Stepping out into vacuum or open water is refused (a room whose
      # terrain lists "no_exit" or whose attrs say so).
      def docked_in_space?(v)
        out = exterior_room(v) or return false
        Array(world.terrain_of(out).flags).include?("no_exit") || out.flag?("no_exit")
      end

      # What can be seen from inside.
      def outside_view(actor)
        v = vehicle_of_room(actor.room) or raise ValidationError, "You aren't inside anything."
        out = exterior_room(v) or raise ValidationError, "There is nothing to see."
        "{dim}Outside #{v.name}:{x}\n#{Commands::Views.room(out, actor)}"
      end

      # -- docking ---------------------------------------------------------------------------------

      def docked?(v) = !vd(v)["dock"].nil?

      # The carriers around a vehicle, innermost first.
      def carriers(v)
        out = []
        cur = v
        while (room = cur.room) && (c = vehicle_of_room(room))
          raise ValidationError, "containment loop through #{c.name}" if out.include?(c) || c.equal?(v)

          out << c
          cur = c
          break if out.size > 32
        end
        out
      end

      def bays(carrier) = interior_def(carrier)&.[]("bays") || {}

      def free_bay(carrier, v)
        rank = scale_def(v)&.[]("rank").to_i
        bays(carrier).each do |key, b|
          room = interior_room(carrier, key) or next
          next if (ms = b["max_scale"]) && rank > @defs.scale(ms)&.[]("rank").to_i
          next if room.vehicles.size >= b["capacity"].to_i

          return room
        end
        nil
      end

      # Docks `v` inside `carrier` (a hangar, a vehicle bay, a cargo deck).
      def dock(v, carrier, by: nil)
        raise ValidationError, "#{v.name} is already docked." if docked?(v)
        raise ValidationError, "#{v.name} can't dock in itself." if carrier.equal?(v)
        raise ValidationError, "#{carrier.name} isn't here." unless carrier.room.equal?(v.room) || vehicle_of_room(v.room)&.equal?(carrier)
        raise ValidationError, "#{v.name} can't dock." if spec(v)["dockable"] == false
        raise ValidationError, "#{carrier.name} has nowhere to dock." if bays(carrier).empty?
        raise ValidationError, "#{v.name} can't dock while moving." if moving?(v)
        # The carrier may not be inside the vehicle (directly or deeper).
        raise ValidationError, "#{carrier.name} is inside #{v.name}." if carriers(carrier).include?(v)

        if by && !allowed?(by, carrier, "park")
          raise ValidationError, "#{carrier.name} won't let you dock."
        end
        bay = free_bay(carrier, v) or raise ValidationError, "#{carrier.name} has no free bay for #{v.name}."
        riders = occupants_of(v).reject { |o| inside?(o, v) }
        v.move_to(bay)
        (@moving_occupants ||= {}.compare_by_identity)
        riders.each do |o|
          @moving_occupants[o] = true
          world.move_actor(o, bay, silent: true)
        ensure
          @moving_occupants.delete(o)
        end
        vd(v)["dock"] = carrier.id
        stop_route(v)
        tell_occupants(v, "#{v.name} docks in #{carrier.name}'s #{bay.name.downcase}.", controller_too: true)
        bay.broadcast("#{v.name} settles into the #{bay.name.downcase}.", except: riders)
        history!(v, by || "system", "docked in #{carrier.id}")
        publish(:docked, vehicle: v, carrier: carrier, by: by)
        dirty(v)
        mark(v)
        bay
      end

      def undock(v, by: nil)
        carrier = vehicle(vd(v)["dock"].to_s)
        unless carrier && vehicle_of_room(v.room)&.equal?(carrier)
          vd(v).delete("dock")
          raise ValidationError, "#{v.name} isn't docked."
        end
        out = exterior_room(carrier) or raise ValidationError, "#{carrier.name} is nowhere."
        if (why = mode_problem(v, @defs.mode(current_mode(v)), out))
          raise ValidationError, "#{v.name} can't leave here: #{why}."
        end
        riders = occupants_of(v).reject { |o| inside?(o, v) }
        v.move_to(out)
        (@moving_occupants ||= {}.compare_by_identity)
        riders.each do |o|
          @moving_occupants[o] = true
          world.move_actor(o, out, silent: true)
        ensure
          @moving_occupants.delete(o)
        end
        vd(v).delete("dock")
        tell_occupants(v, "#{v.name} undocks from #{carrier.name}.", controller_too: true)
        out.broadcast("#{v.name} leaves #{carrier.name}.", except: riders)
        history!(v, by || "system", "undocked from #{carrier.id}")
        publish(:undocked, vehicle: v, carrier: carrier, by: by)
        dirty(v)
        mark(v)
        out
      end

      # Landing and taking off: switching between a flying mode and one
      # that stands on the ground (the profile's first non-air mode).
      def land(v, by: nil)
        cur = @defs.mode(current_mode(v))
        raise ValidationError, "#{v.name} isn't flying." unless cur && %w[air space].include?(cur["medium"])

        ground = modes(v).keys.find { |m| (d = @defs.mode(m)) && !%w[air space].include?(d["medium"]) && !mode_problem(v, d, v.room) }
        raise ValidationError, "#{v.name} can't land here." unless ground

        set_movement_mode(v, ground, by: by)
        clear_state(v, "airborne", quiet: true)
        set_state(v, "landed", quiet: true) if @defs.state("landed")
        tell_occupants(v, "#{v.name} lands.", controller_too: true)
        v.room&.broadcast("#{v.name} lands.")
        ground
      end

      def takeoff(v, by: nil)
        cur = @defs.mode(current_mode(v))
        raise ValidationError, "#{v.name} is already airborne." if cur && %w[air space].include?(cur["medium"])

        air = modes(v).keys.find { |m| (d = @defs.mode(m)) && %w[air space].include?(d["medium"]) }
        raise ValidationError, "#{v.name} can't fly." unless air
        if (why = restriction(v, "move"))
          raise ValidationError, "#{v.name} can't take off: #{why}."
        end

        set_movement_mode(v, air, by: by)
        clear_state(v, "landed", quiet: true)
        set_state(v, "airborne", quiet: true) if @defs.state("airborne")
        tell_occupants(v, "#{v.name} takes off.", controller_too: true)
        v.room&.broadcast("#{v.name} takes off.")
        air
      end
    end
  end
end
