# frozen_string_literal: true

module YamiMUD
  module WebUI
    # What the character carries and wears, in full: rarity, quality,
    # condition, slots, sets, enhancements, sockets, ascension... taken from
    # the item's own view (Gear::View), so the client calculates nothing.
    # Only items that changed are sent; an item is looked at again when its
    # view is a new object (Gear caches it until something about it changes).
    class ItemView
      MAX = 400

      def initialize(engine)
        @engine = engine
      end

      # [[items to add or replace], [ids gone]]; `known` ({id => signature})
      # is brought up to date.
      def changes(char, known)
        g = @engine.gear
        gear = g.enabled?
        set = []
        seen = {}
        char.items.first(MAX).each do |i|
          v = gear && g.gear?(i) ? g.view(i) : nil
          sig = [v ? v.object_id : i.name, Gear::ItemData.qty(i), worn(i), Gear::ItemData.reserved(i) ? 1 : 0, i.closed? ? 1 : 0].hash
          seen[i.id] = sig
          next if known[i.id] == sig

          set << row(char, i, v)
        end
        gone = known.keys - seen.keys
        known.replace(seen)
        [set, gone]
      end

      def worn(item) = Array(Gear::ItemData.get(item)["worn"])

      def row(char, i, v)
        g = @engine.gear
        ref = Reference.of(char, i)
        out = { "id" => i.id, "ref" => ref, "name" => plain(v ? v.name : i.name), "qty" => Gear::ItemData.qty(i) }
        slots = worn(i)
        out["worn"] = slots.map { |s| g.slot_name(s) } unless slots.empty?
        out.merge!(details(g, i, v)) if v
        out["acts"] = actions(char, i, v, ref, slots)
        out.reject { |_, x| x.nil? || x == [] || x == {} }
      end

      def details(g, i, v)
        d = g.defs
        ranks = g.item_ranks(i).filter_map { |tid, r| (t = d.rank(tid)) && r["rank"] && [t.name, plain(g.rank_name(t, r["rank"]))] }
        { "category" => v.category && (d.category(v.category)&.name || v.category), "kind" => v.subcategory,
          "rarity" => v.rarity&.name, "tier" => v.rarity && v.rarity["rank"].to_i, "quality" => v.quality&.name,
          "condition" => v.condition&.name, "durability" => v.max_durability && [v.durability.round(1), v.max_durability.round(1)],
          "broken" => v.functional ? nil : true, "weight" => v.weight.round(3),
          "slots" => v.slots.map { |alt| alt.map { |s| g.slot_name(s) }.join(" + ") }, "ranks" => ranks,
          "sets" => v.sets.map { |s| d.set(s)&.name || s }, "enhancements" => v.enhancements.map { |id, l| [d.enhancement(id)&.name || id, l] },
          "sockets" => sockets(v), "capacity" => v.capacity.to_f.positive? ? [v.used_capacity, v.capacity] : nil,
          "ascension" => g.ascension_payload(i)&.slice("tier", "name"), "resonance" => resonance(g, i),
          "bound" => Gear::ItemData.bound(i) ? true : nil, "reserved" => Gear::ItemData.reserved(i) ? true : nil }
      end

      def sockets(v)
        v.sockets.map do |type, n|
          { "type" => type.to_s, "count" => n, "filled" => v.socketed.select { |x| x["type"] == type }.map { |x| plain(x["name"]) } }
        end
      end

      # The categories of equipment resonance this item adds to.
      def resonance(g, item)
        cats = g.defs.all(:resonance)
        return nil if cats.empty?

        v = g.view(item)
        cats.each_value.filter_map do |c|
          next if c["applies"] && (c["applies"] & v.categories).empty?

          n = g.item_points(c, item, v, item.location).round(1)
          [c.name, n] if n.positive?
        end
      end

      def actions(char, i, v, ref, slots)
        acts = [["Inspect", (v ? "inspect #{ref}" : "examine #{ref}")]]
        if slots.empty?
          acts << ["Equip", "wear #{ref}"] if v&.equippable?
        else
          acts << ["Unequip", "remove #{ref}"]
        end
        acts << ["Read", "read #{ref}"] if @engine.notes.active? && @engine.notes.written?(i)
        acts << ["Learn", "learn #{ref}"] if v&.teaches
        acts << [i.closed? ? "Open" : "Look inside", i.closed? ? "open #{ref}" : "look in #{ref}"] if i.container?
        acts << ["Repair", "repair #{ref}"] if v&.max_durability && v.durability < v.max_durability
        if slots.empty?
          acts << ["Split…", "split #{ref} "] if Gear::ItemData.qty(i) > 1
          acts.push(["Give…", "give #{ref} to "], ["Store…", "put #{ref} in "], ["Drop", "drop #{ref}"])
        end
        # (a pack's own: eat, drink, light, fire...)
        @engine.events.publish(:web_actions, actor: char, entity: i, ref: ref, actions: acts)
        role = char.session&.account&.role || "player"
        acts.select { |a| a.is_a?(Array) && a.size == 2 && @engine.commands.lookup_exact(a[1].to_s[/\A\S+/].to_s, role) }
            .map { |l, c| [plain(l)[0, 40], c.to_s.gsub(/[[:cntrl:]]/, " ")[0, 200]] }.first(16)
      end

      def plain(text) = ANSI.strip(text.to_s)[0, 120]
    end
  end
end
