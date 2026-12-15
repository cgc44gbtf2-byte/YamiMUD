# frozen_string_literal: true

module YamiMUD
  module Property
    # All-or-nothing changes (mixed into Property::System). Docs:
    # docs/PROPERTY.md#transactions.
    #
    # Every change that moves money, ownership, items or rooms runs in one
    # economy unit (`unit`), using the economy's own guard and rollback:
    # if anything in it raises, after ownership has changed as much as
    # during a payment, the unit puts back the money (the economy), each
    # property's state (owners, listing, offers, auction, lease, roles,
    # groups, permissions, furniture records, jobs, history, statement),
    # the global document (held belongings), the audit, the items it
    # touched (their marks, no_take and where they were), the people it
    # moved, and the rooms it changed (name, description, attributes,
    # flags, exits, doors), created (removed again) or removed (back, with
    # their exits both ways, what was in them and who was there, and the
    # world's and the property's indexes). Events about the change are published only once the
    # outermost unit has committed (`publish` defers them inside a unit);
    # `before_` events, which may cancel, are published at once.
    module Transactions
      def unit(*ps, &blk)
        ps = ps.flatten.compact.uniq
        eco.atomic do
          # (registered first, so it runs last: after every guarded record is back)
          eco.on_rollback do
            reindex!
            ps.each { |p| dirty!(p) }
            dirty_global!
          end
          ps.each { |p| guard_estate!(p) }
          guard_global!
          blk.call
        end
      end

      def in_unit? = YamiMUD.best_effort("property: unit") { eco.in_unit? } == true

      # Events after the outermost unit commits; cancellable ones at once.
      def publish(name, **payload)
        return @engine.events.publish(name, **payload) if name.to_s.start_with?("before_") || !in_unit?

        eco.after_commit { @engine.events.publish(name, **payload) }
        nil
      end

      def guard_estate!(p) = eco.guard(p.st) { dirty!(p) }

      def guard_global!
        return unless in_unit?

        eco.guard(@global) { dirty_global! }
        return if once_per_frame?(@audit)

        copy = @audit.dup
        eco.on_rollback do
          @audit.replace(copy)
          world&.queue_write(Store::AUDIT, -> { { "format" => 1, "log" => @audit.dup } })
        end
      end

      def once_per_frame?(obj)
        frame = eco.guard_frame
        return true if frame[:guarded].key?(obj)

        frame[:guarded][obj] = true
        false
      end

      # An item (and what it holds) the unit marks or moves comes back as it was.
      def guard_item!(item)
        return unless in_unit? && item.is_a?(Item)

        each_item(item) do |i|
          next if once_per_frame?(i)

          snap = { "p_hold" => i["p_hold"], "p_dep" => i["p_dep"], "no_take" => i.flag?("no_take"), "at" => i.location }
          eco.on_rollback do
            next unless i.world

            i["p_hold"] = snap["p_hold"]
            i["p_dep"] = snap["p_dep"]
            snap["no_take"] ? i.set_flag("no_take") : i.clear_flag("no_take")
            where = snap["at"]
            world.transfer(i, where, reason: :rollback) if where && !i.location.equal?(where) && (!where.respond_to?(:world) || where.world)
          end
        end
      end

      # A room the unit changes comes back as it was.
      def guard_room!(room)
        return unless in_unit? && room.is_a?(Room) && !once_per_frame?(room)

        snap = { "name" => room.name, "description" => room.description, "attrs" => Gear.deep_copy(room.attrs), "flags" => room.flags.to_a,
                 "exits" => room.exits.dup, "doors" => room.exits.select { |_, e| e.door? }.keys }
        eco.on_rollback do
          next unless world.room(room.id)

          room.name = snap["name"]
          room.description = snap["description"]
          room.attrs.keys.each { |k| room.attrs.delete(k) unless snap["attrs"].key?(k) }
          snap["attrs"].each { |k, v| room.set_attr(k, v) }
          (room.flags.to_a - snap["flags"]).each { |f| room.clear_flag(f) }
          (snap["flags"] - room.flags.to_a).each { |f| room.set_flag(f) }
          (room.exits.keys - snap["exits"].keys).each { |d| room.remove_exit(d) }
          snap["exits"].each { |d, e| room.add_exit(e) unless room.exits[d].equal?(e) } # (ways taken away come back)
          room.exits.each { |d, e| e.clear_flag("door") if e.door? && !snap["doors"].include?(d) }
          room.area&.room_changed(room)
        end
      end

      # Someone the unit moves goes back where they were if it fails.
      def guard_actor!(a)
        return unless in_unit? && a && !once_per_frame?(a)

        from = a.location
        eco.on_rollback do
          next unless a.world && from.is_a?(Room) && world.room(from.id) && !a.location.equal?(from)

          world.move_actor(a, from, silent: true)
        end
      end

      def move_out!(a, dest)
        guard_actor!(a)
        world.move_actor(a, dest, silent: true)
      end

      # Removes a room. In a unit that fails, the very room comes back: in
      # its area and the world's index, the ways into it from other rooms,
      # and what was in it and who was there (the undo runs newest first:
      # the room is back before they are moved back into it).
      def remove_room!(room, target)
        if in_unit?
          area = room.area
          incoming = world.rooms.flat_map do |r|
            r.exits.filter_map { |d, ex| ex.to.to_s == room.id && !r.equal?(room) ? [r, d, ex] : nil }
          end
          room.contents.dup.each { |e| e.is_a?(Item) ? guard_item!(e) : guard_actor!(e) }
          guard_room!(target) if target.is_a?(Room)
          incoming.each { |r, _, _| guard_room!(r) }
          eco.on_rollback { restore_room!(room, area, incoming) }
        end
        world.remove_room(room.area, room, target)
      end

      def restore_room!(room, area, incoming)
        return if world.room(room.id)

        area.rooms[room.id] = room
        world.register(room)
        world.send(:index_coords, room) if world.respond_to?(:index_coords, true)
        area.room_changed(room)
        incoming.each do |r, d, ex|
          r.add_exit(ex) unless r.exits.key?(d)
          r.area&.room_changed(r)
        end
      end

      # Every item at and below `top` (containers' contents, at any depth).
      def each_item(top, &blk)
        return enum_for(:each_item, top) unless blk

        stack = [top]
        until stack.empty?
          i = stack.pop
          next unless i.is_a?(Item)

          blk.call(i)
          stack.concat(i.contents) if i.respond_to?(:contents)
        end
      end

      # Every item in a property's rooms, at any depth.
      def items_in(p, &blk)
        return enum_for(:items_in, p) unless blk

        live_rooms(p).each { |r| r.contents.each { |e| each_item(e, &blk) if e.is_a?(Item) } }
      end
    end
  end
end
