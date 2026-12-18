# frozen_string_literal: true

module YamiMUD
  module Combat
    # Engagement management (mixed into Combat::System): who fights whom.
    # One engagement per actor; attacking someone in another engagement
    # merges the two. Fighters need not share a room.
    module Engagements
      def engagement_of(actor) = actor.fighter&.engagement
      def engaged?(actor) = !engagement_of(actor).nil?
      def engagements = @engagements.values

      def hostile?(a, b)
        e = engagement_of(a)
        e && e.member?(b) && e.hostile?(a, b)
      end

      def opponents(actor)
        e = engagement_of(actor) or return []
        e.hostiles_of(actor).select { |b| alive?(b) && e.member?(b) }
      end

      # A starts fighting B (both join an engagement, made hostile). Checks
      # the combat rules first; raises ValidationError with the reason.
      # `who` may be a controller: the combatant it operates engages.
      def engage(who, target, kind: nil, quiet: false)
        attacker = combatant_of(who)
        unless @extensions.empty?
          # Someone inside a vehicle is fought through it; from inside, nobody
          # can start a fight as a person (only by working the vehicle).
          if (cover = ext_value(:cover_of, target))
            target = cover
          end
          raise ValidationError, "You can't reach anyone from inside #{ext_value(:cover_of, attacker).name}." if ext_value(:cover_of, attacker)
        end
        raise ValidationError, "You can't fight yourself." if attacker.equal?(target) || who.equal?(target)

        if (why = restriction(controller_of(attacker), target, combatant: attacker))
          raise ValidationError, why
        end
        ea = engagement_of(attacker)
        eb = engagement_of(target)
        eng = if ea && eb && !ea.equal?(eb) then merge(ea, eb)
              elsif ea then ea
              elsif eb then eb
              else start_engagement(attacker, kind: kind || consent_kind(attacker, target))
              end
        fresh = !eng.hostile?(attacker, target)
        join(attacker, eng)
        join(target, eng)
        eng.make_hostile(attacker, target)
        eng.last_activity = clock_now
        fa = fighter(attacker)
        fa.last_hostile = wall_now
        fighter(target).last_hostile = wall_now
        set_target(attacker, target) if fa.target.nil? || !alive?(fa.target) || !eng.hostile?(attacker, fa.target)
        ft = fighter(target)
        set_target(target, attacker, quiet: true) if ft.target.nil? || !eng.hostile?(target, ft.target)
        if fresh
          seed_distance(eng, attacker, target)
          publish(:combat_hostility, engagement: eng, attacker: attacker, target: target)
          ai_alerted(target, attacker) unless quiet
        end
        eng
      end

      def start_engagement(actor, kind: "normal")
        id = "e#{@eng_seq += 1}"
        seed = @seed_source ? @seed_source.call(id) : Random.new_seed % (2**31)
        eng = Engagement.new(id, started: clock_now, seed: seed, mode: mode_for(actor), kind: kind)
        @engagements[id] = eng
        @stats[:engagements] += 1
        schedule_timeout(eng)
        publish(:combat_started, engagement: eng)
        eng
      end

      def join(actor, eng, side: nil)
        return eng if eng.member?(actor)

        old = engagement_of(actor)
        leave(actor, reason: :moved) if old && !old.equal?(eng)
        ensure_combat_stats(actor)
        eng.members[actor] = { "side" => side || side_of(actor), "joined" => clock_now }
        f = fighter(actor)
        # Order among simultaneous events: by when fighters joined (stable
        # for a replay), not by their ids.
        f.skey = format("%<e>s.%<n>04d", e: eng.id, n: eng.members.size)
        f.engagement = eng
        f.auto = mode_def(eng)&.[]("auto_attack") != false || ai_controlled?(actor)
        ds = mode_def(eng)&.[]("default_stance")
        f.stance ||= actor.combat_data["stance"] || (ds == "none" ? nil : ds)
        @active[actor] = true
        @stats[:joined] += 1
        mark_protocol(actor)
        publish(:combat_participant_joined, engagement: eng, actor: actor)
        start_turns(eng) if turn_based?(eng) && eng.turn.nil?
        eng
      end

      def merge(a, b)
        keep, gone = a.size >= b.size ? [a, b] : [b, a]
        gone.members.each do |actor, m|
          keep.members[actor] = m
          actor.fighter.engagement = keep
        end
        gone.hostile.each { |x, h| h.each_key { |y| keep.make_hostile(x, y) } }
        keep.distance.merge!(gone.distance) { |_, k, _| k }
        gone.threat.each { |x, t| t.each { |y, v| keep.add_threat(x, y, v) } }
        gone.damage.each { |v, d| d.each { |att, n| keep.note_damage(v, att, n) } }
        gone.ended = true
        @engagements.delete(gone.id)
        publish(:combat_merged, engagement: keep, merged: gone.id)
        keep
      end

      # Leaves combat: actions are cancelled (with their refund policy).
      def leave(actor, reason: :left)
        f = actor.fighter or return
        eng = f.engagement or return
        cancel_all(actor, reason: reason)
        eng.remove(actor)
        f.engagement = nil
        f.target = nil
        f.clear_inherited!
        f.grapple && release_grapple(actor, quiet: true)
        f.stance = nil unless reason == :moved
        @active.delete(actor)
        flush_wear(actor)
        mark_protocol(actor)
        eng.actors.each { |a| (fa = a.fighter) && fa.target.equal?(actor) && retarget(a) }
        publish(:combat_participant_left, engagement: eng, actor: actor, reason: reason)
        check_end(eng)
      end

      def check_end(eng)
        return if eng.ended
        return end_engagement(eng, :over) if eng.members.size < 2 || !eng.any_hostility?

        nil
      end

      def end_engagement(eng, reason = :over)
        return if eng.ended

        eng.ended = true
        @engagements.delete(eng.id)
        eng.actors.each do |a|
          cancel_all(a, reason: :ended)
          if (f = a.fighter)
            f.engagement = nil
            f.target = nil
            f.clear_inherited!
            release_grapple(a, quiet: true) if f.grapple
          end
          @active.delete(a)
          mark_protocol(a)
          flush_wear(a)
        end
        archive(eng, reason)
        publish(:combat_ended, engagement: eng, reason: reason)
      end

      # Stops hostility between two (surrender accepted, peace made).
      def calm(a, b)
        eng = engagement_of(a) or return
        eng.calm(a, b)
        [a, b].each { |x| (f = x.fighter) && (f.target.equal?(a) || f.target.equal?(b)) && retarget(x) }
        check_end(eng)
      end

      def set_target(actor, target, quiet: false)
        f = fighter(actor)
        return if f.target.equal?(target)

        f.target = target
        f.last_known[target.id] = target.room&.id if target
        mark_protocol(actor)
        publish(:combat_target_selected, actor: actor, target: target) unless quiet
        kick_auto(actor)
      end

      # Picks the next opponent (threat when enabled, else the nearest).
      def retarget(actor)
        f = actor.fighter or return
        list = opponents(actor)
        f.target = list.empty? ? nil : best_target(actor, list)
        mark_protocol(actor)
        kick_auto(actor) if f.target
      end

      def best_target(actor, list)
        eng = engagement_of(actor)
        t = eng&.threat&.[](actor)
        return list.max_by { |b| [t[b] || 0.0, -distance_rooms(actor, b).to_i] } if t && threat_enabled?

        list.min_by { |b| [distance_rooms(actor, b) || 99, b.id] }
      end

      def threat_enabled? = policy("threat")["enabled"] != false

      def add_threat(of, toward, amount)
        return unless threat_enabled?

        eng = engagement_of(of) or return
        eng.add_threat(of, toward, amount)
      end

      # Threat decays over time (done lazily at each decision).
      def decay_threat(eng, dt)
        k = (1.0 - (policy("threat")["decay"].to_f * dt)).clamp(0.0, 1.0)
        eng.threat.each_value { |t| t.transform_values! { |v| v * k } }
      end

      # Engagements with no activity for engage_timeout seconds end.
      def schedule_timeout(eng)
        span = policy("engage_timeout").to_f
        @timeline.after(span / 2, order: 9, key: eng.id, label: "timeout #{eng.id}") do
          next if eng.ended

          if clock_now - eng.last_activity >= span && eng.actors.none? { |a| a.fighter&.busy? }
            end_engagement(eng, :timeout)
          else
            schedule_timeout(eng)
          end
        end
      end

      # A fighter without statistics of its own (an NPC whose prototype set
      # none) gets the definitions' starting values: combat reads them.
      def ensure_combat_stats(actor)
        return unless rpg.enabled?

        b = rpg.block(actor)
        return unless b.nil? || (!b.stats_given? && !rpg.defs.stats.empty?)

        rpg.ensure_stats(actor, {})
        # Equipment worn before it had statistics now gives its modifiers.
        gear.refresh(actor) if equips?(actor)
      rescue ValidationError => e
        Log.debug("combat stats for #{actor.id}: #{e.message}")
      end

      # (1.0.10) Support given in a fight (healing, protection, help an
      # ally's effect gave): credited to `actor` on the ally's side of the
      # ally's engagement, for reward policies that count support. Helping
      # oneself, or someone not fighting, isn't support.
      def note_support(actor, ally, amount)
        return false if actor.nil? || ally.nil? || actor.equal?(ally) || !amount.to_f.positive?

        eng = engagement_of(ally) or return false
        side = eng.members[ally]&.[]("side") or return false
        eng.note_support(actor, side, amount)
        true
      end

      def side_of(actor)
        Combatant.player?(actor) ? "c:#{actor.name.downcase}" : "n:#{actor.id}"
      end

      def touch(eng) = eng && (eng.last_activity = clock_now)
    end
  end
end
