# frozen_string_literal: true

module YamiMUD
  module Economy
    # Player-owned businesses (engine.economy.businesses). No class or
    # profession is needed: anyone may found one at suitable premises.
    #
    # A business has a name and a kind (store, smithy, tavern, dealership,
    # garage, factory, warehouse, transport, bank, auction house...: labels
    # the game lists in economy_policy business: kinds), premises (a room),
    # owners with shares, members with roles, its own ledger account
    # ("bz:<id>"), its own stock (a stockroom, as a shop's), prices, wages
    # and a history. It trades through a storefront at its premises: the
    # usual 'list' and 'buy', open while a member who may sell or a hired
    # NPC is there. An auction house may run a marketplace there too.
    #
    # Roles and permissions: view stock price sell deposit withdraw hire
    # pay manage. Defaults: owner (everything), manager, clerk, employee;
    # 'business role' changes them.
    #
    # Money: revenue (sales) and expenses (wages, upkeep, taxes, purchases)
    # all pass through the account, so 'business statement' is computed
    # from the ledger. Payroll pays each wage once per payroll period
    # (employment taxes withheld); upkeep and "business" taxes on the
    # period's revenue are charged at the same time. A business that can't
    # pay is told, and pays nothing it can't afford.
    #
    # Closing ('business close', an owner of at least close_share percent,
    # or by itself after close_unpaid periods without paying its upkeep or
    # taxes): running production stops, its auctions and orders are
    # cancelled, the money is shared out by ownership, and its stock and
    # warehouse goods wait for the closing owner (the largest owner, when it
    # closes by itself) to collect at the premises and warehouses.
    #
    # Selling: 'trade offer business' face to face, or a standing offer
    # ('business sell <price> [to <player>]') that a buyer takes at the
    # premises with 'business buy', the seller there or not. Either way
    # the buyer gets everything: account, stock, staff, facilities.
    #
    # Hooks for later milestones (housing, property, organisations):
    #   businesses.register_premises_check { |actor, room| nil | "reason" }
    #   a business's "org" field (an organisation id, unused by the engine)
    class Businesses
      FILE = "economy/businesses.json"
      DEFAULT_ROLES = {
        "owner" => BUSINESS_PERMS,
        "manager" => %w[view stock price sell deposit withdraw hire pay],
        "clerk" => %w[view stock sell deposit],
        "employee" => %w[view sell]
      }.freeze

      # What Commerce sees: a shop made from a business.
      class Storefront
        attr_reader :business

        def initialize(system, business)
          @s = system
          @business = business
        end

        def key = "biz:#{@business['id']}"
        def name = @business["name"]
        def data = to_h
        def [](k) = to_h[k.to_s]

        def to_h
          b = @business
          { "name" => b["name"], "room" => b["room"], "currency" => b["currency"], "instances" => true, "kind" => "business",
            "business" => b["id"], "account" => "bz:#{b['id']}", "prices" => b["prices"] || {}, "buys" => [],
            "markup" => 1, "consignment" => nil }
        end
      end

      attr_reader :all_h

      def initialize(system)
        @s = system
        @all_h = {}
        @seq = 0
        @loaded = false
        @invites = {}
      end

      def world = @s.world
      def ledger = @s.ledger
      def settings = @s.policy("business") || DEFAULT_POLICY["business"]
      def now = @s.wall_now

      def load!
        return if @loaded

        doc = world.pending_document(FILE)
        doc = nil if doc == :deleted
        doc ||= @s.engine.store.read_json(FILE) || {}
        @all_h = (doc["businesses"] || {}).select { |_, v| v.is_a?(Hash) }
        @seq = doc["seq"].to_i
        @loaded = true
      end

      def save! = world.queue_write(FILE, -> { { "format" => 1, "seq" => @seq, "businesses" => @all_h } })

      def start
        load!
        @s.engine.scheduler.every(300, owner: :economy, name: "business payroll") { YamiMUD.best_effort("business: payroll") { payroll! } }
      end

      def all = @all_h.values
      def get(id) = @all_h[id.to_s]
      def account(b) = "bz:#{b['id']}"
      def premises_checks = (@premises_checks ||= [])
      def register_premises_check(&blk) = premises_checks << blk

      def find(word)
        w = word.to_s.downcase.strip
        return nil if w.empty?

        get(w) || all.find { |b| b["name"].downcase == w } || all.find { |b| b["name"].downcase.start_with?(w) }
      end

      def of(char) = all.select { |b| b["owners"].key?(char.id) || b["members"].key?(char.id) }
      def at(room) = all.find { |b| b["room"] == room&.id }

      def role(b, char)
        return "owner" if b["owners"].key?(char.id)

        b["members"][char.id]
      end

      def perms(b, char)
        r = role(b, char) or return []
        (b["roles"] || DEFAULT_ROLES)[r] || DEFAULT_ROLES[r] || []
      end

      def can?(b, char, perm) = perms(b, char).include?(perm.to_s) || perms(b, char).include?("manage")

      def can!(b, char, perm)
        raise ValidationError, "You may not #{perm} for #{b['name']}." unless can?(b, char, perm)
      end

      # -- founding ---------------------------------------------------------------------------------------

      def premises_problem(actor, room)
        return "You can't found a business here." unless room
        return "#{at(room)['name']} already trades here." if at(room)

        premises_checks.each do |blk|
          why = YamiMUD.best_effort("business premises check") { blk.call(actor, room) }
          return why if why.is_a?(String)
        end
        return nil if settings["premises"] == "any"
        return "Businesses can only be founded on premises (a room marked as such)." unless room.flag?("premises")

        nil
      end

      def create(actor, name, kind: "store")
        name = name.to_s.strip.gsub(/\s+/, " ")
        raise ValidationError, "Name it (2-40 letters)." unless name.match?(/\A[[:alnum:]][[:alnum:] '&.-]{1,39}\z/)
        raise ValidationError, "#{name} already exists." if all.any? { |b| b["name"].casecmp?(name) }

        kinds = Array(settings["kinds"])
        raise ValidationError, "Kinds of business: #{kinds.join(', ')}." unless kinds.include?(kind.to_s)
        raise ValidationError, "You own enough businesses." if all.count { |b| b["owners"].key?(actor.id) } >= settings["max_per_player"].to_i
        if (why = premises_problem(actor, actor.room))
          raise ValidationError, why
        end

        id = "b#{(@seq += 1).to_s(36)}#{now.to_i.to_s(36)[-3..]}"
        cur = @s.default_currency(actor.room)
        b = { "id" => id, "name" => name, "kind" => kind.to_s, "room" => actor.room.id, "currency" => cur,
              "owners" => { actor.id => 100 }, "names" => { actor.id => actor.name }, "members" => {}, "roles" => nil,
              "prices" => {}, "wages" => {}, "npcs" => [], "created" => now.round, "founder" => actor.name,
              "paid_at" => now.round, "revenue" => 0, "org" => nil }.compact
        @s.atomic do
          cost = settings["create_cost"].to_i
          ccur = settings["create_currency"] || cur
          if cost.positive?
            to = settings["treasury"] && @s.treasury!(@s.treasury_id(settings["treasury"]))
            @s.charge(actor, ccur, cost, to: to, sink: "business_registration", meta: { "business" => id })
          end
          ledger.open(account(b), kind: "business", owner: "business:#{id}", name: name)
          @all_h[id] = b
        end
        save!
        @s.events.publish(:economy_business_created, business: id, by: actor)
        b
      end

      # -- people ---------------------------------------------------------------------------------------

      def invite(b, actor, who, role_name, wage: 0)
        can!(b, actor, "hire")
        raise ValidationError, "Roles: #{(b['roles'] || DEFAULT_ROLES).keys.join(', ')}." unless (b["roles"] || DEFAULT_ROLES).key?(role_name)
        raise ValidationError, "Only an owner can make owners." if role_name == "owner"
        raise ValidationError, "#{b['name']} has enough people." if b["members"].size >= settings["max_members"].to_i

        @invites[[b["id"], who.id]] = { "role" => role_name, "wage" => wage.to_i, "until" => now + 600, "by" => actor.name }
        who.send_text("{yellow}#{actor.name} offers you a place at #{b['name']} as #{role_name}#{" for #{@s.fmt(b['currency'], wage)} a day" if wage.to_i.positive?} ('business join #{b['name']}').{x}")
      end

      def join(b, char)
        inv = @invites.delete([b["id"], char.id])
        raise ValidationError, "#{b['name']} hasn't offered you a place." unless inv && inv["until"] >= now

        b["members"][char.id] = inv["role"]
        b["names"][char.id] = char.name
        b["wages"][char.id] = inv["wage"] if inv["wage"].positive?
        save!
        b
      end

      def hire_npc(b, actor, npc, wage: 0)
        can!(b, actor, "hire")
        raise ValidationError, "#{b['name']} can't hire NPCs." unless settings["hire_npcs"]
        raise ValidationError, "#{npc.name} isn't at #{b['name']}." unless npc.room&.id == b["room"]

        proto = npc.proto_id && world.prototype(npc.proto_id)
        hireable = npc.flag?("hireable") || Array(proto&.[]("flags")).include?("hireable")
        raise ValidationError, "#{npc.name} won't work for you." unless hireable
        raise ValidationError, "#{npc.name} already works here." if b["npcs"].include?(npc.id)
        raise ValidationError, "#{npc.name} works for #{all.find { |x| x['npcs'].include?(npc.id) }['name']}." if all.any? { |x| x["npcs"].include?(npc.id) }

        b["npcs"] << npc.id
        b["names"][npc.id] = npc.name
        b["wages"][npc.id] = wage.to_i if wage.to_i.positive?
        save!
      end

      def fire(b, actor, who_id)
        can!(b, actor, "hire")
        raise ValidationError, "Owners can't be fired." if b["owners"].key?(who_id)

        gone = b["members"].delete(who_id) || b["npcs"].delete(who_id)
        raise ValidationError, "They don't work here." unless gone

        b["wages"].delete(who_id)
        save!
      end

      def set_role(b, actor, name, perms)
        can!(b, actor, "manage")
        bad = perms - BUSINESS_PERMS
        raise ValidationError, "Permissions: #{BUSINESS_PERMS.join(' ')}." unless bad.empty?
        raise ValidationError, "The owner role can't change." if name == "owner"

        b["roles"] = (b["roles"] || DEFAULT_ROLES.dup.transform_values(&:dup))
        perms.empty? ? b["roles"].delete(name) : b["roles"][name] = perms.uniq
        save!
      end

      # Shares out ownership (percentages adding up to 100).
      def set_owner_share(b, actor, who, share)
        raise ValidationError, "Only an owner may change ownership." unless b["owners"].key?(actor.id)

        share = share.to_i
        raise ValidationError, "A share is 0-100%." unless share.between?(0, 100)

        others = b["owners"].except(who.id).sum { |_, v| v }
        mine = b["owners"][actor.id]
        if who.id != actor.id
          raise ValidationError, "Give away at most your own #{mine}%." if share > mine + b["owners"][who.id].to_i
        end
        b["owners"][who.id] = share
        b["names"][who.id] = who.name
        b["owners"][actor.id] = 100 - b["owners"].except(actor.id).sum { |_, v| v } unless who.id == actor.id
        b["owners"].delete_if { |_, v| v <= 0 }
        raise ValidationError, "Shares must add up to 100%." unless b["owners"].values.sum == 100 || others.zero?

        b["members"].delete(who.id)
        b.delete("sale")
        save!
      end

      # The whole business passes to another (a sale through 'trade', or a gift).
      def transfer!(b, from, to)
        raise ValidationError, "Only an owner may hand #{b['name']} over." unless b["owners"].key?(from.id)

        hand_over(b, from.id, from.name, to)
        @s.events.publish(:economy_business_transferred, business: b["id"], from: from, to: to)
      end

      def hand_over(b, from_id, from_name, to)
        raise ValidationError, "#{to.name} owns enough businesses." if all.count { |x| x["owners"].key?(to.id) } >= settings["max_per_player"].to_i

        b["owners"] = { to.id => 100 }
        b["names"][to.id] = to.name
        b["members"].delete(to.id)
        b["wages"].delete(to.id)
        b.delete("sale")
        b.delete("unpaid")
        @invites.delete_if { |(bid, _), _| bid == b["id"] }
        note(b, "owned by #{to.name} (from #{from_name || b['names'][from_id] || from_id})")
        save!
      end

      def note(b, text)
        (b["history"] ||= []) << [now.round, text]
        b["history"] = b["history"].last(50)
      end

      # -- selling --------------------------------------------------------------------------------------

      # A standing offer: anyone (or only `to`) may buy it at the premises.
      def offer_for_sale(b, actor, price, cur, to: nil)
        raise ValidationError, "Only its sole owner can sell #{b['name']} (shares: 'business share')." unless b["owners"] == { actor.id => 100 }
        raise ValidationError, "Ask for more than nothing." unless price.to_i.positive?
        raise ValidationError, "You can't sell it to yourself." if to&.id == actor.id

        @s.currency(cur) # (known)
        b["sale"] = { "price" => price.to_i, "cur" => cur.to_s, "by" => actor.id, "at" => now.round, "to" => to&.id, "to_name" => to&.name }.compact
        save!
        to&.send_text("{yellow}#{actor.name} offers to sell you #{b['name']} for #{@s.fmt(cur, price.to_i)} ('business buy #{b['name']}' there).{x}")
        @s.events.publish(:economy_business_offered, business: b["id"], by: actor, price: price.to_i, cur: cur.to_s)
        b["sale"]
      end

      def withdraw_sale(b, actor)
        raise ValidationError, "#{b['name']} isn't for sale." unless b["sale"]
        raise ValidationError, "Only its owner can take it off the market." unless b["owners"].key?(actor.id)

        b.delete("sale")
        save!
      end

      # Businesses this character may buy.
      def for_sale(actor) = all.select { |x| (s = x["sale"]) && (s["to"].nil? || s["to"] == actor.id) && !x["owners"].key?(actor.id) }

      def buy(b, buyer)
        s = b["sale"] or raise ValidationError, "#{b['name']} isn't for sale."
        raise ValidationError, "#{b['name']} isn't offered to you." if s["to"] && s["to"] != buyer.id
        raise ValidationError, "You own it already." if b["owners"].key?(buyer.id)
        raise ValidationError, "Go to #{b['name']} to buy it." unless buyer.room&.id == b["room"]

        seller = s["by"]
        unless b["owners"] == { seller => 100 }
          b.delete("sale") # (stale: the ownership changed)
          save!
          raise ValidationError, "#{b['name']} isn't for sale any more."
        end
        cur = s["cur"]
        raise ValidationError, "It costs #{@s.fmt(cur, s['price'])}; you have #{@s.fmt(cur, @s.carried(buyer, cur))}." if @s.carried(buyer, cur) < s["price"]

        @s.atomic do
          @s.guard(b) { |r| @all_h[r["id"]] = r }
          @s.pay(from: buyer, to: @s.payee(seller), cur: cur, amount: s["price"], type: "business_sale", by: buyer, fee: false,
                 meta: { "business" => b["id"], "name" => b["name"] })
          hand_over(b, seller, nil, buyer)
        end
        text = "#{buyer.name} bought #{b['name']} from you for #{@s.fmt(cur, s['price'])}."
        if (c = @s.online(seller))
          @s.tell_char(c, "{yellow}#{text}{x}")
          @s.notice(c, text)
        else
          ledger.notify(@s.wallet_id_for(seller), text)
        end
        @s.events.publish(:economy_business_transferred, business: b["id"], from: @s.online(seller), to: buyer, price: s["price"], cur: cur)
        b
      end

      # -- closing --------------------------------------------------------------------------------------

      def closing_problem(b)
        n = @s.logistics.shipments.values.count { |sh| sh["business"] == b["id"] && %w[accepted transit].include?(sh["state"]) }
        return "#{b['name']} is carrying #{n} shipment(s): deliver or abandon them first." if n.positive?

        busy = stock_room(b).items.find { |i| Gear::ItemData.worn?(i) || (i.respond_to?(:contents) && !i.contents.empty?) }
        busy ? "Empty #{busy.name} in the stock first ('business unstock')." : nil
      end

      def stock_room(b) = @s.engine.gameplay.commerce.stockroom(storefront(b))

      # What closing would do, for 'business close' before 'confirm'.
      def closing_preview(b)
        money = ledger.balances(account(b)).reject { |_, n| n.zero? }
        spaces = @s.vault.records.count { |_, r| r["ref"].to_s.end_with?(":bz-#{b['id']}") && r["ref"].to_s.start_with?("wh:") }
        { "money" => money, "stock" => stock_room(b).items.size, "stored" => spaces,
          "listings" => @s.markets.listings.values.count { |l| l["market"] == "biz-#{b['id']}" && l["state"] == "open" },
          "facilities" => (b["facilities"] || {}).size, "staff" => b["members"].size + b["npcs"].size }
      end

      def close(b, actor)
        need = settings["close_share"].to_i.clamp(1, 100)
        unless b["owners"][actor.id].to_i >= need
          raise ValidationError, "Closing #{b['name']} takes an owner of at least #{need}% (you have #{b['owners'][actor.id].to_i}%)."
        end
        if (why = closing_problem(b))
          raise ValidationError, why
        end

        close!(b, actor.id, "closed by #{actor.name}", actor: actor)
      end

      # Closes it for good. `heir` (a character id) gets the goods.
      #
      # All or nothing: every movement of money and goods (cancelled
      # auctions, storage fees, the stock, warehouse goods, the shares, the
      # account closed, the business removed) happens in one unit. If any
      # step is refused (a frozen account, say) the unit rolls back and
      # nothing has changed: no auction cancelled, no goods moved, no money
      # paid. Running production stops only once that has succeeded; the
      # materials it held come back into the stock and are handed over too.
      def close!(b, heir, why, actor: nil)
        id = b["id"]
        place = "dest:#{b['room']}"
        out = { "money" => {}, "items" => 0, "stored" => 0, "listings" => 0 }
        prod = @s.production
        facilities = prod.of_businesses.select { |f| f.business == id }
        acct = account(b)
        lg = @s.logistics
        @s.atomic do
          @s.guard(b) { |r| @all_h[r["id"]] = r }
          # its marketplace: goods back to their sellers, bids to their bidders (to collect)
          @s.markets.listings.values.select { |l| l["market"] == "biz-#{id}" && l["state"] == "open" }.each do |l|
            @s.markets.cancel(nil, l["id"], staff: true)
            out["listings"] += 1
          end
          # warehouse goods: storage paid from the account, then the heir's to collect there
          @s.vault.records.select { |_, r| r["ref"].to_s.start_with?("wh:") && r["ref"].to_s.end_with?(":bz-#{id}") }.each_key do |iid|
            i = world.find(iid) or next
            w = @s.defs.all(:warehouse)[@s.vault.ref_of(i).split(":")[1]]
            if w && (fee = lg.storage_fee(w, i, Gear::ItemData.qty(i))).positive?
              cur = w["currency"] || b["currency"]
              fee = [fee, ledger.available(acct, cur)].min
              to = w["treasury"] && @s.treasury!(@s.treasury_id(w["treasury"]))
              if to
                @s.pay(from: acct, to: to, cur: cur, amount: fee, type: "fee", fee: false, meta: { "warehouse" => w.id, "business" => id }) if fee.positive?
              elsif fee.positive?
                @s.destroy(from: acct, cur: cur, amount: fee, sink: "warehouse_fee", meta: { "warehouse" => w.id })
              end
            end
            @s.vault.deliver("dest:#{Array(w&.[]('rooms')).first || b['room']}", heir, items: [i], note: "#{b['name']}'s stored goods")
            out["stored"] += 1
          end
          # the stock (what production isn't using): the heir's, at the premises
          stock_room(b).items.reject { |i| Gear::ItemData.reserved(i) }.each do |i|
            @s.vault.put(i, ref: "bzc-#{id}", owner: heir, note: "stock of #{b['name']}")
            @s.vault.deliver(place, heir, items: [i], note: "The stock of #{b['name']}")
            out["items"] += 1
          end
          # the money: shared out by ownership (the remainder to the heir)
          ledger.balances(acct).each_key do |cur|
            total = ledger.available(acct, cur)
            next unless total.positive?

            given = 0
            b["owners"].each do |oid, share|
              n = total * share / 100
              next unless n.positive?

              @s.pay(from: acct, to: @s.payee(oid), cur: cur, amount: n, type: "business_closure", fee: false,
                     meta: { "business" => id, "settlement" => "close:#{id}:#{oid}" })
              given += n
            end
            rest = total - given
            if rest.positive?
              @s.pay(from: acct, to: @s.payee(heir), cur: cur, amount: rest, type: "business_closure", fee: false,
                     meta: { "business" => id, "settlement" => "close:#{id}:rest" })
            end
            out["money"][cur] = total
          end
          ledger.close(acct) if ledger.exist?(acct)
          b.delete("facilities")
          @all_h.delete(id)
        end

        # Committed. Production stops; what it held is handed over as well.
        stop_jobs(b, facilities)
        left = stock_room(b).items
        unless left.empty?
          YamiMUD.best_effort("business close: materials of #{id}") do
            @s.atomic do
              left.each do |i|
                Gear::ItemData.change(i) { |g| g.delete("rsv") } if Gear::ItemData.reserved(i)
                @s.vault.put(i, ref: "bzc-#{id}", owner: heir, note: "stock of #{b['name']}")
                @s.vault.deliver(place, heir, items: [i], note: "The stock of #{b['name']}")
                out["items"] += 1
              end
            end
          end
        end
        @invites.delete_if { |(bid, _), _| bid == id }
        YamiMUD.best_effort("business close: stockroom of #{id}") { @s.engine.gameplay.commerce.drop_stockroom(storefront(b)) }
        save!
        prod.save!
        # the heir, there, takes the stock at once
        if actor && actor.id == heir && actor.room&.id == b["room"]
          @s.vault.collect!(actor) { |pl| pl == place }
        end
        text = "#{b['name']} has closed (#{why})." +
               (out["money"].empty? ? "" : " Its money is shared out: #{out['money'].map { |c, n| @s.fmt(c, n) }.join(', ')}.") +
               (out["items"] + out["stored"]).then { |n| n.positive? ? " #{n} lot(s) of goods go to #{b['names'][heir] || 'the owner'}." : "" }
        b["owners"].each_key do |oid|
          (c = @s.online(oid)) ? c.send_text("{yellow}#{text}{x}") : ledger.notify(@s.wallet_id_for(oid), text)
        end
        Log.audit("ECONOMY business #{id} #{b['name']} closed: #{why}")
        @s.events.publish(:economy_business_closed, business: id, name: b["name"], by: actor, reason: why, **out.transform_keys(&:to_sym))
        out
      end

      # Jobs of a closed business's facilities stop (materials back into the
      # stock); their state goes.
      def stop_jobs(b, facilities)
        prod = @s.production
        facilities.each do |f|
          if (job = prod.st(f)["job"])
            op = b["npcs"].lazy.filter_map { |nid| world.find(nid) }.find do |n|
              job.to_s.start_with?("vp") ? @s.engine.vehicles.active_project(n) : Array(n.craft_data["jobs"]).any? { |j| j["id"] == job }
            end
            if op
              YamiMUD.best_effort("business close: stop #{job}") do
                job.to_s.start_with?("vp") ? @s.engine.vehicles.cancel_project(op, reason: "the business closed") : @s.gear.cancel_job(op, job, reason: "the business closed")
              rescue ValidationError
                nil
              end
            end
          end
          prod.state.delete(f.id)
        end
      end

      # Running jobs stop (materials back into the stock), facilities go.
      def stop_production(b)
        stop_jobs(b, @s.production.of_businesses.select { |f| f.business == b["id"] })
        b.delete("facilities")
      end

      # -- money ----------------------------------------------------------------------------------------

      def deposit(b, actor, cur, amount)
        can!(b, actor, "deposit")
        @s.pay(from: actor, to: account(b), cur: cur, amount: amount, type: "deposit", by: actor, fee: false, meta: { "business" => b["id"] })
      end

      def withdraw(b, actor, cur, amount)
        can!(b, actor, "withdraw")
        @s.pay(from: account(b), to: actor, cur: cur, amount: amount, type: "withdrawal", by: actor, fee: false, meta: { "business" => b["id"] })
      end

      # Pays every owner their share of `amount`.
      def dividend(b, actor, cur, amount)
        raise ValidationError, "Only an owner may pay a dividend." unless b["owners"].key?(actor.id)
        raise ValidationError, "#{b['name']} doesn't have #{@s.fmt(cur, amount)}." if ledger.available(account(b), cur) < amount

        @s.atomic do
          @s.guard(b) { |r| @all_h[r["id"]] = r }
          b["owners"].each do |id, share|
            n = amount * share / 100
            next unless n.positive?

            @s.pay(from: account(b), to: @s.payee(id), cur: cur, amount: n, type: "dividend", by: actor, fee: false,
                   meta: { "business" => b["id"] })
          end
        end
      end

      def set_price(b, actor, item_or_proto, price)
        can!(b, actor, "price")
        key = item_or_proto.respond_to?(:id) ? item_or_proto.id : item_or_proto.to_s
        price.to_i.positive? ? b["prices"][key] = price.to_i : b["prices"].delete(key)
        save!
      end

      # An item from a member's hands into the business's stock, at a price.
      def stock(b, actor, item, price = nil)
        can!(b, actor, "stock")
        sf = storefront(b)
        c = @s.engine.gameplay.commerce
        raise ValidationError, "You aren't carrying #{item.name}." unless item.location.equal?(actor)
        raise ValidationError, "#{item.name} is in use." if Gear::ItemData.reserved(item) || Gear::ItemData.worn?(item)

        world.transfer(item, c.stockroom(sf), actor: actor, reason: :admin)
        b["prices"][item.id] = price.to_i if price.to_i.positive?
        save!
        item
      end

      def unstock(b, actor, item)
        can!(b, actor, "stock")
        world.transfer(item, actor, actor: actor, reason: :admin)
        b["prices"].delete(item.id)
        save!
      end

      def inventory(b) = @s.engine.gameplay.commerce.instances(storefront(b))

      def storefront(b) = Storefront.new(@s, b)

      # The storefront open in a room: [storefront, keeper or nil].
      def storefront_in(room)
        b = at(room) or return nil
        npc = room.actors.find { |a| b["npcs"].include?(a.id) }
        clerk = room.actors.find { |a| a.is_a?(Character) && can?(b, a, "sell") }
        return nil unless npc || clerk || b["vending"]

        [storefront(b), npc]
      end

      def note_sale(b, amount)
        b["revenue"] = b["revenue"].to_i + amount
        save!
      end

      # -- payroll, upkeep, taxes -------------------------------------------------------------------------

      def payroll!
        load!
        every = settings["payroll_every"].to_i.clamp(3600, 86_400 * 30)
        all.dup.each do |b| # (one may close)
          next if now - b["paid_at"].to_i < every

          b["paid_at"] = (b["paid_at"].to_i + every).round
          b["paid_at"] = now.round if now - b["paid_at"] >= every # (a long gap: one period, no back pay)
          run_payroll(b)
        end
        save!
      end

      def run_payroll(b)
        cur = b["currency"]
        acct = account(b)
        room = world.room(b["room"])
        unpaid = []
        b["wages"].each do |who, wage|
          next unless wage.to_i.positive?

          if ledger.available(acct, cur) < wage
            unpaid << (b["names"][who] || who)
            next
          end
          taxes = @s.taxes_for("wage", cur: cur, amount: wage, room: room)
          npc = world.find(who)
          to = npc.is_a?(Mobile) ? npc : @s.payee(who)
          @s.atomic do
            @s.pay(from: acct, to: to, cur: cur, amount: wage - taxes.sum(&:amount), type: "payroll", fee: false, meta: { "business" => b["id"], "to" => b["names"][who] })
            @s.collect_taxes(taxes, from: acct, cur: cur, meta: { "business" => b["id"], "wage" => who })
          end
        end
        upkeep = settings["upkeep"].to_i
        if upkeep.positive?
          if ledger.available(acct, cur) >= upkeep
            @s.destroy(from: acct, cur: cur, amount: upkeep, sink: "business_upkeep", meta: { "business" => b["id"] })
          else
            unpaid << "upkeep"
          end
        end
        rev = b["revenue"].to_i
        taxes = @s.taxes_for("business", cur: cur, amount: rev, room: room)
        if taxes.any?
          due = taxes.sum(&:amount)
          if ledger.available(acct, cur) >= due
            @s.atomic { @s.collect_taxes(taxes, from: acct, cur: cur, meta: { "business" => b["id"], "revenue" => rev }) }
          else
            unpaid << "taxes"
          end
        end
        b["revenue"] = 0
        owed = unpaid.include?("upkeep") || unpaid.include?("taxes")
        owed ? b["unpaid"] = b["unpaid"].to_i + 1 : b.delete("unpaid")
        return if unpaid.empty?

        limit = settings["close_unpaid"].to_i
        if owed && limit.positive? && b["unpaid"] >= limit && !closing_problem(b)
          heir = b["owners"].max_by { |_, sh| sh }&.first
          return close!(b, heir, "#{limit} payroll period(s) without paying its upkeep or taxes")
        end
        tell(b, "#{b['name']} couldn't pay: #{unpaid.join(', ')}." +
                (owed && limit.positive? ? " It closes after #{limit} such period(s) in a row (#{b['unpaid']} so far)." : ""))
      end

      def tell(b, text)
        b["owners"].each_key do |id|
          c = @s.online(id)
          c ? @s.tell_char(c, "{yellow}#{text}{x}") : ledger.notify(@s.wallet_id_for(id), text)
        end
      end

      # Revenue and expenses from the ledger, over the last `days`.
      def statement(b, days: 7)
        since = now - (days * 86_400)
        acct = account(b)
        rows = Hash.new { |h, k| h[k] = Hash.new(0) }
        ledger.history(acct, limit: 1000).each do |tx|
          next if tx["at"].to_f < since

          tx["legs"].each do |id, cur, d|
            next unless id == acct

            label = case tx["type"]
                    when "payment" then d.positive? ? "sales" : "purchases"
                    when "commission" then "commissions"
                    when "tax" then "taxes"
                    when "destroy" then tx.dig("meta", "sink").to_s.then { |x| x.empty? ? "other" : x }
                    else tx["type"]
                    end
            rows[cur][label] += d
          end
        end
        rows
      end

      # A business as structured data (GMCP Economy.Business): its accounts
      # only for those who may view them.
      def payload(b, char)
        out = { "id" => b["id"], "name" => b["name"], "kind" => b["kind"], "room" => b["room"], "role" => role(b, char),
                "owners" => b["owners"].map { |id, s| { "name" => b["names"][id], "share" => s } } }
        if (s = b["sale"]) && (s["to"].nil? || s["to"] == char.id || b["owners"].key?(char.id))
          out["sale"] = { "price" => s["price"], "text" => @s.fmt(s["cur"], s["price"]), "to" => s["to_name"] }.compact
        end
        if can?(b, char, "view")
          out["balances"] = ledger.balances(account(b)).to_h { |c, n| [c, { "amount" => n, "text" => @s.fmt(c, n) }] }
          out["staff"] = b["members"].map { |id, r| { "name" => b["names"][id], "role" => r, "wage" => b["wages"][id] } } +
                         b["npcs"].map { |id| { "name" => b["names"][id], "role" => "npc", "wage" => b["wages"][id] } }
          out["stock"] = inventory(b).size
        end
        out
      end

      def live?(ref) = ref.to_s.start_with?("bz") && get(ref.to_s.delete_prefix("bz:"))
    end
  end
end
