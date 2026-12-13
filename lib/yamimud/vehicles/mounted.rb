# frozen_string_literal: true

module YamiMUD
  module Vehicles
    # Mounted combat (mixed into System): who fights when someone rides a
    # living mount and holds its reins. Machines (vehicles, mechs) are not
    # touched: their pilots always fight through them.
    #
    # A rider picks a mode ("mounted" command; kept on the character, prop
    # "mounted_combat"), from those the mount's control policy allows
    # (mounted_modes; its mounted_combat is the default):
    #
    #   rider  the rider fights in person: their own weapons, martial
    #          arts, unarmed blows, spells, skills, statistics and
    #          resources. The mount carries them and defends itself.
    #   mount  the mount fights (its bite, its hooves, its statistics); the
    #          rider steers.
    #   auto   decided when the fight starts (the rider if they hold a
    #          working weapon, else the mount) and then kept for the whole
    #          engagement: drawing, dropping, breaking or mending a weapon
    #          never changes who fights. Asking for something only the
    #          other one can do (a spell or a kick: the rider; a bite: the
    #          mount) hands the fight over, safely (Combat#hand_over).
    #
    # Every change of combatant during a fight is a hand-over: the old
    # combatant's declared and queued actions are cancelled and it stops
    # attacking on its own, the new one takes up its opponents and target
    # at the same distance; cooldowns, resources, injuries and abilities
    # stay each one's own. Rider and mount keep one place in the fight:
    # they move, flee and disengage together, on the mount's legs.
    module Mounted
      MODES = MOUNTED_MODES
      PREF = "mounted_combat"

      def mounted_latches = (@mounted_latch ||= {})

      # -- who is mounted ----------------------------------------------------------------

      # A rider holding the reins of a living mount.
      def mounted_pair?(rider, m)
        !m.nil? && controllable?(m) && biological?(m) && vehicle_of(rider).equal?(m) && combat.controlled(rider).equal?(m)
      end

      def mount_under(rider)
        m = combat.enabled? ? combat.controlled(rider) : nil
        mounted_pair?(rider, m) ? m : nil
      end

      def rider_holding(m)
        return nil unless combat.enabled?

        r = combat.controller_of(m, own: false)
        r && mounted_pair?(r, m) ? r : nil
      end

      # -- modes -------------------------------------------------------------------------

      def mounted_modes(m)
        pol = control_policy(m) || {}
        list = Array(pol["mounted_modes"]).map(&:to_s) & MODES
        return list unless list.empty?

        pol["rider_weapons"] == false ? %w[mount] : MODES
      end

      def mounted_default(m)
        pol = control_policy(m) || {}
        d = pol["mounted_combat"]&.to_s || (pol["rider_weapons"] == false ? "mount" : "auto")
        modes = mounted_modes(m)
        modes.include?(d) ? d : modes.first
      end

      # The mode in force for this rider on this mount: their choice when
      # the mount allows it, else the mount's default.
      def mounted_mode(rider, m)
        pref = rider[PREF].to_s
        mounted_modes(m).include?(pref) ? pref : mounted_default(m)
      end

      # The rider's own choice (kept between mounts), or nil.
      def mounted_preference(rider)
        p = rider[PREF].to_s
        MODES.include?(p) ? p : nil
      end

      # -- who fights ------------------------------------------------------------------------

      def pair_engaged?(r, m) = combat.engaged?(r) || combat.engaged?(m)

      # A rider holds a working weapon in hand.
      def armed?(actor)
        gear.enabled? && combat.hand_items(actor).any? { |i| (v = gear.view(i)).weapon && v.functional }
      end

      def auto_side(rider) = armed?(rider) ? :rider : :mount

      # The side an auto rider settled on, while it holds: for the whole
      # engagement, or for the instant it was chosen (a command choosing,
      # then engaging).
      def latched_side(rider, m)
        l = mounted_latches[rider] or return nil
        if l[:mount].equal?(m) && (pair_engaged?(rider, m) || l[:at] == combat.clock_now)
          return l[:side]
        end

        mounted_latches.delete(rider)
        nil
      end

      def latch!(rider, m, side) = mounted_latches[rider] = { mount: m, side: side, at: combat.clock_now }

      # In rider and mount modes the mode decides, unless a hand-over to its
      # side was refused mid-fight (reins taken while grappling...): then
      # whoever is fighting goes on, until the switch can be made or the
      # engagement ends.
      def side_now(rider, m)
        case (mode = mounted_mode(rider, m))
        when "rider", "mount" then latched_side(rider, m) || mode.to_sym
        else latched_side(rider, m) || auto_side(rider)
        end
      end

      def fixed_side(rider, m) = (mode = mounted_mode(rider, m)) == "auto" ? nil : mode.to_sym

      # Combat extension: does the controller fight in person?
      def fights_in_person?(controller, cb)
        return nil unless mounted_pair?(controller, cb)

        side_now(controller, cb) == :rider
      end

      # Combat extension: a member of a mounted pair that is not the one
      # fighting defends itself but never attacks on its own.
      def passive?(e)
        if (m = mount_under(e))
          side_now(e, m) != :rider
        elsif (r = rider_holding(e))
          side_now(r, e) != :mount
        end
      end

      # Combat extension: rider and mount share a place in the fight.
      def moves_with(e)
        if (m = mount_under(e)) then [m]
        elsif (r = rider_holding(e)) then [r]
        end
      end

      # Which of the pair an action belongs to: its `mounted` field (rider,
      # mount, active), else by what it uses: natural weapons are the
      # mount's; unarmed blows (martial arts) and weaponless abilities
      # (spells, skills: uses none) are the rider's; anything else is done
      # by whoever is fighting.
      def action_side(d)
        m = d["mounted"].to_s
        return m.to_sym if %w[rider mount].include?(m)
        return nil if m == "active"

        case d["uses"].to_s
        when "natural" then :mount
        when "unarmed", "none" then :rider
        end
      end

      # Combat extension: the combatant to perform `d` for the controller
      # (see Combat#ready_combatant). In auto, a hand-over when needed; in
      # a fixed mode, a refusal naming the way out.
      def ready_combatant(controller, cb, d, req = {})
        return nil unless mounted_pair?(controller, cb)

        want = action_side(d)
        side = side_now(controller, cb)
        # a fixed mode whose switch was refused earlier: try it again now;
        # still refused, whoever is fighting goes on
        if (fixed = fixed_side(controller, cb)) && side != fixed
          begin
            switch_mounted!(controller, cb, fixed, reason: :mode)
            side = fixed
          rescue ValidationError
            nil
          end
        end
        return(side == :rider ? controller : cb) if want.nil? || want == side

        case mounted_mode(controller, cb)
        when "rider"
          raise ValidationError, "Only #{cb.pn} can do that, and you are fighting in person ('mounted mount' or 'mounted auto' lets it)."
        when "mount"
          raise ValidationError, "You are leaving the fighting to #{cb.pn} ('mounted rider' or 'mounted auto' to fight in person)."
        end
        # Could the other one do it at all (cooldowns, costs, weapons, reach,
        # target)? A request that would fail changes nothing.
        req = req.to_h
        if d["kind"] == "attack" && req[:targets].to_a.empty? && !req[:dir] && (t = combat.fighter(side == :rider ? controller : cb).target)
          req = req.merge(targets: [t])
        end
        combat.preflight!(controller, want == :rider ? controller : cb, d, **req.slice(:targets, :dir, :room, :item, :data))
        switch_mounted!(controller, cb, want, reason: :action)
      end

      # Seconds the one taking over waits (the switch itself), from the
      # mount's control policy.
      def switch_delay(m) = (control_policy(m)&.[]("mounted_switch_delay") || Combat::Context::SWITCH_DELAY).to_f

      # Makes `side` the one fighting for the rider (handing the fight over
      # if they are in one). Undone if the hand-over is refused.
      def switch_mounted!(rider, m, side, reason:)
        from = side_now(rider, m) == :rider ? rider : m
        to = side == :rider ? rider : m
        prev = mounted_latches[rider]
        latch!(rider, m, side)
        return to if from.equal?(to) || !pair_engaged?(rider, m)

        begin
          combat.hand_over(rider, from, to, reason: reason, delay: switch_delay(m))
        rescue ValidationError
          prev ? mounted_latches[rider] = prev : mounted_latches.delete(rider)
          raise
        end
        @stats[:mounted_switches] = @stats[:mounted_switches].to_i + 1
        to
      end

      # The rider picks a mode ("mounted <mode>"). Mid-fight, switching to
      # a fixed mode hands the fight over if it changes who fights; auto
      # keeps whoever is fighting now until the engagement ends.
      def set_mounted_mode(rider, mode)
        mode = mode.to_s.downcase
        raise ValidationError, "Mounted combat modes: #{MODES.join(', ')}." unless MODES.include?(mode)

        m = mount_under(rider)
        if m && !mounted_modes(m).include?(mode)
          raise ValidationError, "#{m.name.capitalize} can only be fought #{mounted_modes(m).join(' or ')} (mode #{mounted_modes(m).join(', ')})."
        end
        unless m
          rider[PREF] = mode
          return mode
        end

        before = side_now(rider, m)
        old_pref = rider[PREF]
        old_latch = mounted_latches[rider]
        rider[PREF] = mode
        if pair_engaged?(rider, m)
          # auto keeps whoever fights; a fixed mode wants its own side
          latch!(rider, m, mode == "auto" ? before : mode.to_sym)
        else
          mounted_latches.delete(rider)
        end
        after = side_now(rider, m)
        if after != before && pair_engaged?(rider, m)
          begin
            combat.hand_over(rider, before == :rider ? rider : m, after == :rider ? rider : m, reason: :mode, delay: switch_delay(m))
          rescue ValidationError
            old_pref.nil? ? rider.delete_prop(PREF) : rider[PREF] = old_pref
            old_latch ? mounted_latches[rider] = old_latch : mounted_latches.delete(rider)
            raise
          end
          @stats[:mounted_switches] = @stats[:mounted_switches].to_i + 1
        end
        mode
      end

      # What the "mounted" command shows.
      def mounted_report(rider)
        pref = mounted_preference(rider) || "auto"
        m = mount_under(rider)
        return "Mounted combat: #{pref} (when you ride a mount and hold its reins)." unless m

        mode = mounted_mode(rider, m)
        who = side_now(rider, m) == :rider ? "you are fighting in person" : "#{m.pn} fights for you"
        lines = ["Mounted combat on #{m.name}: #{mode} (#{who})."]
        lines << "Your choice (#{pref}) isn't allowed on #{m.name}." if mounted_preference(rider) && mode != pref
        lines << "Allowed here: #{mounted_modes(m).join(', ')}." if mounted_modes(m).size < MODES.size
        lines.join("\n")
      end

      # -- reins taken and let go ----------------------------------------------------------------

      # Someone took the reins: mid-fight, whoever was fighting hands over
      # to the one the mode says (an auto rider already fighting on foot
      # keeps fighting in person).
      def mounted_reins_taken(rider, m)
        mounted_latches.delete(rider)
        return unless combat.enabled? && mounted_pair?(rider, m) && pair_engaged?(rider, m)

        side = case mounted_mode(rider, m)
               when "rider" then :rider
               when "mount" then :mount
               else combat.engaged?(rider) ? :rider : auto_side(rider)
               end
        latch!(rider, m, side)
        to = side == :rider ? rider : m
        from = side == :rider ? m : rider
        return unless combat.engaged?(from)

        begin
          combat.hand_over(rider, from, to, reason: :mounted, delay: switch_delay(m))
        rescue ValidationError => e
          # refused (grappling, not their turn...): whoever was fighting
          # goes on fighting; an auto rider stays with them
          latch!(rider, m, side == :rider ? :mount : :rider)
          rider.send_text("{yellow}#{e.message}{x}") if rider.respond_to?(:send_text)
        end
      end

      # The reins are let go (dismounting, thrown, knocked out): a mount
      # that was fighting for the rider hands the fight back to them, if
      # they can take it; it stops acting on their orders either way.
      def mounted_reins_released(rider, m, was)
        mounted_latches.delete(rider)
        return unless combat.enabled? && was.equal?(m) && combat.engaged?(m)

        begin
          combat.hand_over(rider, m, rider, reason: :dismounted, quiet: true, delay: switch_delay(m))
        rescue ValidationError
          # (knocked out, thrown while grappling...): the mount's orders go,
          # the rider takes up nothing
          combat.cancel_all(m, reason: :dismounted)
        end
      end

      def mounted_fight_over(actor)
        mounted_latches.delete_if { |r, l| !pair_engaged?(r, l[:mount]) && (r.equal?(actor) || l[:mount].equal?(actor) || actor.nil?) }
      end

      # A member of a pair joins a fight: an auto rider's side is settled
      # now (unless a command just chose it) and held for the engagement.
      def mounted_joined(actor)
        rider = mount_under(actor) ? actor : rider_holding(actor)
        return unless rider

        m = mount_under(rider)
        return unless mounted_mode(rider, m) == "auto"

        latch!(rider, m, auto_side(rider)) unless latched_side(rider, m)
      end

      def mounted_status(rider)
        m = mount_under(rider) or return nil
        { "mode" => mounted_mode(rider, m), "fighting" => side_now(rider, m).to_s, "modes" => mounted_modes(m) }
      end
    end
  end
end
