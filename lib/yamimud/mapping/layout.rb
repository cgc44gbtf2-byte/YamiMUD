# frozen_string_literal: true

module YamiMUD
  module Mapping
    # Where rooms go on a map: {room id => [x, y, z]}.
    #
    # * Coordinates a builder gave always win. They count only inside one map
    #   space: two spaces may use the same numbers.
    # * The others are placed from the rooms already placed, one step in the
    #   direction of the exit that leads there (north is up, east is right, up
    #   and down change the floor).
    # * Rooms reached only by other ways (a portal, "climb", "tent") are put
    #   near the room the way starts in, a little apart.
    # * No room is left out. When its cell is taken (loops that do not close,
    #   rooms bigger inside than outside) it goes to the nearest free cell,
    #   and `moved` remembers it, so that maps can say so. The connections
    #   stay what they are.
    # * What nothing leads to is put to the right of the rest.
    #
    # A layout can grow: rooms found later are placed around those already
    # there, which keep their places. It is made from what it is given: a
    # player's map passes only rooms and ways the player knows, so nothing
    # on it can hint at the rest.
    class Layout
      # How far from its cell a room may be put before it goes to the side.
      MAX_NUDGE = 24
      NEAR = 2

      attr_reader :pos, :moved, :aside

      # rooms: {id => room} (anything with id, coords). exits_of: ->(room) {
      # [[direction, target id], ...] }. space: ->(room) { map space id }.
      # at: ->(room) { [x, y, z] or nil }, where it is not its coordinates.
      def initialize(rooms, exits_of:, space: nil, at: nil, limit: nil)
        @rooms = rooms
        @exits_of = exits_of
        @space = space || ->(_) {}
        @at = at || ->(r) { r.coords }
        @limit = limit
        @pos = {}
        @taken = {}
        @moved = {}
        @aside = {}
        @maxx = {}
        @out = Hash.new { |h, k| h[k] = @rooms.key?(k) ? @exits_of.call(@rooms[k]) : [] }
      end

      def [](id) = @pos[id]
      def size = @pos.size
      def key?(id) = @pos.key?(id)
      def at(cell, space = nil) = @taken[[space, *cell]]

      # Places everything. start: ids to begin from (the player's room).
      def build(start: [])
        fixed = @rooms.each_value.select { |r| @at.call(r) }
        fixed.sort_by(&:id).each { |r| put_fixed(r) }
        first = Array(start).select { |id| @rooms.key?(id) }
        spread(first.select { |id| @pos.key?(id) } | fixed.map(&:id))
        first.each do |id|
          next if @pos.key?(id)

          place_origin(id)
          spread([id])
        end
        cluster_rest
        self
      end

      # Rooms (ids) that have become known, or whose ways have: they are
      # placed next to what is there. Returns the ids placed.
      def grow(ids)
        ids.each { |id| @out.delete(id) }
        before = @pos.size
        fresh = ids.select { |id| @rooms.key?(id) && !@pos.key?(id) }
        fresh.each { |id| @at.call(r = @rooms[id]) && put_fixed(r) }
        spread(ids.select { |id| @pos.key?(id) })
        # a new room may be next to an old one only by a way of its own
        fresh.reject { |id| @pos.key?(id) }.each do |id|
          back = @out[id].find { |d, to| DELTA[d] && @pos.key?(to) } or next
          from = @pos[back[1]]
          dx, dy, dz = DELTA[back[0]]
          put(id, [from[0] - dx, from[1] - dy, from[2] - dz], space_of(id))
          spread([id])
        end
        cluster_rest if fresh.any? { |id| !@pos.key?(id) }
        @pos.size - before
      end

      # Takes rooms off it again.
      def leave_out(ids)
        ids.each do |id|
          c = @pos.delete(id) or next
          @taken.delete([space_of(id), *c])
          @moved.delete(id)
          @aside.delete(id)
        end
        self
      end

      # {space => {z => [ids]}}
      def floors
        out = Hash.new { |h, k| h[k] = Hash.new { |h2, z| h2[z] = [] } }
        @pos.each { |id, c| out[space_of(id)][c[2]] << id }
        out
      end

      def space_of(id) = @space.call(@rooms[id])

      private

      def full? = @limit && @pos.size >= @limit

      def put_fixed(room)
        sp = space_of(room.id)
        at = @at.call(room)
        return put(room.id, at, sp) if @taken.key?([sp, *at])

        set(room.id, at, sp)
      end

      def set(id, cell, space)
        @pos[id] = cell.frozen? ? cell : cell.freeze
        @taken[[space, *cell]] = id
        @maxx[space] = cell[0] if @maxx[space].nil? || cell[0] > @maxx[space]
      end

      # At `cell`, or the nearest free cell of the floor.
      def put(id, cell, space, near: false, from: nil)
        free = !near && !@taken.key?([space, *cell]) ? cell : nearest(cell, space, near ? NEAR : 1, from)
        if free
          @moved[id] = cell if !near && free != cell
          set(id, free, space)
        else
          put_aside(id, cell[2], space)
        end
      end

      # Straight on, behind what took the cell, is the last choice: the way
      # there would run through it.
      def nearest(cell, space, first, from = nil)
        x, y, z = cell
        ux = from && (x - from[0])
        uy = from && (y - from[1])
        (first..MAX_NUDGE).each do |r|
          best = nil
          ring(r) do |dx, dy|
            next if @taken.key?([space, x + dx, y + dy, z])

            d = dx.abs + dy.abs
            d += 1.5 if from && ux * dy == uy * dx
            best = [d, dx, dy] if best.nil? || d < best[0]
          end
          return [x + best[1], y + best[2], z] if best
        end
        nil
      end

      # The cells at distance r, always in the same order (east first).
      def ring(r)
        (-r..r).each do |i|
          yield r, i
          yield(-r, i)
          next if i.abs == r

          yield i, r
          yield i, -r
        end
      end

      def put_aside(id, z, space)
        x = (@maxx[space] || -2) + 2
        @aside[id] = true
        set(id, [x, 0, z], space)
      end

      def place_origin(id)
        sp = space_of(id)
        @maxx.key?(sp) ? put_aside(id, 0, sp) : set(id, [0, 0, 0], sp)
      end

      # Breadth first over compass ways; then, one at a time, rooms that only
      # another kind of way (or a way into another space) leads to.
      def spread(ids)
        queue = ids.select { |id| @pos.key?(id) }
        named = []
        head = 0
        loop do
          while head < queue.size
            id = queue[head]
            head += 1
            Jobs.checkpoint if (head & 127).zero?
            c = @pos[id]
            sp = space_of(id)
            @out[id].each do |dir, to|
              next if @pos.key?(to) || !@rooms.key?(to)

              d = DELTA[dir]
              tsp = space_of(to)
              if d.nil? || tsp != sp
                named << [id, to]
                next
              end
              return if full?

              put(to, [c[0] + d[0], c[1] + d[1], c[2] + d[2]], tsp, from: c)
              queue << to
            end
          end
          head = queue.size
          pair = nil
          pair = named.shift while named.any? && (pair.nil? || @pos.key?(pair[1]))
          break if pair.nil? || @pos.key?(pair[1]) || full?

          from, to = pair
          tsp = space_of(to)
          if tsp == space_of(from)
            put(to, @pos[from], tsp, near: true)
          else
            place_origin(to)
          end
          queue << to
        end
      end

      def cluster_rest
        return if @pos.size >= @rooms.size

        @rooms.keys.sort.each do |id|
          next if @pos.key?(id)
          return if full?

          sp = space_of(id)
          put_aside(id, 0, sp)
          spread([id])
        end
      end
    end
  end
end
