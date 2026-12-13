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
      # hand-over (hand_over). Commands call it before engaging, so the
      # right combatant joins the fight. Raises ValidationError when the
      # controller's settings forbid it.
      def ready_combatant(who, d)
        return combatant_of(who) if @extensions.empty? || !@controlled[who] || d.nil?

        cb = @controlled[who]
        # (not ext_value: a refusal is the player's answer, not an error to log)
        @extensions.each do |e|
          next unless e.respond_to?(:ready_combatant)

          v = e.ready_combatant(who, cb, d)
          return v unless v.nil?
        end
        combatant_of(who)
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
      # when; this does it safely). `from`'s declared and queued actions are
      # cancelled (with their refund policy) and it stops attacking on its
      # own; `to` takes up `from`'s opponents and target at `from`'s
      # distance. Hostility stays where it is (the opponents may still go
      # for either). Cooldowns, resources, injuries and states stay each
      # one's own. Refused while either is grappling. `to` must be able to
      # fight. The caller has already made combatant_of(controller) answer
      # `to`.
      def hand_over(controller, from, to, reason: :switched, quiet: false)
        return to if from.nil? || from.equal?(to)

        ff = from.fighter
        raise ValidationError, "Not while #{from.equal?(controller) ? 'you are' : "#{from.pn} is"} grappling." if ff&.grapple
        raise ValidationError, "Not while #{to.equal?(controller) ? 'you are' : "#{to.pn} is"} grappling." if to.fighter&.grapple
        raise ValidationError, "#{to.equal?(controller) ? 'You are' : "#{to.pn.capitalize} is"} in no state to fight." if !alive?(to) || helpless?(to)

        eng = ff&.engagement
        target = ff&.target
        foes = eng ? opponents(from) : []
        cancel_all(from, reason: reason) if ff
        foes.each do |o|
          if eng && bands? && (band = eng.distance[eng.pair(from, o)]) && !(engagement_of(to)&.equal?(eng) && eng.distance.key?(eng.pair(to, o)))
            eng.distance[eng.pair(to, o)] = band
          end
          engage(to, o, quiet: true)
        rescue ValidationError
          nil
        end
        set_target(to, target) if target && hostile?(to, target)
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
        kick_auto(to)
        to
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
