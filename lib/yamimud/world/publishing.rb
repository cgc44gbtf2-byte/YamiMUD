# frozen_string_literal: true

module YamiMUD
  class World
    # Replacing an area's definitions with a published draft (or a revision
    # being rolled back to) while the game runs.
    #
    # Live rooms that remain keep their identity and contents (players,
    # items, NPCs stay where they are); their definitions are overwritten.
    # New rooms are registered; removed rooms are evacuated to a fallback
    # room first. Everything is marked dirty, so the next snapshot writes it
    # atomically, and inheritance, coordinate and path caches are rebuilt.
    module Publishing
      # Builds a detached Area (not registered) from an area document:
      # drafts, revisions and generated areas use this.
      def self.detached_area(doc)
        raise ValidationError, "not an area document" unless doc.is_a?(Hash)

        doc = Attributes.settled(doc)
        area = Area.new(key: doc.fetch("key"), name: doc["name"] || doc["key"], builders: doc["builders"] || [],
                        reset_interval: doc["reset_interval"] || 600, flags: doc["flags"] || [],
                        props: Attributes.bare(doc["props"]))
        area.load_extras(doc)
        Array(doc["prototypes"]).each do |ph|
          proto = Prototype.from_h(ph)
          raise ValidationError, "prototype #{proto.id} is outside area #{area.key}" unless proto.area_key == area.key

          area.prototypes[proto.id] = proto
        end
        Array(doc["rooms"]).each_with_index do |rh, i|
          Jobs.checkpoint if (i & 127).zero? # sliced when run as a job (rollback)
          room = Room.from_h(rh, area: area)
          raise ValidationError, "room #{room.id} is outside area #{area.key}" unless room.id.start_with?("#{area.key}:")

          area.rooms[room.id] = room
        end
        area.resets.concat(Array(doc["resets"]).select { |r| r.is_a?(Hash) })
        area
      end

      # Areas whose publish is being applied (in slices, inside a job).
      def applying?(key) = (@applying ||= {}).key?(key.to_s)

      # Installs `draft` (a detached Area) as the live definition of its
      # area. `fallback` receives the contents of removed rooms.
      #
      # Inside a job this runs in slices: new rooms are registered first
      # (unreachable until an exit leads there), then changed rooms are
      # overwritten, then removed rooms are emptied and dropped in one step.
      # Every exit therefore always leads to an existing room. Rooms whose
      # definition JSON is unchanged are skipped. While it runs, live edits
      # of the area are refused and snapshots leave its definition for later,
      # so the area file on disk only ever holds the old or the new version.
      def apply_area(draft, fallback: nil)
        live = @areas[draft.key]
        unless live
          live = Area.new(key: draft.key, name: draft.name)
          @areas[live.key] = live
        end
        (@applying ||= {})[live.key] = true
        removed = live.rooms.keys - draft.rooms.keys
        # Occupants of removed rooms go to the fallback (e.g. the start
        # room), unless it is being removed itself; then to a remaining room.
        target = fallback unless fallback.nil? || removed.include?(fallback.id)

        copy_area_fields(live, draft)
        fresh = []
        changed = []
        draft.rooms.each_value do |droom|
          if (lroom = live.rooms[droom.id])
            # Equal JSON means an equal definition: nothing to copy.
            dj = draft.cached_room_json(droom.id)
            changed << [lroom, droom] unless dj && dj == live.cached_room_json(lroom.id)
          else
            fresh << droom
          end
        end
        fresh.each_with_index do |droom, i|
          Jobs.checkpoint if (i & 127).zero?
          droom.area = live
          live.rooms[droom.id] = droom
          register(droom)
          index_coords(droom)
        end
        changed.each_with_index do |(lroom, droom), i|
          Jobs.checkpoint if (i & 127).zero?
          copy_room(lroom, droom)
        end
        target ||= live.rooms.values.find { |r| !removed.include?(r.id) }
        removed.each { |id| remove_room(live, live.rooms[id], target, unlink: false) }
        drop_exits_to(removed)

        live.prototypes.each_key { |id| @prototypes.delete(id) }
        live.prototypes.replace(draft.prototypes)
        live.prototypes.each { |id, proto| @prototypes[id] = proto }
        live.resets.replace(draft.resets)
        live.dirty = true
        # Live room definitions now equal the draft's: reuse its room JSON.
        live.seed_room_json(draft.rooms.keys.filter_map { |id| (j = draft.cached_room_json(id)) && [id, j] }.to_h)
        # A forced publish or rollback may bring exits to rooms elsewhere
        # that are gone by now: they are dropped, not kept leading nowhere.
        drop_dangling_exits(live)
        rehome_areas!([live])
        @hard_dirty = true
        @mutations += 1
        geo_changed!
        live.rooms.each_value { |r| r.exits.each_value { |ex| schedule_exit_expiry(r, ex) if ex.temporary? } }
        schedule_area_resets(live)
        live
      ensure
        @applying&.delete(draft.key)
      end

      # Removes a room, moving everything in it to `target` first.
      def remove_room(area, room, target, unlink: true)
        room.contents.dup.each do |e|
          if target
            e.is_a?(Actor) ? move_actor(e, target, silent: true) : e.move_to(target)
            e.send_text("The world shifts around you.") if e.is_a?(Character)
          else
            destroy(e) unless e.is_a?(Character)
          end
        end
        unindex_coords(room)
        area.rooms.delete(room.id)
        unregister(room)
        area.room_changed(room)
        drop_exits_to([room.id]) if unlink
      end

      # Areas whose zone no longer exists (a forced rollback of an area, or
      # of the geography) become top level, as deleting a zone makes them.
      def rehome_areas!(list = @areas.values)
        n = 0
        list.each do |a|
          next if a.parent.nil? || geography.key?(a.parent)

          Log.warn("world: area #{a.key} was in zone #{a.parent}, which doesn't exist; it is top level now")
          a.parent = nil
          a.meta_changed!
          n += 1
        end
        geo_changed! if n.positive?
        n
      end

      def drop_dangling_exits(area)
        n = 0
        area.rooms.each_value do |r|
          bad = r.exits.select { |_, ex| !ex.dynamic? && !@entities.key?(ex.to) }
          next if bad.empty?

          bad.each_key { |d| r.remove_exit(d) }
          n += bad.size
          area.room_changed(r)
        end
        Log.warn("world: #{area.key}: dropped #{n} exit#{'s' unless n == 1} to rooms that don't exist") if n.positive?
        n
      end

      # Exits anywhere in the live world that lead into rooms that no
      # longer exist go with them (one pass over the world for any number
      # of removed rooms): otherwise every other area keeps exits to
      # nowhere, which its next draft can't publish and its map can't
      # draw. Returns how many were dropped.
      def drop_exits_to(ids)
        gone = ids.to_set
        return 0 if gone.empty?

        n = 0
        @areas.each_value do |a|
          a.rooms.each_value do |r|
            next unless r.exits.any? { |_, ex| gone.include?(ex.to) && !@entities.key?(ex.to) }

            r.exits.reject! { |_, ex| gone.include?(ex.to) && !@entities.key?(ex.to) && (n += 1) }
            a.room_changed(r)
          end
        end
        if n.positive?
          Log.info("world: dropped #{n} exit#{'s' unless n == 1} into removed rooms")
          geo_changed!
        end
        n
      end

      private

      def copy_area_fields(live, draft)
        live.name = draft.name
        live.description = draft.description
        live.parent = draft.parent
        live.reset_interval = draft.reset_interval
        live.props = draft.props
        live.next_id = [live.next_id, draft.next_id].max
        live.builders.replace(draft.builders)
        live.flags.replace(draft.flags)
        live.replace_env(draft.env)
        live.replace_rules(draft.rules)
        live.replace_restrictions(draft.restrictions)
        live.records.replace(draft.records)
      end

      def copy_room(live, draft)
        live.name = draft.name
        live.description = draft.description
        live.keywords = draft.keywords
        live.replace_flags(draft.flags)
        live.replace_props(draft.props)
        moved = live.coords != draft.coords || live.attrs["map_space"] != draft.attrs["map_space"]
        unindex_coords(live) if moved
        live.load_attrs(draft.attrs)
        live.load_coords(draft.coords)
        index_coords(live) if moved
        live.exits.replace(draft.exits)
      end
    end
  end
end
