# frozen_string_literal: true

module YamiMUD
  module Property
    # Leases (mixed into Property::System). Docs: docs/PROPERTY.md#leases.
    #
    # Whoever manages a property (its owners, or a manager) offers a lease
    # to a character, a faction, an organisation or a business: rent each
    # period, a security deposit (in periods' rent), a number of periods
    # (0: until ended), grace for late rent, a late fee, renewal, and
    # whether it may be sublet. Accepting pays the deposit (into escrow)
    # and the first period's rent (into the property's account). The sweep
    # collects each period's rent exactly once (an operation id per
    # period), from the tenant's purse even while they are offline. Rent
    # unpaid after its grace counts as arrears (with the late fee owed);
    # after evict_after periods in arrears the lease ends: an eviction.
    #
    # When a lease ends (expired, given up, ended by the owners after
    # arrears, or evicted) the deposit, less what is owed, goes back to the
    # tenant, those of the tenant's side who are inside are shown out, and
    # their belongings stay where they are, held for them: nothing is
    # destroyed, and they reclaim it from anywhere ('property reclaim').
    module Leasing
      def template_for(p, id = nil)
        id ||= p["lease"]
        id && @defs.get(:lease, id)
      end

      def lease_terms(p, template: nil, rent: nil, period: nil, periods: nil, deposit: nil)
        t = template_for(p, template)
        {
          "rent" => (rent || p["rent"] || 0).to_f.ceil, "period" => (period || t&.[]("period") || 24).to_f,
          "periods" => (periods || t&.[]("periods") || 0).to_i, "deposit" => (deposit || t&.[]("deposit") || 1).to_f,
          "grace" => (t&.[]("grace") || 24).to_f, "late_fee" => (t&.[]("late_fee") || 0).to_f.ceil,
          "renew" => t ? t["renew"] == true : false, "sublease" => t ? t["sublease"] == true : false,
          "evict_after" => (t&.[]("evict_after") || 2).to_i, "template" => t&.id
        }
      end

      # The lease c governs: the property's (owners and managers), or a
      # sublease (its tenant, when subletting is allowed).
      def offer_lease!(c, p, to, **terms)
        to = Territory.controller!(to, "the tenant")
        if p.leased?
          l = p.st["lease"]
          raise ValidationError, "#{p.name} is leased already." unless lease_member?(c, l) && acts_for?(c, l["tenant"])
          raise ValidationError, "The lease of #{p.name} doesn't allow subletting." unless l["sublease"]
          raise ValidationError, "#{p.name} is sublet already." if l["sub"]

          sub = true
        else
          require!(c, p, "tenants")
          raise ValidationError, "Nobody owns #{p.name}." unless p.owned?

          sub = false
        end
        t = lease_terms(p, **terms)
        raise ValidationError, "Rent is a whole amount." if t["rent"].negative?

        t.merge!("to" => to, "by" => c.id, "bn" => c.name, "currency" => currency(p), "sub" => sub, "until" => (now + (policy("offer_hours").to_f * 3600)).round)
        t["parent"] = p.st["lease"]["id"] if sub
        p.st["lease_offer"] = t
        history!(p, sub ? "sublease_offered" : "lease_offered", by: actor_ref(c), to: to, rent: t["rent"])
        dirty!(p)
        publish(:property_lease_offered, property: p.id, to: to, rent: t["rent"], by: c, sublease: sub)
        t
      end

      def accept_lease!(c, p)
        active!
        o = p.st["lease_offer"] or raise ValidationError, "Nobody has offered you a lease of #{p.name}."
        if o["until"].to_f <= now
          p.st.delete("lease_offer")
          dirty!(p)
          raise ValidationError, "The offer has run out."
        end
        raise ValidationError, "That lease isn't offered to you." unless acts_for?(c, o["to"])
        if (why = lease_offer_refusal(p, o))
          void_offer!(p, "lease_offer", why)
          raise ValidationError, "The lease of #{p.name} offered to you is no longer valid: #{why}."
        end

        cur = o["currency"]
        from = payer_of(o["to"])
        deposit = (o["rent"] * o["deposit"]).ceil
        first = o["rent"]
        raise ValidationError, "You need #{money(cur, deposit + first)} (deposit and the first rent)." unless can_pay?(from, cur, deposit + first)

        parent = o["sub"] ? p.st["lease"] : nil
        to_rent = parent ? payer_of(parent["tenant"]) : account(p)
        id = "#{p.id}:#{now.to_i.to_s(36)}#{p.st['ops'].to_i}"
        op = op_id(p, "lease")
        lease = { "id" => id, "tenant" => o["to"], "by" => c.id, "rent" => first, "currency" => cur, "period" => o["period"],
                  "periods" => o["periods"], "paid" => 1, "deposit" => deposit, "grace" => o["grace"], "late_fee" => o["late_fee"],
                  "owed" => 0, "arrears" => 0, "renew" => o["renew"], "sublease" => o["sublease"], "evict_after" => o["evict_after"], "since" => now.round,
                  "next" => (now + (o["period"] * 3600)).round, "template" => o["template"] }
        unit(p) do
          eco.pay(from: from, to: escrow, cur: cur, amount: deposit, type: "payment", fee: false, op: "#{op}:deposit", meta: { "for" => "property_deposit", "property" => p.id }) if deposit.positive?
          eco.pay(from: from, to: to_rent, cur: cur, amount: first, type: "payment", fee: false, op: "#{op}:rent1", meta: { "for" => "property_rent", "property" => p.id }) if first.positive?
          p.st.delete("lease_offer")
          parent ? parent["sub"] = lease : p.st["lease"] = lease
          statement!(p, parent ? "sublease_rent" : "rent", first, cur, from: o["to"]) if first.positive?
          history!(p, parent ? "sublet" : "leased", by: actor_ref(c), to: o["to"], rent: first, deposit: deposit)
          dirty!(p)
        end
        publish(:property_leased, property: p.id, tenant: o["to"], rent: first, deposit: deposit, sublease: !parent.nil?, by: c)
        lease
      end

      # Why a lease offer can no longer be accepted (nil: it can). Whoever
      # made it must still have the authority (online, or as saved); a
      # lease offer needs the property owned and not leased; a sublease
      # offer needs the very lease it was made under, still sublettable
      # and not sublet, and its maker still acting for that lease's tenant.
      def lease_offer_refusal(p, o)
        if o["sub"]
          l = p.st["lease"]
          return "the lease it was made under has ended" unless l && (o["parent"].nil? || l["id"] == o["parent"])
          return "that lease may no longer be sublet" unless l["sublease"]
          return "#{p.name} is sublet already" if l["sub"]

          by = character_for(o["by"], o["bn"])
          return "whoever offered it no longer holds the lease" unless by && acts_for?(by, l["tenant"])
        else
          return "#{p.name} is leased already" if p.leased?
          return "nobody owns #{p.name}" unless p.owned?
          return "whoever offered it may no longer let #{p.name}" unless still_allowed?(o["by"], o["bn"], p, "tenants")
        end
        nil
      end

      # The rent of one lease (or its sublease) worked out to now.
      def settle_lease!(p, l, parent = nil, at = now)
        max = policy("max_catchup").to_i
        n = 0
        while l["next"].to_f <= at && n < max
          n += 1
          num = l["paid"].to_i + 1
          op = "property:#{p.id}:rent:#{l['id']}:#{num}"
          from = payer_of(l["tenant"])
          to = parent ? payer_of(parent["tenant"]) : account(p)
          amount = l["rent"].to_i + l["owed"].to_i
          if eco.ledger.op_seen?(op) || amount.zero? || can_pay?(from, l["currency"], amount)
            unless eco.ledger.op_seen?(op) || amount.zero?
              unit(p) do
                eco.pay(from: from, to: to, cur: l["currency"], amount: amount, type: "payment", fee: false, op: op, meta: { "for" => "property_rent", "property" => p.id })
                statement!(p, parent ? "sublease_rent" : "rent", amount, l["currency"], from: l["tenant"], period: num)
              end
            end
            l["paid"] = num
            l["owed"] = 0
            l["arrears"] = 0
            l["next"] = l["next"].to_f.round + (l["period"].to_f * 3600).round
            l.delete("warned")
            publish(:property_rent_paid, property: p.id, tenant: l["tenant"], amount: amount, period: num)
            if l["periods"].to_i.positive? && l["paid"].to_i >= l["periods"].to_i
              if l["renew"]
                l["paid"] = 0
                history!(p, "renewed", to: l["tenant"])
                publish(:property_lease_renewed, property: p.id, tenant: l["tenant"])
              else
                dirty!(p)
                return end_lease!(p, "expired", parent: parent)
              end
            end
            dirty!(p)
          elsif at >= l["next"].to_f + (l["grace"].to_f * 3600)
            l["arrears"] = l["arrears"].to_i + 1
            l["owed"] = l["owed"].to_i + l["late_fee"].to_i
            l["next"] = l["next"].to_f.round + (l["period"].to_f * 3600).round
            l["owed"] += l["rent"].to_i # (this period's rent, still owed)
            l["paid"] = num # (the period has passed, paid or not)
            history!(p, "rent_late", to: l["tenant"], arrears: l["arrears"])
            dirty!(p)
            publish(:property_rent_late, property: p.id, tenant: l["tenant"], arrears: l["arrears"], owed: l["owed"])
            return end_lease!(p, "evicted", parent: parent) if l["arrears"] >= l["evict_after"].to_i
            return end_lease!(p, "expired", parent: parent) if l["periods"].to_i.positive? && l["paid"].to_i >= l["periods"].to_i && !l["renew"]
          else
            unless l["warned"] == l["next"]
              l["warned"] = l["next"]
              dirty!(p)
              publish(:property_rent_due, property: p.id, tenant: l["tenant"], amount: amount)
            end
            break
          end
        end
        settle_lease!(p, l["sub"], l, at) if l["sub"] && p.st["lease"]
      end

      # Ends a lease: deposit back less what is owed, the tenant's side
      # shown out, their belongings held for them.
      def end_lease!(p, why, parent: nil, by: nil)
        l = parent ? parent["sub"] : p.st["lease"]
        return nil unless l

        unit(p) { finish_lease!(p, l, why, parent: parent, by: by) }
      end

      def finish_lease!(p, l, why, parent:, by:)
        end_lease!(p, why, parent: l, by: by) if l["sub"] # (a sublease ends with its lease)
        cur = l["currency"]
        refund = [l["deposit"].to_i - l["owed"].to_i, 0].max
        keep = l["deposit"].to_i - refund
        op = "property:#{p.id}:lease_end:#{l['id']}"
        # (the economy never takes an operation twice: a lease ended again pays nothing again)
        if refund.positive?
          eco.pay(from: escrow, to: payee_of(l["tenant"]), cur: cur, amount: refund, type: "payment", fee: false, op: "#{op}:refund",
                  meta: { "for" => "property_deposit_refund", "property" => p.id })
        end
        if keep.positive?
          to = parent ? payee_of(parent["tenant"]) : account(p)
          eco.pay(from: escrow, to: to, cur: cur, amount: keep, type: "payment", fee: false, op: "#{op}:keep",
                  meta: { "for" => "property_deposit_kept", "property" => p.id })
        end
        statement!(p, "deposit_kept", keep, cur, from: l["tenant"]) if keep.positive?
        parent ? parent.delete("sub") : p.st.delete("lease")
        tenants = world.players.select { |ch| lease_member?(ch, l) }
        held = hold_departed!(p, "lease #{why}")
        show_out!(p, tenants)
        history!(p, "lease_#{why}", by: actor_ref(by), to: l["tenant"], refund: refund, kept: keep, held: held)
        dirty!(p)
        publish(:property_lease_expired, property: p.id, tenant: l["tenant"], reason: why, refund: refund, sublease: !parent.nil?)
        publish(:property_evicted, property: p.id, tenant: l["tenant"]) if why == "evicted"
        nil
      end

      # Those who may no longer be there go out by the front door.
      # Where people go when a property has no way out to show them (policy recovery_room).
      def recovery_room = (r = policy("recovery_room")) && world.room(r.to_s)

      def show_out!(p, chars)
        out = exterior(p) || recovery_room or return
        chars.each do |ch|
          next unless ch.room && at(ch.room).equal?(p) && !allowed?(ch, p, "enter")

          move_out!(ch, out)
          eco.after_commit { ch.send_text("You are shown out of #{p.name}.") } if ch.respond_to?(:send_text)
        end
      end

      # The tenant gives the lease up (or a sublease); the owners end it
      # when the rent is in arrears (eviction) or its term is over.
      def terminate_lease!(c, p)
        l = p.st["lease"] or raise ValidationError, "#{p.name} isn't leased."
        if l["sub"] && acts_for?(c, l["sub"]["tenant"])
          end_lease!(p, "ended", parent: l, by: c)
        elsif acts_for?(c, l["tenant"])
          end_lease!(p, "ended", by: c)
        else
          raise ValidationError, "That lease isn't yours to end."
        end
        true
      end

      def evict!(c, p)
        l = p.st["lease"] or raise ValidationError, "#{p.name} isn't leased."
        raise ValidationError, "You don't manage #{p.name}." unless (p.owners.keys.any? { |r| acts_for?(c, r) } || (p.st["roles"] || {})[c.id] == "manager") || staff?(c)
        raise ValidationError, "#{p.name}'s tenant owes nothing: a lease in good standing can't be ended early." unless l["arrears"].to_i.positive? || staff?(c)

        end_lease!(p, "evicted", by: c)
        true
      end
    end
  end
end
