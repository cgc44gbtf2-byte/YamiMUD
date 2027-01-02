# frozen_string_literal: true

module YamiMUD
  module Vehicles
    # Positions, boarding, leaving and control (mixed into System).
    #
    # A position (prototype "positions") has a crew role (its capabilities:
    # control, steer, gunner, sensors, engineer, navigate...), a number of
    # seats, and optionally an interior room (a ship's bridge). Occupants
    # without an interior stay in the vehicle's room, marked aboard, and go
    # where it goes; occupants of an interior are in its rooms, which never
    # move (see Interiors).
    #
    # The vehicle's own list ("occ": {position => [occupant refs]}) is the
    # authority; each occupant's "aboard" link is reconciled with it
    # whenever either is loaded. Whoever sits at a position whose role
    # "controls" is the vehicle's combat controller (Combat#control): its
    # statistics stay its own and the vehicle's stay the vehicle's.
    module Occupancy
      # -- references ---------------------------------------------------------------------

      # Characters by name (they come and go), NPCs by id.
      def ref(actor) = actor.is_a?(Character) ? "c:#{actor.name.downcase}" : "n:#{actor.id}"

      def resolve(r)
        kind, key = r.to_s.split(":", 2)
        case kind
        when "c" then world.character(key)
        when "n" then world.find(key)
        end
      end

      # -- positions ----------------------------------------------------------------------

      def positions(v) = spec(v)&.[]("positions") || {}
      def position(v, pos) = positions(v)[pos.to_s]
      def role(v, pos) = @defs.role(position(v, pos)&.[]("role"))

      def capabilities(v, pos)
        p = position(v, pos) or return []
        caps = Array(role(v, pos)&.[]("capabilities"))
        caps = %w[ride control steer] if caps.empty? && p["role"].to_s.match?(/rider|driver|pilot/)
        caps
      end

      def controls?(v, pos) = role(v, pos)&.[]("controls") == true || (role(v, pos).nil? && capabilities(v, pos).include?("control"))

      def seats(v, pos) = (position(v, pos)&.[]("seats") || 1).to_i

      # {position => [occupant entities online]}
      def occupants_by_position(v)
        (vd(v)["occ"] || {}).transform_values { |list| list.filter_map { |r| resolve(r) } }
      end

      def occupant_refs(v) = (vd(v)["occ"] || {}).values.flatten
      def occupants_of(v) = occupant_refs(v).filter_map { |r| resolve(r) }
      def aboard?(actor) = !@aboard[actor].nil?
      def vehicle_of(actor) = @aboard[actor]
      def position_of(actor) = actor.aboard&.[]("p")

      # Capabilities of an actor through its position (or remote control).
      def actor_caps(actor, v = vehicle_of(actor))
        return [] unless v

        if (p = position_of(actor)) && @aboard[actor].equal?(v)
          capabilities(v, p)
        elsif remote_operator?(actor, v)
          %w[control steer pilot drive sensors remote gunner]
        else
          []
        end
      end

      def can?(actor, v, cap) = actor_caps(actor, v).include?(cap.to_s)

      # Which vehicle an actor is operating with a capability: the one it
      # is aboard, or the one it controls remotely.
      def operated_by(actor, cap = "control")
        v = vehicle_of(actor)
        return v if v && can?(actor, v, cap)

        r = vd_remote_of(actor)
        r && can?(actor, r, cap) ? r : nil
      end

      def controller(v)
        r = vd(v)["ctl"] or return nil
        resolve(r)
      end

      # -- boarding -----------------------------------------------------------------------

      # Boards (mounts, enters, takes a seat at) `v`. position: a position
      # id; else the first free one with `want` capability (e.g. "control"
      # for pilot/drive, "ride" for mount), else any free seat. Raises
      # ValidationError with a reason the actor can read.
      def board(actor, v, position: nil, want: nil, by: nil, silent: false)
        raise ValidationError, "#{v.name} can't be boarded." unless controllable?(v)
        raise ValidationError, "You can't board yourself." if actor.equal?(v)
        if destroyed?(v)
          raise ValidationError, "#{v.name} is wrecked." unless @engine.environs.open_wreck?(v)

          reachable!(actor, v)
          return inside?(actor, v) ? raise(ValidationError, "Nothing works here any more.") : enter_interior(actor, v) && nil
        end

        if (cur = vehicle_of(actor))
          raise ValidationError, "You are already aboard #{v.name}." if cur.equal?(v) && position.nil?

          return change_position(actor, v, position || want) if cur.equal?(v)

          raise ValidationError, "You are aboard #{cur.name}; leave it first."
        end
        raise ValidationError, "#{actor.name} can't ride anything." if controllable?(actor) && !actor.is_a?(Mobile)

        reachable!(actor, v)
        # (out of the water or the void one comes in through the airlock, not
        # straight to a seat: Environs)
        if !inside?(actor, v) && @engine.environs.by_hatch?(v)
          enter_interior(actor, v)
          return nil
        end

        pos = choose_position(actor, v, position, want)
        check_position!(actor, v, pos)
        check_access!(actor, v, controls?(v, pos) ? "drive" : "board")
        cooperate!(actor, v, controls?(v, pos)) if biological?(v)
        ev = events.publish(:vehicle_boarding, actor: actor, vehicle: v, position: pos)
        raise ValidationError, (ev.cancel_reason || "You can't board #{v.name}.") if ev.cancelled?

        seat!(actor, v, pos)
        if (key = position(v, pos)["room"]) && (room = interior_room(v, key))
          world.move_actor(actor, room, silent: true)
        end
        take_control(actor, v, pos) if controls?(v, pos)
        fight_follows_into(actor, v)
        unless silent
          verb = verb_for(v, pos)
          actor.send_text("You #{verb[0]} #{v.name}#{" (#{position_name(v, pos)})" if positions(v).size > 1}.") if actor.is_a?(Character)
          tell_room_of(v, "#{actor.pn} #{verb[1]} #{v.name}.", except: actor)
        end
        @stats[:boarded] += 1
        history!(v, actor, "boarded at #{pos}") if controls?(v, pos)
        publish(:boarded, actor: actor, vehicle: v, position: pos, by: by)
        mark(v)
        pos
      end

      # Someone in a fight who climbs inside: their opponents now fight
      # the vehicle (they can't reach the occupant any more), and the
      # occupant leaves the engagement as a person.
      def fight_follows_into(actor, v)
        return unless combat.enabled? && combat.engaged?(actor) && shielded?(actor)

        foes = combat.opponents(actor).select(&:world)
        combat.leave(actor, reason: :boarded)
        foes.each do |o|
          combat.engage(o, v, quiet: true) unless combat.hostile?(o, v)
          combat.set_target(o, v, quiet: true)
        rescue ValidationError
          nil # that foe can't fight the vehicle (a rule of the room, a consent): it just loses its target
        end
      end

      # How a position is taken: ["mount", "mounts"], ["climb into", ...].
      def verb_for(v, pos)
        verbs = category(v)&.[]("verbs") || {}
        own = verbs[pos.to_s] || verbs["board"]
        return [own.to_s, "#{own.to_s.split.first}s#{own.to_s.split[1..]&.then { |r| r.empty? ? '' : " #{r.join(' ')}" }}"] if own

        if biological?(v) then %w[mount mounts]
        elsif interior_of(v) then ["board", "boards"]
        else ["climb into", "climbs into"]
        end
      end

      def position_name(v, pos) = position(v, pos)&.[]("name") || role(v, pos)&.name || pos.to_s.tr("_", " ")

      def choose_position(actor, v, position, want)
        if position
          pos = position.to_s
          pos = positions(v).keys.find { |k| k.start_with?(pos) || position_name(v, k).downcase.start_with?(pos) } unless positions(v).key?(pos)
          raise ValidationError, "#{v.name} has no #{position} position." unless pos

          return pos
        end
        free = positions(v).keys.select { |k| seat_free?(v, k) && (interior_room_for(v, k).nil? || station_reachable?(actor, v, k)) }
        if want
          pick = free.find { |k| capabilities(v, k).include?(want.to_s) || (want.to_s == "control" && controls?(v, k)) }
          raise ValidationError, "There is no free place to #{want} #{v.name} from." if pick.nil? && want.to_s == "control"
          return pick if pick
        end
        free.min_by { |k| controls?(v, k) ? 1 : 0 } or raise ValidationError, "There is no room for you on #{v.name}."
      end

      def seat_free?(v, pos) = Array(vd(v).dig("occ", pos.to_s)).size < seats(v, pos)

      def check_position!(actor, v, pos)
        raise ValidationError, "The #{position_name(v, pos)} position is taken." unless seat_free?(v, pos)

        p = position(v, pos)
        reqs = Array(p["requires"]) + Array(role(v, pos)&.[]("requires"))
        capabilities(v, pos).each do |cap|
          reqs += Array(spec(v).dig("requires", cap))
          reqs += Array(control_policy(v)&.dig("requires", cap))
        end
        if (why = unmet(actor, v, reqs.uniq))
          raise ValidationError, "You can't take the #{position_name(v, pos)} position: it needs #{why}."
        end
        return unless interior_room_for(v, pos) && !station_reachable?(actor, v, pos)

        raise ValidationError, "You must be in the #{interior_room_for(v, pos).name} to take that position."
      end

      def station_reachable?(actor, v, pos)
        room = interior_room_for(v, pos) or return true
        actor.room.equal?(room) || actor.room.equal?(v.room) || hatch_room(v)&.equal?(actor.room)
      end

      # The occupant must be next to the vehicle (or inside it).
      def reachable!(actor, v)
        return if actor.room && (actor.room.equal?(v.room) || inside?(actor, v))

        raise ValidationError, "#{v.name} isn't here."
      end

      def seat!(actor, v, pos)
        list = ((vd(v)["occ"] ||= {})[pos] ||= [])
        r = ref(actor)
        raise ValidationError, "You are already aboard." if occupant_refs(v).include?(r)

        list << r
        actor.aboard = { "v" => v.id, "p" => pos }
        @aboard[actor] = v
        dirty(v)
        dirty(actor)
      end

      def change_position(actor, v, to)
        from = position_of(actor)
        pos = choose_position(actor, v, positions(v).key?(to.to_s) ? to : nil, positions(v).key?(to.to_s) ? nil : to)
        return pos if pos == from

        check_position!(actor, v, pos)
        check_access!(actor, v, "drive") if controls?(v, pos)
        unseat!(actor, v)
        release_control(actor, v) if from && controls?(v, from)
        seat!(actor, v, pos)
        if (room = interior_room_for(v, pos)) && !actor.room.equal?(room)
          world.move_actor(actor, room, silent: true)
        end
        take_control(actor, v, pos) if controls?(v, pos)
        actor.send_text("You move to the #{position_name(v, pos)} position.") if actor.is_a?(Character)
        publish(:position_changed, actor: actor, vehicle: v, from: from, to: pos)
        mark(v)
        pos
      end

      def unseat!(actor, v)
        r = ref(actor)
        (vd(v)["occ"] || {}).each_value { |list| list.delete(r) }
        (vd(v)["occ"] || {}).delete_if { |_, list| list.empty? }
        vd(v).delete("occ") if vd(v)["occ"]&.empty?
        dirty(v)
      end

      # -- leaving ------------------------------------------------------------------------

      # Leaves the vehicle: dismount, step out, climb down. Occupants of an
      # interior station stay in that room unless `out` (leaving the
      # vehicle altogether, to its outside).
      def leave(actor, reason: :left, out: true, silent: false)
        v = vehicle_of(actor) || (actor.aboard && vehicle(actor.aboard["v"])) or return nil
        pos = position_of(actor)
        unseat!(actor, v)
        release_control(actor, v) if pos && controls?(v, pos)
        actor.aboard = nil
        @aboard.delete(actor)
        dirty(actor)
        if out && inside?(actor, v) && (outside = v.room)
          world.move_actor(actor, outside, silent: true)
        end
        unless silent
          verb = biological?(v) ? %w[dismount dismounts] : %w[climb\ out\ of climbs\ out\ of]
          actor.send_text("You #{verb[0]} #{v.name}.") if actor.is_a?(Character) && reason != :ejected
          tell_room_of(v, "#{actor.pn} #{verb[1]} #{v.name}.", except: actor) if reason != :ejected
        end
        publish(:left, actor: actor, vehicle: v, position: pos, reason: reason)
        mark(v)
        # Their client's vehicle display empties (they are no longer told).
        send_vehicle(actor.session, force: true) if actor.is_a?(Character) && actor.respond_to?(:session) && actor.session
        v
      end

      # Ejection or being thrown: out at once, into the vehicle's room,
      # with the policy's damage (a seat with "eject" and restraints off).
      def eject(actor, reason: :ejected)
        v = vehicle_of(actor) or raise ValidationError, "You aren't aboard anything."
        pos = position_of(actor)
        unless reason == :thrown || position(v, pos)&.[]("eject") || installed_capability?(v, "eject")
          raise ValidationError, "There is no way to eject from here."
        end
        outside = exterior_room(v)
        leave(actor, reason: :ejected, out: false, silent: true)
        world.move_actor(actor, outside, silent: true) if outside && !actor.room.equal?(outside)
        dmg = policy("eject")["damage"].to_f
        dmg *= 2 if reason == :thrown
        if dmg.positive? && rpg.resources? && rpg.block(actor)&.has_resource?(policy("occupants")["resource"])
          rpg.atomic(reason: :damage, op_id: "ej#{actor.id}#{v.id}#{wall_now.to_i}".gsub(/[^a-zA-Z0-9]/, "")[0, 60]) do |x|
            x.on(actor).consume(policy("occupants")["resource"], dmg, partial: true)
          end
        end
        actor.send_text(reason == :thrown ? "{red}You are thrown from #{v.name}!{x}" : "{yellow}You eject from #{v.name}!{x}") if actor.is_a?(Character)
        outside&.broadcast("#{actor.pn} #{reason == :thrown ? 'is thrown from' : 'ejects from'} #{v.name}!", except: actor)
        @stats[:ejections] += 1
        publish(:ejected, actor: actor, vehicle: v, reason: reason)
        v
      rescue RPG::ResourceService::DuplicateOperation
        v
      end

      # -- control ------------------------------------------------------------------------

      def take_control(actor, v, _pos = nil)
        if (cur = controller(v)) && !cur.equal?(actor)
          raise ValidationError, "#{cur.name} is at the controls of #{v.name}." if vehicle_of(cur).equal?(v) || remote_operator?(cur, v)
        end
        combat.control(actor, v) if combat.enabled?
        vd(v)["ctl"] = ref(actor)
        mounted_reins_taken(actor, v)
        vd(v)["mode"] = "manual" if %w[autonomous].include?(vd(v)["mode"]) && !actor.is_a?(Mobile)
        dirty(v)
        publish(:control_changed, vehicle: v, controller: actor, gained: true)
        mark(v)
      end

      # Back at the controls from one's own seat (after being knocked out,
      # or after a link-dead release).
      def retake_control(actor)
        v = vehicle_of(actor) or raise ValidationError, "You aren't aboard anything."
        pos = position_of(actor)
        raise ValidationError, "You can't control #{v.name} from the #{position_name(v, pos)} position." unless controls?(v, pos)
        raise ValidationError, "You are in no state to drive." if combat.enabled? && combat.helpless?(actor)
        return v if controller(v).equal?(actor)

        check_access!(actor, v, "drive")
        take_control(actor, v, pos)
        v
      end

      # A controller knocked out or killed lets go of the controls (keeping
      # the seat); a dead one is then moved by death's own rules.
      def occupant_defeated(e)
        v = vehicle_of(e) or return
        return unless controller(v).equal?(e)

        release_control(e, v)
        tell_occupants(v, "{red}#{e.name} slumps at the controls of #{v.name}!{x}")
      end

      def release_control(actor, v)
        return unless vd(v)["ctl"] == ref(actor)

        was = combat.enabled? && mounted_pair?(actor, v) ? combat.combatant_of(actor) : nil
        combat.release_control(actor) if combat.enabled? && combat.controlled(actor).equal?(v)
        mounted_reins_released(actor, v, was) if was
        vd(v).delete("ctl")
        stop_route(v) if vd(v)["mode"] != "autonomous"
        dirty(v)
        publish(:control_changed, vehicle: v, controller: actor, gained: false)
        mark(v)
      end

      # Combat extension: may `who` act as `combatant` on `channel`? A
      # gunner works the hardpoints its position lists (all of them when
      # it lists none); a controller anything.
      def authorize?(who, combatant, channel)
        return nil unless controllable?(combatant)
        return true if controller(combatant).equal?(who)
        return nil unless channel && @aboard[who].equal?(combatant)

        pos = position_of(who)
        return nil unless capabilities(combatant, pos).include?("gunner")

        list = Array(position(combatant, pos)["weapons"])
        list.empty? || list.include?(channel.to_s) || list.include?(channel.to_s.split(".").first) ? true : nil
      end

      def max_channels(combatant)
        return nil unless controllable?(combatant)

        (spec(combatant)["max_channels"] || policy("channels")["max"]).to_i
      end

      # -- reconciliation (crashes, restarts, logins) ------------------------------------

      # A character logged in: its "aboard" link and the vehicle's list
      # must agree, else both are cleared; control is restored or released
      # by policy.
      def reconcile(char)
        link = char.aboard or return clear_stale(char)
        v = vehicle(link["v"])
        listed = v && Array(vd(v).dig("occ", link["p"])).include?(ref(char))
        here = v && (char.room.equal?(v.room) || inside?(char, v))
        if v && listed && here && !destroyed?(v)
          @aboard[char] = v
          if controls?(v, link["p"])
            if policy("control")["restore"] == "restore"
              begin
                take_control(char, v, link["p"])
              rescue ValidationError
                release_seat(char, v)
              end
            else
              release_seat(char, v)
            end
          end
          mark(v)
        else
          v && listed ? release_seat(char, v) : (char.aboard = nil)
          dirty(char)
          @stats[:reconciled] += 1
        end
      end

      def release_seat(char, v)
        unseat!(char, v)
        release_control(char, v)
        char.aboard = nil
        @aboard.delete(char)
        dirty(char)
      end

      # A character's name listed on a vehicle but its link elsewhere.
      def clear_stale(char)
        r = ref(char)
        @vehicles.each_value do |v|
          next unless occupant_refs(v).include?(r)

          unseat!(char, v)
          vd(v).delete("ctl") if vd(v)["ctl"] == r
          @stats[:reconciled] += 1
        end
      end

      def occupant_leaving(char)
        release_remote(char) # remote control never outlives the session
        v = vehicle_of(char) or return
        if policy("control")["release_on_logout"] || !inside?(char, v)
          leave(char, reason: :logout, out: false, silent: true)
        else
          release_control(char, v)
          @aboard.delete(char)
        end
      end

      def linkdead(char)
        v = vehicle_of(char) or return
        return unless controller(v).equal?(char)

        case policy("control")["linkdead"]
        when "release" then release_control(char, v)
        when "autopilot"
          release_control(char, v)
          set_mode(v, "autonomous", by: char) if autonomy_def(v)
        end
      end

      # An occupant without an interior tries to walk away: dismount first.
      def occupant_walks(e)
        actor = e[:actor]
        v = @aboard[actor] or return
        return if @moving_occupants&.include?(actor)
        return if inside?(actor, v) && !e[:to].equal?(v.room)

        e.cancel!(biological?(v) ? "You'll have to dismount first." : "You'll have to get out of #{v.name} first.")
      end

      # Moved some other way (teleported, summoned): no longer aboard.
      def entered_room(actor, room)
        # A docked mount that goes anywhere else is no longer docked.
        if actor.vehicle_data? && (d = vd(actor)["dock"]) && !(vehicle(d) && vehicle_of_room(room)&.id == d)
          vd(actor).delete("dock")
          dirty(actor, soft: true)
        end
        v = @aboard[actor] or return
        return if room.equal?(v.room) || inside?(actor, v) || @moving_occupants&.include?(actor)

        leave(actor, reason: :moved, out: false, silent: true)
      end

      # The vehicle itself is going away (destroyed, deleted by staff).
      def destroying(entity)
        if controllable?(entity)
          occupants_of(entity).each { |o| YamiMUD.best_effort("vehicles: occupant leaves destroyed vehicle") { leave(o, reason: :vehicle_gone, out: true, silent: true) } }
          dispose_interior(entity)
        elsif @aboard[entity]
          leave(entity, reason: :gone, out: false, silent: true)
        end
      end

      def tell_room_of(v, text, except: nil)
        v.room&.broadcast(text, except: except)
        interior_rooms(v).each { |r| r.broadcast(text, except: except) } if interior_of(v) && !text.empty?
      end
    end
  end
end
