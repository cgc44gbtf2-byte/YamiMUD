# frozen_string_literal: true

module YamiMUD
  module Combat
    # Rooms stay rooms (mixed into Combat::System): distance within a room
    # is a range band between two fighters (grappling ... long), optionally
    # refined by local coordinates; across rooms it is room transitions
    # along a straight trajectory, or meters from room sizes, or both.
    #
    # Line of sight (can it be seen) and line of effect (can it be reached)
    # are separate: a window lets sight through but stops an arrow; a low
    # wall stops a direct arrow but not an arcing one. A path one can walk
    # is not a trajectory: projectiles follow one direction (or a builder's
    # explicit firing line), never a pathfinder's corners.
    module Ranged
      Step = Struct.new(:room, :exit, :from, :dir, :sight, :effect, :meters, :why)

      # -- trajectories -------------------------------------------------------------------

      # The rooms a straight line from `origin` toward `dir` passes through,
      # at most `max` of them. Each step records whether sight and effect
      # get through its exit. Stops at the first room nothing gets into.
      # viewer: hidden exits the viewer has not discovered end the line
      # (nothing beyond them is revealed).
      def trajectory(origin, dir, max, viewer: nil, arcing: false)
        dir = Directions.normalize(dir)
        steps = []
        room = origin
        explicit = sightline(origin, dir)
        meters = room_meters(origin) / 2.0
        max.to_i.clamp(0, policy("max_rooms").to_i).times do |n|
          ex = explicit ? exit_to(room, explicit[n]) : room.get_exit(dir)
          break unless ex && !ex.expired?
          break if ex.secret? && !discovered?(viewer, room, ex)

          nxt = @engine.world.room(ex.to) or break
          break unless explicit || straight?(origin, room, nxt, dir)

          sight = !blocks_sight?(ex)
          effect = !blocks_effect?(ex, arcing)
          nm = room_meters(nxt)
          steps << Step.new(nxt, ex, room, ex.direction, sight, effect, (meters + (nm / 2.0)).round(2),
                            effect ? nil : (ex.closed? ? "the #{ex.name}" : "a barrier"))
          break unless sight || effect

          meters += nm
          room = nxt
          explicit && explicit[n + 1].nil? && break
        end
        steps
      end

      def discovered?(viewer, room, ex)
        viewer.nil? ? !ex.secret? : @engine.world.discovered?(viewer, room, ex)
      end

      # A builder's explicit firing line: room prop combat.sightlines
      # {"east": ["area:r2", "area:r3"]}.
      def sightline(room, dir)
        lines = room["combat"].is_a?(Hash) ? room["combat"]["sightlines"] : nil
        list = lines.is_a?(Hash) ? lines[dir] : nil
        list.is_a?(Array) && !list.empty? ? list : nil
      end

      def exit_to(room, id) = id && room.exits.values.find { |e| e.to == id }

      # Optional geometry: when rooms have coordinates, a line must keep
      # going the same way (no corners).
      def straight?(origin, from, to, _dir)
        a = origin.coords
        b = from.coords
        c = to.coords
        return true unless a && b && c
        return true if from.equal?(origin)

        v1 = [b[0] - a[0], b[1] - a[1], b[2] - a[2]]
        v2 = [c[0] - b[0], c[1] - b[1], c[2] - b[2]]
        n1 = Math.sqrt(v1.sum { |x| x * x })
        n2 = Math.sqrt(v2.sum { |x| x * x })
        return true if n1.zero? || n2.zero?

        cos = v1.zip(v2).sum { |x, y| x * y } / (n1 * n2)
        cos > 0.95
      end

      def blocks_sight?(ex) = ex.flag?("opaque") || (ex.closed? && !ex.flag?("window") && !ex.flag?("barrier"))

      def blocks_effect?(ex, arcing)
        return true if ex.closed? || ex.flag?("barrier") || ex.flag?("nofire")
        return true if ex.flag?("low") && !arcing

        false
      end

      def room_meters(room)
        sizes = policy("room_size")
        size = @engine.world.env(room)["size"] || room.attrs&.[]("size") || policy("default_room_size")
        (sizes[size] || sizes[policy("default_room_size")] || 12).to_f
      end

      # -- finding targets elsewhere -------------------------------------------------------

      # Where a named target is along straight lines from the attacker:
      # [dir, steps up to it, rooms] or nil. Only targets the attacker can
      # see (sight all the way, light, not hidden) are found.
      def locate(attacker, target, max_rooms, arcing: false)
        origin = attacker.room
        origin.exits.each_key do |dir|
          steps = trajectory(origin, dir, max_rooms, viewer: controller_of(attacker), arcing: arcing)
          i = steps.index { |s| s.room.equal?(target.room) }
          next unless i

          path = steps[0..i]
          return [dir, path, i + 1] if path.all?(&:sight) && visible_in?(controller_of(attacker), target, i + 1)
        end
        nil
      end

      # Can a viewer make out this target, n rooms away (0: same room)?
      # Light, weather, the room's visibility, concealment and a sensor
      # range (the combatant's own, by default the policy's). A machine whose
      # sensors hold a target needs no light for it (an extension's locked_on?).
      def visible_in?(viewer, target, rooms)
        room = target.room or return false
        return false if target.respond_to?(:flag?) && (target.flag?("hidden") || target.flag?("invisible"))
        return false if has_state?(target, "hidden")
        return true if rooms.zero?
        return true if !@extensions.empty? && ext_value(:locked_on?, combatant_of(viewer), target, rooms)

        sees = (proto_combat(combatant_of(viewer))["sensor_rooms"] || policy("awareness")["see"]).to_i
        sees = (sees * (1.0 - env_penalty(room))).floor
        return false if rooms > [sees, 0].max
        return false if @engine.environment&.dark_for?(room, viewer)

        true
      end

      # What a viewer can see along a direction: [[rooms away, room, [entities]], ...].
      def scan(viewer, dir, depth = nil)
        cb = combatant_of(viewer)
        depth = (depth || policy("awareness")["see"]).to_i.clamp(1, policy("max_rooms").to_i)
        out = []
        trajectory(cb.room, dir, depth, viewer: viewer).each_with_index do |s, i|
          break unless s.sight

          seen = s.room.contents.select { |c| !c.equal?(cb) && Combatant.valid?(c) && visible_in?(viewer, c, i + 1) }
          out << [i + 1, s.room, seen, s.exit]
        end
        out
      end

      # -- distance ------------------------------------------------------------------------

      # Rooms between two combatants along a line (0 in the same room), or
      # nil when no straight line joins them.
      def distance_rooms(a, b)
        return 0 if a.room.equal?(b.room)

        hit = locate_any(a, b, policy("max_rooms").to_i)
        hit ? hit[2] : nil
      end

      def locate_any(a, b, max)
        a.room.exits.each_key do |dir|
          steps = trajectory(a.room, dir, max)
          i = steps.index { |s| s.room.equal?(b.room) }
          return [dir, steps[0..i], i + 1] if i
        end
        nil
      end

      # Is the target within the attack's reach (same room) or range
      # (other rooms)? Sets the act's direction, distance and approach.
      def validate_reach!(a)
        attacker = a.actor
        prof = a.profile || {}
        @engine.environs.check_weapon!(a)
        a.targets.each do |t|
          if t.room.equal?(attacker.room)
            in_room_reach!(a, t, prof)
          else
            cross_room!(a, t, prof)
          end
        end
        directional!(a, prof) if a.targets.empty? && a.dir
      end

      def in_room_reach!(a, t, prof)
        eng = engagement_of(a.actor)
        return unless eng && bands?

        dist = band_between(a.actor, t)
        if prof["range"] # a ranged attack in the same room: too close is penalized, not refused
          a.data[:point_blank] = dist && dist < (@defs.band_index(prof["reach"] || policy("default_band")) || 0)
          return
        end
        reach = @defs.band_index(prof["reach"] || policy("default_band")) || 0
        return if dist.nil? || dist <= reach

        # Out of reach: close in first (part of the preparation).
        steps = dist - reach
        a.data[:approach] = steps * policy("movement")["step"].to_f * speed_factor(a.side)
        a.data[:approach_to] = [t, reach]
      end

      def cross_room!(a, t, prof)
        r = prof["range"]
        raise ValidationError, "#{t.pn} is out of reach." unless r

        max = @engine.environs.shot_rooms(a, max_rooms_of(prof)).clamp(0, policy("max_rooms").to_i)
        arcing = projectile_def(a)&.[]("behavior") == "arcing"
        hit = locate(a.actor, t, policy("max_rooms").to_i, arcing: arcing)
        raise ValidationError, "You can't see #{t.pn} from here.#{" 'lockon' aims by the sensors." if a.actor.is_a?(Vehicle)}" unless hit

        dir, path, rooms = hit
        raise ValidationError, "#{t.pn} is too far away." if rooms > max
        meters = path.last.meters
        if %w[physical hybrid].include?(policy("range_model")) && r["max_m"] && meters > r["max_m"].to_f
          raise ValidationError, "#{t.pn} is too far away."
        end
        blocked = path.find { |s| !s.effect }
        raise ValidationError, "#{blocked.why ? blocked.why.capitalize : 'Something'} is in the way." if blocked

        min = (r["min"] || 0).to_i
        raise ValidationError, "#{t.pn} is too close for that." if rooms < min

        @engine.environs.check_arc!(a, dir)
        a.dir = dir
        a.data[:rooms] = rooms
        a.data[:meters] = meters
      end

      def directional!(a, prof)
        raise ValidationError, "You can't shoot that way." unless prof["range"]

        steps = trajectory(a.actor.room, a.dir, 1, viewer: controller_of(a.actor))
        raise ValidationError, "There is no way #{a.dir}." if steps.empty?
        @engine.environs.check_arc!(a, a.dir)
        raise ValidationError, "#{steps.first.why.to_s.capitalize} is in the way." unless steps.first.effect
      end

      def max_rooms_of(prof)
        r = prof["range"] || {}
        rooms = r["rooms"]
        if rooms.nil? && r["max_m"]
          rooms = (r["max_m"].to_f / room_meters_default).floor
        end
        rooms = (rooms || 0).to_i
        rooms = [rooms, (r["max_m"].to_f / room_meters_default).floor].min if policy("range_model") == "physical" && r["max_m"]
        rooms.clamp(0, policy("max_rooms").to_i)
      end

      def room_meters_default = (policy("room_size")[policy("default_room_size")] || 12).to_f

      # -- positioning within a room ---------------------------------------------------------

      def bands? = !@defs.bands.empty?

      def band_between(a, b)
        eng = engagement_of(a) or return nil
        eng.distance[eng.pair(a, b)]
      end

      def set_band(a, b, index)
        eng = engagement_of(a) or return
        return unless bands?

        index = index.clamp(0, @defs.bands.size - 1)
        eng.distance[eng.pair(a, b)] = index
        # whoever shares a's place (a rider and the mount under them) is
        # now at the same distance
        partners(a).each { |p| eng.distance[eng.pair(p, b)] = index if eng.member?(p) && !p.equal?(b) }
        mark_protocol(a)
        mark_protocol(b)
      end

      def seed_distance(eng, a, b)
        return unless bands? && a.room.equal?(b.room)
        return if eng.distance.key?(eng.pair(a, b))

        # Whoever starts a fight starts it at their own reach: a melee
        # attacker has walked up to strike, an archer keeps its distance.
        start = if ranged_ready?(a) && !melee_ready?(a) then policy("ranged_band")
                else (begin; attack_profile(a, @defs.action(policy("basic_action")) || {})["reach"]; rescue ValidationError; nil; end) || policy("default_band")
                end
        eng.distance[eng.pair(a, b)] = @defs.band_index(start) || (@defs.bands.size / 2)
        # Rooms are finite: a small room caps the starting distance.
        meters = room_meters(a.room)
        while (i = eng.distance[eng.pair(a, b)]).positive? && @defs.bands[i]["meters"].to_f > meters
          eng.distance[eng.pair(a, b)] = i - 1
        end
      end

      def reach_band(meters)
        return policy("default_band") if meters.nil? || !bands?

        (@defs.bands.find { |b| b["meters"].to_f >= meters.to_f } || @defs.bands.last).id
      end

      # Approach / retreat actions: move `move` bands toward (negative) or
      # away (positive) from the target. Retreating from someone faster
      # can fail: a contest of the movement statistics.
      def move_bands(a)
        t = a.target || fighter(a.actor).target
        return unless t && t.room.equal?(a.actor.room)

        cur = band_between(a.actor, t) || 0
        delta = a.defn["move"].to_i
        if delta.positive?
          mp = policy("flee")
          mine = Formulas.weighted(self, a.side, mp["weights"])
          theirs = Formulas.weighted(self, side_for(t), mp["against"])
          c = Formulas.chance(0.6, Formulas.ratio(mine, theirs, ref), 0.6, 0.05, 0.95)
          unless (a.rng || rng_for(a)).rand < c
            tell(a.actor, "#{t.pn} keeps pace with you.")
            return
          end
        end
        max = room_band_limit(a.actor.room)
        set_band(a.actor, t, [cur + delta, max].min)
        word = delta.negative? ? "closes in on" : "backs away from"
        tell(a.actor, "You #{delta.negative? ? 'close in on' : 'back away from'} #{t.pn} (#{band_name(a.actor, t)}).")
        tell_room(a.actor.room, "#{a.actor.pn} #{word} #{t.pn}.", except: [a.actor])
        a.actor.fighter.moving_until = clock_now + 1.0
      end

      def room_band_limit(room)
        meters = room_meters(room)
        idx = @defs.bands.rindex { |b| b["meters"].to_f <= meters }
        idx || 0
      end

      def band_name(a, b)
        i = band_between(a, b)
        i ? @defs.bands[i].name.downcase : (a.room.equal?(b.room) ? "here" : "away")
      end

      # Called when an approach finished as part of an attack's preparation.
      def approached(a)
        t, reach = a.data.delete(:approach_to)
        set_band(a.actor, t, reach) if t && t.room.equal?(a.actor.room) && (band_between(a.actor, t) || 0) > reach
      end

      def moving?(actor)
        f = actor.fighter
        (f&.moving_until.to_f) >= clock_now
      end

      # -- cover, elevation, environment ---------------------------------------------------------

      def take_cover(actor)
        room = actor.room
        avail = (@engine.world.env(room)["cover"] || 0).to_i + policy("cover")["take"].to_i
        f = fighter(actor)
        f.cover = avail.clamp(0, 100)
        set_state(actor, "in_cover", source: "cover") if @defs.state("in_cover")
        tell(actor, "You take cover.")
        tell_room(room, "#{actor.pn} takes cover.", except: [actor])
        publish(:combat_cover_taken, actor: actor)
      end

      # Fraction of an attack the target's cover stops (room cover counts
      # for those who took it, and a little for everyone).
      def cover_of(target, via)
        f = target.fighter
        c = f ? f.cover.to_f : 0.0
        c += (@engine.world.env(target.room)["cover"] || 0).to_f * 0.25
        c *= 0.5 if via && via[:behavior] == "arcing"
        (c / 100.0).clamp(0.0, policy("cover")["max"].to_f)
      end

      def elevation_bonus(attacker, target)
        ep = policy("elevation")
        ea = (@engine.world.env(attacker.room)["elevation"] || 0).to_f
        et = (@engine.world.env(target.room)["elevation"] || 0).to_f
        Combat.num((ea - et) * ep["per_meter"].to_f, -ep["max"].to_f, ep["max"].to_f)
      end

      # How much the environment hinders seeing in a room: darkness,
      # weather, the room's visibility, and conditions such as fog or smoke
      # named in the policy's weather table.
      def env_penalty(room)
        return 0.0 unless room

        @env_cache ||= {}
        key = [room.id, (clock_now / 5).floor]
        @env_cache.clear if @env_cache.size > 5000
        @env_cache[key] ||= begin
          p = 0.0
          env = @engine.environment
          weather = policy("weather")
          if env
            p += policy("dark").to_f if env.light(room) < 20
            p += weather[env.weather(room)].to_f
            env.conditions(room).each_key { |c| p += weather[c].to_f }
          end
          vis = @engine.world.env(room)["visibility"]
          p += (100 - vis.to_i) / 200.0 if vis
          p.clamp(0.0, 0.9)
        end
      end
    end
  end
end
