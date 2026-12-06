# frozen_string_literal: true

module YamiMUD
  module Vehicles
    # Control modes, remote operation and autonomous machines (mixed into
    # System).
    #
    #   manual      someone aboard is at the controls
    #   assisted    a controller, helped by the vehicle's systems (its
    #               autonomy profile: the vehicle keeps a route, holds
    #               station, returns fire)
    #   autonomous  no one needs to be at the controls: the vehicle follows
    #               orders (hold, follow, escort, patrol, guard, pursue,
    #               return, wander) on its own think task
    #   remote      an operator elsewhere controls it (Combat#control as if
    #               aboard)
    #
    # Autonomous machines need no needs: they use the same decision points
    # (orders, combat AI) as NPCs, but nothing biological. Only vehicles in
    # autonomous mode have a think task; thinking is bounded per vehicle.
    module Autonomy
      def autonomy_def(v) = @defs.autonomy(spec(v)&.[]("autonomy"))
      def mode(v) = vd(v)["mode"] || "manual"
      def thinks?(v) = mode(v) == "autonomous" && !autonomy_def(v).nil? && !destroyed?(v)

      def allowed_modes(v) = Array(autonomy_def(v)&.[]("modes")).then { |l| l.empty? ? %w[manual] : l | %w[manual] }

      def set_mode(v, m, by: nil)
        m = m.to_s
        raise ValidationError, "Modes: #{allowed_modes(v).join(', ')}." unless allowed_modes(v).include?(m)

        vd(v)["mode"] = m
        @thinking.delete(v)&.cancel!
        schedule_think(v) if thinks?(v)
        history!(v, by || "system", "mode #{m}")
        publish(:mode_set, vehicle: v, mode: m, by: by)
        dirty(v, soft: true)
        mark(v)
        m
      end

      # -- remote operation ------------------------------------------------------------------

      def remote_operator?(actor, v) = !v.nil? && vd(v)["rem"] == ref(actor)

      def vd_remote_of(actor)
        (@remote ||= {}.compare_by_identity)[actor].then do |v|
          v && v.world && remote_operator?(actor, v) ? v : nil
        end
      end

      def remote_control(actor, v)
        raise ValidationError, "#{v.name} can't be operated remotely." unless allowed_modes(v).include?("remote")
        raise ValidationError, "You are aboard #{vehicle_of(actor).name}; operate it from there." if vehicle_of(actor)

        check_access!(actor, v, "drive")
        reqs = Array(spec(v).dig("requires", "remote")) + Array(control_policy(v)&.dig("requires", "remote"))
        if (why = unmet(actor, v, reqs))
          raise ValidationError, "You can't operate #{v.name}: it needs #{why}."
        end
        if (c = controller(v)) && !c.equal?(actor)
          raise ValidationError, "#{c.name} already controls #{v.name}."
        end
        release_remote(actor)
        vd(v)["rem"] = ref(actor)
        vd(v)["mode"] = "remote"
        @thinking.delete(v)&.cancel!
        (@remote ||= {}.compare_by_identity)[actor] = v
        take_control(actor, v)
        actor.send_text("You take remote control of #{v.name}.") if actor.is_a?(Character)
        publish(:remote, vehicle: v, operator: actor, gained: true)
        v
      end

      def release_remote(actor)
        v = (@remote ||= {}.compare_by_identity).delete(actor) or return nil
        if remote_operator?(actor, v)
          release_control(actor, v)
          vd(v).delete("rem")
          vd(v)["mode"] = autonomy_def(v) && allowed_modes(v).include?("autonomous") ? "autonomous" : "manual"
          schedule_think(v) if thinks?(v)
          dirty(v, soft: true)
          publish(:remote, vehicle: v, operator: actor, gained: false)
          mark(v)
        end
        v
      end

      # -- orders ------------------------------------------------------------------------------

      def orders(v) = vd(v)["ord"] || {}

      # Gives an order. Who may: the controller, anyone with drive access,
      # or a crew member with the command capability.
      def order(actor, v, what, target: nil, rooms: nil)
        unless allowed?(actor, v, "drive") || can?(actor, v, "command")
          raise ValidationError, "#{v.name} doesn't take orders from you."
        end
        what = what.to_s
        allowed = Array(autonomy_def(v)&.[]("orders"))
        raise ValidationError, "#{v.name} has no autonomy." unless autonomy_def(v)
        raise ValidationError, "#{v.name} can: #{allowed.join(', ')}." unless allowed.include?(what)

        h = { "o" => what, "by" => ref(actor), "home" => (orders(v)["home"] || v.room&.id) }
        case what
        when "follow", "escort", "pursue"
          raise ValidationError, "#{what.capitalize} whom?" unless target

          h["t"] = target.is_a?(Character) ? "c:#{target.name.downcase}" : "e:#{target.id}"
        when "patrol"
          list = Array(rooms).map { |r| r.respond_to?(:id) ? r.id : r.to_s }
          raise ValidationError, "Patrol needs at least two rooms." if list.size < 2

          h["route"] = list
          h["i"] = 0
        when "guard" then h["at"] = v.room.id
        end
        vd(v)["ord"] = h
        set_mode(v, "autonomous", by: actor) unless mode(v) == "autonomous" || mode(v) == "assisted"
        dirty(v, soft: true)
        publish(:ordered, vehicle: v, order: what, actor: actor)
        mark(v)
        h
      end

      def order_target(v)
        t = orders(v)["t"] or return nil
        kind, key = t.split(":", 2)
        kind == "c" ? world.character(key) : world.find(key)
      end

      # -- thinking ---------------------------------------------------------------------------

      def schedule_think(v)
        @thinking[v]&.cancel!
        return unless thinks?(v)
        return if @thinking.size >= policy("autonomy")["max_active"].to_i

        every = (autonomy_def(v)["interval"] || policy("autonomy")["interval"]).to_f.clamp(0.5, 600)
        @thinking[v] = @engine.scheduler.every(every, owner: v, name: "vehicle ai #{v.id}") { autonomy_think(v) }
      end

      def autonomy_think(v)
        return @thinking.delete(v)&.cancel! unless v.world && thinks?(v)
        return if moving?(v) || parked?(v) || docked?(v)

        @stats[:ai_thinks] += 1
        d = autonomy_def(v)
        if !biological?(v) && !powered?(v)
          begin
            power_on(v, by: "autonomy")
          rescue ValidationError
            return
          end
        end
        o = orders(v)
        if (res = d["resource"]) && d["return_at"] && rpg.block(v)&.has_resource?(res) &&
           rpg.resource_value(v, res).to_f < rpg.resource_max(v, res).to_f * d["return_at"].to_f / 100.0 && o["o"] != "return"
          o = (vd(v)["ord"] = o.merge("o" => "return"))
        end
        return if combat.enabled? && combat.engaged?(v) # combat AI decides now

        case o["o"]
        when "follow", "escort" then follow(v, order_target(v), engage: o["o"] == "escort")
        when "pursue"
          t = order_target(v)
          follow(v, t, engage: true)
        when "patrol" then patrol(v, o)
        when "guard" then guard(v, o)
        when "return" then go_home(v, o)
        when "wander"
          ex = v.room.exits.values.reject { |e| e.closed? || e.secret? || e.hidden? }.sample(random: rng)
          drive(v, ex.direction, quiet: true) if ex
        end
      rescue ValidationError, RPG::InsufficientResource => e
        Log.debug("vehicle ai #{v.id}: #{e.message}")
      end

      def follow(v, target, engage: false)
        return unless target&.world && target.room

        if target.room.equal?(v.room)
          return unless engage

          hostile = combat.enabled? && target.fighter&.engagement ? combat.opponents(target).find { |x| x.room.equal?(v.room) } : nil
          hostile ||= target if orders(v)["o"] == "pursue"
          combat.engage(v, hostile) if hostile && combat.enabled? && !combat.hostile?(v, hostile)
          return
        end
        path = find_route(v, target.room) or return
        drive(v, path.first, quiet: true) unless path.empty?
      end

      def patrol(v, o)
        list = Array(o["route"])
        return if list.empty?

        return if vd(v)["nav"]

        i = o["i"].to_i % list.size
        dest = world.room(list[i]) or return
        if dest.equal?(v.room)
          i = o["i"] = (i + 1) % list.size
          dirty(v, soft: true)
          dest = world.room(list[i]) or return
          return if dest.equal?(v.room)
        end
        navigate(v, [dest])
      end

      def guard(v, o)
        at = world.room(o["at"].to_s)
        return navigate(v, [at]) if at && !at.equal?(v.room) && !vd(v)["nav"]
        return unless combat.enabled? && (d = autonomy_def(v)) && d["weapons"] != false

        aggression = (d["aggression"] || 0.5).to_f
        owner = resolve(own(v)["o"].to_s)
        threats = v.room.actors.select do |a|
          next false if a.equal?(owner) || occupants_of(v).include?(a)

          (owner && combat.hostile?(a, owner)) || (aggression >= 0.9 && a.is_a?(Character) && !allowed?(a, v, "board"))
        end
        t = threats.first
        combat.engage(v, t) if t && !combat.hostile?(v, t)
      end

      def go_home(v, o)
        home = world.room(o["home"].to_s) or return
        if home.equal?(v.room)
          vd(v)["ord"] = o.merge("o" => "hold")
          dirty(v, soft: true)
          return
        end
        navigate(v, [home]) unless vd(v)["nav"]
      end

      # Inside a vehicle, out of reach: aboard at a position that isn't
      # exposed, and not walking about in its interior.
      def shielded?(x)
        v = @aboard[x] or return false
        return false if inside?(x, v)

        position(v, position_of(x).to_s)&.[]("exposed") != true
      end

      # Combat extension: the vehicle that covers someone enclosed in it.
      def cover_of(x) = shielded?(x) ? @aboard[x] : nil

      # Combat extension: whether the vehicle may act at all (powered,
      # weapons not disabled, someone or something at the controls).
      def action_restriction(e, d, act)
        attack = d["kind"].to_s == "attack" || d["category"].to_s.include?("attack")
        if attack
          # Enclosed occupants neither strike out nor can be struck: the
          # vehicle is between them and the world (gunners fire through it).
          return "You can't reach anything from inside #{@aboard[e].name}." if shielded?(e)

          Array(act&.targets).each do |t|
            return "#{t.name} is inside #{@aboard[t].name}." if shielded?(t)
          end
        end
        return nil unless controllable?(e)

        if attack
          why = restriction(e, "attack")
          return "#{e.name} can't attack: #{why}." if why
        end
        if !biological?(e) && category(e)&.[]("controller") != "none" && controller(e).nil? && !thinks?(e) && act&.data&.[](:by) != :staff
          return "#{e.name} has nobody at the controls."
        end
        nil
      end
    end
  end
end
