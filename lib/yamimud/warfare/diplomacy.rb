# frozen_string_literal: true

module YamiMUD
  module Warfare
    # Diplomacy between factions (mixed into Warfare::System).
    #
    # Each pair of factions has one state (DIPLOMATIC_STATES or a pack's
    # war_diplomacy_state). What the territory system sees is the state's
    # relation (allied, neutral, hostile) and its agreements (trade,
    # passage, resource_sharing, non_aggression), so territorial
    # permissions, trade access, NPC reactions and combat restrictions
    # follow diplomacy without knowing about it.
    #
    # Making things better always takes both sides (a proposal, accepted);
    # one side may make things worse alone (rival, hostile) unless the
    # state says it needs a proposal. "at war" only comes from a war; while
    # one lasts, a proposal of a peaceful state is a peace offer, and
    # accepting it ends the war. Timed states (a ceasefire) lapse into
    # their `after` state. A proposal may carry terms: a payment from the
    # proposer's treasury, made in the same transaction as the acceptance.
    module Diplomacy
      RELATION_RANK = { "hostile" => 0, "neutral" => 1, "allied" => 2 }.freeze

      def pair(a, b) = [a.to_s, b.to_s].sort.join("|")

      # The state between two factions: declared (and not lapsed), then a
      # content war_relation, then neutral.
      def state_between(a, b)
        return "self" if a.to_s == b.to_s

        d = @state["diplomacy"][pair(a, b)]
        return d["state"] if d && (d["until"].nil? || d["until"].to_f > now)
        return (@defs.state(d["state"])&.[]("after") || "neutral") if d

        rel = @defs.all(:relation).values.find { |r| [r["a"], r["b"]].sort == [a.to_s, b.to_s].sort }
        rel ? rel["state"] : "neutral"
      end

      def state_def(id) = @defs.state(id) || @defs.state("neutral")
      def state_flag?(a, b, flag) = state_def(state_between(a, b))[flag] == true
      def at_war?(a, b) = state_flag?(a, b, "war")
      def hostile?(a, b) = state_def(state_between(a, b))["relation"] == "hostile"

      # -- what the territory system asks ------------------------------------------------------

      # The relation between two controllers, when both are factions this
      # system knows and their diplomacy says something; nil leaves it to
      # the territory system's own rules.
      def territory_relation(a, b)
        fa = managed_ref(a) or return nil
        fb = managed_ref(b) or return nil
        return nil if fa == fb

        known = @state["diplomacy"].key?(pair(fa, fb)) || @defs.all(:relation).values.any? { |r| [r["a"], r["b"]].sort == [fa, fb].sort }
        known ? state_def(state_between(fa, fb))["relation"] : nil
      end

      def territory_agreement?(a, b, kind)
        fa = managed_ref(a) or return false
        fb = managed_ref(b) or return false
        AGREEMENT_FLAGS.include?(kind.to_s) && state_flag?(fa, fb, kind.to_s)
      end

      def managed_ref(ref)
        kind, id = ref.to_s.split(":", 2)
        kind == "faction" && managed?(id) ? id : nil
      end

      # -- proposals --------------------------------------------------------------------------------

      def needs_consent?(from_state, to_state)
        to = state_def(to_state)
        return true if to["proposal"]

        RELATION_RANK[to["relation"].to_s].to_i > RELATION_RANK[state_def(from_state)["relation"].to_s].to_i
      end

      # A faction proposes (or declares, where it needs no consent) a state
      # with another. Returns the proposal or the new state.
      def propose!(by, f, other, state_id, hours: nil, pay: nil)
        active!
        may!(by, f, "diplomacy")
        raise ValidationError, "That is #{f['name']} itself." if f["id"] == other["id"]

        s = @defs.find(:state, state_id) or raise ValidationError, "Diplomatic states: #{@defs.ids(:state).reject { |x| @defs.state(x)['war'] }.join(', ')}."
        raise ValidationError, "A war is declared ('war declare'), not proposed." if s["war"]

        cur = state_between(f["id"], other["id"])
        raise ValidationError, "#{f['name']} and #{other['name']} are already #{state_def(cur).name.downcase}." if cur == s.id

        live = live_war_between(f["id"], other["id"])
        if live && s["relation"] == "hostile"
          raise ValidationError, "#{f['name']} and #{other['name']} are at war already."
        end
        if (why = hook_refusal(:protections, f, other, "diplomacy:#{s.id}"))
          raise ValidationError, why
        end

        if live.nil? && !needs_consent?(cur, s.id)
          set_state!(f["id"], other["id"], s.id, by: by, hours: hours)
          return { "state" => s.id }
        end
        terms = {}
        terms["pay"] = Warfare.money!(pay, "pay") if pay.is_a?(Hash) && pay["amount"].to_f.positive?
        @state["proposals"].each_value do |p|
          raise ValidationError, "#{f['name']} already has that proposal before #{other['name']}." if p["from"] == f["id"] && p["to"] == other["id"] && p["state"] == s.id
        end
        id = next_id("p")
        prop = { "id" => id, "from" => f["id"], "to" => other["id"], "state" => s.id, "hours" => hours&.to_f, "by" => by.name,
                 "t" => now.round, "until" => (now + (policy("proposal_hours").to_f * 3600)).round, "war" => live&.[]("id"),
                 "terms" => terms }.compact
        @state["proposals"][id] = prop
        state_dirty!
        audit!(:diplomacy_proposed, by: by, faction: f["id"], other: other["id"], state: s.id, proposal: id)
        publish(:war_diplomacy_proposed, proposal: id, from: f["id"], to: other["id"], state: s.id, by: by, war: live&.[]("id"))
        tell_members(other, "#{f['name']} proposes #{s.name.downcase} ('diplomacy accept #{id}').", perm: "diplomacy")
        prop
      end

      def proposal!(id) = @state["proposals"][id.to_s] || raise(ValidationError, "There is no proposal #{id}.")

      # Accepts a proposal. Everything is checked first (the factions, the
      # time, a war begun since, the protection hooks, the treasury for
      # paid terms); a refusal changes nothing: no money moves and the
      # proposal stays. The payment and the new state are one unit: if
      # the state cannot be set, the payment is undone.
      def accept_proposal!(by, id)
        p = proposal!(id)
        to = faction(p["to"]) or raise ValidationError, "That faction is gone."
        may!(by, to, "diplomacy")
        if (why = treaty_refusal(p))
          raise ValidationError, why
        end

        pay = p.dig("terms", "pay")
        w = p["war"] && @wars[p["war"]]
        w = nil unless w && live_war?(w)
        why = "#{faction_name(p['from'])} and #{faction_name(p['to'])} agreed to #{state_def(p['state']).name.downcase}"
        # (the payment and the war's end or the new state are one unit: a
        # failure anywhere in it puts the war and the diplomacy back as they
        # were and rolls the payment back; its news, and what follows the
        # end of a war, come only once it holds)
        apply = lambda do
          pay_between!(p["from"], p["to"], pay, op: "warfare:treaty:#{p['id']}") if pay
          if w
            close_war!(w, outcome: "peace", winner: nil, why: why, peace_state: p["state"], peace_hours: p["hours"])
          else
            set_state!(p["from"], p["to"], p["state"], by: by, hours: p["hours"])
          end
        end
        war_unit(w) { pay ? @engine.economy.atomic(&apply) : apply.call }
        @state["proposals"].delete(p["id"])
        finish_war!(w, outcome: "peace", winner: nil, why: why) if w
        audit!(:diplomacy_accepted, by: by, faction: p["to"], other: p["from"], state: p["state"], proposal: p["id"])
        state_dirty!
        p
      end

      # Why a proposal cannot be accepted now (nil when it can).
      def treaty_refusal(p)
        from = faction(p["from"]) or return "That faction is gone."
        to = faction(p["to"]) or return "That faction is gone."
        return "That proposal has lapsed." if p["until"].to_f <= now
        return "That proposal names a state that no longer exists." unless @defs.state(p["state"])

        live = live_war_between(p["from"], p["to"])
        war = p["war"] && @wars[p["war"]]
        if live && !(war && live_war?(war))
          # a proposal made before this war: only a peace offer for the war itself ends it
          return "#{from['name']} and #{to['name']} are at war now: that proposal no longer stands (offer peace)."
        end
        if (why = hook_refusal(:protections, from, to, "diplomacy:#{p['state']}"))
          return why
        end

        pay = p.dig("terms", "pay") or return nil
        eco = @engine.economy
        return "Paid terms need the economy." unless eco&.respond_to?(:ledger)

        amount = pay["amount"].to_f.ceil
        op = "warfare:treaty:#{p['id']}"
        return nil if !amount.positive? || eco.ledger.op_seen?(op)

        cur = (pay["currency"] || eco.default_currency(nil)).to_s
        return nil if eco.ledger.available(treasury_account(p["from"]), cur) >= amount

        "#{from['name']}'s treasury lacks #{eco.fmt(cur, amount)}."
      end

      def reject_proposal!(by, id)
        p = proposal!(id)
        to = faction(p["to"]) or raise ValidationError, "That faction is gone."
        may!(by, to, "diplomacy")
        @state["proposals"].delete(p["id"])
        state_dirty!
        publish(:war_diplomacy_rejected, proposal: p["id"], from: p["from"], to: p["to"], state: p["state"], by: by)
        p
      end

      def cancel_proposal!(by, id)
        p = proposal!(id)
        from = faction(p["from"]) or raise ValidationError, "That faction is gone."
        may!(by, from, "diplomacy")
        @state["proposals"].delete(p["id"])
        state_dirty!
        publish(:war_diplomacy_cancelled, proposal: p["id"], from: p["from"], to: p["to"], state: p["state"], by: by)
        p
      end

      def proposals_for(fid) = @state["proposals"].values.select { |p| [p["from"], p["to"]].include?(fid.to_s) }

      # Sets a state between two factions (a vassal's `directed` state
      # remembers who is whose).
      # (while a war between the two is being fought, only the war's own
      # state stands: anything else is refused; peace comes from ending it)
      def set_state!(a, b, state_id, by: nil, hours: nil, war: nil)
        s = state_def(state_id)
        if !s["war"] && (lw = live_war_between(a, b))
          raise ValidationError, "#{faction_name(a)} and #{faction_name(b)} are at war (#{lw['name']}): only peace ends it."
        end
        before = state_between(a, b)
        hours = (hours || s["hours"])&.to_f
        rec = { "state" => s.id, "since" => now.round, "by" => actor_ref(by), "war" => war,
                "until" => hours&.positive? ? (now + (hours * 3600)).round : nil }
        rec["from"] = a.to_s if s["directed"]
        @state["diplomacy"][pair(a, b)] = rec.compact
        state_dirty!
        unless before == s.id
          after_commit do
            audit!(:diplomacy_changed, by: by, faction: a.to_s, other: b.to_s, from: before, to: s.id)
            publish(:war_diplomacy_changed, a: a.to_s, b: b.to_s, from: before, to: s.id, by: by)
            [a, b].each { |fid| (f = faction(fid)) && faction_history!(f, "diplomacy", other: (fid == a ? b : a).to_s, from: before, to: s.id) }
          end
        end
        s.id
      end

      # A payment between treasuries (treaty terms, reparations, penalties):
      # all or nothing, at most once per op.
      def pay_between!(from_fid, to_fid, cost, op:)
        eco = @engine.economy
        amount = cost["amount"].to_f.ceil
        return 0 unless amount.positive?

        cur = (cost["currency"] || eco.default_currency(nil)).to_s
        return amount if eco.ledger.op_seen?(op)

        src = treasury_account(from_fid)
        raise ValidationError, "#{faction_name(from_fid)}'s treasury lacks #{eco.fmt(cur, amount)}." if eco.ledger.available(src, cur) < amount

        eco.atomic do
          eco.pay(from: src, to: treasury_account(to_fid), cur: cur, amount: amount, type: "payment", fee: false, op: op,
                  meta: { "for" => "war_treaty", "from" => from_fid, "to" => to_fid })
        end
        amount
      end

      # Lapsed proposals go; lapsed states fall into their `after` state.
      def diplomacy_tick!
        t = now
        gone = @state["proposals"].select { |_, p| p["until"].to_f <= t }
        gone.each do |id, p|
          @state["proposals"].delete(id)
          publish(:war_diplomacy_expired, proposal: id, from: p["from"], to: p["to"], state: p["state"])
        end
        @state["diplomacy"].each do |key, d|
          next unless d["until"] && d["until"].to_f <= t

          a, b = key.split("|")
          next if live_war_between(a, b)

          after = state_def(d["state"])["after"] || "neutral"
          set_state!(a, b, after, by: "lapsed")
        end
        state_dirty! unless gone.empty?
      end
    end
  end
end
