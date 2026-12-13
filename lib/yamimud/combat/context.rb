# frozen_string_literal: true

module YamiMUD
  module Combat
    # Three identities in every action:
    #
    #   controller  who decides (a player, an NPC's mind, an AI)
    #   combatant   the entity that physically performs it
    #   target      the entity receiving it
    #
    # In personal combat the controller and the combatant are the same
    # entity. A controller may operate another combatant (System#control:
    # a mount, a vehicle, a mobile suit, a remote machine); each keeps its
    # own statistics, resources, equipment, modifiers and progression, and
    # nothing of one becomes the other's.
    #
    # A combatant is any entity with a room (Entity#room) and a world; the
    # capabilities it may have (statistics, resources, equipment, anatomy,
    # a scale, sensors, occupants) are asked for, never assumed from its
    # class. See Combatant.
    module Combatant
      module_function

      # A combatant: any actor (character, NPC), or any other entity that
      # says it can fight (a combatant? method, or the "combatant" flag:
      # a turret, a vehicle, a machine).
      def valid?(e)
        return false unless e.respond_to?(:room) && e.respond_to?(:fighter) && e.respond_to?(:combat_data)

        e.is_a?(Actor) || (e.respond_to?(:combatant?) && e.combatant?) || (e.respond_to?(:flag?) && e.flag?("combatant"))
      end
      def speaks?(e) = e.respond_to?(:send_text)
      def player?(e) = e.is_a?(Character)

      # Physical scale relative to a person (1.0): from the entity's prop
      # "combat_scale", else its prototype's combat.scale. Data only: the
      # policy decides what scale does (Context, hit chances).
      def scale(sys, e)
        v = e.respond_to?(:[]) ? e["combat_scale"] : nil
        v ||= sys.ext_value(:scale_of, e) unless sys.extensions.empty?
        v ||= sys.proto_combat(e)["scale"]
        f = v.to_f
        f.positive? ? f : 1.0
      end
    end

    # One side of a calculation: the entity whose body is involved
    # (combatant) and the one in control of it. Weights in formulas name
    # statistics of the combatant ("speed") or, explicitly, of the
    # controller ("controller.reflexes"); a controller's statistics never
    # count unless a policy names them.
    Side = Struct.new(:combatant, :controller) do
      def entity_for(key) = key.start_with?("controller.") ? controller : combatant
      def same? = combatant.equal?(controller)
    end

    # Everything one resolution step looks at, with where each value came
    # from (when traced: logs, previews, simulations with detail).
    class Context
      SOURCES = %i[controller combatant weapon target target_controller environment].freeze

      attr_reader :controller, :combatant, :target, :target_controller, :weapon, :profile, :origin_room, :target_room,
                  :act, :projectile, :policy, :values
      attr_accessor :rooms, :meters, :los, :loe, :env, :modifiers

      def initialize(controller:, combatant:, target:, target_controller: nil, weapon: nil, profile: nil, origin_room: nil,
                     target_room: nil, act: nil, projectile: nil, policy: nil, rooms: 0, meters: nil, trace: false)
        @controller = controller || combatant
        @combatant = combatant
        @target = target
        @target_controller = target_controller || target
        @weapon = weapon
        @profile = profile || {}
        @origin_room = origin_room
        @target_room = target_room
        @act = act
        @projectile = projectile
        @policy = policy
        @rooms = rooms.to_i
        @meters = meters
        @values = trace ? Hash.new { |h, k| h[k] = {} } : nil
        @env = {}
      end

      def attacker = @attacker ||= Side.new(@combatant, @controller)
      def defender = @defender ||= Side.new(@target, @target_controller)
      def trace? = !@values.nil?

      # Records which entity supplied a value (controller-derived,
      # combatant-derived, weapon-derived, target-derived, environment).
      def note(source, key, value)
        @values[source][key] = value.is_a?(Float) ? value.round(4) : value if @values
        value
      end

      def to_h
        { "controller" => @controller&.id, "combatant" => @combatant&.id, "target" => @target&.id,
          "target_controller" => @target_controller&.id, "weapon" => @profile["item"], "profile" => @profile["profile"],
          "origin_room" => @origin_room&.id, "target_room" => @target_room&.id, "rooms" => @rooms, "meters" => @meters,
          "los" => @los, "loe" => @loe, "env" => @env, "values" => @values&.transform_keys(&:to_s) }.compact
      end
    end

    class Context
      # Seconds a hand-over makes the new combatant wait by default (taking
      # up the fight), on top of what it inherits.
      SWITCH_DELAY = 0.5
    end

    # Control of one combatant by another entity (System mixin).
    module Control
      # `controller` now operates `combatant` (a mount, a vehicle...). The
      # combatant's statistics, equipment and resources stay its own.
      def control(controller, combatant)
        raise ValidationError, "#{combatant.pn} can't be controlled." unless Combatant.valid?(combatant)
        raise ValidationError, "#{combatant.pn} is already controlled." if (c = controller_of(combatant, own: false)) && !c.equal?(controller)

        release_control(controller)
        @controls[combatant] = controller
        @controlled[controller] = combatant
        publish(:combat_control_changed, controller: controller, combatant: combatant, gained: true)
        combatant
      end

      def release_control(controller)
        cb = @controlled.delete(controller) or return nil
        @controls.delete(cb)
        publish(:combat_control_changed, controller: controller, combatant: cb, gained: false)
        cb
      end

      # The entity a controller acts through (itself unless it controls
      # one). An extension may let a controller fight in person while in
      # control (an armed rider on a living mount: fights_in_person?).
      def combatant_of(controller)
        cb = @controlled[controller] or return controller
        return controller if !@extensions.empty? && ext_value(:fights_in_person?, controller, cb)

        cb
      end

      # What a controller controls, if anything (whether or not they fight
      # through it at the moment).
      def controlled(controller) = @controlled[controller]

      # The combatant that should perform action `d` for `who`: an extension
      # may route it, and change who fights for the controller on the way
      # (a rider's spell is cast by the rider, a bite is the mount's), by a
      # hand-over (hand_over), after checking the action could be done
      # (preflight!). Commands call it before engaging, so the right
      # combatant joins the fight. Raises ValidationError (nothing changed)
      # when the controller's settings or the action forbid it.
      # The request is the action's own arguments (targets, dir, room, item,
      # data), passed on to preflight! as they are and never changed.
      def ready_combatant(who, d, target: nil, targets: nil, dir: nil, room: nil, item: nil, data: nil)
        return combatant_of(who) if @extensions.empty? || !@controlled[who] || d.nil?

        cb = @controlled[who]
        req = { targets: Array(targets || target).compact.uniq, dir: dir, room: room, item: item, data: data }.freeze
        # (not ext_value: a refusal is the player's answer, not an error to log)
        @extensions.each do |e|
          next unless e.respond_to?(:ready_combatant)

          v = e.ready_combatant(who, cb, d, req)
          return v unless v.nil?
        end
        combatant_of(who)
      end

      # Could `actor` do `d` for `controller` now? Everything declaring it
      # would check (state, cooldowns, carried-over cooldowns, statistics,
      # requirements, weapons, reach, targets and their restrictions), and
      # whether the costs are there; nothing is declared, reserved or
      # spent. Raises ValidationError with the reason.
      # Every target, a direction, a room, an item and the action's data are
      # checked as the declaration will see them (copies: the request is
      # left as it was).
      def preflight!(controller, actor, d, target: nil, targets: nil, dir: nil, room: nil, item: nil, data: nil)
        a = Act.new(id: "preflight", seq: 0, defn: d, actor: actor, declared: clock_now, controller: controller)
        a.targets = Array(targets || target).compact.uniq
        a.dir = dir
        a.room = room
        a.weapon = item
        a.data = (data || {}).dup.merge(preflight: true)
        validate!(a, declaring: true)
        if d["kind"] == "attack"
          a.targets.each do |t|
            why = restriction(controller, t, combatant: actor)
            raise ValidationError, why if why
          end
        end
        costs = action_costs(a)
        costs.group_by { |(e, _), _| e }.each do |e, list|
          need = list.to_h { |(_, r), n| [r, n] }
          next if rpg.can_afford?(e, need)

          short = need.keys.map { |r| rpg.defs.resources[r]&.name || r }.join(" and ")
          raise ValidationError, "#{e.equal?(controller) ? 'You don' : "#{e.pn.capitalize} doesn"}'t have enough #{short.downcase} for that."
        end
        true
      end

      # A combatant that is in a fight but is not the one its controller
      # fights with (a mount whose rider fights in person, a rider who lets
      # the mount fight): it defends itself but never attacks on its own.
      def passive?(combatant)
        return false if @extensions.empty?

        ext_value(:passive?, combatant) == true
      end

      # Entities that share a combatant's place in a fight (a rider and the
      # mount under them): they move, flee and keep their distance together.
      def partners(combatant)
        return [] if @extensions.empty?

        Array(ext_value(:moves_with, combatant)).reject { |x| x.equal?(combatant) }
      end

      # What carries a combatant when it moves in a fight (a rider's mount),
      # if anything: its legs decide a flight.
      def carrier(combatant)
        return nil if @extensions.empty?

        ext_value(:carrier_of, combatant)
      end

      # `controller` now fights with `to` instead of `from` (extensions decide
      # when; this does it, all or nothing). Everything is checked first:
      # neither may be grappling, `to` must be able to fight, in a
      # turn-based fight it must be `from`'s turn, and `to` must be allowed
      # to fight each of `from`'s opponents. If anything fails, nothing has
      # changed (ValidationError). Then:
      #   - `to` takes up `from`'s opponents and target, at `from`'s distance;
      #   - `from`'s queued actions and one still in preparation are
      #     cancelled (with their refund policy); a blow already being
      #     delivered finishes, recovery and all, and it stops attacking on
      #     its own;
      #   - `to` can't act before `from`'s recovery would have ended, nor
      #     before `delay` seconds (the switch itself);
      #   - `from`'s running cooldowns hold for `to` too, for the rest of
      #     the engagement (each keeps its own record);
      #   - in a turn-based fight the switch uses `from`'s turn.
      # Hostility stays where it is (the opponents may still go for
      # either); resources, injuries and states stay each one's own. The
      # caller has already made combatant_of(controller) answer `to`.
      def hand_over(controller, from, to, reason: :switched, quiet: false, delay: 0.0)
        return to if from.nil? || from.equal?(to)

        ff = from.fighter
        eng = ff&.engagement
        target = ff&.target
        foes = eng ? opponents(from) : []
        hand_over_problem(controller, from, to, eng, foes)&.then { |why| raise ValidationError, why }

        # commit: nothing below refuses
        foes.each do |o|
          if bands? && (band = eng.distance[eng.pair(from, o)]) && !(engagement_of(to)&.equal?(eng) && eng.distance.key?(eng.pair(to, o)))
            eng.distance[eng.pair(to, o)] = band
          end
          engage(to, o, quiet: true)
        end
        now = clock_now
        debt = now
        if ff
          ff.queue.dup.each { |q| cancel(q, reason: reason) }
          if (cur = ff.current)
            if cur.phase == "preparing"
              cancel(cur, reason: reason)
            else
              debt = [cur.recover_end.to_f, now].max
              cur.data[:handed_over] = true # (its cooldown, when it starts, holds for `to` too)
            end
          end
          ff.next_auto&.cancel!
          ff.next_auto = nil
          ff.think_event&.cancel!
        end
        ft = fighter(to)
        wall = wall_now
        (from.combat_data["cd"] || {}).each do |k, t|
          ft.inherited_cd[k] = [ft.inherited_cd[k].to_f, t.to_f].max if t.to_f > wall && !k.include?("@")
        end
        ff&.inherited_cd&.each { |k, t| ft.inherited_cd[k] = [ft.inherited_cd[k].to_f, t].max if t > wall }
        hold_until(to, [debt, now + delay.to_f].max)
        set_target(to, target) if target && hostile?(to, target)
        end_turn_for(from) unless ff&.busy?
        mark_protocol(from)
        mark_protocol(to)
        publish(:combat_combatant_switched, controller: controller, from: from, to: to, reason: reason)
        unless quiet
          if to.equal?(controller)
            tell(controller, "{bwhite}You take up the fight yourself.{x}")
          else
            tell(controller, "{bwhite}You leave the fighting to #{to.pn}.{x}")
          end
        end
        to
      end

      # Why a hand-over can't happen now (nil: it can).
      def hand_over_problem(controller, from, to, eng, foes)
        you = ->(e, are) { e.equal?(controller) ? "you #{are}" : "#{e.pn} #{are == 'are' ? 'is' : 'has'}" }
        return "Not while #{you.call(from, 'are')} grappling." if from.fighter&.grapple
        return "Not while #{you.call(to, 'are')} grappling." if to.fighter&.grapple
        return "#{to.equal?(controller) ? 'You are' : "#{to.pn.capitalize} is"} in no state to fight." if !alive?(to) || helpless?(to)
        if eng && turn_based?(eng) && eng.turn && !current_turn(eng).equal?(from)
          return "Wait for your turn: who fights can change only on #{from.equal?(controller) ? 'your' : "#{possessive(from)}"} turn."
        end

        foes.each do |o|
          return "#{o.pn.capitalize} can't be fought by #{to.equal?(controller) ? 'you' : to.pn} from there." if !o.world || !o.room
          if !@extensions.empty? && ext_value(:cover_of, to)
            return "#{to.equal?(controller) ? 'You' : to.pn.capitalize} can't reach anyone from inside #{ext_value(:cover_of, to).name}."
          end
          if (why = restriction(controller_of(to), o, combatant: to))
            return why
          end
        end
        nil
      end

      # A combatant may not begin anything before `at` (combat clock); what
      # it is told to do meanwhile waits in its queue.
      def hold_until(e, at)
        f = fighter(e)
        return if at <= clock_now || f.ready_at.to_f >= at

        f.ready_at = at
        @timeline.at(at, order: Actions::PHASE_ORDER["auto"], key: skey(e), label: "ready #{e.id}") { next_action(e) }
      end

      # In a turn-based fight, ends `e`'s turn if it is its turn.
      def end_turn_for(e)
        eng = engagement_of(e)
        return unless eng && turn_based?(eng) && eng.turn && current_turn(eng).equal?(e)

        eng.turn[:left] = 0
        next_turn(eng)
      end

      # Who controls a combatant (itself when no one else does).
      def controller_of(combatant, own: true) = @controls[combatant] || (own ? combatant : nil)

      def side_for(combatant) = Side.new(combatant, controller_of(combatant))

      # Who should hear about what happens to a combatant: itself, and its
      # controller if that is someone else.
      def listeners(combatant)
        c = controller_of(combatant)
        list = c.equal?(combatant) ? [combatant] : [combatant, c]
        return list if @extensions.empty?

        more = ext_value(:listeners, combatant)
        more ? (list + Array(more)).uniq(&:object_id) : list
      end

      # Occupants of a combatant (crew, riders, pilots): none by default. A
      # future vehicle system answers this so occupant damage can follow
      # hits on its cockpit or hull (the combat_damage_applied event carries
      # the list).
      def occupants(combatant)
        unless @extensions.empty?
          list = ext_value(:occupants, combatant)
          return Array(list) if list
        end
        hook = @defs.hooks[:occupants]
        hook && !hook.empty? ? Array(guarded("occupants") { hook.first.call(combatant, api) }) : []
      end
    end
  end
end
