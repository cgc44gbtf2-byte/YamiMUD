# frozen_string_literal: true

module YamiMUD
  module Warfare
    # NPC forces (mixed into Warfare::System): factions fight without
    # players directing them.
    #
    #   garrisons      an objective's `garrison` ({proto, count,
    #                  respawn_seconds, supply, amount}) is kept up for its
    #                  holder while a war is fought (reinforcements cost
    #                  supplies where logistics are on)
    #   patrols        an objective's `patrol` (rooms) is walked by one of
    #                  its garrison, a step per tick
    #   assaults       an NPC faction on the attacking side sends units
    #                  from its headquarters to enemy objectives (they count
    #                  as presence there, so they can take them)
    #   retreat        a unit below war_policy npc.retreat_below percent
    #                  health falls back towards where it came from
    #   targeting      units attack enemies of their side who come into
    #                  their room (and those they walk in on), through the
    #                  combat system (no combat of its own)
    #
    # Bounded: war_policy npc caps units overall (max_units), per objective
    # (max_per_objective), patrols (max_patrols) and moves per tick
    # (max_moves_per_tick); paths are short searches through exits, cached.
    # A pack's war_tactic may choose a unit's next room.
    module Forces
      def npc_cfg(key) = policy("npc")[key.to_s]
      def npc_on? = npc_cfg("enabled") != false

      def units = @state["units"]
      def unit_entities = units.keys.filter_map { |id| world&.find(id) }

      def units_of_objective(oid)
        units.filter_map { |id, u| u["objective"] == oid.to_s && u["role"] != "retreating" ? world&.find(id) : nil }
      end

      def forces_tick!(_dt)
        return unless npc_on? && world

        prune_units!
        moves = npc_cfg("max_moves_per_tick").to_i
        live_wars.select { |w| fighting?(w) }.each do |w|
          objectives_in(w).each do |d|
            guarded("warfare garrison #{d.id}") { keep_garrison!(w, d) }
            guarded("warfare strategic #{d.id}") { keep_strategic_npc!(w, d) } if d["npc"]
          end
          guarded("warfare assaults #{w['id']}") { plan_assaults!(w) }
        end
        units.each do |id, u|
          break if moves <= 0

          e = world.find(id) or next
          next if YamiMUD.best_effort("warfare: engaged") { @engine.combat.enabled? && @engine.combat.engaged?(e) }

          moves -= 1 if guarded("warfare unit #{id}") { step_unit!(e, u) }
        end
      end

      def prune_units!
        units.delete_if { |id, _| world.find(id).nil? }
      end

      def keep_garrison!(w, d)
        g = d["garrison"] or return
        st = objective_state(d.id)
        fid = st["owner"] or return
        f = faction(fid) or return
        return if st["state"] == "protected"

        room = objective_room(d) or return
        have = units_of_objective(d.id).count { |e| combatant_alive?(e) }
        want = [g["count"].to_i, npc_cfg("max_per_objective").to_i].min
        return if have >= want || units.size >= npc_cfg("max_units").to_i

        last = st["respawn_t"].to_f
        return if last.positive? && now - last < g["respawn_seconds"].to_f

        if logistics_on? && g["supply"]
          spend_supplies!(fid, { g["supply"].to_s => (g["amount"] || 1).to_f }, "reinforcement")
        elsif logistics_on? && !(cost = logistics("reinforce_cost")).to_h.empty?
          spend_supplies!(fid, cost, "reinforcement")
        end
        e = world.spawn(g["proto"].to_s, into: room)
        units[e.id] = { "faction" => fid, "objective" => d.id, "war" => w["id"], "role" => "garrison", "home" => room.id }
        st["respawn_t"] = now.round
        patrols = units.count { |_, u| u["role"] == "patrol" }
        if Array(d["patrol"]).size > 1 && patrols < npc_cfg("max_patrols").to_i && units_of_objective(d.id).none? { |x| units[x.id]["role"] == "patrol" }
          units[e.id].merge!("role" => "patrol", "route" => Array(d["patrol"]).map(&:to_s), "step" => 0)
        end
        state_dirty!
        publish(:war_npc_spawned, war: w["id"], faction: fid, objective: d.id, npc: e, role: units[e.id]["role"])
        e
      rescue ValidationError => e
        st["respawn_t"] = now.round # (no supplies: try again later, not every tick)
        Log.debug("warfare: no reinforcement for #{d.id}: #{e.message}")
        nil
      end

      # An objective's strategic NPC: the one standing in its room is adopted
      # (its id remembered); with none there, its holder fields one (at most
      # once per garrison respawn interval, 5 minutes without one).
      def keep_strategic_npc!(_w, d)
        st = objective_state(d.id)
        return if strategic_npc(d) && combatant_alive?(strategic_npc(d))
        return unless st["owner"] && !%w[protected recovering].include?(st["state"])

        room = objective_room(d) or return
        here = room.contents.find { |e| e.is_a?(Mobile) && e.proto_id.to_s == d["npc"].to_s && combatant_alive?(e) }
        if here
          st["npc_id"] = here.id
        else
          return if st["npc_t"].to_f > now - (d.dig("garrison", "respawn_seconds") || 300).to_f
          return unless world.prototype(d["npc"].to_s)

          e = world.spawn(d["npc"].to_s, into: room)
          st["npc_id"] = e.id
          st["npc_t"] = now.round
        end
        state_dirty!
      end

      # NPC factions on the attacking side send one unit at a time against
      # an enemy objective, from their headquarters.
      def plan_assaults!(w)
        side = "attackers"
        side_factions(w, side).each do |fid|
          f = faction(fid)
          next unless f && f["npc"] && f["hq"] && (home = world.room(f["hq"]))

          proto = assault_proto(w, fid) or next
          next if units.count { |_, u| u["war"] == w["id"] && u["faction"] == fid && u["role"] == "assault" } >= npc_cfg("max_per_objective").to_i
          next if units.size >= npc_cfg("max_units").to_i

          target = objectives_in(w).find { |d| (o = objective_state(d.id)["owner"]) != fid && side_of(w, o.to_s) != side && objective_state(d.id)["state"] != "protected" }
          next unless target
          next if (w["assault_t"] ||= {})[fid].to_f > now - 60

          if logistics_on? && !(cost = logistics("reinforce_cost")).to_h.empty?
            begin
              spend_supplies!(fid, cost, "reinforcement")
            rescue ValidationError
              next
            end
          end
          e = world.spawn(proto, into: home)
          units[e.id] = { "faction" => fid, "objective" => target.id, "war" => w["id"], "role" => "assault", "home" => home.id,
                          "target" => target["room"] }
          w["assault_t"][fid] = now.round
          state_dirty!
          publish(:war_npc_spawned, war: w["id"], faction: fid, objective: target.id, npc: e, role: "assault")
        end
      end

      # The prototype an NPC faction attacks with: the garrison of an
      # objective it owns, or any garrison prototype of its objectives.
      def assault_proto(_w, fid)
        @defs.all(:objective).each_value do |d|
          next unless d["garrison"] && (d["owner"].to_s == fid || objective_state(d.id)["owner"] == fid)

          return d.dig("garrison", "proto").to_s
        end
        nil
      end

      # One step for a unit: retreat when hurt, follow a pack's tactic,
      # walk a patrol, or make for its target.
      def step_unit!(e, u)
        room = e.room or return false
        if u["role"] != "retreating" && hurt?(e)
          u["role"] = "retreating"
          publish(:war_npc_retreated, npc: e, faction: u["faction"], objective: u["objective"])
          state_dirty!
        end
        if (hook = @defs.hooks[:tactics].values.first)
          v = guarded("war_tactic") { hook.call(e, u, api) }
          return false if v == :hold || v == "hold"

          u["role"] = "retreating" if v == :retreat || v == "retreat"
          return move_unit!(e, room, world.room(v.to_s)) if v.is_a?(String) && world.room(v)
        end
        dest = case u["role"]
               when "retreating"
                 return despawn_unit!(e, u) if room.id == u["home"]

                 u["home"]
               when "patrol"
                 route = Array(u["route"])
                 return false if route.size < 2

                 u["step"] = (u["step"].to_i + 1) % route.size if room.id == route[u["step"].to_i % route.size]
                 route[u["step"].to_i % route.size]
               when "assault" then u["target"]
               else (d = objective_def(u["objective"])) ? d["room"] : nil
               end
        return false if dest.nil? || dest == room.id

        nxt = next_room(room, world.room(dest.to_s)) or return false
        move_unit!(e, room, nxt)
      end

      def hurt?(e)
        return false unless @engine.combat.enabled?

        pct = YamiMUD.best_effort("warfare: health") { @engine.combat.health_pct(e) } || 100.0
        pct < npc_cfg("retreat_below").to_f
      end

      def move_unit!(e, from, to)
        ex = from.exits.values.find { |x| x.to.to_s == to.id } or return false
        return false if ex.respond_to?(:closed?) && ex.closed?
        return false if gate_refusal(e, from, ex)

        world.move_actor(e, to, direction: ex.direction)
        true
      end

      def despawn_unit!(e, u)
        units.delete(e.id)
        state_dirty!
        world.destroy(e) unless YamiMUD.best_effort("warfare: engaged") { @engine.combat.enabled? && @engine.combat.engaged?(e) }
        publish(:war_npc_withdrawn, npc_id: e.id, faction: u["faction"], objective: u["objective"])
        true
      end

      # The first step on a short path (breadth first, at most 2000 rooms;
      # paths are remembered until the world's rooms change).
      def next_room(from, to)
        return nil unless from && to

        key = [from.id, to.id]
        cached = (@paths ||= {})[key]
        return world.room(cached) if cached

        prev = { from.id => nil }
        queue = [from.id]
        until queue.empty? || prev.size > 2000
          id = queue.shift
          break if id == to.id

          r = world.room(id) or next
          r.exits.each_value do |x|
            nid = x.to.to_s
            next if prev.key?(nid)

            prev[nid] = id
            queue << nid
          end
        end
        return nil unless prev.key?(to.id)

        step = to.id
        step = prev[step] while prev[step] && prev[step] != from.id
        @paths.shift while @paths.size > 5000
        @paths[key] = step
        world.room(step)
      end

      # Units attack enemies who come into their room, and enemies they
      # walk in on.
      def npc_targeting(actor, room)
        return unless npc_on? && npc_cfg("engage") != false && @engine.combat.enabled? && room

        if units.key?(actor.id)
          foe = room.contents.find { |x| (x.is_a?(Character) || x.is_a?(Mobile)) && !x.equal?(actor) && combatant_alive?(x) && enemies?(actor, x) }
          engage_unit!(actor, foe) if foe
          return
        end
        return if units.empty?

        room.contents.each do |npc|
          next unless npc.is_a?(Mobile) && units.key?(npc.id) && combatant_alive?(npc)
          next if @engine.combat.engaged?(npc)
          next unless enemies?(npc, actor)

          engage_unit!(npc, actor)
        end
      end

      def engage_unit!(npc, target)
        return if @engine.combat.engaged?(npc)

        @engine.combat.engage(npc, target)
      rescue ValidationError
        nil
      end

      # A war over: its units withdraw (those still fighting stay until they're done).
      def stand_down!(w)
        units.select { |_, u| u["war"] == w["id"] }.each do |id, u|
          e = world&.find(id)
          e ? despawn_unit!(e, u) : units.delete(id)
        end
        state_dirty!
      end
    end
  end
end
