# frozen_string_literal: true

module YamiMUD
  module Gameplay
    # Shops from shop records.
    #
    # A shop is open in its "room", or wherever an NPC made from its
    # "keeper" prototype stands (both may be set: then the keeper must be in
    # that room). It sells new items made from the prototypes in "sells"
    # (unlimited stock) and buys items whose prototype is listed in "buys",
    # or that carry a flag listed there, or anything with a value when
    # "buys" contains "all". Prices come from the item prototype's "value":
    #
    #   buying price  = value x markup (default 1)     x standing factor
    #   selling price = value x markdown (default 0.5) / standing factor
    #
    # where the standing factor (shops with a "faction") is 1 - standing/5000:
    # 20% better prices at the best reputation, 20% worse at the worst. A
    # shop with "min_standing" refuses customers below it, and "hours"
    # (8-18, or a day phase) closes it outside them.
    #
    # Events: before_buy / before_sell (cancel to refuse; a handler may
    # change :price), then bought / sold.
    class Commerce
      Offer = Struct.new(:proto, :price, :stock, keyword_init: true)

      def initialize(system)
        @system = system
        @engine = system.engine
        @world = system.engine.world
      end

      def currency(shop) = shop["currency"] || @system.default_currency

      # [shop entry, keeper NPC or nil] for a room, nil if none.
      def shop_in(room)
        return nil unless room

        @system.shops_by_room[room.id]&.each { |shop| return [shop, keeper_in(shop, room)] if !shop["keeper"] || keeper_in(shop, room) }
        room.actors.each do |a|
          next unless a.is_a?(Mobile) && a.proto_id

          @system.shops_by_keeper[a.proto_id]&.each do |shop|
            return [shop, a] if shop["room"].nil? || shop["room"] == room.id
          end
        end
        nil
      end

      def keeper_in(shop, room)
        ref = shop["keeper"] or return nil
        room.actors.find { |a| a.is_a?(Mobile) && a.proto_id == ref }
      end

      # nil when the customer may trade, otherwise the reason.
      def refusal(shop, room, actor)
        if shop["hours"] && @engine.environment && !@engine.environment.time_matches?(room, shop["hours"])
          return "#{shop.name} is closed now (open #{shop['hours']})."
        end
        if shop["faction"] && shop["min_standing"] && actor.standing(shop["faction"]) < shop["min_standing"].to_i
          return "#{shop.name} will not trade with you."
        end

        nil
      end

      def factor(shop, actor)
        return 1.0 unless shop["faction"]

        1.0 - (actor.standing(shop["faction"]) / 5000.0)
      end

      def economy = @system.economy

      # What the shop has for sale now (limited shops: only what is in stock).
      def offers(shop, actor)
        Array(shop["sells"]).filter_map do |ref|
          proto = @world.prototype(ref)
          next unless proto&.kind == "item"

          stock = economy.stock(shop, ref)
          next if stock&.zero?

          Offer.new(proto: proto, price: buy_price(shop, proto, actor), stock: stock)
        end
      end

      def buy_price(shop, proto, actor)
        value = proto["value"].to_i
        markup = (shop["markup"] || 1).to_f
        [(value * markup * factor(shop, actor) * economy.supply_factor(shop, proto.id)).ceil, value.positive? ? 1 : 0].max
      end

      # What the shop pays for an item, nil if it does not buy it.
      def sell_price(shop, item, actor)
        proto = item.proto_id && @world.prototype(item.proto_id)
        return nil unless proto
        return nil unless @engine.gear.sellable?(item)

        # Equipment: its appraised worth (materials, quality, condition...).
        base = @engine.gear.sell_value(item) || proto["value"].to_i
        return nil unless base.positive?
        return nil unless buys?(shop, item, proto)

        markdown = (shop["markdown"] || 0.5).to_f
        (base * markdown * economy.supply_factor(shop, proto.id) / factor(shop, actor)).floor
      end

      def buys?(shop, item, proto)
        list = Array(shop["buys"])
        list.include?("all") || list.include?(proto.id) || list.any? { |f| !f.include?(":") && item.flag?(f) }
      end

      # Buys `qty` of an offer. Returns [items, total]. All or nothing.
      def buy(actor, shop, offer, qty, keeper: nil)
        qty = qty.to_i.clamp(1, 50)
        cur = currency(shop)
        ev = @engine.events.publish(:before_buy, actor: actor, shop: shop.data, shop_id: shop.key, keeper: keeper,
                                                 proto: offer.proto.id, quantity: qty, price: offer.price, currency: cur)
        raise ValidationError, (ev.cancel_reason || "#{shop.name} won't sell you that.") if ev.cancelled?

        price = ev[:price].to_i.clamp(0, Rules::MAX_REWARD)
        total = price * qty
        raise ValidationError, "That costs #{total} #{cur}; you have #{actor.balance(cur)}." if actor.balance(cur) < total

        @world.spawn_allowed!(offer.proto.id, qty)

        economy.sold!(shop, offer.proto.id, qty, total) # stock and the merchant's money (raises if out of stock)
        actor.adjust_balance(cur, -total)
        items = Array.new(qty) { @world.spawn(offer.proto.id, into: actor, spawned_by: "shop:#{shop.key}") }
        @engine.events.publish(:bought, actor: actor, shop: shop.data, shop_id: shop.key, keeper: keeper,
                                        items: items, total: total, currency: cur)
        [items, total]
      end

      # Sells an item to the shop. Returns the price paid.
      def sell(actor, shop, item, keeper: nil)
        cur = currency(shop)
        price = sell_price(shop, item, actor) or raise ValidationError, "#{shop.name} doesn't buy #{item.name}."
        raise ValidationError, "Empty #{item.name} first." if item.respond_to?(:contents) && !item.contents.empty?

        ev = @engine.events.publish(:before_sell, actor: actor, shop: shop.data, shop_id: shop.key, keeper: keeper,
                                                  item: item, price: price, currency: cur)
        raise ValidationError, (ev.cancel_reason || "#{shop.name} won't buy that.") if ev.cancelled?

        price = ev[:price].to_i.clamp(0, Rules::MAX_REWARD)
        economy.can_buy!(shop, item.proto_id, price)
        economy.bought!(shop, item.proto_id, price) # joins the stock if the shop sells that item
        @world.destroy(item)
        actor.adjust_balance(cur, price)
        @engine.events.publish(:sold, actor: actor, shop: shop.data, shop_id: shop.key, keeper: keeper,
                                      proto: item.proto_id, price: price, currency: cur)
        price
      end
    end
  end
end
