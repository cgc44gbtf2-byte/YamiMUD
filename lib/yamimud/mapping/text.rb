# frozen_string_literal: true

module YamiMUD
  module Mapping
    # What the map, route and travel commands say (mixed into
    # Mapping::System). Laid out with Presentation::Format, so it follows the
    # player's theme, width, character set and screen reader.
    module Text
      STYLES = %w[compact expanded text].freeze

      def format_for(char) = @engine.presentation.format_for(char)

      def map_style(char, f = format_for(char))
        s = char.setting("map_style")
        return s if STYLES.include?(s)

        f.sr? ? "text" : "compact"
      end

      def renderer(char, f, style: nil)
        j = @journeys[char]
        route = j&.route && !%i[none stopped arrived].include?(j.state) ? j.route.steps.drop(j.index).map { |s| s.to.id } : nil
        Renderer.new(world, unicode: f.style.unicode, mapping: self, style: style || map_style(char, f), width: f.width, route: route)
      end

      # The map around the character.
      def around_text(char, radius: nil, floor: 0, builder: false, style: nil)
        f = format_for(char)
        look_around(char, char.room)
        style ||= map_style(char, f)
        return describe_text(char, f) if style == "text" && floor.zero?

        renderer(char, f, style: style).local_map(char.room, viewer: char, radius: radius || (style == "expanded" ? 5 : 6), floor: floor, builder: builder)
      end

      # An area they know, on one floor.
      def area_text(char, area, z: nil, style: nil, only: nil, title: nil)
        f = format_for(char)
        here = char.room.area.equal?(area) ? char.room : nil
        rooms = known_in(char, area)
        rooms = rooms.select(&only) if only
        raise ValidationError, "You know nothing of that place." if rooms.empty?

        layout = layout_of(char, area)
        z ||= here && layout[here.id] ? layout[here.id][2] : rooms.map { |r| layout[r.id] ? layout[r.id][2] : 0 }.tally.max_by(&:last)[0]
        space = here && rooms.include?(here) ? space_id(here) : rooms.map { |r| space_id(r) }.tally.max_by(&:last)[0]
        style ||= map_style(char, f)
        return area_list_text(char, area, rooms, f) if style == "text"

        out = [renderer(char, f, style: style).area_map(area, z: z, viewer: char, builder: false, centre: here, space: space, only: only, title: title)]
        floors = rooms.select { |r| space_id(r) == space }.filter_map { |r| layout[r.id]&.[](2) }.uniq.sort
        out << f.hint("Floors you know here: #{floors.map { |n| "#{n} (#{space(space).floor_name(n)})" }.join(', ')}. 'map floor <number>' shows another.") if floors.size > 1
        others = rooms.map { |r| space_id(r) }.uniq - [space]
        out << f.hint("Part of this area is on another map: #{others.map { |s| space(s).name }.join(', ')}.") unless others.empty?
        out << f.hint("#{rooms.size} room#{'s' unless rooms.size == 1} known. Lines give the way, letters what stands there: 'map legend'.")
        out.join("\n")
      end

      def area_list_text(char, area, rooms, f)
        rows = rooms.sort_by { |r| label(char, r) }.first(60).map do |r|
          [label(char, r), room_state_words(char, r), markers_at(char, r).first(3).map { |m| marker_name(m.kind) }.join(", ")]
        end
        f.lines(f.header("#{area.name}: rooms you know"), f.table(rows, headers: %w[Room State Has]), rooms.size > 60 ? f.hint("and #{rooms.size - 60} more; 'map find <word>' searches them") : nil)
      end

      def room_state_words(char, room)
        { "here" => "you are here", "visited" => "visited", "learned" => "not visited yet", "closed" => "you may not enter" }[state(char, room)] || "unknown"
      end

      # The map in sentences: every way out, then what is further on.
      def describe_text(char, f)
        room = char.room
        s = space(space_id(room))
        where = [where_text(room), layer(layer_id(room)).name.downcase, (z = floor(room)) ? s.floor_name(z).downcase : nil].compact.join(", ")
        lines = ["You are at #{label(char, room)} (#{where})."]
        list = ways(char, room)
        lines << "There is no way out that you can see." if list.empty?
        list.sort_by { |ex| Directions::LIST.index(ex.direction) || 99 }.each { |ex| lines << "#{ex.direction.capitalize}: #{way_words(char, room, ex)}" }
        far = beyond(char, room, 3)
        unless far.empty?
          lines << "Further on:"
          far.first(20).each { |r, path| lines << "#{label(char, r)}: #{directions_text(path)}.#{" #{markers_at(char, r).first(2).map { |m| m.name == plain(r) ? marker_name(m.kind) : m.name }.uniq.join(', ')}." unless markers_at(char, r).empty?}" }
        end
        lines << "Type 'travel <place>' to go to a place you know."
        f.lines(*lines)
      end

      def way_words(char, room, ex)
        to = world.room(ex.to)
        out = to && known?(char, to) ? label(char, to) : "a place you have not been to"
        extra = []
        extra << "closed door" if ex.closed?
        extra << "one way" if ex.one_way? && to && known?(char, to)
        if to && known?(char, to)
          extra << "in #{ANSI.strip(to.area.name)}" unless to.area.equal?(room.area)
          extra << "you may not enter" if closed?(char, to)
          extra.concat(markers_at(char, to).first(2).map { |m| marker_name(m.kind).downcase })
        end
        "#{out}#{" (#{extra.join(', ')})" unless extra.empty?}."
      end

      # Known rooms two to `max` ways on: [[room, directions], ...].
      def beyond(char, room, max)
        seen = { room.id => [] }
        queue = [room]
        while (r = queue.shift)
          path = seen[r.id]
          next if path.size >= max

          ways(char, r).each do |ex|
            to = world.room(ex.to)
            next if to.nil? || seen.key?(to.id) || !known?(char, to)

            seen[to.id] = path + [ex.direction]
            queue << to
          end
        end
        seen.select { |_, p| p.size > 1 }.map { |id, p| [world.room(id), p] }
      end

      # "3 north, east, climb"
      def directions_text(dirs)
        dirs.chunk_while { |a, b| a == b }.map { |l| l.size > 1 ? "#{l.size} #{l.first}" : l.first }.join(", ")
      end

      # -- the world as they know it -------------------------------------------------------------------

      def world_text(char)
        f = format_for(char)
        areas = known_areas(char)
        return "You have not explored anywhere yet." if areas.empty?

        zones = known_zones(char, areas)
        names = levels.to_h
        lines = []
        walk = lambda do |parent, depth|
          zones.select { |z| z["parent"] == parent }.each do |z|
            lines << "#{'  ' * depth}#{f.c(:label, z['name'])} #{f.c(:dim, "(#{(names[z['level']] || z['level']).downcase})")}"
            walk.(z["key"], depth + 1)
            areas.keys.select { |a| a.parent == z["key"] }.sort_by(&:name).each { |a| lines << area_line(char, a, areas[a], depth + 1, f) }
          end
        end
        roots = zones.map { |z| z["parent"] }.uniq.reject { |p| zones.any? { |z| z["key"] == p } }
        roots.each { |r| walk.(r, 0) }
        loose = areas.keys.reject { |a| a.parent && world.geography.key?(a.parent) }
        lines << f.c(:label, "Elsewhere") if lines.any? && loose.any?
        loose.sort_by(&:name).each { |a| lines << area_line(char, a, areas[a], lines.any? ? 1 : 0, f) }
        links = area_links(char, areas)
        ways = links.uniq { |a, _, b, *| [a, b].sort }.first(30).map { |a, d, b, _, _, one| "#{ANSI.strip(world.areas[a].name)} #{one ? 'to' : 'and'} #{ANSI.strip(world.areas[b].name)} (#{d})" }
        f.lines(f.header("The world you know", "#{areas.size} area#{'s' unless areas.size == 1}"), *lines, ways.empty? ? nil : f.subheader("Ways between them"), *(ways.empty? ? [] : f.list(ways)),
                f.hint("'map area <name>' shows one of them, 'travel <name>' takes you there."))
      end

      def area_line(char, area, count, depth, _f)
        here = char.room.area.equal?(area) ? ", you are here" : ""
        "#{'  ' * depth}#{ANSI.strip(area.name)}: #{count} room#{'s' unless count == 1}#{here}"
      end

      # -- lists -----------------------------------------------------------------------------------------

      def legend_text(char)
        f = format_for(char)
        types = [["M", Schema::PERSONAL["name"]]] + @defs.all("map_marker_type").values.map { |d| [d["symbol"], d.name] }
        lines = [["@", "you"], ["?", "a place you have seen a way to but not been in, or only been in without light"],
                 ["- | / \\", "ways between rooms"], ["> < ^ v", "a way that goes in one direction only"], ["faint line", "a closed door, or one direction only"],
                 ["= :", "a way into another area"], ["green", "the route you are on"], ["faint room", "a room you may not enter now"]]
        terr = char.room ? known_in(char, char.room.area).reject { |r| dim?(char, r) }.map { |r| world.terrain_of(r) }.uniq(&:id).sort_by(&:name).first(16).map { |t| [t.symbol, t.name] } : []
        f.lines(f.header("Map legend"), f.table(lines, wrap: true), f.subheader("Markers"), f.table(types.each_slice(2).map { |a, b| [*a, *(b || ["", ""])] }),
                terr.empty? ? nil : f.subheader("Terrain in this area"), terr.empty? ? nil : f.table(terr.each_slice(2).map { |a, b| [*a, *(b || ["", ""])] }),
                f.hint("'map expanded' draws rooms as [ ] with ^ v % beside those with a way up, down or both; + is a closed door."))
      end

      def markers_text(char, all: false)
        f = format_for(char)
        parts = [f.header("Map markers", all ? "everywhere you know" : ANSI.strip(char.room.area.name))]
        mine = marks(char)
        parts << f.subheader("Your markers")
        parts << (mine.empty? ? "None. 'map mark <name>' marks the place you are in." : f.table(mine.map { |r, n, k| [n, label(char, r), ANSI.strip(r.area.name), k ? marker_name(k) : ""] }, headers: %w[Name Place Area Kind]))
        theirs = party_marks(char)
        parts << f.subheader("From your party") << f.table(theirs.map { |r, n, who| [n, label(char, r), ANSI.strip(r.area.name), who] }, headers: %w[Name Place Area From]) unless theirs.empty?
        lost = (personal(char)["marks"] || {}).size - mine.size
        parts << f.hint("#{lost} of your markers #{lost == 1 ? 'is' : 'are'} in a place that is not on your map now.") if lost.positive?
        areas = all ? known_areas(char).keys.sort_by(&:name) : [char.room.area]
        rows = areas.flat_map { |a| markers_in(char, a) }.uniq { |r, m| [r.id, m.kind, m.name] }
        parts << f.subheader(all ? "Known places" : "In this area")
        parts << (rows.empty? ? "You know of nothing special here." : f.table(rows.first(80).map { |r, m| [marker_name(m.kind), m.name == plain(r) ? "" : m.name, label(char, r), *(all ? [ANSI.strip(r.area.name)] : [])] }, headers: ["What", "Name", "Place", *(all ? ["Area"] : [])]))
        parts << f.hint(all ? "'travel <name>' takes you to one." : "'map markers all' lists every area you know. 'travel bank' goes to the nearest bank.")
        f.lines(*parts)
      end

      def bookmarks_text(char)
        f = format_for(char)
        list = bookmarks(char)
        notes = notes(char)
        rows = list.each_with_index.map { |r, i| ["#{i + 1}", label(char, r), ANSI.strip(r.area.name), notes.find { |x, _| x.equal?(r) }&.last.to_s] }
        parts = [f.header("Bookmarks")]
        parts << (rows.empty? ? "You have none. 'map bookmark <place>' adds one, 'map bookmark here' the place you are in." : f.table(rows, headers: ["#", "Place", "Area", "Note"]))
        rest = notes.reject { |r, _| list.include?(r) }
        unless rest.empty?
          parts << f.subheader("Other notes")
          parts << f.table(rest.map { |r, t| [label(char, r), t] }, headers: %w[Place Note])
        end
        parts << f.hint("'travel bookmark 1' goes to the first. 'map unbookmark <place>' takes one off.") unless rows.empty?
        f.lines(*parts)
      end

      def found_text(char, text)
        f = format_for(char)
        rows = found(char, text)["rooms"]
        return "Nothing on your map is called that. Only places you know can be found." if rows.empty?

        rows = rows.first(30).filter_map { |r| (room = room_by_number(char, r["n"])) && [r, room] }
        numbers = number_list!(char, rows.map(&:last))
        f.lines(f.header("Found on your map", "'#{text[0, 30]}'"),
                f.table(rows.zip(numbers).map { |(r, _), n| [n, r["m"], r["in"].to_s, { "mark" => "your marker", "note" => "your note", "area" => "area" }[r["k"]] || (r["k"] ? marker_name(r["k"]) : "room")] }, headers: %w[# Name Area What]),
                f.hint("'route <name>' tells you the way, 'travel <name>' goes there. A number from this list works too: 'travel #1'."))
      end

      def services_text(char)
        f = format_for(char)
        list = known_services(char)
        return "You know of no public transport." if list.empty?

        t = clock
        rows = list.map do |h|
          s = h[:service]
          stops = h[:stops].map { |r| r ? label(char, r) : "somewhere you do not know" }.uniq.join(" - ")
          [s.name, stops, s.scheduled? ? "every #{Mapping.seconds(s.every)}" : "any time", s.fare.positive? ? fare_text(char, s) : "free", s.scheduled? ? (s.wait(t).positive? ? "in #{Mapping.seconds(s.wait(t))}" : "now") : "now"]
        end
        f.lines(f.header("Public transport you know"), f.table(rows, headers: %w[Service Stops Leaves Fare Next]),
                f.hint("At a stop, type the name of the way (such as 'ferry') to go on board. 'travel' uses them too; add 'pay' to allow fares."))
      end

      # -- routes -------------------------------------------------------------------------------------------

      MODE_NAMES = { "short" => "the fewest rooms", "fast" => "the least time", "safe" => "the safest you know", "economical" => "the least effort and tolls" }.freeze

      def route_text(char, route, name)
        f = format_for(char)
        return "You are already at #{name}." if route.empty?

        use = resource_use(char, route).map { |k, v| "#{v.round} #{(@engine.rpg.defs.resource(k)&.name || k).downcase}" }
        rows = [["Rooms", route.size.to_s], ["Time", "about #{Mapping.seconds(route.seconds)}"]]
        rows << ["By", route.vehicle.name] if route.vehicle
        rows << ["Uses", use.join(", ")] unless use.empty?
        rows << ["Tolls", route.tolls.empty? ? "none known" : "#{tolls_text(route)} (#{route.toll_names.join(', ')})"]
        rows << ["Dangers", route.dangers.empty? ? "none known" : route.dangers.first(5).map { |r, l| "#{label(char, r)}: #{l.join(', ')}" }.join("; ")]
        areas = route.rooms.map(&:area).uniq
        rows << ["Through", areas.map { |a| ANSI.strip(a.name) }.join(", ")] if areas.size > 1
        doors = route.steps.count(&:door)
        rows << ["Doors", "#{doors} closed"] if doors.positive?
        rides = route.steps.filter_map { |s| s.service&.name }.uniq
        rows << ["Rides", rides.join(", ")] unless rides.empty?
        f.lines(f.header("Route to #{name}", MODE_NAMES[route.mode]), f.kv(rows), f.wrap("Directions: #{directions_text(route.directions)}."),
                f.hint("'travel #{travel_words(name)}#{" #{route.mode}" unless route.mode == 'short'}#{' pay' unless route.tolls.empty?}' goes there."))
      end

      def travel_words(name) = name.to_s.downcase.delete_prefix("the nearest ")

      def saved_routes_text(char)
        f = format_for(char)
        list = saved_routes(char)
        return "You have no saved routes. 'route save <name> <place>' keeps one." if list.empty?

        f.lines(f.header("Saved routes"), f.table(list.map { |n, l, m| [n, l.map { |r| r ? label(char, r) : "a place no longer on your map" }.join(", then "), m || "short"] }, headers: %w[Name To Mode]),
                f.hint("'travel <name>' takes one. 'route forget <name>' removes it."))
      end
    end
  end
end
