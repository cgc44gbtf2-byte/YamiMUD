# frozen_string_literal: true

module YamiMUD
  module Combat
    # Combat actions (mixed into Combat::System): declaration, validation,
    # phases on the timeline (preparation, execution, travel, contact,
    # recovery, completion), queues, cooldowns, interruption, refunds and
    # automatic basic attacks. Nothing runs per tick: each phase is one
    # timeline event.
    module Actions
      # What a cooldown formula is asked about: whose, and which action's.
      CooldownOf = Struct.new(:actor, :defn)

      PHASE_ORDER = { "contact" => 1, "exec" => 2, "prep" => 3, "recover" => 4, "auto" => 6 }.freeze

      def action_def(id)
        return id if id.is_a?(Def)

        @defs.action(id) || @defs.find(:action, id)
      end

      # Declares an action. `who` is the controller deciding it; the action
      # is performed by the combatant it controls (itself in personal
      # combat), or by `as:` when given. Returns the Act (running or
      # queued); raises ValidationError with a reason the actor can read.
      # channel: a weapon system working alongside the combatant's main
      # action (a vehicle turret): who may use it, and how many may run at
      # once, is the vehicle system's to say (extension :authorize,
      # :max_channels).
      def act(who, action, targets: nil, target: nil, dir: nil, room: nil, item: nil, data: nil, by: nil, as: nil,
              channel: nil)
        raise ValidationError, "Combat is not enabled here." unless enabled?

        d = action_def(action) or raise ValidationError, "There is no such combat action."
        actor = as || ready_combatant(who, d, targets: Array(targets || target).compact.uniq, dir: dir, room: room, item: item,
                                                  data: data)
        if !actor.equal?(who) && !controller_of(actor).equal?(who) && !ext_value(:authorize?, who, actor, channel)
          raise ValidationError, "You aren't in control of #{actor.pn}."
        end
        flood!(who) unless by == :auto || by == :ai
        f = fighter(actor)
        a = Act.new(id: "a#{@act_seq += 1}", seq: @act_seq, defn: d, actor: actor, declared: clock_now,
                    controller: by == :auto ? controller_of(actor) : who)
        a.targets = Array(targets || target).compact.uniq
        a.dir = dir
        a.room = room
        a.weapon = item
        a.channel = channel&.to_s
        a.data = data || {}
        a.data[:by] = by
        if a.channel
          f0 = fighter(actor)
          raise ValidationError, "That weapon system is still busy." if f0.channel_busy?(a.channel)

          limit = (ext_value(:max_channels, actor) || 0).to_i
          raise ValidationError, "#{actor.pn} can't work that many systems at once." if f0.channels.size >= limit
        end
        validate!(a, declaring: true)
        ev = publish(:combat_action_declared, act: a, actor: actor)
        raise ValidationError, (ev.cancel_reason || "You can't do that now.") if ev.cancelled?

        publish(:combat_action_validated, act: a, actor: actor)
        @stats[:declared] += 1
        if a.channel
          begin_action(a)
          return a
        end
        rounds = rounds_def(f.engagement)
        initiative!(a) if rounds
        return strike_beside!(a, f, rounds) if rounds && a.data[:basic]
        return order_basics(a, f) if rounds && basics_order?(a, f, rounds) # (1.0.36)
        return react!(a, f, rounds) if rounds && d["reaction"] && round_opt(rounds, "reactions")
        return queue_round_action(a, f, rounds) if rounds && (f.busy? || f.held?(clock_now))

        if f.busy? || !my_turn?(actor) || f.held?(clock_now)
          raise ValidationError, "You are already doing as much as you can (#{f.queue.size} queued)." if f.queue.size >= policy("queue").to_i

          a.phase = "queued"
          f.queue << a
          mark_protocol(actor)
          return a
        end
        begin_action(a)
        a
      end

      # Phase 2: everything that must hold for an action to begin (and again
      # when its execution starts). Raises ValidationError.
      def validate!(a, declaring: false)
        actor = a.actor
        d = a.defn
        raise ValidationError, "You are in no state to fight." unless alive?(actor)
        raise ValidationError, "You can't do that here." if actor.room.nil?

        a.data[:validated_at] = clock_now if a.data

        if (s = restricting_state(actor, d, within: declaring ? wait_in_rounds(a) : nil))
          raise ValidationError, "You can't #{d.name.downcase} while #{s}."
        end
        # (1.0.11) a creature's own attacks are not players' to use
        raise ValidationError, "That isn't something you can do." if d["users"].to_s == "npcs" && actor.is_a?(Character)
        if !@extensions.empty? && (why = ext_value(:action_restriction, actor, d, a))
          raise ValidationError, why
        end
        if declaring
          ready = cooldown_left(actor, d, a.channel)
          # (1.0.35: in rounds, ready by its turn is soon enough)
          raise ValidationError, "#{d.name} isn't ready yet (#{ready.round(1)}s)." if ready > (wait_in_rounds(a) || 0) + 1e-6
        end
        (d["stats"] || {}).each do |key, min|
          e, st, = Formulas.resolve(a.side, key.to_s)
          raise ValidationError, "#{e.equal?(a.controller) && !a.side.same? ? 'You aren' : "#{possessive(actor)} isn"}'t #{stat_name(st).downcase} enough for that." if stat(e, st) < min.to_f
        end
        if d["requires"]
          ok, why = Gear::Conditions.check(@engine, actor, d["requires"])
          raise ValidationError, "You can't: #{why}." unless ok
        end
        # (1.0.0) an action a skill technique names: learned (or usable with the equipment)
        if (why = @engine.rpg.technique_check(actor, d.id))
          raise ValidationError, "You can't: #{why}."
        end
        if (hook = @defs.hooks.dig(:checks, d.id)) && (why = guarded("action check #{d.id}") { hook.call(actor, a, api) })
          raise ValidationError, why.to_s if why.is_a?(String)
        end
        if d["grapple"] == "escape" || d["grapple"] == "release"
          raise ValidationError, "You aren't grappling." unless fighter(actor).grapple
        elsif fighter(actor).grapple && fighter(actor).grapple[:role] == "held" && %w[move].include?(a.kind)
          raise ValidationError, "You are held fast."
        end
        # (1.0.23) a reload that can't happen is refused now, not lost later
        if declaring && d["category"] == "reload"
          why = reload_problem(actor)
          raise ValidationError, why if why

          # the weapon this reload is for, kept for when it finishes
          a.data[:reload_weapon] = wielded_weapons(actor).find { |i| loadable?(i) }
        end
        if d["defense"] == "counter" || d["category"] == "counter"
          raise ValidationError, "There is no opening to counter." unless fighter(actor).counter_until.to_f >= clock_now
        end
        case a.kind
        when "attack" then validate_attack!(a, declaring)
        when "move" then validate_move!(a)
        end
        nil
      end

      def validate_attack!(a, declaring)
        actor = a.actor
        if a.targets.empty? && a.dir.nil? && !area_action?(a)
          t = fighter(actor).target
          raise ValidationError, "Attack whom?" unless t

          a.targets = [t]
        end
        a.profile = attack_profile(actor, a.defn, a.weapon) if declaring || a.profile.nil?
        a.targets.each do |t|
          raise ValidationError, "#{t.pn} is no longer here." unless t.world && t.room
          raise ValidationError, "#{t.pn} is already beaten." unless alive?(t)
          raise ValidationError, "You can't attack yourself." if t.equal?(actor)
          if (why = restriction(actor, t))
            raise ValidationError, why
          end
        end
        validate_reach!(a)
        # Room for one more projectile, before anything is spent on it.
        if !a.data[:launch_slot] && ranged_launch?(a) && (why = projectile_capacity_problem(actor))
          raise ValidationError, why
        end
      end

      def validate_move!(a)
        d = a.defn
        raise ValidationError, "You aren't fighting anyone." if d["move"] && !engaged?(a.actor)
      end

      def area_action?(a) = !a.defn["pattern"].nil? || !a.profile&.[]("pattern").nil?

      # -- phases -----------------------------------------------------------------------

      def begin_action(a)
        actor = a.actor
        f = fighter(actor)
        a.engagement = engagement_of(actor)
        t = timing(a)
        # Costs are set aside for the preparation; an action that executes at
        # once (no preparation) spends them when it does, in one change.
        set_round_times!(a, t) if t.key?(:rounds) # (1.0.35: on the beat)
        later = t.key?(:rounds) ? a.exec_start > clock_now + Rounds::EPS : t[:prep].positive?
        # (1.0.35: in rounds always set aside first, so that what can't be
        # paid for takes nobody's round)
        later || t.key?(:rounds) ? reserve_costs!(a) : (a.data[:direct] = true)
        a.rng = rng_for(a)
        a.data[:timing] = t
        unless t.key?(:rounds)
          now = clock_now
          a.prep_end = now + t[:prep]
          a.exec_start = a.prep_end
          a.exec_end = a.exec_start + t[:exec]
          a.recover_end = a.exec_end + t[:recovery]
        end
        a.phase = later ? "preparing" : "executing"
        a.channel ? f.channels[a.channel] = a : f.current = a
        touch(a.engagement)
        @stats[:started] += 1
        publish(:combat_action_started, act: a, actor: actor)
        mark_protocol(actor)
        if t.key?(:rounds)
          cool_down!(a, "preparation")
          tell_chosen(a)
          schedule_preparation(a)
        else
          announce_start(a)
        end
        a.events << @timeline.at(a.exec_start, order: PHASE_ORDER["exec"], priority: a.priority, key: skey(actor),
                                               label: "exec #{a.id}") { begin_exec(a) }
        a
      end

      # Phase 3 ends, execution begins: the action is checked again (the
      # target may have moved, a door shut), then committed: costs are
      # spent and ammunition and projectiles made, all at once.
      def begin_exec(a)
        return if a.cancelled

        approached(a) if a.data[:approach_to]
        # Checked again, unless it was checked at this very instant (an
        # action with no preparation, declared and executed together).
        unless a.data[:validated_at] == clock_now && !a.data[:approach_to]
          begin
            weapon_kept!(a) if a.data[:timing]&.key?(:rounds)
            validate!(a)
          rescue ValidationError => e
            return strike_nothing(a, e.message) if a.data[:timing]&.key?(:rounds) && lost_target?(a)

            return cancel(a, reason: :invalid, message: e.message)
          end
        end
        commit!(a)
        a.phase = "executing"
        if a.data[:timing]&.key?(:rounds)
          cool_down!(a)
          end_stage_state(a)
        end
        mark_protocol(a.actor)
        if a.kind == "attack"
          threaten(a) unless a.data[:told_preparation]
          a.events << @timeline.at(a.exec_end, order: PHASE_ORDER["contact"], priority: a.priority, key: skey(a.actor),
                                                label: "contact #{a.id}") { execute(a) }
        else
          a.events << @timeline.at(a.exec_end, order: PHASE_ORDER["contact"], priority: a.priority, key: skey(a.actor),
                                                label: "perform #{a.id}") { perform(a) }
        end
      rescue ValidationError, RPG::InsufficientResource => e
        cancel(a, reason: :invalid, message: e.message)
      end

      # Phases 4-10 for an attack: launch (travel) or contact and resolution.
      def execute(a)
        return if a.cancelled
        return cancel(a, reason: :defeated) unless alive?(a.actor) || @batch_dying&.key?(a.actor)

        announce_ability(a)
        a.data[:landed] = true if a.data[:timing]&.key?(:rounds) && spent_by?(a.defn)
        if launches?(a)
          launch(a)
        elsif a.data[:launch] == false && (a.profile || {})["range"] && (gone = a.targets.reject { |t| t.room.equal?(a.actor.room) }).any?
          # Shot at someone beside you who stepped out before it was loosed:
          # it goes where they were (a miss), not after them.
          gone.each { |t| a.actor.send_text("#{t.pn} is no longer there.") if a.actor.respond_to?(:send_text) }
          (a.targets - gone).each { |t| (a.defn["hits"] || 1).to_i.times { |n| strike(a, t, hit: n) } }
        elsif area_action?(a)
          area_attack(a)
          flush_area(force: true, key: a.id) # (its gathered line, once every blow is in)
        else
          a.targets.each { |t| (a.defn["hits"] || 1).to_i.times { |n| strike(a, t, hit: n) } }
        end
        recover(a)
      end

      # Non-attack actions take effect at the end of their execution.
      def perform(a)
        return if a.cancelled
        # (an actor no longer in the world, or nowhere, does nothing)
        return cancel(a, reason: :gone) unless a.actor.world && a.actor.room

        d = a.defn
        announce_ability(a)
        if d["defense"]
          ready_defense(a.actor, d["defense"], act: a)
        elsif d["move"]
          move_bands(a)
        elsif d["grapple"]
          grapple_action(a)
        elsif d["category"] == "reload"
          # (1.0.23) a reload that can no longer happen is cancelled with its
          # reason: no performed or completed events, so no practice from it
          if (why = reload!(a))
            return cancel(a, reason: :failed, message: why)
          end
        elsif d["category"] == "aim"
          take_aim(a)
        elsif d["category"] == "take_cover"
          take_cover(a.actor)
        elsif d["category"] == "flee"
          flee!(a)
        elsif d["category"] == "disengage"
          disengage!(a)
        elsif d["category"] == "surrender"
          surrender!(a.actor)
        end
        set_state(a.actor, d["sets_state"], source: "action:#{d.id}") if d["sets_state"]
        a.data[:landed] = true if a.data[:timing]&.key?(:rounds) && spent_by?(a.defn)
        publish(:combat_action_performed, act: a, actor: a.actor)
        recover(a)
      end

      # Phase 11: recovery, then completion.
      def recover(a)
        release_launch_slot(a) # (a target that came close was struck instead)
        return if a.phase == "completed" # (its blow ended the fight)

        a.phase = "recovering"
        return complete(a) if a.data[:basic]

        if a.data[:timing]&.key?(:rounds) && !a.data[:reaction]
          stage_state(a, "recovery")
          schedule_recovery(a)
        end
        mark_protocol(a.actor)
        at = [a.recover_end, clock_now].max
        a.events << @timeline.at(at, order: PHASE_ORDER["recover"], priority: a.priority, key: skey(a.actor),
                                     label: "recover #{a.id}") { complete(a) }
      end

      def complete(a)
        return if a.cancelled || a.phase == "completed"

        a.phase = "completed"
        if a.data[:basic] # (1.0.36: beside the action; nothing waited for it)
          @stats[:completed] += 1
          publish(:combat_action_completed, act: a, actor: a.actor)
          return
        end
        f = fighter(a.actor)
        f.current = nil if f.current.equal?(a)
        if a.channel
          f.channels.delete(a.channel) if f.channels[a.channel].equal?(a)
          set_cooldown(a.actor, a.defn, a.channel) unless a.data[:cooled]
          @stats[:completed] += 1
          publish(:combat_action_completed, act: a, actor: a.actor)
          mark_protocol(a.actor)
          return
        end
        set_cooldown(a.actor, a.defn) unless a.data[:cooled]
        note_result(a, "completed") if a.data[:timing]&.key?(:rounds)
        pass_on_cooldown(a)
        @stats[:completed] += 1
        publish(:combat_action_completed, act: a, actor: a.actor)
        mark_protocol(a.actor)
        turn_used(a.actor)
        next_action(a.actor)
      end

      def next_action(actor)
        f = actor.fighter or return
        return if f.busy? || f.held?(clock_now)
        # queued orders wait for the actor's own turn (a turn ends while
        # its last action completes; a held combatant wakes mid-round)
        return if turn_based?(f.engagement) && !my_turn?(actor)

        while (q = f.queue.shift)
          begin
            validate!(q)
            ready_in_time!(q)
            return begin_action(q)
          rescue ValidationError, RPG::InsufficientResource => e
            tell(actor, "{yellow}#{e.message}{x}")
          end
        end
        # (1.0.35) in rounds everyone is always about something: a creature
        # decides on the beat, before its ordinary attack takes the round
        # (1.0.36: with basic attacks beside the action, on its beat event)
        if (d = rounds_def(f.engagement)) && ai_controlled?(actor) && !basics_def(d)
          wait = beat_at(f.engagement, d, automatic_beat(f, d)) - clock_now
          wait.positive? ? ai_think_soon(actor, wait) : ai_think(actor)
          return
        end
        kick_auto(actor)
        ai_ready(actor)
      end

      # Automatic basic attacks (modes with auto_attack): the next one is
      # declared when the fighter is free again.
      def kick_auto(actor)
        f = actor.fighter or return
        if f.auto && f.target && (d = rounds_def(f.engagement)) && basics_def(d) # (1.0.36)
          schedule_beat(actor, f, d, open_beat(f.engagement, d)) if (f.next_auto.nil? || f.next_auto.cancelled) && !passive?(actor)
          return
        end
        return unless f.auto && f.engagement && !f.busy? && f.queue.empty? && f.target
        return if passive?(actor) || f.held?(clock_now)
        # Players follow the mode; AI controllers decide (and attack) in any mode.
        return unless mode_def(f.engagement)&.[]("auto_attack") || ai_controlled?(actor)
        return if turn_based?(f.engagement) && !my_turn?(actor)
        return if f.next_auto && !f.next_auto.cancelled

        if (d = rounds_def(f.engagement)) # (1.0.35: on the beat)
          at = beat_at(f.engagement, d, automatic_beat(f, d))
          f.next_auto = @timeline.at(at, order: PHASE_ORDER["auto"], key: skey(actor), label: "auto #{actor.id}") do
            f.next_auto = nil
            auto_attack(actor)
          end
          return
        end
        gap = policy("timing")["min_gap"].to_f
        f.next_auto = @timeline.after(gap, order: PHASE_ORDER["auto"], key: skey(actor), label: "auto #{actor.id}") do
          f.next_auto = nil
          auto_attack(actor)
        end
      end

      def auto_attack(actor)
        f = actor.fighter or return
        return if f.busy? || !f.engagement || !alive?(actor) || passive?(actor)

        t = f.target
        return retarget(actor) unless t && alive?(t) && hostile?(actor, t)

        # (1.0.16) a player's automatic techniques first (used exactly as
        # typed: Combat::AutoTech); with none usable, the basic attack
        if @engine.respond_to?(:autotech)
          used = actor.is_a?(Character) ? guarded("autotech") { @engine.autotech.try!(actor, t) } : guarded("autotech") { @engine.autotech.try_companion!(actor, t) }
          return if used == true
        end

        id = ai_basic_action(actor, t) || policy("basic_action")
        act(actor, id, target: t, by: :auto)
      rescue ValidationError, RPG::InsufficientResource => e
        return unless f&.engagement

        # Out of reach, exhausted...: try again a little later (no tight loop).
        @timeline.after(1.0, order: PHASE_ORDER["auto"], key: skey(actor), label: "auto retry") { kick_auto(actor) }
        tell(actor, "{yellow}#{e.message}{x}") if Combatant.player?(controller_of(actor)) && !repeat_note?(actor, e.message)
      end

      # -- cancellation and interruption ---------------------------------------------------

      # (1.0.12) The same refusal again ("You do not have enough stamina",
      # whatever the numbers) within ten seconds is not told again: an
      # exhausted fighter's every automatic swing said it.
      NOTE_REPEAT = 10.0
      def repeat_note?(actor, message)
        f = actor.respond_to?(:fighter) ? actor.fighter : nil
        return false unless f

        key = message.to_s.gsub(/\d+(?:\.\d+)?/, "#")
        last, at = f.last_note
        now = clock_now
        return true if last == key && at && now - at < NOTE_REPEAT

        f.last_note = [key, now]
        false
      end

      def cancel(a, reason: :cancelled, message: nil)
        return if a.cancelled || a.phase == "completed"
        return finish_early(a, reason) if a.data[:landed]

        a.cancelled = true
        a.cancel_events
        if a.data[:timing]&.key?(:rounds) && !a.data[:basic]
          end_stage_state(a)
          note_result(a, reason == :interrupted ? "interrupted" : "cancelled")
          stall!(a.actor) # (what goes wrong costs this beat: nothing automatic starts over in it)
        end
        release_launch_slot(a)
        refund!(a, reason)
        f = fighter(a.actor)
        if f.current.equal?(a)
          f.current = nil
        elsif a.channel && f.channels[a.channel].equal?(a)
          f.channels.delete(a.channel)
        else
          f.queue.delete(a)
        end
        a.phase = "cancelled"
        tell(a.actor, "{yellow}#{message}{x}") if message && !repeat_note?(a.actor, message)
        publish(reason == :interrupted ? :combat_action_interrupted : :combat_action_cancelled, act: a, actor: a.actor, reason: reason)
        mark_protocol(a.actor)
        next_action(a.actor) unless a.channel || a.data[:basic] || %i[defeated ended left moved fled disengaged].include?(reason)
      end

      # Stops automatic attacks (tests, staff, a game's scripts).
      def hold(actor)
        f = fighter(actor)
        f.auto = false
        f.next_auto&.cancel!
        f.next_auto = nil
        f.think_event&.cancel!
      end

      def cancel_all(actor, reason: :cancelled)
        f = actor.fighter or return
        f.queue.dup.each { |q| cancel(q, reason: reason) }
        f.current && cancel(f.current, reason: reason)
        f.channels.values.each { |c| cancel(c, reason: reason) }
        f.next_auto&.cancel!
        f.next_auto = nil
        f.think_event&.cancel!
      end

      # A hit can interrupt what the target was preparing or executing.
      # source: what does it (1.0.35: stagger, stun, grapple, silence,
      # technique), for actions that say what can break them off.
      def interrupt(actor, by: nil, source: nil)
        f = actor.fighter or return false
        a = f.current or return false
        return false unless a.interruptible? && %w[preparing executing].include?(a.phase)
        return false if a.data[:launched]
        return false if holds_on?(actor, a, source)

        tell_interrupted(actor, a, by)
        cancel(a, reason: :interrupted)
        @stats[:interrupted] += 1
        true
      end

      # -- costs ---------------------------------------------------------------------------

      # {[entity, resource] => amount}: a cost key names a resource of the
      # combatant ("stamina") or, explicitly, of the controller
      # ("controller.focus"). Nothing is charged to a controller unless a
      # definition says so.
      def action_costs(a)
        costs = (a.defn["costs"] || {}).transform_values(&:to_f)
        if a.data[:reaction] && (rd = rounds_def(a.engagement)) # (1.0.35: what a reaction costs, if it names no cost itself)
          costs = round_opt(rd, "reaction_costs").transform_values(&:to_f) if costs.empty?
        end
        costs = costs.merge((a.profile || {})["costs"] || {}) { |_, x, y| x + y.to_f }
        out = {}
        costs.each do |key, n|
          e, r, = Formulas.resolve(a.side, key.to_s)
          next unless n.positive? && rpg.resources? && rpg.defs.resources.key?(r)
          # A machine pays in its own resources (power, heat), never a
          # stand-in for a body's stamina: an extension may say a cost
          # does not apply to an entity that lacks the resource.
          next if !@extensions.empty? && ext_value(:cost_applies?, e, r) == false

          out[[e, r]] = (out[[e, r]] || 0.0) + n
        end
        out
      end

      # Resources are set aside when the action starts and spent when its
      # execution begins; nothing is spent twice (op ids) or created.
      def reserve_costs!(a)
        costs = action_costs(a)
        return if costs.empty?

        ttl = 120
        rpg.atomic(reason: :combat) do |x|
          costs.each do |(e, r), n|
            tok = "cbt#{a.id}#{r}#{e.equal?(a.actor) ? '' : 'c'}".tr("_", "")
            x.on(e).reserve(r, n, token: tok, ttl: ttl)
            a.reservations << [r, tok, n, e]
          end
        end
      rescue RPG::InsufficientResource => e
        a.reservations.clear
        raise ValidationError, e.message
      end

      def commit!(a)
        return if a.committed

        ammo = a.kind == "attack" ? ammo_plan(a) : nil
        if a.data[:paid]
          nil # (1.0.35: paid as its preparation began)
        elsif a.data[:direct] && a.reservations.empty?
          costs = action_costs(a)
          unless costs.empty?
            rpg.atomic(reason: :combat, op_id: "cmt#{@op_prefix}#{a.id}".tr("_", "")) do |x|
              costs.each { |(e, r), n| x.on(e).consume(r, n) }
            end
            a.reservations = costs.map { |(e, r), n| [r, nil, n, e] }
          end
        elsif !a.reservations.empty?
          rpg.atomic(reason: :combat, op_id: "cmt#{@op_prefix}#{a.id}".tr("_", "")) do |x|
            a.reservations.each { |r, tok, _, e| x.on(e).commit_reservation(r, tok) }
          end
        end
        consume_ammo!(a, ammo) if ammo
        if a.kind == "attack"
          # Whether this attack launches is settled here, with its place in
          # the air: what the targets do afterwards can't turn it into a
          # launch that never had one.
          a.data[:launch] = ranged_launch?(a)
          take_launch_slot(a) if a.data[:launch]
        end
        a.committed = true
        a.data[:spent] = a.reservations.map { |r, _, n, e| [r, n, e] } unless a.data[:paid]
        a.reservations = []
        a.reservations.freeze
        unless a.data[:spent].empty? || a.data[:paid]
          publish(:combat_resource_consumed, act: a, actor: a.actor, costs: a.data[:spent].map { |r, n, e| [e.id, r, n] })
        end
        @stats[:committed] += 1
      end

      def refund!(a, reason)
        if !a.committed && !a.reservations.empty?
          begin
            rpg.atomic(reason: :combat) do |x|
              a.reservations.each { |r, tok, _, e| x.on(e).release(r, tok) }
            end
          rescue StandardError => e
            Log.debug("combat refund #{a.id}: #{e.message}") # expired reservations release themselves
          end
          a.reservations = []
        elsif a.committed && a.defn["refund"] == "full" && reason == :interrupted && !a.data[:contacted]
          spent = a.data[:spent] || []
          unless spent.empty?
            rpg.atomic(reason: :combat, op_id: "rfd#{@op_prefix}#{a.id}".tr("_", "")) do |x|
              spent.each { |r, n, e| x.on(e).restore(r, n) }
            end
          end
        end
      rescue StandardError => e
        Log.warn("combat refund #{a.id}: #{e.message}")
      end

      # -- cooldowns (saved: logging out does not reset them) -------------------------------

      # Cooldowns are per action, and per weapon system for actions on a
      # channel (each turret cools down on its own).
      def cooldown_left(actor, d, channel = nil)
        cd = d["cooldown"].to_f
        return 0.0 unless cd.positive?

        key = channel ? "#{d.id}@#{channel}" : d.id
        until_wall = actor.combat_data.dig("cd", key).to_f
        inh = actor.fighter&.engagement && actor.fighter.inherited_cd[key].to_f
        until_wall = inh if inh && inh > until_wall
        [until_wall - wall_now, 0.0].max
      end

      # An action that was still being delivered when its controller handed
      # the fight to someone else (Context#hand_over) starts its cooldown
      # now: it holds for whoever fights for that controller too, for the
      # rest of the engagement (the actor's own record is its own).
      def pass_on_cooldown(a)
        return unless a.data[:handed_over]

        key = a.defn.id
        till = a.actor.combat_data.dig("cd", key).to_f
        return unless till > wall_now

        cb = combatant_of(a.controller)
        return if cb.equal?(a.actor) || !(tf = cb.fighter)&.engagement

        tf.inherited_cd[key] = [tf.inherited_cd[key].to_f, till].max
      end

      def set_cooldown(actor, d, channel = nil)
        cd = d["cooldown"].to_f
        return unless cd.positive?

        h = (actor.combat_data["cd"] ||= {})
        now = wall_now
        cd = formula(:cooldown, cd, CooldownOf.new(actor, d)).to_f.clamp(0.0, 86_400.0) # (1.0.38)
        cd = round_cooldown(actor, cd)
        h.delete_if { |_, t| t.to_f <= now }
        h[channel ? "#{d.id}@#{channel}" : d.id] = (now + cd).round(3)
        watch_cooldown(actor, d, now + cd) unless channel
        dirty(actor)
      end

      # -- timing ------------------------------------------------------------------------------

      # Preparation, execution and recovery: the action's own times, else
      # its weapon profile's, else the policy's; scaled by Speed (and
      # encumbrance and states, through the statistic's modifiers).
      # In a rounds mode (1.0.35) the same seconds decide what a round of it is worth.
      def timing(a)
        out = classic_timing(a)
        if (rd = rounds_for(a)) && !a.data[:reaction]
          return round_timing(a, out, rd)
        end

        out
      end

      def classic_timing(a)
        tp = policy("timing")
        p = a.profile || {}
        d = a.defn
        base_prep = (d["prep"] || p["prep"] || tp["prep"]).to_f
        base_exec = (d["exec"] || p["execution"] || tp["exec"]).to_f
        base_rec = (d["recovery"] || p["recovery"] || tp["recovery"]).to_f
        if turn_based?(a.engagement || engagement_of(a.actor))
          return { prep: 0.0, exec: 0.0, recovery: 0.0, factor: 1.0 }
        end

        k = speed_factor(a.side)
        kr = speed_factor(a.side, nil, tp["recovery_stats"])
        out = { prep: base_prep * k, exec: base_exec * k, recovery: base_rec * kr, factor: k }
        out[:prep] += a.data[:approach].to_f unless rounds_for(a)
        out = formula(:timing, out, a)
        out.transform_values { |v| Combat.num(v, 0.0, 600.0) }
      end

      # How fast a combatant carries out actions: the policy's execution
      # statistics (the combatant's Speed by default; "controller.x" keys
      # only if a game says a controller's skill speeds a machine up).
      def speed_factor(who, ctx = nil, stats = nil)
        tp = policy("timing")
        w = Formulas.weighted(self, who, stats || tp["exec_stats"] || policy("movement")["weights"], ctx, "speed")
        Formulas.time_factor(w, ref, tp["factor_min"], tp["factor_max"], tp["curve"] || 1.0)
      end

      # How soon a response begins: the policy's reaction statistics (the
      # combatant's Reflexes by default). A pilot's Reflexes count only
      # where timing.reaction_stats names "controller.reflexes"; a control
      # latency (timing.control_latency) is added when someone else controls.
      def reaction_time(who, ctx = nil, roles = Formulas::DEFENDER)
        tp = policy("timing")
        w = Formulas.weighted(self, who, tp["reaction_stats"] || { "reflexes" => 1.0 }, ctx, "reaction", roles)
        t = tp["reaction"].to_f * Formulas.time_factor(w, ref, tp["factor_min"], tp["factor_max"], tp["curve"] || 1.0)
        t += tp["control_latency"].to_f if who.is_a?(Side) && !who.same?
        t
      end

      # -- flooding ---------------------------------------------------------------------------

      # A token bucket per fighter: commands beyond it are refused, so spam
      # cannot queue actions faster than they can happen.
      def flood!(actor)
        f = fighter(actor)
        fl = policy("flood")
        rate = fl["per_second"].to_f
        burst = fl["burst"].to_f
        now = clock_now
        tokens, last = f.flood
        tokens = [tokens + ((now - last) * rate), burst].min
        tokens = burst if last.zero?
        raise ValidationError, "Slow down." if tokens < 1.0

        f.flood[0] = tokens - 1.0
        f.flood[1] = now
      end

      # -- announcements --------------------------------------------------------------------------

      # An attack with a wind-up others can see: told as a telegraph
      # (Combat::Feed#telegraph, 1.0.12).
      def announce_start(a)
        return unless a.kind == "attack" && a.data[:timing][:prep] >= 0.5

        telegraph(a)
      end
    end
  end
end
