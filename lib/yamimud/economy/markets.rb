# frozen_string_literal: true

module YamiMUD
  module Economy
    # Marketplaces and auctions (engine.economy.markets).
    #
    # A marketplace is local (its rooms), regional (anywhere in its region)
    # or global; a medieval market square and a system-wide exchange are the
    # same thing with a different scope. Marketplaces come from content
    # (`marketplace`), from player businesses that run an auction house,
    # and from shops that take goods on consignment ("consignment" percent).
    #
    # Listings:
    #   fixed     goods at a price per unit; buyers take some or all
    #   private   the same, offered to one player only
    #   consign   goods left with a shop, sold through its 'list' and 'buy'
    #   auction   bids from a minimum, rising by an increment; optional buyout
    #   buy       a buy order: money for so many units of an item at a price;
    #             sellers fill it
    # (A sell order is a fixed listing of several units.)
    #
    # Escrow: listed goods are in the vault, bids and buy orders' money in
    # ledger escrow accounts ("e:bid:<listing>:<bidder>", "e:lst:<listing>").
    # Neither can be touched by anything else until the listing settles or
    # is cancelled. Settlement is automatic when a listing ends. What is due
    # to someone away (or to anyone, where the marketplace delivers by
    # collection) waits in their collection at the marketplace.
    #
    # Money: a listing fee when listing (percent of the asking value plus
    # a flat fee), a commission on each sale; both go to the marketplace's
    # business, its treasury, or out of the economy. "commission" taxes are
    # taken from sales too.
    class Markets
      FILE = "economy/markets.json"
      Market = Struct.new(:id, :name, :data, :scope, :rooms, :region, :fees_to, :kinds, keyword_init: true) do
        def place = "market:#{id}"
        def [](k) = data[k.to_s]
      end

      attr_reader :listings, :history

      def initialize(system)
        @s = system
        @listings = {}
        @history = []
        @seq = 0
        @loaded = false
      end

      def world = @s.world
      def ledger = @s.ledger
      def vault = @s.vault
      def settings = @s.policy("markets") || DEFAULT_POLICY["markets"]
      def now = @s.wall_now

      def load!
        return if @loaded

        doc = world.pending_document(FILE)
        doc = nil if doc == :deleted
        doc ||= @s.engine.store.read_json(FILE) || {}
        @listings = (doc["listings"] || {}).select { |_, v| v.is_a?(Hash) }
        @history = Array(doc["history"]).last(settings["history"].to_i)
        @seq = doc["seq"].to_i
        @loaded = true
      end

      def save! = world.queue_write(FILE, -> { { "format" => 1, "seq" => @seq, "listings" => @listings, "history" => @history } })

      def start
        load!
        every = settings["settle_interval"].to_i.clamp(5, 3600)
        @s.engine.scheduler.every(every, owner: :economy, name: "market settlement") { YamiMUD.best_effort("markets: settle") { settle! } }
        @s.engine.events.unsubscribe_owner(:economy_markets)
        @s.engine.events.subscribe(:shop_restocked, owner: :economy_markets) { |e| YamiMUD.best_effort("markets: orders") { fill_orders(e[:shop]) } }
      end

      # -- marketplaces --------------------------------------------------------------------------------

      def market(id)
        id = id.to_s.delete_prefix("market:")
        if (d = @s.defs.market(id))
          return Market.new(id: d.id, name: d.name, data: d.data, scope: d["scope"] || "local", rooms: Array(d["rooms"]),
                            region: d["region"] && @s.defs.region(d["region"]), fees_to: fees_account(d),
                            kinds: Array(d["kinds"]).empty? ? LISTING_KINDS - ["consign"] : Array(d["kinds"]))
        end
        if id.start_with?("biz-") && (b = @s.businesses.get(id.delete_prefix("biz-"))) && b["market"]
          m = b["market"]
          return Market.new(id: id, name: "#{b['name']} (auction house)", data: m.merge("currencies" => [b["currency"]].compact),
                            scope: "local", rooms: [b["room"]], region: nil, fees_to: @s.businesses.account(b),
                            kinds: LISTING_KINDS - ["consign"])
        end
        if id.start_with?("shop-") && (shop = @s.engine.gameplay&.index&.get("shop", id.delete_prefix("shop-"))) && shop["consignment"]
          return Market.new(id: id, name: shop.name, data: { "commission" => shop["consignment"].to_s, "currencies" => [shop["currency"]].compact,
                                                             "deliver" => "collect" },
                            scope: "local", rooms: [shop["room"]].compact, region: nil, fees_to: @s.merchant_account(shop), kinds: %w[consign])
        end
        nil
      end

      def fees_account(d)
        return @s.treasury!(@s.treasury_id(d["treasury"])) if d["treasury"]

        nil
      end

      def all
        list = @s.defs.all(:market).keys.filter_map { |id| market(id) }
        list.concat(@s.businesses.all.filter_map { |b| b["market"] ? market("biz-#{b['id']}") : nil })
        list
      end

      def reachable?(m, actor)
        return false unless m && actor.respond_to?(:room) && actor.room
        return false if m["requires"] && @s.unmet_requirement(actor, Array(m["requires"]))

        case m.scope
        when "global" then true
        when "regional" then @s.defs.region_chain(@s.defs.region_of(actor.room)).include?(m.region)
        else m.rooms.include?(actor.room.id) || (m.id.start_with?("shop-") && @s.engine.gameplay.commerce.shop_in(actor.room)&.first&.key == m.id.delete_prefix("shop-"))
        end
      end

      # Marketplaces reachable from where the actor is.
      def here(actor) = all.select { |m| reachable?(m, actor) }

      SCOPE_RANK = { "local" => 0, "regional" => 1, "global" => 2 }.freeze

      # The marketplace to use here: the most local one that deals in `cur`.
      def here!(actor, name = nil, cur: nil)
        list = here(actor).sort_by { |m| [SCOPE_RANK.fetch(m.scope, 3), m.id] }
        raise ValidationError, "There is no marketplace here." if list.empty?

        if name
          w = name.to_s.downcase
          return list.find { |m| m.id == w || m.name.downcase.include?(w) } || raise(ValidationError, "No marketplace '#{name}' here.")
        end
        return list.first unless cur

        list.find { |m| Array(m["currencies"]).empty? || Array(m["currencies"]).include?(cur.to_s) } or
          raise ValidationError, "No marketplace here deals in #{@s.currency(cur).plural}."
      end

      def setting(m, key)
        v = m[key]
        v.nil? ? settings[key] : v
      end

      def currency_for(m, actor, cur = nil)
        list = Array(m["currencies"]).compact
        c = cur || list.first || @s.default_currency(actor.room)
        raise ValidationError, "#{m.name} deals in #{list.map { |x| @s.currency(x).plural }.join(', ')}." if !list.empty? && !list.include?(c.to_s)

        c.to_s
      end

      def duration(m, hours)
        d = DEFAULT_POLICY.dig("markets", "durations").merge(settings["durations"] || {}).merge(m["durations"] || {})
        secs = hours ? (hours.to_f * 3600).round : d["default"].to_i
        secs.clamp(d["min"].to_i, d["max"].to_i)
      end

      # -- listing -----------------------------------------------------------------------------------

      def next_id
        @seq += 1
        "ls#{@seq.to_s(36)}"
      end

      # Open listings per seller, counted once and kept up to date.
      def open_listings(seller_id)
        @open_by_seller ||= @listings.values.select { |l| l["state"] == "open" }.group_by { |l| l["seller"] }.transform_values(&:size)
        @open_by_seller[seller_id].to_i
      end

      def count_open(seller_id, delta)
        return unless @open_by_seller

        n = @open_by_seller[seller_id].to_i + delta
        n.positive? ? @open_by_seller[seller_id] = n : @open_by_seller.delete(seller_id)
      end

      def check_kind!(m, kind)
        raise ValidationError, "#{m.name} doesn't take #{kind} listings." unless m.kinds.include?(kind)
      end

      def check_count!(m, actor)
        max = setting(m, "max_listings").to_i
        raise ValidationError, "You already have #{max} listings open." if open_listings(actor.id) >= max
      end

      # The goods a seller lists: split off and into escrow.
      def escrow_goods(actor, item, qty, lid)
        raise ValidationError, "You aren't carrying #{item.name}." unless item.location.equal?(actor)
        if @s.gear.enabled? && @s.gear.gear?(item)
          v = @s.gear.view(item)
          raise ValidationError, "#{item.name} cannot be traded." if v.no_trade
          raise ValidationError, "#{item.name} is bound to you." if Gear::ItemData.bound(item)
        end
        raise ValidationError, "#{item.name} is already in use." if Gear::ItemData.reserved(item)

        q = Gear::ItemData.qty(item)
        qty = (qty || q).to_i
        raise ValidationError, "You have only #{q} of #{item.name}." if qty < 1 || qty > q

        part = qty < q ? @s.gear.split_stack(item, qty) : item
        vault.put(part, ref: lid, owner: actor.id)
      end

      def listing_fee(m, actor, cur, value, lid)
        pct = m["listing_fee"] ? Economy.rational(m["listing_fee"], "listing fee", max: 100) : 0
        fee = Economy.percent_of(value, pct) + m["listing_flat"].to_i
        return 0 unless fee.positive?

        @s.charge(actor, cur, fee, to: m.fees_to, sink: "listing_fee", meta: { "listing" => lid, "market" => m.id })
        fee
      end

      def base(m, actor, kind, cur, extra)
        { "id" => nil, "market" => m.id, "kind" => kind, "seller" => actor.id, "seller_name" => actor.name, "cur" => cur,
          "created" => now.round, "state" => "open" }.merge(extra)
      end

      # Fixed-price, private or consignment: `price` per unit.
      def sell(actor, m, item, qty: nil, price:, to: nil, hours: nil, cur: nil, kind: nil)
        kind ||= to ? "private" : "fixed"
        check_kind!(m, kind)
        check_count!(m, actor)
        raise ValidationError, "Ask for more than nothing." unless price.to_i.positive?

        cur = currency_for(m, actor, cur)
        lid = next_id
        l = nil
        @s.atomic do
          part = escrow_goods(actor, item, qty, lid)
          n = Gear::ItemData.qty(part)
          fee = listing_fee(m, actor, cur, price * n, lid)
          l = base(m, actor, kind, cur, "id" => lid, "proto" => part.proto_id, "name" => part.name, "qty" => n, "price" => price,
                                        "items" => [part.id], "ends" => (now + duration(m, hours)).round, "fee" => fee)
          if to
            l["to"] = to.id
            l["to_name"] = to.name
          end
          @listings[lid] = l
          count_open(actor.id, 1)
        end
        save!
        to&.send_text("{yellow}#{actor.name} offers you #{l['qty'] > 1 ? "#{l['qty']} x " : ''}#{l['name']} for #{@s.fmt(cur, price)}#{' each' if l['qty'] > 1} ('market buy #{lid}' at #{m.name}).{x}")
        published(:listed, l)
        l
      end

      def auction(actor, m, item, qty: nil, start:, buyout: nil, hours: nil, cur: nil)
        check_kind!(m, "auction")
        check_count!(m, actor)
        raise ValidationError, "Start the bidding above nothing." unless start.to_i.positive?
        raise ValidationError, "The buyout must be above the starting bid." if buyout && buyout <= start

        cur = currency_for(m, actor, cur)
        lid = next_id
        l = nil
        @s.atomic do
          part = escrow_goods(actor, item, qty, lid)
          fee = listing_fee(m, actor, cur, start, lid)
          l = base(m, actor, "auction", cur, "id" => lid, "proto" => part.proto_id, "name" => part.name, "qty" => Gear::ItemData.qty(part),
                                             "start" => start, "buyout" => buyout, "bid" => 0, "bids" => 0, "items" => [part.id],
                                             "ends" => (now + duration(m, hours)).round, "fee" => fee).compact
          @listings[lid] = l
          count_open(actor.id, 1)
        end
        save!
        published(:listed, l)
        l
      end

      # A buy order: `qty` of `proto` at `price` each; the money waits in escrow.
      def want(actor, m, proto, qty:, price:, hours: nil, cur: nil)
        check_kind!(m, "buy")
        check_count!(m, actor)
        raise ValidationError, "Offer more than nothing." unless price.to_i.positive? && qty.to_i.positive?

        cur = currency_for(m, actor, cur)
        lid = next_id
        l = nil
        @s.atomic do
          fee = listing_fee(m, actor, cur, price * qty, lid)
          esc = escrow!("e:lst:#{lid}", actor.id, "buy order #{lid}")
          @s.pay(from: actor, to: esc, cur: cur, amount: price * qty, type: "escrow", by: actor, fee: false, meta: { "listing" => lid })
          l = base(m, actor, "buy", cur, "id" => lid, "proto" => proto.id, "name" => proto.name, "qty" => qty, "price" => price,
                                         "ends" => (now + duration(m, hours)).round, "fee" => fee)
          @listings[lid] = l
          count_open(actor.id, 1)
        end
        save!
        published(:listed, l)
        l
      end

      def escrow!(id, owner, name)
        ledger.open(id, kind: "escrow", owner: owner, name: name) unless ledger.exist?(id)
        id
      end

      # -- buying, bidding, filling --------------------------------------------------------------------

      def listing!(lid, actor = nil)
        l = @listings[lid.to_s] or raise ValidationError, "There is no listing #{lid}."
        raise ValidationError, "Listing #{lid} has closed." unless l["state"] == "open"
        raise ValidationError, "That listing is private." if l["to"] && actor && l["to"] != actor.id && l["seller"] != actor.id

        l
      end

      def reach!(l, actor)
        m = market(l["market"]) or raise ValidationError, "That marketplace is gone."
        raise ValidationError, "You can't reach #{m.name} from here." unless reachable?(m, actor)

        m
      end

      def deliver_mode(m) = setting(m, "deliver") == "auto"

      # Pays the seller for a sale of `gross` from `from`: commission and
      # commission taxes off, the rest delivered.
      def pay_seller(m, l, from, gross, payer: nil)
        cur = l["cur"]
        pct = m["commission"] ? Economy.rational(m["commission"], "commission", max: 100) : 0
        commission = Economy.percent_of(gross, pct)
        taxes = @s.taxes_for("commission", cur: cur, amount: gross, room: payer&.room || (m.rooms.first && world.room(m.rooms.first)), actor: payer)
        net = gross - commission - taxes.sum(&:amount)
        raise ValidationError, "The commission and taxes on #{@s.fmt(cur, gross)} are more than it." if net.negative?

        if commission.positive?
          if m.fees_to
            @s.pay(from: from, to: m.fees_to, cur: cur, amount: commission, type: "commission", by: payer, fee: false, meta: { "listing" => l["id"] })
          else
            @s.destroy(from: from, cur: cur, amount: commission, sink: "commission", by: payer, meta: { "listing" => l["id"] })
          end
        end
        @s.collect_taxes(taxes, from: from, cur: cur, by: payer, meta: { "listing" => l["id"] })
        @s.vault.deliver(m.place, l["seller"], money: [[from, cur, net, { "listing" => l["id"], "sale" => true }]], auto: deliver_mode(m),
                                               note: "Payment for #{l['name']}")
        net
      end

      # Buys `qty` from a fixed, private or consignment listing, or an
      # auction's whole lot at its buyout price. Returns [items, total].
      def buy(actor, lid, qty: nil)
        l = listing!(lid, actor)
        m = reach!(l, actor)
        raise ValidationError, "You can't buy your own listing ('market cancel #{lid}')." if l["seller"] == actor.id

        auction = l["kind"] == "auction"
        raise ValidationError, "That auction has no buyout price; bid on it." if auction && !l["buyout"]
        raise ValidationError, "That is a buy order: sell to it with 'market fill #{lid}'." if l["kind"] == "buy"

        qty = auction ? l["qty"] : (qty || l["qty"]).to_i
        raise ValidationError, "Only #{l['qty']} are listed." if qty < 1 || qty > l["qty"]

        total = auction ? l["buyout"] : l["price"] * qty
        cur = l["cur"]
        raise ValidationError, "That costs #{@s.fmt(cur, total)}; you have #{@s.fmt(cur, @s.carried(actor, cur))}." if @s.carried(actor, cur) < total

        got = nil
        @s.atomic do
          @s.guard(l) { |r| @listings[r["id"]] = r if r["state"] == "open"; @open_by_seller = nil }
          refund_bidder(m, l) if auction
          pay_seller(m, l, actor, total, payer: actor)
          got = take_goods(l, qty)
          got.each { |i| vault.release(i, actor) }
          l["qty"] -= qty
          close(l, "sold", buyer: actor) if l["qty"].zero?
        end
        save!
        notify_seller(l, "#{actor.name} bought #{qty > 1 ? "#{qty} x " : ''}#{l['name']} for #{@s.fmt(cur, total)}.")
        published(:sold, l, buyer: actor, qty: qty, total: total)
        [got, total]
      end

      def take_goods(l, qty)
        items = l["items"].filter_map { |id| world.find(id) }
        out = []
        left = qty
        items.each do |i|
          break if left <= 0

          q = Gear::ItemData.qty(i)
          if q <= left
            out << i
            l["items"].delete(i.id)
            left -= q
          else
            part = vault.split(i, left)
            out << part
            left = 0
          end
        end
        raise ValidationError, "The goods for that listing are missing." if left.positive?

        out
      end

      def min_bid(m, l)
        return l["start"] if l["bid"].to_i.zero?

        pct = Economy.rational(setting(m, "increment").to_s, "increment", max: 100)
        l["bid"] + [Economy.percent_of(l["bid"], pct), setting(m, "min_increment").to_i, 1].max
      end

      def bid(actor, lid, amount)
        l = listing!(lid, actor)
        m = reach!(l, actor)
        raise ValidationError, "That isn't an auction." unless l["kind"] == "auction"
        raise ValidationError, "You can't bid on your own auction." if l["seller"] == actor.id

        need = min_bid(m, l)
        raise ValidationError, "The least you can bid is #{@s.fmt(l['cur'], need)}." if amount < need
        if l["buyout"] && amount >= l["buyout"]
          raise ValidationError, "That is at least the buyout price: 'market buy #{lid}' takes it now."
        end

        cur = l["cur"]
        mine = l["bidder"] == actor.id ? l["bid"] : 0
        raise ValidationError, "You don't have #{@s.fmt(cur, amount - mine)} more." if @s.carried(actor, cur) < amount - mine

        @s.atomic do
          @s.guard(l) { |r| @listings[r["id"]] = r if r["state"] == "open"; @open_by_seller = nil }
          refund_bidder(m, l) unless l["bidder"] == actor.id
          esc = escrow!("e:bid:#{lid}:#{actor.id}", actor.id, "bid on #{lid}")
          @s.pay(from: actor, to: esc, cur: cur, amount: amount - mine, type: "escrow", by: actor, fee: false, meta: { "listing" => lid })
          l["bid"] = amount
          l["bidder"] = actor.id
          l["bidder_name"] = actor.name
          l["bids"] = l["bids"].to_i + 1
          # a bid in the last minutes keeps the auction open a little longer
          ext = settings["snipe_extend"].to_i
          l["ends"] = (now + ext).round if ext.positive? && l["ends"] - now < ext
        end
        save!
        notify_seller(l, "#{actor.name} bids #{@s.fmt(cur, amount)} for #{l['name']}.")
        published(:bid, l, bidder: actor, amount: amount)
        l
      end

      # The current highest bidder's money goes back (outbid, bought out, cancelled).
      def refund_bidder(m, l)
        return unless l["bidder"]

        esc = "e:bid:#{l['id']}:#{l['bidder']}"
        n = ledger.exist?(esc) ? ledger.balance(esc, l["cur"]) : 0
        vault.deliver(m.place, l["bidder"], money: [[esc, l["cur"], n, { "listing" => l["id"], "refund" => true }]], auto: true,
                                            note: "Your bid on #{l['name']} was returned")
        ledger.close(esc) if ledger.exist?(esc) && ledger.balances(esc).values.all?(&:zero?)
        prev = @s.online(l["bidder"])
        @s.tell_char(prev, "{yellow}You have been outbid on #{l['name']} (#{l['id']}); your #{@s.fmt(l['cur'], n)} is returned.{x}")
        @s.notice(prev, "Outbid on #{l['name']} (#{l['id']})") if prev
        l.delete("bidder")
        l.delete("bidder_name")
        l["bid"] = 0
      end

      # Sells to a buy order: `qty` matching items from the seller's hands.
      def fill(actor, lid, qty: nil)
        l = listing!(lid, actor)
        m = reach!(l, actor)
        raise ValidationError, "That isn't a buy order." unless l["kind"] == "buy"
        raise ValidationError, "That is your own order." if l["seller"] == actor.id

        qty = (qty || l["qty"]).to_i.clamp(1, l["qty"])
        have = actor.items.select { |i| i.proto_id == l["proto"] && !Gear::ItemData.reserved(i) && !Gear::ItemData.worn?(i) }
        raise ValidationError, "You have no #{l['name']} to sell." if have.empty?

        qty = [qty, have.sum { |i| Gear::ItemData.qty(i) }].min
        gross = l["price"] * qty
        esc = "e:lst:#{lid}"
        @s.atomic do
          @s.guard(l) { |r| @listings[r["id"]] = r if r["state"] == "open"; @open_by_seller = nil }
          left = qty
          have.each do |i|
            break if left <= 0

            q = Gear::ItemData.qty(i)
            n = [q, left].min
            part = escrow_goods(actor, i, n, "#{lid}-d")
            @s.vault.deliver(m.place, l["seller"], items: [part], auto: deliver_mode(m), note: l["name"])
            left -= n
          end
          pay_seller(m, l.merge("seller" => actor.id, "seller_name" => actor.name), esc, gross, payer: actor)
          l["qty"] -= qty
          close(l, "filled") if l["qty"].zero?
        end
        save!
        notify_seller(l, "#{actor.name} sold you #{qty} x #{l['name']} for your order #{lid}.")
        published(:filled, l, seller: actor, qty: qty, total: gross)
        [qty, gross]
      end

      def cancel(actor, lid, staff: false)
        l = listing!(lid)
        raise ValidationError, "That isn't your listing." unless staff || l["seller"] == actor.id

        m = market(l["market"])
        if l["kind"] == "auction" && l["bidder"] && !staff && !settings["cancel_with_bids"]
          raise ValidationError, "Someone has bid on it; it can't be withdrawn now."
        end

        @s.atomic do
          @s.guard(l) { |r| @listings[r["id"]] = r if r["state"] == "open"; @open_by_seller = nil }
          refund_bidder(m, l) if l["kind"] == "auction"
          return_goods(m, l, actor)
          close(l, "cancelled")
        end
        save!
        published(:cancelled, l, by: actor)
        l
      end

      # Unsold goods (or a buy order's money) go back to whoever listed them.
      def return_goods(m, l, actor = nil)
        here = actor && actor.id == l["seller"] && m && reachable?(m, actor)
        place = m ? m.place : "market:#{l['market']}"
        if l["kind"] == "buy"
          esc = "e:lst:#{l['id']}"
          n = ledger.exist?(esc) ? ledger.balance(esc, l["cur"]) : 0
          here ? (@s.pay(from: esc, to: actor, cur: l["cur"], amount: n, type: "refund", fee: false) if n.positive?) :
                 vault.deliver(place, l["seller"], money: [[esc, l["cur"], n, { "listing" => l["id"], "refund" => true }]],
                                                   auto: m && deliver_mode(m), note: "The money for your order #{l['id']}")
          ledger.close(esc) if ledger.exist?(esc) && ledger.balances(esc).values.all?(&:zero?)
        else
          items = l["items"].filter_map { |id| world.find(id) }
          if here
            items.each { |i| vault.release(i, actor) }
          else
            vault.deliver(place, l["seller"], items: items, auto: m && deliver_mode(m), note: "Your unsold #{l['name']}")
          end
          l["items"] = []
        end
      end

      def close(l, state, buyer: nil)
        count_open(l["seller"], -1) if l["state"] == "open"
        l["state"] = state
        l["closed"] = now.round
        l["buyer_name"] = buyer.name if buyer
        @listings.delete(l["id"])
        h = l.slice("id", "market", "kind", "seller_name", "buyer_name", "bidder_name", "name", "qty", "price", "bid", "cur", "state", "closed").compact
        @history << h
        @s.on_rollback { @history.delete_if { |x| x.equal?(h) } }
        @history.shift while @history.size > settings["history"].to_i
      end

      # -- settlement ------------------------------------------------------------------------------------

      def settle!
        load!
        t = now
        due = @listings.values.select { |l| l["state"] == "open" && l["ends"].to_i <= t }
        due.each { |l| YamiMUD.best_effort("markets: settle #{l['id']}") { settle_one(l) } }
        save! unless due.empty?
        due.size
      end

      def settle_one(l)
        m = market(l["market"])
        @s.settle_once(l, "settle") do
          @s.guard(l) { |r| @listings[r["id"]] = r if r["state"] == "open"; @open_by_seller = nil }
          if l["kind"] == "auction" && l["bidder"] && m
            esc = "e:bid:#{l['id']}:#{l['bidder']}"
            winner = l["bidder"]
            pay_seller(m, l, esc, l["bid"])
            items = l["items"].filter_map { |id| world.find(id) }
            vault.deliver(m.place, winner, items: items, auto: deliver_mode(m), note: "#{l['name']}, which you won at auction")
            l["items"] = []
            ledger.close(esc) if ledger.exist?(esc) && ledger.balances(esc).values.all?(&:zero?)
            notify_seller(l, "Your auction of #{l['name']} sold to #{l['bidder_name']} for #{@s.fmt(l['cur'], l['bid'])}.")
            close(l, "sold")
            published(:sold, l, buyer_id: winner, total: l["bid"])
          else
            return_goods(m, l)
            notify_seller(l, "Your listing of #{l['name']} (#{l['id']}) ended unsold.")
            close(l, "expired")
            published(:expired, l)
          end
        end
      end

      # -- special orders at shops ----------------------------------------------------------------------------

      # A customer orders an item a shop sells (shops with "orders": yes):
      # paid now (into escrow), filled from stock at the next restock, then
      # collected at the shop (or delivered, if the customer is there).
      def special_order(actor, shop, proto, qty)
        raise ValidationError, "#{shop.name} doesn't take orders." unless shop["orders"]
        raise ValidationError, "#{shop.name} doesn't sell #{proto.name}." unless Array(shop["sells"]).include?(proto.id)

        gp = @s.engine.gameplay
        raise ValidationError, "#{shop.name} has some in stock: just buy them." if gp.economy.stock(shop, proto.id).to_i >= qty

        room = actor.room
        q = @s.quote(shop, room, actor, proto: proto, side: :buy, qty: qty)
        raise ValidationError, "That costs #{@s.fmt(q.cur, q.total)}; you have #{@s.fmt(q.cur, @s.carried(actor, q.cur))}." if @s.carried(actor, q.cur) < q.total

        id = "so#{(@seq += 1).to_s(36)}"
        o = { "id" => id, "char" => actor.id, "name" => actor.name, "proto" => proto.id, "qty" => qty, "cur" => q.cur,
              "subtotal" => q.subtotal, "taxes" => q.taxes.map(&:to_h), "total" => q.total, "at" => now.round, "room" => room.id }
        @s.atomic do
          esc = escrow!("e:ord:#{id}", actor.id, "order #{id}")
          @s.pay(from: actor, to: esc, cur: q.cur, amount: q.total, type: "escrow", by: actor, fee: false, meta: { "order" => id, "shop" => shop.key })
          (gp.economy.state(shop)["orders"] ||= []) << o
        end
        gp.economy.save!
        save!
        o
      end

      def orders(shop) = (@s.engine.gameplay.economy.state(shop)["orders"] ||= [])

      def cancel_order(actor, shop, n)
        list = orders(shop).select { |o| o["char"] == actor.id }
        o = Commands::Views.nth(list, n) or raise ValidationError, "You have no such order here."
        esc = "e:ord:#{o['id']}"
        @s.atomic do
          @s.pay(from: esc, to: actor, cur: o["cur"], amount: ledger.balance(esc, o["cur"]), type: "refund", fee: false) if ledger.balance(esc, o["cur"]).positive?
          ledger.close(esc)
          orders(shop).delete(o)
        end
        @s.engine.gameplay.economy.save!
        o
      end

      # A shop restocked: orders are filled first, oldest first.
      def fill_orders(shop_key)
        gp = @s.engine.gameplay or return
        shop = gp.index.get("shop", shop_key) or return
        list = orders(shop)
        return if list.empty?

        list.dup.each do |o|
          break unless gp.economy.stock(shop, o["proto"]).to_i >= o["qty"]

          @s.atomic do
            gp.economy.consume_stock!(shop, o["proto"], o["qty"])
            esc = "e:ord:#{o['id']}"
            m = @s.merchant_account(shop)
            incl = o["taxes"].select { |t| t["inclusive"] }.sum { |t| t["amount"] }
            @s.charge(esc, o["cur"], o["subtotal"] - incl, to: m, sink: "shop:#{shop.key}", meta: { "order" => o["id"] })
            o["taxes"].each do |t|
              tx = Taxes::Tax.new(id: t["id"], name: t["name"], kind: t["kind"], amount: t["amount"], to: t["to"], inclusive: t["inclusive"])
              @s.collect_taxes([tx], from: esc, cur: o["cur"], meta: { "order" => o["id"] })
            end
            items = Array.new(o["qty"]) { world.spawn(o["proto"], into: vault.room, spawned_by: "shop:#{shop.key}") }
            items.each { |i| vault.put_spawned(i, ref: "#{o['id']}-d", owner: o["char"]) }
            vault.deliver("shop:#{shop.key}", o["char"], items: items, note: "Your order of #{o['qty']} x #{world.prototype(o['proto'])&.name}")
            ledger.close(esc) if ledger.balances(esc).values.all?(&:zero?)
            list.delete(o)
          end
          gp.economy.save!
        end
      end

      # -- views ------------------------------------------------------------------------------------------

      def search(actor, words: nil, kind: nil, max: nil, mine: false)
        reach = here(actor).map(&:id)
        w = words.to_s.downcase.split
        @listings.values.select do |l|
          next false unless l["state"] == "open"
          next false if mine ? l["seller"] != actor.id : !reach.include?(l["market"])
          next false if l["to"] && l["to"] != actor.id && l["seller"] != actor.id
          next false if l["kind"] == "consign" && !mine
          next false if kind && l["kind"] != kind
          next false if max && price_of(l) > max
          next false unless w.all? { |x| l["name"].downcase.include?(x) || l["proto"].to_s.include?(x) }

          true
        end.sort_by { |l| [l["ends"].to_i, l["id"]] }
      end

      def price_of(l) = l["kind"] == "auction" ? [l["bid"].to_i, l["start"].to_i].max : l["price"].to_i

      def consignments(shop) = @listings.values.select { |l| l["market"] == "shop-#{shop.key}" && l["state"] == "open" }

      def describe(l, actor = nil)
        cur = l["cur"]
        left = [l["ends"].to_i - now, 0].max
        time = left > 7200 ? "#{(left / 3600.0).round}h" : "#{(left / 60.0).ceil}m"
        what = "#{l['qty'] > 1 ? "#{l['qty']} x " : ''}#{l['name']}"
        price = case l["kind"]
                when "auction"
                  m = market(l["market"])
                  "bid #{@s.fmt(cur, l['bid'].to_i.positive? ? l['bid'] : l['start'])}#{" (#{l['bids']} bids)" if l['bids'].to_i.positive?}" \
                    "#{", next #{@s.fmt(cur, min_bid(m, l))}" if m}#{", buyout #{@s.fmt(cur, l['buyout'])}" if l['buyout']}"
                when "buy" then "wanted at #{@s.fmt(cur, l['price'])} each"
                else "#{@s.fmt(cur, l['price'])}#{' each' if l['qty'] > 1}"
                end
        mark = l["to"] ? " (private#{" for you" if actor && l['to'] == actor.id})" : ""
        [l["id"], l["kind"], what + mark, price, l["seller_name"], time]
      end

      def notify_seller(l, text)
        c = @s.online(l["seller"])
        c ? @s.tell_char(c, "{yellow}#{text}{x}") : ledger.notify(@s.wallet_id_for(l["seller"]), text)
        @s.notice(c, text) if c
      end

      # Listings as structured data (GMCP Economy.Market): never another
      # player's private offers.
      def payload(list, actor)
        { "listings" => list.first(100).map do |l|
          { "id" => l["id"], "kind" => l["kind"], "item" => l["proto"], "name" => l["name"], "qty" => l["qty"], "cur" => l["cur"],
            "price" => price_of(l), "price_text" => @s.fmt(l["cur"], price_of(l)), "buyout" => l["buyout"], "bids" => l["bids"],
            "seller" => l["seller_name"], "mine" => l["seller"] == actor.id, "private" => !l["to"].nil?, "ends" => l["ends"] }.compact
        end }
      end

      def published(what, l, **extra) = @s.events.publish(:"economy_market_#{what}", listing: l["id"], market: l["market"], **extra)

      def live?(ref)
        lid = ref.to_s.sub(/-d\z/, "")
        return true if @listings[lid]&.[]("state") == "open"

        @s.engine.gameplay&.index&.all("shop")&.any? { |s| orders(s).any? { |o| o["id"] == lid } }
      end
    end
  end
end
