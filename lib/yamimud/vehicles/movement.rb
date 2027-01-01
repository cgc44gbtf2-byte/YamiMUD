# frozen_string_literal: true

module YamiMUD
  module Vehicles
    # Movement and navigation (mixed into System). Rooms and exits stay the
    # world's geometry: a vehicle moves along exits like anyone, one
    # scheduled step at a time, under rules that are all data.
    #
    # A movement mode (walking, wheeled, tracked, hovering, swimming,
    # sailing, submerged, flying, spaceflight...) says which terrains it may
    # enter (terrain ids or terrain flags such as road, waterway, air_route,
    # orbit), whether indoors, which conditions (weather, light, a named
    # state) it needs, and its speed. A movement profile gives a vehicle its
    # modes with time per room, resource cost per room and acceleration;
    # components may add modes (a jump jet: flying).
    #
    # One step's time = mode time / (speed share x mobility x propulsion
    # power x condition x load x weather) with terrain and exit times on top,
    # and a pack's move_time formula last. The pilot's statistics count only
    # where the control policy's "movement" weights name them (efficiency:
    # less fuel), never as the vehicle's speed. Exits may restrict vehicles
    # ("vehicle": {"max_scale", "max_mass", "modes", "deny_modes",
    # "categories"}, or the no_vehicles flag on the room it leads to).
    module Movement
      Plan = Struct.new(:vehicle, :exit, :from, :to, :mode, :seconds, :cost, :terrain, :speed, keyword_init: true)

      def movement_def(v) = @defs.movement(spec(v)&.[]("movement"))
      def moving?(v) = @moving.key?(v)

      # {mode id => {"time", "cost", "accel"}}: the profile's and the
      # components' (a working one).
      def modes(v)
        out = (movement_def(v)&.[]("modes") || {}).dup
        components(v).each do |_, _, d, f|
          next unless f.positive? && (m = d["movement"])

          id = m.is_a?(Hash) ? m["mode"] : m
          next unless @defs.mode(id)

          out[id.to_s] ||= m.is_a?(Hash) ? m.except("mode") : { "time" => movement_def(v)&.dig("modes", out.keys.first, "time") || 3 }
        end
        out
      end

      def current_mode(v, ms = modes(v))
        m = vd(v)["mm"]
        return m if m && ms.key?(m)

        d = movement_def(v)&.[]("default")
        ms.key?(d.to_s) ? d.to_s : ms.keys.first
      end

      # The way it goes into a room. A vessel with a hull (Environs) changes to
      # another of its ways where the place asks for it: wheels on the runway,
      # wings above it, motors under water. Any other vehicle keeps the one it
      # is moving in.
      # (ms: its ways, when the caller asks for many rooms)
      def mode_into(v, room, ms = modes(v))
        cur = current_mode(v, ms)
        return cur if cur.nil? || room.nil? || @engine.environs.hull_of(v).nil?

        medium = @engine.environs.truly(room).medium
        return cur if @defs.mode(cur)["medium"] == medium && mode_problem(v, @defs.mode(cur), room).nil?

        fit = ms.keys.select { |m| mode_problem(v, @defs.mode(m), room).nil? }
        fit.find { |m| @defs.mode(m)["medium"] == medium } || (fit.include?(cur) ? cur : fit.first) || cur
      end

      def set_movement_mode(v, mode, by: nil)
        raise ValidationError, "#{v.name} can't #{mode}." unless modes(v).key?(mode.to_s)

        if (why = mode_problem(v, @defs.mode(mode), v.room))
          raise ValidationError, "#{v.name} can't switch to #{@defs.mode(mode).name.downcase} here: #{why}."
        end
        vd(v)["mm"] = mode.to_s
        dirty(v, soft: true)
        publish(:mode_changed, vehicle: v, mode: mode.to_s, by: by)
        mark(v)
        mode.to_s
      end

      # nil when `mode` may be in `room`, else why not.
      def mode_problem(v, mode, room)
        return "no such movement" unless mode && room
        if v && (why = @engine.environs.hull_problem(v, mode, room))
          return why
        end

        terrain = world.terrain_of(room)
        env = world.env(room)
        return "it can't go indoors" if env["indoors"] && !mode["indoors"]
        return "the #{terrain.name.downcase} is impassable" if Array(mode["deny"]).include?(terrain.id)

        allowed = Array(mode["terrains"])
        flags = Array(mode["terrain_flags"])
        unless allowed.empty? && flags.empty?
          ok = allowed.include?(terrain.id) || (Array(terrain.flags) & flags).any? ||
               (Array(room["vehicle_terrain"]) & (allowed + flags)).any?
          return "the #{terrain.name.downcase} is impassable" unless ok
        end
        if (list = mode["requires"]) && !list.empty?
          bad = begin
            world.unmet_requirement(list, nil, room)
          rescue StandardError
            list.first
          end
          return "conditions don't allow it (#{bad})" if bad
        end
        if (w = mode["weather"]) && @engine.environment
          state = @engine.environment.weather(room)
          return "not in this #{state}" if w[state] == false
        end
        nil
      end

      # nil when `v` fits through `ex` into `dest`, else why not.
      def fit_problem(v, ex, dest)
        sd = scale_def(v)
        if (need = sd&.[]("room_size")) && (size = world.env(dest)["size"] || dest.attrs["size"])
          return "#{dest.name} is too small for #{v.name}" if Attributes::SIZES.index(size).to_i < Attributes::SIZES.index(need).to_i
        end
        return "vehicles can't go there" if dest.flag?("no_vehicles")

        r = ex.respond_to?(:vehicle) ? ex.vehicle : nil
        return nil unless r

        rank = sd&.[]("rank").to_i
        if (ms = r["max_scale"]) && (lim = @defs.scale(ms)) && rank > lim["rank"].to_i
          return "the way #{ex.direction} is too narrow for #{v.name}"
        end
        if r["max_mass"] && engineering(v)["mass"] > r["max_mass"].to_f
          return "#{v.name} is too heavy for the way #{ex.direction}"
        end
        mode = mode_into(v, dest)
        return "#{@defs.mode(mode)&.name || mode} can't go #{ex.direction}" if Array(r["deny_modes"]).include?(mode)
        return "#{@defs.mode(mode)&.name || mode} can't go #{ex.direction}" if r["modes"] && !Array(r["modes"]).include?(mode)
        return "#{v.name} can't go #{ex.direction}" if r["categories"] && !Array(r["categories"]).include?(spec(v)["category"])

        nil
      end

      # Validates one step and returns a Plan, or raises ValidationError.
      def plan_step(v, dir, check_cost: true, timing: true)
        room = v.room or raise ValidationError, "#{v.name} is nowhere."
        raise ValidationError, "#{v.name} is stored here; take it out first." if parked?(v)
        raise ValidationError, "#{v.name} is being towed." if vd(v)["towed_by"]
        raise ValidationError, "#{v.name} is docked; undock first." if docked?(v)

        if (why = restriction(v, "move"))
          raise ValidationError, "#{v.name} can't move: #{why}.#{" ('start' powers it up.)" if why.to_s.casecmp?('powered off')}"
        end
        ex = room.get_exit(dir.to_s)
        raise ValidationError, "#{v.name} can't go that way." if ex.nil? || ex.expired? || ex.secret? || ex.hidden?
        raise ValidationError, "The #{ex.name} is closed." if ex.closed?

        driver = controller(v) || v
        if (reason = world.failed_condition(ex, driver, room))
          raise ValidationError, reason
        end
        dest = world.destination(room, ex, driver) or raise ValidationError, "That way leads nowhere."
        mode_id = mode_into(v, dest) or raise ValidationError, "#{v.name} can't move by itself."
        mode = @defs.mode(mode_id)
        if (why = mode_problem(v, mode, dest))
          raise ValidationError, "#{v.name} can't go #{ex.direction}: #{why}."
        end
        if (why = fit_problem(v, ex, dest))
          raise ValidationError, "#{why.capitalize}."
        end
        if (t = towed(v)) && (why = fit_problem(t, ex, dest))
          raise ValidationError, "#{t.name} can't follow: #{why}."
        end
        spec_m = modes(v)[mode_id] || {}
        cost = check_cost || timing ? step_cost(v, spec_m) : {}
        slower, dearer = @engine.environs.step_factors(v, room, ex.direction, dest)
        cost = cost.transform_values { |n| (n * dearer).round(3) } unless dearer == 1.0
        if check_cost && rpg.resources? && rpg.block(v)
          cost.each do |r, n|
            next unless rpg.block(v).has_resource?(r)
            raise ValidationError, "#{v.name} hasn't enough #{rpg.defs.resource(r)&.name&.downcase || r} to go on." if rpg.resource_value(v, r).to_f < n
          end
        end
        nxt = next_speed(v, spec_m)
        Plan.new(vehicle: v, exit: ex, from: room, to: dest, mode: mode_id, seconds: timing ? step_seconds(v, spec_m, mode, ex, dest, nxt, slower) : 0.0,
                 cost: timing ? cost : {}, terrain: world.terrain_of(dest), speed: nxt)
      end

      # Resource cost of one room, less what the controller's efficiency
      # (control policy movement weights, if any) saves.
      def step_cost(v, spec_m)
        base = (spec_m["cost"] || {}).transform_values(&:to_f)
        return base if base.empty?

        eff = efficiency(v)
        f = formula(:fuel, 1.0 - eff, v)
        base.transform_values { |n| (n * f.to_f.clamp(0.1, 2.0)).round(3) }
      end

      # 0..0.5: how much a skilled controller saves (only if the control
      # policy names controller statistics under "movement").
      def efficiency(v)
        w = control_policy(v)&.[]("movement") or return 0.0
        c = controller(v) or return 0.0
        total = w.sum do |k, weight|
          stat = k.to_s.delete_prefix("controller.")
          src = k.to_s.start_with?("controller.") ? c : v
          stat(src, stat) * weight.to_f
        end
        ref = 50.0
        (0.5 * total / (total + ref)).clamp(0.0, 0.5)
      end

      # What its own condition makes of its speed: power, damage, load. The
      # same for every step of a route (Mapping::Routes asks once).
      def drive_factor(v)
        mp = policy("movement")
        prop = channels(v).empty? ? 1.0 : channel_factor(v, "propulsion")
        load = 1.0
        if stat(v, "payload_capacity").positive? # only vehicles with a payload limit slow down with load
          e = engineering(v)
          load = 1.0 - (mp["load"].to_f * (e["mass"] / e["max_mass"]).clamp(0.0, 1.5)) if e["max_mass"]&.positive?
        end
        mobility_factor(v) * [prop, 0.05].max * condition_mobility(v) * [load, 0.1].max
      end

      # slower: what wind, water and gravity make of it (Environs)
      def step_seconds(v, spec_m, mode, ex, dest, nxt = next_speed(v, spec_m), slower = 1.0, drive = drive_factor(v))
        # (aboard a ferry it takes as long as the ferry takes: Mapping::Transport)
        crossing = v.room.is_a?(Room) && v.room.get_exit(ex.direction).equal?(ex) ? world.crossing_hook&.call(v.room, ex) : nil
        return crossing if crossing

        mp = policy("movement")
        base = (spec_m["time"] || mp["time"]).to_f
        speed = [nxt, mp["min_speed"].to_f].max
        weather = 1.0
        if (w = mode&.[]("weather")) && @engine.environment
          f = w[@engine.environment.weather(dest)]
          weather = f.to_f if f.is_a?(Numeric)
        end
        factor = [speed * drive * weather * (mode&.[]("speed") || 1).to_f, 0.02].max
        t = base * slower / factor
        terrain = world.terrain_of(dest)
        t += terrain.travel_time.to_f * 0.5 + ex.duration.to_f
        t = formula(:move_time, t, v, ex)
        t.to_f.clamp(mp["min_seconds"].to_f, mp["max_seconds"].to_f)
      end

      # The vehicle's own Mobility/Maximum Speed against the reference
      # (statistics only of the vehicle: a pilot's Speed is never its speed).
      def mobility_factor(v)
        w = movement_def(v)&.[]("stats")
        return 1.0 if w.nil? || w.empty?

        total = w.sum { |k, weight| stat(v, k) * weight.to_f }
        weights = w.values.sum(&:to_f)
        return 1.0 unless weights.positive?

        ((total / weights) / 20.0).clamp(0.1, 5.0)
      end

      # The share of full speed for the next room: from the current speed
      # toward the throttle, by the mode's acceleration (braking twice as fast).
      def next_speed(v, spec_m)
        cur = (vd(v)["spd"] || 0).to_f
        thr = (vd(v)["thr"] || 0.6).to_f
        accel = (spec_m["accel"] || policy("movement")["accel"]).to_f
        (cur < thr ? [cur + accel, thr].min : [cur - (accel * 2), thr].max).round(3)
      end

      # Mobility kept by damaged parts (damage policy effects "mobility").
      def condition_mobility(v) = (vd(v)["mob"] || 1.0).to_f.clamp(0.0, 1.0).then { |m| m.zero? ? 0.0 : m }

      # -- moving --------------------------------------------------------------------------

      # Starts a step: costs are paid at departure (once, op id), the
      # vehicle arrives after plan.seconds unless something stops it.
      #
      # ordered_by: who sent the autopilot, when nobody is steering by hand.
      def drive(v, dir, by: nil, quiet: false, ordered_by: nil)
        raise ValidationError, "#{v.name} is already on the move." if moving?(v)
        raise ValidationError, "#{v.name} is locked in a fight here: flee to break away." if melee_locked?(v)

        plan = plan_step(v, dir)
        mount_step!(v, by) if by && biological?(v) && !by.equal?(v)
        ev = events.publish(:vehicle_departing, vehicle: v, plan: plan, by: by, ordered_by: ordered_by)
        raise ValidationError, (ev.cancel_reason || "#{v.name} can't go that way.") if ev.cancelled?

        unless plan.cost.empty?
          # Unique across restarts (a counter alone would repeat after one,
          # and the resource service refuses an operation id it has seen).
          @stats[:steps] += 1
          op = "mv#{YamiMUD::ID.generate('s')}".gsub(/[^a-zA-Z0-9]/, "")[0, 60]
          rpg.atomic(reason: :movement, op_id: op) do |x|
            plan.cost.each { |r, n| x.on(v).consume(r, n) if rpg.block(v).has_resource?(r) }
          end
        end
        vd(v)["spd"] = plan.speed
        set_state(v, "moving", quiet: true) if @defs.state("moving") && !state?(v, "moving")
        verb = @defs.mode(plan.mode)&.[]("verb") || (biological?(v) ? "rides" : "moves")
        unless quiet
          tell_occupants(v, "#{v.name} #{verb} #{plan.exit.direction}...", controller_too: true) if plan.seconds >= 1.0
        end
        @moving[v] = @engine.scheduler.after(plan.seconds, owner: v, name: "vehicle move #{v.id}") { arrive(v, plan, by) }
        mark(v)
        plan
      end

      def arrive(v, plan, by)
        @moving.delete(v)
        unless v.world && v.room.equal?(plan.from)
          clear_state(v, "moving", quiet: true) if v.world && @defs.state("moving")
          # (taken somewhere else meanwhile: its directions do not count there)
          return v.world && v.room ? route_blocked(v, ELSEWHERE) : nil
        end

        begin
          # Still possible? (the way, the vehicle's state; paid at departure)
          again = plan_step(v, plan.exit.direction, check_cost: false, timing: false)
          # (by hand, a way that has come to lead somewhere else is taken as
          # it is; the autopilot goes only where it was going)
          if (nav = vd(v)["nav"])
            raise ValidationError, CHANGED unless again.to.equal?(plan.to)

            check_way!(v, nav) if nav["route"]&.first == again.exit.direction
          end
        rescue ValidationError => e
          tell_occupants(v, "{yellow}#{v.name} is stopped: #{e.message}{x}", controller_too: true)
          vd(v)["spd"] = 0.0
          clear_state(v, "moving", quiet: true) if @defs.state("moving")
          return route_blocked(v, e.message)
        end
        if again.mode != current_mode(v)
          vd(v)["mm"] = again.mode
          publish(:mode_changed, vehicle: v, mode: again.mode, by: by)
        end
        relocate(v, again.to, direction: again.exit.direction, mode: again.mode)
        if (route = vd(v).dig("nav", "route")) && route.first == again.exit.direction
          route.shift
          vd(v)["nav"]["rooms"]&.shift
          dirty(v, soft: true)
        end
        @stats[:steps_done] += 1
        publish(:moved, vehicle: v, from: plan.from, to: again.to, direction: again.exit.direction, by: by)
        continue_route(v)
        # On the way again (autopilot): still moving; otherwise stopped here.
        clear_state(v, "moving", quiet: true) if !moving?(v) && @defs.state("moving") && v.world
      end

      # Moves a vehicle (and its abstract occupants, and what it tows) to
      # `dest`. Interiors stay where they are: they go with the vehicle by
      # reference.
      def relocate(v, dest, direction: nil, mode: nil)
        from = v.room
        verb = @defs.mode(mode || current_mode(v))&.[]("verb") || (biological?(v) ? "rides" : "moves")
        riders = occupants_of(v).reject { |o| inside?(o, v) }
        app = world.appearance
        fx = app.respond_to?(:motion_flourish) ? app.motion_flourish(v) : nil # (a mount's flaming hooves: its own, not its rider's)
        if from&.any_character?
          names = riders.map(&:name)
          text = "#{v.name}#{" (#{names.join(', ')})" unless names.empty?} #{verb} #{direction || 'away'}."
          fx ? from.broadcast_each(text, except: riders, &fx) : from.broadcast(text, except: riders)
        end
        v.move_to(dest)
        (@moving_occupants ||= {}.compare_by_identity)
        riders.each do |o|
          @moving_occupants[o] = true
          begin
            world.move_actor(o, dest, silent: true)
          ensure
            @moving_occupants.delete(o)
          end
        end
        if (t = towed(v))
          t.move_to(dest)
          occupants_of(t).reject { |o| inside?(o, t) }.each do |o|
            @moving_occupants[o] = true
            world.move_actor(o, dest, silent: true)
          ensure
            @moving_occupants.delete(o)
          end
        end
        if dest.any_character?
          arr = Directions.arrival_phrase(direction)
          text = "#{v.name} arrives#{arr ? " #{arr}" : ''}."
          fx ? dest.broadcast_each(text, except: riders, &fx) : dest.broadcast(text, except: riders)
        end
        riders.each { |o| o.send_text(Commands::Views.arrival(dest, o, engine: @engine)) if o.is_a?(Character) }
        if (c = controller(v)) && c.is_a?(Character) && !riders.include?(c)
          c.send_text("{dim}#{v.name} is now in #{dest.name}.{x}")
          c.explore!(dest.id) # (whoever steers it from inside sees where it goes)
        end
        interior_rooms(v).each { |r| r.broadcast("{dim}#{v.name} moves #{direction || 'on'}.{x}") } if interior_of(v)
        combat.entered(v, dest, from) if combat.enabled? && v.fighter&.engagement
        dirty(v)
        mark(v)
      end

      # -- throttle -----------------------------------------------------------------------

      def throttle(v, delta: nil, to: nil)
        cur = (vd(v)["thr"] || 0.6).to_f
        nxt = to.nil? ? (cur + delta.to_f) : to.to_f
        vd(v)["thr"] = nxt.clamp(0.0, 1.0).round(2)
        dirty(v, soft: true)
        publish(:throttled, vehicle: v, throttle: vd(v)["thr"]) unless vd(v)["thr"] == cur
        mark(v)
        vd(v)["thr"]
      end

      def brake(v)
        t = throttle(v, delta: -0.4)
        if t <= 0.0001
          stop_route(v)
          vd(v)["spd"] = 0.0
        end
        t
      end

      # -- routes and autopilot ----------------------------------------------------------------

      # Shortest way (in steps) to `dest` that this vehicle can take, with
      # the current mode, bounded (route.max_nodes rooms searched). A list
      # of directions, or nil. A* over room coordinates when both ends have
      # them in the same area (a few rooms off the straight line are
      # searched instead of a whole region); plain breadth-first otherwise.
      # only: ->(room) { may it lead through there? }
      def find_route(v, dest, from: v.room, only: nil)
        return [] if from.equal?(dest)

        rp = policy("route")
        max_nodes = rp["max_nodes"].to_i
        max_len = rp["max_length"].to_i
        mode = @defs.mode(current_mode(v))
        hull = !@engine.environs.hull_of(v).nil?
        # Whether a room can be entered at all is the same from every side:
        # worked out once per room per search; exits with their own
        # vehicle restrictions are checked each.
        need = scale_def(v)&.[]("room_size")
        need_i = need ? Attributes::SIZES.index(need).to_i : nil
        open_room = Hash.new do |h, r|
          ok = mode_problem(v, hull ? @defs.mode(mode_into(v, r)) : mode, r).nil? && !r.flag?("no_vehicles")
          if ok && need_i && (size = world.env(r)["size"] || r.attrs["size"])
            ok = Attributes::SIZES.index(size).to_i >= need_i
          end
          h[r] = ok
        end.compare_by_identity
        goal = dest.respond_to?(:coords) ? dest.coords : nil
        darea = dest.area
        h = if goal
              lambda do |r|
                c = r.area.equal?(darea) && r.respond_to?(:coords) ? r.coords : nil
                c ? (c[0] - goal[0]).abs + (c[1] - goal[1]).abs + (c[2].to_i - goal[2].to_i).abs : 0
              end
            else
              ->(_) { 0 }
            end
        prev = { from => nil }.compare_by_identity
        depth = { from => 0 }.compare_by_identity
        heap = RouteHeap.new
        heap.push(h.call(from), 0, from)
        seen = 0
        until heap.empty?
          room = heap.pop
          d = depth[room]
          return trace_route(prev, room) if room.equal?(dest)
          next if d >= max_len

          room.exits.each_value do |ex|
            next if ex.secret? || ex.hidden? || ex.closed? || ex.dynamic?

            to = world.room(ex.to) or next
            next if depth.key?(to)
            next unless open_room[to]
            next if only && !only.call(to)
            next if ex.respond_to?(:vehicle) && ex.vehicle && fit_problem(v, ex, to)

            prev[to] = [room, ex.direction]
            depth[to] = d + 1
            seen += 1
            return nil if seen > max_nodes

            heap.push(d + 1 + h.call(to), d + 1, to)
          end
        end
        nil
      end

      def trace_route(prev, room)
        path = []
        while (p = prev[room])
          path.unshift(p[1])
          room = p[0]
        end
        path
      end

      # A small binary heap for route search: lowest estimate first, ties
      # to the deeper room (it is nearer the goal), then insertion order.
      class RouteHeap
        def initialize
          @a = []
          @seq = 0
        end

        def empty? = @a.empty?

        def push(f, g, item)
          @a << [f, -g, @seq += 1, item]
          i = @a.size - 1
          while i.positive?
            p = (i - 1) / 2
            break if (@a[p] <=> @a[i]) <= 0

            @a[p], @a[i] = @a[i], @a[p]
            i = p
          end
        end

        def pop
          top = @a.first
          last = @a.pop
          unless @a.empty?
            @a[0] = last
            i = 0
            n = @a.size
            loop do
              l = (2 * i) + 1
              r = l + 1
              m = i
              m = l if l < n && (@a[l] <=> @a[m]).negative?
              m = r if r < n && (@a[r] <=> @a[m]).negative?
              break if m == i

              @a[m], @a[i] = @a[i], @a[m]
              i = m
            end
          end
          top[3]
        end
      end

      # Autopilot to a room (or through waypoints). Raises ValidationError.
      def navigate(v, targets, by: nil)
        targets = Array(targets)
        raise ValidationError, "Navigate where?" if targets.empty?

        path = []
        at = v.room
        targets.each do |dest|
          seg = find_route(v, dest, from: at) or raise ValidationError, "#{v.name} can't find a way to #{dest.name}."
          path.concat(seg)
          at = dest
        end
        raise ValidationError, "#{v.name} is already there." if path.empty?

        vd(v)["nav"] = { "route" => path, "rooms" => rooms_on(v.room, path), "dest" => targets.last.id, "wp" => targets.map(&:id), "by" => by&.name }
        remember_unknown(vd(v)["nav"], by)
        dirty(v, soft: true)
        publish(:route_set, vehicle: v, route: path, by: by)
        mark(v)
        planned = path.dup
        continue_route(v) unless moving?(v)
        planned
      end

      # Drives a route worked out elsewhere (Mapping::Travel: only through
      # places the driver knows). The autopilot takes it step by step, each
      # checked like any other; it does not look for another way itself: when
      # it cannot go on it says so (:vehicle_route_failed). rooms: where each
      # step leads.
      def follow_route(v, path, dest, by: nil, rooms: nil)
        raise ValidationError, "#{v.name} is already there." if path.empty?
        raise ValidationError, "#{v.name} is already on the move." if moving?(v)

        vd(v)["nav"] = { "route" => path.dup, "rooms" => rooms ? rooms.map { |r| r.is_a?(Room) ? r.id : r.to_s } : rooms_on(v.room, path), "dest" => dest.id, "wp" => [dest.id], "by" => by&.name, "retried" => true, "journey" => true }
        remember_unknown(vd(v)["nav"], by)
        dirty(v, soft: true)
        publish(:route_set, vehicle: v, route: path, by: by)
        mark(v)
        continue_route(v)
        path
      end

      def navigating?(v) = !vd(v)["nav"].nil?

      CHANGED = "The way has changed."
      ELSEWHERE = "It is no longer on its way."

      # The rooms a list of directions leads through now, by id.
      def rooms_on(room, path)
        path.map do |dir|
          room = room && (ex = room.get_exit(dir)) && world.room(ex.to)
          room&.id
        end
      end

      # A route is directions, and where each of them led when it was made.
      # Before every step, and again at the end of it: does the next one still
      # lead there, and is that room still on the map of the player who sent
      # the vehicle? An exit that was taken away, turned elsewhere or made to
      # vary since is not driven through, nor one into a house now closed to them.
      def check_way!(v, nav)
        complete_route!(v, nav)
        want = nav["rooms"].first
        ex = v.room&.get_exit(nav["route"].first)
        raise ValidationError, CHANGED if want.nil? || ex.nil? || ex.dynamic? || ex.to != want

        room = world.room(want)
        raise ValidationError, CHANGED if room.nil? || !may_lead?(nav, navigator(nav), room)
      end

      # Which rooms on the way the player who sent it did not know when it set
      # off ("navigate" takes a room's id): those stay allowed. No such list:
      # nobody's map counts (sent by a script, an NPC, or saved before 1.1.5).
      def remember_unknown(nav, by)
        return unless by.is_a?(Character)

        nav["unknown"] = nav["rooms"].compact.uniq.reject { |id| (r = world.room(id)) && @engine.mapping.known?(by, r) }
      end

      def may_lead?(nav, who, room)
        nav["unknown"].nil? || nav["unknown"].include?(room.id) || (who ? @engine.mapping.known?(who, room) : true)
      end

      # A route saved by an earlier version is directions only. If they lead to
      # where it was going, they do so through these rooms.
      def complete_route!(v, nav)
        return if nav["rooms"] && nav["rooms"].size == nav["route"].size

        rooms = rooms_on(v.room, nav["route"])
        raise ValidationError, CHANGED unless rooms.last == nav["dest"]

        nav["rooms"] = rooms
      end

      # Who sent it, while they are in the game.
      def navigator(nav) = nav["by"] && world.players.find { |c| c.name == nav["by"] }

      def continue_route(v)
        nav = vd(v)["nav"] or return
        route = nav["route"]
        if route.nil? || route.empty?
          return route_blocked(v, CHANGED) if nav["dest"] && world.room(nav["dest"]) && v.room&.id != nav["dest"] # (it is not where it was to go)

          vd(v).delete("nav")
          tell_occupants(v, "#{v.name} has arrived.", controller_too: true)
          publish(:route_done, vehicle: v)
          return mark(v)
        end
        dir = route.first
        begin
          # The step leaves the route when it is done (arrive), so a restart
          # in the middle of it resumes from where the vehicle still is.
          check_way!(v, nav)
          drive(v, dir, quiet: true, ordered_by: nav["journey"] ? navigator(nav) : nil)
        rescue ValidationError, RPG::InsufficientResource => e
          route_blocked(v, e.message)
        end
      end

      def route_blocked(v, why)
        nav = vd(v)["nav"] or return
        dest = world.room(nav["dest"].to_s)
        if dest && !nav["retried"] && (path = another_way(v, nav, dest))
          nav["route"] = path
          nav["rooms"] = rooms_on(v.room, path)
          nav["retried"] = true
          return continue_route(v)
        end
        vd(v).delete("nav")
        # (a journey may go on another way: then there is nothing to tell)
        ev = publish(:route_failed, vehicle: v, reason: why, navigator: navigator(nav), journey: nav["journey"] ? true : false)
        tell_occupants(v, "{yellow}#{v.name}'s autopilot gives up: #{why}{x}", controller_too: true) unless ev.respond_to?(:cancelled?) && ev.cancelled?
        mark(v)
      end

      # Another way to where it was going, when the first is blocked. Sent by a
      # player, only over rooms on their map: a detour tells nobody of places
      # they do not know. (No longer in the game: then there is no map to go by.)
      def another_way(v, nav, dest)
        return find_route(v, dest) if nav["unknown"].nil?

        who = navigator(nav) or return nil
        path = find_route(v, dest, only: ->(r) { may_lead?(nav, who, r) })
        path unless path&.empty?
      end

      def stop_route(v)
        @moving.delete(v)&.cancel!
        vd(v)&.delete("nav")
        clear_state(v, "moving", quiet: true) if @defs.state("moving") && v.world
      end

      def resume_route(v) = (continue_route(v) unless moving?(v))

      # -- the movement command --------------------------------------------------------------------

      # A direction typed by someone at a vehicle's controls (aboard, or
      # operating it remotely) moves the vehicle. Inside an interior, exits
      # of the interior are walked as usual. Returns true when handled.
      def intercept_move(ctx, dir)
        actor = ctx.actor
        v = operated_by(actor, "steer") or return false
        room = actor.room
        return false if inside?(actor, v) && room.get_exit(dir)

        begin
          stop_route(v) if vd(v)["nav"]
          drive(v, dir, by: actor)
        rescue ValidationError, RPG::InsufficientResource => e
          ctx.fail!(e.message)
        end
        true
      end
    end
  end
end
