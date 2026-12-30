# frozen_string_literal: true

module YamiMUD
  module Gameplay
    # Shops from shop records (merchants: docs/ECONOMY.md).
    #
    # A shop is open in its "room", or wherever an NPC made from its
    # "keeper" prototype stands (both may be set: then the keeper must be in
    # that room): an NPC merchant, a vending machine (a room and no keeper)
    # or a travelling trader (a keeper and no room). It sells new items made
    # from the prototypes in "sells" (finite stock with "stock", else
    # unlimited) and buys items whose prototype, category ("category:<c>"),
    # or flag is listed in "buys" ("all": anything with a value), except
    # what "refuse" names. "requires" (classless requirements) limits who
    # may trade at all, "hours" when, and the region's "restricted" what.
    #
    # Its money is a ledger account: "wallet" gives it its own capital (it
    # can't buy what it can't afford), "treasury" makes it an organisation's
    # or a government's (its takings go to that treasury), "owner" a
    # player's (who may manage the account). Without either, its money is
    # unlimited: what customers pay leaves the economy and what it pays is new.
    #
    # Prices are Economy::Pricing's (exact, with regions, dynamic prices,
    # wholesale tiers, discounts, haggling); taxes are Economy::Taxes'.
    #
    # Item instances: a shop with "instances: yes" keeps what it buys as
    # the actual items (quality, durability, enhancements, sockets and
    # history preserved) in its stockroom and sells them on, priced from
    # their appraisal. "buyback" (seconds) lets the customer who sold
    # something buy it back for what they were paid, within that time
    # (with or without instances).
    #
    # Events: before_buy / before_sell (cancel to refuse; a handler may
    # change :price, the unit price), then bought / sold.
    class Commerce
      Offer = Struct.new(:proto, :price, :stock, :item, :buyback, :listing, keyword_init: true) do
        def name = item ? item.name : (listing ? listing["name"] : proto.name)
      end

      STOCK_AREA = "stockroom"

      def initialize(system)
        @system = system
        @engine = system.engine
        @world = system.engine.world
      end

      def eco = @engine.economy
      def economy = @system.economy

      def home_room(shop) = shop["room"] && @world.room(shop["room"])

      def currency(shop, room = nil) = eco.shop_currency(shop, room || home_room(shop))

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
        eco.businesses.storefront_in(room) # (a player business's storefront)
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
        if (req = Array(shop["requires"])).any? && (why = eco.unmet_requirement(actor, req))
          return "#{shop.name} will not trade with you (#{why})."
        end

        nil
      end

      def factor(shop, actor)
        return 1.0 unless shop["faction"]

        1.0 - (actor.standing(shop["faction"]) / 5000.0)
      end

      # -- what is for sale ---------------------------------------------------------------------

      # What the shop has for sale now (limited shops: only what is in
      # stock), then the item instances it keeps.
      def offers(shop, actor, room = nil)
        room ||= actor.room
        sweep(shop)
        out = Array(shop["sells"]).filter_map do |ref|
          proto = @world.prototype(ref)
          next unless proto&.kind == "item"

          stock = economy.stock(shop, ref)
          next if stock&.zero?

          Offer.new(proto: proto, price: buy_price(shop, proto, actor, room), stock: stock)
        end
        if shop["consignment"]
          eco.markets.consignments(shop).each do |l|
            proto = @world.prototype(l["proto"]) or next
            out << Offer.new(proto: proto, listing: l, stock: l["qty"], price: l["price"])
          end
        end
        instances(shop).each do |item|
          next unless for_sale?(shop, item)

          proto = item.proto_id && @world.prototype(item.proto_id) or next
          q = Gear::ItemData.qty(item)
          out << Offer.new(proto: proto, item: item, stock: q, price: eco.unit_price(shop, room, actor, proto: proto, item: item, side: :buy).first)
        end
        out
      end

      def buy_price(shop, proto, actor, room = nil, qty: 1)
        eco.unit_price(shop, room || actor&.room || home_room(shop), actor, proto: proto, side: :buy, qty: qty).first
      end

      # What the shop pays for an item (before taxes), nil if it doesn't buy it.
      def sell_price(shop, item, actor, room = nil)
        proto = sellable_proto(shop, item) or return nil

        n = eco.unit_price(shop, room || actor.room, actor, proto: proto, item: item, side: :sell).first * Gear::ItemData.qty(item)
        n
      end

      # The prototype of an item the shop would buy, or nil.
      def sellable_proto(shop, item)
        proto = item.proto_id && @world.prototype(item.proto_id)
        return nil unless proto
        return nil unless @engine.gear.sellable?(item)
        return nil if item.gear.is_a?(Hash) && item.gear.dig("own", "lent") # (lent or rented: not theirs to sell)

        base = @engine.gear.sell_value(item) || proto["value"].to_i
        return nil unless base.to_f.positive?
        return nil unless buys?(shop, item, proto)

        proto
      end

      def buys?(shop, item, proto)
        keys = eco.price_keys(proto, item)
        return false if Array(shop["refuse"]).any? { |r| keys.include?(r.to_s) || item.flag?(r.to_s) }

        list = Array(shop["buys"])
        list.include?("all") || list.any? { |f| keys.include?(f.to_s) } || list.any? { |f| !f.include?(":") && item.flag?(f) }
      end

      # A sell quote (what the customer gets, taxes withheld), nil if not bought.
      def sell_quote(shop, item, actor, room = nil)
        room ||= actor.room
        proto = sellable_proto(shop, item) or return nil

        unit = eco.unit_price(shop, room, actor, proto: proto, item: item, side: :sell).first
        eco.quote(shop, room, actor, proto: proto, item: item, side: :sell, qty: Gear::ItemData.qty(item), unit: unit)
      end

      # -- buying -------------------------------------------------------------------------------------

      # Buys `qty` of an offer. Returns [items, total paid]. All or nothing.
      def buy(actor, shop, offer, qty, keeper: nil)
        return eco.markets.buy(actor, offer.listing["id"], qty: qty) if offer.listing # (goods on consignment)

        room = actor.room
        qty = qty.to_i.clamp(1, offer.item ? [offer.stock.to_i, 1].max : most_at_once(offer.proto))
        raise ValidationError, "#{shop.name} has only #{offer.stock} of #{offer.name}." if offer.item && qty > offer.stock.to_i
        if (why = eco.restricted(eco.defs.region_of(room), offer.proto, offer.item))
          raise ValidationError, why
        end

        cur = currency(shop, room)
        unit = offer.buyback ? offer.price : eco.unit_price(shop, room, actor, proto: offer.proto, item: offer.item, side: :buy, qty: qty).first
        ev = @engine.events.publish(:before_buy, actor: actor, shop: shop.data, shop_id: shop.key, keeper: keeper,
                                                 proto: offer.proto.id, quantity: qty, price: unit, currency: cur)
        raise ValidationError, (ev.cancel_reason || "#{shop.name} won't sell you that.") if ev.cancelled?

        unit = ev[:price].to_i.clamp(0, Rules::MAX_REWARD)
        q = offer.buyback ? buyback_quote(shop, room, unit, qty, cur) : eco.quote(shop, room, actor, proto: offer.proto, item: offer.item, side: :buy, qty: qty, unit: unit)
        if eco.carried(actor, cur) < q.total
          raise ValidationError, "That costs #{eco.fmt(cur, q.total)}#{" (#{eco.describe_taxes(q.taxes, cur)})" unless q.taxes.empty?}; you have #{eco.fmt(cur, eco.carried(actor, cur))}."
        end

        @world.spawn_allowed!(offer.proto.id, qty) unless offer.item
        m = eco.merchant_account(shop)
        items = nil
        eco.atomic do
          economy.sold!(shop, offer.proto.id, qty, q.subtotal) unless offer.item # stock (raises if out of stock)
          # (a tax included in the price is the merchant's to pay: it comes out of the takings)
          eco.charge(actor, cur, q.subtotal - q.taxes.select(&:inclusive).sum(&:amount), to: m, sink: "shop:#{shop.key}",
                                                                                           meta: { "shop" => shop.key, "item" => offer.proto.id, "qty" => qty, "unit" => unit })
          eco.collect_taxes(q.taxes, from: actor, cur: cur, by: actor, meta: { "shop" => shop.key })
          items = offer.item ? [hand_over(shop, offer.item, qty, actor)] : Array.new(qty) { @world.spawn(offer.proto.id, into: actor, spawned_by: "shop:#{shop.key}") }
        end
        region = eco.defs.region_of(room)
        items.each { |i| stamp_origin(i, region) } unless offer.item
        eco.prices.note(shop, offer.proto.id, region, bought: qty)
        eco.businesses.note_sale(eco.businesses.get(shop["business"]), q.subtotal) if shop["business"]
        eco.note_purchase(actor, shop, offer.proto.id, unit, eco.prices.settings(shop, region)["loop_window"])
        @engine.events.publish(:bought, actor: actor, shop: shop.data, shop_id: shop.key, keeper: keeper,
                                        items: items, total: q.total, currency: cur)
        [items, q.total]
      end

      # (1.0.36) Ammunition and the like come by the stack; the rest at most
      # fifty in one purchase.
      def most_at_once(proto)
        g = proto["gear"]
        g.is_a?(Hash) && g["stackable"] ? (g["stack_limit"] || 200).to_i.clamp(50, 200) : 50
      end

      def buyback_quote(_shop, _room, unit, qty, cur)
        YamiMUD::Economy::Pricing::Quote.new(side: :buy, cur: cur, unit: unit, qty: qty, subtotal: unit * qty, taxes: [], total: unit * qty, notes: ["buyback"])
      end

      # Where an item was bought or made: import and export taxes use it.
      def stamp_origin(item, region)
        return unless region && item.is_a?(Item)
        return if item.gear.is_a?(Hash) && item.gear["org"]

        Gear::ItemData.change(item) { |g| g["org"] = region.id }
      end

      # -- selling ------------------------------------------------------------------------------------

      # Sells an item to the shop. Returns what the customer received.
      def sell(actor, shop, item, keeper: nil)
        room = actor.room
        cur = currency(shop, room)
        proto = sellable_proto(shop, item) or raise ValidationError, "#{shop.name} doesn't buy #{item.name}."
        raise ValidationError, "Empty #{item.name} first." if item.respond_to?(:contents) && !item.contents.empty?
        if (why = eco.restricted(eco.defs.region_of(room), proto, item))
          raise ValidationError, why
        end

        qty = Gear::ItemData.qty(item)
        unit = eco.unit_price(shop, room, actor, proto: proto, item: item, side: :sell).first
        ev = @engine.events.publish(:before_sell, actor: actor, shop: shop.data, shop_id: shop.key, keeper: keeper,
                                                  item: item, price: unit * qty, currency: cur)
        raise ValidationError, (ev.cancel_reason || "#{shop.name} won't buy that.") if ev.cancelled?

        price = ev[:price].to_i.clamp(0, Rules::MAX_REWARD)
        q = eco.quote(shop, room, actor, proto: proto, item: item, side: :sell, qty: 1, unit: price)
        economy.can_buy!(shop, item.proto_id, q.subtotal)
        if keeps?(shop) && shop["max_instances"] && instances(shop).size >= shop["max_instances"].to_i
          raise ValidationError, "#{shop.name} has no room for more."
        end

        m = eco.merchant_account(shop)
        eco.atomic do
          if m
            eco.reward(actor, cur, q.total, from: m, source: "shop:#{shop.key}", meta: { "shop" => shop.key, "item" => item.proto_id })
            eco.collect_taxes(q.taxes, from: m, cur: cur, meta: { "shop" => shop.key, "withheld" => true })
          else
            eco.reward(actor, cur, q.total, source: "shop:#{shop.key}", meta: { "shop" => shop.key, "item" => item.proto_id })
            q.taxes.select(&:to).each do |t|
              eco.treasury!(t.to)
              eco.issue(to: t.to, cur: cur, amount: t.amount, source: "shop:#{shop.key}", force: true, type: "tax",
                        meta: { "tax" => t.id, "kind" => t.kind, "shop" => shop.key })
            end
          end
          economy.bought!(shop, item.proto_id, q.subtotal, count: !shop["instances"]) # joins counted stock if the shop sells that item
        end
        if keeps?(shop)
          keep(shop, item, actor, q.total)
        else
          @world.destroy(item)
        end
        eco.prices.note(shop, proto.id, eco.defs.region_of(room), sold: qty)
        @engine.events.publish(:sold, actor: actor, shop: shop.data, shop_id: shop.key, keeper: keeper,
                                      proto: proto.id, price: q.total, currency: cur)
        q.total
      end

      # -- item instances and buyback -------------------------------------------------------------

      def label(item)
        q = Gear::ItemData.qty(item)
        q > 1 ? "#{item.name} (x#{q})" : item.name
      end

      def keeps?(shop) = shop["instances"] == true || shop["buyback"].to_i.positive?

      # A shop that is gone for good (a closed business): its empty stockroom
      # and what was kept for it go too.
      def drop_stockroom(shop)
        room = stockroom(shop, create: false)
        raise ValidationError, "#{shop.name}'s stock isn't empty." if room && !room.contents.empty?

        @world.remove_room(room.area, room, nil) if room
        @stock_keys&.delete(shop.key)
        @engine.gameplay&.economy&.forget(shop)
      end

      def stockroom(shop, create: true)
        key = (@stock_keys ||= {})[shop.key] ||= shop.key.to_s.downcase.gsub(/[^a-z0-9_]/, "_")[0, 40]
        id = "#{STOCK_AREA}:#{key}"
        room = @world.room(id)
        return room if room || !create

        area = @world.areas[STOCK_AREA] || @world.create_area(STOCK_AREA, "Merchants' stockrooms")
        area.flags << "system" if area.flags.respond_to?(:<<) && !area.flags.include?("system")
        room = @world.create_room(area, key, "#{shop.name} (stock)", description: "Where #{shop.name} keeps the goods it has bought.")
        room.set_flag("stockroom")
        room.set_attr("indoors", true)
        room
      end

      def instances(shop) = stockroom(shop, create: false)&.items || []
      def meta(shop) = (economy.state(shop)["items"] ||= {})

      def keep(shop, item, actor, paid)
        room = stockroom(shop)
        @world.transfer(item, room, actor: actor, reason: :admin)
        meta(shop)[item.id] = { "by" => actor.id, "name" => actor.name, "paid" => paid, "at" => eco.wall_now.round,
                                "only" => (shop["instances"] ? nil : true) }.compact
        economy.save!
      end

      def buyback_until(shop, m) = m["at"].to_i + shop["buyback"].to_i

      # Items the customer may buy back (within the shop's buyback time).
      def buyback_offers(shop, actor)
        sweep(shop)
        instances(shop).filter_map do |item|
          m = meta(shop)[item.id] or next
          next unless m["by"] == actor.id && shop["buyback"].to_i.positive? && buyback_until(shop, m) >= eco.wall_now

          proto = item.proto_id && @world.prototype(item.proto_id) or next
          Offer.new(proto: proto, item: item, stock: Gear::ItemData.qty(item), price: m["paid"].to_i / [Gear::ItemData.qty(item), 1].max,
                    buyback: true)
        end
      end

      # Instances on general sale: not while their seller may still buy them back.
      def for_sale?(shop, item)
        m = meta(shop)[item.id]
        return false if m && m["only"]
        return true unless m && shop["buyback"].to_i.positive?

        buyback_until(shop, m) < eco.wall_now
      end

      # Buyback-only items whose time is up go (the shop counted them as stock).
      def sweep(shop)
        list = instances(shop)
        return if list.empty?

        now = eco.wall_now
        changed = false
        known = meta(shop)
        list.each do |item|
          m = known[item.id]
          next unless m && m["only"] && buyback_until(shop, m) < now

          known.delete(item.id)
          @world.destroy(item)
          changed = true
        end
        live = list.to_h { |i| [i.id, true] }
        known.delete_if { |id, _| !live[id] && (changed = true) }
        economy.save! if changed
      end

      def hand_over(shop, item, qty, actor)
        q = Gear::ItemData.qty(item)
        piece = qty < q ? @engine.gear.split_stack(item, qty) : item
        @world.transfer(piece, actor, actor: actor, reason: :buy)
        if piece.equal?(item)
          m = meta(shop).delete(item.id)
          economy.bought_back!(shop, item.proto_id, qty) if m&.[]("only")
          economy.save!
        end
        @engine.gear.merge_stack(actor, piece) if @engine.gear.enabled? && @engine.gear.gear?(piece) && @engine.gear.view(piece).stackable
        piece
      end

      # -- simulated customers (Economy::PriceIndex) ----------------------------------------------

      # A region's consumer buys one unit from a shop's stock.
      def consumer_purchase(shop, proto_id)
        return false unless economy.consume_stock!(shop, proto_id, 1)

        room = home_room(shop)
        proto = @world.prototype(proto_id)
        region = eco.defs.region_of(room)
        if proto && (m = eco.merchant_account(shop))
          unit = eco.unit_price(shop, room, nil, proto: proto, side: :buy).first
          eco.issue(to: m, cur: currency(shop, room), amount: unit, source: "consumers", meta: { "shop" => shop.key, "item" => proto_id }) if unit.positive?
        end
        eco.prices.note(shop, proto_id, region, bought: 1)
        true
      end
    end
  end
end
