# frozen_string_literal: true

module YamiMUD
  module Property
    # Taxes, maintenance, services, finances and the sweep (mixed into
    # Property::System). Docs: docs/PROPERTY.md#taxes-and-maintenance.
    #
    # Charges are paid from the property's own account (rent comes in
    # there; owners and managers pay in and take out): its tax ("amount",
    # or "rate" percent of its appraisal, to its territory's treasury by
    # default), its maintenance (out of the economy by default) and each
    # service it has (utilities, insurance, business fees: to a named
    # treasury). Each is due every "every" hours; unpaid after "grace", the
    # period has failed: its failures apply (the property's condition
    # falls, which lowers its value) and the next period is due. Owners of
    # an exempt kind (a government, a faction) pay no such charge.
    # Insurance (a service with "covers") pays a failed maintenance charge
    # from its treasury.
    #
    # One sweep works out every property (pending jobs, auctions, offers,
    # rent, charges); a property is worked out when looked at too. Each
    # period is paid once (its own operation id), and time the game was
    # down moves due times on by its length instead of charging for it.
    module Upkeep
      CHARGES = %w[tax maintenance].freeze

      def charge_spec(p, name)
        if name.start_with?("svc:")
          s = @defs.get(:service, name.delete_prefix("svc:")) or return nil
          return { "amount" => s["amount"], "currency" => s["currency"], "every" => s["every"] || 24, "grace" => 24, "to" => s["to"] || "none",
                   "service" => s.id, "kind" => s["kind"] }
        end
        base = p.type[name]
        own = p.defn[name]
        spec = own ? (base || {}).merge(own) : base
        return nil unless spec && !spec.empty?

        { "every" => 24.0, "grace" => 24.0, "to" => name == "tax" ? "territory" : "none" }.merge(spec)
      end

      def charge_names(p)
        CHARGES.select { |n| charge_spec(p, n) } + (Array(p.type["services"]) | Array(p.defn["services"])).map { |s| "svc:#{s}" }
      end

      def appraisal(p)
        base = (p.defn["appraisal"] || p.defn["price"] || p.type["appraisal"] || p.type["price"] || 0).to_f
        factor = (current_tier(p)&.[]("value") || 1).to_f
        (base * factor * p.condition / 100.0).round
      end

      def charge_amount(p, spec)
        spec["rate"] ? (appraisal(p) * spec["rate"].to_f / 100.0).ceil : spec["amount"].to_f.ceil
      end

      def exempt?(p, spec)
        kinds = Array(spec["exempt"]).map(&:to_s)
        !kinds.empty? && p.owned? && p.owners.keys.all? { |r| kinds.include?(r.split(":", 2).first) }
      end

      # Works out one charge up to now.
      def settle_charge!(p, name, at = now)
        spec = charge_spec(p, name) or return
        return unless p.owned?

        ch = ((p.st["charges"] ||= {})[name] ||= {})
        every = spec["every"].to_f * 3600
        ch["due"] ||= (at + every).round
        n = 0
        while ch["due"].to_f <= at && n < policy("max_catchup").to_i
          n += 1
          num = ch["n"].to_i + 1
          op = "property:#{p.id}:#{name}:#{num}:#{p.st['since']}"
          amount = exempt?(p, spec) ? 0 : charge_amount(p, spec)
          cur = currency(p, spec["currency"])
          if amount.zero? || eco.ledger.op_seen?(op) || balance(p, cur) >= amount
            unless amount.zero? || eco.ledger.op_seen?(op)
              to = destination(p, spec["to"])
              unit(p) do
                to ? eco.pay(from: account(p), to: to, cur: cur, amount: amount, type: "payment", fee: false, op: op, meta: { "for" => "property_#{name}", "property" => p.id })
                   : eco.destroy(from: account(p), cur: cur, amount: amount, sink: "property_#{name}", op: op, meta: { "property" => p.id })
                statement!(p, name, -amount, cur, period: num)
              end
            end
            ch["n"] = num
            ch["arrears"] = 0
            ch["due"] = ch["due"].to_f.round + every.round
            ch.delete("warned")
            publish(name == "tax" ? :property_tax_paid : :property_charge_paid, property: p.id, charge: name, amount: amount, currency: cur, period: num)
            dirty!(p)
          elsif at >= ch["due"].to_f + (spec["grace"].to_f * 3600)
            covered = name == "maintenance" && insure!(p, amount, cur, op)
            ch["n"] = num
            ch["due"] = ch["due"].to_f.round + every.round
            if covered
              statement!(p, "maintenance_insured", -amount, cur, period: num)
              ch["arrears"] = 0
            else
              ch["arrears"] = ch["arrears"].to_i + 1
              f = spec["failures"] || {}
              p.st["condition"] = (p.condition + f["condition"].to_f).clamp(0.0, 100.0) if f["condition"]
              history!(p, "#{name}_failed", arrears: ch["arrears"], amount: amount)
              publish(name == "maintenance" ? :property_maintenance_failed : :property_charge_failed, property: p.id, charge: name, arrears: ch["arrears"],
                                                                                                    amount: amount)
            end
            dirty!(p)
          else
            unless ch["warned"] == ch["due"]
              ch["warned"] = ch["due"]
              dirty!(p)
              publish(:property_charge_due, property: p.id, charge: name, amount: amount, due: ch["due"])
            end
            break
          end
        end
      end

      # An insurance service in good standing pays a failed maintenance
      # charge from its treasury.
      def insure!(p, amount, cur, op)
        names = charge_names(p).select { |n| n.start_with?("svc:") }
        names.each do |n|
          s = @defs.get(:service, n.delete_prefix("svc:")) or next
          next unless s["kind"] == "insurance" && amount <= s["covers"].to_f && s["to"]
          next unless ((p.st["charges"] || {})[n] || {})["arrears"].to_i.zero?

          insurer = eco.treasury!(eco.treasury_id(s["to"]))
          next unless eco.ledger.available(insurer, cur) >= amount

          eco.atomic do
            eco.destroy(from: insurer, cur: cur, amount: amount, sink: "property_maintenance", op: "#{op}:insured", meta: { "property" => p.id })
          end
          return true
        end
        false
      end

      # -- the account ---------------------------------------------------------------------------------

      def deposit!(c, p, amount, cur = nil)
        cur = currency(p, cur)
        amount = amount.to_i
        raise ValidationError, "Pay in a whole amount." unless amount.positive?
        raise ValidationError, "You don't have #{money(cur, amount)}." unless can_pay?(c, cur, amount)

        unit(p) do
          eco.pay(from: c, to: account(p), cur: cur, amount: amount, type: "payment", fee: false, by: c, op: op_id(p, "in"), meta: { "for" => "property_account" })
          statement!(p, "paid_in", amount, cur, by: c.id)
          dirty!(p)
        end
        balance(p, cur)
      end

      def withdraw!(c, p, amount, cur = nil)
        require!(c, p, "finances")
        cur = currency(p, cur)
        amount = amount.to_i
        raise ValidationError, "Take out a whole amount." unless amount.positive?
        raise ValidationError, "#{p.name}'s account holds #{money(cur, balance(p, cur))}." if balance(p, cur) < amount

        unit(p) do
          eco.pay(from: account(p), to: c, cur: cur, amount: amount, type: "payment", fee: false, by: c, op: op_id(p, "out"), meta: { "for" => "property_account" })
          statement!(p, "taken_out", -amount, cur, by: c.id)
          history!(p, "withdrawn", by: actor_ref(c), amount: amount)
          dirty!(p)
        end
        balance(p, cur)
      end

      # -- the sweep -------------------------------------------------------------------------------------

      def settle!(p, at = now)
        settle_jobs!(p, at)
        settle_auction!(p, at)
        if (o = p.st["offer"]) && o["until"].to_f <= at
          p.st.delete("offer")
          dirty!(p)
        end
        if (o = p.st["lease_offer"]) && o["until"].to_f <= at
          p.st.delete("lease_offer")
          dirty!(p)
        end
        settle_lease!(p, p.st["lease"], nil, at) if p.st["lease"]
        charge_names(p).each { |n| settle_charge!(p, n, at) }
        prune_guests!(p, at)
      end

      def prune_guests!(p, at)
        changed = false
        %w[guests code_ok].each do |k|
          h = p.st[k] or next
          n = h.size
          h.reject! { |_, u| !u.to_f.zero? && u.to_f <= at }
          changed ||= h.size != n
        end
        dirty!(p) if changed
      end

      def sweep!(at = now)
        return unless active?

        @estates.each_value { |p| guarded("property sweep #{p.id}") { settle!(p, at) } }
        @global["hb"] = at.round
        dirty_global!
      end

      def catch_up_downtime!
        hb = @global["hb"].to_f
        t = now
        @global["hb"] = t.round
        return if hb <= 0 || policy("downtime_charges")

        gap = t - hb
        return if gap <= [policy("sweep").to_f * 2, 120].max

        shift = ->(h, k) { h[k] = (h[k].to_f + gap).round if h && h[k] }
        @estates.each_value do |p|
          (p.st["charges"] || {}).each_value { |ch| shift.(ch, "due") }
          if (l = p.st["lease"])
            shift.(l, "next")
            shift.(l["sub"], "next")
          end
          shift.(p.st["auction"], "ends")
          Array(p.st["jobs"]).each { |j| shift.(j, "ends") }
          dirty!(p)
        end
        Log.info("property: #{(gap / 3600).round(2)} hours of downtime: charges, rent, auctions and work moved on")
        dirty_global!
      end
    end
  end
end
