# frozen_string_literal: true

module YamiMUD
  module Appearance
    # What can be seen of what an entity wears (mixed into
    # Appearance::System). Derived every time from the equipment system's
    # own state (what is worn where, layers, coverage): nothing about
    # equipment is stored here.
    #
    # An item's look comes from its prototype's "appearance" and the item's
    # own "appearance" property (cosmetic changes: dye, a fastened coat):
    #   name, worn ("a weathered black coat"), layer (number or name),
    #   covers (body parts; default: the equipment coverage and slot parts),
    #   transparency (0 opaque .. 1 clear), visibility (visible | hidden |
    #   concealable), conceals (attributes it hides: a mask hides features),
    #   closable, closed_covers (parts covered only when closed; state
    #   "closed" in the item's property), material, colors [primary,
    #   secondary], conditions ({condition state id => worn text}),
    #   adjective ("masked", "hooded", "armored"), disguise (a disguise
    #   template it applies while worn).
    module Coverage
      Worn = Struct.new(:item, :look, :layer, :covers, :slots, :opaque, :hand, :visible, :under, keyword_init: true)
      Result = Struct.new(:items, :covered, :conceals, :adjectives, keyword_init: true)

      def item_look(item)
        p = item.proto_id && world&.prototype(item.proto_id)&.data&.[]("appearance")
        own = item["appearance"]
        return (p || EMPTY) unless own.is_a?(Hash)

        (p || EMPTY).merge(own)
      end

      def layer_number(v)
        return v.to_i if v.is_a?(Numeric) || v.to_s.match?(/\A\d+\z/)

        (policy("layer_names").find { |_, n| n == v.to_s }&.first || 1).to_i
      end

      def layer_name(n) = policy("layer_names")[n.to_s] || "layer #{n}"

      def closed?(item, look) = look["closable"] == true && (item["appearance"].is_a?(Hash) ? item["appearance"]["closed"] == true : look["closed"] == true)

      # The worn items of an entity, each with what covers it.
      def coverage(e)
        gear = @engine.gear
        return Result.new(items: [], covered: Set.new, conceals: [], adjectives: []) unless gear.enabled? && Gear.holder?(e)

        worn = gear.worn_items(e).map do |item, keys|
          view = gear.view(item)
          look = item_look(item)
          slots = keys.map { |k| k.split(".").first }
          slot_parts = slots.filter_map { |sid| gear.defs.slot(sid)&.[]("part") } + slots
          # (what it covers: its look's list, else the equipment coverage,
          # else the parts of the slots it is worn in)
          covers = look.key?("covers") ? Array(look["covers"]).map(&:to_s) : view.covers.map(&:to_s)
          covers = slot_parts.uniq if covers.empty? && !look.key?("covers")
          covers += Array(look["closed_covers"]).map(&:to_s) if closed?(item, look)
          t = (look["transparency"] || 0).to_f
          hand = slots.any? { |sid| gear.defs.slot(sid)&.[]("hand") }
          Worn.new(item: item, look: look, layer: look.key?("layer") ? layer_number(look["layer"]) : view.layer.to_i,
                   covers: covers.uniq, slots: slots.uniq, opaque: t < policy("opaque_below").to_f, hand: hand, visible: true, under: [])
        end
        worn.each do |w|
          w.visible = false if w.look["visibility"] == "hidden"
          next if w.hand || !w.visible || w.covers.empty?

          concealable = w.look["visibility"] == "concealable" || gear.view(w.item).conceal
          worn.each do |o|
            next if o.equal?(w) || o.hand || o.layer <= w.layer || !o.opaque

            if (w.covers - o.covers).empty? || (concealable && !(w.covers & o.covers).empty?)
              w.visible = false
              break
            end
          end
        end
        # what each visible item is worn over: lower layers it overlaps, or
        # that share its slot (an open coat is still worn over the vest)
        worn.each do |o|
          next unless o.visible && !o.hand

          o.under = worn.select { |w| w.visible && !w.hand && w.layer < o.layer && (!(w.covers & o.covers).empty? || !(w.slots & o.slots).empty?) }
                        .sort_by { |w| -w.layer }
        end
        covered = Set.new
        worn.each { |w| covered.merge(w.covers) if w.opaque && !w.hand }
        conceals = worn.flat_map { |w| Array(w.look["conceals"]).map(&:to_s) }.uniq
        adjectives = adjectives_of(worn.select(&:visible))
        Result.new(items: worn, covered: covered, conceals: conceals, adjectives: adjectives)
      end

      # "masked", "hooded"; "heavily armored" when an adjective's items cover
      # five or more parts.
      def adjectives_of(worn)
        by = Hash.new { |h, k| h[k] = Set.new }
        worn.each { |w| (a = w.look["adjective"]) && by[a.to_s].merge(w.covers) }
        by.map { |adj, parts| parts.size >= 5 ? "heavily #{adj}" : adj }
      end

      # How an item is described when worn ("a weathered black coat").
      def worn_text(item, look = item_look(item))
        gear = @engine.gear
        cond = gear.enabled? && gear.gear?(item) ? gear.view(item).condition&.id : nil
        if cond && (t = (look["conditions"] || {})[cond])
          return Grammar.with_article(t.to_s)
        end
        return Grammar.with_article(look["worn"].to_s) if look["worn"]

        base = look["name"] || item.name
        if look["colors"].is_a?(Array) && !look["colors"].empty? && look["name"]
          base = "#{Grammar.list(look['colors'].first(2))} #{look['material'] ? "#{look['material']} " : ''}#{look['name']}"
        end
        Grammar.with_article(base)
      end
    end
  end
end
