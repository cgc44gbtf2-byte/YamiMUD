# frozen_string_literal: true

module YamiMUD
  module Gameplay
    # Persistent shop state for shops with limited stock or their own money
    # (world/economy.json, written in the snapshot transaction).
    #
    # Shop record fields (all optional; a shop with none of them keeps
    # 0.8's unlimited stock and unlimited money):
    #
    #   stock           {"town:bread": 10}   starting stock; makes stock limited
    #   unlimited       yes                  keep unlimited stock even with "stock"
    #   max_stock       30                   per item (default: twice the start, at least 10; never less than
    #                                        its starting stock: above max_stock is bulk, a quarter back a restock)
    #   restock_every   600                  seconds between restocks
    #   restock_amount  3                    items added per item each restock
    #   wallet          500                  the merchant's money; buying from players needs it
    #   budget          200                  most the merchant spends buying per restock period
    #   dynamic         yes                  prices follow supply: scarce items cost more
    #   elasticity      0.5                  how strongly (0-2)
    #
    # Restocking is one scheduler task per limited shop. After a restart, the
    # restocks missed while the server was down are applied at once.
    class Economy
      FILE = "world/economy.json"

      def initialize(system)
        @system = system
        @engine = system.engine
        @world = system.engine.world
        @state = {}
        @tasks = {}
        load
      end

      def load
        doc = @world.pending_document(FILE)
        doc = nil if doc == :deleted
        doc ||= @engine.store.read_json(FILE) || {}
        @state = (doc["shops"] || {}).select { |_, v| v.is_a?(Hash) }
      end

      def save! = @world.queue_write(FILE, -> { { "format" => 1, "shops" => @state } })

      def limited?(shop) = shop["stock"].is_a?(Hash) && !shop["unlimited"]
      def own_money?(shop) = !shop["wallet"].nil?
      def tracked?(shop) = limited?(shop) || own_money?(shop)

      def max_stock(shop, proto)
        first = shop["stock"].to_h[proto].to_i
        [(shop["max_stock"] || [first * 2, 10].max).to_i, first].max # (1.0.36: never less than it opened with)
      end

      # A shop gone for good: its state goes too.
      def forget(shop)
        save! if @state.delete(shop.key)
      end

      # The shop's state, created from its record on first use.
      def state(shop)
        st = @state[shop.key] ||= begin
          save!
          { "stock" => limited?(shop) ? shop["stock"].transform_values(&:to_i) : {},
            "spent" => 0, "restocked" => Time.now.to_f.round(1), "ledger" => true }.compact
        end
        take_in(shop, st) if limited?(shop) && !shop["stock"].each_key.all? { |p| st["stock"].key?(p) }
        st
      end

      # (1.0.36) What a shop has begun to sell since its state was saved (an
      # update of the game, an edit) opens with its starting stock too,
      # rather than with nothing.
      def take_in(shop, st)
        shop["stock"].each { |p, n| st["stock"][p] ||= n.to_i }
        save!
      end

      def stock(shop, proto)
        return nil unless limited?(shop)

        state(shop)["stock"][proto].to_i
      end

      # The shop's money: its ledger account (0.20; engine.economy).
      def wallet(shop)
        return nil unless own_money?(shop)

        eco = @engine.economy
        id = eco.merchant_account(shop)
        eco.ledger.available(id, shop["currency"] || eco.default_currency)
      end

      # Money a shop kept here before 0.20, once (it moves into the ledger).
      def legacy_wallet(shop)
        st = @state[shop.key] or return nil
        return nil if st["ledger"]

        n = st.delete("wallet")
        st["ledger"] = true
        save!
        n&.to_i
      end

      # Price factor from supply (1.0 without dynamic pricing).
      def supply_factor(shop, proto)
        return 1.0 unless shop["dynamic"] && limited?(shop)

        target = [max_stock(shop, proto) / 2.0, 1].max
        have = stock(shop, proto).to_f
        e = (shop["elasticity"] || 0.5).to_f.clamp(0, 2)
        (1.0 + (e * (target - have) / target)).clamp(0.5, 2.0)
      end

      # -- trades ----------------------------------------------------------------------

      def sold!(shop, proto, qty, total)
        return unless tracked?(shop)

        st = state(shop)
        if limited?(shop)
          raise ValidationError, "#{shop.name} has only #{st['stock'][proto].to_i} left." if st["stock"][proto].to_i < qty

          st["stock"][proto] = st["stock"][proto].to_i - qty
        end
        _ = total # (the money itself moves in the ledger: Commerce#buy)
        save!
      end

      # Checks the merchant can pay `price` for an item of `proto`.
      def can_buy!(shop, proto, price)
        return unless tracked?(shop)

        st = state(shop)
        if own_money?(shop)
          raise ValidationError, "#{shop.name} can't afford it right now." if wallet(shop) < price
          if shop["budget"] && st["spent"].to_i + price > shop["budget"].to_i
            raise ValidationError, "#{shop.name} isn't buying any more today."
          end
        end
        return unless limited?(shop) && st["stock"].key?(proto) && st["stock"][proto].to_i >= max_stock(shop, proto)

        raise ValidationError, "#{shop.name} has plenty of those already."
      end

      # The merchant bought an item. Returns true if it joins the counted
      # stock (count: false: the shop keeps the instance itself).
      def bought!(shop, proto, price, count: true)
        return false unless tracked?(shop)

        st = state(shop)
        st["spent"] = st["spent"].to_i + price if own_money?(shop) # (the money moves in the ledger: Commerce#sell)
        stocked = count && limited?(shop) && Array(shop["sells"]).include?(proto)
        st["stock"][proto] = st["stock"][proto].to_i + 1 if stocked
        save!
        stocked
      end

      # A customer bought back what it had sold (it had joined the stock).
      def bought_back!(shop, proto, qty)
        return unless limited?(shop) && Array(shop["sells"]).include?(proto)

        st = state(shop)
        st["stock"][proto] = [st["stock"][proto].to_i - qty, 0].max
        save!
      end

      # -- production (Gear: NPC crafting) ----------------------------------------------

      # A merchant made `qty` of an item it sells: up to max_stock joins the
      # stock. Returns how many joined (the rest stays with the maker).
      def produced!(shop, proto, qty)
        return 0 unless limited?(shop) && Array(shop["sells"]).include?(proto)

        st = state(shop)
        have = st["stock"][proto].to_i
        n = [qty, max_stock(shop, proto) - have].min
        return 0 unless n.positive?

        st["stock"][proto] = have + n
        save!
        n
      end

      # Materials a merchant takes from its own stock to make something.
      # Returns false (nothing taken) when there are not enough.
      def consume_stock!(shop, proto, qty)
        return false unless limited?(shop)

        st = state(shop)
        return false if st["stock"][proto].to_i < qty

        st["stock"][proto] = st["stock"][proto].to_i - qty
        save!
        true
      end

      # -- restocking --------------------------------------------------------------------

      # (Re)creates restock tasks for every shop with restock_every.
      def schedule_all(shops)
        @tasks.each_value(&:cancel!)
        @tasks.clear
        shops.each do |shop|
          every = shop["restock_every"].to_f
          next unless every >= 1 && tracked?(shop)

          st = state(shop)
          missed = ((Time.now.to_f - st["restocked"].to_f) / every).floor
          restock(shop, [missed, 50].min) if missed.positive?
          delay = [st["restocked"].to_f + every - Time.now.to_f, 1].max
          key = shop.key
          @tasks[key] = @engine.scheduler.after(delay, owner: self, name: "restock #{key}") { restock_task(key, every) }
        end
      end

      def restock_task(key, every)
        shop = @system.index.get("shop", key)
        return @tasks.delete(key) unless shop

        restock(shop)
        @tasks[key] = @engine.scheduler.after(every, owner: self, name: "restock #{key}") { restock_task(key, every) }
      end

      def restock(shop, times = 1)
        st = state(shop)
        if limited?(shop)
          amount = (shop["restock_amount"] || 1).to_i * times
          shop["stock"].each_key do |proto|
            # (1.0.36) What it keeps in bulk (ammunition) comes back in bulk.
            bulk = shop["stock"][proto].to_i > shop["max_stock"].to_i && shop["max_stock"] ? (shop["stock"][proto].to_i * times / 4.0).ceil : 0
            st["stock"][proto] = [st["stock"][proto].to_i + [amount, bulk].max, max_stock(shop, proto)].min
          end
        end
        st["spent"] = 0
        st["restocked"] = Time.now.to_f.round(1)
        save!
        @engine.events.publish(:shop_restocked, shop: shop.key)
      end

      def stats = { "shops" => @state.size, "restock_tasks" => @tasks.size }
    end
  end
end
