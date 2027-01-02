# frozen_string_literal: true

module YamiMUD
  module Environs
    # Getting about (mixed into System): walking, swimming, diving, climbing,
    # flying, burrowing, floating weightless ... Each is a
    # movement_capability; an environment_type or a gravity_profile names the
    # ones of which one is needed there (`needs`), a terrain asks for them by
    # its own `requires`, as before.
    #
    # The movement of a character stays World::Movement's: the same exits,
    # conditions, costs and vetoes. This adds whether one can be there at all
    # (World#passage), and what the way of moving makes of its cost and time.
    module Capabilities
      # Whether these rules are for `e`: players and their companions; every
      # NPC only if the game says so. (An NPC of a shipped area stands where
      # its builder put it.)
      def subject?(e)
        return true if e.is_a?(Character)
        return false unless e.is_a?(Mobile)

        case config("npcs", "companions").to_s
        when "all" then true
        when "none" then false
        else @engine.companions.companion?(e) || born(e)&.[]("exposed") == true
        end
      end

      def owned?(e, cap, room = e.room) = cap["everyone"] == true || e.flag?(cap.id) || outfit(e).grants.key?(cap.id) || lent?(room, cap)

      # What the place itself offers: handholds (a room flag that the policy
      # `room_grants` knows), a rope or a moving walkway (its own "grants").
      def lent?(room, cap)
        return false unless room
        return true if policy("room_grants").any? { |flag, list| Array(list).include?(cap.id) && room.flag?(flag) }

        h = room["environs"]
        h.is_a?(Hash) && Array(h["grants"]).include?(cap.id)
      end

      # A place as `e` feels it: with a gravity of their own (a belt, a spell).
      def felt(e, place)
        g = place && on?("gravity") && outfit(e).gravity
        g ? place.with(env: place.env.merge("gravity" => g)) : place
      end

      def trained?(e, cap) = cap["requires"].nil? || Gear::Conditions.met?(@engine, e, cap["requires"])

      def skill_of(e, cap)
        sid = cap["skill"] or return 0.0
        return e.skills[sid].to_f if e.is_a?(Preview::Figure)

        rpg = @engine.rpg
        return 0.0 unless rpg.respond_to?(:skills?) && rpg.skills? && rpg.defs.skills.key?(sid)

        rpg.skill_value(e, sid).to_f
      end

      # How deep and how high `e` can go with it (nil: no limit).
      def depth_limit(e, cap) = limit(e, cap, "max_depth", "depth_skill", "depth")
      def altitude_limit(e, cap) = limit(e, cap, "max_altitude", "altitude_skill", "altitude")

      def limit(e, cap, key, per_skill, untrained)
        base = cap[key] or return nil
        base = base.to_f + (skill_of(e, cap) * cap[per_skill].to_f)
        share = !trained?(e, cap) && cap["untrained"]&.[](untrained)
        base *= share.to_f if share
        base += outfit(e).protects["pressure"] / policy("pressure_per_meter").to_f if key == "max_depth" && policy("pressure_per_meter").to_f.positive?
        base
      end

      # nil, or why `e` cannot use it in `place`.
      def problem(e, cap, place)
        return "it does not work here" if (s = cap["system"]) && !on?(s)
        return "it does not work here" if cap["media"] && !cap["media"].include?(place.medium)
        return "it does not work here" if cap["types"] && !cap["types"].include?(place.type)
        return "it does not work on this ground" if cap["terrains"] && !cap["terrains"].include?(world.terrain_of(place.room).id)
        unless trained?(e, cap) || cap["untrained"]
          return "you need #{Gear::Conditions.describe(cap['requires'])}"
        end
        if place.medium == "underwater" && (d = depth_limit(e, cap)) && place.num("water_depth") > d
          return "it is #{meters(place['water_depth'])} deep, and you can go down to #{meters(d)}"
        end
        if (a = altitude_limit(e, cap)) && place.altitude > a
          return "it is #{meters(place.altitude)} high, and you can go up to #{meters(a)}"
        end
        return "the pressure is too great" if outside?(cap["pressure"], place.num("pressure")) && on?("pressure")
        return "the gravity is wrong for it" if outside?(cap["gravity"], place.num("gravity")) && on?("gravity")
        return "you carry too much" if cap["load"] && load_share(e) > cap["load"].to_f

        nil
      end

      def outside?(range, v) = !range.nil? && ((range[0] && v < range[0]) || (range[1] && v > range[1]) ? true : false)

      def meters(n)
        n = n.to_f
        return "#{(n / 1000).round(1).then { |k| k == k.round ? k.to_i : k }} km" if n >= 10_000

        "#{n == n.round ? n.to_i : n.round(1)} m"
      end

      # What they carry, against what they can (0..).
      def load_share(e)
        return 0.0 unless @engine.gear.enabled? && e.respond_to?(:gear_state)

        x = @engine.gear.encumbrance(e)
        x["capacity"].to_f.positive? ? x["weight"].to_f * weight_factor(e) / x["capacity"].to_f : 0.0
      end

      # Ways of moving `e` has at all.
      def capabilities_of(e, room = e.room) = @defs.capabilities.select { |c| owned?(e, c, room) && (c["system"].nil? || on?(c["system"])) }

      def usable(e, place) = capabilities_of(e, place.room).select { |c| problem(e, c, place).nil? }

      # The way they move there: the one they chose (`gait`), else the quickest.
      # Remembered with their outfit (a moment, or until it changes) for places
      # that are alike, so that a search through a sea asks a few times and not
      # ten thousand times.
      def way(e, place, among: nil)
        return best_way(e, place, among) if place.cell || lends?(place.room)

        memo = outfit(e).ways
        key = [place.type, place.medium, place["water_depth"], place["elevation"], place["pressure"], place["gravity"], among]
        memo.fetch(key) { memo.size > 500 ? best_way(e, place, among) : memo[key] = best_way(e, place, among) }
      end

      # Does a place itself offer ways of moving?
      def lends?(room)
        room["environs"].is_a?(Hash) || policy("room_grants").any? { |flag, _| room.flag?(flag) }
      end

      # Ordinary ground, where walking is all that is asked for: nothing of
      # this module has anything to say about it. (kept per room, as `still` is)
      def plain_ground?(room)
        forget_everything! if @geo != world.geo_version
        @ground.fetch(room.id) do
          s = ordinary?(room) ? plain(room) : still(room)
          @ground[room.id] = s.medium == "ground" && s["gravity"].to_f == 1.0 && needs_of(s).empty? && world.terrain_of(room).requires.empty? && !room.flag?("vehicle_interior")
        end
      end

      def best_way(e, place, among)
        list = usable(e, place)
        list = list.select { |c| among.include?(c.id) } if among
        return nil if list.empty?

        chosen = mine(e)["gait"]
        list.find { |c| c.id == chosen } || list.reject { |c| c["gait"] }.max_by { |c| pace_of(e, c) } || list.max_by { |c| pace_of(e, c) }
      end

      # Speed factor (1 = walking).
      def pace_of(e, cap)
        f = (cap["speed"] || 1.0).to_f * (1.0 + (skill_of(e, cap) * cap["skill_speed"].to_f))
        f *= (cap["untrained"]["speed"] || 1.0).to_f unless trained?(e, cap)
        f *= outfit(e).swim if Array(cap["media"]).intersect?(%w[water underwater])
        [f, 0.05].max
      end

      # The capabilities of which one is needed to be in a place.
      def needs_of(place)
        t = @defs.type(place.type)
        list = t && Array(t["needs"])
        return list if list && !list.empty? && (t["system"].nil? || on?(t["system"]))

        g = on?("gravity") && gravity_of(place)
        g && place.vehicle.nil? ? Array(g["needs"]) : []
      end

      # -- World::Movement asks -------------------------------------------------------------------------

      # Raises ValidationError with the reason when `e` cannot go there.
      def check!(e, _room, _exit, dest)
        return unless active? && subject?(e) && !(plain_ground?(dest) && outfit(e).gravity.nil?)

        place = felt(e, at(dest))
        needs = needs_of(place)
        return if needs.empty? || way(e, place, among: needs)

        raise ValidationError, refusal(e, place, needs)
      end

      # Why, in words: the limit of a way they have, else what the place asks for.
      def refusal(e, place, needs)
        why = needs.filter_map { |id| (c = @defs.capability(id)) && owned?(e, c, place.room) ? problem(e, c, place) : nil }.reject { |w| w.start_with?("it does not") }.first
        t = @defs.type(place.type)
        text = (t && t["refuse"]) || gravity_of(place)&.[]("refuse") || "You cannot get about there."
        why ? "#{text.sub(/[.!]?\z/, '')}: #{why}." : text
      end

      # Does a capability of theirs meet a terrain's `requires`? (nil: nothing
      # here says so; the terrain's own rule decides)
      def satisfies?(e, requirement, dest)
        return nil unless active? && subject?(e)

        list = @defs.satisfying(requirement)
        return nil if list.empty?

        place = felt(e, at(dest))
        list.any? { |c| owned?(e, c, dest) && problem(e, c, place).nil? } || nil
      end

      # The movement cost and seconds of a step, by how it is made.
      def figures(e, room, exit, dest, cost, seconds)
        return [cost, seconds] unless active? && subject?(e)
        return [cost, seconds] if plain_ground?(dest) && mine(e)["gait"].nil? && outfit(e).gravity.nil?

        place = felt(e, at(dest))
        if (cap = way_taken(e, place, dest))
          pace = pace_of(e, cap)
          seconds = [((seconds + 1.0) / pace) - 1.0, 0.0].max unless pace == 1.0
          extra = (cap["cost"] || {})[policy("stamina")].to_f
          extra *= (cap["untrained"]["cost"] || 1.0).to_f unless trained?(e, cap)
          cost += extra
        end
        cost, seconds = against_the_flow(place, exit, cost, seconds)
        if on?("gravity") && place.num("gravity") != 1.0 && !place.water?
          g = gravity_of(place)
          cost *= (g ? g["cost"] || 1.0 : 1.0 + ((place.num("gravity") - 1.0) * policy("gravity_cost").to_f)).to_f.clamp(0.0, 20.0)
          seconds *= (g && g["time"] || 1.0).to_f
        end
        [cost.round(2), seconds.clamp(0.0, World::Movement::MAX_TRAVEL_SECONDS)]
      end

      # The way of moving a step is made with, when it is more than walking: what
      # the place or its terrain asks for, or the gait someone chose.
      def way_taken(e, place, dest)
        needs = needs_of(place)
        return way(e, place, among: needs) unless needs.empty?

        asked = world.terrain_of(dest).requires.flat_map { |r| @defs.satisfying(r).map(&:id) }
        return way(e, place, among: asked) unless asked.empty?

        c = (id = mine(e)["gait"]) && @defs.capability(id)
        c && owned?(e, c) && problem(e, c, place).nil? ? c : nil
      end

      # A current carries along, or has to be fought.
      def against_the_flow(place, exit, cost, seconds)
        dir, strength = current(place)
        return [cost, seconds] unless dir && strength.positive? && on?("aquatic")

        if exit.direction == dir then [cost * 0.7, seconds * 0.7]
        elsif Directions.reverse(dir) == exit.direction then [cost + strength, seconds + (strength * 0.3)]
        else [cost + (strength * 0.3), seconds]
        end
      end

      # Resources other than stamina that a way of moving takes (:after_move).
      def pay_way(e, dest)
        return if plain_ground?(dest) && mine(e)["gait"].nil?

        place = felt(e, at(dest))
        cap = way_taken(e, place, dest) or return
        publish(:environment_way, entity: e, capability: cap.id, medium: place.medium, room: dest)
        other = (cap["cost"] || {}).except(policy("stamina"))
        return if other.empty? || !@engine.rpg.block(e)

        other.each { |res, n| @engine.rpg.consume(e, res, n, partial: true, reason: :movement) if @engine.rpg.block(e).has_resource?(res) }
      end

      # -- choosing ------------------------------------------------------------------------------------

      def gaits(e) = capabilities_of(e).select { |c| c["gait"] }

      def set_gait(e, id)
        if id.nil?
          change_mine(e) { |h| h.delete("gait") }
          outfit_changed(e)
          return nil
        end
        c = Content::Names.pick(@defs.all("movement_capability"), id, what: "way of moving") if @defs.capability(id).nil?
        c ||= @defs.capability(id)
        raise ValidationError, "There is no such way of moving." unless c
        raise ValidationError, "You cannot #{c['verb'] || c.name.downcase}." unless owned?(e, c)

        change_mine(e) { |h| h["gait"] = c.id }
        outfit_changed(e)
        c
      end
    end
  end
end
