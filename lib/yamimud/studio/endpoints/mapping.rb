# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # Map tools beyond the map itself (Endpoints::World#map): moving many
      # rooms, giving coordinates to rooms that have none, copying floors,
      # map spaces, ways into other areas, markers, and what is wrong with a
      # map. Writes go to the area's draft and can be undone, like every
      # other; players see them when the draft is published.
      module Mapping
        MAP = YamiMUD::Mapping
        ROUTES = [
          ["GET", "/api/map/info", :map_info], ["GET", "/api/map/links", :map_links], ["GET", "/api/map/check", :map_check],
          ["POST", "/api/map/move", :map_move, true], ["POST", "/api/map/settle", :map_settle, true],
          ["POST", "/api/map/floor", :map_floor, true]
        ].freeze
        MAX_MOVED = 5000

        # Coordinates where set; positions derived from exits for the rest,
        # with no room left out (Mapping::Layout). Kept per area until its
        # definition changes (def_version), so panning a large map does not
        # compute them again.
        def positions(area) = map_layout(area).pos

        def map_layout(area)
          maps = @engine.mapping
          stamp = [area.def_version, maps.sketches.object_id]
          hit = area.instance_variable_get(:@studio_positions)
          return hit[1] if hit && hit[0] == stamp

          layout = MAP::Layout.new(area.rooms, exits_of: ->(r) { r.exits.each_value.map { |ex| [ex.direction, ex.to] } }, space: ->(r) { world.room_space(r) }, at: maps.method(:place_of))
          layout.build(start: [area.rooms.keys.min].compact)
          area.instance_variable_set(:@studio_positions, [stamp, layout])
          layout
        end

        # The map space of a request: the one named, else the one most rooms are in.
        def map_space_of(area, p)
          given = p["space"].to_s
          return given unless given.empty?

          area.rooms.each_value.map { |r| world.room_space(r) }.tally.max_by { |id, n| [n, id.to_s] }&.first || world.map_space(area)
        end

        # The spaces, floors and layers of an area, the definitions there are
        # to choose from, and its markers: {spaces, layers, kinds, markers, clashes}.
        def map_info(ctx, p)
          area = view_area(ctx, key!(p))
          m = @engine.mapping
          layout = map_layout(area)
          spaces = layout.floors.map do |id, floors|
            s = m.space(id)
            { "id" => id, "name" => s.name, "layer" => s.layer, "scale" => s.scale, "bounds" => s.bounds, "defined" => s.defined ? true : nil,
              "rooms" => floors.values.sum(&:size), "floors" => floors.keys.sort.map { |z| { "z" => z, "name" => s.floor_name(z), "rooms" => floors[z].size } } }.compact
          end
          clash = Hash.new { |h, k| h[k] = [] }
          area.rooms.each_value { |r| clash[[world.room_space(r), r.coords]] << r.id if r.coords }
          { "area" => area.key, "spaces" => spaces.sort_by { |s| -s["rooms"] },
            "layers" => m.layers.map { |l| { "id" => l.id, "name" => l.name, "color" => l["color"] } },
            "all_spaces" => (m.defs.all("map_space").keys + spaces.map { |s| s["id"] }).uniq.reject { |id| id.include?(":") }.sort,
            "kinds" => m.defs.all("map_marker_type").values.map { |d| { "id" => d.id, "name" => d.name, "icon" => d["icon"] || d["symbol"], "color" => d["color"] } },
            "markers" => map_markers(area), "clashes" => clash.values.select { |l| l.size > 1 }.first(200),
            "auto" => area.rooms.each_value.count { |r| r.coords.nil? }, "moved" => layout.moved.keys.first(500) }
        end

        # What will be marked on players' maps in this area, as the draft has
        # it: the area's own map_marker records, and room flags of a marker type.
        def map_markers(area)
          m = @engine.mapping
          own = ((area.records || {})["map_marker"] || {}).filter_map do |id, r|
            r.is_a?(Hash) && r["room"] ? { "id" => id, "room" => r["room"], "kind" => r["kind"] || "place", "name" => r["name"] || id, "shown" => r["shown"] || "visited", "record" => true } : nil
          end
          flagged = area.rooms.each_value.flat_map { |r| r.flags.filter_map { |f| (k = m.defs.flag_types[f]) && { "room" => r.id, "kind" => k, "name" => r.name, "flag" => f } } }
          own + flagged.first(1000)
        end

        # Every way between this area and others, both directions.
        def map_links(ctx, p)
          area = view_area(ctx, key!(p))
          out = []
          area.rooms.each_value do |r|
            r.exits.each_value do |ex|
              next if area.rooms.key?(ex.to)

              to = world.room(ex.to)
              seen = to && area_visible?(ctx, to.area)
              out << { "from" => r.id, "name" => r.name, "dir" => ex.direction, "to" => ex.to, "to_name" => seen ? to.name : nil, "area" => ex.to.split(":").first,
                       "back" => to ? to.exits.each_value.any? { |b| b.to == r.id } : nil, "missing" => to ? nil : true }.compact
            end
          end
          inward = []
          visible_areas(ctx).each do |a|
            next if a.key == area.key

            @engine.mapping.crossings(a).each do |from, dir, to|
              next unless to.start_with?("#{area.key}:")

              inward << { "from" => from, "name" => a.rooms[from]&.name, "dir" => dir, "to" => to, "to_name" => area.rooms[to]&.name, "area" => a.key, "missing" => area.rooms.key?(to) ? nil : true }.compact
            end
          end
          { "area" => area.key, "out" => out.first(1000), "in" => inward.first(1000) }
        end

        # The map's part of validation, each finding with the rooms it names.
        def map_check(ctx, p)
          area = view_area(ctx, key!(p))
          checks = MAP::Checks.new(world, @engine.mapping.defs, lookup: ->(id) { area.rooms[id] || world.room(id) })
          list = checks.area(area)
          (area.records || {}).each { |t, recs| recs.each { |id, r| list += checks.record(t, id, r) if r.is_a?(Hash) } if MAP::Schema::RECORD_TYPES.key?(t) && recs.is_a?(Hash) }
          { "area" => area.key, "findings" => list.first(500).map { |sev, msg| { "severity" => sev, "message" => msg, "rooms" => msg.scan(/\b#{Regexp.escape(area.key)}:[a-z0-9_]+/).uniq.select { |r| area.rooms.key?(r) } } } }
        end

        def moved_rooms(scope, p)
          ids = Array(p["ids"]).map { |i| i.to_s.downcase }.uniq
          ids = scope.area.rooms.keys if ids.empty? && p["all"] == true
          raise BadRequest, "ids (or all: true) required" if ids.empty?
          raise BadRequest, "at most #{MAX_MOVED} rooms at once" if ids.size > MAX_MOVED

          ids.filter_map { |i| scope.area.rooms[i] }.tap { |l| raise NotFound, "none of these rooms is in the draft" if l.empty? }
        end

        # Moves rooms by dx, dy, dz, from where the map shows them (rooms that
        # had no coordinates get some). The others stay where the map shows them
        # as well: rooms without coordinates are laid out around those that have
        # some, and would follow the moved one, which then seemed not to have
        # moved. So they get theirs in the same step. With "check", only says who
        # would be on whose place. {moved, settled, clashes: [[room, room already
        # there], ...]}
        def map_move(ctx, p)
          key = key!(p)
          scope = draft_scope(ctx, key)
          by = %w[dx dy dz].map { |k| int(p, k, 0).clamp(-MAP::Schema::MAX_COORD, MAP::Schema::MAX_COORD) }
          rooms = moved_rooms(scope, p)
          raise BadRequest, "dx, dy or dz must not be 0" if by.all?(&:zero?)

          pos = positions(scope.area)
          to = rooms.to_h { |r| [r.id, Room.check_coords((pos[r.id] || [0, 0, 0]).each_with_index.map { |v, i| v + by[i] })] }
          clashes = clashes_of(scope.area, to, pos)
          return { "moved" => 0, "clashes" => clashes } if p["check"] == true

          stay = scope.area.rooms.each_value.select { |r| r.coords.nil? && !to.key?(r.id) && pos[r.id] }.to_h { |r| [r.id, Room.check_coords(pos[r.id])] }
          all = rooms + stay.keys.map { |id| scope.area.rooms[id] }
          change(ctx, key, "move #{rooms.size} room#{'s' unless rooms.size == 1} on the map", all.map { |r| [:room, r.id] }) do
            all.each { |r| place_room(r, to[r.id] || stay[r.id]) }
            all.each { |r| scope.area.room_changed(r) }
            scope.changed!(:meta)
          end
          { "moved" => rooms.size, "settled" => stay.size, "clashes" => clashes }
        end

        def place_room(room, coords) = room.world ? room.coords = coords : room.load_coords(coords)

        # Rooms that would share a place with one that stays: [[id, id], ...].
        def clashes_of(area, to, shown = {})
          there = {}
          area.rooms.each_value { |r| (at = r.coords || shown[r.id]) && !to.key?(r.id) && there[[world.room_space(r), at]] = r.id }
          to.filter_map { |id, c| (o = there[[world.room_space(area.rooms[id]), c]]) && [id, o] }.first(200)
        end

        # Gives rooms without coordinates those the map shows them at, so that
        # they stay there whatever is linked to them later.
        def map_settle(ctx, p)
          key = key!(p)
          scope = draft_scope(ctx, key)
          rooms = (p["ids"] ? moved_rooms(scope, p) : scope.area.rooms.values).select { |r| r.coords.nil? }
          return { "settled" => 0 } if rooms.empty?

          pos = positions(scope.area).dup
          change(ctx, key, "give #{rooms.size} room#{'s' unless rooms.size == 1} coordinates", rooms.map { |r| [:room, r.id] }) do
            rooms.each { |r| place_room(r, pos[r.id]) if pos[r.id] }
            rooms.each { |r| scope.area.room_changed(r) }
            scope.changed!(:meta)
          end
          { "settled" => rooms.size }
        end

        # Copies the rooms of a floor (or those named) to another floor, with
        # the ways between them; "link": the original and its copy are joined
        # by up and down. Keys get the ending "_f<floor>".
        def map_floor(ctx, p)
          key = key!(p)
          scope = draft_scope(ctx, key)
          area = scope.area
          space = map_space_of(area, p)
          pos = positions(area).dup
          from = int(p, "z", 0)
          to = int(p, "to") or raise BadRequest, "to: which floor?"
          raise ValidationError, "the copy needs another floor" if from == to

          chosen = p["ids"] ? moved_rooms(scope, p) : area.rooms.values
          rooms = chosen.select { |r| world.room_space(r) == space && pos[r.id] && pos[r.id][2] == from }
          raise NotFound, "there are no rooms on floor #{from}" if rooms.empty?

          names = {}
          rooms.each do |r|
            base = r.id.split(":").last.sub(/_f[mp]?\d+\z/, "")[0, 24]
            k = "#{base}_f#{to.negative? ? "m#{-to}" : to}"
            k = "#{base[0, 20]}_f#{to.negative? ? "m#{-to}" : to}_#{names.size + 1}" while area.rooms.key?("#{key}:#{k}") || names.value?("#{key}:#{k}")
            names[r.id] = "#{key}:#{k}"
          end
          taken = area.rooms.each_value.select(&:coords).to_h { |r| [[world.room_space(r), r.coords], true] }
          hits = rooms.count { |r| taken[[space, [pos[r.id][0], pos[r.id][1], to]]] }
          raise ValidationError, "#{hits} place(s) on floor #{to} are taken already" if hits.positive? && p["force"] != true

          link = p["link"] == true && (to - from).abs == 1 ? (to > from ? %w[up down] : %w[down up]) : nil
          parts = [[:meta], *names.values.map { |id| [:room, id] }]
          parts.concat(rooms.map { |r| [:room, r.id] }) if link
          change(ctx, key, "copy floor #{from} to #{to}", parts) do
            rooms.each do |r|
              copy = scope.create_room(names[r.id].split(":").last, r.name)
              copy.description = r.description
              copy.keywords = r.keywords.dup
              copy.replace_flags(r.flags.to_a)
              copy.replace_props(Props.deep_copy(r.props))
              copy.load_attrs(r.attrs)
              place_room(copy, [pos[r.id][0], pos[r.id][1], to])
            end
            rooms.each do |r|
              copy = area.rooms[names[r.id]]
              r.exits.each_value do |ex|
                next unless names[ex.to]

                h = JSON.parse(JSON.generate(ex.to_h)).merge("to" => names[ex.to])
                copy.add_exit(Exit.from_h(h))
              end
              if link && !r.get_exit(link[0]) && !copy.get_exit(link[1])
                scope.link(r, link[0], copy)
                scope.link(copy, link[1], r)
              end
              scope.changed!(copy)
            end
            scope.changed!(:meta)
          end
          { "created" => names.values, "floor" => to }
        end
      end
    end
  end
end
