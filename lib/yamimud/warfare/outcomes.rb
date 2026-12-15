# frozen_string_literal: true

module YamiMUD
  module Warfare
    # Rewards and consequences of a war (mixed into Warfare::System).
    #
    # A rule names reward tables (war_reward) for winners, losers,
    # participants, contributors (eligible ones) and the top three; each
    # entry is reputation, currency, items or materials, a title, an
    # achievement, a flag (shops' discounts and quests ask for flags),
    # money into a faction's treasury, territory statistics, resource
    # access (a permit), or supplies. Its consequences fall on the losers
    # (or winners): territory loss, a treasury penalty, occupation, lower
    # stability, reparations (paid daily), surrender terms, reputation.
    # Nothing takes character progression away unless a pack writes an
    # entry that does.
    #
    # Each grant has a one-time id: kept in the war (and the ledger for
    # money), so a crash, a restart or a second call pays nothing twice.
    # Characters who are offline get theirs when they next come in.
    module Outcomes
      # Settles a war: each grant and consequence is recorded as done only
      # once it has succeeded. A failure is kept (with its error) and the
      # settlement stays open: the tick retries it (backing off) until
      # everything is done, also after a restart, since the war's file
      # keeps what was paid and what failed. Recipients are fixed at the
      # first attempt.
      def settle_war!(w)
        return true if w["settled"]

        rule = rule_of(w)
        paid = (w["paid"] ||= {})
        failed = (w["settle_failures"] = {})
        winner = w["winner"]
        loser = winner && other_side(winner)
        recipients = (w["recipients"] ||= reward_recipients(w))
        (rule["rewards"] || {}).each do |group, rid|
          table = @defs.get(:reward, rid) or next
          Array(table["entries"]).each_with_index do |entry, i|
            who = (entry["who"] || group).to_s
            grant_entry!(w, table.id, i, entry, who, recipients, winner, loser, paid, failed)
          end
        end
        Array(rule["consequences"]).each_with_index do |c, i|
          on = c["on"].to_s == "winners" ? winner : loser
          next unless on

          key = "consequence:#{i}"
          next if paid[key]

          ok = attempt(failed, key, "war consequence #{c['type']}") { apply_consequence!(w, c, on, other_side(on), "#{w['id']}:c#{i}") }
          paid[key] = now.round if ok
        end
        if failed.empty?
          w["settled"] = now.round
          w.delete("settle_failures")
          w.delete("settle_retry_at")
          w.delete("settle_attempts")
          publish(:war_reward_distributed, war: w["id"], winner: winner, recipients: recipients.values.flatten.uniq.size)
        else
          n = w["settle_attempts"] = w["settle_attempts"].to_i + 1
          w["settle_retry_at"] = (now + [30 * (2**[n - 1, 7].min), 3600].min).round
          audit!(:settlement_incomplete, war: w["id"], failed: failed.size, attempt: n)
          publish(:war_settlement_failed, war: w["id"], failed: failed.keys, attempt: n)
        end
        war_dirty!(w)
        state_dirty!
        failed.empty?
      end

      # Runs a grant; false (and the error kept) when it fails.
      def attempt(failed, key, label)
        r = yield
        raise ValidationError, "nothing was granted" if r == false

        true
      rescue StandardError, ScriptError => e
        Log.exception(e, label)
        failed[key] = { "error" => "#{e.class}: #{e.message}"[0, 200], "t" => now.round }
        false
      end

      # Ended wars whose settlement is not finished (a failure, or a crash
      # in the middle): settled again when their retry time comes. Every
      # grant done before is skipped (the war's record, and the ledger's
      # one-time ids for money), so nothing is paid twice.
      def settle_pending!
        @wars.each_value do |w|
          next if live_war?(w) || w["settled"] || w["phase"] != "ended"
          next if w["settle_retry_at"].to_f > now

          guarded("warfare settlement #{w['id']}") { settle_war!(w) }
        end
      end

      def reward_recipients(w)
        winner = w["winner"]
        all = w["contrib"].keys
        elig = all.select { |cid| eligible?(w, cid) }
        {
          "participants" => all, "contributors" => elig,
          "winners" => winner ? elig.select { |cid| w["contrib"][cid]["side"] == winner } : [],
          "losers" => winner ? elig.reject { |cid| w["contrib"][cid]["side"] == winner } : [],
          "top" => elig.max_by(3) { |cid| w["contrib"][cid]["total"].to_f }
        }
      end

      FACTION_ENTRIES = %w[treasury territory_stat supply].freeze

      def grant_entry!(w, table, i, entry, who, recipients, winner, loser, paid, failed = {})
        type = entry["type"].to_s
        if FACTION_ENTRIES.include?(type)
          side = who == "losers" ? loser : winner
          return unless side

          side_factions(w, side).each do |fid|
            key = "#{table}:#{i}:f:#{fid}"
            next if paid[key]

            ok = attempt(failed, key, "war reward #{type}") { grant_faction!(w, fid, entry, "warfare:#{w['id']}:#{key}") }
            paid[key] = now.round if ok
          end
          return
        end
        Array(recipients[who]).each do |cid|
          key = "#{table}:#{i}:c:#{cid}"
          next if paid[key]

          op = "warfare:#{w['id']}:#{key}"
          c = online(cid)
          ok = if c
                 attempt(failed, key, "war reward #{type}") { grant_character!(c, entry, op, w) }
               else
                 # (handed to the pending store, which is persistent: done for the war)
                 queue_pending!(cid, op, entry, w["id"])
               end
          paid[key] = now.round if ok
        end
      end

      def queue_pending!(cid, op, entry, war_id)
        list = ((@state["pending"] ||= {})[cid] ||= [])
        list << { "op" => op, "entry" => entry, "war" => war_id } unless list.any? { |p| p["op"] == op }
        state_dirty!
        true
      end

      # One entry for one character (online), at most once per op.
      def grant_character!(c, entry, op, w = nil)
        done = (c["war_rewards"] || [])
        return :already if done.include?(op)

        fid = (entry["faction"] || (w && w["contrib"].dig(c.id, "faction")) || factions_of(c).first).to_s
        case entry["type"].to_s
        when "reputation"
          g = @engine.gameplay or raise ValidationError, "reputation needs the gameplay system"
          g.factions.adjust(c, fid, entry["amount"].to_i, reason: :war)
        when "currency"
          eco = @engine.economy
          cur = (entry["currency"] || eco.default_currency(c.room)).to_s
          unless eco.ledger.op_seen?(op)
            eco.atomic { eco.issue(to: c, cur: cur, amount: entry["amount"].to_i, source: "war_reward", op: op, meta: { "war" => w&.[]("id") }) }
          end
        when "item", "material"
          # all or nothing: a failure part way takes back what was made
          world.spawn_allowed!(entry["item"].to_s, entry.fetch("count", 1).to_i.clamp(1, 100))
          made = []
          begin
            entry.fetch("count", 1).to_i.clamp(1, 100).times { made << world.spawn(entry["item"].to_s, into: c) }
          rescue StandardError
            made.each { |i| YamiMUD.best_effort("warfare: undo item") { world.destroy(i) } }
            raise
          end
        when "title"
          c["titles"] = (Array(c["titles"]) + [entry["title"].to_s]).uniq.last(50)
        when "achievement"
          c["achievements"] = (Array(c["achievements"]) + [entry["achievement"].to_s]).uniq.last(500)
          publish(:war_achievement, character: c, achievement: entry["achievement"].to_s, war: w&.[]("id"))
        when "discount"
          c.set_flag(entry["flag"] || "war_discount_#{fid}")
        when "resource_access"
          (Array(w&.[]("territories")) & Array(entry["territory"] || w&.[]("territories"))).each do |tid|
            h = territories.holding(tid) or next
            territories.grant_permit!("warfare", h, c, (entry["topic"] || "extraction").to_s, hours: (entry["hours"] || 168).to_f, force: true)
          end
        end
        c["war_rewards"] = (done + [op]).last(5000)
        world&.mark_dirty(c)
        YamiMUD.best_effort("warfare: tell") { tell(c, "{green}#{entry['consequence'] ? 'War outcome' : 'War reward'}: #{reward_text(entry)}.{x}") }
        true
      end

      def grant_faction!(w, fid, entry, op)
        f = faction(fid) or return
        case entry["type"].to_s
        when "treasury"
          eco = @engine.economy
          cur = (entry["currency"] || eco.default_currency(nil)).to_s
          return if eco.ledger.op_seen?(op)

          eco.atomic { eco.issue(to: treasury_account(fid), cur: cur, amount: entry["amount"].to_i, source: "war_reward", op: op, meta: { "war" => w["id"] }) }
        when "territory_stat"
          Array(w["territories"]).each do |tid|
            h = territories.holding(tid)
            next unless h && h.controller == "faction:#{fid}"

            territories.adjust_stat!(h, (entry["stat"] || "influence").to_s, entry["amount"].to_f, reason: "war")
          end
        when "supply"
          add_supplies!(f, entry["supply"].to_s, entry["amount"].to_f, why: "war reward")
        end
      end

      def reward_text(e)
        case e["type"].to_s
        when "currency", "treasury" then "#{e['amount']} #{e['currency'] || 'money'}"
        when "item", "material" then "#{e.fetch('count', 1)} × #{world&.prototype(e['item'].to_s)&.name || e['item']}"
        when "reputation" then "#{e['amount'].to_i >= 0 ? '+' : ''}#{e['amount']} reputation"
        when "title" then "the title #{e['title']}"
        when "achievement" then "the achievement #{e['achievement'].to_s.tr('_', ' ')}"
        when "discount" then "a merchants' discount"
        when "resource_access" then "access to the war zone's #{e['topic'] || 'resources'}"
        else e["type"].to_s.tr('_', ' ')
        end
      end

      # Rewards earned while away, on coming back (and retried on later
      # ticks while they are here): each is removed from the waiting list
      # only once it has been granted; one that fails stays for next time.
      def deliver_pending!(c)
        list = @state.dig("pending", c.id) or return
        left = list.reject do |p|
          w = war(p["war"])
          ok = attempt({}, p["op"], "war pending reward") { grant_character!(c, p["entry"], p["op"], w) }
          p["attempts"] = p["attempts"].to_i + 1 unless ok
          ok
        end
        if left.empty?
          @state["pending"].delete(c.id)
        else
          @state["pending"][c.id] = left
          publish(:war_settlement_failed, war: left.first["war"], failed: left.map { |p| p["op"] }, attempt: left.first["attempts"].to_i)
        end
        state_dirty!
      end

      # Characters who are here with rewards still waiting (a failed delivery).
      def retry_pending_online!
        pend = @state["pending"] or return
        return if pend.empty?

        idx = online_index
        pend.keys.each { |cid| (c = idx[cid]) && deliver_pending!(c) }
      end

      # -- consequences -----------------------------------------------------------------------------

      # One consequence: each of its operations (a territory handed over, a
      # faction's penalty, a member's reputation...) has its own completion
      # id, kept in the war (`consequence_ops`) once that operation has
      # succeeded. A retry runs only what is not done, so nothing is
      # applied twice or left half done; a failure is raised (after the
      # others have been tried) so the settlement stays open.
      def apply_consequence!(w, c, side, other, op)
        tg = consequence_targets!(w, c, side, other, op)
        losers = tg["losers"]
        gainer = tg["gainer"]
        errors = []
        case c["type"].to_s
        when "territory_loss"
          tg["territories"].each do |tid|
            consequence_op!(w, "#{op}:territory:#{tid}", errors) do
              h = territories.holding(tid) or next
              next if live_wars.any? { |x| Array(x["territories"]).include?(tid) } # (fought over in another war: not handed over)
              fid = managed_ref(h.controller)
              next unless fid && losers.include?(fid) # (since lost some other way: nothing left to hand over)

              transfer_territory!(w, h, other, gainer)
            end
          end
        when "treasury_penalty"
          eco = @engine.economy
          cur = (c["currency"] || eco.default_currency(nil)).to_s
          losers.each do |fid|
            consequence_op!(w, "#{op}:penalty:#{fid}", errors) do
              # (the amount is fixed when first worked out: a retry takes
              # the same sum, whatever the treasury holds by then)
              amount = (tg["amounts"] ||= {})[fid] ||= begin
                bal = eco.ledger.available(treasury_account(fid), cur).to_i # (an error here is kept, not taken for an empty treasury)
                c["percent"] ? (bal * c["percent"].to_f / 100.0).floor : [c["amount"].to_i, bal].min
              end
              war_dirty!(w)
              next unless amount.positive?

              pay_between!(fid, gainer, { "amount" => amount, "currency" => cur }, op: "#{op}:#{fid}")
            end
          end
        when "occupation"
          Array(w["territories"]).each do |tid|
            consequence_op!(w, "#{op}:occupy:#{tid}", errors) do
              h = territories.holding(tid) or next
              next unless h.controller == "faction:#{gainer}" && h.state != "occupied"

              territories.change_state!(h, "occupied", by: "warfare", why: "occupation")
            end
          end
        when "stability"
          tg["held"].each do |fid, hids|
            hids.each do |hid|
              consequence_op!(w, "#{op}:stability:#{fid}:#{hid}", errors) do
                h = territories.holding(hid) or next
                territories.adjust_stat!(h, (c["stat"] || "stability").to_s, c["amount"].to_f, reason: "war")
              end
            end
          end
        when "reparations"
          days = c["days"].to_i.clamp(1, 365)
          losers.each do |fid|
            consequence_op!(w, "#{op}:reparations:#{fid}", errors) do
              list = (@state["reparations"] ||= [])
              next if list.any? { |r| r["id"] == "#{op}:#{fid}" }

              list << { "id" => "#{op}:#{fid}", "from" => fid, "to" => gainer, "amount" => c["amount"].to_i,
                        "currency" => c["currency"], "left" => days, "next" => now.round }
              state_dirty!
            end
          end
        when "surrender_terms"
          losers.each do |fid|
            consequence_op!(w, "#{op}:surrender:#{fid}", errors) do
              next unless @defs.state(c["state"] || "vassal")
              next if live_war_between(fid, gainer)

              set_state!(fid, gainer, (c["state"] || "vassal").to_s, by: "war terms", hours: c["hours"])
            end
          end
        when "reputation"
          entry = { "type" => "reputation", "faction" => gainer, "amount" => c["amount"].to_i, "consequence" => true }
          tg["members"].each do |fid, cids|
            cids.each do |cid|
              id = "#{op}:reputation:#{fid}:#{cid}"
              consequence_op!(w, id, errors) do
                # (once per member: the character keeps the id too; one who
                # is away has it waiting for when they come in)
                ch = online(cid)
                ch ? grant_character!(ch, entry, "warfare:#{id}", w) : queue_pending!(cid, "warfare:#{id}", entry, w["id"])
              end
            end
          end
        end
        unless errors.empty?
          raise ValidationError, "#{errors.first}#{errors.size > 1 ? " (and #{errors.size - 1} more)" : ''}"
        end

        publish(:war_consequence, war: w["id"], type: c["type"].to_s, side: side)
      end

      # Who and what a consequence falls on, fixed at its first attempt and
      # kept in the war (`consequence_targets`): the factions on each side,
      # the losers' members and the territories they held. A retry after
      # characters have left or joined a faction, or territories have
      # changed hands, falls on the same ones as the first attempt.
      def consequence_targets!(w, c, side, other, op)
        all = (w["consequence_targets"] ||= {})
        return all[op] if all[op]

        losers = side_factions(w, side)
        tg = { "losers" => losers, "gainer" => w.dig("sides", other, "leader"), "t" => now.round }
        case c["type"].to_s
        when "territory_loss"
          tg["territories"] = Array(w["territories"]).select do |tid|
            (h = territories.holding(tid)) && (fid = managed_ref(h.controller)) && losers.include?(fid)
          end
        when "stability"
          tg["held"] = losers.to_h { |fid| [fid, territories_held(fid).map(&:id)] }
        when "reputation"
          tg["members"] = losers.to_h { |fid| [fid, (faction(fid)&.[]("members") || {}).keys] }
        end
        war_dirty!(w)
        all[op] = tg
      end

      # Runs one operation of a consequence unless its id is done; marks it
      # done only when it succeeds (or decided there was nothing to do).
      def consequence_op!(w, id, errors)
        done = (w["consequence_ops"] ||= {})
        return true if done[id]

        r = yield
        raise ValidationError, "nothing was applied" if r == false

        done[id] = now.round
        war_dirty!(w)
        true
      rescue StandardError, ScriptError => e
        Log.exception(e, "war consequence #{id}")
        errors << "#{id}: #{e.class}: #{e.message}"[0, 200]
        false
      end

      # Reparations: one installment a day, each at most once.
      def reparations_tick!
        list = @state["reparations"] or return
        t = now
        list.each do |r|
          next unless r["left"].to_i.positive? && r["next"].to_f <= t

          n = r["left"].to_i
          eco = @engine.economy
          cur = (r["currency"] || eco.default_currency(nil)).to_s
          op = "#{r['id']}:#{n}"
          begin
            if !eco.ledger.op_seen?(op) && eco.ledger.available(treasury_account(r["from"]), cur) < r["amount"].to_i
              # (the treasury cannot pay: the installment is missed, as the terms say)
              publish(:war_reparations_missed, from: r["from"], to: r["to"], amount: r["amount"])
            else
              pay_between!(r["from"], r["to"], { "amount" => r["amount"], "currency" => r["currency"] }.compact, op: op)
            end
            r.delete("error")
          rescue StandardError => e
            # (anything else: kept, and tried again later with the same op, so never paid twice)
            Log.exception(e, "war reparations #{r['id']}")
            r["error"] = "#{e.class}: #{e.message}"[0, 200]
            r["next"] = (t + 300).round
            next
          end
          r["left"] = n - 1
          r["next"] = (t + 86_400).round
        end
        list.reject! { |r| r["left"].to_i <= 0 }
        state_dirty!
      end
    end
  end
end
