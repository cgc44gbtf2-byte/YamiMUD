# frozen_string_literal: true

module YamiMUD
  module Mapping
    # Where a room is in the world as a whole (mixed into Mapping::System):
    # its map space, layer and floor, and the zones above it.
    #
    # Four things that are easily confused are kept apart: the map space (a
    # separate map with its own coordinates), the layer (surface, underground,
    # under water, orbit...), the floor (the z coordinate inside a space) and
    # elevation and water depth (attributes in the game's own units, which do
    # not move a room on the map).
    module Spaces
      Space = Struct.new(:id, :name, :layer, :scale, :bounds, :floors, :inside, :description, :defined, keyword_init: true) do
        def floor_name(z)
          own = floors && floors[z.to_s]
          own || (z.zero? ? "Ground floor" : "Floor #{z.positive? ? '+' : ''}#{z}")
        end

        # Is [x, y, z] inside the space's bounds (true without bounds)?
        def cover?(c)
          return true unless bounds

          %w[x y z].each_with_index.all? { |k, i| (b = bounds[k]).nil? || c[i].between?(b[0], b[1]) }
        end
      end

      def space_id(room) = world.room_space(room)

      # A map space by id: one that is defined (map_space), or the one a
      # world, an area or a vehicle is by itself.
      def space(id)
        id = id.to_s
        @spaces[id] ||= begin
          if (d = @defs.space(id))
            Space.new(id: id, name: d.name, layer: d["layer"], scale: d["scale"], bounds: d["bounds"], floors: d["floors"],
                      inside: d["inside"], description: d["description"], defined: true)
          elsif id.start_with?("area:")
            a = world.areas[id.delete_prefix("area:")]
            Space.new(id: id, name: a ? ANSI.strip(a.name) : id, defined: false)
          else
            z = world.geography[id]
            Space.new(id: id, name: z ? ANSI.strip(z.name) : id.tr("_", " ").capitalize, defined: false)
          end
        end
      end

      def layer_id(room)
        env = world.env(room)
        return env["map_layer"] if env["map_layer"]

        own = @defs.space(space_id(room))&.[]("layer")
        return own if own

        t = world.terrain_of(room)
        return t.layer if t.layer
        return "vehicle" if room.flag?("vehicle_interior")

        env["indoors"] ? "building" : "surface"
      end

      # An undefined layer still has a name and a place among the others.
      def layer(id) = @defs.layer(id) || Def.new("map_layer", id.to_s, { "name" => id.to_s.tr("_", " ").capitalize, "order" => 5 })
      def layers = @defs.all("map_layer").values.sort_by { |l| [-l["order"].to_i, l.id] }

      # Where a room is drawn: its coordinates, or where a pack's sketch of
      # its area has it (map_sketch), or nil: the layout finds a place.
      def place_of(room) = room.coords || (room.area && sketches[room.area.key]&.[](room.id))

      def sketches = (@sketches ||= @engine.content.all(:map_sketch).to_h { |d| [d.id.to_s, d[:places]] })

      def floor(room) = place_of(room)&.[](2)

      # The zones above an area, outermost first: [[key, level, name], ...].
      def chain(area) = world.zone_chain(area).reverse.map { |z| [z.key, z.level, ANSI.strip(z.name)] }

      # Where a room is, for people: "Isles > Westshore > Harbor".
      def where_text(room)
        parts = chain(room.area).map(&:last)
        parts << ANSI.strip(room.area.name) if room.area
        parts.join(" > ")
      end

      # -- the hierarchy ---------------------------------------------------------------------------

      # Its levels, outermost first, as [id, name] (area and room are always last).
      def levels
        names = @engine.content.all(:world_level).to_h { |d| [d.id.to_s, d[:name]] }
        (world.geography.levels + %w[area room]).map { |l| [l, names[l] || l.tr("_", " ").capitalize] }
      end

      # world.hierarchy with the packs' levels put in their places.
      def self.levels(config, content)
        list = Array(config).map(&:to_s)
        todo = content.all(:world_level).sort_by { |d| d.id.to_s }
        2.times do
          todo.reject! do |d|
            id = d.id.to_s
            next true if list.include?(id)

            i = d[:after] ? list.index(d[:after]) : list.index(d[:before])
            next false unless i

            list.insert(d[:after] ? i + 1 : i, id)
            true
          end
        end
        todo.each { |d| Log.warn("world_level #{d.id}: there is no level #{d[:after] || d[:before]}; put last") || list << d.id.to_s }
        list
      end

      # The zones a character knows: those above areas they know. Nested
      # rows {key, level, name, parent, areas (how many known)}.
      def known_zones(char, areas = known_areas(char))
        count = Hash.new(0)
        areas.each_key { |a| world.zone_chain(a).each { |z| count[z] += 1 } }
        count.map { |z, n| { "key" => z.key, "level" => z.level, "name" => ANSI.strip(z.name), "parent" => z.parent, "areas" => n }.compact }
             .sort_by { |r| [world.geography.level_index(r["level"]) || 99, r["name"]] }
      end

      # The known ways between known areas: [[from area, direction, to area,
      # from room, to room, one way?], ...], one for each pair of rooms.
      def area_links(char, areas = known_areas(char))
        out = {}
        areas.each_key do |a|
          crossings(a).each do |rid, dir, tid|
            r = world.room(rid)
            t = world.room(tid)
            next unless r && t && known?(char, r) && known?(char, t)
            next unless (ex = r.get_exit(dir)) && !ex.expired? && world.exit_visible?(r, ex, char)

            back = out[[tid, rid]]
            back ? back[5] = false : out[[rid, tid]] = [a.key, dir, t.area.key, rid, tid, true]
          end
        end
        out.values
      end

      # The ways out of an area into others: kept until the area changes
      # (only this area is looked through, not the world).
      def crossings(area)
        hit = @crossings[area.key]
        return hit[1] if hit && hit[0] == area.def_version

        list = area.rooms.values.flat_map do |r|
          r.exits.values.filter_map { |ex| [r.id, ex.direction, ex.to] unless ex.to.to_s.start_with?("#{area.key}:") }
        end
        @crossings[area.key] = [area.def_version, list.freeze]
        list
      end
    end
  end
end
