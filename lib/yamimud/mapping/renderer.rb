# frozen_string_literal: true

module YamiMUD
  module Mapping
    # Maps drawn with characters.
    #
    # Players see the rooms on their map (Mapping::Knowledge) and "?" where a
    # way they can see leads somewhere they have not been; builders see
    # everything. Terrain symbols and colors come from terrain definitions,
    # markers from marker types. Everything a color says is also said by a
    # character or in the legend, and with unicode: false only ASCII is used.
    #
    # compact    one character per room and one per way: "@-.-$"
    # expanded   "[@]--[.]--[$]", with doors, one-way arrows and stairs
    # text       sentences, for screen readers (Mapping::Text)
    class Renderer
      # A room as the layout sees it: coordinates only where they count.
      Cell = Struct.new(:id, :coords)
      ARROWS = { [1, 0] => ">", [-1, 0] => "<", [0, 1] => "^", [0, -1] => "v" }.freeze
      UARROWS = { [1, 0] => "→", [-1, 0] => "←", [0, 1] => "↑", [0, -1] => "↓", [1, 1] => "↗", [-1, 1] => "↖", [1, -1] => "↘", [-1, -1] => "↙" }.freeze
      LONGEST_LINK = 8
      # A way into another area: [ASCII, Unicode].
      AWAY = { [1, 0] => ["=", "═"], [0, 1] => [":", "║"] }.freeze

      # mapping: the Mapping::System, whose rules say what a player knows and
      # which markers they see (without it: explored rooms, no markers).
      # width: columns of the screen. route: room ids to point out, the last
      # one the destination. marks: false leaves markers out. places: the
      # Mapping::System where only its rooms' places are wanted (builders' maps).
      def initialize(world, unicode: false, legend: true, mapping: nil, style: "compact", width: nil, route: nil, marks: true, places: mapping)
        @world = world
        @unicode = unicode
        @show_legend = legend
        @mapping = mapping
        @places = places
        @expanded = style.to_s == "expanded"
        @width = width && width >= 20 ? width : nil
        @route = route && !route.empty? ? route.to_h { |id| [id, true] } : nil
        @goal = route&.last
        @marks = marks && !mapping.nil?
      end

      # A small map for beside the room (display map on): radius 2,
      # no title, a one-line legend; the same exploration and visibility.
      def minimap(room, viewer: nil, radius: 2, builder: false)
        around(room, viewer, builder, radius, 0, nil)
      end

      # Map around `room` (radius in rooms) on floor `floor` (relative to the
      # room). `viewer` decides what is known; builder: true shows all.
      def local_map(room, viewer: nil, radius: 4, floor: 0, builder: false)
        around(room, viewer, builder, fit(radius.clamp(1, MAX_RADIUS)), floor,
               "#{room.area&.name || 'Map'}#{floor.zero? ? '' : " (floor #{floor.positive? ? '+' : ''}#{floor})"}")
      end

      # An area on one floor (z): all of it for builders (live or a draft),
      # what they know of it for a player. centre: the room to keep in view
      # when it is wider than the screen.
      def area_map(area, z: 0, viewer: nil, builder: true, centre: nil, space: nil, only: nil, title: nil)
        lookup = ->(id) { area.rooms[id] || @world.room(id) }
        rooms = area.rooms.values
        rooms = rooms.select { |r| known?(r, viewer, false) } unless builder
        rooms = rooms.select { |r| @world.room_space(r) == space } if space
        rooms = rooms.select(&only) if only
        return builder ? "(no rooms)" : "You know nothing of #{area.name}." if rooms.empty?

        space ||= @world.room_space(centre && rooms.include?(centre) ? centre : rooms.min_by(&:id))
        placed = place(rooms.to_h { |r| [r.id, r] }, viewer, builder, space, start: rooms.min_by(&:id).id, only_space: !builder)
        title ||= builder ? "#{area.name} (#{area.key}), floor #{z}" : "#{area.name}, #{floor_name(space, z)}"
        render(placed, lookup, viewer, builder, centre: centre, z: z, title: title)
      end

      # Positions {room id => [x, y, z]}, the start at [0, 0, 0] (rooms the
      # viewer knows of, at most `radius` ways from it).
      def layout(start, radius:, viewer: nil, builder: false, lookup: nil, only_area: nil)
        lookup ||= ->(id) { @world.room(id) }
        rooms = near(start, radius, viewer, builder, lookup, only_area)
        relative(place(rooms, viewer, builder, @world.room_space(start), start: start.id), start.id)
      end

      private

      # The widest radius the screen has room for.
      def fit(radius)
        return radius unless @width

        r = radius
        r -= 1 while r > 1 && columns((r * 2) + 1) > @width
        r
      end

      def columns(cells) = @expanded ? (cells * 5) - 2 : (cells * 2) - 1

      def around(room, viewer, builder, radius, floor, title)
        lookup = ->(id) { @world.room(id) }
        @around = room
        rooms = near(room, radius, viewer, builder, lookup, nil)
        placed = place(rooms, viewer, builder, @world.room_space(room), start: room.id)
        only_what_fits(placed, rooms, viewer, builder, room) if place_of(room)
        c = placed[room.id]
        render(placed, lookup, viewer, builder, centre: room, z: c[2] + floor, title: title,
                                                window: [c[0] - radius, c[1] - radius, c[0] + radius, c[1] + radius])
      end

      # {id => room} within `radius` ways, breadth first.
      def near(start, radius, viewer, builder, lookup, only_area)
        found = { start.id => start }
        queue = [[start, 0]]
        until queue.empty? || found.size >= MAX_ROOMS
          room, dist = queue.shift
          next if dist >= radius

          ways(room, viewer, builder).each do |ex|
            next if found.key?(ex.to)

            nxt = lookup.(ex.to) or next
            next unless known?(nxt, viewer, builder)
            next if only_area && nxt.area&.key != only_area.key && !only_area.rooms.key?(nxt.id)

            found[nxt.id] = nxt
            queue << [nxt, dist + 1]
          end
        end
        found
      end

      # A Layout of the rooms. Coordinates count only in the space of the map;
      # rooms of another space are placed by the ways that lead to them.
      def place(rooms, viewer, builder, space, start:, only_space: false)
        cells = rooms.to_h { |id, r| [id, Cell.new(id, (at = place_of(r)) && @world.room_space(r) == space ? at : nil)] }
        # (a start without a place of its own beside one that has one is put there)
        cells.each_value { |c| c.coords = nil } if !only_space && cells[start] && cells[start].coords.nil? && ways(rooms[start], viewer, builder).none? { |ex| cells[ex.to]&.coords && DELTA[ex.direction] }
        Layout.new(cells, exits_of: ->(c) { ways(rooms[c.id], viewer, builder).map { |ex| [ex.direction, ex.to] } }).build(start: [start])
      end

      # (1.2.0) Where the rooms around have places of their own, those of the next
      # areas are drawn as far as they fit beside them in their true direction.
      # The others are on their own area's map, not squeezed in here.
      def only_what_fits(layout, rooms, viewer, builder, centre)
        space = @world.room_space(centre)
        mine, beyond = rooms.values.select { |r| layout.key?(r.id) }.partition { |r| @world.room_space(r) == space }
        return if beyond.empty?

        seen = mine.to_h { |r| [r.id, true] }
        until mine.empty?
          r = mine.shift
          ways(r, viewer, builder).each do |ex|
            d = DELTA[ex.direction]
            next if seen.key?(ex.to) || d.nil? || !layout.key?(ex.to) || layout.moved.key?(ex.to)
            next unless d[2].zero? ? straight?(layout[r.id], layout[ex.to], d) && layout[ex.to][2] == layout[r.id][2] : layout[ex.to][0, 2] == layout[r.id][0, 2]

            seen[ex.to] = true
            mine << rooms[ex.to]
          end
        end
        layout.leave_out(beyond.map(&:id).reject { |id| seen.key?(id) })
      end

      def place_of(room) = @places ? @places.place_of(room) : room.coords

      def relative(layout, id)
        o = layout[id]
        layout.pos.transform_values { |p| [p[0] - o[0], p[1] - o[1], p[2] - o[2]].freeze }
      end

      # The ways of a room this viewer may know of: every one for builders,
      # otherwise only those they can see. Vertical symbols, two-way links
      # and the legend all ask this, so none of them gives a concealed exit away.
      def ways(room, viewer, builder)
        return room.exits.values if builder
        return (@ways ||= {})[room.id] ||= @mapping.ways(viewer, room) if @mapping # (one drawing asks several times)

        room.exits.values.select do |ex|
          next false if ex.expired?

          viewer ? @world.exit_visible?(room, ex, viewer) : !ex.concealed?
        end
      end

      def known?(room, viewer, builder)
        return true if builder || !viewer.is_a?(Character) || viewer.room.equal?(room)

        @mapping ? @mapping.known?(viewer, room) : viewer.explored?(room.id)
      end

      def floor_name(space, z) = @mapping ? @mapping.space(space).floor_name(z).downcase : "floor #{z}"

      # -- drawing ----------------------------------------------------------------------------------

      def render(layout, lookup, viewer, builder, centre:, z:, title:, window: nil)
        floor = layout.pos.select { |_, p| p[2] == z }
        minx, miny, maxx, maxy = window
        if window
          floor = floor.select { |_, p| p[0].between?(minx, maxx) && p[1].between?(miny, maxy) }
        end
        return "#{"{bwhite}#{title}{x}" if title}\n(nothing mapped on this floor)".strip if floor.empty?

        stubs = {}
        floor.each_key do |id|
          room = lookup.(id) or next
          ways(room, viewer, builder).each do |ex|
            d = DELTA[ex.direction]
            next unless d && d[2].zero? && !layout.key?(ex.to)

            to = lookup.(ex.to)
            # (beyond the edge of the map, or not known)
            next if to.nil? || known?(to, viewer, builder)

            c = layout[id]
            at = [c[0] + d[0], c[1] + d[1]]
            next if layout.at([*at, z]) || (window && !(at[0].between?(minx, maxx) && at[1].between?(miny, maxy)))

            (stubs[at] ||= []) << [id, [d[0], d[1]]]
          end
        end
        points = floor.values.map { |p| [p[0], p[1]] } + stubs.keys
        minx, maxx = points.map(&:first).minmax
        miny, maxy = points.map(&:last).minmax
        minx, maxx, cut = squeeze(minx, maxx, centre && layout[centre.id]&.first)
        return "#{title}\n(map too large; use a smaller radius)" if (maxx - minx + 1) * (maxy - miny + 1) > 20_000

        @legend = {}
        grid = Grid.new(minx, miny, maxx, maxy, @expanded)
        floor.each do |id, (x, y, _)|
          next unless x.between?(minx, maxx)

          room = lookup.(id)
          draw_room(grid, x, y, room, viewer, builder, centre)
          next unless room

          ways(room, viewer, builder).each { |ex| draw_way(grid, layout, lookup, room, ex, viewer, builder, z) }
        end
        stubs.each do |(x, y), froms|
          next unless x.between?(minx, maxx)

          grid.room(x, y, "?", "dim")
          @unknown = true
          froms.each { |id, d| (c = layout[id]) && grid.link(c[0], c[1], d[0], d[1], line(d), nil) }
        end
        lines = (title ? ["{bwhite}#{title}{x}"] : []) + grid.lines
        lines << "{dim}(only part of it fits; turn or widen the screen for more){x}" if cut && title
        lines << legend_line(centre, viewer, builder, stubs.any?) if @show_legend || title.nil?
        lines.concat(notes(layout, lookup, viewer, builder, z, floor)) if title
        lines.join("\n")
      end

      # Keeps the map as wide as the screen, around the player.
      def squeeze(minx, maxx, at)
        return [minx, maxx, false] unless @width

        most = @expanded ? (@width + 2) / 5 : (@width + 1) / 2
        return [minx, maxx, false] if maxx - minx + 1 <= most

        at ||= (minx + maxx) / 2
        from = (at - (most / 2)).clamp(minx, maxx - most + 1)
        [from, from + most - 1, true]
      end

      def draw_room(grid, x, y, room, viewer, builder, centre)
        if centre && room && room.id == centre.id
          return grid.room(x, y, "@", "bwhite", stairs: beside(room, viewer, builder))
        end
        sym, color = symbol(room, viewer, builder)
        if @route && room && @route.key?(room.id)
          color = "bgreen"
          sym = @unicode ? "✚" : "X" if room.id == @goal
          @legend[room.id == @goal ? sym : "green"] ||= room.id == @goal ? "destination" : "the route"
        end
        grid.room(x, y, sym, color, stairs: beside(room, viewer, builder))
      end

      # [character, color]
      def symbol(room, viewer, builder)
        return ["#", "dim"] unless room
        return ["?", "white"] if @mapping&.dim?(viewer, room) && note_legend("?", "dark or unexplored")

        if @marks && (m = mark_of(room, viewer))
          return m
        end
        t = @world.terrain(room.attrs["terrain"] || (room.world ? @world.env(room)["terrain"] : room.area&.env&.[]("terrain")) || "default")
        # known landmarks (a room flagged landmark) stand out; rooms
        # with a way up or down show which in Unicode
        if room.flag?("landmark")
          s = @unicode ? "◆" : "*"
          note_legend(s, "landmark")
          return [s, "byellow"]
        end
        vert = stairs(room, viewer, builder)
        if vert && @unicode && !@expanded
          sym = { "up" => "▲", "down" => "▼", "both" => "↕" }[vert]
          note_legend(sym, { "up" => "way up", "down" => "way down", "both" => "up and down" }[vert])
          return [sym, "bwhite"]
        end
        note_legend(t.symbol, t.name)
        closed = viewer.is_a?(Character) && !builder && @mapping&.closed?(viewer, room)
        note_legend("dim", "you may not enter") if closed
        [t.symbol, closed ? "dim" : (vert ? "bwhite" : t.color)]
      end

      # The player's own mark first, then what stands there.
      def mark_of(room, viewer)
        return nil unless viewer.is_a?(Character)

        @own ||= @mapping.marks(viewer).to_h { |r, n, _| [r.id, n] }
        if (name = @own[room.id])
          (@own_names ||= []) << name
          note_legend("M", "your marker")
          return ["M", Schema::PERSONAL["color"]]
        end
        m = @mapping.markers_at(viewer, room).reject { |x| x.kind == "landmark" }.first or return nil
        type = @mapping.defs.marker_type(m.kind)
        note_legend(type["symbol"], type.name)
        [type["symbol"], type["color"]]
      end

      def note_legend(sym, name) = (@legend[sym] ||= name)

      # (drawn beside the room on an expanded map: the legend says what it is)
      def beside(room, viewer, builder)
        way = stairs(room, viewer, builder)
        @stairs_drawn = true if way
        way
      end

      def stairs(room, viewer, builder)
        return nil unless room

        dirs = ways(room, viewer, builder).map(&:direction)
        up = dirs.include?("up")
        down = dirs.include?("down")
        up && down ? "both" : (up ? "up" : (down ? "down" : nil))
      end

      def line(d)
        ch = LINK[[d[0].abs, d[1].abs]] || "/"
        ch = (d[0] * d[1]).positive? ? "/" : "\\" if d[0].abs == 1 && d[1].abs == 1
        @unicode ? ULINK[ch] || ch : ch
      end

      def draw_way(grid, layout, lookup, room, ex, viewer, builder, z)
        a = layout[room.id]
        b = layout[ex.to] or return
        return unless b[2] == z

        dx = b[0] - a[0]
        dy = b[1] - a[1]
        long = [dx.abs, dy.abs].max
        return if long.zero? || long > LONGEST_LINK || !(dx.zero? || dy.zero? || dx.abs == dy.abs)
        return if long > 1 && DELTA[ex.direction].nil? # (a ferry is not a road)

        step = [dx <=> 0, dy <=> 0]
        return if (1...long).any? { |i| layout.at([a[0] + (step[0] * i), a[1] + (step[1] * i), z]) }

        to = lookup.(ex.to)
        back = to && ways(to, viewer, builder).any? { |w| w.to == room.id }
        ch = line(step)
        color = nil
        if !back
          color = "dim" # (one way; an arrow where there is room for one)
          if @expanded || (!@unicode && ARROWS[step])
            ch = @unicode ? UARROWS[step] : (ARROWS[step] || ch)
            note_legend(ch, "one way") if ARROWS[step] || @unicode
          end
        elsif ex.closed?
          color = "dim"
          if @expanded
            ch = "+"
            note_legend("+", "closed door")
          end
        elsif to.area && room.area && to.area.key != room.area.key
          color = "bmagenta"
          ch = AWAY[step.map(&:abs)]&.[](@unicode ? 1 : 0) || ch
          note_legend(ch, "into another area")
        end
        (0...long).each { |i| grid.link(a[0] + (step[0] * i), a[1] + (step[1] * i), step[0], step[1], i.zero? || color != "dim" ? ch : line(step), color, first: i.zero?) }
        (1...long).each { |i| grid.past(a[0] + (step[0] * i), a[1] + (step[1] * i), step[1].zero?, line(step), color) }
      end

      # -- legend --------------------------------------------------------------------------------------

      def legend_line(centre, viewer, builder, unknown)
        parts = []
        parts << "@ you" if centre
        @legend.group_by(&:last).each { |name, l| parts << "#{l.map { |sym, _| sym == 'dim' ? 'faint' : sym }.join(' ')} #{name.downcase}" }
        parts << "? unexplored" if unknown || centre
        parts << "beside a room: ^ up, v down, % both" if @expanded && @stairs_drawn
        if centre
          vert = ways(centre, viewer, builder).map(&:direction) & %w[up down]
          parts << "exits #{vert.sort.reverse.join('/')} here (map floor +1/-1)" unless vert.empty?
        end
        "{dim}#{wrap(parts.join('; '))}{x}"
      end

      def wrap(text)
        return text unless @width

        ANSI.strip(text) == text ? text.scan(/\S.{0,#{@width - 2}}(?=\s|\z)|\S+/).join("\n") : text
      end

      # What the drawing cannot show as it is: rooms put beside their proper
      # place, and named or crooked ways.
      def notes(layout, lookup, viewer, builder, z, floor)
        out = []
        moved = layout.moved.keys.select { |id| floor.key?(id) }
        unless moved.empty?
          names = moved.first(4).map { |id| label(lookup.(id), viewer) }.uniq
          out << "{dim}Not in their true place, for want of room: #{names.join(', ')}#{" and #{moved.size - names.size} more" if moved.size > names.size}.{x}"
        end
        odd = []
        here = @around && place_of(@around) ? @world.room_space(@around) : nil
        floor.each_key do |id|
          room = lookup.(id) or next
          next if here && @world.room_space(room) != here
          ways(room, viewer, builder).each do |ex|
            d = DELTA[ex.direction]
            next unless (to = lookup.(ex.to)) && known?(to, viewer, builder) && !(d && d[2] != 0)
            next if d && (layout[ex.to].nil? || (layout[ex.to][2] == z && straight?(layout[id], layout[ex.to], d)))

            odd << "#{ex.direction} from #{label(room, viewer)} to #{label(to, viewer)}"
          end
        end
        out << "{dim}Other ways: #{odd.first(5).join('; ')}#{"; and #{odd.size - 5} more" if odd.size > 5}.{x}" unless odd.empty?
        out
      end

      # Does b lie from a exactly in the direction d?
      def straight?(a, b, d)
        x = b[0] - a[0]
        y = b[1] - a[1]
        n = [x.abs, y.abs].max
        n.positive? && x == d[0] * n && y == d[1] * n
      end

      def label(room, viewer) = room.nil? ? "?" : (@mapping ? @mapping.label(viewer, room) : ANSI.strip(room.name))

      # The characters. y grows upwards on the map and downwards here.
      class Grid
        STAIRS = { "up" => "^", "down" => "v", "both" => "%" }.freeze

        def initialize(minx, miny, maxx, maxy, expanded)
          @minx = minx
          @maxy = maxy
          @expanded = expanded
          @w = expanded ? ((maxx - minx + 1) * 5) : ((maxx - minx + 1) * 2)
          @h = ((maxy - miny + 1) * 2)
          @rows = Array.new(@h) { Array.new(@w, " ") }
        end

        def put(row, col, char, color, over: true)
          return unless row.between?(0, @h - 1) && col.between?(0, @w - 1)
          return if !over && @rows[row][col] != " "

          @rows[row][col] = color ? "{#{color}}#{char}{x}" : char
        end

        def room(x, y, char, color, stairs: nil)
          row = (@maxy - y) * 2
          col = (x - @minx) * (@expanded ? 5 : 2)
          return put(row, col, char, color) unless @expanded

          put(row, col, "[", nil)
          put(row, col + 1, char, color)
          put(row, col + 2, stairs ? STAIRS[stairs] : "]", stairs ? "bwhite" : nil)
        end

        # Half a link: from the room at (x, y) towards (dx, dy). A two-way
        # link is drawn by both of its ends; what is there already stays.
        def link(x, y, dx, dy, char, color, first: true)
          row = ((@maxy - y) * 2) - dy
          unless @expanded
            put(row, ((x - @minx) * 2) + dx, char, color, over: false)
            return
          end
          col = (x - @minx) * 5
          if dy.zero?
            from = dx.positive? ? col + 3 : col - 2
            put(row, from, char, color, over: false)
            put(row, from + 1, char, color, over: false)
          elsif dx.zero? then put(row, col + 1, char, color, over: false)
          else put(row, dx.positive? ? col + 3 : col - 1, char, color, over: false)
          end
          first
        end

        # A long way goes on through a place where no room is.
        def past(x, y, level, char, color)
          row = (@maxy - y) * 2
          return put(row, (x - @minx) * 2, char, color, over: false) unless @expanded

          col = (x - @minx) * 5
          (level ? [col, col + 1, col + 2] : [col + 1]).each { |c| put(row, c, char, color, over: false) }
        end

        def lines = @rows.map { |r| r.join.rstrip }.tap { |l| l.pop while l.last == "" }
      end
    end
  end
end
