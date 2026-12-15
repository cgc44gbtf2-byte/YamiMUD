# frozen_string_literal: true

module YamiMUD
  module Property
    # Buying, selling, offers, auctions, transfers and grants (mixed into
    # Property::System). Docs: docs/PROPERTY.md#real-estate.
    #
    # Every sale is one economy unit: the buyer's money reaches each owner
    # (by share) and the fee its treasury, and the owners change, or
    # nothing happens. Each payment has an operation id the economy never
    # takes twice. Bids are held in escrow (an economy account) until the
    # auction ends; an outbid bidder is paid back at once. Events about a
    # sale are published after it has gone through.
    module Market
      def eco = @engine.economy
      def first_room(p) = live_rooms(p).first

      def currency(p, cur = nil)
        (cur || YamiMUD.best_effort("property: currency") { eco.default_currency(first_room(p)) }).to_s
      end

      def money(cur, n) = YamiMUD.best_effort("property: money") { eco.fmt(cur, n.to_i) } || "#{n.to_i} #{cur}"

      # Where money for an owner goes: a character's purse (in hand when in
      # the world), a business's account, else the owner's treasury.
      def payee_of(ref)
        kind, id = ref.to_s.split(":", 2)
        case kind
        when "c" then eco.payee(id)
        when "biz" then eco.businesses.account({ "id" => id })
        else eco.treasury!(eco.treasury_id("owner_#{ref.to_s.gsub(/[^a-zA-Z0-9_]/, '_')}"))
        end
      end

      # Who pays for an owner or tenant: a character (or their purse while
      # offline), a business's account, else the owner's treasury.
      def payer_of(ref)
        kind, id = ref.to_s.split(":", 2)
        case kind
        when "c" then eco.online(id) || eco.wallet_id_for(id)
        else payee_of(ref)
        end
      end

      def can_pay?(holder, cur, amount) = eco.can_pay?(holder, cur, amount)

      # The territory treasury fees and taxes go to ("territory": the
      # innermost governing territory where the property is).
      def destination(p, to)
        to = to.to_s
        return nil if to.empty? || to == "none"

        if to == "territory"
          t = tsys
          return nil unless t.respond_to?(:active?) && t.active? && (r = first_room(p))

          h = t.at(r).reverse.find(&:governing?) or return nil
          return eco.treasury!(eco.treasury_id(h.treasury))
        end
        eco.treasury!(eco.treasury_id(to))
      end

      def fee_for(p, price)
        pct = policy("fee").to_f
        pct.positive? ? (price * pct / 100.0).ceil : 0
      end

      def account(p) = eco.treasury!(eco.treasury_id(p.account_name))
      def balance(p, cur) = YamiMUD.best_effort("property: balance") { eco.ledger.available(account(p), cur) }.to_i
      def escrow = eco.treasury!(eco.treasury_id("property_escrow"))

      # Pays `amount` from `from` to the owners by share (whole amounts;
      # the remainder to the largest share). Inside an economy unit.
      def pay_owners!(p, owners, from, cur, amount, op:, what:)
        return if amount <= 0

        if owners.empty?
          eco.destroy(from: from, cur: cur, amount: amount, sink: "property_#{what}", op: op, meta: { "property" => p.id })
          return
        end
        parts = owners.to_h { |ref, s| [ref, (amount * s / 100.0).floor] }
        rest = amount - parts.values.sum
        parts[owners.max_by { |_, s| s }[0]] += rest
        parts.each_with_index do |(ref, n), i|
          next unless n.positive?

          eco.pay(from: from, to: payee_of(ref), cur: cur, amount: n, type: "payment", fee: false, op: "#{op}:#{i}",
                  meta: { "for" => "property_#{what}", "property" => p.id })
        end
      end

      def agent_here?(c)
        agents = Array(policy("agents"))
        c.room && c.room.actors.any? { |a| a.is_a?(Mobile) && (agents.include?(a.proto_id) || a.flag?("estate_agent")) }
      end

      def check_place!(c, p, where = policy("buy_at"))
        case where.to_s
        when "property"
          ok = c.room && (at(c.room).equal?(p) || exterior(p)&.equal?(c.room) || agent_here?(c))
          raise ValidationError, "Go to #{p.name} (or an estate agent) to buy it." unless ok
        when "agent"
          raise ValidationError, "Buy it through an estate agent." unless agent_here?(c)
        end
      end

      # -- a change of owners ---------------------------------------------------------------------

      # Belongings of characters who lose access (former owners, tenants)
      # stay where they are, held for them: nobody else may take them and
      # they can reclaim them from anywhere ('property reclaim').
      #
      # Every item counts, at any depth: what was put in a chest is held as
      # surely as what was left on the floor.
      def hold_belongings!(p, char_ids, why)
        ids = Array(char_ids).compact.uniq
        return 0 if ids.empty?

        n = 0
        items_in(p).to_a.each do |e|
          who = e["p_dep"] || p.st.dig("furniture", e.id, "by")
          next unless ids.include?(who) && e["p_hold"].nil?

          guard_item!(e)
          unfurnish_item!(p, e) if (p.st["furniture"] || {}).key?(e.id)
          e["p_hold"] = who
          ((@global["held"][who] ||= []) << [p.id, e.id]).uniq!
          n += 1
        end
        if n.positive?
          dirty_global!
          history!(p, "held", why: why, items: n)
        end
        n
      end

      def char_ids_of(refs) = Array(refs).filter_map { |r| r.to_s.start_with?("c:") ? r.to_s.delete_prefix("c:") : nil }

      # Those who left things in a property (or placed its furniture).
      def depositors(p)
        ids = items_in(p).filter_map { |e| e["p_hold"] ? nil : e["p_dep"] }
        ids.concat(furniture(p).values.filter_map { |f| f["by"] })
        ids.uniq
      end

      # Whether a depositor may still take things out (online: as they
      # are; offline: as saved).
      def keeps_belongings?(id, p)
        c = world.find(id.to_s)
        c = character_for(id) unless c.is_a?(Character)
        c ? allowed?(c, p, "withdraw") : false
      end

      # After owners change or a lease ends: what belongs to those who may
      # no longer take it out is held for them.
      def hold_departed!(p, why)
        hold_belongings!(p, depositors(p).reject { |id| keeps_belongings?(id, p) }, why)
      end

      # New owners: the old ones' belongings held for them, new locks.
      #
      # Inside a unit. An auction still running ends (its highest bid paid
      # back) unless this is its sale; a lease offer made by the old owners'
      # side is void (a sublease offer is the tenant's, and stands).
      def change_owners!(p, owners, by:, method:, price: nil, currency: nil, event: :property_transferred)
        before = p.owners.dup
        end_auction!(p, "owners changed", by: by) if p.st["auction"] && method.to_s != "auction"
        p.st.delete("lease_offer") if p.st["lease_offer"] && !p.st["lease_offer"]["sub"]
        p.st["owners"] = owners
        p.st["since"] = now.round
        %w[listing offer auction guests roles groups perms code code_ok].each { |k| p.st.delete(k) }
        p.st["kv"] = p.st["kv"].to_i + 1
        p.st["keys"] = 0
        # (new owners' charges fall due a period from now: nobody pays for before they owned it)
        p.st["charges"] = charge_names(p).to_h { |n| [n, { "due" => (now + (charge_spec(p, n)["every"].to_f * 3600)).round }] } unless owners.empty?
        hold_departed!(p, "owners changed")
        history!(p, event.to_s.delete_prefix("property_"), from: before.keys.join(","), to: owners.keys.join(","), by: actor_ref(by),
                                                           method: method.to_s, price: price, currency: currency)
        dirty!(p)
        [before, owners]
      end

      # -- buying -----------------------------------------------------------------------------------

      def asking(p)
        if (l = p.st["listing"]) then [l["price"].to_i, l["currency"]]
        elsif !p.owned? && p["price"] then [p["price"].to_f.ceil, nil]
        end
      end

      def buy!(c, p, as: nil)
        active!
        raise ValidationError, "#{p.name} is being auctioned ('property bid')." if p.st["auction"]

        if (l = p.st["listing"]) && !seller_authorized?(p, l)
          unit(p) { void_offer!(p, "listing", "whoever listed it may no longer sell #{p.name}") }
          raise ValidationError, "#{p.name} is no longer for sale: whoever listed it may no longer sell it."
        end
        price, cur = asking(p)
        raise ValidationError, "#{p.name} isn't for sale." unless price
        raise ValidationError, "#{p.name} is yours already." if p.owned? && majority?(c, p) && share_of(c, p) >= 99.99

        ref = as ? Territory.controller!(as, "the buyer") : "c:#{c.id}"
        raise ValidationError, "You don't speak for #{owner_name(ref)}." unless acts_for?(c, ref) || ref == "c:#{c.id}"

        check_place!(c, p)
        ev = publish(:before_property_purchase, property: p.id, character: c, buyer: ref, price: price, method: "purchase")
        raise ValidationError, (ev.cancel_reason || "You can't buy #{p.name} now.") if ev.respond_to?(:cancelled?) && ev.cancelled?

        complete_sale!(c, p, ref, price, currency(p, cur), from: payer_of(ref), method: "purchase")
      end

      # Pays and changes the owners in one unit; events after it.
      def complete_sale!(by, p, buyer_ref, price, cur, from:, method:, escrowed: false, fee: nil, op: nil)
        raise ValidationError, "#{p.name} is being auctioned." if p.st["auction"] && method.to_s != "auction"

        fee ||= fee_for(p, price)
        fee_to = destination(p, policy("fee_to"))
        unless escrowed
          raise ValidationError, "#{p.name} costs #{money(cur, price + fee)}#{fee.positive? ? " with fees" : ''}." unless can_pay?(from, cur, price + fee)
        end
        sellers = p.owners.dup
        unit(p) do
          op ||= op_id(p, "sale")
          pay_owners!(p, sellers, escrowed ? escrow : from, cur, price, op: op, what: "sale")
          if fee.positive?
            src = escrowed ? escrow : from
            fee_to ? eco.pay(from: src, to: fee_to, cur: cur, amount: fee, type: "payment", fee: false, op: "#{op}:fee", meta: { "for" => "property_fee" })
                   : eco.destroy(from: src, cur: cur, amount: fee, sink: "property_fee", op: "#{op}:fee")
          end
          change_owners!(p, { buyer_ref => 100.0 }, by: by, method: method, price: price, currency: cur, event: :property_purchased)
          statement!(p, "sale", price, cur, to: buyer_ref, fee: fee)
        end
        publish(:property_purchased, property: p.id, buyer: buyer_ref, sellers: sellers.keys, price: price, currency: cur, fee: fee, by: by, method: method)
        publish(:property_sold, property: p.id, buyer: buyer_ref, sellers: sellers.keys, price: price, currency: cur) unless sellers.empty?
        p
      end

      # -- listings, offers ---------------------------------------------------------------------------

      def list!(c, p, price, cur = nil)
        require!(c, p, "sell")
        raise ValidationError, "Only owners holding #{policy('majority').to_i}% may sell #{p.name}." unless majority?(c, p) || staff?(c)
        raise ValidationError, "#{p.name} is being auctioned." if p.st["auction"]

        price = price.to_i
        raise ValidationError, "A price is a whole amount above nothing." unless price.positive?

        p.st["listing"] = { "price" => price, "currency" => currency(p, cur), "by" => c.id, "bn" => c.name, "staff" => staff?(c) || nil,
                            "since" => now.round }.compact
        history!(p, "listed", by: actor_ref(c), price: price)
        dirty!(p)
        publish(:property_listed, property: p.id, price: price, by: c)
        p.st["listing"]
      end

      def unlist!(c, p)
        require!(c, p, "sell")
        raise ValidationError, "#{p.name} isn't listed." unless p.st.delete("listing")

        history!(p, "unlisted", by: actor_ref(c))
        dirty!(p)
        true
      end

      def offer!(c, p, to, price, cur = nil)
        require!(c, p, "sell")
        raise ValidationError, "Only owners holding #{policy('majority').to_i}% may sell #{p.name}." unless majority?(c, p) || staff?(c)
        raise ValidationError, "#{p.name} is being auctioned." if p.st["auction"]

        to = Territory.controller!(to, "the buyer")
        price = price.to_i
        raise ValidationError, "A price is a whole amount." if price.negative?

        p.st["offer"] = { "to" => to, "price" => price, "currency" => currency(p, cur), "by" => c.id, "bn" => c.name, "staff" => staff?(c) || nil,
                          "until" => (now + (policy("offer_hours").to_f * 3600)).round }
        history!(p, "offered", by: actor_ref(c), to: to, price: price)
        dirty!(p)
        publish(:property_offered, property: p.id, to: to, price: price, by: c)
        p.st["offer"]
      end

      def accept_offer!(c, p)
        active!
        o = p.st["offer"] or raise ValidationError, "Nobody has offered you #{p.name}."
        if o["until"].to_f <= now
          p.st.delete("offer")
          dirty!(p)
          raise ValidationError, "The offer of #{p.name} has run out."
        end
        raise ValidationError, "That offer isn't to you." unless acts_for?(c, o["to"])
        raise ValidationError, "#{p.name} is being auctioned." if p.st["auction"]
        unless seller_authorized?(p, o)
          void_offer!(p, "offer", "whoever made it may no longer sell #{p.name}")
          raise ValidationError, "The offer of #{p.name} is no longer valid: whoever made it may no longer sell it."
        end

        ev = publish(:before_property_purchase, property: p.id, character: c, buyer: o["to"], price: o["price"], method: "offer")
        raise ValidationError, (ev.cancel_reason || "You can't buy #{p.name} now.") if ev.respond_to?(:cancelled?) && ev.cancelled?

        complete_sale!(c, p, o["to"], o["price"].to_i, o["currency"], from: payer_of(o["to"]), method: "offer")
      end

      # A listing, offer or auction a player started stands only while they
      # may still sell (online, or as saved). Staff's, and the property's own
      # (listed by its definition), stand.
      def seller_authorized?(p, rec)
        return true unless rec.is_a?(Hash) && !rec["staff"] && rec["by"].to_s.start_with?("c-")

        still_allowed?(rec["by"], rec["bn"], p, "sell", majority: true)
      end

      # After shares change hands: what was started on authority that is
      # gone is withdrawn (a listing, an offer, a lease offer), or called
      # off with its bid paid back (an auction). Inside a unit.
      def revalidate_sales!(p, why)
        void_offer!(p, "listing", why) if (l = p.st["listing"]) && !seller_authorized?(p, l)
        void_offer!(p, "offer", why) if (o = p.st["offer"]) && !seller_authorized?(p, o)
        if (lo = p.st["lease_offer"]) && (r = lease_offer_refusal(p, lo))
          void_offer!(p, "lease_offer", r)
        end
        end_auction!(p, why) if (a = p.st["auction"]) && !seller_authorized?(p, a)
      end

      # After a share change: those who own no share any more lose what
      # came with it (their keys, as no key says whose it is: new locks;
      # the code; their own roles, groups and invitations), and what they
      # left there is held for whoever may no longer take it out.
      def reconcile_shares!(p, departed, by:)
        gone = char_ids_of(departed)
        unless departed.empty?
          p.st["kv"] = p.st["kv"].to_i + 1
          p.st["keys"] = 0
          %w[code code_ok].each { |k| p.st.delete(k) }
          gone.each do |id|
            (p.st["roles"] || {}).delete(id)
            (p.st["guests"] || {}).delete(id)
            (p.st["groups"] || {}).each_value { |g| Array(g["members"]).delete(id) }
          end
          history!(p, "rekeyed", by: actor_ref(by), why: "#{departed.join(', ')} no longer own a share")
        end
        revalidate_sales!(p, "shares changed hands")
        hold_departed!(p, "shares changed")
      end

      def void_offer!(p, key, why)
        return unless p.st.delete(key)

        history!(p, "#{key}_void", why: why)
        dirty!(p)
      end

      # -- auctions ---------------------------------------------------------------------------------------

      # The operation ids of an auction's money: the same however often a
      # settlement or refund is tried (after a failure, a restart).
      def auction_op(p, a) = "property:#{p.id}:auction:#{a['id'] || a['ends']}:#{a['n'].to_i}"

      # Ends an auction early, legitimately (its owners changed, staff, the
      # property removed): the highest bid goes back to its bidder from
      # escrow. Inside a unit.
      def end_auction!(p, why, by: nil)
        a = p.st["auction"] or return nil
        b = a["bid"]
        if b
          eco.pay(from: escrow, to: payee_of(b["ref"]), cur: a["currency"], amount: b["amount"].to_i, type: "payment", fee: false,
                  op: "#{auction_op(p, a)}:refund", meta: { "for" => "property_bid_refund", "property" => p.id })
        end
        p.st.delete("auction")
        history!(p, "auction_ended", by: actor_ref(by), why: why, refunded: b && b["amount"].to_i, to: b && b["ref"])
        dirty!(p)
        publish(:property_auction_ended, property: p.id, sold: false, why: why, refunded: b && b["amount"].to_i, bidder: b && b["ref"])
        b
      end

      def auction!(c, p, min, hours: nil, cur: nil)
        require!(c, p, "sell")
        raise ValidationError, "Only owners holding #{policy('majority').to_i}% may sell #{p.name}." unless majority?(c, p) || staff?(c)
        raise ValidationError, "#{p.name} is already being auctioned." if p.st["auction"]

        min = min.to_i
        raise ValidationError, "A starting price is a whole amount above nothing." unless min.positive?

        hrs = (hours || policy("auction_hours")).to_f
        p.st.delete("listing")
        p.st.delete("offer") # (one way of selling at a time)
        p.st["auction"] = { "id" => op_id(p, "auction").split(":")[3], "min" => min, "currency" => currency(p, cur), "by" => c.id, "bn" => c.name,
                            "staff" => staff?(c) || nil, "ends" => (now + (hrs * 3600)).round, "n" => 0 }
        history!(p, "auction", by: actor_ref(c), min: min, hours: hrs.round(2))
        dirty!(p)
        publish(:property_auction_started, property: p.id, min: min, ends: p.st["auction"]["ends"], by: c)
        p.st["auction"]
      end

      # A bid is paid into escrow; the bid it beats is paid back.
      def bid!(c, p, amount, as: nil)
        a = p.st["auction"] or raise ValidationError, "#{p.name} isn't being auctioned."
        raise ValidationError, "The auction of #{p.name} is over." if a["ends"].to_f <= now
        unless seller_authorized?(p, a)
          unit(p) { end_auction!(p, "whoever started it may no longer sell #{p.name}") }
          raise ValidationError, "The auction of #{p.name} has been called off: whoever started it may no longer sell it."
        end

        ref = as ? Territory.controller!(as, "the bidder") : "c:#{c.id}"
        raise ValidationError, "You don't speak for #{owner_name(ref)}." unless acts_for?(c, ref)
        raise ValidationError, "You can't bid on your own property." if p.owners.key?(ref)

        amount = amount.to_i
        least = a["bid"] ? a["bid"]["amount"].to_i + 1 : a["min"].to_i
        raise ValidationError, "The least you can bid is #{money(a['currency'], least)}." if amount < least

        cur = a["currency"]
        from = payer_of(ref)
        raise ValidationError, "You don't have #{money(cur, amount)}." unless can_pay?(from, cur, amount)

        prev = a["bid"]
        unit(p) do
          a["n"] = a["n"].to_i + 1
          op = op_id(p, "bid")
          eco.pay(from: from, to: escrow, cur: cur, amount: amount, type: "payment", fee: false, op: op, meta: { "for" => "property_bid", "property" => p.id })
          if prev
            eco.pay(from: escrow, to: payee_of(prev["ref"]), cur: cur, amount: prev["amount"].to_i, type: "payment", fee: false,
                    op: "#{op}:refund", meta: { "for" => "property_bid_refund", "property" => p.id })
          end
          a["bid"] = { "ref" => ref, "by" => c.id, "amount" => amount, "t" => now.round }
          history!(p, "bid", by: actor_ref(c), to: ref, amount: amount)
          dirty!(p)
        end
        publish(:property_bid, property: p.id, bidder: ref, amount: amount, by: c)
        a["bid"]
      end

      # An auction whose time is up: sold to the highest bid (paid from
      # escrow), or over with none. The sale is one unit with operation ids
      # of its own: if it fails, nothing is paid, nobody's owners change and
      # the auction stays, to be settled by a later sweep.
      def settle_auction!(p, at = now)
        a = p.st["auction"] or return
        return if a["ends"].to_f > at

        unless seller_authorized?(p, a)
          return unit(p) { end_auction!(p, "whoever started it may no longer sell #{p.name}") } && nil
        end
        if (b = a["bid"])
          fee = fee_for(p, b["amount"].to_i)
          price = b["amount"].to_i - fee # (the fee comes out of the winning bid)
          begin
            complete_sale!(b["ref"], p, b["ref"], price, a["currency"], from: escrow, method: "auction", escrowed: true, fee: fee,
                                                                        op: "#{auction_op(p, a)}:settle")
          rescue StandardError => e
            if (still = p.st["auction"]) && still["failed"] != e.message
              still["failed"] = e.message
              history!(p, "auction_unsettled", why: e.message)
              dirty!(p)
            end
            Log.warn("property: auction of #{p.id} not settled: #{e.message}")
          end
        else
          p.st.delete("auction")
          history!(p, "auction_ended", why: "no bids")
          dirty!(p)
          publish(:property_auction_ended, property: p.id, sold: false)
        end
      end

      def cancel_auction!(c, p)
        require!(c, p, "sell")
        a = p.st["auction"] or raise ValidationError, "#{p.name} isn't being auctioned."
        raise ValidationError, "There are bids on #{p.name}: the auction must run its course." if a["bid"] && !staff?(c)
        return unit(p) { end_auction!(p, "cancelled", by: c) } && true if a["bid"]

        p.st.delete("auction")
        history!(p, "auction_cancelled", by: actor_ref(c))
        dirty!(p)
        true
      end

      # -- gifts, grants, shares --------------------------------------------------------------------------

      # c gives their share (or `share` percent of it) to another owner.
      def transfer!(c, p, to, share: nil)
        active!
        to = Territory.controller!(to, "the new owner")
        mine = p.owners.select { |ref, _| acts_for?(c, ref) }
        raise ValidationError, "You own no share of #{p.name}." if mine.empty?

        have = mine.values.sum
        give = share ? share.to_f : have
        raise ValidationError, "You can give from 0 to #{have.round(2)}%." if give <= 0 || give > have + 1e-6

        raise ValidationError, "#{p.name} is being auctioned: shares can't change hands until it ends." if p.st["auction"]

        ev = publish(:before_property_purchase, property: p.id, character: c, buyer: to, price: 0, method: "transfer")
        raise ValidationError, (ev.cancel_reason || "You can't transfer #{p.name} now.") if ev.respond_to?(:cancelled?) && ev.cancelled?

        owners = p.owners.dup
        left = give
        mine.each_key do |ref|
          take = [owners[ref], left].min
          owners[ref] -= take
          left -= take
          owners.delete(ref) if owners[ref] <= 1e-6
          break if left <= 1e-6
        end
        owners[to] = owners[to].to_f + give
        unit(p) do
          if owners.keys == [to]
            change_owners!(p, { to => 100.0 }, by: c, method: "transfer")
          else
            departed = p.owners.keys - owners.keys
            p.st["owners"] = owners.transform_values { |s| s.round(6) }
            history!(p, "share", by: actor_ref(c), to: to, share: give.round(4))
            reconcile_shares!(p, departed, by: c)
            dirty!(p)
          end
        end
        publish(:property_transferred, property: p.id, from: mine.keys, to: to, share: give, by: c)
        p
      end

      # Ownership given by the game (inheritance, quests, staff): no price.
      def grant!(by, p, owners, why: nil)
        active!
        owners = Property.owners!(owners.is_a?(Hash) ? owners : Array(owners))
        before = p.owners.keys
        unit(p) do
          change_owners!(p, owners, by: by, method: "grant")
          history!(p, "granted", by: actor_ref(by), why: why&.to_s&.slice(0, 200)) if why
        end
        publish(:property_transferred, property: p.id, from: before, to: owners.keys, share: 100.0, by: by, method: "grant")
        p
      end

      def release!(by, p, why: nil)
        before = p.owners.keys
        unit(p) do
          change_owners!(p, {}, by: by, method: "release")
          history!(p, "released", by: actor_ref(by), why: why) if why
        end
        publish(:property_transferred, property: p.id, from: before, to: [], share: 100.0, by: by, method: "release")
        p
      end

      # Characters take back what is held for them, from anywhere.
      def reclaim!(c)
        list = @global["held"][c.id] or raise ValidationError, "Nothing of yours is held anywhere."
        got = []
        list.each do |pid, iid|
          item = world.find(iid)
          next unless item.is_a?(Item) && item["p_hold"] == c.id && item.world

          # (what someone else's is, inside it, stays where it was, still held)
          spot = item.location
          spot = spot.location while spot.is_a?(Item)
          each_item(item).to_a.drop(1).each do |i|
            world.transfer(i, spot, reason: :held_apart) if i["p_hold"] && i["p_hold"] != c.id && spot.is_a?(Room)
          end
          each_item(item) { |i| i["p_hold"] = nil if i["p_hold"] == c.id }
          each_item(item) { |i| i["p_dep"] = nil }
          world.transfer(item, c, actor: c, reason: :reclaim)
          got << item
          (p = estate(pid)) && history!(p, "reclaimed", by: actor_ref(c), item: item.name)
        end
        @global["held"].delete(c.id)
        dirty_global!
        publish(:property_belongings_reclaimed, character: c, items: got)
        got
      end
    end
  end
end
