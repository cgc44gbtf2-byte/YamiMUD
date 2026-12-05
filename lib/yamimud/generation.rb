# frozen_string_literal: true

module YamiMUD
  # Deterministic, seed-based generation of areas. Output is always a
  # detached Area that becomes a draft: builders preview it, validate it,
  # edit it with the normal editors and publish it like any other draft.
  # Nothing generated goes live on its own.
  #
  # Built-in generators: forest, wilderness, mountain, ocean, road, city,
  # dungeon, cave, building. Each takes `seed` plus its own parameters;
  # the same seed and parameters always give the same area.
  #
  # Generated rooms use generic terrain ids (forest, plains, water, road,
  # street, cave, ...). Define them in a content pack (the bundled
  # `worldkit` pack does) or validation lists them as unknown terrain.
  #
  # Content packs can add generators with the same builder API:
  #
  #   generator :grove do
  #     params size: 4
  #     generate do |g|
  #       g.params[:size].times { |x| g.room(x, 0, name: "A grove", terrain: "forest") }
  #       g.connect_row
  #     end
  #   end
  module Generation
    TYPES = %w[forest wilderness mountain ocean road city dungeon cave building].freeze
    LIMIT = 5000

    # Collects rooms and exits on a grid and produces a detached Area.
    class Builder
      attr_reader :rng, :params, :area, :rooms

      def initialize(key:, name:, seed:, params: {}, origin: [0, 0, 0])
        raise ValidationError, "invalid area key '#{key}'" unless ID.key?(key.to_s)

        @rng = Random.new(seed.to_i)
        @params = params
        @area = Area.new(key: key.to_s, name: name.to_s[0, Entity::MAX_NAME])
        @origin = origin
        @rooms = {} # [x, y, z] => Room
      end

      def key_for(x, y, z) = "#{z.zero? ? '' : "f#{z}_"}x#{x}_y#{y}".tr("-", "m")

      def room(x, y, z = 0, name:, terrain: nil, description: nil, attrs: {}, flags: [])
        raise ValidationError, "generated areas are limited to #{LIMIT} rooms" if @rooms.size >= LIMIT

        ref = @area.room_ref(key_for(x, y, z))
        r = Room.new(id: ref, name: name, description: description || describe(terrain), area: @area, flags: flags)
        r.load_attrs(attrs.merge(terrain ? { "terrain" => terrain } : {}))
        r.load_coords([x + @origin[0], y + @origin[1], z + @origin[2]])
        @area.rooms[ref] = r
        @rooms[[x, y, z]] = r
      end

      def at(x, y, z = 0) = @rooms[[x, y, z]]

      # Two-way exit between two rooms in direction `dir` (from a to b).
      def link(a, b, dir, flags: [], door_name: nil)
        return unless a && b

        back = Directions.reverse(dir)
        a.add_exit(Exit.new(direction: dir, to: b.id, flags: flags, door_name: door_name))
        b.add_exit(Exit.new(direction: back, to: a.id, flags: flags, door_name: door_name)) if back
      end

      def link_one_way(a, b, dir, flags: [])
        a.add_exit(Exit.new(direction: dir, to: b.id, flags: flags | ["one_way"])) if a && b
      end

      # Links every pair of orthogonal neighbours.
      def connect_grid(diagonal: false)
        dirs = { "east" => [1, 0], "north" => [0, 1] }
        dirs.merge!("northeast" => [1, 1], "southeast" => [1, -1]) if diagonal
        @rooms.each do |(x, y, z), r|
          dirs.each { |dir, (dx, dy)| (n = at(x + dx, y + dy, z)) && link(r, n, dir) }
        end
      end

      def connect_row = connect_grid

      # A spanning tree over orthogonal neighbours (every room reachable),
      # plus a share `extra` of the remaining connections.
      def connect_maze(extra: 0.15)
        cells = @rooms.keys
        return if cells.empty?

        seen = { cells.first => true }
        frontier = [cells.first]
        dirs = { "north" => [0, 1], "south" => [0, -1], "east" => [1, 0], "west" => [-1, 0] }
        until frontier.empty?
          cell = frontier[@rng.rand(frontier.size)]
          options = dirs.filter_map do |dir, (dx, dy)|
            n = [cell[0] + dx, cell[1] + dy, cell[2]]
            [dir, n] if @rooms.key?(n) && !seen[n]
          end
          if options.empty?
            frontier.delete(cell)
            next
          end
          dir, n = options[@rng.rand(options.size)]
          link(@rooms[cell], @rooms[n], dir)
          seen[n] = true
          frontier << n
        end
        @rooms.each do |(x, y, z), r|
          { "east" => [1, 0], "north" => [0, 1] }.each do |dir, (dx, dy)|
            n = at(x + dx, y + dy, z)
            link(r, n, dir) if n && !r.get_exit(dir) && @rng.rand < extra
          end
        end
      end

      # Smooth value noise in [0, 1) for terrain variety.
      def noise(x, y, scale: 4.0, salt: 0)
        fx = x / scale
        fy = y / scale
        x0 = fx.floor
        y0 = fy.floor
        tx = fx - x0
        ty = fy - y0
        v = ->(i, j) { ((Zlib.crc32("#{@seed_salt}#{salt}:#{i}:#{j}") % 10_000) / 10_000.0) }
        sx = tx * tx * (3 - (2 * tx))
        sy = ty * ty * (3 - (2 * ty))
        top = v.(x0, y0) + (sx * (v.(x0 + 1, y0) - v.(x0, y0)))
        bottom = v.(x0, y0 + 1) + (sx * (v.(x0 + 1, y0 + 1) - v.(x0, y0 + 1)))
        top + (sy * (bottom - top))
      end

      def seed_salt=(s)
        @seed_salt = s
      end

      DESCRIPTIONS = {
        "forest" => ["Tall trees crowd close together here.", "Undergrowth tangles between old trunks.",
                     "Branches knit a canopy overhead.", "Moss softens the forest floor."],
        "clearing" => ["The trees open onto a small grassy clearing.", "A sunlit clearing breaks the forest."],
        "stream" => ["A shallow stream runs over smooth stones.", "Water chatters along a narrow stream bed."],
        "plains" => ["Open grassland stretches in every direction.", "Wind ripples across low grass."],
        "hills" => ["Rolling hills rise and fall around you.", "A grassy hillside slopes away."],
        "mountain" => ["Rock and scree make the going hard.", "A steep mountainside rises sharply."],
        "peak" => ["A bare summit looks out over the land below.", "Wind howls across the high peak."],
        "water" => ["Open water surrounds you.", "Waves roll beneath a wide sky."],
        "beach" => ["Sand meets the water at a quiet shore.", "A strip of beach curves along the coast."],
        "road" => ["A well-travelled road runs on.", "Wheel ruts mark the packed earth of the road."],
        "street" => ["A paved street runs between buildings.", "Shopfronts line a narrow street."],
        "plaza" => ["An open plaza spreads out around a central square.", "Paving stones fill a wide public square."],
        "building" => ["Plain walls enclose a quiet room.", "A modest room with a single window."],
        "dungeon" => ["Cold stone walls press in on all sides.", "A damp chamber of fitted stone."],
        "cave" => ["Rough rock walls glisten with moisture.", "The cave widens into an uneven chamber."],
        "corridor" => ["A narrow corridor stretches on.", "A plain corridor with doors along its length."],
        "stairs" => ["A stairwell links the floors.", "Steps lead up and down."]
      }.freeze

      def describe(terrain)
        list = DESCRIPTIONS[terrain.to_s] or return "An unremarkable place."
        list[@rng.rand(list.size)]
      end

      def pick(list) = list[@rng.rand(list.size)]

      def result
        @area.next_id = 1
        @area
      end
    end

    module_function

    # Runs a generator. params come from builders (strings) or code.
    def generate(type, key:, name: nil, seed: 1, params: {}, content: nil)
      type = type.to_s
      params = params.transform_keys(&:to_sym)
      origin = parse_origin(params.delete(:origin))
      defn = content&.get(:generator, type)
      raise ValidationError, "unknown generator '#{type}' (#{(TYPES + (content ? content.ids(:generator).map(&:to_s) : [])).join(', ')})" unless TYPES.include?(type) || defn

      g = Builder.new(key: key, name: name || "Generated #{type}", seed: seed, params: params, origin: origin)
      g.seed_salt = "#{type}:#{seed}"
      if defn
        raise ValidationError, "generator #{type} has no generate block" unless defn.hook?(:generate)

        g.params.replace((defn[:params] || {}).merge(params))
        Security::Guard.section("generator #{type}") { defn.hook(:generate).call(g) }
      else
        send("gen_#{type}", g, params)
      end
      raise ValidationError, "the generator produced no rooms" if g.rooms.empty?

      g.result
    end

    def parse_origin(v)
      return [0, 0, 0] unless v

      list = v.is_a?(Array) ? v : v.to_s.split(/[\s,]+/)
      list = list.map { |n| Integer(n.to_s, exception: false) || raise(ValidationError, "origin is x,y[,z]") }
      list << 0 if list.size == 2
      raise ValidationError, "origin is x,y[,z]" unless list.size == 3

      list
    end

    def int(params, key, default, min, max)
      v = params.fetch(key, default)
      n = Integer(v.to_s, exception: false) or raise ValidationError, "#{key} must be a whole number"
      raise ValidationError, "#{key} must be between #{min} and #{max}" unless n.between?(min, max)

      n
    end

    def num(params, key, default, min, max)
      f = Float(params.fetch(key, default).to_s, exception: false) or raise ValidationError, "#{key} must be a number"
      raise ValidationError, "#{key} must be between #{min} and #{max}" unless f.between?(min, max)

      f
    end

    def gen_forest(g, p)
      w = int(p, :width, 8, 2, 70)
      h = int(p, :height, 8, 2, 70)
      w.times do |x|
        h.times do |y|
          n = g.noise(x, y, scale: 3.0)
          terrain = n > 0.82 ? "clearing" : (n < 0.12 ? "stream" : "forest")
          g.room(x, y, name: { "forest" => "Forest", "clearing" => "A clearing", "stream" => "By a stream" }[terrain],
                       terrain: terrain)
        end
      end
      g.connect_maze(extra: num(p, :openness, 0.35, 0, 1))
    end

    def gen_wilderness(g, p)
      w = int(p, :width, 10, 2, 70)
      h = int(p, :height, 10, 2, 70)
      w.times do |x|
        h.times do |y|
          e = g.noise(x, y, scale: 5.0)
          m = g.noise(x, y, scale: 3.0, salt: 7)
          terrain = if e < 0.18 then "water"
                    elsif e > 0.8 then "mountain"
                    elsif e > 0.65 then "hills"
                    elsif m > 0.6 then "forest"
                    else "plains"
                    end
          g.room(x, y, name: terrain.capitalize, terrain: terrain, attrs: { "elevation" => (e * 1000).round })
        end
      end
      g.connect_grid(diagonal: p.fetch(:diagonal, "no").to_s == "yes")
    end

    def gen_mountain(g, p)
      w = int(p, :width, 8, 2, 50)
      h = int(p, :height, 8, 2, 50)
      peak = int(p, :height_m, 3000, 100, 9000)
      w.times do |x|
        h.times do |y|
          cx = (x - ((w - 1) / 2.0)).abs / w
          cy = (y - ((h - 1) / 2.0)).abs / h
          e = ((1 - ((cx + cy) * 1.4)).clamp(0, 1) * 0.7) + (g.noise(x, y, scale: 2.5) * 0.3)
          terrain = e > 0.8 ? "peak" : (e > 0.45 ? "mountain" : "hills")
          g.room(x, y, name: { "peak" => "A mountain peak", "mountain" => "Mountainside", "hills" => "Foothills" }[terrain],
                       terrain: terrain, attrs: { "elevation" => (e * peak).round })
        end
      end
      g.connect_maze(extra: 0.2)
    end

    def gen_ocean(g, p)
      w = int(p, :width, 10, 2, 70)
      h = int(p, :height, 10, 2, 70)
      islands = num(p, :islands, 0.12, 0, 0.8)
      w.times do |x|
        h.times do |y|
          land = g.noise(x, y, scale: 2.5) > 1 - islands
          g.room(x, y, name: land ? "A small island" : "Open sea", terrain: land ? "beach" : "water")
        end
      end
      g.connect_grid
    end

    # A self-avoiding walk: mostly straight, turning with `winding`
    # probability; stops early if it boxes itself in.
    def gen_road(g, p)
      length = int(p, :length, 12, 2, 400)
      winding = num(p, :winding, 0.25, 0, 1)
      names = { [1, 0] => "east", [-1, 0] => "west", [0, 1] => "north", [0, -1] => "south" }
      x = y = 0
      heading = [1, 0]
      prev = g.room(0, 0, name: "A road", terrain: "road")
      (length - 1).times do |i|
        turns = [[heading[1], -heading[0]], [-heading[1], heading[0]]]
        order = g.rng.rand < winding ? turns.shuffle(random: g.rng) + [heading] : [heading] + turns.shuffle(random: g.rng)
        step = order.find { |dx, dy| !g.at(x + dx, y + dy) } or break
        heading = step
        x += step[0]
        y += step[1]
        cur = g.room(x, y, name: i == length - 2 ? "The road's end" : "A road", terrain: "road")
        g.link(prev, cur, names[step])
        prev = cur
      end
    end

    def gen_city(g, p)
      blocks = int(p, :blocks, 3, 1, 20)
      size = (blocks * 3) + 1
      # Streets on every third row/column; buildings fill the blocks; a plaza in the middle.
      mid = size / 2
      size.times do |x|
        size.times do |y|
          street = (x % 3).zero? || (y % 3).zero?
          if street
            plaza = (x - mid).abs <= 1 && (y - mid).abs <= 1
            g.room(x, y, name: plaza ? "The central plaza" : "A street", terrain: plaza ? "plaza" : "street")
          elsif g.rng.rand < num(p, :density, 0.7, 0, 1)
            g.room(x, y, name: g.pick(["A shop", "A house", "A workshop", "A storehouse", "A hall"]),
                         terrain: "building", attrs: { "indoors" => true, "size" => "small" })
          end
        end
      end
      g.rooms.each do |(x, y, z), r|
        next if r.attrs["indoors"]

        { "east" => [1, 0], "north" => [0, 1] }.each do |dir, (dx, dy)|
          n = g.at(x + dx, y + dy, z) or next
          g.link(r, n, dir) unless n.attrs["indoors"]
        end
      end
      g.rooms.each do |(x, y, z), r|
        next unless r.attrs["indoors"]

        door = { "west" => [-1, 0], "east" => [1, 0], "south" => [0, -1], "north" => [0, 1] }.find do |_, (dx, dy)|
          s = g.at(x + dx, y + dy, z)
          s && !s.attrs["indoors"]
        end
        next unless door

        dir, (dx, dy) = door
        g.link(r, g.at(x + dx, y + dy, z), dir, flags: %w[door], door_name: "door")
      end
    end

    def gen_dungeon(g, p)
      target = int(p, :rooms, 20, 2, 2000)
      floors = int(p, :floors, 1, 1, 20)
      secret = num(p, :secret, 0.1, 0, 1)
      per = (target / floors.to_f).ceil
      floors.times do |z|
        cells = [[0, 0]]
        g.room(0, 0, -z, name: "A dungeon chamber", terrain: "dungeon", attrs: { "indoors" => true }, flags: %w[dark])
        while cells.size < per
          cx, cy = g.pick(cells)
          dx, dy = g.pick([[1, 0], [-1, 0], [0, 1], [0, -1]])
          n = [cx + dx, cy + dy]
          next if g.at(n[0], n[1], -z)

          g.room(n[0], n[1], -z, name: g.pick(["A dungeon chamber", "A narrow passage", "A vaulted room", "A dead end"]),
                                 terrain: "dungeon", attrs: { "indoors" => true }, flags: %w[dark])
          cells << n
        end
      end
      g.connect_maze(extra: 0.1)
      # Some passages become secret doors; floors connect by stairs.
      g.rooms.each_value do |r|
        r.exits.each_value do |ex|
          next unless g.rng.rand < secret && !ex.flag?("secret")

          other = g.area.rooms[ex.to]
          back = other&.exits&.values&.find { |b| b.to == r.id }
          [ex, back].compact.each { |e| %w[door closed secret].each { |f| e.set_flag(f) } }
        end
      end
      (floors - 1).times do |z|
        top = g.at(0, 0, -z)
        bottom = g.at(0, 0, -(z + 1))
        g.link(top, bottom, "down")
      end
    end

    def gen_cave(g, p)
      w = int(p, :width, 14, 4, 80)
      h = int(p, :height, 10, 4, 80)
      open = Array.new(w) { |x| Array.new(h) { |y| g.noise(x, y, scale: 1.3, salt: 3) < num(p, :fill, 0.55, 0.1, 0.9) } }
      3.times do
        open = Array.new(w) do |x|
          Array.new(h) do |y|
            walls = [-1, 0, 1].product([-1, 0, 1]).count { |dx, dy| !(dx.zero? && dy.zero?) && !(open.dig(x + dx, y + dy) && (x + dx) >= 0 && (y + dy) >= 0) }
            walls < 5
          end
        end
      end
      cells = []
      w.times { |x| h.times { |y| cells << [x, y] if open[x][y] } }
      raise ValidationError, "the cave came out solid rock; try another seed or a lower fill" if cells.empty?

      # Keep the largest connected cave system.
      best = []
      seen = {}
      cells.each do |c|
        next if seen[c]

        comp = []
        queue = [c]
        seen[c] = true
        until queue.empty?
          cur = queue.shift
          comp << cur
          [[1, 0], [-1, 0], [0, 1], [0, -1]].each do |dx, dy|
            n = [cur[0] + dx, cur[1] + dy]
            next if seen[n] || !n[0].between?(0, w - 1) || !n[1].between?(0, h - 1) || !open[n[0]][n[1]]

            seen[n] = true
            queue << n
          end
        end
        best = comp if comp.size > best.size
      end
      best.sort.each do |x, y|
        g.room(x, y, name: g.pick(["A cave", "A damp cavern", "A low tunnel", "A grotto"]), terrain: "cave",
                     attrs: { "indoors" => true }, flags: %w[dark])
      end
      g.connect_grid
    end

    def gen_building(g, p)
      floors = int(p, :floors, 2, 1, 50)
      width = int(p, :rooms, 4, 1, 40)
      floors.times do |z|
        corridor = (0...width).map do |x|
          g.room(x, 0, z, name: x.zero? ? "A stairwell" : "A corridor", terrain: x.zero? ? "stairs" : "corridor",
                          attrs: { "indoors" => true })
        end
        corridor.each_cons(2) { |a, b| g.link(a, b, "east") }
        (1...width).each do |x|
          side = g.room(x, 1, z, name: g.pick(["An office", "A storeroom", "A bedroom", "A study", "A hall"]),
                                 terrain: "building", attrs: { "indoors" => true, "size" => "small" })
          g.link(corridor[x], side, "north", flags: %w[door], door_name: "door")
        end
        g.link(g.at(0, 0, z - 1), corridor[0], "up") if z.positive?
      end
    end
  end
end
