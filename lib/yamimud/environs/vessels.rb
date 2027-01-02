# frozen_string_literal: true

module YamiMUD
  module Environs
    # Vehicles against their surroundings (mixed into System): hulls and what
    # they stand (depth, height, waves, wind, shallow water), breaches,
    # flooding, pumps, ballast, listing and sinking, anchors, stalling.
    #
    # The vehicles stay the vehicle system's: their hull resource, components,
    # damage states, modes, crews and rooms are used as they are. A vehicle
    # says which hull_profile, life_support_system and vehicle_drive it has in
    # its prototype's props ("environment"). One without any of them is not
    # touched by anything here.
    #
    # Its state is kept with it (vehicle_data "env") and saved like the rest:
    #
    #   c {compartment => {p pressure, o oxygen, t temperature, w water %, b breach}}
    #   bal ballast %   anc anchored   pump off   ls off   rsv seconds of reserve air
    #   ov safety override   sunk   cd drive ready at   jump {to, at}
    #
    # A compartment is a room of its interior, or "cabin". What is as it
    # should be is not stored. A vehicle has a task only while something is
    # not (water coming in, air going out), or while people breathe its air.
    module Vessels
      CABIN = "cabin"
      LEAST = 0.02

      def vehicles = @engine.vehicles
      def seat(e) = vehicles.enabled? ? vehicles.vehicle_of(e) : nil

      def vessel_data(v)
        d = v["environment"]
        d = world.prototype(v.proto_id)&.data&.dig("props", "environment") if !d.is_a?(Hash) && v.respond_to?(:proto_id)
        d.is_a?(Hash) ? d : nil
      end

      def hull_of(v) = active? && (d = vessel_data(v)) ? @defs.hull(d["hull"]) : nil
      def support_of(v) = active? && (d = vessel_data(v)) ? @defs.life_support(d["life_support"]) : nil

      def drive_of(v)
        return nil unless active?

        part = vehicles.components(v).find { |item, _, _, f| f.positive? && item_data(item)&.[]("drive") }
        @defs.drive(part ? item_data(part[0])["drive"] : vessel_data(v)&.[]("drive"))
      end

      def vessel?(v) = !hull_of(v).nil? || !support_of(v).nil?

      # The vessel whose interior a room is, if it has a hull or life support.
      def vessel_of_room(room)
        return nil unless vehicles.enabled? && room.flag?("vehicle_interior")

        v = vehicles.vehicle_of_room(room)
        v && vessel?(v) ? v : nil
      end

      # Someone who sits inside, not on it.
      def enclosed?(e, v)
        return false unless vessel?(v)

        pos = vehicles.position(v, vehicles.position_of(e).to_s)
        !(pos && pos["exposed"])
      end

      def ship(v) = vehicles.vd(v)["env"] || {}

      def change_ship(v)
        h = (vehicles.vd(v)["env"] ||= {})
        yield h
        vehicles.vd(v).delete("env") if h.empty?
        vehicles.dirty(v, soft: true)
      end

      def sealed_hull?(v)
        h = hull_of(v) or return !support_of(v).nil?
        h["sealed"].nil? ? Array(h["media"]).intersect?(%w[underwater space]) : h["sealed"]
      end

      # -- compartments --------------------------------------------------------------------------------------

      def cells(v)
        rooms = vehicles.interior_rooms(v)
        rooms.empty? ? [CABIN] : rooms.map { |r| r.id.split(":", 2).last }
      end

      def cell(v, key) = ship(v).dig("c", key) || {}

      def nominal(v, what)
        env = support_of(v)&.[]("env") || {}
        case what
        when "p" then (env["pressure"] || 1.0).to_f
        when "o" then (env["oxygen"] || 100).to_f
        when "t" then (env["temperature"] || 20).to_f
        else 0.0
        end
      end

      def cell_value(v, key, what) = (cell(v, key)[what] || nominal(v, what)).to_f

      def set_cell(v, key, **values)
        now = cell(v, key)
        return if values.all? { |k, x| (k = k.to_s) && ((now[k] || (%w[w b x].include?(k) ? 0.0 : nominal(v, k))).to_f - x.to_f).abs < 0.0005 }

        change_ship(v) do |h|
          c = ((h["c"] ||= {})[key] ||= {})
          values.each do |k, x|
            k = k.to_s
            near = k == "w" || k == "b" ? x.to_f < LEAST : (x.to_f - nominal(v, k)).abs < LEAST
            near ? c.delete(k) : c[k] = x.to_f.round(3)
          end
          h["c"].delete(key) if c.empty?
          h.delete("c") if h["c"].empty?
        end
      end

      # The conditions in the compartment a room is.
      def compartment(v, room) = inner_place(v, room.id.split(":", 2).last, room)
      def cabin(v) = inner_place(v, CABIN, v.room)

      def inner_place(v, key, room)
        out = v.room ? at(v.room) : nil
        c = cell(v, key)
        w = c["w"].to_f
        env = Places::NORMAL.dup
        if sealed_hull?(v)
          env["pressure"] = cell_value(v, key, "p")
          env["oxygen"] = cell_value(v, key, "o")
          env["temperature"] = cell_value(v, key, "t")
          env["toxicity"] = c["x"].to_f
        elsif out
          %w[pressure oxygen temperature toxicity corrosion atmosphere].each { |k| env[k] = out[k] if out[k] }
          env["pressure"] = 1 if out.medium == "underwater"
        end
        g = support_of(v)&.dig("env", "gravity")
        env["gravity"] = g && support_level(v).positive? ? g : (out ? out["gravity"] : 1)
        shield = hull_of(v)&.[]("shielding") || {}
        extra = support_of(v)&.[]("protects") || {}
        env["radiation"] = (out ? out.num("radiation") : 0.0) * (1.0 - shield["radiation"].to_f) * (1.0 - (extra["radiation"].to_f * support_level(v)))
        env["indoors"] = true
        env["elevation"] = out["elevation"] if out && out["elevation"]
        env["water_depth"] = (w / 100.0 * 2.5).round(2) if w >= 1
        medium = w >= Places::FLOODED ? "underwater" : "ground"
        env["pressure"] = [env["pressure"], out["pressure"].to_f].max if medium == "underwater" && out
        Places::Place.new(room: room, type: "vehicle", medium: medium, env: env, own: Places::NORMAL.slice("oxygen").merge(env), vehicle: v, cell: c, sealed: sealed_hull?(v))
      end

      # -- where it can go -------------------------------------------------------------------------------------

      # Vehicles::Movement asks before every step, routes and autopilots too:
      # nil, or why the hull does not take it.
      def hull_problem(v, mode, room)
        return nil unless active?

        h = hull_of(v) or return nil
        place = truly(room)
        here = v.room && truly(v.room)
        media = h["media"]
        if media && !media.include?(place.medium) && !(place.medium == "ground" && berth?(room))
          return "there is no water there" if place.medium == "ground" && !media.intersect?(%w[air space])

          return "the hull is not made for that"
        end
        if place.medium == "underwater"
          return "it cannot go under water" if mode && mode["medium"] == "water"

          deepest = h["max_depth"]
          d = place.num("water_depth")
          return "it is #{meters(d)} deep there, and the hull stands #{meters(deepest)}" if deepest && on?("pressure") && d > deepest * (ship(v)["ov"] ? 1.5 : 1.0)
        elsif place.medium == "water"
          depth = place["water_depth"]
          return "the water is too shallow (#{meters(depth)})" if h["draft"] && depth && depth.to_f < draft(v, h)
          return "the sea is too rough (waves of #{meters(place['waves'])})" if h["max_waves"] && place["waves"].to_f > h["max_waves"] && !ship(v)["ov"]
        elsif place.medium == "air" && on?("aviation")
          return "it is #{meters(place.altitude)} high there, and it can fly up to #{meters(h['max_altitude'])}" if h["max_altitude"] && place.altitude > h["max_altitude"]
          return "the wind is too strong (#{wind(place)[1].round} km/h)" if h["max_wind"] && wind(place)[1] > h["max_wind"] && !ship(v)["ov"]
          return "it needs a runway to take off" if h["vertical"] == false && here&.medium == "ground" && !runway?(v.room)
        elsif place.medium == "ground" && h["vertical"] == false && on?("aviation") && here&.medium == "air" && !runway?(room)
          return "it needs a runway to land"
        end
        nil
      end

      # Where a ship can lie on land: a slipway, a shipyard.
      BERTHS = %w[slipway shipyard dock hangar landing_pad].freeze
      def berth?(room) = BERTHS.any? { |f| room.flag?(f) }

      def runway?(room) = room.flag?("runway") || world.terrain_of(room).id == "runway"

      # A loaded or flooded ship lies deeper.
      def draft(v, h) = (h["draft"].to_f * (1.0 + (flooding(v) / 100.0) + (ship(v)["bal"].to_f / 200.0))).round(1)

      # Why it cannot leave where it is (nil: it can).
      def hold_problem(v)
        s = ship(v)
        return "it lies at anchor" if s["anc"]
        return "it has sunk" if s["sunk"]
        return "its drive is charging" if s["jump"]

        nil
      end

      def still_air_and_water?(room)
        p = at(room)
        !current(p)[1].positive? && !wind(p)[1].positive?
      end

      # Seconds and costs of a step: wind and current, waves, listing, water in
      # the hull, gravity.
      def step_factors(v, room, dir, dest)
        h = hull_of(v) or return [1.0, 1.0]
        place = at(dest)
        time = 1.0
        cost = 1.0
        if place.water? && on?("aquatic")
          d, strength = current(place)
          if d && strength.positive?
            push = d == dir ? 1 : (Directions.reverse(d) == dir ? -1 : 0)
            time *= push.positive? ? 1.0 / (1.0 + (strength * 0.08)) : (push.negative? ? 1.0 + (strength * 0.15) : 1.0 + (strength * 0.03))
            cost *= push.negative? ? 1.0 + (strength * 0.1) : 1.0
          end
          time *= 1.0 + (place["waves"].to_f * 0.05) if place.medium == "water"
        end
        wd, speed = wind(place)
        if (sail = h["sail"]) && place.medium == "water"
          # (a sail: nothing without wind, best with the wind from behind)
          angle = wd.nil? ? 0.8 : (wd == dir ? 1.0 : (Directions.reverse(wd) == dir ? 0.25 : 0.7))
          drive = (speed / 25.0).clamp(0.05, 2.0) * angle * sail
          time /= drive.clamp(0.1, 3.0)
        elsif place.medium == "air" && speed.positive? && on?("aviation")
          push = wd == dir ? -0.3 : (wd && Directions.reverse(wd) == dir ? 0.5 : 0.1)
          time *= (1.0 + (push * speed / 100.0)).clamp(0.5, 3.0)
          cost *= (1.0 + ([push, 0].max * speed / 100.0)).clamp(1.0, 3.0)
        end
        w = flooding(v)
        time *= 1.0 + (w / 50.0) if w.positive?
        time *= 1.0 + (listing(v) / 45.0) if on?("flooding")
        [time.clamp(0.2, 10.0), cost.clamp(0.2, 10.0)]
      end

      # -- water inside -----------------------------------------------------------------------------------------

      def flooding(v)
        c = ship(v)["c"] or return 0.0
        n = cells(v)
        n.empty? ? 0.0 : n.sum { |k| c.dig(k, "w").to_f } / n.size
      end

      # Degrees it leans over: water on one side only.
      def listing(v)
        c = ship(v)["c"] or return 0.0
        list = cells(v).map { |k| c.dig(k, "w").to_f }
        list.size < 2 ? 0.0 : ((list.max - (list.sum / list.size)) * 0.4).round(1)
      end

      def breaches(v) = (ship(v)["c"] || {}).select { |_, c| c["b"].to_f.positive? }.keys

      # A hole in the hull. size: 1 is an ordinary one.
      def breach!(v, key = nil, size: 1.0, by: nil)
        return false unless vessel?(v) && on?("vehicle_damage")

        list = cells(v)
        key = key.to_s if key
        key = list[(v.id.sum + breaches(v).size) % list.size] unless list.include?(key)
        ev = publish(:hull_breached, vehicle: v, compartment: key, size: size, by: by)
        return false if ev.respond_to?(:cancelled?) && ev.cancelled?

        set_cell(v, key, b: [cell(v, key)["b"].to_f + size, 5.0].min)
        tell_ship(v, "{red}#{key == CABIN ? 'The hull' : "The hull in #{cell_name(v, key)}"} is breached!{x}")
        touch_ship(v)
        key
      end

      def seal_breach(v, key)
        return false unless cell(v, key)["b"].to_f.positive?

        set_cell(v, key, b: 0)
        publish(:breach_sealed, vehicle: v, compartment: key)
        touch_ship(v)
        true
      end

      # The hull has taken damage: below its breach_at, water or vacuum gets in.
      def hull_hurt(v)
        h = hull_of(v) or return
        at_pct = h["breach_at"] or return
        share = vehicles.vital_share(v) * 100.0
        want = share < at_pct * 0.5 ? 2 : (share < at_pct ? 1 : 0)
        breach!(v) if breaches(v).size < [want, cells(v).size].min
        touch_ship(v)
      end

      # -- sinking ------------------------------------------------------------------------------------------------

      def sink!(v)
        s = ship(v)
        return if s["sunk"] || vehicles.destroyed?(v)

        ev = publish(:vessel_sinking, vehicle: v, room: v.room)
        return if ev.respond_to?(:cancelled?) && ev.cancelled?

        how = hull_of(v)["sinks"] || config("sinking", "wreck").to_s
        change_ship(v) { |h| h["sunk"] = true }
        vehicles.stop_route(v)
        tell_ship(v, "{red}#{v.name.sub(/\A./, &:upcase)} is sinking!{x}")
        v.room&.broadcast("{red}#{v.name.sub(/\A./, &:upcase)} sinks.{x}")
        abandon(v, reason: :sinking) unless how == "event"
        case how
        when "event", "strand" then vehicles.power_off(v, reason: :emergency) if vehicles.vd(v)["on"]
        when "destroy"
          vehicles.wreck!(v)
          publish(:vessel_sunk, vehicle: v, room: v.room, how: how)
          world.destroy(v) if v.world
          return
        else
          go_down(v)
          spend_hull(v)
          vehicles.wreck!(v)
        end
        publish(:vessel_sunk, vehicle: v, room: v.room, how: how)
      end

      # What has gone to the bottom is a wreck: nothing is left of its hull
      # points, and a shipyard has all of it to mend.
      def spend_hull(v)
        rpg = @engine.rpg
        vid = vehicles.vital_for(v)
        rpg.set_resource(v, vid, 0, reason: :environment) if vid && rpg.resources? && rpg.block(v)&.has_resource?(vid)
      end

      # A wreck with rooms can still be entered, through its hatch: what is
      # around it is in it.
      def open_wreck?(v) = active? && vehicles.destroyed?(v) && vessel?(v) && !vehicles.interior_rooms(v).empty?

      def wrecked(v)
        calm(v)
        return unless vessel?(v) && v.room && !vehicles.interior_rooms(v).empty?

        out = truly(v.room)
        cells(v).each do |k|
          if out.medium == "underwater" then set_cell(v, k, w: 100)
          elsif sealed_hull?(v) then set_cell(v, k, p: out.num("pressure"), o: out.num("oxygen"), t: out.num("temperature"))
          end
        end
        people_in(v).each { |e| look(e) }
      end

      # Mended or restored: afloat, tight and dry, no wreck any more.
      def refitted(v)
        return unless active? && vessel?(v)

        change_ship(v) { |h| %w[sunk raised c].each { |k| h.delete(k) } }
        touch_ship(v)
      end

      # Everyone leaves the ship where it is: into the water beside it.
      def abandon(v, reason: :abandoned)
        out = v.room or return 0
        people = (vehicles.occupants_of(v) + vehicles.interior_rooms(v).flat_map { |r| r.contents.grep(Actor) }).uniq
        people.each do |p|
          vehicles.leave(p, reason: reason, out: false, silent: true) if vehicles.vehicle_of(p)
          world.move_actor(p, out, silent: true) unless p.room.equal?(out)
          p.send_text("{yellow}You abandon #{v.name}.{x}\n#{Commands::Views.arrival(out, p, engine: @engine)}") if p.is_a?(Character)
        end
        publish(:vessel_abandoned, vehicle: v, people: people, reason: reason)
        people.size
      end

      # To the bottom, through the rooms below.
      def go_down(v)
        room = v.room
        32.times do
          ex = room&.get_exit("down")
          to = ex && !ex.closed? && !ex.dynamic? && world.room(ex.to)
          break unless to && at(to).medium == "underwater"

          room = to
        end
        return if room.nil? || room.equal?(v.room)

        vehicles.relocate(v, room, direction: "down")
      end

      # A sunken vessel is brought up again: afloat, and no better than it was.
      def raise!(v, by: nil)
        raise ValidationError, "#{v.name} has not sunk." unless ship(v)["sunk"]

        room = v.room
        32.times do
          break unless room && at(room).medium == "underwater"

          to = (ex = room.get_exit("up")) && !ex.dynamic? && world.room(ex.to)
          raise ValidationError, "There is no way up for #{v.name}." unless to

          room = to
        end
        ev = publish(:vessel_raising, vehicle: v, to: room, by: by)
        raise ValidationError, ev.cancel_reason || "It cannot be raised." if ev.respond_to?(:cancelled?) && ev.cancelled?

        vehicles.relocate(v, room, direction: "up") unless room.equal?(v.room)
        change_ship(v) do |h|
          %w[sunk c anc].each { |k| h.delete(k) }
          h["raised"] = true
        end
        vehicles.history!(v, by || "system", "raised")
        publish(:vessel_raised, vehicle: v, room: room, by: by)
        room
      end

      # -- orders ----------------------------------------------------------------------------------------------------

      def crew!(e, v, *caps)
        return if caps.any? { |c| vehicles.can?(e, v, c) } || vehicles.owner?(e, v) || vehicles.staff?(e)

        raise ValidationError, "That is not for you to do on #{v.name}."
      end

      def anchor(v, down, by: nil)
        h = hull_of(v)
        raise ValidationError, "#{v.name} has no anchor." unless h && h["anchor"]
        raise ValidationError, "#{v.name} is on the move." if vehicles.moving?(v)
        raise ValidationError, down ? "The anchor is down already." : "The anchor is not down." if (ship(v)["anc"] == true) == down
        raise ValidationError, "There is nothing to anchor in here." if down && !%w[water].include?(at(v.room).medium)

        change_ship(v) { |s| down ? s["anc"] = true : s.delete("anc") }
        vehicles.stop_route(v) if down
        tell_ship(v, down ? "The anchor goes down." : "The anchor comes up.")
        publish(:anchored, vehicle: v, down: down, by: by)
        touch_ship(v)
      end

      def ballast(v, percent, by: nil)
        h = hull_of(v)
        raise ValidationError, "#{v.name} has no ballast tanks." unless h && h["ballast"].to_f.positive?

        n = percent.to_f.clamp(0, 100).round
        change_ship(v) { |s| n.zero? ? s.delete("bal") : s["bal"] = n }
        publish(:ballast_changed, vehicle: v, ballast: n, by: by)
        touch_ship(v)
        n
      end

      # Floats (above 0) or sinks: its reserve, less ballast, water and load.
      def lift(v)
        h = hull_of(v) or return 0.0
        e = vehicles.engineering(v)
        load = e["cargo_capacity"].to_f.positive? ? 20.0 * e["cargo"].to_f / e["cargo_capacity"].to_f : 0.0
        ((h["buoyancy"] || 50).to_f - (ship(v)["bal"].to_f * h["ballast"].to_f / 100.0) - flooding(v) - load).round(1)
      end

      def override(v, on, by: nil)
        raise ValidationError, "#{v.name} has no safety limits to override." unless hull_of(v)

        change_ship(v) { |s| on ? s["ov"] = true : s.delete("ov") }
        publish(:override, vehicle: v, on: on, by: by)
        on
      end

      def tell_ship(v, text) = vehicles.tell_occupants(v, text, controller_too: true)

      def cell_name(v, key)
        room = vehicles.interior_room(v, key)
        room ? "the #{ANSI.strip(room.name).sub(/\AThe /i, '').downcase}" : key == CABIN ? "the cabin" : key.tr("_", " ")
      end

      # "bridge", "the cargo hold" => the compartment's key.
      def find_cell(v, words)
        w = words.to_s.downcase.strip.sub(/\Athe /, "")
        list = cells(v)
        list.find { |k| k == w.tr(" ", "_") } || list.find { |k| cell_name(v, k).delete_prefix("the ") == w } || list.find { |k| cell_name(v, k).delete_prefix("the ").start_with?(w) && !w.empty? }
      end
    end
  end
end
