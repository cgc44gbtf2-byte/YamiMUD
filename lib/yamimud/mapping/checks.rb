# frozen_string_literal: true

module YamiMUD
  module Mapping
    # What can be wrong with a map (docs/MAPPING.md#validation). Used by the
    # validator of areas, drafts and packs (Building::Validator).
    #
    # Findings are [severity, message]:
    #
    #   error     something that cannot work: a transport stop that does not
    #             exist, a room outside the bounds its map space has or on a
    #             layer it does not have
    #   warning   something nobody would do on purpose: "north" that leads
    #             south, two rooms with one position
    #   note      unusual but fine: a crooked way, a floor without a name, a
    #             part of the area that hangs together with nothing
    #
    # One-way ways that are flagged, portals, dynamic and named ways, rooms
    # nobody can walk into, no_map rooms and areas whose props say
    # {"map": "irregular"} are taken as meant.
    class Checks
      MAX_LIST = 5

      # lookup: ->(room id) { a room of the draft or of the live world }
      def initialize(world, defs, lookup: nil)
        @world = world
        @defs = defs
        @lookup = lookup || ->(id) { world.room(id) }
      end

      def area(area)
        @found = []
        @irregular = area.props.is_a?(Hash) && area.props["map"].to_s == "irregular"
        @crooked = []
        @same_floor = []
        @crossing = Hash.new(0)
        positions(area)
        area.rooms.values.each_with_index do |r, i|
          Jobs.checkpoint if (i & 63).zero?
          place(r)
          r.exits.each_value { |ex| way(r, ex) }
        end
        summary("#{@crooked.size} way(s) do not lead exactly where their direction points", @crooked)
        summary("#{@same_floor.size} way(s) up or down stay on their floor", @same_floor)
        @crossing.each { |id, n| note("#{n} way(s) lead into another map space (#{id})") }
        parts(area)
        elsewhere(area)
        @found
      end

      # A map_marker, transport_service, ... record; where: what to call it.
      def record(type, id, rec, where = nil)
        @found = []
        label = "#{where}#{type} #{id}"
        case type
        when "map_marker"
          error("#{label}: needs a room") unless rec["room"]
          error("#{label}: room #{rec['room']} does not exist") if rec["room"] && !@lookup.call(rec["room"])
          warning("#{label}: no kind of marker '#{rec['kind']}' (map_marker_type)") if rec["kind"] && !@defs.get("map_marker_type", rec["kind"])
          note("#{label}: stands in a no_map room, where no map shows it") if rec["room"] && @lookup.call(rec["room"])&.flag?("no_map")
        when "map_space"
          warning("#{label}: no layer '#{rec['layer']}' (map_layer)") if rec["layer"] && !@defs.get("map_layer", rec["layer"])
          Array(rec["layers"]).each { |l| warning("#{label}: no layer '#{l}' (map_layer)") unless @defs.get("map_layer", l) }
          b = rec["bounds"]
          Array(rec["floors"]&.keys).each { |z| error("#{label}: floor #{z} is outside its bounds") if b && b["z"] && !z.to_i.between?(*b["z"]) }
        when "transport_service" then transport(label, rec)
        end
        @found
      end

      # Every definition in force (packs and records together).
      def definitions
        out = []
        Schema::KINDS.each do |type|
          @defs.all(type).each_value { |d| out.concat(record(type, d.id, d.data, "#{d.origin}: ")) unless d.origin == "engine" }
        end
        out
      end

      private

      def error(msg) = @found << ["error", msg]
      def warning(msg) = @found << ["warning", msg]
      def note(msg) = @found << ["note", msg]

      def summary(text, list)
        return if list.empty?

        note("#{text}: #{list.first(MAX_LIST).join(', ')}#{' ...' if list.size > MAX_LIST}")
      end

      def space_of(room) = room.attrs["map_space"] || @world.map_space(room.area)

      # Two rooms of one map space cannot have one position. In different
      # spaces the same numbers mean different places.
      def positions(area)
        seen = {}
        area.rooms.each_value do |r|
          next unless r.coords

          key = [space_of(r), r.coords]
          warning("#{r.id}: same coordinates as #{seen[key]}") if seen[key]
          seen[key] ||= r.id
        end
      end

      def place(room)
        sid = room.attrs["map_space"]
        warning("#{room.id}: no map space '#{sid}' is defined (map_space)") if sid && !@defs.space(sid) && !@world.geography.key?(sid)
        layer = room.attrs["map_layer"]
        error("#{room.id}: no layer '#{layer}' (map_layer)") if layer && !@defs.get("map_layer", layer)
        s = @defs.space(space_of(room)) or return
        # (a layer the space does not have: only where one was given)
        given = layer || room.area&.env&.[]("map_layer")
        if given && s["layers"] && ![*s["layers"], s["layer"]].include?(given)
          error("#{room.id}: the map space #{s.id} has no layer '#{given}' (#{[s['layer'], *s['layers']].compact.uniq.join(', ')})")
        end
        return unless room.coords

        b = s["bounds"]
        if b
          out = %w[x y z].each_with_index.reject { |k, i| b[k].nil? || room.coords[i].between?(*b[k]) }.map(&:first)
          error("#{room.id}: #{room.coords.join(', ')} is outside the bounds of the map space #{s.id} (#{out.map { |k| "#{k} #{b[k].join(' to ')}" }.join(', ')})") unless out.empty?
        end
        floors = s["floors"]
        note("#{room.id}: floor #{room.coords[2]} of #{s.id} has no name") if floors && !floors.key?(room.coords[2].to_s)
      end

      def way(room, ex)
        return if ex.dynamic?

        to = @lookup.call(ex.to) or return
        d = DELTA[ex.direction]
        same = space_of(room) == space_of(to)
        @crossing[space_of(to)] += 1 if !same && d && d[2].zero? && (room.attrs["map_space"] || to.attrs["map_space"])
        return unless d && same && room.coords && to.coords && !room.flag?("no_map") && !to.flag?("no_map")

        a = room.coords
        b = to.coords
        off = [b[0] - a[0], b[1] - a[1], b[2] - a[2]]
        name = "#{room.id} #{ex.direction}"
        if d[2] != 0
          return @same_floor << name if off[2].zero?

          contradiction(name, ex, "leads #{off[2].positive? ? 'up' : 'down'} by its coordinates") if (off[2] <=> 0) != d[2]
          return
        end
        dot = (off[0] * d[0]) + (off[1] * d[1])
        if dot.negative? || (off == [0, 0, 0])
          return if off == [0, 0, 0] # (two rooms in one place: said above)

          contradiction(name, ex, "leads the other way by its coordinates")
        elsif off[2] != 0 || (off[0] * d[1]) != (off[1] * d[0])
          @crooked << name
        end
      end

      def contradiction(name, ex, text)
        @irregular || ex.one_way? ? note("#{name}: #{text}") : warning("#{name}: #{text}")
      end

      # Parts of an area that no way inside it joins.
      def parts(area)
        return if area.rooms.size < 2

        left = area.rooms.keys.to_h { |id| [id, true] }
        joined = Hash.new { |h, k| h[k] = [] }
        area.rooms.each_value { |r| r.exits.each_value { |ex| (joined[r.id] << ex.to) && (joined[ex.to] << r.id) if left.key?(ex.to) } }
        n = 0
        until left.empty?
          queue = [left.first[0]]
          left.delete(queue.first)
          n += 1 unless area.rooms[queue.first].flag?("no_entry") && joined[queue.first].empty?
          while (id = queue.pop)
            joined[id].each { |x| left.delete(x) && queue << x }
          end
        end
        note("#{n} separate parts, with no way between them inside the area") if n > 1
      end

      # Positions another area of the same map space uses too.
      def elsewhere(area)
        hits = Hash.new(0)
        area.rooms.each_value do |r|
          next unless r.coords && (other = @world.room_at(space_of(r), r.coords))

          key = other.id.split(":").first
          hits[key] += 1 unless key == area.key
        end
        hits.each { |k, n| note("#{n} room(s) have the coordinates of rooms of #{k} in the same map space") }
      end

      def transport(label, rec)
        stops = Array(rec["stops"])
        missing = stops.reject { |s| @lookup.call(s) }
        missing.each { |s| error("#{label}: stop #{s} does not exist") }
        dir = rec["exit"]
        pairs = stops.each_cons(2).to_a
        pairs << [stops.last, stops.first] if rec["loop"] && stops.size > 2
        pairs += pairs.map(&:reverse) unless rec["loop"]
        pairs.uniq.each do |a, b|
          from = @lookup.call(a)
          to = @lookup.call(b)
          next unless from && to

          ex = from.get_exit(dir)
          if ex.nil? then error("#{label}: #{a} has no way called '#{dir}' (to #{b})")
          elsif ex.to != b && !(stops.count(a) > 1 || (!rec["loop"] && stops.size > 2)) then error("#{label}: '#{dir}' from #{a} leads to #{ex.to}, not to #{b}")
          end
          error("#{label}: nobody can walk into #{b} (no_entry)") if to.flag?("no_entry")
        end
        note("#{label}: a line of more than two stops needs a way of another name back") if !rec["loop"] && stops.uniq.size > 2
      end
    end
  end
end
