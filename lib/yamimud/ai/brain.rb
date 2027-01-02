# frozen_string_literal: true

module YamiMUD
  module AI
    # Runs every intelligent NPC (prototype has a "mind").
    #
    # Event-driven and bounded:
    # - Each NPC is in a time-ordered queue with the moment it next needs to
    #   decide (when its current activity ends). One scheduler task every
    #   ai.tick seconds takes due NPCs off the queue, at most
    #   ai.decisions_per_tick and ai.tick_budget_ms per tick; anything left
    #   waits for the next tick (the delay is reported as ai.lag_ms).
    # - Needs decay lazily: they are brought up to date when the NPC decides,
    #   from the game time elapsed, never by a periodic sweep.
    # - Stimuli (a player arriving, a dangerous condition, weather, a
    #   conversation) touch only the NPCs indexed in that room or area, and
    #   may move their next decision earlier.
    # - Simulation detail: NPCs in areas with no player ("low" detail) decide
    #   ai.low_detail_factor times less often and travel by jumping to their
    #   destination after the time the walk would take, without walking
    #   room by room. ai.detail or a mind's "detail" can force full or low.
    class Brain
      class << self
        attr_writer :personalities

        def personality_traits(id) = (@personalities || {})[id.to_s] || {}
      end

      Entry = Struct.new(:due, :seq, :npc)
      PROFILE = ENV["YAMIMUD_AI_PROFILE"] ? Hash.new(0.0) : nil

      attr_reader :engine, :world, :decisions, :activities

      def initialize(engine)
        @engine = engine
        @world = engine.world
        @minds = {}.compare_by_identity
        @queue = World::Spatial::MinHeap.new
        @due = {}.compare_by_identity
        @seq = 0
        @by_area = Hash.new { |h, k| h[k] = {}.compare_by_identity }
        @area_of = {}.compare_by_identity
        @hazards = {}
        @decisions = 0
        @watched = nil
        @watched_at = 0.0
        @watched_version = 0
        @jumps = {}.compare_by_identity # npc => area keys of its low-detail trip
        @jumps_checked = 0
        load_config
      end

      def cfg(key, default) = @engine.config["ai.#{key}"].nil? ? default : @engine.config["ai.#{key}"]

      def load_config
        @tick = cfg("tick", 0.25).to_f.clamp(0.05, 10)
        @budget = cfg("decisions_per_tick", 200).to_i.clamp(1, 100_000)
        @budget_ms = cfg("tick_budget_ms", 8).to_f.clamp(0.5, 100)
        # When decisions fall more than 2 s behind (a burst: a restart, many
        # NPCs waking at once), ticks may take this long until caught up.
        @catchup_ms = [cfg("catchup_budget_ms", 20).to_f.clamp(0.5, 200), @budget_ms].max
        @low_factor = cfg("low_detail_factor", 4).to_f.clamp(1, 100)
        @min_busy = cfg("min_busy_seconds", 5).to_f
        @max_busy = cfg("max_busy_seconds", 900).to_f
        @detail = cfg("detail", "auto").to_s
        @danger = cfg("danger_conditions", {}).to_h { |k, v| [k.to_s, v.to_f] }
      end

      # Wall-clock seconds: mind state stores times, and must make sense after a restart.
      def now = Time.now.to_f

      # -- lifecycle -----------------------------------------------------------------

      def start
        load_config
        Brain.personalities = @engine.content.all(:personality).to_h do |d|
          [d.id.to_s, (d[:traits] || {}).to_h { |k, v| [k.to_s, v.to_f.clamp(0, 1)] }]
        end
        @needs = BUILTIN_NEEDS.transform_values(&:dup)
        @engine.content.all(:need).each do |d|
          @needs[d.id.to_s] = { "decay" => (d[:decay] || 3).to_f, "start" => (d[:start] || 70).to_f }
        end
        @activities = Activities::BUILTIN.dup
        @engine.content.all(:activity).each { |d| @activities[d.id.to_s] = ContentActivity.new(d) }
        @danger.merge!(@engine.content.all(:condition_type).select { |d| d[:danger] }.to_h { |d| [d.id.to_s, d[:danger].to_f] })
        @engine.scheduler.cancel_owner(self)
        @engine.events.unsubscribe_owner(self)
        subscribe
        @minds.each_value(&:traits_reset!)
        @engine.scheduler.every(@tick, owner: self, name: "ai tick") { tick }
        @world.npcs.each { |n| attach(n) }
        self
      end

      def stop
        @engine.scheduler.cancel_owner(self)
        @engine.events.unsubscribe_owner(self)
      end

      def attach(npc)
        return detach(npc) if npc.flag?("companion") # (its owner and its mode decide: Companions)

        proto = npc.proto_id && @world.prototype(npc.proto_id)
        spec = proto&.[]("mind")
        return detach(npc) unless spec

        fresh = !@minds.key?(npc)
        mind = Mind.new(npc, spec, needs_for(spec), now)
        @minds[npc] = mind
        index_area(npc)
        # After a restart (or for a new NPC) decisions are spread over a few
        # seconds; an NPC busy until later keeps at it.
        if fresh || !@due.key?(npc)
          busy_until = mind.act&.dig("phase") == "busy" ? mind.act["until"].to_f : 0
          # Spread first decisions so a large population starts within the
          # decision budget rather than all at once.
          spread = (@minds.size / 40.0).clamp(5, 120)
          enqueue(npc, [busy_until, now + (rand * spread)].max)
        end
        mind
      end

      def detach(npc)
        return unless @minds.delete(npc)

        @due.delete(npc)
        @jumps.delete(npc)
        (a = @area_of.delete(npc)) && @by_area[a].delete(npc)
      end

      def mind?(npc) = @minds.key?(npc)
      def mind(npc) = @minds[npc]
      def size = @minds.size
      def pending = @due.size

      def needs_for(spec)
        own = spec["needs"] || {}
        @needs.merge(own) { |_, base, o| base.merge(o) }
      end

      # -- queue --------------------------------------------------------------------------

      def enqueue(npc, at)
        @due[npc] = at
        @queue.push(at + (@seq += 1) * 1e-12, Entry.new(at, @seq, npc))
        @queue.trim { |e| @due[e.npc] == e.due }
      end

      # Moves an NPC's next decision earlier (never later).
      def poke(npc, delay = 0.5)
        return unless @minds.key?(npc)

        at = now + delay
        enqueue(npc, at) if (@due[npc] || Float::INFINITY) > at
      end

      def tick
        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        current = now
        behind = !@queue.empty? && current - @queue.peek.due > 2.0
        deadline = t0 + ((behind ? @catchup_ms : @budget_ms) / 1000.0)
        done = 0
        lag = 0.0
        check_jumps(current)
        while done < @budget && !@queue.empty?
          e = @queue.peek
          break if e.due > current

          @queue.pop
          next unless @due[e.npc] == e.due && @minds.key?(e.npc)

          @due.delete(e.npc)
          lag = [lag, current - e.due].max
          h0 = PROFILE && Process.clock_gettime(Process::CLOCK_MONOTONIC)
          handle(e.npc, current)
          if PROFILE
            PROFILE["handle"] += Process.clock_gettime(Process::CLOCK_MONOTONIC) - h0
            PROFILE["handled"] += 1
          end
          done += 1
          break if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        end
        @decisions += done
        PROFILE["ticks"] += 1 if PROFILE
        if done.positive?
          @engine.metrics.observe("ai.decisions_per_tick", done)
          @engine.metrics.observe("ai.lag_ms", lag * 1000)
        end
        done
      end

      def handle(npc, t)
        mind = @minds[npc]
        act = mind.act
        if act && act["phase"] == "jump" # low-detail travel: the trip's time is up
          @jumps.delete(npc)
          dest = @world.room(act["dest"])
          # Arrive only if the way is still open: its gates (a door may have
          # shut meanwhile) are checked again; plain ground cannot close.
          return failed(npc, mind, t) unless dest && npc.room && (dest.equal?(npc.room) || gates_open?(npc, act["gates"]))

          @world.move_actor(npc, dest, silent: true) unless dest.equal?(npc.room)
          return arrive(npc, t)
        end
        think(npc, t)
      rescue StandardError, ScriptError, ScriptTimeout => e
        Log.warn("ai #{npc.id}: #{e.class}: #{e.message}")
        mind&.clear_act!
        enqueue(npc, t + 30)
      end

      # -- deciding ---------------------------------------------------------------------

      def scale_for(room) = @engine.environment.calendar_for(room).time_scale
      def game_hours(room, seconds) = seconds * scale_for(room) / 3600.0

      # Scores every enabled activity and starts the best one.
      def think(npc, t = now)
        mind = @minds[npc] or return
        room = npc.room or return
        # In a fight, combat decides (Combat::AI); routines wait.
        return enqueue(npc, t + 5) if @engine.combat.engaged?(npc)
        # A ridden mount (or an NPC crewing a vehicle) follows its rider's lead.
        return enqueue(npc, t + 15) if @engine.vehicles.held?(npc)

        mind.decay!(game_hours(room, t - mind.state["upd"].to_f), t)
        finish_current(npc, mind, t)
        ctx = Context.new(self, npc, mind, t)
        @engine.metrics.increment("ai.decisions")
        # Best first; an activity whose destination is known to be
        # unreachable (recently) gives way to the next.
        scores(ctx).sort_by { |_, s| -s }.each do |activity, _|
          return if start_activity(npc, mind, activity, ctx, t)
        end
        enqueue(npc, t + busy_seconds(room, 30, npc))
      end

      def avoided?(mind, dest, t)
        until_t = mind.state.dig("avoid", dest) or return false
        return true if until_t.to_f > t

        mind.state["avoid"].delete(dest)
        false
      end

      def scores(ctx)
        enabled(ctx.mind).filter_map do |a|
          t0 = PROFILE && Process.clock_gettime(Process::CLOCK_MONOTONIC)
          s = a.score(ctx).to_f
          PROFILE[a.id] += Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0 if PROFILE
          sched = Array(ctx.spec["schedule"]).find { |e| e["activity"] == a.id && ctx.in_hours?(e["at"]) }
          s += 1.5 * sched["weight"].to_f if sched
          next nil unless s.positive? # impossible now: no bonus makes it possible

          s += 0.1 if ctx.mind.state["last"] == a.id # a little persistence
          [a, s + (rand * 0.05)]
        rescue StandardError, ScriptError, ScriptTimeout => e
          Log.warn("ai activity #{a.id} score for #{ctx.npc.id}: #{e.class}: #{e.message}")
          nil
        end
      end

      def enabled(mind)
        list = mind.spec["activities"]
        return Activities::BUILTIN.values unless list

        list.filter_map { |id| @activities[id] }
      end

      def finish_current(npc, mind, t)
        act = mind.act
        return if act.nil? || act.empty?

        @engine.routines.stop_walking(npc) if act["phase"] == "travel"
        if act["phase"] == "busy" && (a = @activities[act["id"]])
          hours = game_hours(npc.room, t - act["since"].to_f)
          a.finish(Context.new(self, npc, mind, t), hours)
        end
        mind.state["last"] = act["id"]
        mind.clear_act!
      end

      # Returns false if the activity cannot start (unreachable destination).
      def start_activity(npc, mind, activity, ctx, t)
        dest = activity.target(ctx)
        dest = nil if dest == npc.room.id
        if dest && (droom = @world.room(dest))
          return false if avoided?(mind, dest, t)

          if low_detail?(npc, mind)
            secs, gates, areas = trip(npc, npc.room, droom)
            unless secs
              avoid!(mind, dest, t)
              return false
            end
            # Somebody can see part of the way: walk it for real.
            if detail_mode(mind) == "auto" && areas.any? { |k| watched_areas.key?(k) }
              return walk!(npc, mind, activity.id, dest, t) || true
            end

            mind.set_act!({ "id" => activity.id, "dest" => dest, "phase" => "jump", "since" => t.round(1),
                            "eta" => (t + secs).round(1), "gates" => gates })
            @jumps[npc] = areas if detail_mode(mind) == "auto" # fixed low detail is never materialized
            enqueue(npc, t + secs)
          else
            walk!(npc, mind, activity.id, dest, t)
          end
        else
          mind.set_act!("id" => activity.id, "phase" => "travel", "since" => t.round(1))
          arrive(npc, t)
        end
        true
      end

      def walk!(npc, mind, activity_id, dest, t, since: t)
        mind.set_act!("id" => activity_id, "dest" => dest, "phase" => "travel", "since" => since.round(1))
        @engine.routines.walk(npc, dest) do |ok|
          next unless mind.act&.dig("id") == activity_id && @minds[npc].equal?(mind)

          ok ? arrive(npc, now) : failed(npc, mind, now)
        end
        enqueue(npc, t + @max_busy) # safety net if the walk never reports
        nil
      end

      # Low detail: the trip a walk would make, without making it. The same
      # route as Routines#step (World#path, keeping out of terrain the NPC
      # cannot enter, such as water for non-swimmers), checked at departure the way
      # each step would be (closed doors, exit conditions, no_npc rooms,
      # terrain), and timed the same way: the NPC's pace per step, plus exit
      # and terrain travel time where that is half a second or more.
      # Returns [[direction, room reached, seconds], ...], or nil if the
      # destination cannot be reached now.
      def trip(npc, from, to)
        dirs = @world.path(from, to, avoid: @world.impassable_terrains(npc))
        return nil if dirs.nil? || dirs.empty?

        pace = @engine.routines.pace(npc)
        room = from
        total = 0.0
        gates = nil
        areas = { from.area.key => true }
        dirs.each do |dir|
          ex = room.get_exit(dir)
          return nil if ex.nil? || ex.closed? || ex.expired?

          nxt = ex.dynamic? ? nil : @world.room(ex.to)
          if nxt.nil? || gated?(ex, nxt)
            # A door, an exit condition, a capacity or no_npc room, a dynamic
            # exit: checked exactly as a walking NPC's step would be.
            plan = @world.plan_move(npc, room, ex)
            nxt ||= plan.to
            travel = plan.duration
            (gates ||= []) << "#{room.id}/#{dir}" if gates.nil? || gates.size < 32
          else
            # Plain ground (routing already kept out of terrain the NPC
            # cannot enter): the step's time is all that is needed.
            travel = ex.duration.to_f + @world.terrain_of(nxt).travel_time.to_f
            travel = MAX_TRAVEL if travel > MAX_TRAVEL
          end
          secs = pace + (travel >= 0.5 ? travel : 0)
          total += secs
          areas[nxt.area.key] = true unless nxt.area.equal?(room.area)
          yield nxt, secs if block_given?
          room = nxt
        end
        [total, gates, areas.keys]
      rescue ValidationError
        nil
      end

      MAX_TRAVEL = YamiMUD::World::Movement::MAX_TRAVEL_SECONDS

      def gated?(ex, dest)
        return true if ex.door? || !ex.requires.empty?

        env = @world.env(dest)
        env["capacity"].to_i.positive? || dest.flag?("solitary") || @world.restricted?(dest, "no_npc")
      end

      # Are a trip's gates still open (doors, conditions, capacity)? The
      # rest of the way is plain ground, which nothing changes on its own.
      def gates_open?(npc, gates)
        Array(gates).all? do |g|
          rid, dir = g.split("/", 2)
          (room = @world.room(rid)) && (ex = room.get_exit(dir)) && @world.plan_move(npc, room, ex) && true
        rescue ValidationError
          false
        end
      end

      # A player arrived somewhere a low-detail trip passes through: the
      # NPC is put where the walk would have taken it by now, and walks the
      # rest of the way at full detail. Checked when the set of watched
      # areas changes (at most once a second).
      def check_jumps(t)
        return if @jumps.empty?

        watched = watched_areas
        return if @jumps_checked == @watched_version

        @jumps_checked = @watched_version
        seen = @jumps.select { |_npc, areas| areas.any? { |k| watched.key?(k) } }.keys
        seen.each { |npc| materialize(npc, t) }
      end

      def materialize(npc, t)
        @jumps.delete(npc)
        mind = @minds[npc] or return
        act = mind.act
        return unless act && act["phase"] == "jump" && npc.room

        dest = @world.room(act["dest"].to_s)
        elapsed = t - act["since"].to_f
        spent = 0.0
        room = npc.room
        arrived = true
        ok = dest && trip(npc, npc.room, dest) do |nxt, secs|
          if arrived && spent + secs <= elapsed
            spent += secs
            room = nxt
          else
            arrived = false
          end
        end
        return failed(npc, mind, t) unless ok

        @world.move_actor(npc, room, silent: true) unless room.equal?(npc.room)
        index_area(npc)
        return arrive(npc, t) if room.equal?(dest)

        walk!(npc, mind, act["id"], act["dest"], t, since: act["since"].to_f)
      end

      def jumping = @jumps.size

      def avoid!(mind, dest, t)
        (mind.state["avoid"] ||= {})[dest] = (t + 300).round
        mind.state["avoid"].shift while mind.state["avoid"].size > 16
        mind.changed!
      end

      def failed(npc, mind, t)
        dest = mind.act&.dig("dest")
        avoid!(mind, dest, t) if dest
        mind.state["last"] = nil
        mind.clear_act!
        enqueue(npc, t + 2)
      end

      def arrive(npc, t)
        mind = @minds[npc] or return
        act = mind.act or return
        a = @activities[act["id"]] or return mind.clear_act!
        ctx = Context.new(self, npc, mind, t)
        minutes = a.perform(ctx)
        minutes = 30 unless minutes.is_a?(Numeric)
        busy = busy_seconds(npc.room, minutes, npc)
        mind.set_act!("id" => a.id, "phase" => "busy", "since" => t.round(1), "until" => (t + busy).round(1))
        enqueue(npc, t + busy)
      end

      def busy_seconds(room, game_minutes, npc)
        secs = (game_minutes.to_f * 60 / scale_for(room)).clamp(@min_busy, @max_busy)
        low_detail?(npc, @minds[npc]) ? secs * @low_factor : secs
      end

      # -- detail -------------------------------------------------------------------------

      def low_detail?(npc, mind)
        mode = detail_mode(mind)
        return mode == "low" unless mode == "auto"

        !watched_areas.key?(npc.room&.area&.key)
      end

      # "auto" (by where players are), or a fixed "full" or "low".
      def detail_mode(mind)
        mode = mind&.spec&.dig("detail") || "auto"
        mode = @detail if mode == "auto" && @detail != "auto"
        mode
      end

      # Areas with a player in them (recomputed at most once a second).
      def watched_areas
        t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        if @watched.nil? || t - @watched_at > 1.0
          fresh = {}
          @world.players.each { |c| (k = c.room&.area&.key) && (fresh[k] = true) }
          @watched_version += 1 if @watched.nil? || fresh != @watched
          @watched = fresh
          @watched_at = t
        end
        @watched
      end

      def watched?(room) = watched_areas.key?(room&.area&.key)

      # -- perception and stimuli ------------------------------------------------------------

      def index_area(npc)
        key = npc.room&.area&.key
        old = @area_of[npc]
        return if old == key

        @by_area[old].delete(npc) if old
        if key
          @by_area[key][npc] = true
          @area_of[npc] = key
        else
          @area_of.delete(npc)
        end
      end

      def minds_in(scope, limit: 500)
        kind, key = scope.to_s.split(":", 2)
        list = case kind
               when "room" then (@world.room(key)&.actors || []).select { |a| @minds.key?(a) }
               when "area" then @by_area[key].keys
               when "zone"
                 @world.areas.values.select { |a| @world.zone_chain(a).any? { |z| z.key == key } }
                       .flat_map { |a| @by_area[a.key].keys }
               else []
               end
        list.first(limit)
      end

      def danger_level(room)
        return 0.0 unless room

        level = 0.0
        if (h = @hazards[room.id])
          h[1] > now ? level = h[0] : @hazards.delete(room.id)
        end
        return level if @danger.empty?

        @engine.environment.conditions(room).each do |name, value|
          w = @danger[name] or next
          intensity = value.is_a?(Numeric) ? value.to_f / 100.0 : 1.0
          level = [level, w * intensity].max
        end
        level
      end

      # Something happened in a room: minds there notice it; a dangerous or
      # striking event makes them reconsider soon.
      def notice(room, subject, salience: 5, scope: nil)
        t = now
        minds = scope ? minds_in(scope) : (room&.actors || []).select { |a| @minds.key?(a) }
        minds.each do |npc|
          m = @minds[npc]
          next if m.sleeping? && salience < 7

          m.remember("noticed", subject, now: t, room: room&.id || npc.room&.id, salience: salience)
          poke(npc, 0.5 + (rand * 2)) if salience >= 5
        end
        minds.size
      end

      # Content packs and builders: a danger in a room for some seconds.
      def danger!(room, level: 1.0, seconds: 60)
        @hazards[room.id] = [level.to_f, now + seconds.to_f]
        notice(room, "danger:#{room.id}", salience: 8)
        # Neighbours hear about it too.
        room.exits.each_value { |ex| (r = @world.room(ex.to)) && notice(r, "danger:#{room.id}", salience: 6) }
      end

      def subscribe
        ev = @engine.events
        ev.subscribe(:actor_entered, owner: self) { |e| entered(e[:actor], e[:room]) }
        ev.subscribe(:condition_changed, owner: self) do |e|
          w = @danger[e[:name]]
          next unless w && e[:value]

          kind, key = e[:scope].split(":", 2)
          room = kind == "room" ? @world.room(key) : nil
          notice(room, "condition:#{e[:name]}", salience: (5 + w * 2).round.clamp(1, 10), scope: room ? nil : e[:scope])
        end
        ev.subscribe(:weather_changed, owner: self) do |e|
          minds_in(e[:scope].to_s, limit: 200).each { |npc| poke(npc, 2 + (rand * 10)) if rand < 0.3 }
        end
        ev.subscribe(:talked, owner: self) do |e|
          (m = @minds[e[:npc]]) && interacted(m, e[:actor], 2, "talked")
        end
        %i[bought sold].each do |name|
          ev.subscribe(name, owner: self) do |e|
            (k = e[:keeper]) && (m = @minds[k]) && e[:actor].is_a?(Character) && interacted(m, e[:actor], 1, "traded")
          end
        end
        ev.subscribe(:danger, owner: self) { |e| e[:room] && danger!(e[:room], level: e[:level] || 1, seconds: e[:seconds] || 60) }
      end

      def interacted(mind, actor, affinity, kind)
        t = now
        id = actor.is_a?(Character) ? "c:#{actor.name.downcase}" : "n:#{actor.id}"
        mind.relate!(id, affinity: affinity, familiarity: 2, now: t)
        mind.remember(kind, id, now: t, room: mind.npc.room&.id, salience: 3)
      end

      # Awareness: minds see players who arrive, and the players already in
      # a room they arrive in.
      def entered(actor, room)
        if actor.is_a?(Mobile)
          return unless (m = @minds[actor])

          index_area(actor)
          room.contents.each { |c| saw(m, c, room) if c.is_a?(Character) } unless m.sleeping?
          return
        end
        return unless actor.is_a?(Character)

        room.contents.each do |a|
          m = @minds[a] or next
          saw(m, actor, room) unless m.sleeping?
        end
      end

      def saw(mind, char, room)
        t = now
        id = "c:#{char.name.downcase}"
        first = mind.familiarity(id).zero?
        mind.relate!(id, familiarity: 1, now: t) if first || (t - mind.relation(id)["t"].to_f) > 600
        mind.remember("saw", id, now: t, room: room.id, salience: first ? 3 : 1)
      end

      # -- inspection -----------------------------------------------------------------------

      def explain(npc)
        mind = @minds[npc] or return nil
        ctx = Context.new(self, npc, mind, now)
        { "activity" => mind.act, "needs" => mind.needs.transform_values { |v| v.round(1) },
          "scores" => scores(ctx).sort_by { |_, s| -s }.first(6).to_h { |a, s| [a.id, s.round(2)] },
          "low_detail" => low_detail?(npc, mind), "due_in" => @due[npc] && (@due[npc] - now).round(1) }
      end

      def stats
        { "minds" => @minds.size, "queued" => @due.size, "decisions" => @decisions,
          "areas" => @by_area.count { |_, h| !h.empty? }, "hazards" => @hazards.size }
      end
    end
  end
end
