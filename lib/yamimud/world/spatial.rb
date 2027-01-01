# frozen_string_literal: true

module YamiMUD
  class World
    # Indexes for movement and mapping: rooms by coordinates (per map space)
    # and shortest paths over exits. Maintained incrementally; nothing here
    # scans the world during play.
    module Spatial
      def coord_index
        refresh_spaces! if @spaces_seen != geo_version
        @coord_index ||= Hash.new { |h, k| h[k] = {} }
      end

      # An area whose map space has changed (its zone, a zone's own map_space)
      # takes its rooms' coordinates along. Looked at once per change of the
      # world's structure, when coordinates are next asked for.
      def refresh_spaces!
        @spaces_seen = geo_version
        was = (@area_spaces ||= {})
        @areas.each_value do |a|
          now = map_space(a)
          old = was[a.key]
          was[a.key] = now
          next if old.nil? || old == now || @coord_index.nil?

          a.rooms.each_value do |r|
            next unless r.coords && !r.attrs.key?("map_space")

            leave_cell(@coord_index[old], old, r.coords, r.id)
            enter_cell(@coord_index[now], now, r.coords, r.id)
          end
        end
      end

      # Room at coordinates in a map space (see Inheritance#map_space).
      def room_at(space, coords)
        id = coord_index[space][coords]
        id && room(id)
      end

      def index_coords(room)
        return unless room.coords && room.area

        space = room_space(room)
        (@own_space ||= {})[room.id] = space if room.attrs.key?("map_space")
        enter_cell(coord_index[space], space, room.coords, room.id)
      end

      # Two rooms may have the same coordinates (validation warns of it). The
      # last one counts; the others are remembered, for when it goes.
      def enter_cell(cells, space, coords, id)
        was = cells[coords]
        ((@coord_doubles ||= {})[[space, coords]] ||= []) << was if was && was != id
        cells[coords] = id
      end

      def leave_cell(cells, space, coords, id)
        others = @coord_doubles&.[]([space, coords])
        others&.delete(id)
        if cells[coords] == id
          back = others&.pop
          back ? cells[coords] = back : cells.delete(coords)
        end
        @coord_doubles.delete([space, coords]) if others && others.empty?
      end

      def unindex_coords(room, coords = room.coords)
        return unless coords && room.area

        # (where it was indexed: its own space may have changed since)
        index = coord_index
        space = @own_space&.delete(room.id) || map_space(room.area)
        leave_cell(index[space], space, coords, room.id)
      end

      def coords_changed(room, old)
        unindex_coords(room, old) if old
        index_coords(room)
      end

      def rebuild_coord_index!
        @coord_index = nil
        @own_space = nil
        @coord_doubles = nil
        @area_spaces = nil
        @spaces_seen = nil
        @areas.each_value { |a| a.rooms.each_value { |r| index_coords(r) } }
      end

      # Shortest path (list of directions, fewest steps) between rooms over
      # exits that are not secret or dynamic, exploring at most `limit`
      # rooms. Cached until the world's structure changes (geo_version).
      #
      # Within a map space whose rooms all have coordinates, A* heads towards
      # the target instead of flooding the area. Its estimate is the
      # coordinate (L1) distance divided by the longest coordinate jump any
      # exit in that space makes, so it never overestimates the steps left:
      # the path found is a shortest one, as with breadth-first search, which
      # is used everywhere else (and whenever an exit of the space leads to a
      # room without coordinates or into another space).
      #
      # Between areas, routes follow the area graph (which areas have exits
      # into which): fewest area crossings first, then a shortest path
      # inside each area to the best crossing. Each search is bounded by
      # one area's size however large the world is. (Such a route is
      # shortest within each area, not always overall.) The graph is built
      # per structure version in the background; until then a plain search
      # of up to `limit` rooms is used.
      #
      # `avoid`: terrain ids the traveller cannot enter (see #impassable_terrains);
      # rooms of those terrains are left out of the route.
      def path(from, to, limit: 5000, avoid: nil)
        return [] if from.equal?(to)

        avoid = nil if avoid&.empty?
        cache = (@path_cache ||= {})
        cache.clear if cache.size > 20_000 || @path_cache_version != geo_version
        @path_cache_version = geo_version
        key = avoid ? [from.id, to.id, avoid] : [from.id, to.id]
        return cache[key] if cache.key?(key)
        # A destination the traveller cannot enter: no search at all (a failed
        # search would explore everything reachable first).
        return cache[key] = nil if avoid && blocked?(to, avoid)

        cache[key] = if from.area && to.area && !from.area.equal?(to.area) && (graph = area_graph)
                       area_path(from, to, graph, avoid)
                     else
                       search(from, to, limit, avoid: avoid)
                     end
      end

      # Terrain ids an actor cannot enter, judged by the terrains' movement
      # requirements (rules are asked without a particular room). Sorted
      # and frozen: it is part of path cache keys. Empty for most actors.
      def impassable_terrains(actor)
        restricted = restricted_terrains
        return EMPTY_LIST if restricted.empty?

        restricted.reject do |t|
          check_terrain!(actor, nil, t)
          true
        rescue ValidationError, StandardError
          false
        end.map(&:id).sort.freeze
      end

      EMPTY_LIST = [].freeze

      # Terrains with movement requirements (content packs and builders).
      def restricted_terrains
        if @restricted_version != geo_version || @restricted.nil?
          ids = (@content ? @content.all(:terrain).map { |d| d.id.to_s } : []) | geography.terrains.keys.map(&:to_s)
          @restricted = ids.map { |id| terrain(id) }.select { |t| t.requires.any? { |r| r != "none" } }
          @restricted_version = geo_version
        end
        @restricted
      end

      # One search; `within` keeps it inside an area.
      def search(from, to, limit, within: nil, avoid: nil)
        return [] if from.equal?(to)

        span = if within
                 from.coords && to.coords && area_span(within)
               else
                 from.coords && to.coords && from.area && to.area && room_space(from) == room_space(to) &&
                   space_span(room_space(from))
               end
        # Both rooms in one area whose map space has no usable span (exits
        # leave it, so the space-wide bound fails): A* inside the area, by
        # the area's own span, before falling back to breadth-first search.
        if span.nil? && within.nil? && from.area && from.area.equal?(to.area) && from.coords && to.coords &&
           (inner = area_span(from.area)) && (prev = astar(from, to, limit, inner, from.area, avoid))
          return unwind(prev, to)
        end

        prev = span ? astar(from, to, limit, span, within, avoid) : bfs(from, to, limit, within, avoid)
        prev && unwind(prev, to)
      end

      # {area key => {other area key => [[room id, direction, target id], ...]}}
      # for passable exits between areas; nil while being built.
      def area_graph
        if @area_graph_version != geo_version
          @area_graph = nil
          @area_graph_version = geo_version
          @area_routes = {}
          if @jobs
            version = geo_version
            unless @area_graph_job
              @area_graph_job = true
              @jobs.start("area graph", work: -> { build_area_graph }, done: lambda { |g, err|
                @area_graph_job = false
                @area_graph = g if err.nil? && version == geo_version
              })
            end
          else
            @area_graph = build_area_graph
          end
        end
        @area_graph
      end

      def build_area_graph
        g = Hash.new { |h, k| h[k] = Hash.new { |h2, k2| h2[k2] = [] } }
        @areas.values.each do |a|
          a.rooms.values.each_with_index do |r, i|
            Jobs.checkpoint if (i & 255).zero?
            passable_exits(r).each do |ex|
              t = room(ex.to) or next
              next if t.area.nil? || t.area.equal?(a)

              g[a.key][t.area.key] << [r.id, ex.direction, t.id]
            end
          end
        end
        g.each_value { |h| h.default_proc = nil }
        g.default_proc = nil
        g
      end

      # Areas to pass through, fewest crossings (breadth-first over areas).
      def area_route(a, b, graph)
        (@area_routes ||= {})[[a, b]] ||= begin
          prev = { a => nil }
          queue = [a]
          found = false
          until queue.empty? || found
            cur = queue.shift
            (graph[cur] || {}).each_key do |nxt|
              next if prev.key?(nxt)

              prev[nxt] = cur
              found = true if nxt == b
              queue << nxt
            end
          end
          if found
            route = [b]
            route.unshift(prev[route.first]) while prev[route.first]
            route
          end
        end
      end

      def area_path(from, to, graph, avoid = nil)
        route = area_route(from.area.key, to.area.key, graph) or return nil
        dirs = []
        cur = from
        route.each_cons(2) do |a, b|
          area = @areas[a]
          crossings = graph.dig(a, b) || []
          # Nearest crossings first (by coordinates when there are any); if
          # neither of the two nearest can be reached (or leads somewhere
          # the traveller cannot enter), up to eight more are tried.
          ordered = crossings.min_by(10) do |rid, _, _|
            r = room(rid)
            r&.coords && cur.coords ? (r.coords[0] - cur.coords[0]).abs + (r.coords[1] - cur.coords[1]).abs : 0
          end
          try = lambda do |list|
            list.filter_map do |rid, dir, tid|
              r = room(rid) or next
              next if avoid && ((t = room(tid)).nil? || blocked?(t, avoid))

              seg = segment(cur, r, area, avoid) or next
              [seg.size, seg, dir, tid]
            end.min_by(&:first)
          end
          best = try.(ordered.first(2)) || (ordered.size > 2 && try.(ordered.drop(2))) or return nil
          dirs.concat(best[1]) << best[2]
          cur = room(best[3]) or return nil
        end
        return nil if avoid && blocked?(cur, avoid)

        last = segment(cur, to, to.area, avoid) or return nil
        dirs.concat(last).freeze
      end

      def segment(a, b, area, avoid = nil)
        key = avoid ? [:seg, a.id, b.id, avoid] : [:seg, a.id, b.id]
        cache = (@path_cache ||= {})
        return cache[key] if cache.key?(key)

        cache[key] = search(a, b, area.rooms.size + 1, within: area, avoid: avoid)
      end

      def blocked?(room, avoid) = avoid.include?(env(room)["terrain"] || "default")

      # [longest L1 change, longest single-axis change] made by one passable
      # exit in a map space, or nil when the space is not closed (an exit
      # from one of its rooms leads to a room without coordinates or into
      # another space), since then no coordinate estimate is safe. Computed
      # once per space and structure version; on a running server as a
      # sliced background job (paths use breadth-first search until it is
      # ready), so a structure change never pauses the game for a scan.
      attr_accessor :jobs

      def space_span(space)
        cache = (@span_cache ||= {})
        if @span_cache_version != geo_version
          cache.clear
          @span_cache_version = geo_version
        end
        return cache[space] if cache.key?(space)
        return cache[space] = compute_span(space) unless @jobs

        @span_jobs ||= {}
        unless @span_jobs[space]
          @span_jobs[space] = true
          version = geo_version
          @jobs.start("span #{space}", work: -> { compute_span(space) }, done: lambda { |span, err|
            @span_jobs.delete(space)
            (@span_cache ||= {})[space] = span if err.nil? && version == geo_version && @span_cache_version == version
          })
        end
        nil
      end

      # Like space_span for one area, for searches kept inside it: only
      # exits between its own rooms count (long links to other areas do not
      # weaken the estimate). Nil if a room in it has no coordinates.
      def area_span(area)
        cache = (@area_span_cache ||= {})
        if @area_span_version != geo_version
          cache.clear
          @area_span_version = geo_version
        end
        return cache[area.key] if cache.key?(area.key)

        span = 1
        axis = 1
        ok = area.rooms.each_value.all? do |r|
          next false unless r.coords

          passable_exits(r).each do |ex|
            t = room(ex.to)
            next unless t&.coords && t.area.equal?(area)

            a = r.coords
            b = t.coords
            dx = (a[0] - b[0]).abs
            dy = (a[1] - b[1]).abs
            dz = (a[2] - b[2]).abs
            span = dx + dy + dz if dx + dy + dz > span
            m = [dx, dy, dz].max
            axis = m if m > axis
          end
          true
        end
        cache[area.key] = ok ? [span, axis].freeze : nil
      end

      def compute_span(space)
        span = 1
        axis = 1
        ids = coord_index[space].values
        closed = ids.each_with_index.all? do |id, i|
          Jobs.checkpoint if (i & 255).zero?
          r = room(id) or next true
          passable_exits(r).all? do |ex|
            t = room(ex.to) or next true
            next false unless t.coords && t.area && room_space(t) == space

            a = r.coords
            b = t.coords
            dx = (a[0] - b[0]).abs
            dy = (a[1] - b[1]).abs
            dz = (a[2] - b[2]).abs
            span = dx + dy + dz if dx + dy + dz > span
            m = dx > dy ? dx : dy
            m = dz if dz > m
            axis = m if m > axis
            true
          end
        end
        closed ? [span, axis].freeze : nil
      end

      private

      def passable_exits(room)
        room.exits.each_value.reject { |ex| ex.secret? || ex.dynamic? }
      end

      # Searches return [came_from, via]: room id => previous room id, and
      # room id => direction taken. Two flat hashes instead of an array per
      # room keep allocations (and garbage collection) low; thousands of
      # NPCs search.
      def bfs(from, to, limit, within = nil, avoid = nil)
        came = { from.id => nil }
        via = {}
        queue = [from]
        head = 0
        while head < queue.size && came.size <= limit
          r = queue[head]
          head += 1
          r.exits.each_value do |ex|
            next if ex.secret? || ex.dynamic? || came.key?(ex.to)

            nxt = room(ex.to) or next
            next if within && !nxt.area.equal?(within) && !nxt.equal?(to)
            next if avoid && blocked?(nxt, avoid)

            came[ex.to] = r.id
            via[ex.to] = ex.direction
            return [came, via] if nxt.equal?(to)

            queue << nxt
          end
        end
        nil
      end

      # h = max(L1 distance / L1 span, largest axis distance / axis span):
      # each part changes by at most 1 per step, so h is consistent and the
      # first time the target leaves the heap its path is a shortest one.
      # (L1 is exact on grids of compass exits, the axis distance on grids
      # with diagonals.) Ties go to the deeper node, which reaches the
      # target sooner on open grids.
      def astar(from, to, limit, span, within = nil, avoid = nil)
        goal = to.coords
        gx = goal[0]
        gy = goal[1]
        gz = goal[2]
        inv1 = 1.0 / span[0]
        inv_axis = 1.0 / span[1]
        came = { from.id => nil }
        via = {}
        cost = { from.id => 0 }
        done = {}
        heap = MinHeap.new
        heap.push(0, from)
        until heap.empty? || done.size > limit
          r = heap.pop
          next if done.key?(r.id)
          return [came, via] if r.equal?(to)

          done[r.id] = true
          g = cost[r.id] + 1
          r.exits.each_value do |ex|
            next if ex.secret? || ex.dynamic? || done.key?(ex.to)

            old = cost[ex.to]
            next if old && old <= g

            nxt = room(ex.to) or next
            next if within && !nxt.area.equal?(within) && !nxt.equal?(to)
            next if avoid && blocked?(nxt, avoid)

            cost[ex.to] = g
            came[ex.to] = r.id
            via[ex.to] = ex.direction
            c = nxt.coords
            dx = (c[0] - gx).abs
            dy = (c[1] - gy).abs
            dz = (c[2] - gz).abs
            m = dx > dy ? dx : dy
            m = dz if dz > m
            a = (dx + dy + dz) * inv1
            b = m * inv_axis
            heap.push(g + (a > b ? a : b) - (g * 1e-9), nxt)
          end
        end
        nil
      end

      def unwind(found, to)
        came, via = found
        dirs = []
        id = to.id
        while (back = came[id])
          dirs << via[id]
          id = back
        end
        dirs.reverse!.freeze
      end

      # Binary min-heap with priorities and items in parallel arrays (no
      # array per entry).
      class MinHeap
        def initialize
          @p = []
          @v = []
        end

        def empty? = @p.empty?
        def size = @p.size
        def peek = @v.first

        def push(priority, item)
          p = @p
          v = @v
          i = p.size
          p << priority
          v << item
          while i.positive?
            parent = (i - 1) >> 1
            break if p[parent] <= priority

            p[i] = p[parent]
            v[i] = v[parent]
            i = parent
          end
          p[i] = priority
          v[i] = item
        end

        # (1.1.2) For queues that leave replaced entries where they are until
        # their time comes: once there may be many, those the block says no to
        # go. Asked again only when the queue has doubled since, so it costs
        # nothing to call after every push. Equal priorities keep their order.
        SLACK = 1024

        def trim
          return if @p.size < ((@trimmed || 0) * 2) + SLACK

          kept = @p.each_index.select { |i| yield @v[i] }.sort_by { |i| [@p[i], i] }
          @p = kept.map { |i| @p[i] }
          @v = kept.map { |i| @v[i] }
          @trimmed = @p.size
        end

        def pop
          p = @p
          v = @v
          top = v.first
          last_p = p.pop
          last_v = v.pop
          n = p.size
          return top if n.zero?

          i = 0
          loop do
            l = (2 * i) + 1
            break if l >= n

            r = l + 1
            m = r < n && p[r] < p[l] ? r : l
            break if p[m] >= last_p

            p[i] = p[m]
            v[i] = v[m]
            i = m
          end
          p[i] = last_p
          v[i] = last_v
          top
        end
      end
    end
  end
end
