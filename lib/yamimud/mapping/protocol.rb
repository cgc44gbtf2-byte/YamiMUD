# frozen_string_literal: true

module YamiMUD
  module Mapping
    # Maps for clients (mixed into Mapping::System): the rows and messages
    # that the web client gets as Yami.UI.* and every other client may ask
    # for as Yami.Map.* (docs/MAPPING.md#gmcp).
    #
    # Everything is made for the receiving character by Knowledge's rules. A
    # client never gets the world: it gets the areas on its player's map, one
    # at a time, in slices of SLICE rooms and pages of PAGE. What it asks for
    # is checked and rate limited; what it may not know it is told nothing
    # about, not even that it was refused for that reason.
    module Protocol
      SLICE = 200
      PAGE = 3000
      VERSION = 1
      PREFIX = "Yami.Map."
      LIMITS = { "areas" => 500, "links" => 600 }.freeze
      ROOM_FLAGS = %w[safe shop bank inn water].freeze

      # One room for a client:
      #   n number, m name, c coordinates [x, y, z] when a builder gave them,
      #   t terrain, s its symbol, e {direction => room number, or 0 for a
      #   place not known}, d [directions with a closed door], f [flags]
      # and, only when there is something to say:
      #   k [[marker kind, name], ...], x 1 (cannot be entered now),
      #   u 1 (told of, never visited), w [directions with no way back],
      #   a {direction => area key} for ways into other areas,
      #   l layer and p map space, when they are not the area's
      def row(char, room, header = nil)
        dim = dim?(char, room)
        t = world.terrain_of(room)
        list = ways(char, room)
        exits = {}
        doors = []
        single = []
        away = {}
        list.each do |ex|
          to = world.room(ex.to)
          to = nil unless to && known?(char, to)
          exits[ex.direction] = to ? @engine.room_num(to) : 0
          doors << ex.direction if ex.door? && ex.closed?
          next unless to

          away[ex.direction] = to.area.key unless to.area.equal?(room.area)
          single << ex.direction if ex.one_way? || to.exits.each_value.none? { |b| b.to == room.id && world.exit_visible?(to, b, char) }
        end
        out = { "n" => @engine.room_num(room), "m" => label(char, room)[0, 80], "c" => place_of(room) || room["coords"], "t" => dim ? "Darkness" : t.name.to_s,
                "s" => dim ? "?" : ANSI.strip(t.symbol.to_s)[0, 2], "e" => exits, "d" => doors, "f" => dim ? [] : ROOM_FLAGS.select { |f| room.flag?(f) } }
        marks = markers_at(char, room)
        out["k"] = marks.first(6).map { |m| [m.kind, m.name] } unless marks.empty?
        out["x"] = 1 if closed?(char, room)
        out["u"] = 1 unless char.explored?(room.id)
        out["w"] = single
        out["a"] = away unless away.empty?
        header ||= area_header(room.area)
        out["l"] = layer_id(room) if layer_id(room) != header["layer"]
        out["p"] = space_id(room) if space_id(room) != header["space"]
        out.reject { |_, v| v.nil? || v == [] }
      end

      # What the rooms of an area have in common.
      def area_header(area)
        hit = (@headers ||= {})[area.key]
        return hit[1] if hit && hit[0] == [area.def_version, world.geo_version, @version]

        layer = area.rooms.each_value.first(200).group_by { |r| layer_id(r) }.max_by { |_, l| l.size }&.first || "surface"
        h = { "area" => area.key, "name" => ANSI.strip(area.name), "space" => world.map_space(area).to_s, "layer" => layer }.freeze
        @headers[area.key] = [[area.def_version, world.geo_version, @version], h]
        h
      end

      # Where the character is, with the known rooms next to it (whose own
      # ways may have become known by coming here).
      def here_payload(char)
        room = char.room
        look_around(char, room)
        head = area_header(room.area)
        base = head.merge("num" => @engine.room_num(room), "room" => label(char, room), "at_layer" => layer_id(room), "at_space" => space_id(room).to_s)
        return base.merge("rooms" => []) unless known?(char, room)

        base["floor"] = space(space_id(room)).floor_name(floor(room)) if floor(room)
        zones = chain(room.area)
        base["zones"] = zones unless zones.empty?
        near = ways(char, room).filter_map { |ex| world.room(ex.to) }.uniq
                               .select { |r| r.area.equal?(room.area) && known?(char, r) }.first(24)
        base.merge("tones" => tones([room, *near]), "rooms" => [row(char, room, head), *near.map { |r| row(char, r, head) }])
      end

      # The areas on the map, the zones above them, the ways between them,
      # and what their spaces and layers are called.
      def areas_payload(char)
        areas = known_areas(char)
        list = areas.map { |a, n| area_header(a).then { |h| { "key" => a.key, "name" => h["name"], "rooms" => n, "space" => h["space"], "layer" => h["layer"], "zone" => a.parent }.compact } }
                    .sort_by { |a| a["name"] }.first(LIMITS["areas"])
        out = { "areas" => list }
        zones = known_zones(char, areas)
        out["zones"] = zones unless zones.empty?
        out["levels"] = levels unless zones.empty?
        links = area_links(char, areas).first(LIMITS["links"]).map { |a, d, b, r, t, one| [a, d, b, @engine.room_num(world.room(r)), @engine.room_num(world.room(t)), one ? 1 : 0] }
        out["links"] = links unless links.empty?
        used = list.map { |a| a["layer"] }.uniq
        out["layers"] = layers.map { |l| [l.id, l.name, l["color"]] }
        out["spaces"] = list.map { |a| a["space"] }.uniq.map { |id| space_row(space(id)) }
        out["markers"] = @defs.all("map_marker_type").values.map { |m| [m.id, m.name, m["icon"] || m["symbol"], m["color"]] }
        out["overlays"] = overlays.map { |o| [o.id, o.name, o.live ? 1 : 0, o.about] }
        out["layer"] = used.first if used.size == 1
        out
      end

      def space_row(s) = { "id" => s.id, "name" => s.name, "layer" => s.layer, "scale" => s.scale, "bounds" => s.bounds, "floors" => s.floors, "inside" => s.inside }.compact

      # Yields the messages of one area's map: the first replaces what the
      # client had of it (page 1), the others add to it. In a job, the game
      # loop has its turn between them.
      def each_area_slice(char, area, page: 1, places: false)
        rooms = known_in(char, area)
        return if rooms.empty?

        head = area_header(area)
        pages = (rooms.size / PAGE.to_f).ceil
        page = page.to_i.clamp(1, pages)
        part = rooms.drop((page - 1) * PAGE).first(PAGE)
        pos = places ? layout_of(char, area) : nil
        slices = part.each_slice(SLICE).to_a
        slices.each_with_index do |l, i|
          rows = l.map do |r|
            Jobs.checkpoint
            h = row(char, r, head)
            h["o"] = pos[r.id] if pos && pos[r.id]
            h
          end
          data = head.merge("part" => i + 1, "parts" => slices.size, "tones" => tones(l), "rooms" => rows)
          data.merge!("page" => page, "pages" => pages, "total" => rooms.size) if pages > 1
          yield data
        end
      end

      # The same in slices on the game loop. One at a time per character and
      # area; the newest request wins.
      def send_area(char, area, page: 1, places: false, &push)
        return if area.nil?

        if known_count(char, area) <= SLICE
          return each_area_slice(char, area, page: page, places: places, &push)
        end
        key = [char, area.key]
        @sending ||= {}
        @sending[key] = token = Object.new
        work = lambda do
          each_area_slice(char, area, page: page, places: places) do |d|
            break unless @sending[key].equal?(token) && char.session

            push.call(d)
          end
        end
        @engine.jobs.start("map of #{area.key}", work: work, done: lambda { |_, err|
          @sending.delete(key) if @sending[key].equal?(token)
          Log.exception(err, "map of #{area.key}") if err
        })
      end

      # The colors of the terrains in a list of rooms: {name => color}.
      def tones(rooms) = rooms.map { |r| world.terrain_of(r) }.uniq.to_h { |t| [t.name.to_s, t.color] }.compact

      def known_count(char, area) = area.rooms.size <= SLICE ? area.rooms.size : known_in(char, area).size

      # -- party, companions and vehicles --------------------------------------------------------------

      # Those whose place the character may see: members of their party who
      # let it be seen, their own companions, mounts and vehicles; each only
      # in a room that is on the character's own map.
      def others_payload(char)
        out = []
        ps = @engine.parties
        if ps.active? && (p = ps.party_of(char))
          p.members.each_value do |m|
            next if m.id == char.id || !m.online || !(c = ps.present_char(m))
            next unless c.room && (where = ps.location_for(char, c, m, ps.instance_of(char.room) == ps.instance_of(c.room))) && where != "elsewhere"
            next unless known?(char, c.room) && seen_as_present?(char, c)

            row = { "m" => m.name, "n" => @engine.room_num(c.room), "a" => c.room.area&.key, "k" => m.leader? ? "leader" : "member" }
            goal = @journeys[c]&.active? && @journeys[c].to
            row["to"] = @engine.room_num(goal) if goal && known?(char, goal)
            out << row
          end
        end
        own_followers(char).each { |e, kind| out << { "m" => ANSI.strip(e.name.to_s), "n" => @engine.room_num(e.room), "a" => e.room.area&.key, "k" => kind } if e.room && known?(char, e.room) }
        party_marks(char).first(20).each { |r, n, who| out << { "m" => "#{n} (#{who})", "n" => @engine.room_num(r), "a" => r.area&.key, "k" => "shared marker" } }
        { "others" => out.first(80) }
      end

      # Someone who hides in the same room is not given away by the map.
      def seen_as_present?(char, other)
        return true unless other.room.equal?(char.room) && @engine.appearance.respond_to?(:perceives?)

        @engine.appearance.perceives?(char, other) ? true : false
      end

      def own_followers(char)
        out = []
        cs = @engine.companions
        out.concat((YamiMUD.best_effort("map: companions") { cs.companions_of(char, "active") } || []).map { |c| [c, "companion"] }) if cs.enabled?
        vs = @engine.vehicles
        out.concat(own_vehicles(char).map { |v| [v, vs.biological?(v) ? "mount" : "vehicle"] }) if vs.enabled?
        out.uniq(&:first)
      end

      # Looked up again every few seconds (it goes through all vehicles).
      def own_vehicles(char)
        t = @engine.scheduler.now
        hit = (@own_vehicles ||= {}.compare_by_identity)[char]
        if hit.nil? || t > hit[0]
          list = YamiMUD.best_effort("map: vehicles") { @engine.vehicles.owned_by(char) } || []
          @own_vehicles[char] = hit = [t + 20, list]
        end
        hit[1].select(&:world)
      end

      # -- requests ---------------------------------------------------------------------------------------

      # One request of a client, for its character: yields (message, data).
      # The names are the same for both packages, but that the web client's
      # area map is called "Map".
      def answer(session, name, data)
        char = session.character
        return unless char&.room

        case name
        when "here" then yield "Here", here_payload(char)
        when "areas" then yield "Areas", areas_payload(char)
        when "area", "map"
          area = world.areas[data["area"].to_s]
          send_area(char, area, page: data["page"].to_i, places: name == "area") { |d| yield name == "area" ? "Area" : "Map", d }
        when "find" then yield "Found", found(char, data["q"].to_s)
        when "route" then answer_route(char, data) { |d| yield "Route", d }
        when "overlay" then answer_overlay(char, data) { |d| yield "Overlay", d }
        when "transport" then yield "Transport", services_payload(char)
        when "places" then yield "Places", places(char)
        when "travel" then yield "Travel", travel_payload(char)
        when "others" then yield "Others", others_payload(char)
        end
      end

      def answer_route(char, data)
        id = data["id"].is_a?(Integer) ? data["id"] : nil
        to = data["to"].is_a?(Integer) ? data["to"] : 0
        base = { "id" => id, "to" => to }.compact
        return yield base.merge("steps" => []) if to == @engine.room_num(char.room)

        goal = room_by_number(char, to)
        return yield base.merge("error" => "You know no way there.") unless goal

        avoid = Array(data["avoid"]).grep(String).first(12)
        options = begin
          route_options(mode: data["mode"], avoid: avoid, pay: data["pay"] == true)
        rescue ValidationError => e
          return yield base.merge("error" => e.message)
        end
        request_route(char, goal, options) do |route, err|
          yield base.merge(err ? { "error" => err.message } : route_payload(char, route, id: id))
        end
      end

      def answer_overlay(char, data)
        area = world.areas[data["area"].to_s] || char.room.area
        return unless area && !(id = data["overlay"].to_s).empty?

        @engine.jobs.start("overlay #{id[0, 32]}", work: -> { overlay_payload(char, area, id) }, done: lambda { |out, err|
          yield out if out && err.nil?
          Log.exception(err, "overlay #{id[0, 32]}") if err && !err.is_a?(ValidationError)
        })
      end

      # -- Yami.Map.* -------------------------------------------------------------------------------------

      Watcher = Struct.new(:tokens, :at, :sent)

      # {"Yami.Map.Get": {"what": "area", "area": "vale"}}, "Yami.Map.Find",
      # "Yami.Map.Route".
      def map_request(session, package, data)
        return unless session&.character

        name = package.to_s.downcase.delete_prefix("yami.map.")
        data = {} unless data.is_a?(Hash)
        name = data["what"].to_s.downcase if name == "get"
        return unless %w[here areas area find route overlay transport places travel others].include?(name)
        return unless map_request_allowed?(session, name == "area" || name == "overlay" ? 2 : 1)

        answer(session, name, data) { |n, d| session.gmcp("#{PREFIX}#{n}", d) }
      end

      def map_request_allowed?(session, cost)
        w = watcher(session)
        t = @engine.scheduler.now
        w.tokens = [20.0, w.tokens + ((t - w.at) * config("requests_per_second", 5).to_f)].min
        w.at = t
        if w.tokens < cost
          @stats[:refused] += 1
          return false
        end
        w.tokens -= cost
        true
      end

      def watcher(session) = (@watchers[session.character] ||= Watcher.new(20.0, @engine.scheduler.now, {}))

      # Messages nobody asked for go only to clients that say they take the
      # package ("Yami.Map 1" in Core.Supports).
      def subscribed?(session)
        return false unless session&.character

        s = session.respond_to?(:protocols) && session.protocols&.gmcp_supports
        s && (s.key?("yami.map") || s.keys.any? { |k| k.start_with?("yami.map.") })
      end

      def push_map(char, name, once: false)
        s = char.session
        web = @engine.webui.client?(s)
        return unless web || subscribed?(s)

        data = yield
        unless web
          return if once && watcher(s).sent[name] == data.hash

          watcher(s).sent[name] = data.hash
          return s.gmcp("#{PREFIX}#{name}", data)
        end
        @engine.webui.push_new(s, name, data)
      end

      def send_here(char)
        s = char.session
        return unless s && subscribed?(s) && !@engine.webui.client?(s)

        s.gmcp("#{PREFIX}Here", here_payload(char))
      end

      def send_places(char) = push_map(char, "Places") { places(char) }
      def travel_changed(char, steps: true) = push_map(char, "Travel") { travel_payload(char, steps: steps) }

      # Places a character may no longer know (put out of a house): their
      # client drops them. Those they now may are sent.
      def permissions_changed(rooms)
        return if rooms.empty?

        @engine.world.players.each do |c|
          s = c.session
          next unless s && (@engine.webui.client?(s) || subscribed?(s))

          been = rooms.select { |r| c.explored?(r.id) }
          next if been.empty?

          open, shut = been.partition { |r| known?(c, r) }
          name = ->(n) { @engine.webui.client?(s) ? "Yami.UI.#{n}" : "#{PREFIX}#{n}" }
          s.gmcp(name.("Forget"), { "rooms" => shut.map { |r| @engine.room_num(r) } }) unless shut.empty?
          open.group_by(&:area).each { |a, l| s.gmcp(name.("Rooms"), area_header(a).merge("rooms" => l.first(SLICE).map { |r| row(c, r) })) } unless open.empty?
        end
      end

      def register_gmcp
        @engine.register_gmcp_package("Yami.Map", version: VERSION, owner: OWNER_NAME) { config("gmcp", true) != false }
      end

      OWNER_NAME = :mapping
    end
  end
end
