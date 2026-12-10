# frozen_string_literal: true

module YamiMUD
  module Economy
    # Contracts (engine.economy.contracts): reusable economic agreements
    # between a client (who posts) and a contractor (who accepts), with the
    # money and goods involved held in escrow until they are kept or broken.
    #
    #   kind               the contractor...                         completes when
    #   delivery,          brings goods (and to a place, if set)     'contract deliver' with the goods
    #   procurement,
    #   manufacturing,
    #   commission
    #   repair             is lent the client's item                 'contract deliver' with it repaired
    #   service            does something                            the client confirms ('contract complete')
    #   employment         works for a wage every period            the last period is paid
    #   equipment_rental   rents the client's item for a fee        'contract return' (or it is taken back at the deadline)
    #   vehicle_rental     rents the client's vehicle for a fee     the time is up
    #
    # Terms: payment (held from the client when posting), deposit (held
    # from the contractor when accepting: a guarantee, or a rental's), a
    # deadline (hours after acceptance), a place for deliveries, a penalty
    # (percent: what the client forfeits to the contractor when cancelling
    # an accepted contract), the goods, item or vehicle concerned. A broken
    # contract (deadline missed) refunds the client and gives them the
    # contractor's deposit. Lent and rented items are bound to their holder
    # while out, so they can't be sold or passed on, and come back by force
    # if not returned.
    #
    # Independent of quests; for them and other systems:
    #   events economy_contract_posted / _accepted / _completed / _failed / _cancelled
    #   contracts.register_condition(:kind) { |contract, actor| nil | "reason" }  (more to complete)
    class Contracts
      FILE = "economy/contracts.json"
      GOODS = %w[delivery procurement manufacturing commission].freeze

      attr_reader :all_h

      def initialize(system)
        @s = system
        @all_h = {}
        @seq = 0
        @loaded = false
      end

      def world = @s.world
      def ledger = @s.ledger
      def vault = @s.vault
      def settings = @s.policy("contracts") || DEFAULT_POLICY["contracts"]
      def now = @s.wall_now
      def conditions = (@conditions ||= Hash.new { |h, k| h[k] = [] })
      def register_condition(kind, &blk) = conditions[kind.to_s] << blk

      def load!
        return if @loaded

        doc = world.pending_document(FILE)
        doc = nil if doc == :deleted
        doc ||= @s.engine.store.read_json(FILE) || {}
        @all_h = (doc["contracts"] || {}).select { |_, v| v.is_a?(Hash) }
        @seq = doc["seq"].to_i
        @loaded = true
      end

      def save! = world.queue_write(FILE, -> { { "format" => 1, "seq" => @seq, "contracts" => @all_h } })

      def start
        load!
        every = settings["sweep_interval"].to_i.clamp(10, 3600)
        @s.engine.scheduler.every(every, owner: :economy, name: "contracts") { YamiMUD.best_effort("contracts: sweep") { sweep! } }
      end

      def get(id) = @all_h[id.to_s]
      def live?(ref) = %w[open active].include?(get(ref.to_s.sub(/-.*\z/, ""))&.[]("state"))
      def place = "contract"
      def deliver_auto = settings["deliver"] == "auto"

      def get!(id)
        get(id) or raise ValidationError, "There is no contract #{id}."
      end

      def mine(char) = @all_h.values.select { |c| c["client"] == char.id || c["contractor"] == char.id }

      def board(char)
        @all_h.values.select { |c| c["state"] == "open" && (c["to"].nil? || c["to"] == char.id) && c["client"] != char.id }
      end

      def escrow!(id, owner)
        ledger.open(id, kind: "escrow", owner: owner, name: "contract #{id.split(':')[2]}") unless ledger.exist?(id)
        id
      end

      def pay_acct(c) = "e:ct:#{c['id']}:pay"
      def dep_acct(c) = "e:ct:#{c['id']}:dep"

      # -- posting ---------------------------------------------------------------------------------------

      # terms: "kind", "goods" [[proto, qty]], "pay", "cur", "deposit", "fee", "hours", "to" (char),
      # "here" (deliver to this room), "service" (text), "item" (Item: repair or rental),
      # "vehicle" (Vehicle), "wage", "every" (hours), "periods", "penalty" (percent), "condition" (repair %)
      def post(actor, t)
        kind = t["kind"].to_s
        raise ValidationError, "Kinds of contract: #{CONTRACT_KINDS.join(', ')}." unless CONTRACT_KINDS.include?(kind)
        raise ValidationError, "You have #{settings['max_open']} open contracts already." if @all_h.values.count { |c| c["client"] == actor.id && %w[open active].include?(c["state"]) } >= settings["max_open"].to_i

        cur = (t["cur"] || @s.default_currency(actor.room)).to_s
        hours = (t["hours"] || 24).to_f
        raise ValidationError, "Contracts run 1 to #{settings['max_hours']} hours." unless hours.between?(0.01, settings["max_hours"].to_f)

        id = "ct#{(@seq += 1).to_s(36)}"
        c = { "id" => id, "kind" => kind, "client" => actor.id, "client_name" => actor.name, "cur" => cur, "state" => "open",
              "created" => now.round, "hours" => hours, "pay" => t["pay"].to_i, "deposit" => t["deposit"].to_i,
              "penalty" => t["penalty"].to_i.clamp(0, 100) }
        if (to = t["to"])
          c["to"] = to.id
          c["to_name"] = to.name
        end
        case kind
        when *GOODS
          goods = Array(t["goods"])
          raise ValidationError, "Say what goods (goods: 3 salted fish)." if goods.empty?

          c["goods"] = goods
          c["room"] = actor.room.id if t["here"]
        when "repair"
          item = t["item"] or raise ValidationError, "Say which item to repair (item: <something you carry>)."
          c["condition"] = (t["condition"] || 100).to_i.clamp(1, 100)
        when "service"
          c["service"] = t["service"].to_s[0, 200]
          raise ValidationError, "Describe the service (service: ...)." if c["service"].empty?
        when "employment"
          c["wage"] = t["wage"].to_i
          c["every"] = ((t["every"] || 24).to_f * 3600).round.clamp(600, 86_400 * 30)
          c["periods"] = t["periods"].to_i.clamp(1, 365)
          c["pay"] = c["wage"] * c["periods"]
          c["hours"] = c["every"] * c["periods"] / 3600.0
          raise ValidationError, "Set a wage (wage: 5 silver)." unless c["wage"].positive?
        when "equipment_rental"
          item = t["item"] or raise ValidationError, "Say which item to rent out (item: ...)."
          c["fee"] = t["fee"].to_i
          c["pay"] = 0
        when "vehicle_rental"
          v = t["vehicle"] or raise ValidationError, "Say which vehicle (vehicle: ...)."
          @s.engine.vehicles.check_access!(actor, v, "transfer")
          c["vehicle"] = v.id
          c["vehicle_name"] = v.name
          c["fee"] = t["fee"].to_i
          c["pay"] = 0
        end
        raise ValidationError, "Pay more than nothing." if c["pay"].zero? && !kind.end_with?("_rental")
        raise ValidationError, "Set a rental fee (fee: ...)." if kind.end_with?("_rental") && c["fee"].to_i <= 0

        @s.atomic do
          fee = settings["posting_fee"].to_i
          @s.charge(actor, cur, fee, sink: "contract_fee", meta: { "contract" => id }) if fee.positive?
          @s.pay(from: actor, to: escrow!(pay_acct(c), actor.id), cur: cur, amount: c["pay"], type: "escrow", by: actor, fee: false, meta: { "contract" => id }) if c["pay"].positive?
          if (item = t["item"])
            raise ValidationError, "#{item.name} is bound; it can't be lent." if Gear::ItemData.bound(item)

            c["item"] = item.id
            c["item_name"] = item.name
            vault.put(item, ref: id, owner: actor.id)
          end
          @all_h[id] = c
        end
        save!
        to&.send_text("{yellow}#{actor.name} offers you a contract: #{summary(c)} ('contract show #{id}').{x}")
        published(:posted, c)
        c
      end

      # -- accepting -------------------------------------------------------------------------------------

      def accept(actor, id)
        c = get!(id)
        raise ValidationError, "That contract isn't open." unless c["state"] == "open"
        raise ValidationError, "You can't take your own contract." if c["client"] == actor.id
        raise ValidationError, "That contract is for #{c['to_name']}." if c["to"] && c["to"] != actor.id

        cur = c["cur"]
        due = c["deposit"].to_i + (c["kind"].end_with?("_rental") ? c["fee"].to_i : 0)
        raise ValidationError, "It needs #{@s.fmt(cur, due)} from you; you have #{@s.fmt(cur, @s.carried(actor, cur))}." if @s.carried(actor, cur) < due

        @s.atomic do
          @s.guard(c) { |r| @all_h[r["id"]] = r }
          @s.pay(from: actor, to: escrow!(dep_acct(c), actor.id), cur: cur, amount: due, type: "escrow", by: actor, fee: false, meta: { "contract" => c["id"] }) if due.positive?
          c["contractor"] = actor.id
          c["contractor_name"] = actor.name
          c["state"] = "active"
          c["accepted"] = now.round
          c["due"] = (now + (c["hours"].to_f * 3600)).round
          c["next_pay"] = (now + c["every"]).round if c["kind"] == "employment"
          lend(c, actor) if c["item"]
          if c["kind"] == "vehicle_rental"
            v = world.find(c["vehicle"]) or raise ValidationError, "The vehicle is gone."
            vs = @s.engine.vehicles
            vs.own_h(v)["rent"] = { "to" => vs.ref(actor), "until" => c["due"] }
            vs.dirty(v)
          end
        end
        save!
        tell(c["client"], "#{actor.name} accepted your contract #{c['id']}: #{summary(c)}.")
        published(:accepted, c, actor: actor)
        c
      end

      # An item goes to the contractor (repair) or renter, bound to them while out.
      def lend(c, actor)
        item = world.find(c["item"]) or raise ValidationError, "The item is gone."
        c["own_before"] = item.gear&.[]("own")
        # bound before it moves, so it never joins a stack of the holder's own
        Gear::ItemData.change(item) { |g| g["own"] = { "mode" => "character", "id" => actor.name, "lent" => c["id"], "lot" => item.id } }
        vault.release(item, actor)
      end

      def unlend(c, item)
        Gear::ItemData.change(item) { |g| c["own_before"] ? g["own"] = c["own_before"] : g.delete("own") }
      end

      # -- completing ------------------------------------------------------------------------------------

      def check_conditions!(c, actor)
        conditions[c["kind"]].each do |blk|
          why = YamiMUD.best_effort("contract condition #{c['kind']}") { blk.call(c, actor) }
          raise ValidationError, why if why.is_a?(String)
        end
      end

      # The contractor delivers: goods (delivery kinds) or the repaired item.
      def deliver(actor, id)
        c = get!(id)
        raise ValidationError, "That isn't your contract to deliver." unless c["contractor"] == actor.id && c["state"] == "active"
        raise ValidationError, "Deliver it at #{world.room(c['room'])&.name}." if c["room"] && actor.room&.id != c["room"]

        check_conditions!(c, actor)
        case c["kind"]
        when *GOODS
          picks = c["goods"].map do |proto, qty|
            have = actor.items.select { |i| i.proto_id == proto && !Gear::ItemData.reserved(i) && !Gear::ItemData.worn?(i) }
            raise ValidationError, "You need #{qty} x #{world.prototype(proto)&.name || proto}." if have.sum { |i| Gear::ItemData.qty(i) } < qty

            [have, qty]
          end
          @s.atomic do
            @s.guard(c) { |r| @all_h[r["id"]] = r }
            picks.each do |have, qty|
              left = qty
              have.each do |i|
                break if left <= 0

                q = Gear::ItemData.qty(i)
                part = q > left ? @s.gear.split_stack(i, left) : i
                vault.put(part, ref: "#{c['id']}-d", owner: c["client"])
                vault.deliver(place, c["client"], items: [part], auto: deliver_auto, note: "Goods for contract #{c['id']}")
                left -= Gear::ItemData.qty(part)
              end
            end
            complete(c, actor)
          end
        when "repair"
          item = world.find(c["item"])
          raise ValidationError, "You don't have #{c['item_name']}." unless item && item.location.equal?(actor)

          pct = @s.gear.enabled? && @s.gear.gear?(item) ? @s.gear.view(item).durability_pct : 100
          raise ValidationError, "#{item.name} is only #{pct.round}% repaired (#{c['condition']}% agreed)." if pct < c["condition"]

          @s.atomic do
            @s.guard(c) { |r| @all_h[r["id"]] = r }
            unlend(c, item)
            vault.put(item, ref: "#{c['id']}-d", owner: c["client"])
            vault.deliver(place, c["client"], items: [item], auto: deliver_auto, note: "#{item.name}, repaired")
            complete(c, actor)
          end
        else
          raise ValidationError, "That kind of contract isn't completed by delivering."
        end
        save!
        c
      end

      # The client confirms a service is done.
      def confirm(actor, id)
        c = get!(id)
        raise ValidationError, "Only #{c['client_name']} can confirm that." unless c["client"] == actor.id && c["state"] == "active"
        raise ValidationError, "That contract completes by itself." unless c["kind"] == "service"

        @s.atomic { @s.guard(c) { |r| @all_h[r["id"]] = r }; complete(c, actor) }
        save!
        c
      end

      # A renter brings an item back.
      def give_back(actor, id)
        c = get!(id)
        raise ValidationError, "That isn't your rental." unless c["contractor"] == actor.id && c["state"] == "active" && c["kind"] == "equipment_rental"

        item = world.find(c["item"])
        raise ValidationError, "You don't have #{c['item_name']}." unless item && item.location.equal?(actor)

        @s.atomic do
          @s.guard(c) { |r| @all_h[r["id"]] = r }
          unlend(c, item)
          vault.put(item, ref: "#{c['id']}-d", owner: c["client"])
          vault.deliver(place, c["client"], items: [item], auto: deliver_auto, note: "#{item.name}, back from rental")
          complete(c, actor)
        end
        save!
        c
      end

      # Kept: the contractor is paid (rentals: the client receives the fee)
      # and gets the deposit back.
      def complete(c, actor = nil) = @s.settle_once(c, "complete") { complete_now(c, actor) }

      def complete_now(c, actor)
        cur = c["cur"]
        pa = pay_acct(c)
        da = dep_acct(c)
        if c["kind"].end_with?("_rental")
          fee = c["fee"].to_i
          @s.vault.deliver(place, c["client"], money: [[da, cur, fee, { "contract" => c["id"], "rental_fee" => true }]], auto: true, note: "The rental fee")
          rest = ledger.exist?(da) ? ledger.balance(da, cur) : 0
          @s.vault.deliver(place, c["contractor"], money: [[da, cur, rest, { "contract" => c["id"], "deposit" => true }]], auto: true, note: "Your deposit")
        else
          left = ledger.exist?(pa) ? ledger.balance(pa, cur) : 0
          @s.vault.deliver(place, c["contractor"], money: [[pa, cur, left, { "contract" => c["id"] }]], auto: true, note: "Payment for contract #{c['id']}")
          dep = ledger.exist?(da) ? ledger.balance(da, cur) : 0
          @s.vault.deliver(place, c["contractor"], money: [[da, cur, dep, { "contract" => c["id"], "deposit" => true }]], auto: true, note: "Your deposit")
        end
        finish(c, "done")
        tell(c["client"], "Contract #{c['id']} is complete.")
        tell(c["contractor"], "Contract #{c['id']} is complete.")
        published(:completed, c, actor: actor)
      end

      # -- breaking and cancelling --------------------------------------------------------------------------

      # The client withdraws an open contract, or either side cancels an
      # accepted one: a client forfeits the penalty share of the payment to
      # the contractor, a contractor forfeits the deposit to the client.
      def cancel(actor, id)
        c = get!(id)
        side = c["client"] == actor.id ? :client : (c["contractor"] == actor.id ? :contractor : nil)
        raise ValidationError, "That isn't your contract." unless side
        raise ValidationError, "That contract is over." unless %w[open active].include?(c["state"])

        @s.atomic do
          @s.guard(c) { |r| @all_h[r["id"]] = r }
          if c["state"] == "open"
            refund_client(c)
          elsif side == :client
            penalty = c["pay"].to_i * c["penalty"].to_i / 100
            @s.vault.deliver(place, c["contractor"], money: [[pay_acct(c), c["cur"], penalty, { "contract" => c["id"], "penalty" => true }]], auto: true, note: "Compensation for contract #{c['id']}") if penalty.positive?
            take_back(c)
            dep = ledger.exist?(dep_acct(c)) ? ledger.balance(dep_acct(c), c["cur"]) : 0
            @s.vault.deliver(place, c["contractor"], money: [[dep_acct(c), c["cur"], dep, { "contract" => c["id"], "deposit" => true }]], auto: true, note: "Your deposit") if dep.positive?
            refund_client(c)
          else
            forfeit(c)
          end
          finish(c, "cancelled")
        end
        save!
        other = side == :client ? c["contractor"] : c["client"]
        tell(other, "#{actor.name} cancelled contract #{c['id']}.") if other
        published(:cancelled, c, actor: actor)
        c
      end

      # The contractor broke it: the client is refunded and gets the deposit.
      def forfeit(c)
        take_back(c)
        dep = ledger.exist?(dep_acct(c)) ? ledger.balance(dep_acct(c), c["cur"]) : 0
        if c["kind"].end_with?("_rental")
          @s.vault.deliver(place, c["client"], money: [[dep_acct(c), c["cur"], dep, { "contract" => c["id"], "forfeit" => true }]], auto: true, note: "The forfeited deposit and fee") if dep.positive?
        elsif dep.positive?
          @s.vault.deliver(place, c["client"], money: [[dep_acct(c), c["cur"], dep, { "contract" => c["id"], "forfeit" => true }]], auto: true, note: "A forfeited deposit")
        end
        refund_client(c)
      end

      def refund_client(c)
        pa = pay_acct(c)
        left = ledger.exist?(pa) ? ledger.balance(pa, c["cur"]) : 0
        @s.vault.deliver(place, c["client"], money: [[pa, c["cur"], left, { "contract" => c["id"], "refund" => true }]], auto: true, note: "The money for contract #{c['id']}") if left.positive?
        return unless c["item"] && (item = world.find(c["item"])) && vault.held?(item) && vault.ref_of(item) == c["id"]

        vault.refile(item, "#{c['id']}-d")
        vault.deliver(place, c["client"], items: [item], auto: deliver_auto, note: c["item_name"])
      end

      # Lent and rented things come back to the client, wherever they are.
      def take_back(c)
        if c["item"] && (item = world.find(c["item"])) && !vault.held?(item)
          unlend(c, item)
          vault.put(item, ref: "#{c['id']}-d", owner: c["client"])
          vault.deliver(place, c["client"], items: [item], auto: deliver_auto, note: c["item_name"])
        end
        return unless c["kind"] == "vehicle_rental" && (v = world.find(c["vehicle"]))

        vs = @s.engine.vehicles
        vs.own_h(v).delete("rent")
        vs.dirty(v)
      end

      def finish(c, state)
        c["state"] = state
        c["ended"] = now.round
        [pay_acct(c), dep_acct(c)].each { |a| ledger.close(a) if ledger.exist?(a) && ledger.balances(a).values.all?(&:zero?) }
      end

      # -- time -----------------------------------------------------------------------------------------------

      def sweep!
        load!
        t = now
        changed = false
        @all_h.each_value do |c|
          next unless c["state"] == "active"

          if c["kind"] == "employment" && c["next_pay"].to_i <= t
            pay_wage(c)
            changed = true
          elsif t >= c["due"].to_i
            YamiMUD.best_effort("contracts: deadline #{c['id']}") { deadline(c) }
            changed = true
          end
        end
        # finished contracts are kept a while for the record
        changed = true if @s.logistics.prune_finished(@all_h, %w[done failed cancelled], t - (30 * 86_400))
        save! if changed
      end

      def pay_wage(c)
        cur = c["cur"]
        pa = pay_acct(c)
        @s.settle_once(c, "wage:#{c['paid'].to_i + 1}") do
          @s.guard(c) { |r| @all_h[r["id"]] = r }
          n = [c["wage"], ledger.balance(pa, cur)].min
          if n.positive?
            taxes = @s.taxes_for("wage", cur: cur, amount: n, room: @s.online(c["contractor"])&.room)
            @s.vault.deliver(place, c["contractor"], money: [[pa, cur, n - taxes.sum(&:amount), { "contract" => c["id"], "wage" => true }]], auto: true, note: "Your wage")
            @s.collect_taxes(taxes, from: pa, cur: cur, meta: { "contract" => c["id"] })
          end
          c["paid"] = c["paid"].to_i + 1
          c["next_pay"] = (c["next_pay"].to_i + c["every"]).round
          complete(c) if c["paid"] >= c["periods"] || ledger.balance(pa, cur).zero?
        end
      end

      def deadline(c)
        @s.atomic do
          @s.guard(c) { |r| @all_h[r["id"]] = r }
          case c["kind"]
          when "equipment_rental"
            item = world.find(c["item"])
            if item && !vault.held?(item)
              forfeit(c) # not returned in time: taken back, the deposit and fee to the owner
              finish(c, "failed")
            else
              complete(c)
            end
          when "vehicle_rental"
            v = world.find(c["vehicle"])
            take_back(c)
            if v
              complete(c)
            else
              forfeit(c)
              finish(c, "failed")
            end
          else
            forfeit(c)
            finish(c, "failed")
          end
        end
        if c["state"] == "failed"
          tell(c["client"], "Contract #{c['id']} was not kept in time.")
          tell(c["contractor"], "You did not keep contract #{c['id']} in time.") if c["contractor"]
          published(:failed, c)
        end
      end

      # -- views ----------------------------------------------------------------------------------------------

      def summary(c)
        cur = c["cur"]
        what = case c["kind"]
               when *GOODS then c["goods"].map { |p, q| "#{q} x #{world.prototype(p)&.name || p}" }.join(", ")
               when "repair" then "repair #{c['item_name']} to #{c['condition']}%"
               when "service" then c["service"]
               when "employment" then "work for #{@s.fmt(cur, c['wage'])} every #{(c['every'] / 3600.0).round(1)}h, #{c['periods']} times"
               when "equipment_rental" then "rent #{c['item_name']} for #{@s.fmt(cur, c['fee'])}"
               when "vehicle_rental" then "rent #{c['vehicle_name']} for #{@s.fmt(cur, c['fee'])}"
               end
        pay = c["pay"].to_i.positive? ? " for #{@s.fmt(cur, c['pay'])}" : ""
        dep = c["deposit"].to_i.positive? ? ", deposit #{@s.fmt(cur, c['deposit'])}" : ""
        "#{c['kind'].tr('_', ' ')}: #{what}#{pay}#{dep}, #{c['hours'].to_f.round(1)}h"
      end

      def tell(id, text)
        return unless id

        ch = @s.online(id)
        ch ? @s.tell_char(ch, "{yellow}#{text}{x}") : ledger.notify(@s.wallet_id_for(id), text)
        @s.notice(ch, text) if ch
      end

      def published(what, c, **extra) = @s.events.publish(:"economy_contract_#{what}", contract: c["id"], kind: c["kind"], **extra)
    end
  end
end
