# frozen_string_literal: true

module YamiMUD
  # ASCII maps from room connections and optional coordinates.
  #
  # Layout: when rooms have coordinates they are placed exactly (relative to
  # the centre room); otherwise positions are derived by walking exits
  # (north = up, east = right, diagonals, up/down change the floor). Rooms
  # that would land on an occupied cell are left out rather than drawn on
  # top of each other.
  #
  # Players see rooms they have explored, and "?" for rooms next to them
  # they have not visited; builders see everything. Terrain symbols and
  # colours come from terrain definitions.
  module Mapping
    DELTA = {
      "north" => [0, 1, 0], "south" => [0, -1, 0], "east" => [1, 0, 0], "west" => [-1, 0, 0],
      "northeast" => [1, 1, 0], "northwest" => [-1, 1, 0], "southeast" => [1, -1, 0], "southwest" => [-1, -1, 0],
      "up" => [0, 0, 1], "down" => [0, 0, -1]
    }.freeze
    LINK = { [1, 0] => "-", [0, 1] => "|", [1, 1] => "/", [1, -1] => "\\" }.freeze
    # (1.0.0) Unicode lines; one-way exits are drawn faint (dim) in either style.
    ULINK = { "-" => "─", "|" => "│", "/" => "╱", "\\" => "╲" }.freeze
    MAX_RADIUS = 12
    MAX_ROOMS = 2000

    class Renderer
      def initialize(world, unicode: false, legend: true)
        @world = world
        @unicode = unicode
        @show_legend = legend
      end

      # (1.0.0) A small map for beside the room (display map on): radius 2,
      # no title, a one-line legend; the same exploration and visibility.
      def minimap(room, viewer: nil, radius: 2, builder: false)
        placed = layout(room, radius: radius, viewer: viewer, builder: builder)
        render(placed, centre: room, z: placed[room.id][2], viewer: viewer, builder: builder, radius: radius, title: nil)
      end

      # Map around `room` (radius in rooms) on floor `floor` (relative to the
      # room). `viewer` decides what is known; builder: true shows all.
      def local_map(room, viewer: nil, radius: 4, floor: 0, builder: false)
        radius = radius.clamp(1, MAX_RADIUS)
        placed = layout(room, radius: radius, viewer: viewer, builder: builder)
        z0 = placed[room.id][2] + floor
        render(placed, centre: room, z: z0, viewer: viewer, builder: builder, radius: radius,
                       title: "#{room.area&.name || 'Map'}#{floor.zero? ? '' : " (floor #{floor.positive? ? '+' : ''}#{floor})"}")
      end

      # Whole area (live or a draft) on one floor (z), for builders.
      def area_map(area, z: 0)
        start = area.rooms.values.min_by(&:id) or return "(no rooms)"
        lookup = ->(id) { area.rooms[id] || @world.room(id) }
        placed = layout(start, radius: MAX_RADIUS * 4, builder: true, lookup: lookup, only_area: area)
        unplaced = area.rooms.size - placed.size
        out = render(placed, centre: nil, z: z, builder: true, radius: nil, title: "#{area.name} (#{area.key}), floor #{z}",
                             lookup: lookup)
        unplaced.positive? ? "#{out}\n{dim}#{unplaced} room(s) could not be placed (overlapping layout, or unreachable).{x}" : out
      end

      # Positions {room_id => [x, y, z]} by breadth-first walk.
      def layout(start, radius:, viewer: nil, builder: false, lookup: nil, only_area: nil)
        lookup ||= ->(id) { @world.room(id) }
        pos = { start.id => [0, 0, 0] }
        taken = { [0, 0, 0] => start.id }
        queue = [[start, 0]]
        origin = start.coords
        until queue.empty? || pos.size >= MAX_ROOMS
          room, dist = queue.shift
          next if dist >= radius

          room.exits.each_value do |ex|
            next if pos.key?(ex.to)
            next unless builder || visible?(room, ex, viewer)

            nxt = lookup.(ex.to) or next
            next if only_area && nxt.area&.key != only_area.key && !only_area.rooms.key?(nxt.id)

            p = if origin && nxt.coords && same_space?(start, nxt)
                  [nxt.coords[0] - origin[0], nxt.coords[1] - origin[1], nxt.coords[2] - origin[2]]
                elsif (d = DELTA[ex.direction])
                  cur = pos[room.id]
                  [cur[0] + d[0], cur[1] + d[1], cur[2] + d[2]]
                end
            next unless p && !taken.key?(p)

            pos[nxt.id] = p
            taken[p] = nxt.id
            queue << [nxt, dist + 1]
          end
        end
        pos.transform_values(&:freeze)
      end

      private

      def same_space?(a, b)
        return true if a.area.equal?(b.area)

        a.area && b.area && @world.map_space(a.area) == @world.map_space(b.area)
      end

      # (1.0.0) expired exits are gone for everyone, as in the room's exit list
      def visible?(room, ex, viewer)
        return false if ex.respond_to?(:expired?) && ex.expired?
        return !ex.concealed? unless viewer

        @world.exit_visible?(room, ex, viewer)
      end

      # (1.0.0) The exits of a room this viewer may know of: every one for
      # builders, otherwise only those they can see (never hidden ones, and
      # secret ones only once found). Vertical symbols, two-way links and
      # the legend all ask this, so none of them gives a concealed exit away.
      def seen_exits(room, viewer, builder)
        return room.exits if builder

        room.exits.select { |_, ex| visible?(room, ex, viewer) }
      end

      def known?(id, viewer, builder)
        builder || !viewer.is_a?(Character) || viewer.explored?(id)
      end

      def render(placed, centre:, z:, viewer: nil, builder: false, radius: nil, title: "Map", lookup: nil)
        floor = placed.select { |_, p| p[2] == z }
        return "#{title}\n(nothing mapped on this floor)".strip if floor.empty?

        # Players: explored rooms, plus unexplored rooms adjacent to explored ones as "?".
        visible = floor.select do |id, _|
          known?(id, viewer, builder) || floor_neighbours(id, placed).any? { |n| known?(n, viewer, builder) }
        end
        xs = visible.values.map { |p| p[0] }
        ys = visible.values.map { |p| p[1] }
        minx, maxx = xs.minmax
        miny, maxy = ys.minmax
        if radius
          minx = [minx, -radius].max
          maxx = [maxx, radius].min
          miny = [miny, -radius].max
          maxy = [maxy, radius].min
        end
        w = ((maxx - minx) * 2) + 1
        h = ((maxy - miny) * 2) + 1
        return "#{title}\n(map too large; use a smaller radius)" if w * h > 40_000

        grid = Array.new(h) { Array.new(w, " ") }
        cell = ->(x, y) { [(x - minx) * 2, (maxy - y) * 2] }
        lookup ||= ->(id) { @world.room(id) }
        legend = {}
        visible.each do |id, (x, y, _)|
          next unless x.between?(minx, maxx) && y.between?(miny, maxy)

          room = lookup.(id)
          cx, cy = cell.(x, y)
          known = known?(id, viewer, builder)
          grid[cy][cx] = if centre && id == centre.id
                           "{bwhite}@{x}"
                         elsif !known
                           "{dim}?{x}"
                         else
                           symbol(room, legend, viewer, builder)
                         end
          next unless known && room

          room.exits.each_value do |ex|
            tp = placed[ex.to] or next
            next unless tp[2] == z && (builder || visible?(room, ex, viewer))

            dx = tp[0] - x
            dy = tp[1] - y
            next unless dx.abs <= 1 && dy.abs <= 1 && !(dx.zero? && dy.zero?)

            lx = cx + dx
            ly = cy - dy
            next unless ly.between?(0, h - 1) && lx.between?(0, w - 1)

            ch = LINK[[dx.abs, dy.abs]] || "/"
            ch = (dx * dy).positive? ? "/" : "\\" if dx.abs == 1 && dy.abs == 1
            ch = ULINK[ch] || ch if @unicode
            back = (t = lookup.(ex.to)) && seen_exits(t, viewer, builder).values.any? { |b| b.to == id }
            ch = "{dim}#{ch}{x}" if ex.closed? || !back # (closed, or one way)
            grid[ly][lx] = ch if grid[ly][lx] == " "
          end
        end
        lines = (title ? ["{bwhite}#{title}{x}"] : []) + grid.map { |row| row.join.rstrip }
        lines << legend_line(legend, centre, placed, builder, viewer) if @show_legend || title.nil?
        lines.join("\n")
      end

      def floor_neighbours(id, placed)
        p = placed[id]
        placed.select { |_, q| q[2] == p[2] && (q[0] - p[0]).abs <= 1 && (q[1] - p[1]).abs <= 1 }.keys - [id]
      end

      def symbol(room, legend, viewer = nil, builder = true)
        return "{dim}#{'#'}{x}" unless room

        t = @world.terrain(room.attrs["terrain"] || (room.world ? @world.env(room)["terrain"] : room.area&.env&.[]("terrain")) || "default")
        legend[t.symbol] ||= t.name
        ways = seen_exits(room, viewer, builder)
        vertical = ways.key?("up") || ways.key?("down")
        sym = t.symbol
        # (1.0.0) known landmarks (a room flagged landmark) stand out; rooms
        # with a way up or down show which in Unicode
        if room.flag?("landmark")
          legend[@unicode ? "◆" : "*"] ||= "landmark"
          return "{byellow}#{@unicode ? '◆' : '*'}{x}"
        end
        if vertical && @unicode
          up = ways.key?("up")
          down = ways.key?("down")
          sym = up && down ? "↕" : (up ? "▲" : "▼")
          legend[sym] ||= up && down ? "up and down" : (up ? "way up" : "way down")
        end
        color = vertical ? "bwhite" : t.color
        color ? "{#{color}}#{sym}{x}" : sym
      end

      def legend_line(legend, centre, _placed, builder, viewer)
        parts = []
        parts << "{bwhite}@{x} you" if centre
        legend.each { |sym, name| parts << "#{sym} #{name.downcase}" }
        parts << "? unexplored" if centre
        if centre
          vert = %w[up down].select { |d| seen_exits(centre, viewer, builder).key?(d) }
          parts << "exits #{vert.join('/')} here (map floor +1/-1)" unless vert.empty?
        end
        "{dim}#{parts.join(', ')}{x}"
      end
    end
  end
end
