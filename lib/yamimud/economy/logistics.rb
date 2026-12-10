# frozen_string_literal: true

module YamiMUD
  module Economy
    # Warehouses, freight and trade routes (engine.economy.logistics).
    #
    # Warehouses ("warehouse": rooms, fee per unit per day, capacity per
    # owner): goods stored there are in the vault (ref "wh:<warehouse>:<owner>",
    # a character or a business "bz-<id>"), safe from everyone; the fee is
    # charged when they are taken out.
    #
    # Freight: a shipper posts a shipment (goods from their hands or their
    # warehouse space, a destination room, a fee, a deadline, a deposit the
    # carrier must put down, optionally insurance on a declared value). The
    # goods wait in escrow at the origin. A carrier (a player, for themselves
    # or a transport business) accepts it, loads it at the origin (into
    # their hands, or into a vehicle's hold: cargo capacity and vehicle
    # access apply) and travels by any means the world has: on foot, a
    # wagon, a truck, a ship, a spacecraft. In transit the goods are bound
    # to the carrier (they can't be sold, listed or given away). Delivering
    # at the destination puts the goods in the consignee's warehouse space
    # there, or in their collection at that room; the carrier is paid and
    # gets the deposit back.
    #
    # Consequences (economy_policy logistics:): late (on_late: "forfeit",
    # the deposit to the shipper, or "refund"), lost (goods destroyed or
    # not with the carrier at the deadline: on_lost; insurance pays the
    # shipper the declared value of what is missing, from the insurer's
    # account, or as new money with insure_from_nothing). Goods still with
    # the carrier go back to the shipper. Insurance costs "insurance"
    # percent of the declared value, paid when posting, to the insurer.
    #
    # Trade routes: NPC caravans between two shops with limited stock.
    # Every "every" seconds a caravan buys up to "capacity" units of the
    # route's goods (keeping "keep" in stock) from the first shop, paid by
    # the second at the first's price (plus "margin" percent to the first),
    # less the trip "cost"; it arrives "travel" seconds later and stocks
    # the second shop (up to its max_stock). "risk" percent of trips are
    # lost on the way. Caravans move goods (and prices) between regions
    # with nobody about.
    #
    # Only active shipments and due caravans are looked at, on a timer
    # (logistics tick): never every account, item or listing.
    class Logistics
      FILE = "economy/logistics.json"

      attr_reader :shipments, :caravans

      def initialize(system)
        @s = system
        @shipments = {}
        @caravans = {} # route id => { "next" => t, "trips" => [ { "id", "goods" => {proto => n}, "arrives" } ] }
        @history = []
        @seq = 0
        @loaded = false
      end

      def world = @s.world
      def ledger = @s.ledger
      def vault = @s.vault
      def settings = @s.policy("logistics") || DEFAULT_POLICY["logistics"]
      def now = @s.wall_now

      def load!
        return if @loaded

        doc = world.pending_document(FILE)
        doc = nil if doc == :deleted
        doc ||= @s.engine.store.read_json(FILE) || {}
        @shipments = (doc["shipments"] || {}).select { |_, v| v.is_a?(Hash) }
        @caravans = (doc["caravans"] || {}).select { |_, v| v.is_a?(Hash) }
        @history = Array(doc["history"])
        @seq = doc["seq"].to_i
        @loaded = true
      end

      def save! = world.queue_write(FILE, -> { { "format" => 1, "seq" => @seq, "shipments" => @shipments, "caravans" => @caravans, "history" => @history } })

      def start
        load!
        tick = settings["tick"].to_i.clamp(5, 3600)
        @s.engine.scheduler.every(tick, owner: :economy, name: "logistics") { YamiMUD.best_effort("logistics: tick") { tick! } }
      end

      def live?(ref)
        r = ref.to_s
        return true if r.start_with?("wh:")

        sid = r.sub(/-d\z/, "")
        %w[posted accepted transit].include?(@shipments[sid]&.[]("state"))
      end

      def tick!
        load!
        sweep!
        caravans!
      end

      # -- warehouses ---------------------------------------------------------------------------------

      def warehouses_here(actor) = @s.defs.all(:warehouse).values.select { |w| Array(w["rooms"]).include?(actor.room&.id) }

      def warehouse_here!(actor)
        w = warehouses_here(actor).first or raise ValidationError, "There is no warehouse here."
        if (req = Array(w["requires"])).any? && (why = @s.unmet_requirement(actor, req))
          raise ValidationError, "#{w.name} won't serve you (#{why})."
        end

        w
      end

      def warehouse_of_room(room_id) = @s.defs.all(:warehouse).values.find { |w| Array(w["rooms"]).include?(room_id) }

      def space_ref(w, owner_id) = "wh:#{w.id}:#{owner_id}"

      # The holder a warehouse space belongs to: the actor, or a business they may stock for.
      def owner_id(actor, business = nil)
        return actor.id unless business

        b = @s.businesses.find(business) or raise ValidationError, "There is no business called #{business}."
        @s.businesses.can!(b, actor, "stock")
        "bz-#{b['id']}"
      end

      def stored(w, owner) = vault.items(space_ref(w, owner))

      def store(actor, w, item, qty: nil, business: nil)
        owner = owner_id(actor, business)
        raise ValidationError, "You aren't carrying #{item.name}." unless item.location.equal?(actor)

        q = Gear::ItemData.qty(item)
        qty = (qty || q).to_i
        raise ValidationError, "You have only #{q} of #{item.name}." if qty < 1 || qty > q

        units = stored(w, owner).sum { |i| Gear::ItemData.qty(i) }
        cap = (w["capacity"] || 1000).to_i
        raise ValidationError, "Your space at #{w.name} holds #{cap}; #{units} are there." if units + qty > cap

        part = qty < q ? @s.gear.split_stack(item, qty) : item
        vault.put(part, ref: space_ref(w, owner), owner: owner, note: "stored")
        part
      end

      # What taking `units` out costs, by how long they were stored (a day at least).
      def storage_fee(w, item, units)
        fee = w["fee"].to_i
        return 0 unless fee.positive?

        days = [((now - vault.records.dig(item.id, "at").to_i) / 86_400.0).ceil, 1].max
        fee * units * days
      end

      def take(actor, w, item, qty: nil, business: nil)
        owner = owner_id(actor, business)
        raise ValidationError, "That isn't in your space here." unless vault.ref_of(item) == space_ref(w, owner)

        q = Gear::ItemData.qty(item)
        qty = (qty || q).to_i.clamp(1, q)
        cur = w["currency"] || @s.default_currency(actor.room)
        fee = storage_fee(w, item, qty)
        raise ValidationError, "Storage costs #{@s.fmt(cur, fee)}; you have #{@s.fmt(cur, @s.carried(actor, cur))}." if @s.carried(actor, cur) < fee

        got = nil
        @s.atomic do
          if fee.positive?
            to = w["treasury"] && @s.treasury!(@s.treasury_id(w["treasury"]))
            @s.charge(actor, cur, fee, to: to, sink: "warehouse_fee", meta: { "warehouse" => w.id })
          end
          piece = qty < q ? vault.split(item, qty) : item
          got = piece.equal?(item) ? vault.release(item, actor) : (world.transfer(piece, actor, reason: :admin) && piece)
        end
        [got, fee]
      end

      # -- shipments ---------------------------------------------------------------------------------

      def shipment!(id)
        @shipments[id.to_s] or raise ValidationError, "There is no shipment #{id}."
      end

      def next_id = "sh#{(@seq += 1).to_s(36)}"
      def fee_acct(sh) = "e:sh:#{sh['id']}:fee"
      def dep_acct(sh) = "e:sh:#{sh['id']}:dep"

      def escrow!(id, owner)
        ledger.open(id, kind: "escrow", owner: owner, name: "shipment #{id.split(':')[2]}") unless ledger.exist?(id)
        id
      end

      # goods: [[item, qty]] from the shipper's hands (or their warehouse space here).
      def post(actor, goods:, dest:, fee:, cur: nil, deposit: 0, hours: 24, insure: 0, consignee: nil)
        raise ValidationError, "Ship something." if goods.empty?
        raise ValidationError, "At most #{settings['max_items']} lots in one shipment." if goods.size > settings["max_items"].to_i
        raise ValidationError, "Ship it somewhere else." if dest.id == actor.room&.id
        raise ValidationError, "Shipments take 1 to #{settings['max_hours']} hours." unless hours.to_f.between?(0.01, settings["max_hours"].to_f)

        cur = (cur || @s.default_currency(actor.room)).to_s
        fee = @s.formula(:freight, fee.to_i, actor, dest.id).to_i
        raise ValidationError, "Offer the carrier a fee." unless fee.positive?

        insure = insure.to_i
        premium = insure.positive? ? Economy.percent_of(insure, Economy.rational(settings["insurance"].to_s, "insurance", max: 100)) : 0
        id = next_id
        sh = { "id" => id, "shipper" => actor.id, "shipper_name" => actor.name, "consignee" => (consignee || actor).id,
               "consignee_name" => (consignee || actor).name, "origin" => actor.room.id, "dest" => dest.id, "dest_name" => dest.name,
               "fee" => fee, "deposit" => deposit.to_i, "cur" => cur, "hours" => hours.to_f, "insured" => insure, "premium" => premium,
               "state" => "posted", "created" => now.round, "goods" => [], "manifest" => [] }
        wh = warehouse_of_room(actor.room.id)
        @s.atomic do
          goods.each do |item, qty|
            from_space = wh && vault.ref_of(item) == space_ref(wh, actor.id)
            raise ValidationError, "You don't have #{item.name}." unless item.location.equal?(actor) || from_space

            if @s.gear.enabled? && @s.gear.gear?(item)
              raise ValidationError, "#{item.name} is bound; it can't be shipped." if Gear::ItemData.bound(item)
              if @s.gear.view(item).no_trade && sh["consignee"] != actor.id
                raise ValidationError, "#{item.name} cannot be traded; ship it only to yourself."
              end
            end
            q = Gear::ItemData.qty(item)
            n = (qty || q).to_i.clamp(1, q)
            part = if from_space
                     p = n < q ? vault.split(item, n) : item
                     vault.refile(p, id, owner: actor.id) if p.equal?(item)
                     vault.put_spawned(p, ref: id, owner: actor.id) unless p.equal?(item)
                     p
                   else
                     vault.put(n < q ? @s.gear.split_stack(item, n) : item, ref: id, owner: actor.id)
                   end
            sh["goods"] << part.id
            sh["manifest"] << [part.proto_id, part.name, Gear::ItemData.qty(part)]
          end
          @s.pay(from: actor, to: escrow!(fee_acct(sh), actor.id), cur: cur, amount: fee, type: "escrow", by: actor, fee: false, meta: { "shipment" => id })
          if premium.positive?
            to = settings["insurer"] ? @s.treasury!(@s.treasury_id(settings["insurer"])) : nil
            @s.charge(actor, cur, premium, to: to, sink: "insurance", meta: { "shipment" => id })
          end
          @shipments[id] = sh
        end
        save!
        published(:posted, sh)
        sh
      end

      def board(actor) = @shipments.values.select { |sh| sh["state"] == "posted" && sh["shipper"] != actor.id }

      def accept(actor, id, business: nil)
        sh = shipment!(id)
        raise ValidationError, "That shipment isn't waiting for a carrier." unless sh["state"] == "posted"
        raise ValidationError, "You can't carry your own shipment." if sh["shipper"] == actor.id

        if business
          b = @s.businesses.find(business) or raise ValidationError, "There is no business called #{business}."
          @s.businesses.can!(b, actor, "sell")
          sh["business"] = b["id"]
        end
        cur = sh["cur"]
        raise ValidationError, "It needs a #{@s.fmt(cur, sh['deposit'])} deposit." if @s.carried(actor, cur) < sh["deposit"]

        @s.atomic do
          @s.guard(sh) { |r| @shipments[r["id"]] = r }
          @s.pay(from: actor, to: escrow!(dep_acct(sh), actor.id), cur: cur, amount: sh["deposit"], type: "escrow", by: actor, fee: false, meta: { "shipment" => id }) if sh["deposit"].positive?
          sh["carrier"] = actor.id
          sh["carrier_name"] = actor.name
          sh["state"] = "accepted"
          sh["due"] = (now + (sh["hours"] * 3600)).round
        end
        save!
        tell(sh["shipper"], "#{actor.name} will carry your shipment #{id} to #{sh['dest_name']}.")
        published(:accepted, sh)
        sh
      end

      def goods(sh) = sh["goods"].filter_map { |gid| world.find(gid) }

      # The carrier takes the goods at the origin (into a vehicle's hold, if named).
      def load(actor, id, vehicle: nil)
        sh = shipment!(id)
        # (a load cut short leaves the rest in escrow: loading again takes it)
        unless sh["carrier"] == actor.id && (sh["state"] == "accepted" || (sh["state"] == "transit" && goods(sh).any? { |i| vault.held?(i) }))
          raise ValidationError, "That isn't your shipment to load."
        end
        raise ValidationError, "The goods are at #{world.room(sh['origin'])&.name}." unless actor.room&.id == sh["origin"]

        vs = @s.engine.vehicles
        if vehicle
          vs.check_access!(actor, vehicle, "cargo")
          raise ValidationError, "#{vehicle.name} isn't here." unless vehicle.room.equal?(actor.room)
        end
        list = goods(sh).select { |i| vault.held?(i) }
        loaded = []
        list.each do |i|
          # bound before it moves, so it never joins the carrier's own stack (or another lot)
          Gear::ItemData.change(i) { |g| g["own"] = { "mode" => "character", "id" => actor.name, "lent" => sh["id"], "lot" => i.id } }
          vault.release(i, actor)
          loaded << i
          vs.cargo_put(actor, vehicle, i) if vehicle
        rescue ValidationError => e
          raise ValidationError, "#{e.message} (#{loaded.size} of #{list.size} loaded; the rest you carry)"
        ensure
          sh["state"] = "transit" unless loaded.empty?
        end
        sh["vehicle"] = vehicle.id if vehicle
        sh["loaded"] = now.round
        save!
        published(:loaded, sh)
        sh
      end

      # Where the goods are, for tracking: [where, holder].
      def whereabouts(sh)
        g = goods(sh)
        return ["destroyed", nil] if g.empty? && !sh["goods"].empty?

        i = g.first
        loc = i.location
        holder = loc
        holder = holder.location while holder && !holder.is_a?(Room) && !holder.is_a?(Actor) && !holder.is_a?(Vehicle)
        room = holder.is_a?(Room) ? holder : holder&.room
        what = case holder
               when Vehicle then "aboard #{holder.name}"
               when Actor then "with #{holder.name}"
               when Room then holder.flag?("vault") ? "in escrow" : "lying"
               else "unknown"
               end
        ["#{what}#{" at #{room.name}" if room && !room.flag?('vault')}", holder]
      end

      # Goods with the carrier: in hand, or in a vehicle at the carrier's location.
      def with_carrier?(i, actor)
        loc = i.location
        loc.equal?(actor) || (loc.is_a?(Vehicle) && loc.room.equal?(actor.room))
      end

      def unlend(i) = Gear::ItemData.change(i) { |g| g.delete("own") if g.dig("own", "lent") }

      def deliver(actor, id)
        sh = shipment!(id)
        raise ValidationError, "That isn't your shipment." unless sh["carrier"] == actor.id && sh["state"] == "transit"
        raise ValidationError, "It goes to #{sh['dest_name']}." unless actor.room&.id == sh["dest"]

        list = goods(sh)
        missing = sh["goods"].size - list.size
        away = list.reject { |i| with_carrier?(i, actor) }
        raise ValidationError, "#{missing} lot(s) of the shipment are gone." if missing.positive?
        raise ValidationError, "You don't have all of it here: #{away.map(&:name).join(', ')}." unless away.empty?

        @s.settle_once(sh, "deliver") do
          @s.guard(sh) { |r| @shipments[r["id"]] = r }
          wh = warehouse_of_room(sh["dest"])
          list.each do |i|
            unlend(i)
            if wh
              vault.put(i, ref: space_ref(wh, sh["consignee"]), owner: sh["consignee"], note: "delivered")
            else
              vault.put(i, ref: "#{sh['id']}-d", owner: sh["consignee"])
              vault.deliver("dest:#{sh['dest']}", sh["consignee"], items: [i], note: "Shipment #{sh['id']}")
            end
          end
          firm = sh["business"] && @s.businesses.get(sh["business"])
          payee = firm ? @s.businesses.account(firm) : actor
          @s.pay(from: fee_acct(sh), to: payee, cur: sh["cur"], amount: sh["fee"], type: "freight", fee: false, meta: { "shipment" => sh["id"] })
          dep = ledger.exist?(dep_acct(sh)) ? ledger.balance(dep_acct(sh), sh["cur"]) : 0
          @s.pay(from: dep_acct(sh), to: actor, cur: sh["cur"], amount: dep, type: "refund", fee: false, meta: { "shipment" => sh["id"] }) if dep.positive?
          finish(sh, "delivered")
        end
        save!
        tell(sh["consignee"], "Shipment #{sh['id']} has arrived at #{sh['dest_name']}.")
        tell(sh["shipper"], "Shipment #{sh['id']} was delivered.") if sh["shipper"] != sh["consignee"]
        published(:delivered, sh)
        sh
      end

      # The shipper withdraws (before loading), or the carrier abandons it.
      def cancel(actor, id)
        sh = shipment!(id)
        raise ValidationError, "That shipment is over." unless %w[posted accepted transit].include?(sh["state"])

        if sh["shipper"] == actor.id
          raise ValidationError, "It is on its way; only the carrier can give it up." if sh["state"] == "transit"

          @s.atomic do
            @s.guard(sh) { |r| @shipments[r["id"]] = r }
            return_goods(sh)
            refund(sh, fee_acct(sh), sh["shipper"])
            refund(sh, dep_acct(sh), sh["carrier"]) if sh["carrier"]
            finish(sh, "cancelled")
          end
        elsif sh["carrier"] == actor.id
          @s.atomic { @s.guard(sh) { |r| @shipments[r["id"]] = r }; fail!(sh, "abandoned") }
        else
          raise ValidationError, "That isn't your shipment."
        end
        save!
        published(:cancelled, sh)
        sh
      end

      def refund(sh, acct, to_id)
        return unless to_id && ledger.exist?(acct)

        n = ledger.balance(acct, sh["cur"])
        vault.deliver("dest:#{sh['origin']}", to_id, money: [[acct, sh["cur"], n, { "shipment" => sh["id"] }]], auto: true, note: "Money from shipment #{sh['id']}") if n.positive?
      end

      # Goods still around go back to the shipper (collected at the origin).
      def return_goods(sh, list = goods(sh))
        list.each do |i|
          unlend(i)
          if vault.held?(i)
            vault.refile(i, "#{sh['id']}-d")
          else
            vault.put(i, ref: "#{sh['id']}-d", owner: sh["shipper"])
          end
          vault.deliver("dest:#{sh['origin']}", sh["shipper"], items: [i], note: "Your goods from shipment #{sh['id']}")
        end
      end

      # A broken shipment: late, abandoned, or with goods lost.
      def fail!(sh, why) = @s.settle_once(sh, "fail") { fail_now!(sh, why) }

      def fail_now!(sh, why)
        total = sh["goods"].size
        carrier = sh["carrier"] && @s.online(sh["carrier"])
        # recover_goods: goods are brought back from wherever they are;
        # otherwise what isn't with the carrier (stolen, dropped) is lost.
        keep = goods(sh).select { |i| settings["recover_goods"] != false || vault.held?(i) || (carrier && with_carrier?(i, carrier)) }
        lost = total - keep.size
        return_goods(sh, keep)
        refund(sh, fee_acct(sh), sh["shipper"])
        if ledger.exist?(dep_acct(sh))
          to = settings[why == "late" ? "on_late" : "on_lost"] == "refund" ? sh["carrier"] : sh["shipper"]
          refund(sh, dep_acct(sh), to)
        end
        if lost.positive? && sh["insured"].to_i.positive?
          pay_out = sh["insured"] * lost / total
          from = settings["insurer"] ? @s.treasury!(@s.treasury_id(settings["insurer"])) : nil
          if from && ledger.available(from, sh["cur"]) >= pay_out
            vault.deliver("dest:#{sh['origin']}", sh["shipper"], money: [[from, sh["cur"], pay_out, { "shipment" => sh["id"], "insurance" => true }]], auto: true, note: "Insurance for shipment #{sh['id']}")
          elsif settings["insure_from_nothing"]
            @s.issue(to: @s.vault.collection_account("dest:#{sh['origin']}", sh["shipper"]), cur: sh["cur"], amount: pay_out, source: "insurance",
                     meta: { "shipment" => sh["id"] })
          elsif from && (have = ledger.available(from, sh["cur"])).positive?
            vault.deliver("dest:#{sh['origin']}", sh["shipper"], money: [[from, sh["cur"], have, { "shipment" => sh["id"], "insurance" => true, "partial" => true }]], auto: true, note: "Part of the insurance for shipment #{sh['id']}")
          end
          sh["paid_out"] = pay_out
        end
        sh["lost"] = lost
        finish(sh, lost.positive? ? "lost" : "failed")
        sh["why"] = why
        tell(sh["shipper"], "Shipment #{sh['id']} #{lost.positive? ? "was lost (#{lost} of #{total} lots)" : 'failed'}: #{why}.")
        tell(sh["carrier"], "Shipment #{sh['id']} failed: #{why}.") if sh["carrier"]
        published(:failed, sh, why: why, lost: lost)
      end

      def finish(sh, state)
        sh["state"] = state
        sh["ended"] = now.round
        [fee_acct(sh), dep_acct(sh)].each { |a| ledger.close(a) if ledger.exist?(a) && ledger.balances(a).values.all?(&:zero?) }
        h = sh.slice("id", "shipper_name", "carrier_name", "dest_name", "state", "fee", "cur", "ended", "lost")
        @history << h
        @s.on_rollback { @history.delete_if { |x| x.equal?(h) } }
        @history.shift while @history.size > settings["history"].to_i
      end

      # Active shipments only: overdue ones fail, ones whose goods are all
      # destroyed are lost at once.
      def sweep!
        t = now
        changed = false
        @shipments.each_value do |sh|
          next unless %w[accepted transit].include?(sh["state"])

          if goods(sh).empty?
            @s.atomic { @s.guard(sh) { |r| @shipments[r["id"]] = r }; fail!(sh, "the goods were destroyed") }
            changed = true
          elsif t >= sh["due"].to_i
            @s.atomic { @s.guard(sh) { |r| @shipments[r["id"]] = r }; fail!(sh, "late") }
            changed = true
          end
        end
        changed = true if prune_finished(@shipments, %w[delivered failed lost cancelled], t - (7 * 86_400))
        save! if changed
      end

      # Finished records are kept a while for the record: until `before`,
      # and never more than FINISHED_KEPT of them (the oldest go first).
      FINISHED_KEPT = 2_000

      def prune_finished(h, states, before)
        n = h.size
        h.delete_if { |_, r| states.include?(r["state"]) && r["ended"].to_i < before }
        done = h.select { |_, r| states.include?(r["state"]) }
        done.sort_by { |_, r| r["ended"].to_i }.first(done.size - FINISHED_KEPT).each { |id, _| h.delete(id) } if done.size > FINISHED_KEPT
        h.size != n
      end

      # -- trade routes -------------------------------------------------------------------------------

      def caravans!
        gp = @s.engine.gameplay or return
        t = now
        changed = false
        @s.defs.all(:route).each_value do |r|
          c = (@caravans[r.id] ||= { "next" => t.round, "trips" => [] })
          c["trips"].dup.each do |trip|
            next if trip["arrives"].to_i > t

            arrive(r, trip, gp)
            c["trips"].delete(trip)
            changed = true
          end
          next if t < c["next"].to_i

          c["next"] = (t + r["every"].to_i.clamp(60, 86_400 * 30)).round
          trip = depart(r, gp)
          c["trips"] << trip if trip
          changed = true
        end
        @caravans.delete_if { |id, _| !@s.defs.route(id) }
        save! if changed
      end

      # A caravan sets out: planned first (what fits, what the destination
      # can afford with the trip's cost and tolls), then paid and loaded in
      # one unit, or not at all. Each unit's landed cost (its price, the
      # margin, and its share of the trip's cost and tolls) travels with it.
      def depart(r, gp)
        from = gp.index.get("shop", r["from"]) or return nil
        to = gp.index.get("shop", r["to"]) or return nil
        ge = gp.economy
        return nil unless ge.limited?(from) && ge.limited?(to)

        cap = (r["capacity"] || 20).to_i
        keep = r["keep"].to_i
        margin = r["margin"] ? Economy.rational(r["margin"], "margin", max: 1000) : Rational(0)
        from_room = gp.commerce.home_room(from)
        to_room = gp.commerce.home_room(to)
        cur = @s.shop_currency(to, to_room)
        payer = @s.merchant_account(to)
        seller = @s.merchant_account(from)
        cost = r["cost"].to_i
        tolls = @s.tolls.on? ? @s.tolls.route_tolls(r) : []
        toll_cost = tolls.sum { |t| t["amount"].to_i } # (in the destination's currency)
        budget = payer ? ledger.available(payer, cur) - cost - toll_cost : nil
        return nil if budget && budget.negative?

        plan = {}
        Array(r["goods"]).each do |proto|
          p = world.prototype(proto) or next
          room_for = ge.max_stock(to, proto) - ge.stock(to, proto).to_i - plan.values.sum { |n, _| n }
          n = [cap - plan.values.sum { |q, _| q }, ge.stock(from, proto).to_i - keep, room_for].min
          next unless n.positive?

          unit = (Rational(@s.unit_price(from, from_room, nil, proto: p, side: :buy).first) * (100 + margin) / 100).ceil
          if budget
            n = [n, unit.positive? ? budget / unit : n].min
            next unless n.positive?

            budget -= unit * n
          end
          plan[proto] = [n, unit]
        end
        return nil if plan.empty?

        units = plan.values.sum { |n, _| n }
        id = "cv#{(@seq += 1).to_s(36)}"
        @s.atomic do
          if cost.positive? && payer
            @s.destroy(from: payer, cur: cur, amount: cost, sink: "transport", meta: { "route" => r.id, "trip" => id })
          end
          tolls.each do |t|
            next unless payer

            tre = t["treasury"] && @s.treasury!(@s.treasury_id(t["treasury"]))
            tre ? @s.pay(from: payer, to: tre, cur: cur, amount: t["amount"].to_i, type: "payment", fee: false, meta: { "for" => "toll", "toll" => t.id, "route" => r.id }) :
                  @s.destroy(from: payer, cur: cur, amount: t["amount"].to_i, sink: "toll", meta: { "toll" => t.id, "route" => r.id })
          end
          plan.each do |proto, (n, unit)|
            if payer && unit.positive?
              seller ? @s.pay(from: payer, to: seller, cur: cur, amount: unit * n, type: "payment", fee: false, meta: { "route" => r.id, "item" => proto }) :
                       @s.destroy(from: payer, cur: cur, amount: unit * n, sink: "caravan_purchase", meta: { "route" => r.id })
            elsif seller && unit.positive?
              @s.issue(to: seller, cur: cur, amount: unit * n, source: "caravan", meta: { "route" => r.id })
            end
            raise ValidationError, "#{from.name} has run short of #{proto}" unless ge.consume_stock!(from, proto, n)

            @s.on_rollback { (st = ge.state(from))["stock"][proto] = st["stock"][proto].to_i + n }
          end
        end
        extra = Rational(cost + toll_cost, units)
        landed = plan.to_h { |proto, (_, unit)| [proto, (unit + extra).ceil] }
        @s.events.publish(:economy_caravan_departed, route: r.id, trip: id, goods: plan.transform_values(&:first), tolls: tolls.map(&:id))
        { "id" => id, "goods" => plan.transform_values(&:first), "landed" => landed, "cur" => cur,
          "left" => now.round, "arrives" => (now + r["travel"].to_i).round }
      rescue ValidationError => e
        Log.warn("caravan #{r.id}: #{e.message}")
        nil
      end

      def arrive(r, trip, gp)
        to = gp.index.get("shop", r["to"])
        risk = r["risk"] ? Economy.rational(r["risk"], "risk", max: 100) : Rational(0)
        roll = Zlib.crc32("#{r.id}:#{trip['id']}") % 10_000
        if roll < (risk * 100).to_i
          @s.events.publish(:economy_caravan_lost, route: r.id, trip: trip["id"], goods: trip["goods"])
          @history << { "id" => trip["id"], "route" => r.id, "state" => "lost", "ended" => now.round }
          return
        end
        if to
          trip["goods"].each do |proto, n|
            have = gp.economy.stock(to, proto).to_i
            got = gp.economy.produced!(to, proto, n)
            note_landed(gp, to, proto, trip.dig("landed", proto), have, got) if got.positive?
          end
        end
        @s.events.publish(:economy_caravan_arrived, route: r.id, trip: trip["id"], goods: trip["goods"])
        @history << { "id" => trip["id"], "route" => r.id, "state" => "arrived", "ended" => now.round }
        @history.shift while @history.size > settings["history"].to_i
      end

      # The landed cost of a shop's stock of `proto`: what bringing it there
      # cost a unit, averaged over the stock (what was there already keeps
      # its own cost). Pricing asks at least this (logistics landed_costs).
      def note_landed(gp, shop, proto, unit, had, got)
        return unless unit.to_i.positive?

        st = gp.economy.state(shop)
        lc = (st["landed"] ||= {})
        old = lc[proto].to_i
        lc[proto] = had.positive? && old.positive? ? ((old * had) + (unit.to_i * got) + had + got - 1) / (had + got) : unit.to_i
        gp.economy.save!
      end

      def landed_cost(shop, proto)
        return nil if settings["landed_costs"] == false

        gp = @s.engine.gameplay or return nil
        st = gp.economy.instance_variable_get(:@state)&.[](shop.key) or return nil
        n = st.dig("landed", proto).to_i
        n.positive? && gp.economy.stock(shop, proto).to_i.positive? ? n : nil
      end

      # -- views ---------------------------------------------------------------------------------------

      def describe(sh)
        lots = sh["manifest"].map { |_, name, q| q > 1 ? "#{q} x #{name}" : name }.join(", ")
        where, = %w[transit accepted posted].include?(sh["state"]) ? whereabouts(sh) : [sh["state"]]
        due = sh["due"] ? " due in #{((sh['due'] - now) / 3600.0).round(1)}h" : ""
        "#{sh['id']} (#{sh['state']}): #{lots} to #{sh['dest_name']} for #{@s.fmt(sh['cur'], sh['fee'])}" \
          "#{", deposit #{@s.fmt(sh['cur'], sh['deposit'])}" if sh['deposit'].positive?}#{", insured #{@s.fmt(sh['cur'], sh['insured'])}" if sh['insured'].to_i.positive?}" \
          "#{"; carrier #{sh['carrier_name']}" if sh['carrier_name']}; #{where}#{due}"
      end

      def tell(id, text)
        return unless id

        ch = @s.online(id)
        ch ? @s.tell_char(ch, "{yellow}#{text}{x}") : ledger.notify(@s.wallet_id_for(id), text)
        @s.notice(ch, text) if ch
      end

      def published(what, sh, **extra)
        @s.events.publish(:"economy_shipment_#{what}", shipment: sh["id"], **extra)
        [sh["shipper"], sh["carrier"], sh["consignee"]].compact.uniq.each do |id|
          c = @s.online(id) or next
          @s.gmcp(c, "Economy.Shipment", status(sh))
        end
      end

      def status(sh)
        where, = %w[transit accepted posted].include?(sh["state"]) ? whereabouts(sh) : [sh["state"]]
        { "id" => sh["id"], "state" => sh["state"], "goods" => sh["manifest"].map { |p, n, q| { "item" => p, "name" => n, "qty" => q } },
          "to" => sh["dest_name"], "fee" => sh["fee"], "fee_text" => @s.fmt(sh["cur"], sh["fee"]), "carrier" => sh["carrier_name"],
          "where" => where, "due" => sh["due"] }.compact
      end
    end
  end
end
