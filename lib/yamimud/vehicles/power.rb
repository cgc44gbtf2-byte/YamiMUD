# frozen_string_literal: true

module YamiMUD
  module Vehicles
    # Power, operational states and the resources a vehicle runs on (mixed
    # into System).
    #
    # Mechanical vehicles are powered on and off; a powered vehicle has one
    # scheduled tick (power.tick seconds) that spends what its components
    # and states draw from its own resources (reactor energy, battery,
    # fuel), adds the heat they make less its cooling, and changes state
    # when a limit is passed (overheated, emergency shutdown). Its occupants'
    # resources are never touched: a vehicle out of fuel stops; its pilot's
    # stamina is not fuel. Living mounts are always "on" and tire through
    # their own resources.
    #
    # States (vehicle_state definitions) may restrict capabilities, apply
    # statistic modifiers (source "vstate:<id>"), drain resources per
    # second, last a while and then become another state.
    module Power
      def power_def(v) = @defs.power(spec(v)&.[]("power"))
      # (oars and sails need nobody to start them: a hull_profile's engine: false)
      def powered?(v) = biological?(v) || vd(v)["on"] == true || (@engine.environs.hull_of(v)&.[]("engine") == false && !destroyed?(v))

      # -- states ---------------------------------------------------------------------------

      def states(v) = vd(v)["st"] || {}

      def state?(v, id)
        until_t = states(v)[id.to_s] or return false
        return true if until_t.to_f.zero? || until_t.to_f > wall_now

        expire_state(v, id.to_s)
        false
      end

      def active_states(v) = states(v).keys.select { |id| state?(v, id) }

      def set_state(v, id, duration: nil, by: nil, quiet: false)
        d = @defs.state(id) or return false
        Array(d["excludes"]).each { |x| clear_state(v, x, quiet: true) }
        active_states(v).each do |other|
          od = @defs.state(other)
          return false if od && Array(od["excludes"]).include?(d.id) && od["priority"].to_i > d["priority"].to_i
        end
        dur = duration || d["duration"]
        h = (vd(v)["st"] ||= {})
        h[d.id] = dur.to_f.positive? ? (wall_now + dur.to_f).round(2) : 0
        apply_state_mods(v, d)
        schedule_state_expiry(v, d.id, dur.to_f) if dur.to_f.positive?
        tell_occupants(v, "{yellow}#{d['message']}{x}") if d["message"] && !quiet
        publish(:state_changed, vehicle: v, state: d.id, active: true, by: by)
        dirty(v, soft: true)
        mark(v)
        true
      end

      def clear_state(v, id, quiet: false)
        h = vd(v)["st"] or return false
        return false unless h.key?(id.to_s)

        h.delete(id.to_s)
        vd(v).delete("st") if h.empty?
        if rpg.enabled? && rpg.block(v)
          YamiMUD.best_effort("vehicles: clear state modifiers") { rpg.remove_modifiers(v, source: "vstate:#{id}") }
        end
        publish(:state_changed, vehicle: v, state: id.to_s, active: false) unless quiet
        dirty(v, soft: true)
        mark(v)
        true
      end

      def expire_state(v, id)
        d = @defs.state(id)
        clear_state(v, id)
        set_state(v, d["then"]) if d && d["then"] && v.world
      end

      def schedule_state_expiry(v, id, seconds)
        @engine.scheduler.after(seconds, owner: v, name: "vehicle state #{id}") do
          expire_state(v, id) if v.world && states(v).key?(id) && states(v)[id].to_f <= wall_now + 0.05
        end
      end

      def apply_state_mods(v, d)
        mods = Array(d["mods"])
        return if mods.empty? || !rpg.enabled? || !rpg.block(v)

        mods.each_with_index do |m, i|
          spec = m.transform_keys(&:to_s).merge("source" => "vstate:#{d.id}", "id" => "vstate_#{d.id}_#{i}")
          rpg.apply_modifier(v, nil, **spec.transform_keys(&:to_sym))
        rescue ValidationError => e
          Log.warn("vehicle state #{d.id}: #{e.message}")
        end
      end

      # The state (or condition) that keeps `v` from `cap`, as words; nil
      # when nothing does. Capabilities: move, attack, power, steer, sensors,
      # gunner, ...
      def restriction(v, cap)
        cap = cap.to_s
        active_states(v).each do |id|
          d = @defs.state(id) or next
          next if id == "powered_off" && powered?(v) # (it never had to be started: powered?)

          r = Array(d["restricts"])
          return d.name.downcase if r.include?("all") || r.include?(cap) || (cap == "steer" && r.include?("move"))
        end
        dis = Array(vd(v)["dis"])
        return "disabled (#{cap})" if dis.include?(cap) || (cap == "steer" && dis.include?("move"))
        return "powered down" if %w[move steer attack gunner sensors].include?(cap) && !powered?(v)
        return "wrecked" if destroyed?(v)

        nil
      end

      def operational?(v) = !destroyed?(v) && powered?(v)

      # -- switching on and off ------------------------------------------------------------

      def power_on(v, by: nil)
        raise ValidationError, "#{v.name} has no power to switch on." if biological?(v)
        raise ValidationError, "#{v.name} is already running." if powered?(v)
        raise ValidationError, "#{v.name} is wrecked." if destroyed?(v)

        if (pd = power_def(v)) && (res = pd["resource"]) && rpg.block(v)&.has_resource?(res)
          raise ValidationError, "#{v.name} has no #{rpg.defs.resource(res)&.name&.downcase || res} left." unless rpg.resource_value(v, res).to_f.positive?
        end
        if (why = restriction_for_power(v))
          raise ValidationError, "#{v.name} won't start: #{why}."
        end
        vd(v)["on"] = true
        clear_state(v, "powered_off", quiet: true)
        set_state(v, "starting", by: by) || set_state(v, "operational", by: by)
        schedule_power_tick(v)
        history!(v, by || "system", "powered on")
        publish(:powered, vehicle: v, on: true, by: by)
        dirty(v)
        mark(v)
        true
      end

      def restriction_for_power(v)
        d = active_states(v).filter_map { |id| @defs.state(id) }.find { |x| Array(x["restricts"]).include?("power") }
        d&.name&.downcase
      end

      def power_off(v, by: nil, quiet: false, reason: :shutdown)
        return false unless vd(v)["on"]

        stop_route(v)
        vd(v).delete("on")
        @powered.delete(v)&.cancel!
        %w[starting operational idle moving airborne].each { |s| clear_state(v, s, quiet: true) }
        set_state(v, reason == :emergency ? "emergency_shutdown" : "powered_off", by: by, quiet: quiet) ||
          set_state(v, "powered_off", by: by, quiet: quiet)
        history!(v, by || "system", reason == :emergency ? "emergency shutdown" : "powered off")
        publish(:powered, vehicle: v, on: false, by: by, reason: reason)
        dirty(v)
        mark(v)
        true
      end

      # -- power allocation -------------------------------------------------------------------

      def channels(v) = Array(power_def(v)&.[]("channels"))

      def allocation(v)
        own = vd(v)["pow"]
        return own if own.is_a?(Hash) && !own.empty?

        d = power_def(v)&.[]("default")
        return d if d && !d.empty?

        ch = channels(v)
        ch.empty? ? {} : ch.to_h { |c| [c, (100.0 / ch.size).round(1)] }
      end

      # Sets one channel's share; the others keep theirs, and together they
      # may not exceed 100%.
      def allocate(actor, v, channel, pct)
        raise ValidationError, "You can't manage #{v.name}'s power from there." unless can?(actor, v, "engineer") || can?(actor, v, "control")

        ch = channels(v)
        raise ValidationError, "#{v.name} has no power channels." if ch.empty?

        c = ch.find { |x| x == channel.to_s || x.start_with?(channel.to_s) } or
          raise ValidationError, "Channels: #{ch.join(', ')}."
        n = Float(pct.to_s, exception: false) or raise ValidationError, "Give a percentage."
        raise ValidationError, "Give 0-100%." unless n.between?(0, 100)

        h = allocation(v).dup
        h[c] = n
        total = h.values.sum
        raise ValidationError, "That would be #{total.round}% of the power; lower another channel first." if total > 100.0001

        vd(v)["pow"] = h.transform_values { |x| x.round(1) }
        publish(:power_allocated, vehicle: v, allocation: vd(v)["pow"], actor: actor)
        dirty(v, soft: true)
        mark(v)
        vd(v)["pow"]
      end

      # How a channel is supplied relative to its default share (1.0 =
      # as designed; 0 when unpowered), times the power balance.
      def channel_factor(v, channel)
        return 1.0 if biological?(v)
        return 0.0 unless powered?(v)

        ch = channels(v)
        return 1.0 if ch.empty? || !ch.include?(channel.to_s)

        base = (power_def(v)&.dig("default", channel.to_s) || (100.0 / ch.size)).to_f
        mine = allocation(v)[channel.to_s].to_f
        f = base.positive? ? mine / base : 1.0
        (f * power_balance(v)).clamp(0.0, 2.0)
      end

      # Generation over draw, at most 1: an overdrawn reactor runs everything weaker.
      def power_balance(v)
        e = engineering(v)
        return 1.0 if e["total_draw"].zero?

        (e["power"] / e["total_draw"]).clamp(0.0, 1.0)
      end

      # -- the power tick -----------------------------------------------------------------------

      def schedule_power_tick(v)
        @powered[v]&.cancel!
        every = policy("power")["tick"].to_f.clamp(0.5, 60)
        @powered[v] = @engine.scheduler.every(every, owner: v, name: "vehicle power #{v.id}") { power_tick(v, every) }
      end

      def power_tick(v, seconds)
        return @powered.delete(v)&.cancel! unless v.world && powered?(v) && !biological?(v)

        pd = power_def(v)
        e = engineering(v)
        if rpg.resources? && rpg.block(v)
          rpg.atomic(reason: :power) do |x|
            on = x.on(v)
            if pd && (res = pd["resource"]) && rpg.block(v).has_resource?(res)
              net = (e["total_draw"] - e["power"]) * seconds / 10.0
              net.positive? ? on.consume(res, net, partial: true) : on.restore(res, -net)
            end
            if pd && (heat = pd["heat"]) && rpg.block(v).has_resource?(heat)
              dh = (e["heat"] * (moving?(v) ? 1.0 : 0.4) - e["cooling"]) * seconds / 10.0
              dh.positive? ? on.restore(heat, dh) : on.consume(heat, -dh, partial: true)
            end
            recharge_shield(v, on, seconds)
            active_states(v).each do |id|
              (@defs.state(id)&.[]("drain") || {}).each do |r, n|
                next unless rpg.block(v).has_resource?(r)

                n.to_f.positive? ? on.consume(r, n.to_f * seconds, partial: true) : on.restore(r, -n.to_f * seconds)
              end
            end
          end
        end
        check_limits(v, pd)
      rescue RPG::InsufficientResource, ValidationError => e
        Log.debug("vehicle power #{v.id}: #{e.message}")
      end

      def check_limits(v, pd)
        return unless pd && rpg.block(v)

        if (res = pd["resource"]) && rpg.block(v).has_resource?(res) && rpg.resource_value(v, res).to_f <= 0
          tell_occupants(v, "{red}#{v.name} runs out of #{rpg.defs.resource(res)&.name&.downcase || res} and shuts down!{x}")
          return power_off(v, reason: :emergency)
        end
        heat = pd["heat"] or return
        return unless rpg.block(v).has_resource?(heat)

        pct = 100.0 * rpg.resource_value(v, heat).to_f / [rpg.resource_max(v, heat).to_f, 1].max
        if pd["shutdown"] && pct >= pd["shutdown"].to_f
          tell_occupants(v, "{red}#{v.name} overheats and shuts down!{x}")
          power_off(v, reason: :emergency)
        elsif pd["overheat"] && pct >= pd["overheat"].to_f
          set_state(v, "overheated") unless state?(v, "overheated")
        elsif state?(v, "overheated") && pct < pd["overheat"].to_f * 0.8
          clear_state(v, "overheated")
        end
      end

      # Refuelling and recharging: at a station (room flag "fuel_station" or
      # "charging_station", or props {"refuel": [resource ids], "fuel_price": n}),
      # or from an item that carries it ("gear" vehicle data "fuel": amount,
      # "tank": resource).
      def refuel(actor, v, resource: nil, item: nil)
        check_access!(actor, v, "drive")
        raise ValidationError, "#{v.name} isn't here." unless v.room.equal?(actor.room) || inside?(actor, v)

        if item
          d = component_data(item)
          res = d["tank"] || resource or raise ValidationError, "#{item.name} holds no fuel."
          amount = d["fuel"].to_f
          raise ValidationError, "#{item.name} is empty." unless amount.positive?
          raise ValidationError, "#{v.name} doesn't use that." unless rpg.block(v)&.has_resource?(res)

          before = rpg.resource_value(v, res).to_f
          rpg.restore(v, res, amount, reason: :refuel)
          world.destroy(item)
          got = rpg.resource_value(v, res).to_f - before
          publish(:refuelled, vehicle: v, resource: res, amount: got, actor: actor)
          mark(v)
          return [res, got.round(1), "#{item.name}"]
        end
        room = v.room
        offered = Array(room["refuel"])
        offered += %w[fuel propellant] if room.flag?("fuel_station")
        offered += %w[battery reactor_energy] if room.flag?("charging_station")
        res = resource || offered.find { |r| rpg.block(v)&.has_resource?(r) }
        raise ValidationError, "There is no fuel here for #{v.name}." unless res && offered.include?(res) && rpg.block(v)&.has_resource?(res)

        missing = rpg.resource_max(v, res).to_f - rpg.resource_value(v, res).to_f
        raise ValidationError, "#{v.name} is already full." if missing < 0.5

        cost = (missing * (room["fuel_price"] || 0).to_f).ceil
        cur = currency
        raise ValidationError, "That costs #{cost} #{cur}; you have #{actor.balance(cur)}." if actor.balance(cur) < cost

        @engine.economy.destroy(from: actor, cur: cur, amount: cost, sink: "refuel", by: actor, meta: { "vehicle" => v.id }) if cost.positive?
        rpg.set_resource(v, res, rpg.resource_max(v, res), reason: :refuel)
        publish(:refuelled, vehicle: v, resource: res, amount: missing, actor: actor, price: cost)
        mark(v)
        [res, missing.round(1), cost.positive? ? "#{cost} #{cur}" : "free"]
      end

      # After a restart: powered vehicles tick again, routes continue,
      # autonomous ones think, states expire on time.
      def resume_all
        @vehicles.each_value do |v|
          states(v).each do |id, t|
            next if t.to_f.zero?

            left = t.to_f - wall_now
            left.positive? ? schedule_state_expiry(v, id, left) : expire_state(v, id)
          end
          schedule_power_tick(v) if vd(v)["on"] && !biological?(v)
          # A step under way when the server stopped is not resumed (it
          # was never completed): the vehicle is where it was, at rest,
          # unless its autopilot drives it on.
          if !vd(v)["nav"] && (state?(v, "moving") || vd(v)["spd"].to_f.positive?)
            clear_state(v, "moving", quiet: true)
            vd(v)["spd"] = 0.0
            dirty(v, soft: true)
          end
          # (a journey of a player's goes on when they say so: Mapping::Travel)
          if vd(v).dig("nav", "journey")
            vd(v).delete("nav")
            clear_state(v, "moving", quiet: true)
            dirty(v, soft: true)
          end
          resume_route(v) if vd(v)["nav"]
          schedule_think(v) if thinks?(v)
        end
      end
    end
  end
end
