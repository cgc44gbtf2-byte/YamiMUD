# frozen_string_literal: true

module YamiMUD
  module Combat
    # The resolution pipeline (mixed into Combat::System) for one attack
    # reaching one target, whether a sword stroke, an arrow arriving or an
    # explosion's edge: threat detection, defensive response, contact,
    # damage, mitigation and consequences. Live play, NPC fights,
    # environmental damage and simulations all come through `strike`.
    #
    # Every value says which entity supplies it (Context): the attacking
    # combatant (its statistics, its weapon), its controller (only where a
    # policy names "controller." statistics), the target combatant, the
    # target's controller, the weapon, the environment.
    module Resolution
      Outcome = Struct.new(:attacker, :defender, :controller, :act, :detected, :defense, :defense_result, :contact, :part,
                           :raw, :prevented, :final, :components, :crit, :rooms, :projectile, :intercepted_by,
                           :reaction, :window, :chances, :wear, :injury, :blocked_by, :context, keyword_init: true)

      # Resolves one hit of `a` against `target`. via: a projectile's frozen
      # launch data; rooms: distance; factor: area falloff.
      def strike(a, target, hit: 0, via: nil, rooms: 0, factor: 1.0, from_dir: nil)
        attacker = a.actor
        return nil unless target.world && target.room && alive?(target)

        o = Outcome.new(attacker: attacker, defender: target, controller: a.controller, act: a, rooms: rooms,
                        projectile: via, chances: {}, wear: [])
        if (guard = interceptor(target, a, via))
          o.intercepted_by = guard
          target = guard
          o.defender = guard
        end
        ctx = context_for(a, target, via: via, rooms: rooms)
        o.context = ctx
        if (why = restriction(a.controller, target, impact: true, act: a, combatant: attacker))
          o.contact = "prevented"
          o.chances[:prevented] = why
          return finish_strike(a, o)
        end
        ev = publish(:combat_before_strike, act: a, attacker: attacker, defender: target, outcome: o, context: ctx)
        if ev.cancelled?
          o.contact = "prevented"
          return finish_strike(a, o)
        end
        a.data[:contacted] = true
        rng = a.rng || rng_for(a)
        random = policy("random").to_f
        same_room = attacker.room.equal?(target.room) && via.nil?

        # Phase 5: threat detection (the target's senses).
        dch = detect_chance(ctx, via, same_room)
        o.chances[:detect] = dch
        o.detected = !helpless?(target) && Formulas.roll(rng, random) < dch
        publish(:combat_attack_detected, act: a, defender: target, context: ctx) if o.detected

        # Phase 6: defensive response.
        if o.detected && (kind = choose_defense(target, a, via))
          o.defense = kind
          defend!(o, a, kind, rng, random, via, ctx)
        end

        # Phase 7: contact.
        if %w[dodged blocked parried].include?(o.defense_result)
          o.contact = o.defense_result
        else
          ach = hit_chance(ctx, via)
          o.chances[:hit] = ach
          r = Formulas.roll(rng, random)
          o.contact = if r >= ach then (cover_struck?(target, r, ach) ? "obstacle" : "missed")
                      elsif random.positive? && r >= ach * (1 - (0.15 * random)) then "glancing"
                      else "hit"
                      end
          o.contact = "partial" if o.defense_result == "partial" && %w[hit glancing].include?(o.contact)
          o.crit = true if o.contact == "hit" && crits?(ctx, rng, random, o)
          fumble!(a, rng, random) if o.contact == "missed" && !via
        end

        if %w[hit glancing partial].include?(o.contact) || (o.contact == "blocked" && o.blocked_by)
          # Phases 8-10: damage (attacker side), mitigation (target side), consequences.
          o.part = hit_part(target, a, rng)
          comps = damage_components(ctx, o, rng, random, factor)
          comps = mitigate!(comps, ctx, o)
          apply!(a, o, comps, hit)
        end
        finish_strike(a, o)
      end

      # The context of one resolution step: identities, weapon, rooms,
      # environment and policy. trace: records where values came from.
      def context_for(a, target, via: nil, rooms: 0, trace: nil)
        Context.new(controller: (via && via[:controller_entity]) || a.controller, combatant: a.actor, target: target,
                    target_controller: controller_of(target), profile: a.profile, act: a, projectile: via,
                    origin_room: via ? @engine.world.room(via[:origin]) : a.actor.room, target_room: target.room,
                    policy: @defs.policy, rooms: rooms, trace: trace.nil? ? trace_detail? : trace).tap do |ctx|
          ctx.env["light_penalty"] = ctx.note(:environment, "penalty", env_penalty(target.room)) if ctx.trace?
          ctx.los = true
        end
      end

      def trace_detail? = @trace_detail

      def finish_strike(a, o)
        @stats[:"contact_#{o.contact}"] += 1
        @stats[:strikes] += 1
        publish(o.final.to_f.positive? ? :combat_attack_connected : :combat_attack_missed, act: a, outcome: o)
        log_strike(a, o)
        tally_strike(a, o)
        strike_messages(a, o)
        counter_opening(o) if %w[parried dodged].include?(o.contact) && o.defense_result
        # Whoever is attacked by an AI-controlled combatant's enemy, from
        # here or from afar, reconsiders (fight back, pursue, take cover).
        ai_think_soon(o.defender, 0.3) if o.defender.world && ai_controlled?(o.defender) && alive?(o.defender)
        o
      end

      # -- detection ------------------------------------------------------------------------

      def detect_chance(ctx, via, same_room)
        dp = policy("detection")
        per = Formulas.weighted(self, ctx.defender, dp["weights"], ctx, "detect", Formulas::DEFENDER)
        stealth = Formulas.weighted(self, ctx.attacker, dp["stealth"], ctx, "stealth")
        if via
          vis = (via[:visibility] || 50).to_f
          snd = (via[:sound] || 0).to_f
          stealth += ctx.note(:weapon, "concealment", (100.0 - [vis, snd * 0.8].max) / 100.0 * ref * 2)
        end
        base = dp["base"].to_f - (dp["per_room"].to_f * ctx.rooms) - ctx.note(:environment, "detect_penalty", env_penalty(ctx.target.room))
        base += dp["engaged"].to_f if same_room && hostile?(ctx.target, ctx.combatant)
        base -= 0.3 unless same_room || via || hostile?(ctx.target, ctx.combatant)
        c = Formulas.chance(base, Formulas.ratio(per, stealth, ref), 0.3, dp["min"], dp["max"])
        c = 0.0 if via && via[:detectable] == false
        Combat.num(formula(:detection, c, ctx), 0.0, 1.0)
      end

      # -- defense -------------------------------------------------------------------------

      # Which defense the target attempts: a reaction made in the window,
      # else the readied stance, else (modes with automatic defense, NPCs)
      # the best one available.
      def choose_defense(defender, a, via)
        f = defender.fighter
        return nil if helpless?(defender) || restrained?(defender)

        dp = policy("defense")
        now = clock_now
        if f
          # fewer, weightier blows in rounds: as many of them count
          span = dp["per_seconds"].to_f
          rd = rounds_def(f.engagement)
          span *= round_opt(rd, "defense_span").to_f if rd
          f.recent_defenses.reject! { |t, _| now - t > span }
          return nil if f.recent_defenses.size >= dp["limit"].to_i
        end
        options = available_defenses(defender, a, via)
        return nil if options.empty?

        if f&.reaction && f.reaction[:until] >= now && options.include?(f.reaction[:kind])
          k = f.reaction[:kind]
          a.data[:answered] = defender if f.reaction[:chosen] # (1.0.35: a reaction in a rounds mode)
          f.reaction = nil
          return k
        end
        return f.stance if f&.stance && options.include?(f.stance)

        player = Combatant.player?(controller_of(defender))
        auto = player ? mode_def(engagement_of(defender))&.[]("auto_defense") : true
        return nil unless auto

        pref = player ? nil : behavior(defender)&.[]("defend")
        return nil if pref == "none"
        return pref if pref && pref != "auto" && options.include?(pref)

        Array(dp["auto"]).find { |k| options.include?(k) }
      end

      def available_defenses(defender, a, via)
        out = []
        melee = via.nil? && a.actor.room.equal?(defender.room)
        out << "parry" if melee && parry_weapon(defender)
        out << "block" unless shields(defender).empty?
        out << "dodge" unless fighter(defender).grapple
        out << "parry" if via && via[:deflect] && parry_weapon(defender) && !out.include?("parry")
        out
      end

      def defend!(o, a, kind, rng, random, via, ctx)
        defender = o.defender
        dp = policy("defense")
        spec = dp[kind] || {}
        f = fighter(defender)
        f.recent_defenses << [clock_now, a.actor.id] # (who, not the person: an arrow may land after the fight)
        # Is there time? Reaction (the target side's reaction statistics),
        # then execution (the target combatant's speed).
        window = via ? via[:window].to_f : (a.data.dig(:timing, :exec) || 0.5).to_f
        if via.nil?
          window += a.data.dig(:timing, :prep).to_f * 0.5
          window += dp["lead"].to_f if a.actor.room.equal?(defender.room) && hostile?(defender, a.actor)
        end
        need = reaction_time(ctx.defender, ctx) + (spec["exec"].to_f * speed_factor(Side.new(defender, defender), nil))
        o.window = window.round(3)
        o.reaction = need.round(3)
        if need > window * 1.5
          o.defense_result = "too_slow"
          publish(:combat_defense_failed, outcome: o, reason: :too_slow)
          return
        end
        late = need > window
        if (costs = (dp["costs"] || {})[kind]) && !pay_defense(defender, costs)
          o.defense_result = "exhausted"
          publish(:combat_defense_failed, outcome: o, reason: :exhausted)
          return
        end
        publish(:combat_defense_attempted, outcome: o, defense: kind)
        mine = Formulas.weighted(self, ctx.defender, spec["weights"], ctx, kind, Formulas::DEFENDER)
        theirs = Formulas.weighted(self, ctx.attacker, spec["against"], ctx, "against_#{kind}")
        theirs += ctx.note(:weapon, "accuracy", (a.profile || {})["accuracy"].to_f * ref)
        base = spec["base"].to_f
        case kind
        when "block"
          sh = shields(defender).max_by { |s| s["block"].to_f }
          base += ctx.note(:target, "shield_block", sh["block"].to_f * 0.02 * sh["factor"].to_f)
          o.blocked_by = sh["item"]
        when "parry"
          w, pv = parry_weapon(defender)
          base += ctx.note(:target, "parry_weapon", pv.to_f * 0.02)
          o.blocked_by = w
        end
        base += dp["guard"].to_f if has_state?(defender, "guarding") || f.stance == kind
        # a reaction chosen for this blow, twice as good against
        # one seen coming
        if a.data[:answered].equal?(defender) && (rd = rounds_def(engagement_of(defender)))
          base += round_opt(rd, "reaction_bonus").to_f * (a.data.dig(:timing, :rounds)&.first.to_i.positive? ? 2 : 1)
        end
        # Several attackers at once are harder to fend off (one opponent's
        # successive blows are not "several attacks").
        others = f.recent_defenses.map(&:last).uniq.count { |x| x != a.actor.id }
        base -= dp["extra_attack"].to_f * others
        c = Formulas.chance(base, Formulas.ratio(mine, theirs, ref), 0.6, 0.01, dp["max"])
        c = Combat.num(formula(:defense, c, ctx), 0.0, 1.0)
        o.chances[:defense] = c
        r = Formulas.roll(rng, random)
        result = if r < c then (late ? "partial" : success_word(kind))
                 elsif r < c + dp["partial_band"].to_f then "partial"
                 else "failed"
                 end
        o.defense_result = result
        if result == "failed"
          publish(:combat_defense_failed, outcome: o, reason: :failed)
        else
          publish(:combat_defense_succeeded, outcome: o, result: result)
          @stats[:"defense_#{kind}"] += 1
          o.chances[:exceptional] = result != "partial" && random.positive? && rng.rand < policy("crit")["exceptional_defense"].to_f
        end
      end

      def success_word(kind) = { "dodge" => "dodged", "block" => "blocked", "parry" => "parried" }[kind] || "dodged"

      def pay_defense(defender, costs)
        return true unless rpg.resources?

        costs = costs.select { |r, _| rpg.defs.resources.key?(r) }
        return true if costs.empty? || !rpg.block(defender)

        # in rounds with basic attacks: what they cost to keep off
        spec = basics_def(rounds_def(defender.fighter&.engagement))
        costs = costs.transform_values { |n| n.to_f * spec["defense_cost"].to_f } if spec
        return true if costs.values.all? { |n| n.to_f <= 0 }
        return false unless rpg.can_afford?(defender, costs)

        rpg.atomic(reason: :combat) { |x| costs.each { |r, n| x.on(defender).consume(r, n.to_f) } }
        true
      rescue ValidationError
        false
      end

      # A successful parry or dodge opens a short counterattack window
      # (counters themselves open none: no infinite counter loops).
      def counter_opening(o)
        return if o.act.data[:counter]

        f = fighter(o.defender)
        f.counter_until = clock_now + policy("defense")["counter_window"].to_f
        if (rd = rounds_def(f.engagement)) # (1.0.35: through the round, and for what begins on the next beat)
          f.counter_until = beat_at(f.engagement, rd, beat_index(f.engagement, rd) + 1) + Rounds::GRACE
        end
        f.counter_against = o.attacker
        tell(o.defender, "{green}An opening! You could counter.{x}") if o.chances[:exceptional]
        ai_counter(o.defender, o.attacker)
      end

      # -- contact -------------------------------------------------------------------------

      def hit_chance(ctx, via)
        ap = policy("accuracy")
        a = ctx.act
        d = a.defn
        target = ctx.target
        att = Formulas.weighted(self, ctx.attacker, d["accuracy"] || ap["attack"], ctx, "accuracy")
        ev = helpless?(target) ? 0.0 : Formulas.weighted(self, ctx.defender, ap["evade"], ctx, "evasion", Formulas::DEFENDER)
        prof = ctx.profile
        base = ap["base"].to_f + ctx.note(:weapon, "accuracy", prof["accuracy"].to_f) + d["flat_accuracy"].to_f
        base += aim_bonus(a, target)
        if (r = prof["range"]) && ctx.rooms.positive?
          eff = (r["effective"] || r["rooms"] || 1).to_f
          base -= ctx.note(:environment, "range_falloff", (r["falloff"] || ap["per_room"]).to_f * [ctx.rooms - eff, 0].max)
        end
        base -= ap["moving"].to_f if moving?(target)
        base -= ctx.note(:environment, "cover", cover_of(target, via) * policy("cover")["room"].to_f)
        base -= env_penalty(target.room) * 0.5 unless a.actor.room.equal?(target.room)
        base += ctx.note(:environment, "elevation", elevation_bonus(a.actor, target)) if via || !a.actor.room.equal?(target.room)
        base += scale_bonus(ctx)
        base += ctx.note(:environment, "systems", ext_value(:hit_bonus, ctx).to_f) unless @extensions.empty?
        base += part_penalty(a, target)
        return ap["max"].to_f if helpless?(target)

        c = Formulas.chance(base, Formulas.ratio(att, ev, ref), ap["spread"], ap["min"], ap["max"])
        Combat.num(formula(:accuracy, c, ctx), 0.0, 1.0)
      end

      # Hitting a bigger combatant is easier (and a smaller one harder):
      # scale.hit per doubling of the size ratio, bounded.
      def scale_bonus(ctx)
        sp = policy("scale")
        k = sp["hit"].to_f
        return 0.0 if k.zero?

        ratio = Combatant.scale(self, ctx.target) / Combatant.scale(self, ctx.combatant)
        return 0.0 if ratio == 1.0

        ctx.note(:target, "scale", Combat.num(k * Math.log2(ratio), -sp["max"].to_f, sp["max"].to_f))
      end

      def crits?(ctx, rng, random, o)
        cp = policy("crit")
        return false unless cp["enabled"] && random.positive?

        a = ctx.act
        c = Formulas.chance(cp["base"].to_f + a.defn["crit"].to_f + ctx.profile["crit"].to_f,
                            Formulas.ratio(Formulas.weighted(self, ctx.attacker, cp["attack"], ctx, "crit"),
                                           Formulas.weighted(self, ctx.defender, cp["defend"], ctx, "crit_defense", Formulas::DEFENDER), ref),
                            cp["base"].to_f, 0.0, cp["max"])
        c = cp["max"].to_f if helpless?(ctx.target)
        c = Combat.num(formula(:crit, c, ctx), 0.0, 1.0)
        o.chances[:crit] = c
        rng.rand < c
      end

      # A critical failure: a small chance the attacker stumbles (staggered,
      # if the game defines that state).
      def fumble!(a, rng, random)
        cp = policy("crit")
        return unless cp["enabled"] && random.positive? && rng.rand < cp["fumble"].to_f

        @stats[:fumbles] += 1
        set_state(a.actor, "staggered", source: "fumble") if @defs.state("staggered")
        tell(a.actor, "{yellow}You stumble!{x}")
      end

      def cover_struck?(defender, r, ach) = cover_of(defender, nil).positive? && r < ach + (cover_of(defender, nil) * 0.3)

      # -- damage ---------------------------------------------------------------------------

      # Phase 8, attacker side: the weapon's (or action's) components, the
      # attacking combatant's statistics by damage category (never the
      # controller's unless the policy names "controller." keys).
      def damage_components(ctx, o, rng, random, factor)
        dp = policy("damage")
        stats_by_cat = policy("damage_stats")
        a = ctx.act
        prof = ctx.profile
        mult = 1.0
        mult *= dp["glancing"].to_f if o.contact == "glancing"
        mult *= dp["partial"].to_f if o.contact == "partial" || o.defense_result == "partial"
        mult *= policy("crit")["multiplier"].to_f if o.crit
        mult *= factor.to_f
        mult *= tempo_of(a) # (1.0.35: what a whole round of it is worth; 1 outside rounds)
        # Scale (a sword against a capital ship): only what an extension's
        # explicit policy says.
        unless @extensions.empty?
          sf = ext_value(:damage_factor, ctx)
          mult *= ctx.note(:target, "scale_factor", Combat.num(sf, 0.0, 1000.0)) if sf
        end
        if (r = prof["range"]) && ctx.rooms.positive? && (df = r["damage_falloff"] || dp["falloff"]).to_f.positive?
          eff = (r["effective"] || r["rooms"] || 1).to_f
          mult *= [1.0 - (df.to_f * [ctx.rooms - eff, 0].max), 0.1].max
        end
        extra = ctx.note(:weapon, "ammo_damage", (a.data.dig(:ammo, "ammo", "damage") || (ctx.projectile && ctx.projectile[:ammo_damage]) || 0).to_f)
        cap = policy("max_damage").to_f
        comps = Array(prof["components"]).map do |c|
          b = c["base"] || [0, 0]
          lo, hi = b.is_a?(Array) ? [b[0].to_f, b[1].to_f] : [b.to_f, b.to_f]
          v = ctx.note(:weapon, "base.#{c['type']}", lo + ((hi - lo) * Formulas.roll(rng, random)))
          v += extra
          extra = 0.0
          base = v
          cat = damage_category(c["type"])
          weights = c["stat"] || a.defn["power"] || stats_by_cat[cat] || {}
          bonus = Formulas.bonus(self, ctx.attacker, weights, ref, ctx, "power.#{c['type']}")
          v *= 1.0 + bonus
          v *= (c["mult"] || 1).to_f
          v *= (a.defn["mult"] || 1).to_f
          v += dp["flat"].to_f
          v *= mult
          raw = Combat.num(v, 0.0, cap)
          # (1.0.12: _base, _bonus and _pre are for the detailed modes' breakdown only; nothing reads them to decide)
          { "type" => c["type"], "category" => cat, "raw" => raw, "pen" => c["pen"].to_f,
            "bypass" => c["bypass"] == true, "_base" => base, "_bonus" => bonus, "_pre" => raw, "_stat" => weights }
        end
        # A hook may change components, never make them invalid numbers.
        Array(formula(:damage, comps, ctx)).select { |c| c.is_a?(Hash) && c["type"] }.each do |c|
          c["raw"] = Combat.num(c["raw"], 0.0, cap)
          c["pen"] = Combat.num(c["pen"], 0.0, cap)
        end
      end

      def damage_category(type) = gear.enabled? ? (gear.defs.damage(type)&.[]("category") || "physical") : "physical"

      # Phase 9, target side: armor at the part hit, shields that blocked,
      # the target combatant's Durability, resistances and cover, component
      # by component, never beyond the policy's maximum unless the target
      # is explicitly immune.
      def mitigate!(comps, ctx, o)
        mp = policy("mitigation")
        defender = ctx.target
        covers = o.part ? part_covers(defender, o.part) : nil
        prot, resist = armor_at(defender, covers)
        immune = immunities(defender)
        natural = natural_resist(defender)
        layers = mp["layers"].to_f
        # armour and shields take from a round's blow what they
        # took from the blows it stands for
        tempo = mp["mode"] == "multiplicative" ? 1.0 : tempo_of(ctx.act)
        armor = 0.0
        prot.each_with_index { |(p, _), i| armor += p * (layers**i) }
        ctx.note(:target, "armor", armor)
        blocking = o.contact == "blocked" || (o.defense_result == "partial" && o.defense == "block")
        shield = blocking ? shields(defender).max_by { |s| s["block"].to_f } : nil
        absorb = shield ? shield["absorb"].to_f * shield["factor"].to_f * mp["shield"].to_f * tempo_of(ctx.act) : 0.0
        ctx.note(:target, "shield_absorb", absorb) if shield
        dur = Formulas.weighted(self, Side.new(defender, ctx.target_controller), mp["durability_stats"], ctx, "durability", Formulas::DEFENDER)
        dur_red = mp["durability"].to_f * dur / (dur + ref)
        maxm = mp["max"].to_f
        mode = mp["mode"]
        comps.each do |c|
          v = c["raw"]
          t = c["type"]
          if immune.include?(t)
            c["final"] = 0.0
            c["immune"] = true
            next
          end
          eff = c["bypass"] ? 0.0 : [armor - c["pen"], 0.0].max * tempo
          res = (resist[t].to_f + natural[t].to_f + (shield ? shield.dig("resist", t).to_f : 0.0)).clamp(-1.0, maxm)
          dr = Array(mp["durability_categories"]).include?(c["category"]) ? dur_red : 0.0
          after = case mode
                  when "multiplicative" then v * (10.0 / (10.0 + eff))
                  when "threshold" then v <= eff ? 0.0 : v
                  else [v - eff, 0.0].max
                  end
          by = { "armor" => v - after } # what each stage took, for the technical view only
          was = after
          after *= (1.0 - res)
          by["resistance"] = was - after
          was = after
          after *= (1.0 - dr)
          by["durability"] = was - after
          if absorb.positive?
            took = [after, absorb].min
            absorb -= took
            after -= took
            c["absorbed"] = took
            by["shield"] = took
          end
          c["by"] = by.transform_values { |x| x.round(3) }
          # No stacking of armor, resistance and Durability beyond the
          # maximum: something always gets through (unless a shield took it).
          after = [after, v * (1.0 - maxm)].max unless o.contact == "blocked"
          c["armor"] = eff.round(3)
          c["resist"] = res.round(3)
          c["final"] = Combat.num(after, 0.0, policy("max_damage").to_f)
        end
        o.wear << [:armor, prot.first[1], comps.sum { |c| c["raw"] - c["final"] }] if prot.first
        o.wear << [:shield, shield["item"], comps.sum { |c| c["absorbed"].to_f }] if shield
        Array(formula(:mitigation, comps, ctx)).each { |c| c["final"] = Combat.num(c["final"], 0.0, policy("max_damage").to_f) if c.is_a?(Hash) }
      end

      # Immunity is never derived: only the entity's (or its prototype's)
      # explicit combat "immune" list grants it.
      def immunities(actor)
        list = Array(proto_combat(actor)["immune"]) + Array(actor["immune"])
        list.map(&:to_s)
      end

      def natural_resist(actor)
        h = actor["resist"]
        h.is_a?(Hash) ? h : {}
      end

      # -- consequences ---------------------------------------------------------------------

      # Phase 10, at most once per strike (op id): the target combatant's
      # health (never the controller's: occupants are listed in the event
      # for systems that model them), then wear, injuries, threat,
      # interruption and defeat.
      def apply!(a, o, comps, hit)
        dp = policy("damage")
        defender = o.defender
        raw = comps.sum { |c| c["raw"] }
        total = comps.sum { |c| c["final"] }
        total = Formulas.round(total, dp["rounding"])
        total = [total, dp["minimum_hit"].to_f].max if total.positive? && o.contact == "hit"
        o.raw = raw.round(2)
        o.final = total
        o.prevented = (raw - total).round(2)
        o.components = comps
        publish(:combat_damage_calculated, outcome: o)
        publish(:combat_damage_mitigated, outcome: o)
        shares = nil
        if total.positive? && (vital = vital_id(defender)) && rpg.resources? && rpg.block(defender)&.has_resource?(vital)
          op = "hit#{@op_prefix}#{a.id}#{defender.id}#{hit}#{o.projectile ? o.projectile[:id] : ''}".gsub(/[^a-zA-Z0-9]/, "")[0, 60]
          # An extension may take part of the blow on another entity (a
          # synchronized companion): [[entity, resource, amount]], amounts it
          # can actually lose. The defender takes the rest; one transaction,
          # so the damage is split, never added to or healed.
          shares = @extensions.empty? ? nil : Array(ext_value(:share_damage, defender, total.to_f, a)).select { |_, _, n| n.to_f.positive? }
          rpg.atomic(reason: :damage, op_id: op) do |x|
            taken = total.to_f
            shares&.each do |e, res, n|
              x.on(e).consume(res, n.to_f)
              taken -= n.to_f
            end
            x.on(defender).consume(vital, taken, partial: true) if taken.positive?
          end
          @stats[:damage] += total
        end
        if total.positive?
          publish(:combat_damage_applied, outcome: o, target: defender, amount: total, occupants: occupants(defender), act: a, hit: hit)
        end
        wear!(a, o)
        if total.positive?
          if (eng = engagement_of(a.actor) || a.engagement)
            eng.note_damage(defender, a.actor, total)
            eng.add_threat(defender, a.actor, total * policy("threat")["damage"].to_f) if threat_enabled?
            touch(eng)
          end
          o.injury = injure!(defender, o, comps) if injuries_enabled? && (@extensions.empty? || ext_value(:injuries?, defender) != false)
          stagger!(a, o)
        end
        shares&.each { |e, _, _| check_defeat(e, by: a.actor, act: a) }
        check_defeat(defender, by: a.actor, act: a)
      rescue RPG::ResourceService::DuplicateOperation
        @stats[:duplicate_hits] += 1
      end

      def stagger!(a, o)
        chance = a.defn["stagger"].to_f
        chance += 0.3 if o.crit
        return unless chance.positive? && (a.rng || rng_for(a)).rand < chance

        interrupt(o.defender, by: a.actor, source: "stagger")
        set_state(o.defender, "staggered", source: "hit") if @defs.state("staggered")
      end

      # Equipment wear through the equipment system's own operation, on
      # the entities whose equipment took part.
      def wear!(a, o)
        return unless gear.enabled?
        return if practice_target?(o.defender) || practice_target?(o.attacker) # (1.0.26: training wears nothing out)

        w = policy("wear")
        hit = o.final.to_f.positive? || %w[blocked parried].include?(o.contact)
        prof = a.profile || {}
        if hit && (id = prof["item"]) && !prof["thrown"] && (item = @engine.world.find(id))
          amt = w["weapon"].to_f * (1.0 + (w.dig("types", prof.dig("components", 0, "type").to_s) || 0).to_f)
          degrade(item, amt, o)
        end
        o.wear.each do |kind, item, amount|
          next unless item && amount.to_f.positive?

          degrade(item, amount.to_f * w[kind.to_s].to_f, o)
        end
        degrade(o.blocked_by, w["weapon"].to_f, o) if o.contact == "parried" && o.blocked_by
      end

      # Wear gathers until it reaches policy wear.flush durability (1 by
      # default), then lands in one change: an item's view is rebuilt once
      # per point rather than once per blow. The rest lands when its holder
      # leaves combat or the engagement ends.
      def degrade(item, amount, o)
        return unless amount.positive? && item.world

        pend = (@wear_pending[item] || 0.0) + amount
        @stats[:wear] += 1
        publish(:combat_equipment_damaged, item: item, amount: amount, outcome: o)
        if pend >= (policy("wear")["flush"] || 1.0).to_f
          @wear_pending.delete(item)
          apply_wear(item, pend)
        else
          @wear_pending[item] = pend
        end
      end

      def apply_wear(item, amount)
        return unless item.world && amount.positive?

        gear.degrade(item, amount.round(3))
      rescue ValidationError => e
        Log.debug("combat wear: #{e.message}")
      end

      # Pending wear on what `actor` carries (or on everything).
      def flush_wear(actor = nil)
        return if @wear_pending.empty?

        due = @wear_pending.select { |item, _| actor.nil? || gear.carrier_of(item).equal?(actor) || !item.world }
        due.each do |item, n|
          @wear_pending.delete(item)
          apply_wear(item, n)
        end
      end
    end
  end
end
