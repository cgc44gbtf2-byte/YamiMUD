# frozen_string_literal: true

module YamiMUD
  module Warfare
    # Objectives, capture and siege (mixed into Warfare::System).
    #
    # An objective is a room (a capture point, a command post, a gate...)
    # with a state: neutral, contested, capturing, controlled, disabled
    # (a breached structure), recovering (just taken: it can't change hands
    # again yet) or protected (never taken: a safe room, a protected
    # territory, or the objective's own setting). States persist.
    #
    # Only objectives of wars being fought are looked at, once per tick
    # (no world-wide scan): who is in the objective's room, from which
    # side. Being there is not enough by itself: the objective's
    # requirements must hold (occupation, interaction through `war
    # capture`, combat - no defenders left and its structure breached -,
    # delivery of supplies, or a pack's condition), and progress builds at
    # a rate from presence, defenders, structures, supplies, the
    # territory's stability, population balance and the time held
    # (Capture#rate, or a pack's war_capture_formula).
    #
    # A territory changes hands through the territory system
    # (set_controller!, method "conquest", then "occupied") once a side has
    # held every objective that holds it for the rule's capture duration;
    # its first holder taking them back liberates it. Walking in takes
    # nothing. Property inside stays its owners'.
    module Objectives
      def objective_def(id) = @defs.objective(id) || structure_def(id)
      # The objectives a war fights over: those in its list that no war
      # declared before it holds (one objective, one war at a time).
      def objectives_in(w)
        Array(w["objectives"]).filter_map do |o|
          d = objective_def(o) or next
          owner_war = war_for_objective(o)
          d if owner_war.nil? || owner_war.equal?(w)
        end
      end

      # A war over: its objectives keep their holders, and lose everything
      # that belonged to its fighting (progress, a capture under way,
      # deliveries, who was working them).
      def release_objectives!(w)
        Array(w["objectives"]).each do |o|
          st = @state["objectives"][o] or next
          next if live_wars.any? { |x| !x.equal?(w) && Array(x["objectives"]).include?(o) }

          st["progress"] = 0.0
          %w[capturer interacting blocked delivered].each { |k| st.delete(k) }
          st["state"] = st["owner"] ? "controlled" : "neutral" if %w[contested capturing].include?(st["state"])
        end
        (w["pending_territories"] || {}).clear
        state_dirty!
      end

      def objective_state(id)
        @state["objectives"][id.to_s] ||= fresh_objective(objective_def(id))
      end

      def fresh_objective(d)
        return { "state" => "neutral", "progress" => 0.0 } unless d

        owner = d["owner"]&.to_s
        if owner.nil? && d["territory"] && (h = territories.holding(d["territory"].to_s)) && (fid = managed_ref(h.controller))
          owner = fid
        end
        dur = d["durability"].to_i
        { "state" => owner ? "controlled" : "neutral", "owner" => owner, "progress" => 0.0, "durability" => dur, "max" => dur,
          "since" => now.round }.compact
      end

      def objective_room(d) = d && world&.room(d["room"].to_s)

      def objective_protected?(d)
        return true if d["protected"]

        room = objective_room(d)
        return true if room && (room.flag?(protection("safe_flag").to_s) || room.flag?("safe"))
        return true if protection("protected_territories") && d["territory"] && territories.holding(d["territory"].to_s)&.state == "protected"

        false
      end

      # Rooms -> objective ids (rebuilt when definitions change).
      def reindex_objectives!
        @obj_rooms = {}
        (@defs.all(:objective).values + structure_defs).each { |d| (@obj_rooms[d["room"].to_s] ||= []) << d.id }
      end

      def objectives_at(room) = room ? Array(@obj_rooms[room.id]).filter_map { |id| objective_def(id) } : []

      # The war (being fought) in which an objective is in play.
      # (the oldest war in progress with it: one war per objective)
      def war_for_objective(oid)
        live_wars.select { |w| Array(w["objectives"]).include?(oid.to_s) }
                 .min_by { |w| [w["declared"].to_i, w["id"].to_s.delete("w").to_i] }
      end

      def find_objective(word, room: nil)
        w = word.to_s.strip.downcase
        return objectives_at(room).first if w.empty? || w == "here"

        objective_def(w) || @defs.find(:objective, w) || structure_defs.find { |d| d.name.downcase.start_with?(w) }
      end

      # -- presence ---------------------------------------------------------------------------------

      def combatant_alive?(e)
        return false unless e.room
        return true unless @engine.combat.enabled?

        YamiMUD.best_effort("warfare: alive") { @engine.combat.alive?(e) } != false
      end

      # Who of each side is in an objective's room: {side => [entity, ...]}.
      def presence(w, room)
        out = { "attackers" => [], "defenders" => [] }
        return out unless room

        room.contents.each do |e|
          next unless e.is_a?(Character) || e.is_a?(Mobile)
          next if e.is_a?(Character) && !e.online? && !logout_grace?(e)
          next unless combatant_alive?(e)
          next if e.is_a?(Character) && participant_refusal(e, "objective") # (1.0.26)

          side = sides_of_actor(e).filter_map { |fid| side_of(w, fid) }.first
          out[side] << e if side
        end
        out
      end

      # (1.0.26) Why a character counts for nothing at objectives now (a
      # pack's war_participant hooks: a newcomer under protection), or nil.
      def participant_refusal(c, what)
        (@defs.hooks[:participants] || {}).each do |id, hook|
          v = guarded("warfare participants #{id}") { hook.call(c, what, api) }
          return v if v.is_a?(String)
        end
        nil
      end

      def logout_grace?(c) = (t = @gone[c.id]) && now - t < protection("logout_grace").to_f

      def capturing_faction(w, side, present)
        counts = Hash.new(0)
        present.each { |e| sides_of_actor(e).each { |fid| counts[fid] += 1 if side_of(w, fid) == side } }
        counts.max_by { |fid, n| [n, fid == w.dig("sides", side, "leader") ? 1 : 0] }&.first || w.dig("sides", side, "leader")
      end

      # -- the tick -----------------------------------------------------------------------------------

      def objectives_tick!(w, dt)
        return unless fighting?(w)

        objectives_in(w).each { |d| guarded("warfare objective #{d.id}") { objective_tick!(w, d, dt) } }
        war_dirty!(w)
        state_dirty!
      end

      def objective_tick!(w, d, dt)
        st = objective_state(d.id)
        if objective_protected?(d)
          set_objective_state!(w, d, st, "protected") unless st["state"] == "protected"
          return
        end
        t = now
        if st["state"] == "recovering" && st["cooldown_until"].to_f <= t
          set_objective_state!(w, d, st, st["owner"] ? "controlled" : "neutral")
        end
        if st["state"] == "disabled" && st["recover_until"] && st["recover_until"].to_f <= t
          st["durability"] = (st["max"].to_i * 0.25).ceil
          set_objective_state!(w, d, st, st["owner"] ? "controlled" : "neutral")
        end
        owner_side = st["owner"] && side_of(w, st["owner"])
        score_held!(w, d, st, owner_side, dt)
        return if %w[recovering].include?(st["state"])

        room = objective_room(d) or return
        pres = presence(w, room)
        challengers = SIDES.reject { |s| s == owner_side }.select { |s| pres[s].any? }
        defenders_here = owner_side ? pres[owner_side] : []
        if challengers.size > 1 || (challengers.any? && defenders_here.any?)
          set_objective_state!(w, d, st, "contested") unless st["state"] == "contested"
          contribute_presence!(w, defenders_here, "defense", dt / 60.0)
          return
        end
        if challengers.empty?
          decay!(w, d, st, dt, defenders_here)
          return
        end

        side = challengers.first
        fid = capturing_faction(w, side, pres[side])
        if st["capturer"] && st["capturer"] != fid && side_of(w, st["capturer"]) != side
          st["progress"] = 0.0
        end
        why = capture_refusal(w, d, st, side, fid, pres)
        if why
          st["blocked"] = why
          decay!(w, d, st, dt, defenders_here) if st["progress"].to_f.positive? && why != :hold
          return
        end
        st.delete("blocked")
        st["capturer"] = fid
        rate = capture_rate(w, d, st, side, pres)
        st["progress"] = (st["progress"].to_f + (rate * dt)).clamp(0.0, 1.0)
        set_objective_state!(w, d, st, "capturing") unless st["state"] == "capturing"
        capture!(w, d, st, side, fid, pres[side]) if st["progress"] >= 1.0
      end

      # Why a side may not take an objective now (nil: it may).
      def capture_refusal(w, d, st, side, fid, pres)
        rule = rule_of(w)
        part = rule["participation"] || {}
        if (min = part["min_attackers"].to_i).positive? && online_side(w, side) < min
          return "#{side_name(w, side)} needs #{min} fighters online"
        end
        if st["owner"]
          owner_side = side_of(w, st["owner"])
          defenders_online = owner_side ? online_side(w, owner_side) : 0
          garrison = units_of_objective(d.id).any?
          if protection("offline") && defenders_online.zero? && !garrison && !faction(st["owner"])&.[]("npc")
            return "its defenders are all away (offline protection)"
          end
          if (min = part["min_defenders"].to_i).positive? && defenders_online < min && !garrison
            return "too few of its defenders are online"
          end
        end
        reqs = Array(d["requires"]).map(&:to_s)
        reqs = ["occupation"] if reqs.empty?
        reqs.each do |r|
          case r
          when "occupation"
            return "nobody of #{side_name(w, side)} is there" if pres[side].empty?
          when "interaction"
            it = st["interacting"]
            return :hold unless it && it["side"] == side && it["until"].to_f > now && pres[side].any? { |e| e.id == it["by"] }
          when "combat"
            return "its structure still stands" if st["max"].to_i.positive? && st["durability"].to_i.positive?
            return "its garrison still holds" if units_of_objective(d.id).any? { |u| combatant_alive?(u) && u.room&.id == d["room"] }
          when "delivery"
            need = d["supplies"] || {}
            got = st["delivered"]&.[](fid) || {}
            missing = need.reject { |k, n| got[k].to_i >= n.to_i }
            return "it needs #{missing.map { |k, n| "#{n.to_i - got[k].to_i} #{supply_name(k)}" }.join(', ')} delivered" unless missing.empty?
          else
            next unless r.start_with?("custom:")

            why = hook_refusal(:conditions, pres[side].first, faction(fid), r.delete_prefix("custom:"), only: r.delete_prefix("custom:"))
            return why if why
          end
        end
        hook_refusal(:protections, faction(fid), faction(st["owner"]), "capture:#{d.id}")
      end

      def online_side(w, side) = side_factions(w, side).sum { |fid| online_count(fid) }
      def online_count(fid) = @tick_counts ? (@tick_counts[fid] ||= online_members(fid).size) : online_members(fid).size

      # Progress per second (0..1 per capture).
      def capture_rate(w, d, st, side, pres)
        rule = rule_of(w)
        cap = rule["capture"] || {}
        base = 1.0 / [d["capture_seconds"].to_f, 1.0].max
        ctx = { "side" => side, "present" => pres[side].size, "defenders_online" => st["owner"] ? online_side(w, side_of(w, st["owner"]) || "defenders") : 0,
                "attackers_online" => online_side(w, side), "supplied" => supplied?(capturing_faction(w, side, pres[side]), d),
                "durability" => st["durability"].to_i, "max_durability" => st["max"].to_i, "base" => base }
        if (fid = cap["formula"]) && (hook = @defs.hooks[:capture_formulas][fid.to_s])
          v = guarded("war_capture_formula #{fid}") { hook.call(objective_view(d), ctx, api) }
          return v.to_f.clamp(0.0, 1.0) if v.is_a?(Numeric)
        end
        f = 1.0
        f *= [1.0 + (cap.fetch("presence", 0.25).to_f * (ctx["present"] - 1)), 1.0 + cap.fetch("presence", 0.25).to_f * 4].min if ctx["present"] > 1
        f *= 0.5 if st["max"].to_i.positive? && st["durability"].to_i.positive? && cap.fetch("structures", true)
        f *= logistics_factor(ctx["supplied"]) if cap.fetch("supply", true)
        if cap.fetch("stability", true) && d["territory"] && (h = territories.holding(d["territory"].to_s))
          stab = h.stat("stability").to_f.clamp(0.0, territories.policy("stat_max").to_f)
          f *= (1.5 - (stab / territories.policy("stat_max").to_f)).clamp(0.5, 1.5)
        end
        if protection("imbalance")
          a = ctx["attackers_online"] + 1.0
          dd = ctx["defenders_online"] + 1.0
          f *= Math.sqrt(dd / a).clamp(0.5, 1.5)
        end
        base * f
      end

      # No challenger: progress falls back (faster with defenders there).
      def decay!(w, d, st, dt, defenders_here)
        if st["progress"].to_f.positive?
          rate = (1.0 / [d["capture_seconds"].to_f, 1.0].max) * (defenders_here.empty? ? 0.5 : 1.5)
          st["progress"] = [st["progress"].to_f - (rate * dt), 0.0].max
          contribute_presence!(w, defenders_here, "defense", dt / 60.0) unless defenders_here.empty?
        end
        back = st["owner"] ? "controlled" : "neutral"
        set_objective_state!(w, d, st, back) if %w[contested capturing].include?(st["state"]) && st["progress"].to_f.zero?
        st.delete("capturer") if st["progress"].to_f.zero?
      end

      def score_held!(w, d, st, owner_side, dt)
        return unless owner_side && %w[controlled recovering contested capturing].include?(st["state"])

        pts = d["points"].to_f
        w["score"][owner_side] = w["score"][owner_side].to_f + (pts * dt / 60.0) if pts.positive?
      end

      def capture!(w, d, st, side, fid, present)
        # (one capture per change of hands: a second call for the same holder,
        # or during the cooldown, changes nothing and announces nothing)
        return false if st["owner"] == fid
        return false if st["state"] == "recovering" && st["cooldown_until"].to_f > now

        from = st["owner"]
        st["owner"] = fid
        st["progress"] = 0.0
        st["held_since"] = now.round
        st.delete("capturer")
        st.delete("interacting")
        st["delivered"]&.delete(fid)
        st["durability"] = [st["durability"].to_i, (st["max"].to_i * 0.25).ceil].max if st["max"].to_i.positive?
        st["cooldown_until"] = (now + [d["cooldown_seconds"]&.to_f || protection("capture_cooldown").to_f, 0].max).round
        set_objective_state!(w, d, st, "recovering")
        w["score"][side] = w["score"][side].to_f + d["value"].to_f
        war_history!(w, "captured", objective: d.id, faction: fid, from: from)
        audit!(:objective_captured, war: w["id"], objective: d.id, faction: fid, from: from)
        present.each { |e| contribute!(w, e, "capture", 1.0, target: d.id) if e.is_a?(Character) }
        structure_event(d, "captured", { "faction" => fid, "from" => from })
        publish(:war_objective_captured, war: w["id"], objective: d.id, faction: fid, from: from, side: side)
        announce_war(w, "{yellow}#{faction_name(fid)} takes #{d.name}.{x}")
        territory_check!(w, d, side)
      end

      def set_objective_state!(w, d, st, to)
        from = st["state"]
        return if from == to

        st["state"] = to
        st["since"] = now.round
        publish(:war_objective_state_changed, war: w&.[]("id"), objective: d.id, from: from, to: to, owner: st["owner"])
        refresh_room_protocols(objective_room(d))
      end

      # -- territories ------------------------------------------------------------------------------

      def territory_objectives(tid)
        (@defs.all(:objective).values + structure_defs).select { |o| o["territory"].to_s == tid.to_s && o["holds_territory"] != false }
      end

      # A side holding every objective that holds a territory (for the
      # rule's capture duration) takes it; its first holder taking it back
      # liberates it.
      def territory_check!(w, d, side)
        tid = d["territory"] or return
        return unless Array(w["territories"]).include?(tid.to_s)

        h = territories.holding(tid.to_s) or return
        objs = territory_objectives(tid)
        return if objs.empty?

        holders = objs.map { |o| objective_state(o.id)["owner"] }
        return unless holders.all? { |fid| fid && side_of(w, fid) == side }

        need = (rule_of(w).dig("capture", "duration").to_f * 60)
        since = objs.map { |o| objective_state(o.id)["held_since"].to_f }.max
        if now - since < need
          (w["pending_territories"] ||= {})[tid.to_s] = side
          return
        end
        transfer_territory!(w, h, side, holders.tally.max_by { |_, n| n }.first)
      end

      def transfer_territory!(w, h, side, fid)
        origins = (w["origins"] ||= {})
        origins[h.id] ||= h.controller
        ctrl = "faction:#{fid}"
        return if h.controller == ctrl

        before = h.controller
        liberated = origins[h.id] == ctrl
        terr = territories
        @engine.economy.atomic do
          terr.set_controller!(h, ctrl, by: "warfare:#{w['id']}", method: "conquest", why: liberated ? "liberated" : "captured in war")
          terr.change_state!(h, "occupied", by: "warfare:#{w['id']}", why: "occupied in war") unless liberated
          terr.adjust_stat!(h, "stability", -10.0, reason: "war") if terr.respond_to?(:adjust_stat!)
        end
        w["captures"][side] = w["captures"][side].to_i + 1
        (w["pending_territories"] ||= {}).delete(h.id)
        war_history!(w, liberated ? "liberated" : "territory", territory: h.id, faction: fid, from: before)
        audit!(:territory_captured, war: w["id"], territory: h.id, faction: fid, from: before, liberated: liberated)
        publish(:war_territory_captured, war: w["id"], territory: h.id, faction: fid, from: before, liberated: liberated)
        announce_war(w, "{yellow}#{faction_name(fid)} #{liberated ? 'liberates' : 'occupies'} #{h.name}.{x}")
      end

      def territories_held(fid) = territories.active? ? territories.held_by("faction:#{fid}") : []

      def pending_territories_tick!(w)
        (w["pending_territories"] || {}).dup.each do |tid, side|
          d = territory_objectives(tid).first or next
          territory_check!(w, d, side)
        end
      end

      # -- interaction, siege, repair ---------------------------------------------------------------

      # `war capture`: holds an objective that needs interaction for two
      # ticks at a time (staying put keeps it going).
      def start_capture!(c, d)
        w = war_for_objective(d.id) or raise ValidationError, "#{d.name} is not in play in any war."
        raise ValidationError, "The war isn't being fought right now." unless fighting?(w)
        raise ValidationError, "You need to be at #{d.name}." unless c.room&.id == d["room"]

        side = sides_of_actor(c).filter_map { |fid| side_of(w, fid) }.first or raise ValidationError, "You don't fight in that war."
        if (why = participant_refusal(c, "capture"))
          raise ValidationError, why
        end

        st = objective_state(d.id)
        raise ValidationError, "#{d.name} is already yours." if st["owner"] && side_of(w, st["owner"]) == side
        raise ValidationError, "#{d.name} can't be taken." if st["state"] == "protected"

        st["interacting"] = { "side" => side, "by" => c.id, "until" => (now + (policy("tick").to_f * 2.5)).round(1) }
        state_dirty!
        contribute!(w, c, "operation", 0.1, target: d.id)
        st
      end

      # The strategic NPC an objective tracks: the instance spawned or
      # adopted for it (its id), in the objective's room.
      def strategic_npc(d)
        st = objective_state(d.id)
        e = st["npc_id"] && world&.find(st["npc_id"])
        e if e && e.is_a?(Mobile) && e.proto_id.to_s == d["npc"].to_s
      end

      # A strategic NPC defeated: its objective falls to the side that
      # felled it only if it was the very instance the objective tracks
      # (or, with none tracked, one in the objective's room that its holder
      # fields), it fell in the objective's room, during a fought war in
      # which the objective is in play, and every capture rule still holds
      # (protection, safe rooms, the cooldown, offline protection, the
      # objective's requirements). Once only.
      def strategic_defeat!(victim, killer)
        return unless victim.is_a?(Mobile)

        objs = (@defs.all(:objective).values + structure_defs).select { |d| d["npc"] && victim.proto_id.to_s == d["npc"].to_s }
        objs.each do |d|
          w = war_for_objective(d.id)
          next unless w && fighting?(w)

          st = objective_state(d.id)
          room = victim.room
          next unless room && room.id == d["room"].to_s

          if st["npc_id"]
            next unless st["npc_id"] == victim.id
          elsif st["owner"]
            next unless sides_of_actor(victim).include?(st["owner"]) ||
                        YamiMUD.best_effort("warfare: npc faction") { @engine.gameplay&.factions&.npc_faction(victim) }.to_s == st["owner"]
          end
          side = sides_of_actor(killer).filter_map { |fid| side_of(w, fid) }.first or next
          next if st["owner"] && side_of(w, st["owner"]) == side
          next if objective_protected?(d) || %w[protected recovering].include?(st["state"])

          pres = presence(w, room)
          pres[side] << killer if killer.room&.id == room.id && !pres[side].include?(killer)
          fid = capturing_faction(w, side, pres[side].empty? ? [killer] : pres[side])
          why = capture_refusal(w, d, st, side, fid, pres)
          if why
            st["blocked"] = why.is_a?(String) ? why : "it needs working ('war capture')"
            state_dirty!
            next
          end
          st.delete("npc_id")
          capture!(w, d, st, side, fid, pres[side].empty? ? [killer] : pres[side])
        end
      end

      def structure_entity?(e) = e.respond_to?(:[]) && e["war_objective"]

      # Damage to an objective's structure: from combat against its
      # structure (a gate, a wall), or from siege equipment (`war siege`).
      def damage_objective!(d, amount, by: nil, how: "combat")
        w = war_for_objective(d.id) or return nil
        return nil unless fighting?(w)

        st = objective_state(d.id)
        return nil unless st["max"].to_i.positive? && st["durability"].to_i.positive?
        return nil if objective_protected?(d) || st["state"] == "recovering"

        if by
          mine = sides_of_actor(by).filter_map { |fid| side_of(w, fid) }.first
          return nil unless mine && st["owner"] && side_of(w, st["owner"]) != mine
        end
        amount = amount.to_f.ceil
        st["durability"] = [st["durability"].to_i - amount, 0].max
        publish(:war_objective_damaged, war: w["id"], objective: d.id, amount: amount, durability: st["durability"], by: by, how: how)
        contribute!(w, by, "damage", amount, target: d.id) if by.is_a?(Character)
        structure_event(d, "damaged", { "amount" => amount, "durability" => st["durability"] })
        if st["durability"].zero?
          st["recover_until"] = d["recover_seconds"] ? (now + d["recover_seconds"].to_f).round : nil
          set_objective_state!(w, d, st, "disabled")
          war_history!(w, "breached", objective: d.id)
          structure_event(d, "breached", {})
          announce_war(w, "{red}#{d.name} is breached!{x}")
        end
        state_dirty!
        st["durability"]
      end

      # Siege equipment: an item whose prototype or properties give
      # "siege_damage" (and optionally "siege_uses"), used at the objective.
      def siege!(c, d, item)
        dmg = (item["siege_damage"] || YamiMUD.best_effort("warfare: proto") { world.prototype(item.proto_id)&.[]("siege_damage") }).to_f
        raise ValidationError, "#{item.name} is no siege equipment." unless dmg.positive?

        room = objective_room(d)
        raise ValidationError, "You need to be at #{d.name}." unless room && (c.room&.id == room.id || room.exits.values.any? { |x| x.to.to_s == c.room&.id })
        raise ValidationError, "#{d.name} has no structure to besiege." unless objective_state(d.id)["max"].to_i.positive?

        last = (@siege_used ||= {})[c.id].to_f
        raise ValidationError, "The #{item.name} is still being made ready." if now - last < policy("tick").to_f

        left = damage_objective!(d, dmg, by: c, how: "siege") or raise ValidationError, "#{d.name} can't be damaged now."
        @siege_used[c.id] = now
        if (uses = item["siege_uses"])
          item["siege_uses"] = uses.to_i - 1
          world.destroy(item) if item["siege_uses"].to_i <= 0
        end
        left
      end

      # Repairs a structure: its own side, with the materials its
      # definition asks (and the logistics repair cost, from supplies).
      def repair!(c, d)
        w = war_for_objective(d.id)
        st = objective_state(d.id)
        raise ValidationError, "#{d.name} has no structure to repair." unless st["max"].to_i.positive?
        raise ValidationError, "#{d.name} needs no repair." if st["durability"].to_i >= st["max"].to_i
        raise ValidationError, "You need to be at #{d.name}." unless c.room&.id == d["room"]

        fid = st["owner"]
        raise ValidationError, "Only #{faction_name(fid)} and its allies may repair #{d.name}." unless fid && friendly_to?(c, fid)

        mats = d["repair"] || {}
        mats.each do |ref, n|
          have = units_carried(c, ref)
          raise ValidationError, "You need #{n} #{world.prototype(ref)&.name || ref} to repair it." if have < n.to_i
        end
        spend_supplies!(fid, logistics("repair_cost"), "repair") if logistics_on?
        mats.each { |ref, n| use_items!(c, ref, n.to_i) }
        gain = [(st["max"].to_i * 0.1).ceil, 1].max
        st["durability"] = [st["durability"].to_i + gain, st["max"].to_i].min
        set_objective_state!(w, d, st, "controlled") if st["state"] == "disabled" && st["durability"].positive?
        contribute!(w, c, "repair", gain, target: d.id) if w
        publish(:war_objective_repaired, war: w&.[]("id"), objective: d.id, amount: gain, durability: st["durability"], by: c)
        structure_event(d, "repaired", { "amount" => gain })
        state_dirty!
        st["durability"]
      end

      # Raises a structure's maximum (up to twice its design), paid in supplies.
      def fortify!(c, d)
        st = objective_state(d.id)
        base = objective_def(d.id)["durability"].to_i
        raise ValidationError, "#{d.name} has no structure to fortify." unless base.positive?

        if (why = participant_refusal(c, "fortify"))
          raise ValidationError, why
        end

        fid = st["owner"]
        raise ValidationError, "Only #{faction_name(fid)} may fortify #{d.name}." unless fid && member_of?(c, fid)

        may!(c, faction(fid), "objectives")
        raise ValidationError, "#{d.name} is as strong as it can be made." if st["max"].to_i >= base * 2

        spend_supplies!(fid, logistics("reinforce_cost"), "fortify") if logistics_on?
        add = (base * 0.1).ceil
        st["max"] = [st["max"].to_i + add, base * 2].min
        st["durability"] = [st["durability"].to_i + add, st["max"]].min
        w = war_for_objective(d.id)
        contribute!(w, c, "repair", add, target: d.id) if w
        structure_event(d, "fortified", { "max" => st["max"] })
        state_dirty!
        # (told at once: a structure built by players shares this maximum)
        publish(:war_objective_fortified, war: w&.[]("id"), objective: d.id, amount: add, max: st["max"], durability: st["durability"], by: c)
        st["max"]
      end

      def units_of(item) = @engine.gear.enabled? ? YamiMUD.best_effort("warfare: units") { Gear::ItemData.qty(item) }.to_i.clamp(1, 1_000_000) : 1
      def units_carried(c, ref) = c.items.select { |i| i.proto_id == ref }.sum { |i| units_of(i) }

      def use_items!(c, ref, n)
        left = n
        c.items.select { |i| i.proto_id == ref }.each do |i|
          break if left <= 0

          left -= @engine.gear.enabled? ? @engine.gear.take_units(i, left) : (world.destroy(i) && 1)
        end
      end

      def friendly_to?(c, fid)
        factions_of(c).any? { |mine| mine == fid || state_def(state_between(mine, fid))["relation"] == "allied" }
      end

      # A gate: while its structure stands, enemies of its holder don't
      # pass through its exit (the exit itself is not changed).
      def gate_refusal(actor, from, exit)
        return nil unless from && exit

        objectives_at(from).each do |d|
          next unless d["exit"] && exit.respond_to?(:direction) && exit.direction.to_s == d["exit"].to_s

          w = war_for_objective(d.id) or next
          next unless fighting?(w)

          st = objective_state(d.id)
          next unless st["owner"] && st["durability"].to_i.positive?

          mine = sides_of_actor(actor).filter_map { |fid| side_of(w, fid) }.first
          return "#{d.name} is held against you." if mine && side_of(w, st["owner"]) != mine
        end
        nil
      end

      # -- the construction extension point ------------------------------------------------------

      # Objectives registered at run time (a player-built wall, a camp's
      # command post): the future construction system calls these.
      def structure_defs = (@state["structures"] || {}).map { |id, data| Def.new(:objective, id, data) }
      def structure_def(id) = (data = @state.dig("structures", id.to_s)) ? Def.new(:objective, id.to_s, data) : nil

      def register_structure!(id, attrs, by: nil)
        id = Warfare.id!(id, "A structure's id")
        raise ValidationError, "#{id} is already an objective." if @defs.objective(id)

        data = {}
        attrs.each do |k, v|
          f = KINDS[:objective][:fields][k.to_s] or raise ValidationError, "unknown objective field #{k}"
          data[k.to_s] = Warfare.field(k.to_s, f, v)
        end
        Registry.check_shape!(:objective, data)
        (@state["structures"] ||= {})[id] = data
        @state["objectives"].delete(id)
        reindex_objectives!
        # (built while a war is fought over its ground: it is part of that
        # war, the oldest one if several, unless the rule names its objectives)
        if data["territory"] && live_wars.none? { |w| Array(w["objectives"]).include?(id) }
          w = live_wars.select { |x| Array(x["territories"]).include?(data["territory"]) && Array(rule_of(x)["objectives"]).empty? }
                       .min_by { |x| [x["declared"].to_f, x["id"].to_s[/\d+/].to_i] }
          if w
            (w["objectives"] ||= []) << id
            war_dirty!(w)
          end
        end
        state_dirty!
        audit!(:structure_registered, by: by, objective: id)
        publish(:war_structure_registered, objective: id, by: by)
        structure_def(id)
      end

      # Changes what a registered structure is (stronger, renamed, another
      # owner's) without taking it out of play: its state (holder, capture
      # progress, durability, cooldowns) and its place in a war stay.
      def update_structure!(id, attrs, by: nil)
        id = id.to_s
        raise ValidationError, "#{id} is not a registered structure." unless @state.dig("structures", id)

        data = {}
        attrs.each do |k, v|
          f = KINDS[:objective][:fields][k.to_s] or raise ValidationError, "unknown objective field #{k}"
          data[k.to_s] = Warfare.field(k.to_s, f, v)
        end
        Registry.check_shape!(:objective, data)
        @state["structures"][id] = data
        reindex_objectives!
        state_dirty!
        audit!(:structure_updated, by: by, objective: id)
        structure_def(id)
      end

      def unregister_structure!(id, by: nil)
        return nil unless @state["structures"]&.delete(id.to_s)

        @state["objectives"].delete(id.to_s)
        live_wars.each { |w| w["objectives"]&.delete(id.to_s) }
        reindex_objectives!
        state_dirty!
        audit!(:structure_removed, by: by, objective: id.to_s)
        true
      end

      def structure_event(d, event, data)
        @defs.hooks[:structures].each_value { |hook| guarded("war_structure") { hook.call(objective_view(d), event, data, api) } }
      end
    end
  end
end
