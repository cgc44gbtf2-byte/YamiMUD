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
        save!
      end

      # The whole business passes to another (a sale through 'trade', or a gift).
      def transfer!(b, from, to)
        raise ValidationError, "Only an owner may hand #{b['name']} over." unless b["owners"].key?(from.id)
        raise ValidationError, "#{to.name} owns enough businesses." if all.count { |x| x["owners"].key?(to.id) } >= settings["max_per_player"].to_i

        b["owners"] = { to.id => 100 }
        b["names"][to.id] = to.name
        b["members"].delete(to.id)
        (b["history"] ||= []) << [now.round, "owned by #{to.name} (from #{from.name})"]
        b["history"] = b["history"].last(50)
        save!
        @s.events.publish(:economy_business_transferred, business: b["id"], from: from, to: to)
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
          b["owners"].each do |id, share|
            n = amount * share / 100
            next unless n.positive?

            @s.pay(from: account(b), to: @s.wallet_id_for(id), cur: cur, amount: n, type: "dividend", by: actor, fee: false,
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
        all.each do |b|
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
          to = npc.is_a?(Mobile) ? npc : @s.wallet_id_for(who)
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
        return if unpaid.empty?

        tell(b, "#{b['name']} couldn't pay: #{unpaid.join(', ')}.")
      end

      def tell(b, text)
        b["owners"].each_key do |id|
          c = @s.online(id)
          c ? c.send_text("{yellow}#{text}{x}") : ledger.notify(@s.wallet_id_for(id), text)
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
