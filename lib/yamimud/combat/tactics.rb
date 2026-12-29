# frozen_string_literal: true

module YamiMUD
  module Combat
    # Defensive readiness, aiming, warnings of incoming attacks, guarding
    # and interception, fleeing and disengaging (mixed into Combat::System).
    module Tactics
      DEFENSES = %w[dodge block parry].freeze

      # A defense action: readies a stance (kept until changed) and, if an
      # attack is on its way, reacts to it within the action's window.
      def ready_defense(actor, kind, act: nil)
        f = fighter(actor)
        case kind
        when *DEFENSES
          f.stance = kind
          window = (act&.defn&.[]("window") || 1.5).to_f
          f.reaction = { kind: kind, until: clock_now + window }
          f.reaction = { kind: kind, until: act.data[:until], chosen: true } if act&.data&.[](:until) # (1.0.35)
          tell(actor, "You ready yourself to #{kind}.")
        when "guard"
          f.stance = nil
          set_state(actor, "guarding", source: "guard") if @defs.state("guarding")
          tell(actor, "You take a guarded stance.")
        when "intercept"
          ally = act&.target
          f.guarding = ally
          tell(actor, ally ? "You stand ready to intercept attacks on #{ally.pn}." : "You stand ready to intercept.")
        when "cover"
          take_cover(actor)
        end
        mark_protocol(actor)
        publish(:combat_defense_readied, actor: actor, defense: kind)
      end

      # Someone guarding the target may step in: their reflexes and
      # perception against the attack's speed (policy defense.intercept).
      def interceptor(target, a, via)
        room = target.room or return nil
        return nil if via && via[:intercept] == false

        room.contents.each do |g|
          next unless g.respond_to?(:fighter) && (fg = g.fighter) && fg.guarding.equal?(target)
          next if g.equal?(a.actor) || !alive?(g) || helpless?(g) || restrained?(g)

          spec = policy("defense")["intercept"]
          mine = Formulas.weighted(self, side_for(g), spec["weights"])
          theirs = Formulas.weighted(self, a.side, spec["against"])
          c = Formulas.chance(spec["base"], Formulas.ratio(mine, theirs, ref), 0.6, 0.02, 0.9)
          next unless Formulas.roll(a.rng || rng_for(a), policy("random")) < c

          tell(g, "{green}You throw yourself in the way!{x}")
          tell_room(room, "#{g.pn} intercepts the attack on #{target.pn}!", except: listeners(g))
          publish(:combat_projectile_intercepted, interceptor: g, target: target, act: a) if via
          publish(:combat_attack_intercepted, interceptor: g, target: target, act: a)
          @stats[:intercepts] += 1
          return g
        end
        nil
      end

      # An attack starts executing: those it is aimed at may notice it
      # coming (a warning, and something to react to in time).
      def threaten(a)
        return if ranged_launch?(a)

        a.targets.each do |t|
          next unless t.room.equal?(a.actor.room)

          ft = fighter(t)
          ft.incoming << a.id
          ft.incoming.shift while ft.incoming.size > 8
          mark_protocol(t)
          next unless Combatant.player?(controller_of(t))

          per = stat(t, "perception")
          sees = Formulas.ratio(per, Formulas.weighted(self, a.side, policy("detection")["stealth"]), ref) >= 0.4
          next unless sees && a.data.dig(:timing, :exec).to_f >= 0.4

          # (a rider or an owner hears it through their mount or companion: by its name)
          own = a.defn["messages"]&.[]("incoming")
          tell(t, { "standard" => "{@hit_you}#{a.actor.pn} #{own || 'swings at you!'}{x}",
                    proxy: { "standard" => "{@hit_you}#{a.actor.pn} #{own ? "#{own.sub(/\byou\b/, t.name)}" : "swings at #{t.name}!"}{x}" },
                    cat: own ? nil : :warnings }) # (1.0.14: the plain one is a filter, off unless asked for)
        end
      end

      # -- aiming --------------------------------------------------------------------------

      def take_aim(a)
        t = a.target or return
        f = fighter(a.actor)
        f.aim = { target: t, bonus: (a.defn["aim"] || policy("accuracy")["aim"]).to_f, until: clock_now + 15, part: a.data[:part] }
        tell(a.actor, "You take aim at #{t.pn}#{a.data[:part] ? "'s #{part_name(t, a.data[:part])}" : ''}.")
      end

      # The aim bonus applies once, to the next attack on the same target.
      def aim_bonus(a, target)
        f = a.actor.fighter or return 0.0
        aim = f.aim or return 0.0
        return 0.0 unless aim[:target].equal?(target) && aim[:until] >= clock_now

        f.aim = nil
        a.data[:part] ||= aim[:part]
        aim[:bonus]
      end

      # -- leaving a fight ---------------------------------------------------------------------

      # Fleeing: away through an exit, against the fastest opponent in the
      # room (Speed by default; policy flee). Restrained fighters can't.
      def flee!(a)
        actor = a.actor
        return tell(actor, "You are held fast!") if restrained?(actor)

        room = actor.room
        exits = room.exits.values.reject { |ex| ex.closed? || ex.secret? || ex.expired? || !exit_usable?(actor, ex) }
        exits = exits.select { |ex| ex.direction == a.dir } if a.dir
        return tell(actor, "There is nowhere to run!") if exits.empty?

        fp = policy("flee")
        pair = partners(actor)
        chasers = (opponents(actor) + pair.flat_map { |p| opponents(p) }).uniq.select { |o| o.room.equal?(room) && !helpless?(o) }
        chasers -= pair
        unless chasers.empty?
          # a mounted rider runs on the mount's legs
          runner = carrier(actor)
          mine = Formulas.weighted(self, runner ? side_for(runner) : a.side, fp["weights"])
          theirs = chasers.map { |o| Formulas.weighted(self, side_for(o), fp["against"]) }.max
          c = Formulas.chance(fp["base"], Formulas.ratio(mine, theirs, ref), 0.6, 0.05, 0.95)
          unless Formulas.roll(a.rng || rng_for(a), policy("random")) < c
            tell(actor, "{yellow}You try to flee, but can't get away!{x}")
            tell_room(room, "#{actor.pn} tries to flee!", except: listeners(actor))
            return
          end
        end
        pay_defense(actor, fp["costs"] || {})
        ex = exits[(a.rng || rng_for(a)).rand(exits.size)]
        dest = @engine.world.room(ex.to) or return
        leave(actor, reason: :fled)
        pair.each { |p| leave(p, reason: :fled) if engaged?(p) }
        tell(actor, "You flee #{ex.direction}!")
        move_combatant(actor, dest, direction: ex.direction)
        @stats[:fled] += 1
        publish(:combat_fled, actor: actor, from: room, to: dest, direction: ex.direction)
        chasers.each { |o| (fo = o.fighter) && (fo.last_known[actor.id] = dest.id) }
      end

      # Disengaging: stop fighting without leaving, possible when no
      # opponent is close (beyond melee) or after outpacing them.
      def disengage!(a)
        actor = a.actor
        near = opponents(actor).select do |o|
          o.room.equal?(actor.room) && (!bands? || (band_between(actor, o) || 0) <= (@defs.band_index(policy("default_band")) || 0))
        end
        if near.any?
          fp = policy("flee")
          mine = Formulas.weighted(self, a.side, fp["weights"])
          theirs = near.map { |o| Formulas.weighted(self, side_for(o), fp["against"]) }.max
          c = Formulas.chance(fp["base"].to_f - 0.1, Formulas.ratio(mine, theirs, ref), 0.6, 0.05, 0.9)
          unless Formulas.roll(a.rng || rng_for(a), policy("random")) < c
            return tell(actor, "You can't break away.")
          end
        end
        eng = engagement_of(actor)
        opponents(actor).each { |o| eng.calm(actor, o) }
        partners(actor).each { |p| (pe = engagement_of(p)) && opponents(p).each { |o| pe.calm(p, o) } }
        tell(actor, "You disengage.")
        tell_room(actor.room, "#{actor.pn} disengages.", except: listeners(actor))
        leave(actor, reason: :disengaged)
      end
    end
  end
end
