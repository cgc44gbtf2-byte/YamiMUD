# frozen_string_literal: true

module YamiMUD
  module Economy
    # Secure trading between two players (engine.economy.trades).
    #
    #   trade <player>            invite (or accept their invitation)
    #   trade offer <item | n item | amount | vehicle <name>>
    #   trade remove <number | amount>
    #   trade                     show both offers; trade look <n> inspects theirs
    #   trade accept | cancel
    #
    # Everything offered is reserved while the trade is open: items are
    # reserved like crafting materials (they can't be dropped, sold, given,
    # used or worn), money in accounts is held in the ledger, coins go into
    # the trade's escrow account. Any change to either offer withdraws both
    # acceptances. When both accept the same offers, everything changes
    # hands at once: the money in one ledger transaction, then the items,
    # each through the world's transfer rules (binding, no-trade, unique
    # items, carrying capacity, vehicle transfer rights). If anything is
    # refused, everything is put back and the trade stays open.
    #
    # economy_policy trade: timeout (seconds without a change), invite_timeout,
    # max_items, on_move / on_disconnect / on_death (cancel, or keep:
    # the trade waits; completing still needs both together), fee
    # ({percent:, flat:, treasury:}: taken from money changing hands).
    # Transaction taxes that apply to "trade" are taken the same way.
    #
    # Trades live in memory. After a crash or a copyover, a player's trade
    # reservations, holds and escrow are released when they come back.
    class Trades
      Trade = Struct.new(:id, :a, :b, :sides, :version, :accepted, :created, :task, keyword_init: true) do
        def other(c) = c.equal?(a) ? b : a
        def rsv = "tr-#{id}"
        def members = [a, b]
      end

      attr_reader :stats

      def initialize(system)
        @s = system
        @trades = {}
        @by_char = {}.compare_by_identity
        @invites = {} # [from, to] (characters) => [expires at, task]
        @seq = 0
        @stats = Hash.new(0)
      end

      def engine = @s.engine
      def world = @s.world
      def gear = @s.gear
      def ledger = @s.ledger
      def settings = @s.policy("trade") || DEFAULT_POLICY["trade"]
      def of(char) = @by_char[char]
      def live?(id) = @trades.key?(id.to_s)
      def size = @trades.size

      def start
        ev = engine.events
        ev.unsubscribe_owner(:economy_trade)
        ev.subscribe(:actor_left, owner: :economy_trade) { |e| moved(e[:actor]) }
        ev.subscribe(:character_logout, owner: :economy_trade) { |e| gone(e[:character], "left the game") }
        ev.subscribe(:character_linkdead, owner: :economy_trade) { |e| disconnected(e[:character]) }
        ev.subscribe(:combat_character_defeated, owner: :economy_trade) { |e| died(e[:entity]) }
        if gear.respond_to?(:register_reservation_owner)
          gear.register_reservation_owner(:trade,
                                          live: ->(actor, rid) { (t = by_rsv(rid)) && t.sides.key?(actor) },
                                          cancel: ->(_actor, rid, reason) { (t = by_rsv(rid)) && cancel(t, "#{reason}.") })
        end
        @s.register_hold_check("trade") { |ref, _a| live?(ref) }
      end

      def by_rsv(rid) = rid.to_s.start_with?("tr-") ? @trades[rid.to_s.delete_prefix("tr-")] : nil

      # -- opening -----------------------------------------------------------------------------

      def invite(from, to)
        raise ValidationError, "You can't trade with yourself." if from.equal?(to)
        raise ValidationError, "You can only trade with other players." unless to.is_a?(Character)
        raise ValidationError, "#{to.pn} isn't here." unless together?(from, to)
        raise ValidationError, "You are already trading#{" with #{of(from).other(from).name}" if of(from)} ('trade cancel')." if of(from)
        raise ValidationError, "#{to.pn} is busy trading." if of(to)

        if (inv = @invites.delete([to, from]))
          inv[1]&.cancel!
          return open(to, from) if inv[0] >= @s.wall_now
        end
        old = @invites.delete([from, to])
        old&.[](1)&.cancel!
        secs = settings["invite_timeout"].to_i.clamp(5, 3600)
        task = engine.scheduler.after(secs, owner: :economy_trade, name: "trade invite") { @invites.delete([from, to]) }
        @invites[[from, to]] = [@s.wall_now + secs, task]
        to.send_text("{yellow}#{from.pn} would like to trade with you ('trade #{from.pn}' to begin).{x}")
        :invited
      end

      def open(a, b)
        @seq += 1
        id = "#{@s.wall_now.to_i.to_s(36)}#{@seq.to_s(36)}"
        t = Trade.new(id: id, a: a, b: b, sides: { a => side, b => side }.compare_by_identity, version: 0,
                      accepted: {}.compare_by_identity, created: @s.wall_now)
        @trades[id] = t
        @by_char[a] = t
        @by_char[b] = t
        touch(t)
        @stats[:opened] += 1
        [a, b].each { |c| c.send_text("{yellow}You are now trading with #{t.other(c).pn}. ('trade offer <item or amount>', 'trade', 'trade accept', 'trade cancel'){x}") }
        t
      end

      def side = { "items" => [], "money" => {}, "vehicles" => [], "businesses" => [] }

      def trade!(char)
        of(char) or raise ValidationError, "You aren't trading with anyone ('trade <player>')."
      end

      # -- offers ------------------------------------------------------------------------------

      def offer_item(char, item, qty = nil)
        t = trade!(char)
        present!(t)
        s = t.sides[char]
        raise ValidationError, "You can offer at most #{settings['max_items']} things." if s["items"].size >= settings["max_items"].to_i
        raise ValidationError, "You aren't carrying #{item.name}." unless item.location.equal?(char)
        raise ValidationError, "#{item.name} is already in use." if Gear::ItemData.reserved(item)
        raise ValidationError, "You must remove #{item.name} first." if Gear::ItemData.worn?(item)

        other = t.other(char)
        if gear.enabled? && gear.gear?(item)
          v = gear.view(item)
          raise ValidationError, "#{item.name} cannot be traded." if v.no_trade
          if (own = Gear::ItemData.bound(item)) && !gear.owner?(other, own)
            raise ValidationError, "#{item.name} is bound to #{own['id']}."
          end
        end
        raise ValidationError, "Empty #{item.name} first." if item.respond_to?(:contents) && !item.contents.empty?

        q = Gear::ItemData.qty(item)
        qty = (qty || q).to_i
        raise ValidationError, "You have only #{q} of #{item.name}." if qty > q || qty < 1

        part = gear.reserve_units(item, qty, t.rsv)
        s["items"] << part
        changed(t, char, "offers #{label(part)}")
        part
      end

      def offer_vehicle(char, v)
        t = trade!(char)
        present!(t)
        vs = engine.vehicles
        vs.check_access!(char, v, "transfer")
        raise ValidationError, "#{v.name} isn't here." unless v.room.equal?(char.room)
        raise ValidationError, "#{v.name} is already offered." if t.sides[char]["vehicles"].include?(v)

        t.sides[char]["vehicles"] << v
        changed(t, char, "offers #{v.name} (a vehicle)")
        v
      end

      # A business the player owns outright (all its shares) changes hands.
      def offer_business(char, b)
        t = trade!(char)
        present!(t)
        raise ValidationError, "You don't own all of #{b['name']}." unless b["owners"] == { char.id => 100 }
        @s.businesses.lien!(b)
        raise ValidationError, "#{b['name']} is already offered." if t.sides[char]["businesses"].include?(b["id"])

        t.sides[char]["businesses"] << b["id"]
        changed(t, char, "offers the business #{b['name']}")
        b
      end

      def offer_money(char, cur, amount)
        t = trade!(char)
        present!(t)
        c = @s.currency(cur)
        Economy.amount!(amount)
        raise ValidationError, "Offer more than nothing." unless amount.positive?
        raise ValidationError, "#{c.plural.capitalize} can't be traded between players." if @s.policy("player_transfers") == false || c.transfer["players"] == false
        raise ValidationError, "You don't have #{c.format(amount)}." if @s.carried(char, c.id) < amount

        m = (t.sides[char]["money"][c.id] ||= { "n" => 0, "holds" => [], "escrow" => 0 })
        if coins?(c)
          esc = escrow!(t, char)
          @s.pay(from: char, to: esc, cur: c.id, amount: amount, type: "escrow", by: char, fee: false, meta: { "trade" => t.id })
          m["escrow"] += amount
        else
          m["holds"] << ledger.hold(@s.wallet_id(char), c.id, amount, purpose: "trade", ref: t.id)
        end
        m["n"] += amount
        changed(t, char, "offers #{c.format(amount)}")
        amount
      end

      def coins?(c) = c.coins? && !c.hybrid?
      def escrow_id(t, char) = "e:trade:#{t.id}:#{char.id}"

      def escrow!(t, char)
        id = escrow_id(t, char)
        ledger.open(id, kind: "escrow", owner: char.id, name: "trade #{t.id} (#{char.name})") unless ledger.exist?(id)
        id
      end

      # Takes something back: an offer's number, or an amount of money.
      def remove(char, spec)
        t = trade!(char)
        s = t.sides[char]
        list = entries(s)
        if spec.to_s.match?(/\A\d+\z/) && (e = Commands::Views.nth(list, spec))
          take_back(t, char, e)
        elsif (money = @s.parse_money(spec, at: char)) && s["money"][money[0].id]
          c, amount = money
          m = s["money"][c.id]
          raise ValidationError, "You offered only #{c.format(m['n'])}." if amount > m["n"]

          release_money(t, char, c.id, m)
          offer_money(char, c.id, m["n"] - amount) if m["n"] > amount
          s["money"].delete(c.id) if amount == m["n"]
          changed(t, char, "takes back #{c.format(amount)}")
          return
        else
          raise ValidationError, "You haven't offered that ('trade' lists your offer)."
        end
        changed(t, char, "takes back #{e[1]}")
      end

      # [[kind, label, object]] of a side, in display order.
      def entries(s)
        s["items"].map { |i| [:item, label(i), i] } + s["vehicles"].map { |v| [:vehicle, "#{v.name} (vehicle)", v] } +
          s["businesses"].map { |id| [:business, "#{@s.businesses.get(id)&.[]('name') || id} (business)", id] } +
          s["money"].map { |cur, m| [:money, @s.fmt(cur, m["n"]), cur] }
      end

      def take_back(t, char, e)
        s = t.sides[char]
        case e[0]
        when :item
          s["items"].delete(e[2])
          gear.release_reserved(char, t.rsv, [e[2].id])
        when :vehicle then s["vehicles"].delete(e[2])
        when :business then s["businesses"].delete(e[2])
        when :money
          release_money(t, char, e[2], s["money"][e[2]])
          s["money"].delete(e[2])
        end
      end

      def release_money(t, char, cur, m)
        Array(m["holds"]).each { |hid| ledger.release(@s.wallet_id(char), hid) }
        m["holds"] = []
        if m["escrow"].to_i.positive?
          @s.pay(from: escrow_id(t, char), to: char, cur: cur, amount: m["escrow"], type: "refund", fee: false, meta: { "trade" => t.id })
          m["escrow"] = 0
        end
        m["n"] = 0
      end

      # Each side's view of the trade (GMCP Economy.Trade).
      def payload(t, c)
        other = t.other(c)
        side = ->(x) { entries(t.sides[x]).map { |kind, label, _| { "kind" => kind.to_s, "text" => label } } }
        { "id" => t.id, "with" => other.pn, "mine" => side.(c), "theirs" => side.(other),
          "accepted" => { "me" => t.accepted[c] == t.version, "them" => t.accepted[other] == t.version } }
      end

      def push(t) = t.members.each { |c| @s.gmcp(c, "Economy.Trade", payload(t, c)) }

      def changed(t, char, what)
        t.version += 1
        had = t.accepted.any?
        t.accepted.clear
        touch(t)
        other = t.other(char)
        other.send_text("{yellow}#{char.pn} #{what}.#{' Both acceptances are withdrawn.' if had}{x}")
        push(t)
      end

      def touch(t)
        t.task&.cancel!
        secs = settings["timeout"].to_i.clamp(10, 86_400)
        t.task = engine.scheduler.after(secs, owner: :economy_trade, name: "trade #{t.id}") { cancel(t, "The trade expired.") if live?(t.id) }
      end

      def label(item)
        q = Gear::ItemData.qty(item)
        q > 1 ? "#{item.name} (x#{q})" : item.name
      end

      # -- accepting -----------------------------------------------------------------------------

      def accept(char)
        t = trade!(char)
        present!(t)
        raise ValidationError, "Nothing is on offer yet." if t.sides.values.all? { |s| entries(s).empty? }

        t.accepted[char] = t.version
        if t.accepted[t.other(char)] == t.version
          complete(t) ? :done : :refused
        else
          t.other(char).send_text("{yellow}#{char.pn} accepts the trade ('trade accept' to agree, 'trade' to review).{x}")
          push(t)
          :waiting
        end
      end

      # The money each way, after fees and transaction taxes:
      # [[giver, receiver, cur, gross, [Tax...], fee]]
      def money_moves(t)
        t.members.flat_map do |giver|
          recv = t.other(giver)
          t.sides[giver]["money"].map do |cur, m|
            n = m["n"]
            taxes = @s.taxes_for("trade", cur: cur, amount: n, room: giver.room, actor: giver)
            [giver, recv, cur, n, taxes, fee_on(cur, n)]
          end
        end
      end

      def fee_on(cur, n)
        f = settings["fee"] || {}
        return 0 if f.empty?

        pct = f["percent"] ? Economy.rational(f["percent"].to_s, "trade fee", max: 100) : 0
        (Economy.percent_of(n, pct) + f["flat"].to_i).clamp(0, n).then { |x| @s.formula(:fee, x, cur, n).to_i.clamp(0, n) }
      end

      def complete(t)
        present!(t)
        t.members.each do |c|
          t.sides[c]["items"].each do |i|
            unless i.world && i.location.equal?(c) && Gear::ItemData.reserved(i) == t.rsv
              raise ValidationError, "#{c.pn} no longer has #{i.name}."
            end
          end
        end
        moves = money_moves(t)
        begin
          @s.atomic do
            moves.each do |giver, recv, cur, n, taxes, fee|
              m = t.sides[giver]["money"][cur]
              src = m["escrow"].to_i.positive? ? escrow_id(t, giver) : giver
              holds = m["holds"].empty? ? nil : m["holds"]
              cut = taxes.sum(&:amount) + fee
              raise ValidationError, "The fees and taxes on #{@s.fmt(cur, n)} are more than it." if cut > n

              @s.pay(from: src, to: recv, cur: cur, amount: n - cut, type: "trade", by: giver, fee: false, holds: holds,
                     meta: { "trade" => t.id, "with" => recv.name })
              @s.collect_taxes(taxes, from: src, cur: cur, by: giver, meta: { "trade" => t.id })
              if fee.positive?
                to = settings.dig("fee", "treasury")
                if to
                  @s.pay(from: src, to: @s.treasury!(@s.treasury_id(to)), cur: cur, amount: fee, type: "fee", by: giver, fee: false, meta: { "trade" => t.id })
                else
                  @s.destroy(from: src, cur: cur, amount: fee, sink: "trade_fee", by: giver, meta: { "trade" => t.id })
                end
              end
            end
            t.members.each do |giver|
              recv = t.other(giver)
              t.sides[giver]["items"].each do |i|
                # Joined to the receiver's stacks only once the unit succeeds
                # (merged at once, a refused trade couldn't give it back); if
                # it fails, back to the giver, still reserved for the trade.
                # Both through the unit, so packs hear the move once, or never.
                stackable = gear.enabled? && gear.gear?(i) && gear.view(i).stackable
                @s.on_rollback do
                  next unless i.world

                  # Protected from merging the whole way back (an offered part
                  # of a stack must not join the rest of it on arrival), and
                  # reserved again on arrival if the trade is still open (not
                  # before: a reserved item moving away cancels its reservation).
                  i.instance_variable_set(:@merge_later, true)
                  begin
                    world.transfer(i, giver, reason: :admin) unless i.location.equal?(giver)
                    Gear::ItemData.change(i) { |g| g["rsv"] = t.rsv } if live?(t.id) # (refused: still offered)
                  ensure # (never left unmergeable if the move back fails)
                    i.remove_instance_variable(:@merge_later) if i.instance_variable_defined?(:@merge_later)
                  end
                  gear.merge_stack(giver, i) if stackable && !live?(t.id) # (the trade ended in a unit that then failed)
                end
                Gear::ItemData.change(i) { |g| g.delete("rsv") }
                i.gear_changed! if i.respond_to?(:gear_changed!)
                if stackable
                  i.instance_variable_set(:@merge_later, true)
                  @s.unit_merge(recv, i)
                end
                world.transfer(i, recv, actor: giver, reason: :trade)
              end
            end
            # Vehicles and businesses change hands in the same unit: refused
            # (pledged since it was offered, an owner at their limit...),
            # nothing moves, money and items included.
            t.members.each do |giver|
              t.sides[giver]["vehicles"].each do |v|
                raise ValidationError, "#{v.name} isn't here any more." unless v.world && v.room.equal?(giver.room)

                engine.vehicles.check_access!(giver, v, "transfer")
                @s.guard_vehicle(v)
                engine.vehicles.set_owner(v, t.other(giver), by: giver)
              end
              t.sides[giver]["businesses"].each do |id|
                b = @s.businesses.get(id)
                raise ValidationError, "#{giver.name} no longer owns that business." unless b && b["owners"] == { giver.id => 100 }

                @s.guard(b) { |r| @s.businesses.all_h[r["id"]] = r }
                @s.businesses.transfer!(b, giver, t.other(giver))
              end
            end
          end
        rescue ValidationError => e
          # (the unit put everything back: money, items, vehicles, businesses)
          t.accepted.clear
          t.members.each { |c| c.send_text("{red}The trade can't go through: #{e.message} (Change the offers, or cancel.){x}") }
          @stats[:refused] += 1
          return false
        end
        t.members.each do |c|
          ledger.close(escrow_id(t, c)) if ledger.exist?(escrow_id(t, c)) && ledger.balances(escrow_id(t, c)).values.all?(&:zero?)
        end
        summary = t.members.map { |c| "#{c.name}: #{entries(t.sides[c]).map { |e| e[1] }.join(', ').then { |x| x.empty? ? 'nothing' : x }}" }.join("; ")
        Log.audit("TRADE #{t.id} #{summary}")
        engine.events.publish(:economy_trade, trade: t.id, a: t.a, b: t.b)
        t.members.each { |c| c.send_text("{green}The trade is done.{x}") }
        finish(t)
        @stats[:completed] += 1
        true
      end

      # -- ending ----------------------------------------------------------------------------------

      def cancel(t, why, by: nil)
        return unless live?(t.id)

        t.members.each do |c|
          s = t.sides[c]
          gear.release_reserved(c, t.rsv, s["items"].map(&:id)) if c.world || c.respond_to?(:items)
          s["money"].each { |cur, m| YamiMUD.best_effort("trade: return money") { release_money(t, c, cur, m) } }
          ledger.close(escrow_id(t, c)) if ledger.exist?(escrow_id(t, c)) && ledger.balances(escrow_id(t, c)).values.all?(&:zero?)
        end
        t.members.each { |c| c.send_text("{yellow}#{by ? "#{by.pn} cancels the trade." : why} Everything offered is returned.{x}") }
        finish(t)
        @stats[:cancelled] += 1
      end

      # What a trade that ended still holds for a side (money in its
      # escrow, holds on its wallet) goes back to that side.
      def return_leftovers(t, c)
        return if live?(t.id) # (a savepoint put back a trade that is open again)

        if @s.in_unit? # (undone inside a larger unit: if that fails too, again)
          @s.on_rollback { return_leftovers(t, c) }
        end
        gear.release_reserved(c, t.rsv, t.sides[c]["items"].map(&:id)) if c.world || c.respond_to?(:items)
        w = @s.wallet_id(c)
        ledger.holds(w).select { |_, h| h["purpose"] == "trade" && h["ref"] == t.id }.each_key { |hid| ledger.release(w, hid) } if ledger.exist?(w)
        id = escrow_id(t, c)
        return unless ledger.exist?(id)

        ledger.balances(id).each do |cur, n|
          @s.pay(from: id, to: c, cur: cur, amount: n, type: "refund", fee: false, meta: { "trade" => t.id }) if n.positive?
        end
        ledger.close(id) if ledger.balances(id).values.all?(&:zero?)
        @stats[:returned_after_rollback] += 1
      end

      def finish(t)
        # Ended inside a unit (cancelled as someone moved, died or left, or
        # done inside a larger unit): the trade ends whatever the unit does,
        # so if the unit fails, what it put back under the trade (money in
        # escrow, holds, offered goods) goes back to each side.
        @s.on_rollback { t.members.each { |c| return_leftovers(t, c) } } if @s.in_unit?
        t.members.each { |c| @s.gmcp(c, "Economy.Trade", { "id" => t.id, "closed" => true }) }
        t.task&.cancel!
        @trades.delete(t.id)
        t.members.each { |c| @by_char.delete(c) }
      end

      def together?(a, b) = a.room && a.room.equal?(b.room)

      def present!(t)
        raise ValidationError, "#{t.a.name} and #{t.b.name} must be together to trade." unless together?(t.a, t.b)
      end

      def moved(actor)
        t = of(actor) or return
        cancel(t, "#{actor.name} walked away from the trade.") if settings["on_move"] != "keep"
      end

      def disconnected(char)
        t = of(char) or return
        cancel(t, "#{char.name} lost their connection.") if settings["on_disconnect"] != "keep"
      end

      def died(entity)
        t = of(entity) or return
        cancel(t, "#{entity.name} was defeated.") if settings["on_death"] != "keep"
      end

      def gone(char, why)
        t = of(char) or return
        cancel(t, "#{char.name} #{why}.")
      end

      # A character came back (login, after a crash or a copyover): trade
      # reservations, holds and escrow whose trade no longer exists go back.
      def sweep(char)
        return if of(char)

        list = []
        @s.each_item(char) { |i| list << i if (r = Gear::ItemData.reserved(i)) && r.to_s.start_with?("tr-") && !by_rsv(r) }
        unless list.empty?
          list.each { |i| Gear::ItemData.change(i) { |g| g.delete("rsv") } }
          list.each { |i| gear.merge_stack(char, i) if i.location.equal?(char) && gear.enabled? && gear.gear?(i) && gear.view(i).stackable }
          @stats[:swept_items] += list.size
        end
        w = @s.wallet_id(char)
        ledger.holds(w).select { |_, h| h["purpose"] == "trade" && !live?(h["ref"]) }.each_key do |hid|
          ledger.release(w, hid)
          @stats[:swept_holds] += 1
        end
        ledger.owned_by(char.id).each do |a|
          next unless a["kind"] == "escrow" && a["id"].start_with?("e:trade:") && !live?(a["id"].split(":")[2])

          a["bal"].dup.each do |cur, n|
            @s.pay(from: a["id"], to: char, cur: cur, amount: n, type: "refund", fee: false, meta: { "trade" => a["id"] }) if n.positive?
          end
          ledger.close(a["id"])
          @stats[:swept_escrow] += 1
        end
      end

      # -- views -------------------------------------------------------------------------------------

      def show(char)
        t = trade!(char)
        other = t.other(char)
        lines = ["{bwhite}Trade with #{other.name}{x}"]
        [[char, "You offer"], [other, "#{other.name} offers"]].each do |c, head|
          ok = t.accepted[c] == t.version ? " {green}(accepted){x}" : ""
          lines << "#{head}:#{ok}"
          list = entries(t.sides[c])
          lines << "  nothing" if list.empty?
          list.each_with_index { |e, i| lines << "  #{i + 1}. #{e[1]}" }
        end
        cuts = money_moves(t).filter_map do |giver, _r, cur, _n, taxes, fee|
          parts = taxes.map { |x| "#{x.name} #{@s.fmt(cur, x.amount)}" }
          parts << "fee #{@s.fmt(cur, fee)}" if fee.positive?
          "#{giver.name}'s #{@s.currency(cur).plural}: #{parts.join(', ')}" unless parts.empty?
        end
        lines << "Taken from money changing hands: #{cuts.join('; ')}" unless cuts.empty?
        lines << "'trade accept' when you're happy; any change withdraws both acceptances."
        lines.join("\n")
      end

      # Inspects the other side's offer number n.
      def look(char, n)
        t = trade!(char)
        e = Commands::Views.nth(entries(t.sides[t.other(char)]), n) or raise ValidationError, "They haven't offered that many things."
        case e[0]
        when :item
          i = e[2]
          out = ["#{e[1]}", i.description.to_s]
          if gear.enabled? && gear.gear?(i)
            a = gear.appraise(i)
            out << ["quality: #{a['quality']}", "condition: #{a['condition']}", "rarity: #{a['rarity']}"].reject { |x| x.end_with?(": ") }.join(", ")
            out << "Worth about #{a['total']}."
          end
          out.reject(&:empty?).join("\n")
        when :vehicle then "#{e[2].name}: #{e[2].description}"
        else e[1]
        end
      end
    end
  end
end
