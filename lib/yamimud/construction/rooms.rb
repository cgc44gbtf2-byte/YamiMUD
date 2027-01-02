# frozen_string_literal: true

module YamiMUD
  module Construction
    # The rooms, exits, doors and fixtures a structure makes, and their
    # removal (mixed into Construction::System). Docs:
    # docs/CONSTRUCTION.md#rooms-and-exits.
    #
    # Rooms are the world's own rooms, made in the site's area and saved
    # with it. A structure only ever removes rooms and exits it made
    # itself, so no way that was there before it can be lost; taking one
    # down is refused while it would cut off someone else's structure, or
    # anyone standing beyond it. Inside a unit that fails, rooms made are
    # removed again and rooms removed come back, with their exits, what
    # was in them and who was there (the property system's guards).
    module Rooms
      def guard_room!(room) = props.guard_room!(room)

      def room_key(st, key, n = nil) = n ? "#{st['id']}_x#{n}_#{key}" : "#{st['id']}_#{key}"

      # Makes the rooms `list` of a blueprint for a structure, joined to
      # `site` by `dir` (and back by `rev`). `known`: rooms the structure
      # has already, by blueprint key (an upgrade adds to them). Returns
      # {key => room} for the rooms made.
      def make_rooms!(st, bp, site, dir, rev, coords: nil, seq: nil, known: {})
        list = Array(bp["rooms"])
        return {} if list.empty?

        area = site.area
        made = {}
        guard_room!(site)
        list.each do |r|
          key = r["key"].to_s
          next if known[key]

          room = world.create_room(area, room_key(st, key, seq), r["name"].to_s.strip, description: r["description"].to_s)
          eco.on_rollback { world.room(room.id) && world.remove_room(area, room, site) } if in_unit?
          dress_room!(room, r)
          # (on the map of its site: part of an area may lie in another space)
          space = world.room_space(site)
          room.set_attr("map_space", space) if room.attrs["map_space"].nil? && space != world.map_space(area)
          room.coords = coords[key] if coords && coords[key] && !world.room_at(space, coords[key])
          made[key] = room
          (st["rooms"] ||= []) << room.id
          (st["room_keys"] ||= {})[key] = room.id
          (st["restricted"] ||= {})[room.id] = r["restricted"].to_s if r["restricted"]
        end
        all = known.merge(made)
        entrance = all[(bp["entrance"] || list.first["key"]).to_s]
        if dir && entrance && made.value?(entrance)
          door = bp["door"]
          link_pair!(st, site, dir, entrance, rev, door: door && (door["name"] || "door"), locked: door && door["locked"], outside: true)
        end
        list.each do |r|
          from = all[r["key"].to_s] or next
          (r["exits"] || {}).each do |d, to|
            spec = to.is_a?(Hash) ? to : { "to" => to }
            dest = all[spec["to"].to_s] or next
            d = Directions.normalize(d.to_s)
            next if from.exits.key?(d)
            next unless made.value?(from) || made.value?(dest)

            back = Directions.reverse(d)
            guard_room!(from)
            guard_room!(dest)
            raise ValidationError, "#{dest.name} already has a way #{back}." if dest.exits.key?(back)

            link_pair!(st, from, d, dest, back, door: spec["door"], locked: spec["locked"])
          end
        end
        list.each do |r|
          room = made[r["key"].to_s] or next
          Array(r["fixtures"]).each { |proto| place_fixture!(st, proto, room) }
        end
        made
      end

      def dress_room!(room, r)
        (r["attrs"] || {}).each { |k, v| room.set_attr(k, v) }
        Array(r["flags"]).each { |f| room.set_flag(f.to_s) }
        (r["props"] || {}).each { |k, v| room[k.to_s] = v }
        room["structure_function"] = r["function"].to_s if r["function"]
        room.area&.room_changed(room)
      end

      # A way both ways. `outside`: `a` is not the structure's own room
      # (the exit there is remembered, to be taken away with the structure).
      def link_pair!(st, a, dir, b, rev, door: nil, locked: nil, outside: false)
        world.link(a, dir, b)
        world.link(b, rev, a)
        (st["exits"] ||= []) << [a.id, dir] if outside
        return unless door

        [[a, dir], [b, rev]].each do |r, d|
          ex = r.exits[d]
          ex.door_name = door.to_s[0, 30]
          ex.set_flag("door")
          ex.set_flag("closed")
          ex.set_flag("locked") if locked
          (st["doors"] ||= []) << [r.id, d]
          r.area&.room_changed(r)
        end
        st["locked"] = true if locked
      end

      # Something standing in a room for as long as the structure does.
      def place_fixture!(st, proto, room)
        world.spawn_allowed!(proto)
        item = world.spawn(proto, into: room, spawned_by: "construction")
        item.set_flag("no_take")
        item["structure"] = st["id"]
        eco.on_rollback { world.destroy(item) if item.world } if in_unit?
        (st["fixtures"] ||= []) << item.id
        item
      end

      # -- removal ---------------------------------------------------------------------------------

      # Rooms that could no longer be reached from the site if the
      # structure's rooms and exits went (within the areas it touches).
      def stranded_by(st)
        site = world.room(st["site"].to_s) or return []
        mine = Array(st["rooms"]).to_set
        cut = Array(st["exits"]).to_set { |rid, d| "#{rid}|#{d}" }
        areas = ([st["site"], st["target"]].compact + mine.to_a).map { |id| id.split(":").first }.uniq
        walk = lambda do |skip|
          seen = Set[site.id]
          queue = [site]
          until queue.empty?
            r = queue.shift
            r.exits.each do |d, ex|
              to = ex.to.to_s
              next if seen.include?(to) || !areas.include?(to.split(":").first)
              next if skip && (mine.include?(to) || cut.include?("#{r.id}|#{d}"))

              nr = world.room(to) or next
              seen << to
              queue << nr
            end
          end
          seen
        end
        (walk.call(false) - walk.call(true) - mine).to_a
      end

      # Why a structure's rooms and exits can't go now (nil: they can).
      def removal_refusal(st)
        mine = Array(st["rooms"])
        inside = structures.select { |o| o["id"] != st["id"] && (mine.include?(o["site"]) || mine.include?(o["target"])) }
        return "#{inside.first['name']} stands in #{st['name']}: it has to go first." unless inside.empty?

        busy = live_projects.find { |p| p["structure"] != st["id"] && (mine.include?(p["site"]) || mine.include?(p["target"])) }
        return "#{busy['name']} is being built in #{st['name']}." if busy

        lost = stranded_by(st)
        return nil if lost.empty?

        other = lost.filter_map { |rid| structure_at(rid) || structures_on(rid).first }.find { |o| o["id"] != st["id"] }
        return "#{other['name']} would be cut off." if other

        r = lost.filter_map { |rid| world.room(rid) }.find(&:any_character?)
        r ? "Someone in #{r.name} would be cut off." : nil
      end

      # Takes away everything a structure made: its fixtures, its rooms
      # (what was in them, and who, goes to the site) and the exits and
      # doors it put on rooms that stay.
      def remove_built!(st)
        site = world.room(st["site"].to_s)
        Array(st["fixtures"]).each do |id|
          item = world.find(id) or next
          after_commit { world.destroy(item) if item.world }
        end
        Array(st["doors"]).each do |rid, d|
          next if Array(st["rooms"]).include?(rid)

          r = world.room(rid) or next
          ex = r.exits[d] or next
          next unless st["work"] == "barrier" || Array(st["exits"]).none? { |er, ed| er == rid && ed == d }

          guard_room!(r)
          %w[door closed locked].each { |f| ex.clear_flag(f) }
          ex.door_name = nil
          r.area&.room_changed(r)
        end
        Array(st["exits"]).each do |rid, d|
          r = world.room(rid) or next
          guard_room!(r)
          world.unlink(r, d)
        end
        Array(st["rooms"]).each do |rid|
          room = world.room(rid) or next
          props.remove_room!(room, site)
        end
        if (p = property_of(st)) && !Array(st["rooms"]).empty?
          props.guard_estate!(p)
          p.st["rooms_add"] = Array(p.st["rooms_add"]) - Array(st["rooms"])
          props.dirty!(p)
          after_commit { props.reindex! }
          eco.on_rollback { props.reindex! } if in_unit?
        end
        st["rooms"] = []
        st["exits"] = []
        st["doors"] = []
        st["fixtures"] = []
      end

      # -- what owners change in their rooms -----------------------------------------------------

      def own_room!(c, st, room)
        raise ValidationError, "You aren't in a room of a structure." unless st && room && Array(st["rooms"]).include?(room.id)

        require!(c, st, "manage")
      end

      # Names or describes a room. With descriptions: approval, the text
      # waits for staff; with off, rooms keep their blueprint's text.
      def set_room_text!(c, st, room, what, text)
        own_room!(c, st, room)
        mode = policy("descriptions").to_s
        raise ValidationError, "Rooms keep their blueprint's text in this world." if mode == "off" && !staff?(c)

        text = what == "name" ? Construction.name!(text, "The name") : Construction.description!(text, "The description")
        if mode == "approval" && !staff?(c)
          id = next_id("t")
          @state["pending_text"][id] = { "id" => id, "structure" => st["id"], "room" => room.id, "what" => what, "text" => text,
                                         "by" => c.id, "name" => c.name, "t" => now.round }
          state_dirty!
          publish(:construction_text_submitted, structure: st["id"], room: room.id, what: what, by: c, id: id)
          return :pending
        end
        apply_room_text!(st, room, what, text, by: c)
        :applied
      end

      def apply_room_text!(st, room, what, text, by: nil)
        what == "name" ? room.name = text : room.description = text
        room.area&.room_changed(room)
        (st["custom_text"] ||= {})[room.id] = true
        history!(st, what == "name" ? "renamed_room" : "described_room", room: room.id, by: actor_ref(by))
        audit!(:room_text, by: by, structure: st["id"], room: room.id, what: what)
        publish(:construction_room_changed, structure: st["id"], room: room.id, what: what, by: by)
      end

      # Staff: approve or reject a text that waits.
      def review_text!(by, id, approve)
        staff!(by)

        t = @state["pending_text"].delete(id.to_s) or raise ValidationError, "No text #{id} is waiting."
        state_dirty!
        st = structure(t["structure"])
        room = world.room(t["room"])
        apply_room_text!(st, room, t["what"], t["text"], by: by) if approve && st && room
        audit!(approve ? :text_approved : :text_rejected, by: by, structure: t["structure"], room: t["room"], author: t["by"])
        (who = world.find(t["by"])) && tell(who, "{yellow}Your #{t['what']} for #{room&.name || 'a room'} was #{approve ? 'approved' : 'turned down'}.{x}")
        t
      end

      def pending_texts = @state["pending_text"].values

      def rename_structure!(c, st, name)
        require!(c, st, "manage")
        st["name"] = Construction.name!(name, "The name")
        history!(st, "renamed", name: st["name"], by: actor_ref(c))
        after_commit { sync_objective!(st, register: true) if st["objective"] }
        refresh_site_protocols(st["site"])
        st["name"]
      end

      # The function of a room, among those its blueprint offers.
      def set_room_function!(c, st, room, fn)
        own_room!(c, st, room)
        bp = @defs.blueprint(st["blueprint"])
        offered = bp&.[]("room_functions") || {}
        fn = fn.to_s.downcase.tr(" ", "_")
        cur = room["structure_function"].to_s
        if fn == "none"
          spec = nil
        else
          spec = offered[fn] or raise ValidationError, "Functions here: #{offered.empty? ? 'none' : offered.keys.join(', ')} (or none)."
        end
        old = offered[cur]
        Array(old&.[]("flags")).each { |f| room.clear_flag(f.to_s) unless structure_flags(st).include?(f.to_s) }
        (old&.[]("props") || {}).each_key { |k| room[k.to_s] = nil }
        Array(spec&.[]("flags")).each { |f| room.set_flag(f.to_s) }
        (spec&.[]("props") || {}).each { |k, v| room[k.to_s] = v }
        room["structure_function"] = spec ? fn : nil
        room.area&.room_changed(room)
        history!(st, "room_function", room: room.id, function: fn, by: actor_ref(c))
        publish(:construction_room_changed, structure: st["id"], room: room.id, what: "function", by: c)
        fn
      end

      # Hangs a door on a way inside the structure (or its entrance), or
      # takes one down.
      def set_door!(c, st, room, dir, name: nil, remove: false)
        own_room!(c, st, room)
        d = Directions.normalize(dir.to_s)
        ex = room.exits[d] or raise ValidationError, "There is no way #{dir} here."
        other = world.room(ex.to.to_s)
        inside = other && Array(st["rooms"]).include?(other.id)
        entrance = other && Array(st["exits"]).any? { |rid, ed| rid == other.id && world.room(rid)&.exits&.[](ed)&.to.to_s == room.id }
        raise ValidationError, "That way leads out of #{st['name']}." unless inside || entrance

        back = world.reverse_exit(room, ex)
        pairs = [[room, ex, d], [other, back, back&.direction]].select { |_, e, _| e }
        if remove
          raise ValidationError, "There is no door there." unless ex.door?

          pairs.each do |r, e, dd|
            %w[door closed locked].each { |f| e.clear_flag(f) }
            e.door_name = nil
            st["doors"] = Array(st["doors"]) - [[r.id, dd]]
            r.area&.room_changed(r)
          end
        else
          raise ValidationError, "There is a door there already." if ex.door?

          n = name.to_s.strip.empty? ? "door" : Construction.name!(name, "The door's name").downcase
          pairs.each do |r, e, dd|
            e.door_name = n
            e.set_flag("door")
            (st["doors"] ||= []) << [r.id, dd]
            r.area&.room_changed(r)
          end
        end
        history!(st, remove ? "door_removed" : "door", room: room.id, dir: d, by: actor_ref(c))
        true
      end
    end
  end
end
