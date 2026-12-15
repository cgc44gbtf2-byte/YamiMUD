# frozen_string_literal: true

module YamiMUD
  module Territory
    # Upkeep, statistics and the sweep (mixed into Territory::System).
    # Docs: docs/TERRITORY.md#upkeep.
    #
    # No territory has a timer of its own: one sweep (every policy "sweep"
    # seconds) works out what is due, and a territory is also worked out
    # whenever it is looked at. Upkeep is due every "every" hours from the
    # time it was claimed; it is paid from the territory's treasury (money),
    # its statistics (influence), the items stocked in its seat
    # (resources), its rooms (markers: infrastructure), and its people's
    # presence (activity). What can't be paid is retried until "grace"
    # hours have passed; then the period has failed: the failures'
    # consequences apply (statistics fall; after suspend_after failures in
    # a row its policies are suspended; after abandon_after it is
    # abandoned). Paying again restores it.
    #
    # Each period is paid once: its payment has an operation id the
    # economy never takes twice, and the period number moves on in the same
    # snapshot. Time the game was down doesn't count (unless the policy's
    # downtime_upkeep): due times move on by the downtime when the game
    # starts, measured by a heartbeat the sweep writes, so a restart neither
    # skips upkeep nor makes many periods fall due at once; and at most
    # max_catchup periods are worked out at a time.
    module Upkeep
      def upkeep_spec(h)
        base = h.type&.[]("upkeep")
        own = h.defn ? h.defn["upkeep"] : nil
        spec = own ? (base || {}).merge(own) : base
        return nil unless spec && !spec.empty?

        { "every" => 24.0, "grace" => 24.0 }.merge(spec)
      end

      # Works out a territory's upkeep up to now.
      def settle_upkeep!(h, at = now)
        spec = upkeep_spec(h) or return
        return unless h.held?

        up = (h.st["upkeep"] ||= {})
        every = spec["every"].to_f * 3600
        up["due"] ||= (at + every).round
        max = policy("max_catchup").to_i
        n = 0
        while up["due"].to_f <= at && n < max && h.held?
          n += 1
          ok, why = pay_period!(h, spec, up)
          if ok
            paid_period!(h, up, every)
          elsif at >= up["due"].to_f + (spec["grace"].to_f * 3600)
            failed_period!(h, spec, up, every, why)
          else
            unless up["warned"] == up["due"]
              up["warned"] = up["due"]
              dirty!(h)
              publish(:territory_upkeep_due, territory: h.id, due: up["due"], why: why)
            end
            break
          end
        end
        # (anything further behind is not charged twice over: it waits for the next sweep)
      end

      def treasury_account(h)
        eco = @engine.economy
        eco.treasury!(eco.treasury_id(h.treasury))
      end

      def treasury_balance(h, cur)
        YamiMUD.best_effort("territory: treasury") { @engine.economy.ledger.available(treasury_account(h), cur) }.to_i
      end

      # [ok, why]: pays one period, all or nothing.
      def pay_period!(h, spec, up)
        due = spec.dup
        if (rule = spec["rule"]) && (hook = @defs.hooks[:upkeep_rules][rule.to_s])
          v = guarded("territory_upkeep_rule #{rule}") { hook.call(h, Gear.deep_copy(due), api) }
          return [true, nil] if v == false # (waived)

          due = due.merge(v) if v.is_a?(Hash)
        end
        if (hrs = due["activity"]) && now - h.st["seen"].to_f > hrs.to_f * 3600 && !member_present?(h)
          return [false, "nobody of #{controller_name(h.controller)} has been there"]
        end
        if (need = due["influence"].to_f).positive? && h.stat("influence") < need
          return [false, "not enough influence (#{need.round(1)})"]
        end
        markers = Array(due["markers"])
        unless markers.empty? || room_ids(h).any? { |rid| (r = world.room(rid)) && r.contents.any? { |i| i.is_a?(Item) && markers.include?(i.proto_id) } }
          return [false, "no #{markers.map { |m| proto_name(m) }.join(' or ')} stands in it"]
        end
        stock = seat_room(h)
        (due["resources"] || {}).each do |ref, n|
          have = stock ? stock.contents.select { |i| i.is_a?(Item) && i.proto_id == ref }.sum { |i| Gear::ItemData.qty(i) } : 0
          return [false, "not enough #{proto_name(ref)} in its stores (#{n.to_i})"] if have < n.to_i
        end
        amount = due["amount"].to_f.ceil
        cur = nil
        if amount.positive?
          eco = @engine.economy
          cur = (due["currency"] || YamiMUD.best_effort("territory: currency") { eco.default_currency(seat_room(h)) }).to_s
          op = "territory:#{h.id}:upkeep:#{up['n'].to_i + 1}:#{h.st['since']}"
          unless eco.ledger.op_seen?(op)
            acct = treasury_account(h)
            return [false, "its treasury lacks #{money_text(cur, amount)}"] if eco.ledger.available(acct, cur) < amount

            to = due["to"] && eco.treasury!(eco.treasury_id(due["to"]))
            eco.atomic do
              if to
                eco.pay(from: acct, to: to, cur: cur, amount: amount, type: "payment", fee: false, op: op, meta: { "for" => "territory_upkeep", "territory" => h.id })
              else
                eco.destroy(from: acct, cur: cur, amount: amount, sink: "territory_upkeep", op: op, meta: { "territory" => h.id })
              end
            end
          end
        end
        adjust_stat!(h, "influence", -due["influence"].to_f, reason: "upkeep") if due["influence"].to_f.positive?
        (due["resources"] || {}).each do |ref, n|
          left = n.to_i
          stock.contents.select { |i| i.is_a?(Item) && i.proto_id == ref }.each do |i|
            break if left <= 0

            left -= @engine.gear.enabled? ? @engine.gear.take_units(i, left) : (world.destroy(i) && 1)
          end
        end
        publish(:territory_upkeep_paid, territory: h.id, amount: amount, currency: cur, period: up["n"].to_i + 1)
        [true, nil]
      end

      def seat_room(h) = (s = h.seat) && world.room(s)

      # Whether one of the controller's people is there now.
      def member_present?(h)
        ctrl = h.controller or return false
        world.players.any? { |p| p.room && includes?(h, p.room) && member?(p, ctrl) }
      end

      def paid_period!(h, up, every)
        was = up["suspended"]
        up["n"] = up["n"].to_i + 1
        up["due"] = up["due"].to_f.round + every.round
        up["arrears"] = 0
        up["suspended"] = false
        up.delete("warned")
        if was
          history!(h, "restored", period: up["n"])
          publish(:territory_restored, territory: h.id, period: up["n"])
        end
        dirty!(h)
      end

      def failed_period!(h, spec, up, every, why)
        f = spec["failures"] || {}
        up["arrears"] = up["arrears"].to_i + 1
        up["due"] = up["due"].to_f.round + every.round
        up.delete("warned")
        %w[influence stability control].each do |s|
          adjust_stat!(h, s, f[s].to_f, reason: "upkeep failed") if f[s].to_f.nonzero?
        end
        history!(h, "upkeep_failed", arrears: up["arrears"], why: why)
        dirty!(h)
        publish(:territory_upkeep_failed, territory: h.id, arrears: up["arrears"], why: why)
        if (ab = f["abandon_after"].to_i).positive? && up["arrears"] >= ab
          abandon!(h, why: "upkeep unpaid #{up['arrears']} times")
        elsif (sus = f["suspend_after"].to_i).positive? && up["arrears"] >= sus && !up["suspended"]
          up["suspended"] = true
          history!(h, "suspended", why: "upkeep unpaid #{up['arrears']} times")
          dirty!(h)
          publish(:territory_suspended, territory: h.id, arrears: up["arrears"])
        end
      end

      def abandon!(h, why: nil, by: nil)
        before = h.controller
        change_state!(h, "abandoned", by: by, why: why, force: true)
        publish(:territory_abandoned, territory: h.id, controller: before, why: why)
      end

      # The holder pays a period now (from the treasury).
      def pay_upkeep_now!(c, h)
        raise ValidationError, "You don't govern #{h.name}." unless authority?(c, h) || staff?(c)

        spec = upkeep_spec(h) or raise ValidationError, "#{h.name} has no upkeep."
        up = (h.st["upkeep"] ||= {})
        up["due"] ||= now.round
        raise ValidationError, "Nothing is due yet (next: #{fmt_time(up['due'])})." if up["due"].to_f > now

        ok, why = pay_period!(h, spec, up)
        raise ValidationError, "The upkeep can't be paid: #{why}." unless ok

        paid_period!(h, up, spec["every"].to_f * 3600)
        true
      end

      def fmt_time(t)
        d = t.to_f - now
        return "now" if d <= 0

        d < 3600 ? "in #{(d / 60).ceil} minutes" : "in #{(d / 3600).round(1)} hours"
      end

      # -- treasury ----------------------------------------------------------------------------------

      # Anyone may pay in; those who govern may take out.
      def deposit!(c, h, amount, cur = nil)
        eco = @engine.economy
        cur ||= eco.default_currency(c.room)
        amount = amount.to_i
        raise ValidationError, "Pay in a whole amount." unless amount.positive?
        raise ValidationError, "You don't have #{money_text(cur, amount)}." if eco.carried(c, cur) < amount

        eco.atomic { eco.pay(from: c, to: treasury_account(h), cur: cur, amount: amount, type: "payment", fee: false, by: c, meta: { "for" => "territory_treasury", "territory" => h.id }) }
        history!(h, "treasury_in", by: actor_ref(c), amount: amount, currency: cur)
        dirty!(h)
        publish(:territory_treasury_changed, territory: h.id, amount: amount, currency: cur, by: c)
        treasury_balance(h, cur)
      end

      def withdraw!(c, h, amount, cur = nil)
        raise ValidationError, "You don't govern #{h.name}." unless authority?(c, h) || staff?(c)

        eco = @engine.economy
        cur ||= eco.default_currency(c.room)
        amount = amount.to_i
        raise ValidationError, "Take out a whole amount." unless amount.positive?
        raise ValidationError, "The treasury holds #{money_text(cur, treasury_balance(h, cur))}." if treasury_balance(h, cur) < amount

        eco.atomic { eco.pay(from: treasury_account(h), to: c, cur: cur, amount: amount, type: "payment", fee: false, by: c, meta: { "for" => "territory_treasury", "territory" => h.id }) }
        history!(h, "treasury_out", by: actor_ref(c), amount: amount, currency: cur)
        dirty!(h)
        publish(:territory_treasury_changed, territory: h.id, amount: -amount, currency: cur, by: c)
        treasury_balance(h, cur)
      end

      # -- statistics --------------------------------------------------------------------------------

      def adjust_stat!(h, stat, delta, reason: nil, by: nil)
        stat = stat.to_s
        raise ValidationError, "A statistic is an id." unless Gear::ID.match?(stat)

        before = h.stat(stat)
        after = (before + delta.to_f).clamp(0.0, policy("stat_max").to_f)
        return after if (after - before).abs < 1e-9

        (h.st["stats"] ||= {})[stat] = after.round(4)
        dirty!(h)
        if stat == "influence"
          publish(:territory_influence_changed, territory: h.id, from: before, to: after, reason: reason&.to_s, by: by)
        end
        publish(:territory_stat_changed, territory: h.id, stat: stat, from: before, to: after, reason: reason&.to_s, by: by)
        after
      end

      def set_stat!(h, stat, value, reason: nil, by: nil) = adjust_stat!(h, stat, value.to_f - h.stat(stat), reason: reason, by: by)

      # The territory events change statistics by: the type's and the
      # territory's "rules" ({on: event, stat:, amount:} or {on:, rule:}).
      def rule_events
        evs = Set.new
        (@defs.all(:type).values + @defs.all(:territory).values).each { |d| Array(d["rules"]).each { |r| evs << r["on"].to_s } }
        evs
      end

      def apply_rules(name, e)
        h = holding_of_event(e) or return
        list = Array(h.type&.[]("rules")) + Array(h.defn&.[]("rules"))
        list.each do |r|
          next unless r["on"].to_s == name.to_s

          if r["rule"]
            hook = @defs.hooks[:rules][r["rule"].to_s] or next
            v = guarded("territory_rule #{r['rule']}") { hook.call(h, e, api) }
            v.each { |s, d| adjust_stat!(h, s, d.to_f, reason: name) if Gear::ID.match?(s.to_s) } if v.is_a?(Hash)
          else
            adjust_stat!(h, r["stat"], r["amount"].to_f, reason: name)
          end
        end
      end

      def holding_of_event(e)
        if (t = e[:territory])
          return holding(t)
        end

        room = e[:room]
        room = world.room(room) if room.is_a?(String)
        room ||= [e[:character], e[:actor]].find { |a| a.respond_to?(:room) }&.room
        room && innermost(room)
      end

      # -- the sweep ---------------------------------------------------------------------------------

      def sweep!(at = now)
        return unless active?

        @holdings.each_value do |h|
          guarded("territory sweep #{h.id}") do
            settle_pending!(h, at) if h.state == "pending"
            settle_upkeep!(h, at)
            if (o = h.st["offer"]) && o["until"].to_f <= at
              h.st.delete("offer")
              dirty!(h)
            end
            dirty!(h) if prune_permits!(h)
            prune_quota!(h, at)
          end
        end
        @global["hb"] = at.round
        dirty_global!
      end

      # Time the game was down: due times move on by it (see above).
      def catch_up_downtime!
        hb = @global["hb"].to_f
        t = now
        @global["hb"] = t.round
        return if hb <= 0 || policy("downtime_upkeep")

        gap = t - hb
        return if gap <= [policy("sweep").to_f * 2, 120].max

        @holdings.each_value do |h|
          changed = false
          if (up = h.st["upkeep"]) && up["due"]
            up["due"] = (up["due"].to_f + gap).round
            changed = true
          end
          if (p = h.st["pending"])
            p["until"] = (p["until"].to_f + gap).round
            changed = true
          end
          dirty!(h) if changed
        end
        Log.info("territory: #{(gap / 3600).round(2)} hours of downtime: upkeep and claims moved on")
        dirty_global!
      end

      def prune_quota!(h, at)
        q = h.st["quota"] or return
        win = policy("quota_window").to_f
        n = q.size
        q.reject! { |_, (start, _)| at - start.to_f >= win }
        h.st.delete("quota") if q.empty?
        dirty!(h) if q.size != n
      end
    end
  end
end
