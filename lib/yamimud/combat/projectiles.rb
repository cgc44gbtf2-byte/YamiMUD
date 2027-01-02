# frozen_string_literal: true

module YamiMUD
  module Combat
    # Projectiles (mixed into Combat::System): independent, scheduled
    # entities that carry immutable launch data (controller, originating
    # combatant, weapon, origin, frozen attack profile and ammunition), so
    # they resolve the same whatever happens to the attacker after launch:
    # changing equipment, moving, disconnecting, losing control or dying.
    #
    # Each room transition is one timeline event that checks the way ahead
    # again (a door shut since launch, a barrier raised, a safe room), the
    # projectile's range and lifetime, and who it may hit there.
    module Projectiles
      def projectiles = @projectiles.values
      def projectiles_in(room) = (@projectiles_by_room[room.id] || {}).values

      # A weapon shoots what it (or its ammunition) says; the action's own
      # projectile is for weapons that say nothing. An action that uses no
      # weapon (a spell) has its own.
      def projectile_def(a)
        own = (a.profile || {})["projectile"]
        own ||= a.data.dig(:ammo, "ammo", "projectile") if a.data[:ammo]
        id = a.defn["uses"] == "ranged" ? own || a.defn["projectile"] : a.defn["projectile"] || own
        @defs.projectile(id) || @defs.projectile(a.defn["projectile"])
      end

      # What it is called: a cannon that says nothing of its projectile still
      # fires a shell, not the action's arrow.
      def projectile_noun(a, pd)
        prof = a.profile || {}
        said = a.defn["uses"] == "ranged" && pd && pd.id == a.defn["projectile"].to_s && prof["projectile"].nil? && a.data.dig(:ammo, "ammo", "projectile").nil? && prof["noun"]
        said || pd&.[]("noun") || prof["item_name"] || "projectile"
      end

      # Projectiles in the air are bounded (policy projectiles: per_actor,
      # max_active). An action that will launch one claims a place when it
      # commits, and is refused before anything is spent if there is none.
      def projectile_capacity_problem(attacker)
        pp = policy("projectiles")
        @launch_slots ||= Hash.new(0).compare_by_identity
        mine = projectiles_of(attacker).size + @launch_slots[attacker]
        total = @projectiles.size + @launch_slots.values.sum
        return nil if mine < pp["per_actor"].to_i && total < pp["max_active"].to_i

        "Too much is in the air already."
      end

      def take_launch_slot(a)
        return if a.data[:launch_slot]

        (@launch_slots ||= Hash.new(0).compare_by_identity)[a.actor] += 1
        a.data[:launch_slot] = true
      end

      def release_launch_slot(a)
        return unless a.data&.delete(:launch_slot)

        n = @launch_slots[a.actor] - 1
        n.positive? ? @launch_slots[a.actor] = n : @launch_slots.delete(a.actor)
      end

      def ranged_launch?(a)
        prof = a.profile || {}
        return false unless prof["range"]

        a.dir || a.targets.empty? || !a.actor.room.equal?(a.target.room) || prof["thrown"] ? true : false
      end

      # Executing: launch only what was committed as a launch (and still is:
      # a target that came close is struck instead, its place given back).
      # Uncommitted (direct) attacks decide now.
      def launches?(a)
        return ranged_launch?(a) unless a.data.key?(:launch)

        a.data[:launch] && ranged_launch?(a)
      end

      # Phase 4: the projectile leaves. Ammunition was consumed when the
      # action was committed (the same step as its costs); a thrown item
      # leaves its thrower's hands now and travels as a real item.
      def launch(a)
        pp = policy("projectiles")
        attacker = a.actor
        # Its place in the air was taken when it was committed (costs and
        # ammunition spent together), so it always flies now.
        release_launch_slot(a)
        pd = projectile_def(a)
        behavior = pd&.[]("behavior") || "instant"
        target = a.target
        dir = a.dir
        max = @engine.environs.shot_rooms(a, max_rooms_of(a.profile || {})) # (farther in space, less far under water)
        max = [max, pp["max_rooms"].to_i].min
        max = 1 if max.zero?
        path = trajectory(attacker.room, dir, max, viewer: controller_of(attacker), arcing: behavior == "arcing")
        room_time = projectile_room_time(pd, a)
        p = {
          id: "p#{@proj_seq += 1}", act: a, behavior: behavior, def: pd&.id, noun: projectile_noun(a, pd),
          controller: a.controller.id, controller_entity: a.controller, combatant: attacker.id, combatant_entity: attacker,
          weapon: (a.profile || {})["item"], origin: attacker.room.id, room: attacker.room.id, dir: dir,
          path: path.map { |s| s.room.id }, exits: path.map(&:exit), steps: path, index: -1,
          target: target, target_room: target&.room&.id, rooms_to_target: a.data[:rooms], room_time: room_time,
          visibility: (pd&.[]("visibility") || 50).to_f, sound: (pd&.[]("sound") || 20).to_f, pierce: (pd&.[]("pierce") || 0).to_i,
          pattern: pd&.[]("pattern"), tracking: pd&.[]("tracking") || {}, turns: (pd&.dig("tracking", "turns") || 0).to_i,
          detectable: pd&.[]("detectable") != false, deflect: pd&.[]("deflect"), blockable: true,
          intercept: pd&.[]("intercept") != false, launched: clock_now,
          expires: clock_now + [(pd&.[]("lifetime") || pp["max_life"]).to_f, pp["max_life"].to_f].min,
          ammo_proto: a.data.dig(:ammo, "proto"), ammo_damage: a.data.dig(:ammo, "ammo", "damage").to_f,
          recover: (a.data.dig(:ammo, "ammo", "recover") || pd&.[]("recover") || 0).to_f,
          breaks: (pd&.[]("break") || 0).to_f, embed: (pd&.[]("embed") || 0).to_f,
          thrown: nil, returns: pd&.[]("returns") || false, ricochets: (pd&.dig("ricochet", "max") || 0).to_i,
          hits: 0, travelled: 0, ended: false, seed: a.rng ? a.rng.rand(2**31) : 0
        }
        if (a.profile || {})["thrown"] && (item = @engine.world.find(a.profile["item"]))
          p[:thrown] = item
          YamiMUD.best_effort("combat: unequip thrown weapon") { gear.unequip(attacker, item, reason: :thrown) } if gear.enabled? && Gear::ItemData.worn?(item)
          item.move_to(attacker.room)
          item.set_flag("no_take") unless item.flag?("no_take")
          item.instance_variable_set(:@in_flight, true)
          @engine.world.mark_dirty(item)
        end
        a.data[:launched] = true
        @projectiles[p[:id]] = p
        index_projectile(p, attacker.room)
        @stats[:projectiles] += 1
        publish(:combat_projectile_launched, projectile: p, act: a)
        launch_messages(a, p)
        if behavior == "instant" || behavior == "continuous" || turn_based?(a.engagement) || path.empty?
          instant!(p)
        else
          schedule_step(p)
        end
        p
      end

      def projectiles_of(actor) = @projectiles.values.select { |p| p[:combatant_entity].equal?(actor) }

      def projectile_room_time(pd, a)
        pt = policy("projectiles")["room_time"].to_f
        return pd["room_time"].to_f if pd&.[]("room_time")
        return pt unless pd&.[]("speed")

        meters = a.data[:meters] && a.data[:rooms].to_i.positive? ? a.data[:meters].to_f / a.data[:rooms].to_i : room_meters_default
        Combat.num(meters / pd["speed"].to_f, 0.0, 30.0)
      end

      def schedule_step(p)
        p[:event] = @timeline.after(p[:room_time], order: 0, key: p[:id], label: "projectile #{p[:id]}") { step(p) }
      end

      # One room further.
      def step(p)
        return if p[:ended]
        return expire(p, :lifetime) if clock_now >= p[:expires]

        p[:index] += 1
        nxt_id = p[:path][p[:index]]
        return expire(p, :range) unless nxt_id

        ex = p[:exits][p[:index]]
        room = @engine.world.room(nxt_id) or return expire(p, :lost)
        if ex && blocks_effect?(ex, p[:behavior] == "arcing")
          return collide_obstacle(p, ex, room)
        end
        if safe_room?(room)
          publish(:combat_projectile_stopped, projectile: p, room: room, reason: :safe)
          return expire(p, :safe, quiet: false)
        end
        move_projectile(p, room)
        p[:travelled] += 1
        publish(:combat_projectile_entered, projectile: p, room: room)
        passing_messages(p, room)
        return if resolve_in_room(p, room)
        return if p[:ended]

        schedule_step(p)
      end

      # An instant (or turn-based) shot resolves along its whole line now.
      def instant!(p)
        p[:room_time] = 0.0
        guard = 0
        until p[:ended] || guard > 60
          guard += 1
          p[:index] += 1
          nxt_id = p[:path][p[:index]]
          if nxt_id.nil?
            # same-room shot (no path) or end of range
            if p[:index].zero? && p[:target] && p[:target].room&.id == p[:origin]
              impact(p, p[:target], @engine.world.room(p[:origin]))
            end
            return expire(p, :range) unless p[:ended]
          end
          ex = p[:exits][p[:index]]
          room = @engine.world.room(nxt_id) or return expire(p, :lost)
          return collide_obstacle(p, ex, room) if ex && blocks_effect?(ex, p[:behavior] == "arcing")
          return expire(p, :safe) if safe_room?(room)

          move_projectile(p, room)
          p[:travelled] += 1
          return if resolve_in_room(p, room)
        end
      end

      # Who the projectile meets in this room, in order: the intended
      # target if it is still here, interceptors, then (rarely) bystanders
      # in the line of fire. Returns true when the projectile stopped.
      def resolve_in_room(p, room)
        target = p[:target]
        if target && target.room.equal?(room) && alive?(target)
          incoming_warning(p, target, room)
          return impact(p, target, room)
        end
        if target && p[:path][p[:index]] == p[:target_room] && !target.room.equal?(room)
          # The target left the spot the shot was aimed at.
          return true if homing!(p, room)

          case @defs.projectile(p[:def])&.[]("on_miss") || "miss"
          when "continue" then nil
          when "strike_other"
            other = bystander(p, room)
            return impact(p, other, room) if other
          when "area"
            area_burst(p, room)
            return expire(p, :burst)
          when "expire", "miss"
            tell_room(room, "#{a_noun(p).capitalize} #{verb_land(p)} where someone stood a moment ago.")
            return expire(p, :missed)
          end
        elsif target && homing!(p, room)
          return true
        end
        if (b = crossfire(p, room))
          return impact(p, b, room)
        end
        if target.nil? && (first = first_in_line(p, room))
          return impact(p, first, room)
        end
        false
      end

      def impact(p, who, room)
        a = p[:act]
        if p[:intercept] && p[:travelled].positive? && @engine.environs.shot_down?(p, who)
          publish(:combat_projectile_intercepted, interceptor: who, target: who, act: a, projectile: p)
          expire(p, :intercepted)
          return true
        end
        via = projectile_via(p, who, room)
        o = strike(a, who, hit: p[:hits], via: via, rooms: p[:travelled])
        p[:hits] += 1
        publish(:combat_projectile_collided, projectile: p, entity: who, outcome: o)
        land_ammo(p, room, o, who)
        if p[:pattern]
          area_burst(p, room)
          return expire(p, :burst, keep_item: true)
        end
        if o && o.final.to_f.positive? && p[:pierce].positive?
          p[:pierce] -= 1
          p[:target] = nil
          return false
        end
        if o && o.contact == "parried" && p[:deflect]
          publish(:combat_projectile_deflected, projectile: p, entity: who)
        end
        expire(p, :impact, keep_item: true)
        true
      end

      # The frozen launch data a strike needs from a projectile.
      def projectile_via(p, who, room)
        sees = policy("awareness")["see"].to_i
        travel = p[:room_time].to_f * [p[:travelled], sees].min
        { id: p[:id], kind: :projectile, behavior: p[:behavior], visibility: p[:visibility], sound: p[:sound],
          detectable: p[:detectable], deflect: p[:deflect], window: travel + 0.2, origin: p[:origin],
          controller: p[:controller], combatant: p[:combatant], weapon: p[:weapon], ammo_damage: p[:ammo_damage],
          controller_entity: p[:controller_entity], room: room.id }
      end

      # Homing: follow a target that moved, within the projectile's
      # tracking range, time and turns (never across the world).
      def homing!(p, room)
        return false unless p[:behavior] == "homing" && p[:target] && alive?(p[:target])

        tr = p[:tracking]
        return false if p[:turns] <= 0
        return false if tr["seconds"] && clock_now - p[:launched] > tr["seconds"].to_f

        max = [(tr["rooms"] || 2).to_i, policy("projectiles")["max_rooms"].to_i - p[:travelled]].min
        return false if max <= 0

        room.exits.each_key do |dir|
          steps = trajectory(room, dir, max)
          i = steps.index { |s| s.room.equal?(p[:target].room) }
          next unless i && steps[0..i].all?(&:effect)

          p[:turns] -= 1
          p[:path] = p[:path][0..p[:index]] + steps[0..i].map { |s| s.room.id }
          p[:exits] = p[:exits][0..p[:index]] + steps[0..i].map(&:exit)
          p[:target_room] = p[:target].room.id
          publish(:combat_projectile_retargeted, projectile: p)
          schedule_step(p) unless p[:room_time].zero?
          return p[:room_time].zero? ? false : true
        end
        false
      end

      # Someone standing in the line of fire may be hit instead (a small
      # chance per room, never the attacker's side when friendly fire is
      # off). Interceptors guarding the target try on purpose.
      def crossfire(p, room)
        chance = policy("projectiles")["crossfire"].to_f
        return nil unless chance.positive?

        rng = Random.new(p[:seed] + p[:index])
        room.contents.find do |c|
          Combatant.valid?(c) && !c.equal?(p[:combatant_entity]) && alive?(c) &&
            (policy("friendly_fire") || !ally?(p[:combatant_entity], c)) && rng.rand < chance
        end
      end

      def bystander(p, room)
        room.contents.find { |c| Combatant.valid?(c) && !c.equal?(p[:combatant_entity]) && alive?(c) && hostile?(p[:combatant_entity], c) }
      end

      # An untargeted shot ("fire north") hits the first fighter in its way
      # that is hostile to the shooter (or anyone, with friendly fire).
      def first_in_line(p, room)
        room.contents.select { |c| Combatant.valid?(c) && !c.equal?(p[:combatant_entity]) && alive?(c) }
            .find { |c| hostile?(p[:combatant_entity], c) || (policy("friendly_fire") && !ally?(p[:combatant_entity], c)) || !Combatant.player?(c) && restriction(p[:controller_entity], c).nil? }
      end

      def collide_obstacle(p, ex, room)
        from = @engine.world.room(p[:path][p[:index] - 1]) if p[:index].positive?
        from ||= @engine.world.room(p[:origin])
        if p[:ricochets].positive? && (rule = @defs.projectile(p[:def])&.[]("ricochet")) && Random.new(p[:seed] + 7).rand < rule["chance"].to_f
          p[:ricochets] -= 1
          back = Directions.reverse(ex.direction)
          rest = policy("projectiles")["max_rooms"].to_i - p[:travelled]
          if back && rest.positive?
            steps = trajectory(from, back, rest)
            p[:path] = p[:path][0...p[:index]] + steps.map { |s| s.room.id }
            p[:exits] = p[:exits][0...p[:index]] + steps.map(&:exit)
            p[:index] -= 1
            tell_room(from, "#{a_noun(p).capitalize} ricochets off the #{ex.name}!")
            publish(:combat_projectile_deflected, projectile: p, obstacle: ex.direction)
            p[:room_time].zero? ? nil : schedule_step(p)
            return true
          end
        end
        tell_room(from, "#{a_noun(p).capitalize} strikes the #{ex.closed? ? ex.name : 'barrier'} #{ex.direction == 'up' || ex.direction == 'down' ? ex.direction : "to the #{ex.direction}"}.")
        damage_obstacle(p, from, ex)
        publish(:combat_projectile_collided, projectile: p, obstacle: ex.direction, room: from)
        expire(p, :obstacle, at: from)
        true
      end

      # Doors with durability take damage (the world's own operation);
      # protected structures (exits without durability) take none.
      def damage_obstacle(p, room, ex)
        return unless ex.destructible? && !safe_room?(room)

        amount = Array((p[:act].profile || {})["components"]).sum { |c| Array(c["base"]).max.to_f } / 2.0
        @engine.world.damage_exit(room, ex, amount.round) if amount.positive?
      rescue ValidationError => e
        Log.debug("combat obstacle: #{e.message}")
      end

      # The projectile is done: it lands (recoverable ammunition, a thrown
      # item), returns, or is gone.
      def expire(p, reason, keep_item: false, at: nil, quiet: true)
        return true if p[:ended]

        p[:ended] = true
        p[:event]&.cancel!
        room = at || @engine.world.room(p[:room])
        unindex_projectile(p)
        @projectiles.delete(p[:id])
        if p[:returns] && reason != :lifetime
          return_projectile(p, room)
        elsif p[:thrown]
          land_item(p[:thrown], room)
        elsif !keep_item && reason != :impact
          land_ammo(p, room, nil, nil)
        end
        publish(:combat_projectile_expired, projectile: p, reason: reason)
        tell_room(room, "#{a_noun(p).capitalize} falls to the ground.") if !quiet && room
        true
      end

      def land_item(item, room)
        item.instance_variable_set(:@in_flight, false)
        item.clear_flag("no_take")
        item.move_to(room) if room && !item.location.equal?(room)
        @engine.world.mark_dirty(item)
      end

      # Ammunition that can be recovered is made again (once) where the
      # shot ended: lying in the room, or stuck in the one it hit. Its unit
      # was consumed at launch, so nothing is ever duplicated.
      def land_ammo(p, room, outcome, who)
        return if p[:ammo_landed] || p[:thrown] || p[:ammo_proto].nil? || room.nil?

        p[:ammo_landed] = true
        rng = Random.new(p[:seed] + 13)
        return if rng.rand < p[:breaks]

        hit = outcome && outcome.final.to_f.positive?
        where = if hit && who && rng.rand < p[:embed] then who
                elsif rng.rand < p[:recover] then room
                end
        return unless where && @engine.world.prototype(p[:ammo_proto])

        item = @engine.world.spawn(p[:ammo_proto], into: where, spawned_by: "recovered:#{p[:id]}")
        @stats[:ammo_recovered] += 1
        publish(:combat_ammo_recovered, projectile: p, item: item, embedded: where.equal?(who))
      rescue ValidationError => e
        Log.debug("combat ammo recovery: #{e.message}")
      end

      # Returning projectiles (a boomerang, a recalled blade) fly back; a
      # thrown item returns to its thrower's hand if the thrower is still
      # where it was thrown from, otherwise it lands there.
      def return_projectile(p, room)
        origin = @engine.world.room(p[:origin])
        delay = p[:room_time].to_f * p[:travelled]
        @timeline.after(delay, order: 0, key: p[:id], label: "return #{p[:id]}") do
          thrower = p[:combatant_entity]
          if p[:thrown]
            if thrower.world && thrower.room.equal?(origin) && alive?(thrower)
              land_item(p[:thrown], origin)
              p[:thrown].move_to(thrower)
              tell(thrower, "#{p[:thrown].name} returns to your hand.")
            else
              land_item(p[:thrown], origin || room)
            end
          end
          publish(:combat_projectile_returned, projectile: p)
        end
      end

      def move_projectile(p, room)
        unindex_projectile(p)
        p[:room] = room.id
        index_projectile(p, room)
        p[:thrown]&.move_to(room)
      end

      def index_projectile(p, room) = (@projectiles_by_room[room.id] ||= {})[p[:id]] = p

      def unindex_projectile(p)
        h = @projectiles_by_room[p[:room]] or return
        h.delete(p[:id])
        @projectiles_by_room.delete(p[:room]) if h.empty?
      end

      # -- what people notice -------------------------------------------------------------

      def a_noun(p) = p[:noun].start_with?("a ", "an ", "the ") ? p[:noun] : "#{%w[a e i o u].include?(p[:noun][0]) ? 'an' : 'a'} #{p[:noun]}"
      def the_noun(p) = p[:noun].sub(/\A(a|an) /, "the ").then { |s| s.start_with?("the ") ? s : "the #{s}" }
      def verb_land(_p) = "lands"

      def launch_messages(a, p)
        attacker = a.actor
        where = p[:dir] ? (%w[up down].include?(p[:dir]) ? p[:dir] : "toward the #{p[:dir]}") : "at #{a.target&.name}"
        tell(attacker, "You release #{a_noun(p)} #{where}.")
        tell_room(attacker.room, "#{attacker.pn} releases #{a_noun(p)} #{where}.", except: listeners(attacker))
      end

      # Observers in rooms the projectile passes through notice it only if
      # they can (perception against its visibility, or hearing it).
      def passing_messages(p, room)
        return if room.contents.none?(Character)

        from = Directions.arrival_phrase(p[:exits][p[:index]]&.direction) || "from somewhere"
        room.contents.each do |c|
          next unless c.is_a?(Character) && !c.equal?(p[:target])

          if perceives_projectile?(c, p, room)
            c.send_text("#{a_noun(p).capitalize} whistles through the room #{from}.")
          elsif p[:sound] >= 30
            c.send_text("You hear something whistle past.")
          end
        end
      end

      def incoming_warning(p, target, room)
        return unless p[:travelled].positive? && Combatant.speaks?(target)

        from = Directions.arrival_phrase(p[:exits][p[:index]]&.direction) || "from somewhere"
        tell(target, "{red}#{a_noun(p).capitalize} approaches #{from}!{x}") if perceives_projectile?(target, p, room)
        fighter(target).incoming << p[:id]
        fighter(target).incoming.shift while fighter(target).incoming.size > 8
        mark_protocol(target)
      end

      def perceives_projectile?(who, p, room)
        return false unless p[:detectable]

        per = stat(who, "perception")
        vis = p[:visibility] * (1.0 - env_penalty(room))
        Formulas.ratio(per, (100.0 - vis) / 100.0 * ref * 2, ref) > 0.45
      end
    end
  end
end
