# frozen_string_literal: true

module YamiMUD
  module Property
    # Furnishings and storage (mixed into Property::System). Docs:
    # docs/PROPERTY.md#furnishing.
    #
    # Furnishing places an item the character carries in the room as
    # furniture: the same item, moved (never copied), recorded by its id,
    # marked no_take, counted against the property's furnishing capacity
    # (its category's slots) and its category's maximum. A category may give
    # the room flags while it stands there (a forge, a bed, a stable: what
    # other systems read). Unfurnishing moves the same item back into the
    # character's hands and takes away the flags nothing else gives. So
    # placing, removing or moving furniture can never make an item.
    #
    # Storage: loose items in its rooms count against its storage
    # capacity; who drops an item there is noted, so a tenant's or former
    # owner's belongings can be held for them.
    module Furnishing
      def capacity(p, what)
        base = (p.defn[what] || p.type[what]).to_i
        base += tier_bonus(p, what)
        base += p.st["#{what}_bonus"].to_i
        base
      end

      def furniture(p) = p.st["furniture"] || {}

      def used_slots(p)
        furniture(p).sum { |_, f| (@defs.get(:furnishing, f["cat"])&.[]("slots") || 1).to_i }
      end

      # Things kept in a property, at any depth (a chest's contents count
      # as surely as what is on the floor); furniture itself and fixtures
      # (no_take) don't, though what they hold does.
      def loose_items(p)
        fur = furniture(p)
        items_in(p).count { |e| !fur.key?(e.id) && !e.flag?("no_take") }
      end

      # An item's furnishing tags: its "furniture" property (from its
      # prototype's props), and its equipment category.
      def proto_tags(item)
        d = (item.proto_id && world.prototype(item.proto_id)&.data) || {}
        (Array(item["furniture"]) | Array(d.dig("props", "furniture")) | Array(d.dig("gear", "category"))).map(&:to_s)
      end

      # The furnishing category an item belongs to on this property.
      def category_for(p, item)
        allowed = Array(p["furnishings"])
        cats = allowed.empty? ? @defs.all(:furnishing).values : allowed.filter_map { |id| @defs.get(:furnishing, id) }
        tags = proto_tags(item)
        cats.find { |c| Array(c["items"]).include?(item.proto_id) || (Array(c["tags"]) & tags).any? }
      end

      def furnish!(c, item, room = c.room)
        active!
        p = at(room) or raise ValidationError, "This isn't part of any property."
        require!(c, p, "furnish")
        raise ValidationError, "You aren't carrying #{item.name}." unless item.location.equal?(c)
        raise ValidationError, "Take #{item.name} off first." if YamiMUD.best_effort("property: worn") { Gear::ItemData.worn?(item) }

        cat = category_for(p, item) or raise ValidationError, "#{item.name.sub(/\A./, &:upcase)} isn't something #{p.name} can be furnished with."
        slots = (cat["slots"] || 1).to_i
        cap = capacity(p, "furnishing")
        raise ValidationError, "#{p.name} has no room for more furnishings (#{used_slots(p)} of #{cap})." if used_slots(p) + slots > cap
        if (max = cat["max"].to_i).positive? && furniture(p).count { |_, f| f["cat"] == cat.id } >= max
          raise ValidationError, "#{p.name} has as many #{cat.name.downcase} as it may (#{max})."
        end
        ev = publish(:before_property_furnish, property: p.id, character: c, item: item, category: cat.id, room: room.id)
        raise ValidationError, (ev.cancel_reason || "You can't place that now.") if ev.respond_to?(:cancelled?) && ev.cancelled?

        unit(p) do
          guard_item!(item)
          guard_room!(room)
          world.transfer(item, room, actor: c, reason: :furnish)
          item.set_flag("no_take")
          item["p_dep"] = c.id
          (p.st["furniture"] ||= {})[item.id] = { "cat" => cat.id, "room" => room.id, "by" => c.id, "t" => now.round }
          apply_flags!(p, room)
          history!(p, "furnished", by: actor_ref(c), item: item.name, category: cat.id, room: room.id)
          dirty!(p)
        end
        publish(:property_furnished, property: p.id, character: c, item: item, category: cat.id, room: room.id)
        item
      end

      def unfurnish!(c, item)
        p = at(item.location.is_a?(Room) ? item.location : nil) or raise ValidationError, "That isn't furniture of any property."
        raise ValidationError, "#{item.name.sub(/\A./, &:upcase)} isn't furniture." unless furniture(p).key?(item.id)

        require!(c, p, "furnish")
        raise ValidationError, "That is held for its owner." if item["p_hold"] && item["p_hold"] != c.id && !staff?(c)

        unit(p) do
          guard_item!(item)
          (r = item.location).is_a?(Room) && guard_room!(r)
          unfurnish_item!(p, item)
          world.transfer(item, c, actor: c, reason: :unfurnish)
          history!(p, "unfurnished", by: actor_ref(c), item: item.name)
          dirty!(p)
        end
        publish(:property_unfurnished, property: p.id, character: c, item: item)
        item
      end

      # Takes an item off the furniture list (it stays where it is).
      def unfurnish_item!(p, item)
        guard_item!(item)
        rec = (p.st["furniture"] || {}).delete(item.id)
        item.clear_flag("no_take")
        room = rec && world.room(rec["room"])
        if room
          guard_room!(room)
          apply_flags!(p, room)
        end
        rec
      end

      # Room flags the furniture (and the tier's facilities) give, set and
      # cleared by the property alone (flags a builder set are never touched).
      def apply_flags!(p, room)
        want = furniture(p).values.select { |f| f["room"] == room.id }.flat_map { |f| Array(@defs.get(:furnishing, f["cat"])&.[]("flags")) }
        want |= Array(current_tier(p)&.[]("facilities"))
        added = (p.st["flags_added"] ||= {})
        had = Array(added[room.id])
        (had - want).each { |f| room.clear_flag(f) }
        mine = had & want
        (want - had).each do |f|
          next if room.flag?(f) # (a flag the builder set stays the builder's)

          room.set_flag(f)
          mine << f
        end
        mine.empty? ? added.delete(room.id) : added[room.id] = mine
        room.area&.room_changed(room)
      end

      def forget_furniture(item)
        @estates&.each_value do |p|
          next unless furniture(p).key?(item.id)

          p.st["furniture"].delete(item.id)
          dirty!(p)
        end
      end
    end
  end
end
