# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      WB = Commands::Builtin::WorldBuilding unless const_defined?(:WB, false)
      # Explorer, map editor, rooms, exits, zones, areas, prototypes, bulk
      # edits, placement (resets), generation and cloning. Reads show the
      # draft when one exists, otherwise the live world; writes always go
      # to a draft (started on demand).
      module World
        ROUTES = [
          ["GET", "/api/tree", :tree], ["GET", "/api/search", :search], ["GET", "/api/terrains", :terrains],
          ["GET", "/api/area", :area_info], ["GET", "/api/rooms", :rooms], ["GET", "/api/map", :map],
          ["GET", "/api/room", :room_info], ["POST", "/api/room/set", :room_set, true],
          ["POST", "/api/room/create", :room_create, true], ["POST", "/api/room/delete", :room_delete, true],
          ["POST", "/api/room/move", :room_move, true], ["POST", "/api/exit/create", :exit_create, true],
          ["POST", "/api/exit/set", :exit_set, true], ["POST", "/api/exit/delete", :exit_delete, true],
          ["POST", "/api/bulk", :bulk, true], ["POST", "/api/reset/add", :reset_add, true],
          ["POST", "/api/reset/delete", :reset_delete, true],
          ["GET", "/api/zone", :zone_info], ["POST", "/api/zone/create", :zone_create, true],
          ["POST", "/api/zone/set", :zone_set, true], ["POST", "/api/zone/delete", :zone_delete, true],
          ["POST", "/api/area/create", :area_create, true], ["POST", "/api/area/set", :area_set, true],
          ["GET", "/api/protos", :protos], ["GET", "/api/proto", :proto_info],
          ["POST", "/api/proto/create", :proto_create, true], ["POST", "/api/proto/set", :proto_set, true],
          ["POST", "/api/proto/delete", :proto_delete, true],
          ["POST", "/api/generate/preview", :generate_preview], ["POST", "/api/generate/create", :generate_create, true],
          ["POST", "/api/clone", :clone, true]
        ].freeze

        MAP_LIMIT = 3000
        SEARCH_SCAN = 60_000

        # The area as builders see it in the studio: its draft if any.
        def view_area(ctx, key)
          area = ws.draft(key)&.area || world.areas[key] or raise NotFound, "no area #{key}"
          raise PermissionDenied, "area #{key}" unless area_visible?(ctx, area) || draft_owner?(ctx, area)

          area
        end

        def visible_areas(ctx)
          (world.areas.values + ws.drafts.values.map(&:area).reject { |a| world.areas.key?(a.key) })
            .select { |a| area_visible?(ctx, a) || draft_owner?(ctx, a) }
        end

        # The areas a builder sees, each as their working copy: the draft
        # when one exists, otherwise live.
        def working_areas(ctx) = visible_areas(ctx).map { |a| ws.draft(a.key)&.area || a }

        def draft_owner?(ctx, area)
          d = ws.draft(area.key)
          d && !world.areas.key?(area.key) && d.editors.include?(ctx.account.name.downcase)
        end

        # -- explorer ---------------------------------------------------------------------

        def tree(ctx, p)
          parent = p["parent"].to_s.empty? ? nil : p["parent"].to_s.downcase
          geo = ws.geo_draft&.geo || world.geography
          zones = geo.children(parent).select { |z| ctx.can?("admin") || zone_visible?(ctx, z, geo) }.map do |z|
            { "key" => z.key, "level" => z.level, "name" => z.name, "children" => geo.children(z.key).size,
              "owners" => z.owners, "draft" => !ws.geo_draft.nil? && !world.geography.key?(z.key) }
          end
          areas = visible_areas(ctx).select { |a| a.parent == parent }.sort_by(&:key).map { |a| area_row(a) }
          { "parent" => parent, "zones" => zones, "areas" => page(p, areas, default: 200), "levels" => geo.levels,
            "geography_draft" => !ws.geo_draft.nil? }
        end

        # A builder sees zones they own or that contain areas they build in.
        def zone_visible?(ctx, zone, geo)
          return true if world.can_build_zone?(ctx.account, zone, geo)

          keys = geo.zones.values.select { |z| geo.ancestors(z.key).any? { |a| a.key == zone.key } }.map(&:key)
          world.areas.values.any? { |a| keys.include?(a.parent) && world.can_build?(ctx.account, a) }
        end

        def area_row(a)
          d = ws.draft(a.key)
          { "key" => a.key, "name" => a.name, "rooms" => a.rooms.size, "parent" => a.parent,
            "live" => world.areas.key?(a.key), "draft" => !d.nil?, "editors" => d&.editors,
            "publishing" => d&.publishing ? true : false, "preparing" => ws.preparing?(a.key) }
        end

        # Bounded search over what the builder may see.
        def search(ctx, p)
          q = str(p, "q").downcase[0, 80]
          kind = (p["kind"] || "room").to_s
          scanned = 0
          out = []
          want = int(p, "limit", 100).clamp(1, 500)
          visible_areas(ctx).each do |a|
            case kind
            when "room"
              a.rooms.each_value do |r|
                scanned += 1
                out << { "id" => r.id, "name" => r.name, "area" => a.key } if r.name.downcase.include?(q) || r.id.include?(q)
                break if scanned > SEARCH_SCAN || out.size >= want
              end
            when "proto"
              a.prototypes.each_value do |pr|
                out << { "id" => pr.id, "name" => pr.name, "kind" => pr.kind } if pr.name.downcase.include?(q) || pr.id.include?(q)
              end
            when "area"
              out << area_row(a) if a.key.include?(q) || a.name.downcase.include?(q)
            else raise BadRequest, "kind is room, proto or area"
            end
            break if scanned > SEARCH_SCAN || out.size >= want
          end
          { "kind" => kind, "q" => q, "results" => out.first(want), "truncated" => scanned > SEARCH_SCAN }
        end

        def terrains(_ctx, _p)
          ids = @engine.content.all(:terrain).map { |d| d.id.to_s } | world.geography.terrains.keys | ["default"]
          ids.sort.to_h { |id| [id, world.terrain(id).to_h.slice(:symbol, :color, :name).transform_keys(&:to_s)] }
        end

        # -- areas --------------------------------------------------------------------------

        def area_info(ctx, p)
          key = key!(p)
          area = view_area(ctx, key)
          d = ws.draft(key)
          target = Struct.new(:fields, :object).new(Building::Forms.area, area)
          { "area" => area_row(area), "fields" => fields(target), "prototypes" => area.prototypes.size,
            "resets" => area.resets.size, "records" => area.records.transform_values(&:size),
            "revisions" => ws.revisions(key).size, "base_version" => d&.base_version, "live_version" => world.areas[key]&.def_version,
            "stale" => d ? Building::Workspace.stale?(d, world.areas[key]) : false,
            "history" => d ? History.for(d).summary(ctx.account.name) : nil }
        end

        def area_set(ctx, p)
          key = key!(p)
          draft_scope(ctx, key)
          target = WB.area_target(ctx, key)
          change(ctx, key, "area #{key}: #{p['field']}", [[:meta]]) { set_field(ctx, target, str(p, "field"), p["value"].to_s) }
          area_info(ctx, p)
        end

        # A new area starts as a draft inside a zone the builder owns (or anywhere for admins).
        def area_create(ctx, p)
          key = key!(p, "key")
          raise ValidationError, "area #{key} already exists" if world.areas.key?(key) || ws.draft(key)

          zone = p["zone"].to_s.downcase
          if zone.empty?
            ctx.require!("admin")
            zone = nil
          else
            z = world.geography[zone] or raise NotFound, "no zone #{zone}"
            raise PermissionDenied, "zone #{zone}" unless world.can_build_zone?(ctx.account, z)
          end
          ws.start(key, by: ctx.account.name.downcase, name: str(p, "name", required: false), parent: zone)
          { "area" => area_row(ws.draft(key).area) }
        end

        def rooms(ctx, p)
          area = view_area(ctx, key!(p))
          q = p["q"].to_s.downcase
          list = area.rooms.values
          list = list.select { |r| r.name.downcase.include?(q) || r.id.include?(q) } unless q.empty?
          list = list.sort_by(&:id).map { |r| { "id" => r.id, "name" => r.name, "terrain" => r.attrs["terrain"], "coords" => r.coords } }
          page(p, list)
        end

        # -- map -------------------------------------------------------------------------------

        # Rooms of one floor inside a window, with exits: bounded to
        # MAP_LIMIT rooms. Rooms without coordinates get positions from
        # their exits (marked "auto"); coordinates stay optional.
        def map(ctx, p)
          key = key!(p)
          area = view_area(ctx, key)
          z = int(p, "z", 0)
          pos = positions(area)
          x0, y0, x1, y1 = %w[x0 y0 x1 y1].map { |k| int(p, k) }
          window = x0 && y0 && x1 && y1
          sel = pos.select { |_, c| c[2] == z && (!window || (c[0].between?(x0, x1) && c[1].between?(y0, y1))) }
          truncated = sel.size > MAP_LIMIT
          sel = sel.first(MAP_LIMIT).to_h
          placed_by_proto = Hash.new { |h, k| h[k] = [] }
          area.resets.each { |r| placed_by_proto[r["room"]] << { "id" => r["id"], "proto" => r["proto"], "type" => r["type"], "limit" => r["limit"] } }
          overlay = overlay_lookup(p)
          rooms = sel.map do |id, c|
            r = area.rooms[id]
            t = world.terrain(r.attrs["terrain"] || area.env["terrain"] || "default")
            # Defaults are left out (no flags, nothing placed, ...): a map
            # window holds thousands of rooms.
            room = { "id" => id, "name" => r.name, "x" => c[0], "y" => c[1], "z" => c[2],
                     "terrain" => t.id, "symbol" => t.symbol, "color" => t.color,
                     "exits" => r.exits.values.map do |ex|
                       e = { "dir" => ex.direction, "to" => ex.to }
                       e["flags"] = ex.flags.to_a unless ex.flags.empty?
                       e["requires"] = ex.requires unless ex.requires.nil? || ex.requires.empty?
                       e["other_area"] = true unless area.rooms.key?(ex.to)
                       e
                     end }
            room["auto"] = true if r.coords.nil?
            room["flags"] = r.flags.to_a unless r.flags.empty?
            room["placed"] = placed_by_proto[id] if placed_by_proto.key?(id)
            if overlay && (o = overlay.(id))
              room["overlay"] = o
            end
            room
          end
          floors = pos.values.map { |c| c[2] }.uniq.sort
          bounds = pos.values.select { |c| c[2] == z }
          { "area" => key, "z" => z, "floors" => floors, "rooms" => rooms, "truncated" => truncated,
            "unplaced" => area.rooms.size - pos.size, "draft" => !ws.draft(key).nil?,
            "bounds" => bounds.empty? ? nil : [bounds.map { |c| c[0] }.min, bounds.map { |c| c[1] }.min, bounds.map { |c| c[0] }.max, bounds.map { |c| c[1] }.max] }
        end

        # (1.0.0) With overlays=1, each room shown also says what holds it:
        # territories (outermost first), its property and how many resource
        # deposits are there. Only for rooms that are live (a room new in a
        # draft belongs to none yet); rooms with none are left plain. Builders
        # see on the map what the room inspector shows them.
        def overlay_lookup(p)
          return nil unless %w[1 true yes].include?(p["overlays"].to_s)

          tr = @engine.territories
          pr = @engine.properties
          ex = @engine.extraction
          cs = @engine.construction
          lambda do |id|
            room = world.room(id) or next nil
            o = {}
            if tr&.active?
              hs = tr.at(room)
              o["territory"] = hs.map { |h| { "id" => h.id, "name" => h.name } } unless hs.empty?
            end
            if pr&.active? && (e = pr.at(room))
              o["property"] = { "id" => e.id, "name" => e.name, "entrance" => pr.borders(e).any? { |r, _, _| r.equal?(room) } }
            end
            if ex&.active?
              n = ex.deposits_in(room).size
              o["deposits"] = n if n.positive?
            end
            if cs&.active?
              if (st = cs.structure_at(room))
                o["structure"] = { "id" => st["id"], "name" => st["name"], "state" => st["state"] }
              end
              at = cs.structures_on(room).map { |x| { "id" => x["id"], "name" => x["name"], "kind" => x["work"], "state" => x["state"] } }
              o["built"] = at unless at.empty?
              pj = cs.projects_at(room.id).map { |x| { "id" => x["id"], "name" => x["name"], "status" => x["status"] } }
              o["projects"] = pj unless pj.empty?
            end
            o.empty? ? nil : o
          end
        end

        DELTA = { "north" => [0, 1, 0], "south" => [0, -1, 0], "east" => [1, 0, 0], "west" => [-1, 0, 0],
                  "northeast" => [1, 1, 0], "northwest" => [-1, 1, 0], "southeast" => [1, -1, 0], "southwest" => [-1, -1, 0],
                  "up" => [0, 0, 1], "down" => [0, 0, -1] }.freeze

        # Coordinates where set; positions derived from exits for the rest.
        # Cached per area until its definition changes (def_version), so
        # panning a large map does not recompute the layout.
        def positions(area)
          hit = area.instance_variable_get(:@studio_positions)
          return hit[1] if hit && hit[0] == area.def_version

          pos = compute_positions(area)
          area.instance_variable_set(:@studio_positions, [area.def_version, pos])
          pos
        end

        def compute_positions(area)
          pos = {}
          taken = {}
          maxx = nil
          put = lambda do |id, c|
            pos[id] = c
            taken[c] = true
            maxx = c[0] if maxx.nil? || c[0] > maxx
          end
          spread = lambda do |queue|
            until queue.empty?
              room = queue.shift
              room.exits.each_value do |ex|
                nxt = area.rooms[ex.to] or next
                next if pos.key?(nxt.id) || (d = DELTA[ex.direction]).nil?

                c = pos[room.id]
                np = [c[0] + d[0], c[1] + d[1], c[2] + d[2]]
                next if taken[np]

                put.(nxt.id, np)
                queue << nxt
              end
            end
          end
          placed = area.rooms.each_value.select(&:coords)
          placed.each { |r| put.(r.id, r.coords) }
          spread.(placed.dup)
          # Rooms not reachable from placed ones (or whose spot was taken)
          # start clusters of their own to the right of everything so far.
          if pos.size < area.rooms.size
            area.rooms.keys.sort.each do |id|
              next if pos.key?(id)

              c = [maxx.nil? ? 0 : maxx + 2, 0, 0]
              c = [c[0], c[1] + 1, 0] while taken[c]
              put.(id, c)
              spread.([area.rooms[id]])
            end
          end
          pos
        end

        # -- rooms ------------------------------------------------------------------------------

        def room_and_area(ctx, id)
          key = id.split(":").first
          area = view_area(ctx, key)
          room = area.rooms[id] or raise NotFound, "no room #{id}"
          [area, room]
        end

        def room_info(ctx, p)
          id = ref!(p)
          area, room = room_and_area(ctx, id)
          target = Struct.new(:fields, :object).new(Building::Forms.room, room)
          live = world.room(id)
          json = area.cached_room_json(id) || JSON.generate(room.to_h)
          { "id" => id, "etag" => etag(json), "fields" => fields(target), "draft" => !ws.draft(area.key).nil?,
            "exits" => room.exits.values.map do |ex|
              t = Struct.new(:fields, :object).new(Building::Forms.exit, ex)
              { "dir" => ex.direction, "to" => ex.to, "fields" => fields(t) }
            end,
            "placed" => area.resets.select { |r| r["room"] == id },
            "live_contents" => live ? live.contents.map { |e| { "id" => e.id, "name" => e.name, "kind" => e.class.kind } }.first(100) : [] }
        end

        # Optimistic concurrency: a write may carry the etag the builder
        # saw; if the room changed since (another builder), it is refused
        # with the current state.
        def check_etag!(area, room, given)
          return if given.nil? || given.to_s.empty?

          now = etag(area.cached_room_json(room.id) || JSON.generate(room.to_h))
          raise Conflict.new("#{room.id} was changed by someone else", { "etag" => now }) unless now == given
        end

        def room_set(ctx, p)
          id = ref!(p)
          key = id.split(":").first
          scope = draft_scope(ctx, key)
          room = scope.area.rooms[id] or raise NotFound, "no room #{id} in the draft"
          check_etag!(scope.area, room, p["etag"])
          target = WB.room_target(ctx, id, nil, [])
          change(ctx, key, "room #{id}: #{p['field']}", [[:room, id]]) { set_field(ctx, target, str(p, "field"), p["value"].to_s) }
          room_info(ctx, p)
        end

        def room_move(ctx, p)
          ref!(p) # checked here; room_set reads it again
          coords = [p["x"], p["y"], p["z"] || 0].map { |v| Integer(v.to_s) }
          room_set(ctx, p.merge("field" => "coords", "value" => coords.join(" ")))
        end

        def room_create(ctx, p)
          key = key!(p)
          scope = draft_scope(ctx, key)
          rkey = p["key"].to_s.downcase
          name = (p["name"] || "An unfinished room").to_s[0, Entity::MAX_NAME]
          room = nil
          parts = [[:meta]]
          from_id = p["from"] && ref!(p, "from")
          parts << [:room, from_id] if from_id
          new_id = rkey.empty? ? nil : scope.area.room_ref(rkey)
          parts << [:room, new_id] if new_id
          change(ctx, key, "create room", parts) do
            room = scope.create_room(rkey, name)
            room.coords = [p["x"], p["y"], p["z"] || 0].map(&:to_i) if p["x"] && p["y"]
            if from_id && p["dir"]
              from = scope.area.rooms[from_id] or raise NotFound, "no room #{from_id} in the draft"
              dir = Directions.normalize(p["dir"].to_s)
              scope.link(from, dir, room)
              back = Directions.reverse(dir)
              scope.link(room, back, from) if back && p["back"] != false
            end
            scope.changed!(room)
          end
          # The new room's key is known only now: make it undoable as a whole.
          fix_new_room_history(key, room.id) unless new_id
          room_info(ctx, { "id" => room.id })
        end

        def fix_new_room_history(key, id)
          h = History.for(ws.draft(key))
          e = h.undo_stack.last or return
          return if e.parts.include?([:room, id])

          e.parts << [:room, id]
          e.before << nil
          e.after << snapshot(key, [:room, id])
        end

        def room_delete(ctx, p)
          id = ref!(p)
          key = id.split(":").first
          scope = draft_scope(ctx, key)
          raise ValidationError, "the start room cannot be deleted" if id == @engine.config["game.start_room"]

          room = scope.area.rooms[id] or raise NotFound, "no room #{id} in the draft"
          check_etag!(scope.area, room, p["etag"])
          linked = scope.area.rooms.values.select { |r| r.exits.each_value.any? { |ex| ex.to == id } }.map(&:id)
          change(ctx, key, "delete room #{id}", [[:room, id], [:meta], *linked.map { |r| [:room, r] }]) do
            scope.delete_room(id, nil)
            scope.area.resets.reject! { |r| r["room"] == id }
            scope.changed!(:meta)
          end
          { "deleted" => id }
        end

        # -- exits ------------------------------------------------------------------------------

        def exit_create(ctx, p)
          id = ref!(p, "room")
          key = id.split(":").first
          scope = draft_scope(ctx, key)
          from = scope.area.rooms[id] or raise NotFound, "no room #{id} in the draft"
          dir = Directions.normalize(str(p, "dir").downcase)
          raise ValidationError, "invalid exit name '#{dir}'" unless Directions.valid_name?(dir)
          raise ValidationError, "there is already an exit #{dir}" if from.get_exit(dir)

          to = ref!(p, "to")
          target = scope.area.rooms[to]
          unless target
            # Another area: a live room in an area this builder may build
            # (no exits into other universes; and no hint whether such a room exists).
            other = world.areas[to.split(":").first]
            raise PermissionDenied, "area #{to.split(':').first}" unless other && area_visible?(ctx, other)
            raise ValidationError, "no room #{to}" unless world.room(to)
          end
          back = p["back"] == false ? nil : Directions.reverse(dir)
          back = nil if back && (target.nil? || target.get_exit(back))
          parts = [[:room, id]]
          parts << [:room, to] if back
          change(ctx, key, "exit #{dir} from #{id}", parts) do
            scope.link(from, dir, to)
            scope.link(target, back, from) if back
            Array(p["flags"]).each { |f| from.get_exit(dir).set_flag(f.to_s) if Exit::FLAGS.include?(f.to_s) }
            scope.changed!(from)
          end
          room_info(ctx, { "id" => id })
        end

        def exit_set(ctx, p)
          id = ref!(p, "room")
          key = id.split(":").first
          scope = draft_scope(ctx, key)
          room = scope.area.rooms[id] or raise NotFound, "no room #{id} in the draft"
          check_etag!(scope.area, room, p["etag"])
          dir = str(p, "dir")
          target = WB.exit_target(ctx, "#{id.split(':', 2).last}/#{dir}", nil, [])
          change(ctx, key, "exit #{dir} of #{id}: #{p['field']}", [[:room, id]]) { set_field(ctx, target, str(p, "field"), p["value"].to_s) }
          room_info(ctx, { "id" => id })
        end

        def exit_delete(ctx, p)
          id = ref!(p, "room")
          key = id.split(":").first
          scope = draft_scope(ctx, key)
          room = scope.area.rooms[id] or raise NotFound, "no room #{id} in the draft"
          dir = Directions.normalize(str(p, "dir"))
          ex = room.get_exit(dir) or raise NotFound, "no exit #{dir}"
          other = scope.area.rooms[ex.to]
          back = p["back"] != false && other&.exits&.values&.find { |b| b.to == id }
          parts = [[:room, id]]
          parts << [:room, other.id] if back
          change(ctx, key, "delete exit #{dir} of #{id}", parts) do
            room.remove_exit(dir)
            scope.changed!(room)
            if back
              other.remove_exit(back.direction)
              scope.changed!(other)
            end
          end
          room_info(ctx, { "id" => id })
        end

        # -- bulk and placement ------------------------------------------------------------------

        def bulk(ctx, p)
          key = key!(p)
          scope = draft_scope(ctx, key)
          ids = Array(p["ids"]).map(&:to_s).first(5000)
          ids = scope.area.rooms.keys if ids.empty? && p["all"] == true
          raise BadRequest, "ids (or all: true) required" if ids.empty?

          field = Building::Forms.room.find { |f| f.name == str(p, "field") } or raise BadRequest, "no room field #{p['field']}"
          rooms = ids.filter_map { |i| scope.area.rooms[i] }
          ec = WB::EditContext.new(ctx, scope)
          change(ctx, key, "bulk #{field.name} on #{rooms.size} rooms", rooms.map { |r| [:room, r.id] }) do
            rooms.each { |r| field.set.(r, p["value"].to_s, ec) }
            rooms.each { |r| scope.area.room_changed(r) }
            scope.changed!(:meta)
          end
          { "changed" => rooms.size }
        end

        def reset_add(ctx, p)
          key = key!(p)
          scope = draft_scope(ctx, key)
          room = ref!(p, "room")
          raise NotFound, "no room #{room} in the draft" unless scope.area.rooms.key?(room)

          proto = scope.find_proto(ref!(p, "proto")) or raise NotFound, "no prototype #{p['proto']}"
          limit = int(p, "limit", 1).clamp(1, 100)
          reset = { "id" => SecureRandom.hex(4), "type" => proto.kind, "proto" => proto.id, "room" => room, "limit" => limit }
          change(ctx, key, "place #{proto.id} in #{room}", [[:meta]]) do
            scope.area.resets << reset
            scope.changed!(:meta)
          end
          { "reset" => reset }
        end

        def reset_delete(ctx, p)
          key = key!(p)
          scope = draft_scope(ctx, key)
          rid = str(p, "id")
          raise NotFound, "no reset #{rid}" unless scope.area.resets.any? { |r| r["id"].to_s == rid }

          change(ctx, key, "remove placement #{rid}", [[:meta]]) do
            scope.area.resets.reject! { |r| r["id"].to_s == rid }
            scope.changed!(:meta)
          end
          { "deleted" => rid }
        end

        # -- zones -------------------------------------------------------------------------------

        def zone_info(ctx, p)
          key = str(p, "key").downcase
          geo = ws.geo_draft&.geo || world.geography
          zone = geo[key] or raise NotFound, "no zone #{key}"
          raise PermissionDenied, "zone #{key}" unless ctx.can?("admin") || zone_visible?(ctx, zone, geo)

          target = Struct.new(:fields, :object).new(Building::Forms.zone, zone)
          { "key" => key, "fields" => fields(target), "records" => zone.records.transform_values(&:size),
            "draft" => !ws.geo_draft.nil? }
        end

        def zone_create(ctx, p)
          geo = geo_scope(ctx)
          level = str(p, "level").downcase
          key = key!(p, "key")
          parent = p["parent"].to_s.downcase
          parent = nil if parent.empty?
          if parent
            pz = geo[parent] or raise NotFound, "no zone #{parent}"
            raise PermissionDenied, "zone #{parent}" unless world.can_build_zone?(ctx.account, pz, geo)
          else
            ctx.require!("admin")
          end
          change(ctx, YamiMUD::World::GEO_KEY, "create zone #{key}", [[:geo]]) do
            z = geo.create(key, level: level, name: str(p, "name")[0, Entity::MAX_NAME], parent: parent)
            z.replace_owners([ctx.account.name]) unless ctx.can?("admin")
            ws.save_geo(by: ctx.account.name.downcase)
          end
          zone_info(ctx, { "key" => key })
        end

        def zone_set(ctx, p)
          key = str(p, "key").downcase
          g = ws.geo_draft&.geo || world.geography
          zone = g[key] or raise NotFound, "no zone #{key}"
          raise PermissionDenied, "zone #{key}" unless world.can_build_zone?(ctx.account, zone, g)

          geo_scope(ctx)
          target = WB.zone_target(ctx, key)
          change(ctx, YamiMUD::World::GEO_KEY, "zone #{key}: #{p['field']}", [[:geo]]) { set_field(ctx, target, str(p, "field"), p["value"].to_s) }
          zone_info(ctx, { "key" => key })
        end

        def zone_delete(ctx, p)
          ctx.require!("admin")
          geo = geo_scope(ctx)
          key = str(p, "key").downcase
          change(ctx, YamiMUD::World::GEO_KEY, "delete zone #{key}", [[:geo]]) do
            geo.remove(key) or raise NotFound, "no zone #{key}"
            ws.save_geo(by: ctx.account.name.downcase)
          end
          { "deleted" => key, "note" => "publish the geography draft to apply; areas still in the zone block publishing" }
        end

        # -- prototypes -----------------------------------------------------------------------------

        def protos(ctx, p)
          area = view_area(ctx, key!(p))
          kind = p["kind"].to_s
          q = p["q"].to_s.downcase
          list = area.prototypes.values.select { |pr| (kind.empty? || pr.kind == kind) && (q.empty? || pr.name.downcase.include?(q) || pr.id.include?(q)) }
          page(p, list.sort_by(&:id).map { |pr| { "id" => pr.id, "kind" => pr.kind, "name" => pr.name, "mind" => !pr["mind"].nil?, "mechanism" => !pr["mechanism"].nil?, "resource" => !pr["resource"].nil? } })
        end

        def proto_info(ctx, p)
          id = ref!(p)
          area = view_area(ctx, id.split(":").first)
          proto = area.prototypes[id] or raise NotFound, "no prototype #{id}"
          target = Struct.new(:fields, :object).new(Building::Forms.prototype(proto.kind), proto)
          { "id" => id, "kind" => proto.kind, "etag" => etag(JSON.generate(proto.to_h)), "fields" => fields(target),
            "data" => proto.data, "placed" => area.resets.select { |r| r["proto"] == id }.size,
            "live" => world.prototype(id) ? world.npcs.count { |n| n.proto_id == id } : 0 }
        end

        def proto_create(ctx, p)
          key = key!(p)
          scope = draft_scope(ctx, key)
          kind = str(p, "kind")
          raise BadRequest, "kind is item or npc" unless Prototype::KINDS.include?(kind)

          proto = nil
          change(ctx, key, "create #{kind}", [[:meta]]) do
            proto = scope.create_prototype(p["key"].to_s.downcase, kind, p["name"] ? { "name" => p["name"].to_s[0, Entity::MAX_NAME] } : {})
          end
          h = History.for(ws.draft(key)).undo_stack.last
          if h && !h.parts.include?([:proto, proto.id])
            h.parts << [:proto, proto.id]
            h.before << nil
            h.after << snapshot(key, [:proto, proto.id])
          end
          proto_info(ctx, { "id" => proto.id })
        end

        def proto_set(ctx, p)
          id = ref!(p)
          key = id.split(":").first
          scope = draft_scope(ctx, key)
          proto = scope.area.prototypes[id] or raise NotFound, "no prototype #{id} in the draft"
          if p["etag"] && !p["etag"].to_s.empty? && etag(JSON.generate(proto.to_h)) != p["etag"]
            raise Conflict.new("#{id} was changed by someone else", { "etag" => etag(JSON.generate(proto.to_h)) })
          end
          target = WB.proto_target(ctx, proto.kind, id, nil)
          change(ctx, key, "#{id}: #{p['field']}", [[:proto, id]]) { set_field(ctx, target, str(p, "field"), p["value"]) }
          proto_info(ctx, { "id" => id })
        end

        def proto_delete(ctx, p)
          id = ref!(p)
          key = id.split(":").first
          scope = draft_scope(ctx, key)
          change(ctx, key, "delete #{id}", [[:proto, id], [:meta]]) { scope.delete_prototype(id) }
          { "deleted" => id }
        end

        # -- generation and cloning -------------------------------------------------------------------

        GEN_PREVIEW_LIMIT = 4000

        def gen_params(p)
          params = (p["params"] || {}).to_h { |k, v| [k.to_s, v.to_s[0, 40]] }
          seed = Integer((params.delete("seed") || p["seed"] || 1).to_s, exception: false) or raise BadRequest, "seed must be a whole number"
          [params, seed]
        end

        def generate_preview(_ctx, p)
          params, seed = gen_params(p)
          area = Generation.generate(str(p, "type"), key: "preview", seed: seed, params: params, content: @engine.content)
          raise ValidationError, "preview too large (#{area.rooms.size} rooms; at most #{GEN_PREVIEW_LIMIT})" if area.rooms.size > GEN_PREVIEW_LIMIT

          pos = positions(area)
          { "rooms" => area.rooms.values.map do |r|
            t = world.terrain(r.attrs["terrain"] || "default")
            c = pos[r.id] || [0, 0, 0]
            { "id" => r.id, "name" => r.name, "x" => c[0], "y" => c[1], "z" => c[2], "symbol" => t.symbol, "color" => t.color,
              "exits" => r.exits.values.map { |ex| { "dir" => ex.direction, "to" => ex.to, "flags" => ex.flags.to_a } } }
          end, "count" => area.rooms.size, "seed" => seed }
        end

        def generate_create(ctx, p)
          params, seed = gen_params(p)
          key = key!(p)
          raise ValidationError, "area #{key} already exists" if world.areas.key?(key) || ws.draft(key)

          zone = p["zone"].to_s.downcase
          area = Generation.generate(str(p, "type"), key: key, name: p["name"], seed: seed, params: params, content: @engine.content)
          if zone.empty?
            ctx.require!("admin")
          else
            z = world.geography[zone] or raise NotFound, "no zone #{zone}"
            raise PermissionDenied, "zone #{zone}" unless world.can_build_zone?(ctx.account, z)
            area.parent = zone
          end
          area.builders.replace([ctx.account.name.downcase])
          ws.adopt(area, by: ctx.account.name.downcase, origin: "generated")
          { "area" => area_row(area), "rooms" => area.rooms.size }
        end

        def clone(ctx, p)
          kind = str(p, "kind")
          source = str(p, "source").downcase
          case kind
          when "room", "proto"
            key = (p["area"] || source.split(":").first).to_s.downcase
            scope = draft_scope(ctx, key)
            src = kind == "room" ? (scope.find_room(source) || raise(NotFound, "no room #{source}")) : (scope.find_proto(source) || raise(NotFound, "no prototype #{source}"))
            src_area = src.is_a?(Room) ? src.area : world.areas[source.split(":").first] || scope.area
            raise PermissionDenied, "source area" unless area_visible?(ctx, src_area)

            made = nil
            change(ctx, key, "clone #{source}", [[:meta]]) do
              if kind == "room"
                made = scope.create_room(p["key"].to_s.downcase, src.name)
                made.description = src.description
                made.replace_flags(src.flags.to_a)
                made.load_attrs(src.attrs)
                made.replace_props(src.props)
                src.exits.each_value { |ex| made.add_exit(Exit.from_h(ex.to_h)) } if p["exits"]
                scope.changed!(made)
              else
                made = scope.create_prototype(p["key"].to_s.downcase, src.kind, Props.deep_copy(src.data))
              end
            end
            { "id" => made.id }
          when "area"
            WB.check_build!(ctx, view_area(ctx, source))
            new_key = key!(p, "key")
            raise ValidationError, "area #{new_key} already exists" if world.areas.key?(new_key) || ws.draft(new_key)

            src = ws.draft(source)&.area || world.areas[source]
            doc = JSON.parse(JSON.generate(src.to_h).gsub("\"#{source}:", "\"#{new_key}:"))
            doc["key"] = new_key
            area = YamiMUD::World::Publishing.detached_area(doc)
            area.builders.replace([ctx.account.name.downcase])
            ws.adopt(area, by: ctx.account.name.downcase, origin: "clone")
            { "area" => area_row(area) }
          else raise BadRequest, "kind is room, proto or area"
          end
        end
      end
    end
  end
end
