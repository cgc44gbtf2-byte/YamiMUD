# frozen_string_literal: true

module YamiMUD
  module Combat
    # Area attacks (mixed into Combat::System): patterns of rooms (one room,
    # adjacent rooms, a line, a cone, a radius, builder-defined paths) and
    # of targets in them, bounded by the pattern and the policy (rooms,
    # targets, depth), never recursive, never into safe rooms, never past a
    # closed door unless the pattern says so.
    module Area
      CONE = {
        "north" => %w[north northeast northwest], "south" => %w[south southeast southwest],
        "east" => %w[east northeast southeast], "west" => %w[west northwest southwest],
        "up" => %w[up], "down" => %w[down]
      }.freeze

      def pattern_def(a) = @defs.pattern(a.defn["pattern"] || (a.profile || {})["pattern"])

      # The rooms a pattern covers from `center`: [[room, depth], ...].
      def pattern_rooms(pat, center, dir: nil, origin: nil)
        ap = policy("area")
        limit = [(pat["rooms"] || 1).to_i, ap["max_rooms"].to_i].min
        depth = (pat["depth"] || 1).to_i
        doors = pat["through_doors"] == true
        passable = ->(ex) { !ex.expired? && !ex.secret? && (doors || !blocks_effect?(ex, false)) }
        out = [[center, 0]]
        seen = { center.id => true }
        case pat["shape"]
        when "single", "targets", "room", nil then nil
        when "line"
          trajectory(origin || center, dir, limit).each_with_index do |s, i|
            break unless s.effect || doors

            out << [s.room, i + 1] unless seen[s.room.id]
            seen[s.room.id] = true
          end
          out.shift if origin && !origin.equal?(center)
        when "cone"
          frontier = [center]
          (1..depth).each do |d|
            nxt = []
            frontier.each do |r|
              (CONE[dir] || [dir]).each do |dd|
                ex = r.get_exit(dd) or next
                next unless passable.call(ex)

                room = @engine.world.room(ex.to) or next
                next if seen[room.id]

                seen[room.id] = true
                out << [room, d]
                nxt << room
              end
            end
            frontier = nxt
          end
        when "adjacent", "radial"
          depth = 1 if pat["shape"] == "adjacent"
          frontier = [center]
          (1..depth).each do |d|
            nxt = []
            frontier.each do |r|
              r.exits.each_value do |ex|
                next unless passable.call(ex)

                room = @engine.world.room(ex.to) or next
                next if seen[room.id]

                seen[room.id] = true
                out << [room, d]
                nxt << room
                break if out.size >= limit
              end
            end
            frontier = nxt
            break if out.size >= limit
          end
        when "custom"
          Array(pat["paths"]).each do |dirs|
            r = center
            Array(dirs).each_with_index do |dd, i|
              ex = r.get_exit(dd.to_s) or break
              break unless passable.call(ex)

              r = @engine.world.room(ex.to) or break
              out << [r, i + 1] unless seen[r.id]
              seen[r.id] = true
            end
          end
        end
        # (1.0.26: a training room is safe, but its practice targets may be struck)
        out.reject { |room, _| safe_room?(room) && room.contents.none? { |e| practice_target?(e) } }.first(limit)
      end

      # Everyone an area attack may hit in those rooms, nearest rooms first,
      # at most the pattern's (and policy's) number of targets.
      def pattern_targets(a, pat, rooms)
        attacker = a.actor
        ff = pat["friendly_fire"] || policy("friendly_fire")
        max = [(pat["targets"] || policy("area")["max_targets"]).to_i, policy("area")["max_targets"].to_i].min
        out = []
        rooms.each do |room, d|
          room.contents.each do |c|
            next unless Combatant.valid?(c) && !c.equal?(attacker) && alive?(c)
            next if !@extensions.empty? && ext_value(:shielded?, c) # inside a vehicle: it takes the blast
            next if !ff && ally?(attacker, c)
            next if !hostile?(attacker, c) && pat["shape"] != "room" && !ff && Combatant.player?(c)
            next if restriction(a.controller, c, impact: true, act: a, combatant: attacker)
            next if a.respond_to?(:data) && a.data.is_a?(Hash) && a.data[:autotech] && @engine.respond_to?(:autotech) && !@engine.autotech.impact_allowed?(a, c)

            out << [c, d]
            break if out.size >= max
          end
          break if out.size >= max
        end
        out
      end

      # An area action: centered on its target's room (or its own), hits
      # everyone eligible there with falloff by depth; delayed and
      # persistent patterns repeat on the timeline, a bounded number of times.
      def area_attack(a)
        pat = pattern_def(a) or return a.targets.each { |t| strike(a, t) }
        if pat["shape"] == "targets" || pat["shape"] == "single"
          return a.targets.first((pat["targets"] || 1).to_i).each { |t| strike(a, t) }
        end
        center = a.target&.room || a.actor.room
        run = lambda do |n|
          rooms = pattern_rooms(pat, center, dir: a.dir, origin: a.actor.room)
          fall = pat["falloff"].to_f
          pattern_targets(a, pat, rooms).each do |t, d|
            strike(a, t, hit: n, via: { kind: :area, visibility: 90, sound: 90, window: 0.3, behavior: "area", id: "ar#{a.id}#{n}" },
                         rooms: d, factor: [1.0 - (fall * d), 0.0].max)
          end
          publish(:combat_area_resolved, act: a, rooms: rooms.map { |r, _| r.id })
        end
        delay = pat["delay"].to_f
        times = 1 + ((pat["persist"].to_f / [pat["interval"] || 1.0, 0.5].max).floor).clamp(0, policy("area")["max_persist"].to_i)
        times.times do |n|
          at = delay + (n * (pat["interval"] || 1.0).to_f)
          if at.zero?
            run.call(n)
          else
            @timeline.after(at, order: 1, key: skey(a.actor), label: "area #{a.id}.#{n}") { run.call(n) }
          end
        end
      end

      # A projectile with an area pattern bursts where it ends.
      def area_burst(p, room)
        a = p[:act]
        pat = @defs.pattern(p[:pattern]) or return
        rooms = pattern_rooms(pat, room, dir: p[:dir])
        fall = pat["falloff"].to_f
        tell_room(room, "#{a_noun(p).capitalize} bursts!")
        pattern_targets(a, pat, rooms).each do |t, d|
          next if t.equal?(p[:target]) && p[:hits].positive?

          strike(a, t, hit: 100 + d, via: projectile_via(p, t, room).merge(window: 0.2, kind: :area), rooms: p[:travelled] + d,
                       factor: [1.0 - (fall * d), 0.0].max)
        end
      end
    end
  end
end
