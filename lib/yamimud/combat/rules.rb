# frozen_string_literal: true

module YamiMUD
  module Combat
    # Combat rules (mixed into Combat::System): safe rooms, protected
    # entities, player-versus-player areas and consent (duels, sparring),
    # separate universes, logging out mid-fight and link-dead fighters,
    # and which combat mode applies where. Checked when an action is
    # declared, when it executes, as a projectile travels, and on impact.
    module Rules
      # Why `controller` (through its combatant) may not attack `target`;
      # nil when it may.
      def restriction(controller, target, impact: false, act: nil, combatant: nil)
        cb = combatant || combatant_of(controller)
        return "That isn't there." unless target&.world && target.room
        return "You can't attack yourself." if target.equal?(cb) || target.equal?(controller)
        return "#{target.pn} can't be attacked." unless Combatant.valid?(target)
        return "#{target.pn} can't be attacked." if protected?(target)
        # (1.0.26) a practice target may be struck in a safe room (and may answer)
        unless practice_target?(target) || practice_target?(cb)
          return "This is a safe place." if safe_room?(cb.room) || safe_room?(target.room)
        end
        return "#{target.pn} is beyond this world's reach." if universe(cb.room) != universe(target.room)

        tc = controller_of(target)
        # A companion fights for its owner: player-against-player rules
        # apply between owners (and nobody turns on their own side).
        unless @extensions.empty?
          controller = ext_value(:owner_of, controller) || controller
          tc = ext_value(:owner_of, tc) || tc
          return "#{target.pn} is on your side." if controller.equal?(tc) && !target.equal?(controller) && !cb.equal?(controller) && Combatant.player?(controller)
          return "You can't attack your own companion." if controller.equal?(tc) && cb.equal?(controller) && !target.equal?(controller)
        end
        if Combatant.player?(controller) && Combatant.player?(tc) && !controller.equal?(tc)
          # (1.0.0) an extension may lift the default rule for these two
          # (faction warfare between players at war); nopvp and safe rooms
          # are its to respect
          unless pvp_allowed?(cb.room, target.room) || consented?(controller, tc) ||
                 (!@extensions.empty? && ext_value(:pvp_permitted?, controller, tc, cb, target) == true)
            return "You can't attack other players here."
          end
        end
        # (1.0.0) an extension's own rule (a party without friendly fire)
        if !@extensions.empty? && (why = ext_value(:attack_restriction, controller, tc, cb, target))
          return why.to_s
        end
        @defs.hooks[:restrictions].each do |hook|
          why = guarded("combat restriction") { hook.call(cb, target, { controller: controller, impact: impact, act: act }, api) }
          return why.to_s if why.is_a?(String)
        end
        nil
      end

      # (1.0.26) A target to train on (a prototype's combat "practice":
      # true: a post, a range target, a sparring frame): struck in a safe
      # room too, and worth nothing: no skill practice, no records, no
      # rewards (docs/COMBAT.md#practice-targets-1026). An entity's own
      # "practice" property decides before its prototype's, and may name
      # what the target does give: npc["practice"] = ["skills"].
      def practice_target?(e) = !!practice_of(e)

      # Whether a practice target withholds a gain ("skills", "bond" (a companion's) or "records").
      def practice_withholds?(e, gain)
        p = practice_of(e)
        p ? !Array(p).map(&:to_s).include?(gain) : false
      end

      def practice_of(e)
        return nil unless e.is_a?(Mobile)

        p = e["practice"]
        p = proto_combat(e)["practice"] if p.nil?
        p unless p == "false"
      end

      def protected?(e)
        return true if e.respond_to?(:flag?) && (e.flag?("protected") || e.flag?("no_attack"))

        proto_combat(e)["protected"] == true
      end

      def safe_room?(room)
        return false unless room

        flag = policy("safe_flag")
        room.flag?(flag) || room.area&.flags&.include?(flag) || false
      end

      def pvp_allowed?(*rooms)
        rooms.all? do |r|
          next false if r.flag?("nopvp") || r.area&.flags&.include?("nopvp")

          policy("pvp") || r.flag?("pvp") || r.flag?("arena") || r.area&.flags&.include?("pvp") || false
        end
      end

      def universe(room) = room&.area&.props&.[]("universe")

      # -- consent: duels and sparring ---------------------------------------------------

      def offer(challenger, other, kind)
        raise ValidationError, "You can't challenge yourself." if challenger.equal?(other)
        raise ValidationError, "#{other.pn} isn't a player." unless Combatant.player?(other)

        prune_consent!
        @offers[[other, challenger]] = { kind: kind, until: clock_now + 60 }
        tell(other, "{yellow}#{challenger.pn} challenges you to a #{kind}. Type '#{kind} #{challenger.name.downcase}' to accept.{x}")
        tell(challenger, "You challenge #{other.pn} to a #{kind}.")
      end

      # Accepting an offer starts the fight (the engagement remembers its
      # kind: duel and spar defeats follow their own death policies).
      def accept(acceptor, challenger, kind)
        o = @offers.delete([acceptor, challenger])
        raise ValidationError, "#{challenger.pn} hasn't challenged you to a #{kind}." unless o && o[:kind] == kind && o[:until] >= clock_now

        prune_consent!
        @consent[pair_key(acceptor, challenger)] = { kind: kind, until: clock_now + 3600 }
        engage(challenger, acceptor, kind: kind)
      end

      def consented?(a, b)
        c = @consent[pair_key(a, b)]
        c && c[:until] >= clock_now
      end

      def consent_kind(a, b)
        c = @consent[pair_key(controller_of(a), controller_of(b))]
        c && c[:until] >= clock_now ? c[:kind] : "normal"
      end

      def pair_key(a, b) = [a.id, b.id].sort.join("|")

      # Offers and consents expire; they are forgotten when they do (checked
      # as new ones are made, so both stay the size of what is current).
      def prune_consent!
        now = clock_now
        @offers.delete_if { |_, o| o[:until] < now }
        @consent.delete_if { |_, c| c[:until] < now }
      end

      # Allies: same side, or an NPC prototype's allies list, or players
      # not hostile to each other in the same engagement.
      def ally?(a, b)
        return true if a.equal?(b)
        return false if hostile?(a, b)
        # (1.0.0) an extension's allies (members of the same party)
        return true if !@extensions.empty? && ext_value(:ally?, a, b) == true

        pa = proto_combat(a)
        pb = proto_combat(b)
        return true if b.respond_to?(:proto_id) && Array(pa["allies"]).include?(b.proto_id)
        return true if a.respond_to?(:proto_id) && Array(pb["allies"]).include?(a.proto_id)

        eng = engagement_of(a)
        return false unless eng && eng.member?(b)

        eng.hostiles_of(a).any? { |x| eng.hostile?(b, x) }
      end

      # -- leaving combat ---------------------------------------------------------------------

      # No quitting in the middle of a fight (policy logout: block, for
      # logout_seconds after the last hostile act).
      def quit_allowed?(char)
        return true if policy("logout") == "allow"

        f = char.fighter
        return true unless f && f.engagement
        return true unless opponents(char).any?

        wall_now - f.last_hostile.to_f >= policy("logout_seconds").to_f
      end

      def keep_linkdead?(char) = enabled? && engaged?(char) && opponents(char).any?

      def linkdead(char)
        f = char.fighter or return
        case policy("linkdead")
        when "defend" then f.auto = false
        when "flee" then YamiMUD.best_effort("combat: auto-flee") { act(char, flee_action, by: :ai) }
        end
      end

      def flee_action = @defs.actions_in("flee").first&.id || "flee"

      # -- modes -----------------------------------------------------------------------------

      # The combat mode where a fight starts: the room's (prop
      # combat_mode), its area's, else the policy's default, among the
      # modes allowed there.
      def mode_for(actor)
        room = actor.room
        want = room&.[]("combat_mode") || room&.area&.props&.[]("combat_mode") || config("mode") || policy("default_mode")
        allowed = Array(room&.[]("combat_modes") || room&.area&.props&.[]("combat_modes"))
        allowed = Array(policy("modes")) if allowed.empty?
        want = allowed.first if !allowed.empty? && !allowed.include?(want)
        @defs.mode(want) ? want : @defs.all(:mode).keys.first
      end

      def mode_def(eng) = eng && @defs.mode(eng.mode)

      def turn_based?(eng) = mode_def(eng)&.[]("turn_based") == true

      def set_mode(eng, mode_id)
        raise ValidationError, "No such combat mode." unless @defs.mode(mode_id)

        eng.mode = mode_id
        eng.actors.each do |a|
          f = fighter(a)
          f.auto = mode_def(eng)["auto_attack"] != false || ai_controlled?(a)
          next if f.auto

          f.next_auto&.cancel!
          f.next_auto = nil
          cancel(f.current, reason: :cancelled) if f.current && f.current.data[:by] == :auto && f.current.phase == "preparing"
        end
        start_turns(eng) if turn_based?(eng)
      end

      # -- turns (turn-based modes) ----------------------------------------------------------------

      def start_turns(eng)
        order = eng.actors.select { |a| alive?(a) }.sort_by do |a|
          w = mode_def(eng)["initiative"] || { "reflexes" => 0.5, "speed" => 0.5 }
          [-(Formulas.weighted(self, side_for(a), w) + (rng_engagement(eng).rand * ref * 0.25)), a.id]
        end
        eng.turn = { order: order, index: 0, round: (eng.turn&.dig(:round) || 0) + 1, left: actions_per_turn(eng) }
        begin_turn(eng)
      end

      def actions_per_turn(eng) = (mode_def(eng)["actions_per_turn"] || 1).to_i

      def current_turn(eng) = eng.turn && eng.turn[:order][eng.turn[:index]]

      def my_turn?(actor)
        eng = engagement_of(actor)
        return true unless turn_based?(eng) && eng.turn

        current_turn(eng).equal?(actor)
      end

      def begin_turn(eng)
        return if eng.ended || eng.turn.nil?

        who = current_turn(eng)
        return next_turn(eng) unless who && eng.member?(who) && alive?(who)
        # one of a mounted pair that isn't fighting (it only defends) passes
        return next_turn(eng) if passive?(who)

        eng.turn[:left] = actions_per_turn(eng)
        eng.turn[:event]&.cancel!
        span = (mode_def(eng)["turn_seconds"] || policy("timing")["turn_seconds"]).to_f
        stamp = [eng.turn[:round], eng.turn[:index]]
        eng.turn[:event] = @timeline.after(span, order: 9, key: eng.id, label: "turn timeout") do
          next_turn(eng) if eng.turn && [eng.turn[:round], eng.turn[:index]] == stamp
        end
        tell(who, "{cyan}Your turn.{x}")
        mark_protocol(who)
        next_action(who)
      end

      def turn_used(actor)
        eng = engagement_of(actor)
        return unless turn_based?(eng) && eng.turn && current_turn(eng).equal?(actor)

        eng.turn[:left] -= 1
        next_turn(eng) if eng.turn[:left] <= 0
      end

      def next_turn(eng)
        return if eng.ended || eng.turn.nil?

        eng.turn[:index] += 1
        return start_turns(eng) if eng.turn[:index] >= eng.turn[:order].size

        begin_turn(eng)
      end
    end
  end
end
