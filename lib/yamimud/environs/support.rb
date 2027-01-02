# frozen_string_literal: true

module YamiMUD
  module Environs
    # Air, warmth and gravity aboard, and a vessel's own moment by moment
    # (mixed into System): life support and its power, reserves, pumps,
    # bulkheads and airlocks, water and air going from compartment to
    # compartment, and drives for long ways.
    #
    # Compartments are the rooms of a vehicle's interior, bulkheads and
    # airlock doors their ordinary doors: a closed one keeps air in and water
    # out, an open one lets both through. Nothing is simulated in a ship that
    # is as it should be and in which nobody breathes.
    module Support
      SHIP_STEP = 0.5 # share of a difference that goes through an open door in a second
      LEAK_AIR = 0.12 # share of the pressure an ordinary breach takes in a second
      LOW = { "o" => 60, "p" => 0.6 }.freeze

      def people_in(v)
        list = vehicles.interior_rooms(v).flat_map { |r| r.contents.grep(Actor) }
        (list + vehicles.occupants_of(v).select { |o| enclosed?(o, v) }).uniq
      end

      # Someone in it or on it.
      def anyone?(v) = !vehicles.occupants_of(v).empty? || vehicles.interior_rooms(v).any? { |r| r.contents.any?(Actor) }

      def cell_of(e, v) = vehicles.inside?(e, v) ? e.room.id.split(":", 2).last : Vessels::CABIN

      # How well life support works: 0 (off, broken, without power) to 1.
      # [level, "on" | "reserve" | "off" | "none"]
      def support_state(v)
        ls = support_of(v) or return [0.0, "none"]
        return [0.0, "off"] if !on?("life_support") || ship(v)["ls"] == "off" || vehicles.destroyed?(v)

        level = working_support(v, ls)
        return [level, "on"] if level > 0.05
        return [0.5, "reserve"] if ls["backup"] != false && reserve_left(v) > 0.0

        [0.0, "off"]
      end

      def support_level(v) = support_state(v)[0]

      def working_support(v, ls)
        return 0.0 unless vehicles.powered?(v)

        level = support_power(v).clamp(0.0, 1.0)
        parts = vehicles.components(v).select { |_, _, d, _| d["life_support"].to_f.positive? }
        unless parts.empty?
          need = parts.sum { |_, _, d, _| d["life_support"].to_f }
          level *= (parts.sum { |_, _, d, f| d["life_support"].to_f * f } / need).clamp(0.0, 1.0)
        end
        res = ls["resource"]
        block = @engine.rpg.resources? && @engine.rpg.block(v)
        level = 0.0 if res && block && block.has_resource?(res) && @engine.rpg.resource_value(v, res).to_f <= 0
        level
      end

      def reserve_left(v) = [support_of(v)&.[]("reserve").to_f - ship(v)["rsv"].to_f, 0.0].max

      def life_support(v, on, by: nil)
        raise ValidationError, "#{v.name} has no life support." unless support_of(v)

        change_ship(v) { |s| on ? s.delete("ls") : s["ls"] = "off" }
        tell_ship(v, on ? "Life support comes on." : "{yellow}Life support goes off.{x}")
        publish(:life_support_changed, vehicle: v, on: on, by: by)
        touch_ship(v)
      end

      def pumps(v, on, by: nil)
        raise ValidationError, "#{v.name} has no pumps." unless hull_of(v)&.[]("pumps").to_f.positive?

        change_ship(v) { |s| on ? s.delete("pump") : s["pump"] = "off" }
        publish(:pumps_changed, vehicle: v, on: on, by: by)
        touch_ship(v)
      end

      # How much water the pumps take out in a second: as much of what the hull
      # has as the channel `life_support` gives them, and nothing without power.
      def pump_rate(v)
        return 0.0 if ship(v)["pump"] == "off" || !vehicles.powered?(v)

        hull_of(v)&.[]("pumps").to_f * support_power(v)
      end

      # What that channel gives: 1 as designed, 0 for no power at all. A share
      # of nothing is nothing, also where the system's own default is that.
      def support_power(v)
        return 0.0 if vehicles.channels(v).include?("life_support") && !vehicles.allocation(v)["life_support"].to_f.positive?

        vehicles.channel_factor(v, "life_support")
      end

      # -- mending, filling, raising -------------------------------------------------------------------------------

      def patch_seconds = 8

      # Someone closes a breach by hand: a while in that compartment. Holds
      # until the hull is hit again; a workshop mends what caused it.
      def patch(e, v, key)
        raise ValidationError, "There is no breach in #{cell_name(v, key)}." unless cell(v, key)["b"].to_f.positive?
        raise ValidationError, "You have to be in #{cell_name(v, key)} for that." unless cell_of(e, v) == key

        ev = publish(:breach_patching, vehicle: v, compartment: key, by: e, seconds: patch_seconds)
        raise ValidationError, ev.cancel_reason || "You cannot do that." if ev.respond_to?(:cancelled?) && ev.cancelled?

        @engine.scheduler.after(patch_seconds, owner: e, name: "patch #{v.id}") do
          next unless e.world && v.world && people_in(v).include?(e) && cell_of(e, v) == key

          publish(:breach_patched, vehicle: v, compartment: key, by: e) if cell(v, key)["b"].to_f.positive?
          seal_breach(v, key) && tell_ship(v, "{green}#{e.pn.sub(/\A./, &:upcase)} has patched the hull in #{cell_name(v, key)}.{x}")
        end
      end

      # Air for a tank: at an air station, or from a working life support.
      def refill(e, item)
        if e.room.flag?("air_station") then fill_air(item)
        else
          v = seat(e) || vessel_of_room(e.room)
          raise ValidationError, "There is nowhere to fill it here." unless v && support_state(v)[1] == "on"

          res = support_of(v)["resource"]
          @engine.rpg.consume(v, res, 2, reason: :environment) if res && @engine.rpg.block(v)&.has_resource?(res)
          fill_air(item)
        end
        changed(e)
        publish(:air_refilled, entity: e, item: item)
      end

      # Raising a sunken vessel takes one that can tow, above the wreck.
      def refloat(e, words)
        tug = vehicles.vehicle_of(e) || vehicles.vehicle_of_room(e.room)
        raise ValidationError, "You need a vessel that can tow." unless tug && vehicles.spec(tug)["tow"]
        raise ValidationError, "That is not for you to do on #{tug.name}." unless vehicles.can?(e, tug, "steer") || vehicles.can?(e, tug, "engineer") || vehicles.owner?(e, tug)

        room = tug.room
        wreck = nil
        32.times do
          wreck = room&.vehicles&.find { |x| ship(x)["sunk"] && Targeting.find([x], words.to_s) }
          break if wreck || room.nil?

          ex = room.get_exit("down")
          room = ex && !ex.dynamic? ? world.room(ex.to) : nil
          room = nil if room && at(room).medium != "underwater"
        end
        raise ValidationError, "There is no such wreck below." unless wreck
        if (o = vehicles.owner_name(wreck)) && !vehicles.owner?(e, wreck) && !vehicles.own(wreck)["abandoned"] && vehicles.own(wreck)["o"]
          raise ValidationError, "#{wreck.name} belongs to #{o}."
        end
        raise!(wreck, by: e)
        e.send_text("{green}#{wreck.name.sub(/\A./, &:upcase)} comes up.{x}")
        wreck
      end

      # -- doors aboard ----------------------------------------------------------------------------------------

      # The compartments that hang together: {key => [keys open to it]}.
      def open_ways(v)
        out = Hash.new { |h, k| h[k] = [] }
        vehicles.interior_rooms(v).each do |r|
          key = r.id.split(":", 2).last
          r.exits.each_value do |ex|
            next if ex.door? && ex.closed?
            next unless ex.to.start_with?("#{r.area.key}:")

            other = ex.to.split(":", 2).last
            out[key] |= [other]
            out[other] |= [key]
          end
        end
        out.default_proc = nil
        out
      end

      # Every door between compartments at once. Returns how many it moved.
      def bulkheads(v, close, by: nil)
        n = 0
        vehicles.interior_rooms(v).each do |r|
          r.exits.each_value do |ex|
            next if !ex.door? || ex.closed? == close || ex.flag?("locked")

            @engine.interactions.door(r, ex, close ? "close" : "open")
            n += 1
          end
        end
        tell_ship(v, close ? "{yellow}The bulkheads close.{x}" : "The bulkheads open.") if n.positive?
        publish(:bulkheads, vehicle: v, closed: close, by: by) if n.positive?
        touch_ship(v)
        n
      end

      # Lets a compartment's air (and what is in it) out, on purpose.
      def vent(v, key, by: nil)
        raise ValidationError, "#{v.name} cannot be vented: it is open to the air." unless sealed_hull?(v)

        out = at(v.room)
        ev = publish(:venting, vehicle: v, compartment: key, by: by)
        raise ValidationError, ev.cancel_reason || "It cannot be vented." if ev.respond_to?(:cancelled?) && ev.cancelled?

        set_cell(v, key, p: out.num("pressure"), o: out.medium == "space" ? 0 : out.num("oxygen"), x: out.num("toxicity")) unless out.medium == "underwater"
        set_cell(v, key, w: 100) if out.medium == "underwater"
        tell_ship(v, "{yellow}#{cell_name(v, key).sub(/\A./, &:upcase)} is vented.{x}")
        touch_ship(v)
      end

      # -- the hatch ---------------------------------------------------------------------------------------------

      def hostile_out?(v, out = at(v.room)) = out.medium == "underwater" || out.medium == "space" || out.num("pressure") < 0.5

      # Does one have to come in through the hatch, one compartment after the other?
      def by_hatch?(v) = active? && !v.room.nil? && vessel?(v) && sealed_hull?(v) && !vehicles.interior_rooms(v).empty? && hostile_out?(v)

      # Vehicles::Interiors asks before anyone goes out or in.
      def check_hatch!(e, v, way, force: false)
        return unless active? && vessel?(v) && v.room && !force

        out = at(v.room)
        if sealed_hull?(v) && hostile_out?(v, out) && !ship(v)["ov"] && !vehicles.destroyed?(v)
          hatch = vehicles.hatch_room(v)
          key = hatch&.id&.split(":", 2)&.last
          open = key ? Array(open_ways(v)[key]) : []
          raise ValidationError, "The hatch stays shut while the inner door is open. Close it first ('bulkheads close')." unless open.empty?
        end
        return unless way == :out && subject?(e)

        needs = needs_of(out)
        return if needs.empty? || way(e, out, among: needs) || (out.medium == "water" && !held_up?(e, out) && buoyancy(e).positive?)

        raise ValidationError, "You cannot get out here. #{refusal(e, out, needs)}"
      end

      # The hatch stood open: its compartment is as it is outside now.
      def hatch_used(v)
        return unless active? && vessel?(v) && v.room && sealed_hull?(v)

        out = at(v.room)
        return unless hostile_out?(v, out)

        key = vehicles.hatch_room(v)&.id&.split(":", 2)&.last || Vessels::CABIN
        out.medium == "underwater" ? set_cell(v, key, w: 100) : set_cell(v, key, p: out.num("pressure"))
        publish(:hatch_opened, vehicle: v, compartment: key, outside: out.medium)
        touch_ship(v)
      end

      # -- a vessel's own time --------------------------------------------------------------------------------------

      def ship_interval = [config("vehicle_interval", 4.0).to_f, 0.5].max
      def ship_active?(v) = @ships.key?(v)

      # Something about a vessel has changed: does it need looking after?
      def touch_ship(v)
        return unless active? && v&.world
        return calm(v) if vehicles.destroyed?(v) || !vessel?(v)

        if restless?(v)
          unless @ships.key?(v)
            @ship_last[v] = clock
            @ships[v] = @engine.scheduler.every(ship_interval, initial_delay: stagger(ship_interval), owner: v, name: "vessel #{v.id}") { YamiMUD.best_effort("vessel #{v.id}") { ship_tick(v) } }
          end
        else
          calm(v)
        end
        people_in(v).each { |e| look(e) }
        vehicles.mark(v)
      end

      def calm(v)
        @ships.delete(v)&.cancel!
        @ship_last.delete(v)
        @ship_told.delete(v)
      end

      def restless?(v)
        s = ship(v)
        return false if s["sunk"]
        return true if s["c"] && s["c"].any? { |_, c| c.any? { |k, x| k != "b" || x.to_f.positive? } } && !settled?(v)

        out = v.room && at(v.room) or return false
        h = hull_of(v)
        return true if h && too_deep(v, h, out).positive?
        return true if h && out.medium == "air" && on?("aviation") && !flying?(v, h)
        return true if h && out.medium == "water" && on?("buoyancy") && lift(v).negative? && !Array(h["media"]).include?("underwater")

        return true if sealed_hull?(v) && !support_of(v).nil? && !people_in(v).empty?

        anyone?(v) && !drifting(v, out).nil?
      end

      # Whether nothing will change any more by itself: open to vacuum, all
      # of it, and nothing to put it right.
      def settled?(v)
        return false if support_level(v).positive? || (hull_of(v)&.[]("pumps").to_f.positive? && vehicles.powered?(v) && flooding(v).positive?)

        out = at(v.room)
        return false if breaches(v).any? { |k| out.water? ? cell(v, k)["w"].to_f < 100 : (cell_value(v, k, "p") - out.num("pressure")).abs > LEAST_P }

        ways = open_ways(v)
        cells(v).all? { |k| Array(ways[k]).all? { |o| (cell(v, k)["w"].to_f - cell(v, o)["w"].to_f).abs < 1 && (cell_value(v, k, "p") - cell_value(v, o, "p")).abs < LEAST_P } } && people_in(v).empty?
      end
      LEAST_P = 0.03

      def ship_tick(v, given = nil)
        return calm(v) unless v.world && !vehicles.destroyed?(v)

        now = clock
        dt = given || (now - @ship_last[v].to_f).clamp(0.0, ship_interval * 3)
        @ship_last[v] = now
        out = at(v.room) or return calm(v)
        h = hull_of(v)
        crush(v, h, out, dt) if h
        return calm(v) unless v.world && !vehicles.destroyed?(v)

        water_aboard(v, h, out, dt) if h && on?("flooding")
        air_aboard(v, out, dt) if sealed_hull?(v)
        return if h && foundering?(v, h, out)

        fly_or_fall(v, h, out, dt) if h
        drift_ship(v, out, dt)
        return calm(v) unless v.world && !vehicles.destroyed?(v)

        report(v)
        people_in(v).each { |e| look(e) }
        vehicles.mark(v)
        calm(v) unless restless?(v)
      end

      def too_deep(v, h, out)
        return 0.0 unless out.medium == "underwater" && h["max_depth"] && on?("pressure") && on?("vehicle_damage")

        [out.num("water_depth") - h["max_depth"].to_f, 0.0].max
      end

      def crush(v, h, out, dt)
        over = too_deep(v, h, out)
        return unless over.positive? && dt.positive?

        hurt_ship(v, over / 10.0 * (h["crush"] || 5).to_f * dt, "The hull groans under the pressure!")
      end

      # Hull points, by the vehicle system's own rules for what follows.
      def hurt_ship(v, amount, words = nil)
        rpg = @engine.rpg
        vid = vehicles.vital_for(v)
        return unless vid && rpg.resources? && rpg.block(v)&.has_resource?(vid) && amount.positive?

        told = (@ship_told[v] ||= {})
        tell_ship(v, "{red}#{words}{x}") if words && (told[words] = told[words].to_i + 1) % 3 == 1
        rpg.consume(v, vid, amount, partial: true, reason: :environment)
        publish(:vessel_damage, vehicle: v, amount: amount.round(1))
        if rpg.resource_value(v, vid).to_f <= 0
          at(v.room).water? ? sink!(v) : (@engine.combat.enabled? ? @engine.combat.check_defeat(v, by: nil, act: nil) : vehicles.wreck!(v))
        else
          hull_hurt(v)
        end
      end

      def water_aboard(v, h, out, dt)
        change = {}
        list = cells(v)
        list.each { |k| change[k] = cell(v, k)["w"].to_f }
        if out.water?
          list.each do |k|
            b = cell(v, k)["b"].to_f
            next unless b.positive?

            change[k] += (h["leak"] || 1.0).to_f * b * (1.0 + (out.num("water_depth") * (out.medium == "underwater" ? 0.02 : 0))) * dt
          end
        end
        ways = open_ways(v)
        list.combination(2) do |a, b|
          next unless ways[a]&.include?(b)

          flow = (change[a] - change[b]) * [SHIP_STEP * dt * 0.4, 0.5].min
          change[a] -= flow
          change[b] += flow
        end
        rate = pump_rate(v)
        if rate.positive? && change.values.any?(&:positive?)
          left = rate * dt
          change.sort_by { |_, w| -w }.each do |k, w|
            out_of = [w, left].min
            change[k] -= out_of
            left -= out_of
          end
        end
        change.each { |k, w| set_cell(v, k, w: w.clamp(0.0, 100.0)) if (w - cell(v, k)["w"].to_f).abs > 0.001 }
      end

      def air_aboard(v, out, dt)
        list = cells(v)
        v_ = %w[p o t x].to_h { |q| [q, list.to_h { |k| [k, q == "x" ? cell(v, k)["x"].to_f : cell_value(v, k, q)] }] }
        dry = !out.water?
        list.each do |k|
          b = cell(v, k)["b"].to_f
          next unless b.positive? && dry

          v_["p"][k] += (out.num("pressure") - v_["p"][k]) * [LEAK_AIR * b * dt, 1.0].min
          v_["x"][k] += (out.num("toxicity") - v_["x"][k]) * [LEAK_AIR * b * dt, 1.0].min if out.num("pressure") > 0.3
        end
        ways = open_ways(v)
        list.combination(2) do |a, b|
          next unless ways[a]&.include?(b)

          share = [SHIP_STEP * dt, 0.5].min
          v_.each_value do |h|
            flow = (h[a] - h[b]) * share
            h[a] -= flow
            h[b] += flow
          end
        end
        people = people_in(v)
        breathing = people.reject { |e| outfit(e).breathes.include?("none") }
        ls = support_of(v)
        use = (ls ? ls["loses"] || 0.3 : 0.3).to_f / list.size
        breathing.each { |e| k = cell_of(e, v); v_["o"][k] = [v_["o"][k] - (use * list.size * dt), 0.0].max if v_["o"].key?(k) } if on?("oxygen")
        run_support(v, ls, v_, list, breathing.size, out, dt)
        list.each { |k| set_cell(v, k, p: v_["p"][k], o: v_["o"][k].clamp(0.0, 100.0), t: v_["t"][k], x: v_["x"][k]) }
      end

      def run_support(v, ls, vals, list, people, out, dt)
        level, how = support_state(v)
        if level.positive?
          step = (ls["restores"] || 3).to_f * level * dt
          list.each do |k|
            vals["p"][k] = toward(vals["p"][k], nominal(v, "p"), step / 100.0)
            vals["o"][k] = toward(vals["o"][k], nominal(v, "o"), step) if vals["o"][k] < nominal(v, "o")
            vals["t"][k] = toward(vals["t"][k], nominal(v, "t"), step)
            vals["x"][k] = toward(vals["x"][k], 0.0, step)
          end
          if how == "reserve"
            change_ship(v) { |s| s["rsv"] = (s["rsv"].to_f + dt).round(1) }
          else
            change_ship(v) { |s| s.delete("rsv") } if ship(v)["rsv"]
            spend_support(v, ls, people, dt)
          end
        else
          list.each { |k| vals["t"][k] += (out.num("temperature") - vals["t"][k]).clamp(-60, 60) * [0.01 * dt, 0.5].min }
        end
      end

      def spend_support(v, ls, people, dt)
        rpg = @engine.rpg
        block = rpg.resources? && rpg.block(v) or return
        res = ls["resource"]
        rpg.consume(v, res, ls["per_person"].to_f * people * dt, partial: true, reason: :environment) if res && people.positive? && ls["per_person"].to_f.positive? && block.has_resource?(res)
        (ls["power"] || {}).each { |r, n| rpg.consume(v, r, n.to_f * dt, partial: true, reason: :environment) if block.has_resource?(r) }
      end

      def toward(value, goal, step) = value < goal ? [value + step, goal].min : [value - step, goal].max

      # Too much water in it, or too heavy: it goes down.
      def foundering?(v, h, out)
        return false unless out.medium == "water" && on?("buoyancy")

        limit = (h["sink_at"] || 70).to_f
        return false unless flooding(v) >= limit || (lift(v).negative? && !Array(h["media"]).include?("underwater"))

        sink!(v)
        true
      end

      # -- in the air ------------------------------------------------------------------------------------------------

      def flying?(v, h)
        return true if vehicles.moving?(v)
        return false if !vehicles.powered?(v) || Array(vehicles.vd(v)["dis"]).include?("move")
        return true if h["hovers"]

        (vehicles.vd(v)["thr"] || 0.6).to_f * 100 >= h["min_speed"].to_f
      end

      def fly_or_fall(v, h, out, dt)
        return unless out.medium == "air" && on?("aviation") && !flying?(v, h)

        told = (@ship_told[v] ||= {})
        told["fall"] = told["fall"].to_f + dt
        glide = h["glides"] ? 3.0 : 1.0
        return if told["fall"] < policy("fall_seconds").to_f * 3 * glide

        told["fall"] = 0.0
        ex = v.room.get_exit("down")
        to = ex && !ex.closed? && !ex.dynamic? && world.room(ex.to) or return
        tell_ship(v, h["glides"] ? "{yellow}#{v.name.sub(/\A./, &:upcase)} glides down without power.{x}" : "{red}#{v.name.sub(/\A./, &:upcase)} is falling!{x}")
        vehicles.stop_route(v)
        told["fell"] = told["fell"].to_i + 1
        vehicles.relocate(v, to, direction: "down")
        publish(:vehicle_fell, vehicle: v, to: to, glides: h["glides"] == true)
        return if at(to).medium == "air"

        n = told.delete("fell")
        share = (h["glides"] ? (runway?(to) ? 0.0 : 0.08) : 0.35 * n).clamp(0.0, 1.0)
        rpg = @engine.rpg
        vid = vehicles.vital_for(v)
        full = vid && rpg.resources? && rpg.block(v)&.has_resource?(vid) ? rpg.resource_max(v, vid).to_f : 0.0
        publish(:vehicle_crashed, vehicle: v, to: to, share: share)
        share.positive? && on?("vehicle_damage") ? hurt_ship(v, full * share, "#{v.name.sub(/\A./, &:upcase)} hits the #{at(to).water? ? 'water' : 'ground'}!") : tell_ship(v, "#{v.name.sub(/\A./, &:upcase)} comes down safely.")
      end

      # -- adrift ---------------------------------------------------------------------------------------------------------

      # The exit a current pushes an unpowered, unanchored ship through.
      def drifting(v, out)
        return nil unless out.medium == "water" && on?("aquatic") && !ship(v)["anc"] && !vehicles.powered?(v) && !vehicles.moving?(v) && !vehicles.biological?(v)

        dir, strength = current(out)
        return nil unless dir && strength >= policy("drift_from").to_f

        ex = v.room.get_exit(dir)
        to = ex && !ex.closed? && !ex.dynamic? && world.room(ex.to)
        to && at(to).medium == "water" && !to.flag?("no_vehicles") && vehicles.fit_problem(v, ex, to).nil? ? [dir, to] : nil
      end

      def drift_ship(v, out, dt)
        dir, to = drifting(v, out)
        return unless dir && anyone?(v)

        told = (@ship_told[v] ||= {})
        told["drift"] = told["drift"].to_f + dt
        return if told["drift"] < policy("drift_seconds").to_f

        told["drift"] = 0.0
        tell_ship(v, "{yellow}#{v.name.sub(/\A./, &:upcase)} drifts #{dir}.{x}")
        vehicles.relocate(v, to, direction: dir)
        publish(:vessel_drifted, vehicle: v, to: to, direction: dir)
      end

      # What the crew is told once, when it gets there.
      def report(v)
        told = (@ship_told[v] ||= {})
        cells(v).each do |k|
          { "o" => "The air in %s is getting bad.", "p" => "The pressure in %s is falling." }.each do |q, words|
            low = sealed_hull?(v) && cell_value(v, k, q) < LOW[q]
            tell_ship(v, "{red}#{format(words, cell_name(v, k))}{x}") if low && !told[[q, k]]
            low ? told[[q, k]] = true : told.delete([q, k])
          end
          step = [25, 50, 75, 100].rindex { |n| cell(v, k)["w"].to_f >= n }
          tell_ship(v, "{red}#{cell_name(v, k).sub(/\A./, &:upcase)} is #{%w[a\ quarter half three\ quarters completely][step]} under water.{x}") if step && step > told[["w", k]].to_i - 1 && told[["w", k]].to_i < step + 1
          told[["w", k]] = step ? step + 1 : 0
        end
        how = support_state(v)[1]
        tell_ship(v, how == "reserve" ? "{red}Life support runs on its reserve: #{Mapping.seconds(reserve_left(v))}.{x}" : "{red}Life support has failed!{x}") if told["ls"] && told["ls"] != how && %w[reserve off].include?(how)
        told["ls"] = how
        tilt = listing(v)
        leaning = hull_of(v)&.[]("list_at") && tilt >= hull_of(v)["list_at"]
        tell_ship(v, "{yellow}#{v.name.sub(/\A./, &:upcase)} lists by #{tilt.round} degrees.{x}") if leaning && !told["list"]
        told["list"] = leaning ? true : nil
      end
    end
  end
end
