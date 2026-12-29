# frozen_string_literal: true

module YamiMUD
  module Combat
    # Combat states (mixed into Combat::System): content-defined states
    # (stunned, staggered, restrained, unconscious...) with priorities,
    # exclusions, durations, modifiers and the actions they restrict;
    # phase states (preparing, attacking, recovering) that come from the
    # current action; and grappling.
    #
    # States are saved with the entity (combat_data "st", wall-clock
    # expiry), so logging out does not shake off a stun.
    module States
      NO_STATES = {}.freeze

      def states(entity)
        return NO_STATES unless entity.combat_data?

        h = entity.combat_data["st"] or return NO_STATES
        now = wall_now
        live = h.select { |_, (until_t, _)| until_t.nil? || until_t.to_f > now }
        if live.size != h.size
          live.empty? ? entity.combat_data.delete("st") : entity.combat_data["st"] = live
          dirty(entity)
        end
        live
      end

      def has_state?(entity, id) = states(entity).key?(id.to_s)

      # Adds a state. A state excluded by a stronger one already present is
      # refused; states it excludes (weaker) end. Returns true if set.
      def set_state(entity, id, source: nil, duration: nil)
        d = @defs.state(id) or return false
        current = states(entity)
        current.each_key do |sid|
          other = @defs.state(sid) or next
          next unless Array(other["excludes"]).include?(d.id) || Array(d["excludes"]).include?(sid)
          return false if (other["priority"] || 0) > (d["priority"] || 0)
        end
        current.each_key { |sid| clear_state(entity, sid) if Array(d["excludes"]).include?(sid) }
        dur = duration || d["duration"]
        until_t = dur.to_f.positive? ? (wall_now + dur.to_f).round(3) : nil
        (entity.combat_data["st"] ||= {})[d.id] = [until_t, source.to_s[0, 60]]
        apply_state_mods(entity, d, dur)
        dirty(entity)
        mark_protocol(entity)
        @stats[:states] += 1
        tell(entity, "{yellow}#{d['message']}{x}") if d["message"]
        announce_transformation(entity, d) if state_kind(d) == "transformation" # (1.0.12)
        if d["helpless"] || Array(d["restricts"]).include?("all")
          interrupt(entity, source: "stun")
        elsif (x = preparing_in_rounds(entity)) && restricting_state(entity, x.defn) # (1.0.35: silenced, pinned...)
          interrupt(entity, source: "silence")
        end
        publish(:combat_state_changed, entity: entity, state: d.id, added: true)
        if until_t
          @timeline.after(dur.to_f, order: 8, key: skey(entity), label: "state #{d.id}") do
            clear_state(entity, d.id, expired: true) if (h = entity.combat_data["st"]) && h[d.id] && h[d.id][0].to_f <= wall_now + 0.001
          end
        end
        true
      end

      def clear_state(entity, id, expired: false)
        h = entity.combat_data["st"] or return false
        return false unless h.delete(id.to_s)

        entity.combat_data.delete("st") if h.empty?
        rpg.remove_modifiers(entity, source: "state:#{id}") if rpg.enabled? && rpg.block(entity)
        dirty(entity)
        mark_protocol(entity)
        d = @defs.state(id)
        if d&.[]("ends") && entity.world
          tell(entity, d["ends"])
        elsif expired && d && entity.world
          effects_ended(entity, [d.name]) # (1.0.12: gathered with others that end together)
        end
        publish(:combat_state_changed, entity: entity, state: id.to_s, added: false)
        kick_auto(entity) if entity.fighter
        true
      end

      def clear_state_from(entity, source)
        states(entity).each { |sid, (_, src)| clear_state(entity, sid) if src == source }
      end

      def apply_state_mods(entity, d, dur)
        mods = Array(d["mods"])
        return if mods.empty? || !rpg.enabled? || !rpg.block(entity)

        rpg.transaction(entity, reason: :state) do |tx|
          tx.remove_where(source: "state:#{d.id}")
          mods.each_with_index do |m, i|
            spec = m.merge("source" => "state:#{d.id}", "id" => "st:#{d.id}:#{i}", "category" => "state")
            spec["duration"] = dur if dur.to_f.positive?
            tx.apply(spec)
          end
        end
      rescue ValidationError => e
        Log.warn("combat state mods: #{e.message}")
      end

      # The state (or injury, or resource threshold, or disabled part) that
      # forbids an action, as words; nil when nothing does. (within: a state
      # over in that many seconds doesn't count.)
      def restricting_state(entity, d, within: nil)
        states(entity).each do |sid, (until_t, _)|
          s = @defs.state(sid) or next
          next if within && until_t && until_t <= wall_now + within
          r = Array(s["restricts"])
          return s.name.downcase if r.include?("all") || r.include?(d["category"]) || r.include?(d.id) || r.include?(d["kind"])
        end
        if (why = injury_restriction(entity, d) || part_restriction(entity, d))
          return why
        end
        if rpg.resources? && rpg.block(entity) && (hit = rpg.restriction(entity, d["category"]) || rpg.restriction(entity, "combat"))
          return hit[1].respond_to?(:name) ? hit[1].name.downcase : "exhausted"
        end
        nil
      end

      def helpless?(entity)
        return true if entity.fighter&.defeated
        return true if entity.combat_data["def"]

        states(entity).any? { |sid, _| @defs.state(sid)&.[]("helpless") }
      end

      def restrained?(entity) = entity.fighter&.grapple&.[](:role) == "held" || has_state?(entity, "restrained")

      # What one is doing, for status displays: content states and the
      # phase of the current action.
      def state_words(entity)
        out = states(entity).keys.map { |s| @defs.state(s)&.name || s }
        if (a = entity.fighter&.current)
          out << { "preparing" => (a.category == "aim" ? "aiming" : "preparing"), "executing" => (a.kind == "attack" ? "attacking" : "acting"),
                   "recovering" => "recovering", "waiting" => "ready" }[action_stage(a)]
        end
        out << "grappling" if entity.fighter&.grapple&.[](:role) == "holder"
        out << "in cover" if entity.fighter&.cover.to_i.positive?
        out.compact.uniq
      end

      # -- grappling -----------------------------------------------------------------------

      def grapple_action(a)
        case a.defn["grapple"]
        when "start" then start_grapple(a)
        when "escape" then escape_grapple(a)
        when "release" then release_grapple(a.actor)
        end
      end

      # Grabbing: the grappler's statistics (grapple.attack) against the
      # target's (grapple.defend); both bodies, so both combatants'.
      def start_grapple(a)
        t = a.target or return
        return tell(a.actor, "#{t.pn} is out of reach.") unless t.room.equal?(a.actor.room)
        return tell(a.actor, "You are already grappling.") if fighter(a.actor).grapple
        return tell(a.actor, "#{t.pn} is already held.") if fighter(t).grapple

        gp = policy("grapple")
        mine = Formulas.weighted(self, a.side, gp["attack"])
        theirs = Formulas.weighted(self, side_for(t), gp["defend"])
        c = Formulas.chance(gp["base"], Formulas.ratio(mine, theirs, ref), 0.6, 0.05, 0.9)
        c = 0.95 if helpless?(t)
        if Formulas.roll(a.rng || rng_for(a), policy("random")) < c
          now = clock_now
          fighter(a.actor).grapple = { with: t, role: "holder", since: now }
          fighter(t).grapple = { with: a.actor, role: "held", since: now }
          set_band(a.actor, t, 0) if bands?
          set_state(t, "restrained", source: "grapple:#{a.actor.id}") if @defs.state("restrained")
          interrupt(t, source: "grapple")
          tell(a.actor, "You seize #{t.pn}!")
          tell(t, "{red}#{a.actor.pn} seizes you!{x}")
          tell_room(a.actor.room, "#{a.actor.pn} seizes #{t.pn}.", except: listeners(a.actor) + listeners(t))
          publish(:combat_grapple_started, holder: a.actor, held: t)
          @stats[:grapples] += 1
          schedule_grapple_upkeep(a.actor, t, now)
        else
          tell(a.actor, "#{t.pn} slips your grasp.")
          tell(t, "#{a.actor.pn} tries to seize you, but you slip free.")
        end
      end

      # A hold costs its holder to keep (grapple.maintain every interval)
      # and cannot last beyond grapple.max_seconds: no indefinite restraint.
      def schedule_grapple_upkeep(holder, held, since)
        gp = policy("grapple")
        @timeline.after(gp["interval"].to_f, order: 7, key: skey(holder), label: "grapple") do
          g = fighter(holder).grapple
          next unless g && g[:with].equal?(held) && g[:since] == since

          if clock_now - since >= gp["max_seconds"].to_f || !alive?(holder) || !held.room.equal?(holder.room)
            release_grapple(holder)
          elsif !pay_defense(holder, gp["maintain"] || {})
            tell(holder, "You can't keep your hold.")
            release_grapple(holder)
          else
            schedule_grapple_upkeep(holder, held, since)
          end
        end
      end

      def escape_grapple(a)
        g = fighter(a.actor).grapple or return
        other = g[:with]
        return release_grapple(a.actor) if g[:role] == "holder"

        gp = policy("grapple")
        mine = Formulas.weighted(self, a.side, gp["defend"])
        theirs = Formulas.weighted(self, side_for(other), gp["attack"])
        c = Formulas.chance(gp["escape"], Formulas.ratio(mine, theirs, ref), 0.6, 0.05, 0.95)
        if Formulas.roll(a.rng || rng_for(a), policy("random")) < c
          release_grapple(other)
          tell(a.actor, "You break free!")
          publish(:combat_grapple_escaped, actor: a.actor, from: other)
        else
          tell(a.actor, "You struggle, but #{other.pn} holds on.")
        end
      end

      def release_grapple(actor, quiet: false)
        f = actor.fighter or return
        g = f.grapple or return
        other = g[:with]
        f.grapple = nil
        if (fo = other&.fighter) && fo.grapple && fo.grapple[:with].equal?(actor)
          fo.grapple = nil
        end
        held = g[:role] == "held" ? actor : other
        clear_state(held, "restrained") if held && has_state?(held, "restrained")
        unless quiet
          tell(actor, "You let go of #{other.pn}.") if g[:role] == "holder"
          tell(other, "#{actor.pn} lets go of you.") if g[:role] == "holder"
        end
        publish(:combat_grapple_ended, actor: actor, other: other)
      end
    end
  end
end
