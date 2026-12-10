# frozen_string_literal: true

module YamiMUD
  module Economy
    # Merchant prices (mixed into System). One exact calculation for every
    # shop, from the item's worth to the amount paid:
    #
    #   worth       the prototype's "value" (equipment: its appraisal: quality,
    #               condition, materials...), converted from the currency it
    #               is valued in (the prototype's "currency", else the default)
    #   x region    "price" and "prices" ({item | category:<c> | flag | "*": factor})
    #               of the region and each parent, shortages, policy sources
    #   x dynamic   the price index (PriceIndex), or 0.8's supply factor
    #   x shop      markup (buying) or markdown (selling), standing with its faction,
    #               wholesale tiers (buying in quantity), the best discount the
    #               customer qualifies for, a haggled discount
    #   formulas    economy_formula(:price) / (:sell_price)
    #
    # rounded once, at the end (buying up, selling down; anything with a
    # value costs at least 1). Selling is capped so it can never pay more
    # than buying the same thing back costs (less min_spread), nor more
    # than the customer paid this shop for one within loop_window: no
    # buy-sell loop makes money. Taxes (Taxes) are added or withheld on top.
    module Pricing
      Quote = Struct.new(:side, :cur, :unit, :qty, :subtotal, :taxes, :total, :notes, keyword_init: true) do
        # what the customer pays (buy) or receives (sell)
        def amount = total
        def tax = taxes.sum(&:amount)
      end

      def prices = (@prices ||= PriceIndex.new(self))

      # Exact value of a number that may be a Float (gear appraisals).
      def exact(v)
        case v
        when Integer, Rational then Rational(v)
        when Float then v.finite? ? Rational(v.round(6).to_s) : Rational(0)
        when nil then Rational(0)
        else Economy.rational(v.to_s, "value", max: MAX_AMOUNT)
        end
      end

      # What price tables can name for an item: its id, its category, its flags, "*".
      def price_keys(proto, item = nil)
        keys = []
        pid = item&.proto_id || proto&.id
        keys << pid if pid
        cat = proto && (proto.respond_to?(:data) ? proto.data : proto)&.dig("gear", "category")
        if cat
          keys << "category:#{cat}"
          keys << cat.to_s
        end
        keys.concat(Array(item.flags).map(&:to_s)) if item.respond_to?(:flags)
        keys << "*"
        keys
      end

      # Regional price factor for an item (exact).
      def region_factor(region, proto, item = nil)
        keys = price_keys(proto, item)
        f = Rational(1)
        @defs.region_chain(region).each do |r|
          f *= Economy.rational(r["price"], "price", max: 1000) if r["price"]
          table = r["prices"] || {}
          k = keys.find { |x| table.key?(x) }
          f *= Economy.rational(table[k], "prices.#{k}", max: 1000) if k
          f *= prices.shortage(r.id, keys)
        end
        source_policies(region).each do |h|
          table = h["prices"] || {}
          k = keys.find { |x| table.key?(x) }
          f *= Economy.rational(table[k].to_s, "prices.#{k}", max: 1000) if k
        end
        f
      end

      # The reason goods can't be traded in a region, or nil.
      def restricted(region, proto, item = nil)
        keys = price_keys(proto, item) - ["*"]
        @defs.region_chain(region).each do |r|
          hit = Array(r["restricted"]).map(&:to_s) & keys
          return "#{(proto&.name || item&.name).to_s.capitalize} can't be traded in #{r.name}." unless hit.empty?
        end
        nil
      end

      # An item's worth in `cur` at `region` (Rational, before shop factors).
      def worth(proto, item, cur, region, side)
        base = if item && side == :sell && gear.respond_to?(:sell_value) && (v = gear.sell_value(item))
                 exact(v) / [Gear::ItemData.qty(item), 1].max # (an appraisal is of the whole stack)
               elsif item && side == :buy && gear.respond_to?(:gear?) && gear.enabled? && gear.gear?(item)
                 exact(gear.view(item).total_value) / [Gear::ItemData.qty(item), 1].max
               else
                 Rational(proto ? proto["value"].to_i : 0)
               end
        from = (proto && proto["currency"]) || default_currency
        rate = from.to_s == cur.to_s ? Rational(1) : @defs.rate(from, cur, region: region)
        rate = Rational(1) unless rate.positive?
        base * rate
      end

      def standing_factor(shop, actor)
        return Rational(1) unless shop["faction"] && actor.respond_to?(:standing)

        Rational(5000 - actor.standing(shop["faction"]).to_i.clamp(-1000, 1000), 5000)
      end

      def wholesale_factor(shop, qty)
        tiers = shop["wholesale"]
        return Rational(1) unless tiers.is_a?(Hash) && qty > 1

        best = tiers.select { |min, _| min.to_s.to_i <= qty }.max_by { |min, _| min.to_s.to_i } or return Rational(1)
        Economy.rational(best[1].to_s, "wholesale", max: 100) / 100
      end

      # The best discount (percent) the customer qualifies for, with what it is.
      def discount(shop, actor)
        best = [Rational(0), nil]
        Array(shop["discounts"]).each do |d|
          next unless d.is_a?(Hash)

          pct = Economy.rational(d["percent"].to_s, "discount", max: 100) rescue next # rubocop:disable Style/RescueModifier
          next unless actor && unmet_requirement(actor, Array(d["requires"])).nil?

          best = [pct, d["name"] || "discount"] if pct > best[0]
        end
        if actor && (h = haggled(shop, actor)) && h > best[0]
          best = [h, "haggled"]
        end
        best
      end

      # -- haggling ---------------------------------------------------------------------------

      def haggles = (@haggles ||= {})

      def haggled(shop, actor)
        h = haggles[[actor.id, shop.key]] or return nil
        return haggles.delete([actor.id, shop.key]) && nil if h[1] < wall_now

        h[0]
      end

      # A customer haggles: shops with "haggle" (most percent off) ask
      # economy_formula(:haggle) (value: the shop's maximum; return the
      # percent granted, 0 to refuse). Without a formula, merchants don't
      # haggle. One try per shop per 10 minutes; the result lasts as long.
      def haggle(shop, actor)
        max = shop["haggle"] ? Economy.rational(shop["haggle"].to_s, "haggle", max: 90) : Rational(0)
        raise ValidationError, "#{shop.name} doesn't haggle." unless max.positive?
        raise ValidationError, "#{shop.name} won't haggle with you." if @defs.hooks.dig(:formulas, :haggle).to_a.empty?

        k = [actor.id, shop.key]
        if (h = haggles[k]) && h[1] >= wall_now
          raise ValidationError, "You've already haggled here; come back later." if h[2]
        end
        got = formula(:haggle, max, shop.data, actor)
        got = Economy.rational(got.to_s, "haggle", max: 90) rescue Rational(0) # rubocop:disable Style/RescueModifier
        got = got.clamp(Rational(0), max)
        haggles[k] = [got, wall_now + 600, true]
        haggles.delete_if { |_, v| v[1] < wall_now } if haggles.size > 1000
        got
      end

      # -- quotes -------------------------------------------------------------------------------

      # Recent purchases (loop prevention): [actor id, shop key, proto] => [[time, unit price]].
      def recent_purchases = (@recent_purchases ||= {})

      def note_purchase(actor, shop, proto, unit, window)
        return unless window.positive?

        k = [actor.id, shop.key, proto]
        list = (recent_purchases[k] ||= [])
        t = wall_now
        list.reject! { |at, _| at < t - window }
        list << [t, unit]
        # only the lowest prices matter: a busy buyer keeps a short list
        list.delete_at(list.each_with_index.max_by { |(_, u), _| u }[1]) if list.size > 8
        # forget stale customers now and then (not on every purchase)
        @purchases_noted = @purchases_noted.to_i + 1
        if (@purchases_noted % 2000).zero?
          recent_purchases.delete_if { |_, l| l.empty? || l.last[0] < t - window }
        end
      end

      def lowest_paid(actor, shop, proto, window)
        list = recent_purchases[[actor.id, shop.key, proto]] or return nil
        t = wall_now
        list.select { |at, _| at >= t - window }.map(&:last).min
      end

      # What one unit costs (buy) or fetches (sell) at `shop` in `room`.
      # Returns [unit price (Integer), notes].
      def unit_price(shop, room, actor, proto:, item: nil, side:, qty: 1, cur: nil)
        cur ||= shop_currency(shop, room)
        region = @defs.region_of(room)
        notes = []
        v = worth(proto, item, cur, region, side)
        return [0, notes] unless v.positive?

        v *= region_factor(region, proto, item)
        pid = item&.proto_id || proto&.id
        # a business sets its own prices (per item, or per kind of item)
        if side == :buy && (fixed = shop["prices"]).is_a?(Hash) && (p = fixed[item&.id] || fixed[pid])
          return [p.to_i, ["set by #{shop.name}"]]
        end
        v *= dynamic_factor(shop, pid, region)
        # what it cost to bring here (a caravan's price, margin, trip and tolls) is the least it goes for
        if side == :buy && pid && (lc = logistics.landed_cost(shop, pid)) && v < lc
          v = Rational(lc)
          notes << "carried here"
        end
        if side == :buy
          v *= exact(shop["markup"] || 1) * standing_factor(shop, actor)
          w = wholesale_factor(shop, qty)
          notes << "wholesale #{((1 - w) * 100).round(1).to_f}% off" if w < 1
          v *= w
          pct, what = discount(shop, actor)
          if pct.positive?
            v *= (100 - pct) / 100
            notes << "#{what} #{pct.round(1).to_f}% off"
          end
          v = exact(formula(:price, v, shop.data, pid, actor))
          [[v.ceil, 1].max, notes]
        else
          sf = standing_factor(shop, actor)
          v = v * exact(shop["markdown"] || "1/2") / sf
          v = exact(formula(:sell_price, v, shop.data, pid, actor))
          n = v.floor
          # never more than buying it back costs, less the spread
          set = prices.settings(shop, region)
          back, = unit_price(shop, room, actor, proto: proto, item: item, side: :buy, qty: 1, cur: cur)
          cap = (back * (1 - set["min_spread"])).floor
          cap -= 1 if set["min_spread"].zero? && back.positive? && cap >= back # strictly below: a loop loses
          n = [n, cap].min
          if (paid = lowest_paid(actor, shop, pid, set["loop_window"]))
            n = [n, (paid * (1 - [set["min_spread"], Rational(1, 10)].max)).floor].min
          end
          [[n, 0].max, notes]
        end
      end

      def dynamic_factor(shop, proto_id, region)
        f = prices.factor(shop, proto_id, region)
        if f == 1 && shop["dynamic"] && !shop["pricing"] && (gp = @engine.gameplay)
          f = exact(gp.economy.supply_factor(shop, proto_id))
        end
        f
      end

      def shop_currency(shop, room) = (shop["currency"] || default_currency(room)).to_s

      # A full quote: unit price, quantity, taxes, what changes hands.
      def quote(shop, room, actor, proto:, item: nil, side:, qty: 1, unit: nil)
        cur = shop_currency(shop, room)
        unit ||= unit_price(shop, room, actor, proto: proto, item: item, side: side, qty: qty, cur: cur).first
        notes = side == :buy ? unit_price(shop, room, actor, proto: proto, item: item, side: side, qty: qty, cur: cur).last : []
        sub = unit * qty
        origin = item && item.gear.is_a?(Hash) ? item.gear["org"] : nil
        taxes = taxes_for(side == :buy ? "buy" : "sell", cur: cur, amount: sub, room: room, actor: actor, proto: proto,
                                                         item: item, origin: side == :sell ? origin : nil, exempt: shop["tax_exempt"] == true)
        total = side == :buy ? sub + added_tax(taxes) : sub - taxes.sum(&:amount)
        Quote.new(side: side, cur: cur, unit: unit, qty: qty, subtotal: sub, taxes: taxes, total: [total, 0].max, notes: notes)
      end
    end
  end
end
