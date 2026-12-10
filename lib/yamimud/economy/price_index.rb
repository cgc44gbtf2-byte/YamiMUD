# frozen_string_literal: true

module YamiMUD
  module Economy
    # Dynamic prices (engine.economy.prices).
    #
    # A shop (or every shop of a region) with pricing "dynamic" keeps a
    # price factor per item it trades, starting at 1. Every adjustment
    # interval the factor moves by
    #
    #   trade pressure      sensitivity x (units customers bought - units they sold) / (all units traded + 2)
    #   stock pressure      sensitivity x (target - stock) / (2 x target)  (shops with limited stock and a target)
    #   reversion           -reversion x (factor - 1)                     (when nobody traded: prices drift home)
    #
    # clamped to +/- max_move, and the factor to [min, max]. The bounded
    # step, the damping of trade pressure by volume and the reversion keep
    # prices from oscillating or running away; min > 0 keeps them positive.
    # Factors are kept to 1/10000.
    #
    # Few players: a region's "demand" ({item: units per hour}) has
    # simulated customers buy from the region's shops with limited stock,
    # paying the merchant (new money, source "consumers", within issue
    # limits; economy_policy consumers: no turns it off). Their purchases
    # count as demand, so prices and stock move without players.
    #
    # State: data/economy/prices.json (saved with the snapshot).
    class PriceIndex
      FILE = "economy/prices.json"
      SCALE = 10_000

      attr_reader :entries, :shortages

      def initialize(system)
        @system = system
        @entries = {}   # "shop|proto" => { "i" => "n/d", "b" => n, "s" => n, "at" => t, "r" => region }
        @shortages = {} # region id => { key => { "f" => "n/d", "until" => t } }
        @consumed = {}  # "region|proto" => { "f" => fractional units, "at" => t }
        @loaded = false
      end

      def world = @system.world
      def now = @system.wall_now

      def load!
        return if @loaded

        doc = world.pending_document(FILE)
        doc = nil if doc == :deleted
        doc ||= @system.engine.store.read_json(FILE) || {}
        @entries = (doc["entries"] || {}).select { |_, v| v.is_a?(Hash) }
        @shortages = (doc["shortages"] || {}).select { |_, v| v.is_a?(Hash) }
        @consumed = (doc["consumed"] || {}).select { |_, v| v.is_a?(Hash) }
        @loaded = true
      end

      def save! = world.queue_write(FILE, -> { { "format" => 1, "entries" => @entries, "shortages" => @shortages, "consumed" => @consumed } })

      # The pricing settings for a shop where it is (policy, then regions
      # outermost first, then the shop's own fields), exact.
      # (cached per shop record, region and definitions: they change only
      # when content or records do)
      def settings(shop, region)
        key = "#{shop&.object_id}:#{region ? region.id : nil}:#{@system.defs.object_id}"
        cache = (@settings_cache ||= {})
        cache.clear if cache.size > 5000
        cache[key] ||= compute_settings(shop, region).freeze
      end

      def compute_settings(shop, region)
        h = @system.policy("pricing").to_h.dup
        @system.defs.region_chain(region).reverse_each { |r| h.merge!(r["pricing"]) if r["pricing"].is_a?(Hash) }
        if shop
          h["mode"] = shop["pricing"] if shop["pricing"]
          { "price_min" => "min", "price_max" => "max", "sensitivity" => "sensitivity", "max_move" => "max_move",
            "target" => "target" }.each { |f, k| h[k] = shop[f].to_s if shop[f] }
        end
        Economy.pricing_settings(h, "pricing")
      rescue ValidationError => e
        Log.warn("economy: pricing of #{shop&.key}: #{e.message}")
        Economy.pricing_settings(@system.policy("pricing"), "pricing")
      end

      def dynamic?(shop, region) = settings(shop, region)["mode"] == "dynamic"
      def key(shop, proto) = "#{shop.key}|#{proto}"

      # The current factor (Rational) for an item at a shop: 1 unless dynamic.
      def factor(shop, proto, region)
        return Rational(1) unless dynamic?(shop, region)

        e = @entries[key(shop, proto)]
        e ? Rational(e["i"]) : Rational(1)
      end

      # Records units bought from / sold to a dynamic shop.
      def note(shop, proto, region, bought: 0, sold: 0)
        return unless dynamic?(shop, region)

        e = (@entries[key(shop, proto)] ||= { "i" => "1", "b" => 0, "s" => 0, "at" => now.round })
        e["b"] = e["b"].to_i + bought
        e["s"] = e["s"].to_i + sold
        e["r"] = region&.id
        save!
      end

      # -- shortages (staff, world events, scripts) ---------------------------------------------

      # A temporary price factor in a region for an item, "category:<c>" or
      # "*" (a famine: bread x3 for a day). factor 1 or until in the past clears it.
      def set_shortage(region_id, key, factor, seconds: nil)
        f = Economy.rational(factor, "shortage factor", max: 100)
        raise ValidationError, "shortage factor must be above 0" unless f.positive?

        h = (@shortages[region_id.to_s] ||= {})
        if f == 1
          h.delete(key.to_s)
          @shortages.delete(region_id.to_s) if h.empty?
        else
          h[key.to_s] = { "f" => f.to_s, "until" => seconds ? (now + seconds).round : nil }.compact
        end
        save!
      end

      def shortage(region_id, keys)
        h = @shortages[region_id.to_s] or return Rational(1)
        k = keys.find { |x| h.key?(x) } or return Rational(1)
        s = h[k]
        return Rational(1) if s["until"] && s["until"] < now

        Rational(s["f"])
      end

      # -- adjustment -------------------------------------------------------------------------------

      # Adjusts every due entry, and runs the regions' consumers. Returns
      # the number of entries adjusted.
      def tick!
        load!
        t = now
        consume!(t)
        n = 0
        @entries.each do |k, e|
          shop_key, proto = k.split("|", 2)
          shop = @system.engine.gameplay&.index&.get("shop", shop_key)
          next @entries.delete(k) unless shop

          region = e["r"] && @system.defs.region(e["r"])
          set = settings(shop, region)
          next unless set["mode"] == "dynamic"
          next if t - e["at"].to_f < set["interval"]

          adjust(e, set, stock_of(shop, proto), t)
          n += 1
        end
        @shortages.each_value { |h| h.delete_if { |_, s| s["until"] && s["until"] < t } }
        @shortages.delete_if { |_, h| h.empty? }
        save! if n.positive?
        n
      end

      def stock_of(shop, proto) = @system.engine.gameplay&.economy&.stock(shop, proto)

      def adjust(e, set, have, t)
        i = Rational(e["i"])
        b = e["b"].to_i
        s = e["s"].to_i
        pressure = Rational(0)
        pressure += set["sensitivity"] * (b - s) / (b + s + 2) if (b + s).positive?
        target = set["target"]
        pressure += set["sensitivity"] * (target - have) / target / 2 if target&.positive? && have
        pressure -= set["reversion"] * (i - 1) if (b + s).zero?
        move = pressure.clamp(-set["max_move"], set["max_move"])
        i = (i * (1 + move)).clamp(set["min"], set["max"])
        e["i"] = Rational((i * SCALE).round, SCALE).to_s
        e["b"] = 0
        e["s"] = 0
        e["at"] = t.round
        e["last"] = move.to_s
      end

      # Simulated customers: each region's demand per hour, bought from its
      # shops with limited stock (that sell the item), as whole units.
      def consume!(t)
        return if @system.policy("consumers") == false

        gp = @system.engine.gameplay or return
        @system.defs.all(:region).each_value do |r|
          (r["demand"] || {}).each do |proto, per_hour|
            rate = Economy.rational(per_hour.to_s, "demand", max: 1_000_000) rescue next # rubocop:disable Style/RescueModifier
            ck = "#{r.id}|#{proto}"
            c = (@consumed[ck] ||= { "f" => "0", "at" => t.round })
            dt = [t - c["at"].to_f, 0].max
            units = Rational(c["f"]) + (rate * Rational(dt.round) / 3600)
            whole = units.floor
            c["at"] = t.round
            shops = gp.shops_in_region(r).select { |s| gp.economy.limited?(s) && Array(s["sells"]).include?(proto) }
            sold = 0
            whole.times do
              shop = shops.select { |s| gp.economy.stock(s, proto).to_i.positive? }.max_by { |s| gp.economy.stock(s, proto).to_i } or break
              gp.commerce.consumer_purchase(shop, proto)
              sold += 1
            end
            # what could not be bought is not carried forward (no backlog of demand)
            c["f"] = (units - whole).to_s
            save! if sold.positive? || dt.positive?
          end
        end
      end
    end
  end
end
