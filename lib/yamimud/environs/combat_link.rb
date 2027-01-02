# frozen_string_literal: true

module YamiMUD
  module Environs
    # Fighting under water, in the air, weightless (mixed into System). There is
    # no second way to fight: Combat's own actions, timing, ranges and formulas
    # ask here last, after the packs' hooks, what the surroundings make of a
    # weapon. The rules are combat_environment definitions; an item that is
    # made for a medium says so ("environment": {"weapon": {"works": ["underwater"]}}).
    module CombatLink
      def fights_differ? = active? && on?("combat") && (!@defs.combat.empty? || !@defs.all("gravity_profile").empty?)

      # accuracy (0..1), damage (a list of components), timing ({prep, exec, recovery})
      def combat_formula(stage, value, ctx)
        case stage
        when :accuracy
          return value if (r = hinder(ctx.combatant, ctx.profile, ctx.target)).nil?

          (value + r[:accuracy]) * r[:hit]
        when :damage
          r = hinder(ctx.combatant, ctx.profile, ctx.target)
          return value if r.nil? || r[:factor] == 1.0

          value.each { |c| c["raw"] = c["raw"].to_f * r[:factor] if c.is_a?(Hash) }
        when :timing
          r = hinder(ctx.actor, ctx.profile, nil)
          return value if r.nil? || r[:time] == 1.0

          value.to_h { |k, v| [k, %i[prep exec recovery].include?(k) ? v.to_f * r[:time] : v] }
        else value
        end
      end

      # Refuses an attack with a weapon that does nothing here.
      def check_weapon!(act)
        return unless fights_differ?

        r = hinder(act.actor, act.profile, nil)
        raise ValidationError, r[:forbid] if r && r[:forbid]
      end

      # Rooms a shot reaches here.
      def shot_rooms(act, rooms)
        return rooms unless fights_differ?

        r = hinder(act.actor, act.profile, nil)
        r.nil? || r[:range] == 1.0 ? rooms : (rooms * r[:range]).ceil
      end

      # -- turrets that do not turn all the way ------------------------------------------------------------------

      BEARINGS = %w[north northeast east southeast south southwest west northwest].freeze
      ARCS = %w[fore starboard aft port up down].freeze

      # Where a vessel's bow points: the way it last went, or was turned to.
      def heading(v) = ship(v)["hd"]

      # The sides a direction lies on, seen from a bow that points to `head`.
      def sides(head, dir)
        return [dir] if %w[up down].include?(dir)

        a = BEARINGS.index(head) or return ARCS
        b = BEARINGS.index(dir) or return ARCS
        [%w[fore], %w[fore starboard], %w[starboard], %w[aft starboard], %w[aft], %w[aft port], %w[port], %w[fore port]][(b - a) % 8]
      end

      # A weapon with firing arcs ("environment": {"arc": ["fore", "port"]})
      # cannot be aimed at the other sides. One without them turns all around.
      def check_arc!(act, dir)
        v = act.actor
        return unless active? && vehicles.controllable?(v) && (head = heading(v))

        item = act.profile && act.profile["item"] && world.find(act.profile["item"]) or return
        arcs = Array(item_data(item)&.[]("arc"))
        return if arcs.empty? || arcs.intersect?(sides(head, dir.to_s))

        raise ValidationError, "#{item.name.sub(/\A./, &:upcase)} cannot be aimed #{dir}: #{v.name} heads #{head}. Turn it first ('heading <direction>')."
      end

      # Turns the bow without going anywhere. Takes a moment.
      def turn(v, dir, by: nil)
        h = hull_of(v) or raise ValidationError, "#{v.name} cannot turn like that."
        raise ValidationError, "It can point #{BEARINGS.join(', ')}." unless BEARINGS.include?(dir)
        raise ValidationError, "#{v.name} is on the move." if vehicles.moving?(v)
        if (why = vehicles.restriction(v, "steer") || hold_problem(v)&.sub(/\Ait lies at anchor\z/, "").then { |w| w.to_s.empty? ? nil : w })
          raise ValidationError, "#{v.name} cannot turn: #{why}."
        end
        raise ValidationError, "#{v.name} heads #{dir} already." if heading(v) == dir

        wait = (h["turning"] || 2).to_f
        @turning ||= {}.compare_by_identity
        @turning.delete(v)&.cancel!
        @turning[v] = @engine.scheduler.after(wait, owner: v, name: "turn of #{v.id}") do
          @turning.delete(v)
          next unless v.world

          change_ship(v) { |s| s["hd"] = dir }
          tell_ship(v, "#{v.name.sub(/\A./, &:upcase)} heads #{dir} now.")
          publish(:vessel_turned, vehicle: v, heading: dir, by: by)
          vehicles.mark(v)
        end
        wait
      end

      # -- point defense and sensors -------------------------------------------------------------------------------

      # A working point-defense part shoots down what flies at the vehicle:
      # its share ("environment": {"point_defense": 0.6}), less by damage and
      # missing power, once every two seconds.
      def shot_down?(shot, target)
        return false unless active? && vehicles.enabled? && vehicles.controllable?(target) && vehicles.powered?(target)

        now = clock
        last = (@defended ||= {}.compare_by_identity)
        part = vehicles.components(target).find { |i, _, _, f| f.positive? && item_data(i)&.[]("point_defense") && (now - (last[i] || -10)) >= 2 } or return false
        last.clear if last.size > 5_000
        last[part[0]] = now
        chance = item_data(part[0])["point_defense"].to_f * part[3]
        chance *= vehicles.channel_factor(target, "weapons").clamp(0.0, 1.0) unless vehicles.channels(target).empty?
        return false unless Random.new(shot[:seed].to_i + 11).rand < chance

        tell_ship(target, "{bgreen}#{part[0].name.sub(/\A./, &:upcase)} destroys the #{shot[:noun]}!{x}")
        target.room&.broadcast("The #{shot[:noun]} is shot down in front of #{target.name}.")
        true
      end

      # How well a sensor works between two places (1: as anywhere else).
      # Sonar needs water, radar does not reach into it, and cloud, silt and
      # nebulae hide what is in them from everything that looks.
      def sensing(sensor, from, to)
        return 1.0 unless active? && from && to

        a = at(from)
        b = at(to)
        case sensor["medium"]
        when "water" then return 0.0 unless a.water? && b.water?
        when "air", "ground" then return 0.0 if a.medium == "underwater" || b.medium == "underwater"
        when "space" then return 0.0 unless a.medium == "space" && b.medium == "space"
        end
        return 1.0 if sensor["medium"] == "water" || sensor["through_walls"]

        clear = (world.env(to)["visibility"] || world.terrain_of(to).visibility || 100).to_f / 100.0
        clear *= 1.0 - (b["turbidity"].to_f / 200.0)
        clear >= 1.0 ? 1.0 : 0.3 + (0.7 * clear.clamp(0.0, 1.0))
      end

      # What the surroundings make of this combatant's weapon, or nil. A shot
      # that goes into another medium is hindered by the worse of the two.
      def hinder(e, profile, target)
        return nil unless fights_differ? && e.respond_to?(:room) && e.room

        here = place_of(e) or return nil
        there = target.respond_to?(:room) && target&.room && !target.room.equal?(e.room) ? place_of(target) : nil
        out = nil
        [here, there].compact.uniq(&:medium).each do |place|
          @defs.combat.each do |d|
            next if d["media"] && !d["media"].include?(place.medium)
            next if d["types"] && !d["types"].include?(place.type)
            next if d["gravity"] && outside?(d["gravity"], place.num("gravity"))

            rule = works_here?(profile, place) ? nil : weapon_rule(d, e, profile)
            next if used_to?(e, place) && rule.nil?

            out = join(out, rule ? d.data.merge("damage" => rule["factor"], "rule" => rule) : d.data)
          end
        end
        heavy(e, profile, here, out)
      end

      def join(out, h)
        r = h["rule"] || {}
        o = out || { accuracy: 0.0, hit: 1.0, factor: 1.0, range: 1.0, time: 1.0, forbid: nil }
        o[:accuracy] += (r["accuracy"] || h["accuracy"]).to_f
        o[:factor] *= (h["damage"] || 1.0).to_f
        o[:range] *= (r["range"] || h["range"] || 1.0).to_f
        o[:time] *= (r["time"] || h["time"] || 1.0).to_f
        o[:forbid] ||= r["message"] || "That does not work here." if r["forbid"]
        o
      end

      # Gravity: blows and recoil without weight behind them.
      def heavy(e, profile, place, out)
        g = on?("gravity") && place.num("gravity") != 1.0 && gravity_of(place)
        return out unless g && !vehicles.controllable?(e)

        steady = outfit(e).gravity || (held_up?(e, place) && place.medium == "space") || works_here?(profile, place)
        shot = profile && profile["range"]
        o = out || { accuracy: 0.0, hit: 1.0, factor: 1.0, range: 1.0, time: 1.0, forbid: nil }
        if shot
          o[:hit] *= steady ? 1.0 : (g["recoil"] || 1.0).to_f
          o[:range] *= (g["range"] || 1.0).to_f
        else
          o[:factor] *= steady ? [g["melee"].to_f, 0.9].max : g["melee"].to_f if g["melee"]
        end
        o
      end

      # At home there: a fish under water, a pilot's ship in space.
      def used_to?(e, place)
        return true if vehicles.controllable?(e) && !vehicles.biological?(e)

        place.medium == "underwater" && outfit(e).breathes.include?("water")
      end

      def works_here?(profile, place)
        item = profile && profile["item"] && world.find(profile["item"]) or return false
        Array(item_data(item)&.dig("weapon", "works")).include?(place.medium)
      end

      def weapon_rule(d, _e, profile)
        return nil unless profile

        item = profile["item"] && world.find(profile["item"])
        view = item && @engine.gear.enabled? ? @engine.gear.view(item) : nil
        Array(d["weapons"]).find do |r|
          hit = true
          hit &&= Array(r["classes"]).include?(view&.weapon&.[]("class").to_s) if r["classes"]
          hit &&= Array(r["categories"]).intersect?(Array(view&.categories).map(&:to_s)) if r["categories"]
          hit &&= Array(r["tags"]).intersect?(Array(view&.tags).map(&:to_s)) if r["tags"]
          hit &&= Array(r["damage"]).intersect?(Array(profile["types"]).map(&:to_s) + Array(profile["damage"].is_a?(Array) ? profile["damage"].grep(Hash).map { |c| c["type"] } : [])) if r["damage"]
          hit &&= Array(r["projectiles"]).include?(profile["projectile"].to_s) if r["projectiles"]
          hit
        end
      end
    end
  end
end
