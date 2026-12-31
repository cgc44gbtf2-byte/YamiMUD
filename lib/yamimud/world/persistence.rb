# frozen_string_literal: true

module YamiMUD
  class World
    # Loading and saving the world: area definitions, per-area state files,
    # consistent snapshots stamped with a sequence number, duplicate
    # resolution (newest snapshot wins) and the integrity report.
    module Persistence
      def load!
        load_geography
        @store.list(AREA_DIR).each do |rel|
          load_area(@store.read_json(rel), rel)
        rescue StorageError, ContentError, ValidationError, KeyError => e
          Log.error("failed to load area file #{rel}: #{e.message}")
          raise ContentError, "failed to load #{rel}: #{e.message}"
        end
        check_exits
        geo_changed!
        rebuild_coord_index!
        load_state
        self
      end

      def load_geography
        levels = @hierarchy || Geography::DEFAULT_LEVELS
        self.geography = Geography.new(levels: levels).load(@store.read_json(Geography::FILE))
      end

      def load_area(h, source = "area")
        raise ContentError, "#{source}: not an area document" unless h.is_a?(Hash)

        area = Area.new(key: h.fetch("key"), name: h.fetch("name"), builders: h["builders"] || [],
                        reset_interval: h["reset_interval"] || 600, flags: h["flags"] || [], props: h["props"] || {})
        area.load_extras(h)
        raise ContentError, "#{source}: duplicate area '#{area.key}'" if @areas.key?(area.key)

        Array(h["prototypes"]).each do |ph|
          proto = Prototype.from_h(ph)
          raise ContentError, "#{source}: prototype #{proto.id} outside its area" unless proto.area_key == area.key

          area.prototypes[proto.id] = @prototypes[proto.id] = proto
        end
        Array(h["rooms"]).each do |rh|
          room = Room.from_h(rh, area: area)
          raise ContentError, "#{source}: room #{room.id} outside its area" unless room.id.start_with?("#{area.key}:")

          area.rooms[room.id] = room
          register(room)
        end
        area.resets.concat(Array(h["resets"]).select { |r| r.is_a?(Hash) })
        @areas[area.key] = area
      end

      # Writes all area definitions that changed and every area's state.
      # (Characters are written by the engine's snapshot, see write_snapshot.)
      def save(tx, all_areas: false)
        write_snapshot(tx, full: true, characters: [], all_definitions: all_areas)
      end

      # Serialises a consistent snapshot into `tx`. `full` writes every
      # character and area state; otherwise only dirty ones. `characters`
      # overrides which characters to write (writer: PlayerStore-compatible
      # block). Clears dirty flags for what was written and returns a
      # SnapshotInfo that `remark_dirty` can use if the write later fails.
      # `refresh` re-serialises every room's contents instead of reusing the
      # per-room cache for rooms not marked dirty (default: when full).
      def write_snapshot(tx, full: false, characters: nil, all_definitions: false, refresh: full)
        seq = (@snapshot_seq += 1)
        @hard_dirty = false
        chars = characters || (full ? players : @dirty_characters.to_a.select { |c| c.world.equal?(self) })
        chars.each { |c| tx.write_json(PlayerStore.path_for(c.name), PlayerStore.document(c, seq)) }
        states = full ? @areas.keys : @dirty_states.to_a
        states.each do |key|
          area = @areas[key] or next
          fresh = refresh.respond_to?(:call) ? refresh.call(key) : refresh
          tx.write_text("#{STATE_DIR}/#{key}.json", area_state_json(area, seq, refresh: fresh))
        end
        # An area being published in slices is written once it is complete.
        defs = @areas.values.select { |a| (a.dirty || all_definitions) && !applying?(a.key) }
        # A full save re-serialises definitions from scratch rather than
        # trusting cached JSON (a safety net for unnoticed in-place edits).
        defs.each(&:drop_json_cache!) if all_definitions
        defs.each { |a| tx.write_text("#{AREA_DIR}/#{a.key}.json", a.definition_json) }
        geo = geography.dirty || all_definitions
        tx.write_json(Geography::FILE, geography.to_h) if geo
        extra = take_pending_writes
        extra.each do |path, data|
          data = data.call if data.respond_to?(:call) # built when saved (see Environment#save!)
          if data == :delete then tx.delete(path)
          elsif data.is_a?(String) then tx.write_text(path, data) # pre-serialised JSON
          else tx.write_json(path, data)
          end
        end
        tx.delete(STATE_FILE) if full && @store.exist?(STATE_FILE)
        tx.write_json(Migrator::META, { "schema" => Migrator::CURRENT, "snapshot_seq" => seq })
        chars.each { |c| @dirty_characters.delete(c) }
        states.each { |k| @dirty_states.delete(k) }
        defs.each { |a| a.dirty = false }
        geography.dirty = false if geo
        @state_dirty = false if full
        SnapshotInfo.new(seq: seq, characters: chars, states: states, definitions: defs, geography: geo, extra: extra)
      end

      def remark_dirty(info)
        # Re-marking after a failed write is not a new change: don't count it,
        # or the failure report itself would be held behind the failed commit.
        @hard_dirty = true
        info.characters.each { |c| @dirty_characters << c if c.world.equal?(self) }
        info.states.each { |k| @dirty_states << k }
        info.definitions.each(&:mark_unsaved!)
        geography.mark_unsaved! if info.geography
        # Re-queue extra documents unless a newer version was queued since.
        Array(info.extra).each { |path, data| pending_writes[path] = data unless pending_writes.key?(path) }
      end

      # Extra documents (drafts, revisions, environment state) written in the
      # next snapshot transaction, so they share its atomicity, fallback
      # journal and durable acknowledgement. `data` :delete removes the file.
      def queue_write(path, data)
        pending_writes[path] = data
        @hard_dirty = true
        @mutations += 1
      end

      def pending_writes = (@pending_writes ||= {})

      # Pending version of a queued document (read-your-writes for drafts).
      def pending_document(path)
        return nil unless pending_writes.key?(path)

        data = pending_writes[path]
        data = data.call if data.respond_to?(:call)
        return :deleted if data == :delete

        data.is_a?(String) ? JSON.parse(data) : data
      end

      def take_pending_writes
        list = pending_writes.to_a
        @pending_writes = {}
        list
      end

      # Area state as JSON text, reusing cached per-room fragments for rooms
      # whose contents did not change (full snapshots recompute everything).
      # One area's saved state. The body (its rooms' contents) is reused
      # as it was when nothing in the area changed since the last save:
      # a full autosave of a large, mostly quiet world then costs little
      # more than writing it. Within a changed area only the changed rooms
      # are serialised again (see #fragment for the entities in them).
      def area_state_json(area, seq, refresh: false)
        body = area_state_body(area, refresh)
        %({"format":#{STATE_FORMAT},"area":#{JSON.generate(area.key)},"snapshot":#{seq},"rooms":{#{body}}}
  )
      end

      def area_state_body(area, refresh)
        bodies = (@state_bodies ||= {})
        sig = [area.def_version, area.rooms.size]
        cached = bodies[area.key]
        return cached[1] if !refresh && cached && cached[0] == sig && !@dirty_states.include?(area.key)

        parts = sorted_room_ids(area, sig).filter_map do |id|
          if refresh || @dirty_rooms.include?(id) || !@room_json.key?(id)
            room = area.rooms[id]
            items = room.items.reject { |i| i.flag?("ephemeral") }
            npcs = room.npcs.reject { |n| n.flag?("ephemeral") }
            vehicles = room.vehicles.reject { |n| n.flag?("ephemeral") }
            parts2 = []
            parts2 << %("items":[#{items.map { |e| fragment(e, refresh) }.join(',')}]) unless items.empty?
            parts2 << %("npcs":[#{npcs.map { |e| fragment(e, refresh) }.join(',')}]) unless npcs.empty?
            parts2 << %("vehicles":[#{vehicles.map { |e| fragment(e, refresh) }.join(',')}]) unless vehicles.empty?
            @room_json[id] = parts2.empty? ? nil : "#{JSON.generate(id)}:{#{parts2.join(',')}}"
            @dirty_rooms.delete(id)
          end
          @room_json[id]
        end
        body = parts.join(",")
        bodies[area.key] = [sig, body]
        body
      end

      # Room ids in a stable order, sorted once per change to the area's rooms.
      def sorted_room_ids(area, sig)
        cache = (@sorted_ids ||= {})
        hit = cache[area.key]
        return hit[1] if hit && hit[0] == sig

        ids = area.rooms.keys.sort
        cache[area.key] = [sig, ids]
        ids
      end

      # The safety net for in-place changes nobody marked dirty: re-serialises
      # up to `limit` cached item/NPC fragments, round-robin over all of
      # them, and repairs any that went stale (the room is then saved again
      # at the next snapshot). Returns how many were stale.
      def audit_fragments(limit)
        cache = @fragments or return 0
        if @audit_list.nil? || @audit_at >= @audit_list.size
          @audit_list = cache.keys
          @audit_at = 0
          [@state_bodies, @sorted_ids].each { |c| c&.select! { |k, _| @areas.key?(k) } } # removed areas
        end
        stale = 0
        what = nil
        stop = [@audit_at + limit, @audit_list.size].min
        while @audit_at < stop
          e = @audit_list[@audit_at]
          @audit_at += 1
          old = cache[e] or next
          fresh = JSON.generate(e.to_h)
          next if fresh == old

          stale += 1
          (what ||= []) << "#{e.name} (#{changed_fields(old, fresh)})" if stale <= 3
          cache[e] = fresh
          room = e.location
          room = room.location while room && !room.is_a?(Room)
          next unless room&.area

          @dirty_rooms << room.id
          @dirty_states << room.area.key
          @state_dirty = true
        end
        if stale.positive?
          @audit_stale = (@audit_stale || 0) + stale
          Log.warn("fragment audit: #{stale} cached entit#{stale == 1 ? 'y was' : 'ies were'} stale (an unmarked change); repaired: #{what.join(', ')}")
        end
        stale
      end

      # Which fields differ between two fragments, for that warning.
      def changed_fields(old, fresh)
        a = JSON.parse(old)
        b = JSON.parse(fresh)
        (a.keys | b.keys).reject { |k| a[k] == b[k] }.first(4).map do |k|
          x = a[k]
          y = b[k]
          sub = x.is_a?(Hash) && y.is_a?(Hash) ? (x.keys | y.keys).reject { |j| x[j] == y[j] }.first(3) : []
          sub.empty? ? k : "#{k}.#{sub.join('+')}"
        end.join(", ")
      rescue JSON::ParserError
        "?"
      end

      def audit_stats = { "cached" => @fragments&.size.to_i, "position" => @audit_at.to_i, "stale_found" => @audit_stale.to_i }

      # JSON of one item or NPC in a room, cached until it (or anything it
      # carries) changes: a room re-serialised because someone walked in
      # reuses everyone else's JSON. See DirtyTracking#mark_dirty.
      def fragment(entity, refresh)
        cache = (@fragments ||= {}.compare_by_identity)
        return cache[entity] = JSON.generate(entity.to_h) if refresh

        cache[entity] ||= JSON.generate(entity.to_h)
      end

      def drop_fragment(entity) = @fragments&.delete(entity)

      # Structural invariants: every registered entity sits in exactly one
      # place, containers and locations agree, ids are unique. Returns a list
      # of problems (empty when healthy).
      def integrity_report
        problems = []
        seen = {}
        walk = lambda do |container|
          container.contents.each do |e|
            problems << "#{e.id} listed in #{container.id} but located in #{e.location&.id.inspect}" unless e.location.equal?(container)
            if seen[e.id] && !seen[e.id].equal?(e)
              problems << "duplicate id #{e.id}"
            elsif seen[e.id]
              problems << "#{e.id} appears in two containers"
            end
            seen[e.id] = e
            problems << "#{e.id} is not registered" unless @entities[e.id].equal?(e)
            walk.call(e) if e.respond_to?(:contents)
          end
        end
        rooms.each { |r| walk.call(r) }
        @entities.each_value do |e|
          next if e.is_a?(Room)

          problems << "#{e.id} (#{e.name}) is registered but not placed" unless seen.key?(e.id)
        end
        problems
      end

      def ensure_bootstrap!(start_ref)
        return room(start_ref) if room(start_ref)

        area_key, room_key = start_ref.split(":", 2)
        area = @areas[area_key] || create_area(area_key, area_key.capitalize)
        Log.info("creating bootstrap room #{start_ref}")
        create_room(area, room_key, "The Void",
                    description: "A formless, silent void. Builders may shape a world from here.")
      end

      private

      def load_state
        meta = @store.read_json(Migrator::META) || {}
        @snapshot_seq = meta["snapshot_seq"].to_i
        docs = []
        if (legacy = @store.read_json(STATE_FILE))
          docs << [STATE_FILE, legacy, 0]
        end
        @store.list(STATE_DIR).each do |rel|
          doc = @store.read_json(rel)
          docs << [rel, doc, doc["snapshot"].to_i] if doc.is_a?(Hash)
        rescue StorageError => e
          Log.error("#{rel}: #{e.message}; area state skipped")
        end
        docs.sort_by { |_, _, seq| seq }.each do |rel, doc, seq|
          @snapshot_seq = seq if seq > @snapshot_seq
          (doc["rooms"] || {}).each do |room_id, items|
            target = room(room_id)
            unless target
              Log.warn("#{rel}: dropping items for missing room #{room_id}")
              next
            end
            entry = items.is_a?(Hash) ? items : { "items" => items }
            Array(entry["items"]).each do |ih|
              item = Item.from_h(ih)
              stamp(item, seq)
              target.load_child(item)
              target.remove_entity(item) unless register(item, on_conflict: :dedupe)
            rescue StandardError => e
              Log.exception(e, "#{rel}: skipping corrupt item in #{room_id}")
            end
            Array(entry["npcs"]).each do |nh|
              npc = Mobile.from_h(nh)
              stamp(npc, seq)
              target.load_child(npc)
              target.remove_entity(npc) unless register(npc, on_conflict: :dedupe)
            rescue StandardError => e
              Log.exception(e, "#{rel}: skipping corrupt NPC in #{room_id}")
            end
            Array(entry["vehicles"]).each do |vh|
              v = Vehicle.from_h(vh)
              stamp(v, seq)
              target.load_child(v)
              target.remove_entity(v) unless register(v, on_conflict: :dedupe)
            rescue StandardError => e
              Log.exception(e, "#{rel}: skipping corrupt vehicle in #{room_id}")
            end
          end
        end
      end

      def stamp(entity, seq)
        entity.persist_seq = seq
        entity.contents.each { |c| stamp(c, seq) } if entity.respond_to?(:contents)
      end

      # Two copies of one id: keep the copy from the newer snapshot. Returns
      # true if the incoming entity should be registered.
      def resolve_duplicate(existing, incoming)
        inf = Float::INFINITY
        newer = (incoming.persist_seq || inf) > (existing.persist_seq || inf)
        @duplicates_suppressed += 1
        if newer
          Log.warn("duplicate #{existing.id} (#{existing.name}): keeping copy from snapshot " \
                   "#{incoming.persist_seq}, removing older copy in #{existing.location&.id}")
          existing.location&.remove_entity(existing)
          existing.location = nil
          unregister(existing)
          true
        else
          Log.warn("duplicate #{incoming.id} (#{incoming.name}) from snapshot #{incoming.persist_seq.inspect} " \
                   "suppressed; newer copy is in #{existing.location&.id}")
          incoming.location&.remove_entity(incoming)
          incoming.location = nil
          false
        end
      end

      def check_exits
        rooms.each do |r|
          r.exits.each_value do |ex|
            Log.warn("exit #{r.id} -> #{ex.direction} leads to missing room #{ex.to}") unless room(ex.to)
          end
        end
      end

      public :stamp
    end
  end
end
