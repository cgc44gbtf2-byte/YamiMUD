# frozen_string_literal: true

module YamiMUD
  # NPC schedules, routes and environmental reactions, all builder data on
  # the NPC prototype (no code):
  #
  #   routine    [{"at": "06:00", "goto": "town:market", "say": "Fresh bread!"},
  #               {"at": 20, "goto": "town:home", "emote": "yawns.", "set_flag": "sleeping"},
  #               {"at": 7, "clear_flag": "sleeping", "action": "<world_action id>"}]
  #   route      {"rooms": ["town:gate", "town:square", "town:market"],
  #               "interval": 20, "mode": "loop" | "pingpong", "hours": "8-18"}
  #   reactions  {"weather": {"rain": {"goto": "town:inn", "say": "Rain again."}},
  #               "phase": {"night": {"emote": "lights a lantern."}}}
  #
  # NPCs walk to destinations exit by exit (shortest path, one step every
  # `step_seconds`), obeying doors and exit rules. Progress (destination,
  # route position) is stored in the NPC's props and resumes after a
  # restart. Indexes by game hour and by reaction keep each tick to the
  # NPCs that actually act. No combat behaviour.
  class RoutineRunner
    STEP_SECONDS = 3.0 # default pace (world.npc_step_seconds)
    STATE = "routine_state"
    MAX_ENTRIES = 48

    attr_reader :by_hour, :reactive, :moves

    def initialize(engine)
      @engine = engine
      @world = engine.world
      @by_hour = Hash.new { |h, k| h[k] = {}.compare_by_identity } # hour => {npc => true}
      @reactive = {}.compare_by_identity # npc => true (weather/phase reactions)
      @routed = {}.compare_by_identity   # npc => true
      @routes = {}.compare_by_identity   # npc => [target id, remaining directions] (recomputed after restarts)
      @moves = 0
      @walk_tasks = {}.compare_by_identity  # npc => scheduler task (cancelled directly,
      @route_tasks = {}.compare_by_identity # not by scanning the timer heap)
      @signatures = {}.compare_by_identity  # npc => routine data it was attached with
      @arrivals = {}.compare_by_identity    # npc => callback(arrived?) for walks started by the AI
      @blocked = Hash.new(0).compare_by_identity
      @default_pace = (engine.config["world.npc_step_seconds"] || STEP_SECONDS).to_f.clamp(0.5, 60.0)
    end

    def start
      @engine.events.unsubscribe_owner(self)
      @engine.events.subscribe(:game_hour, owner: self) { |ev| on_hour(ev[:clock]) }
      @engine.events.subscribe(:weather_changed, owner: self) { |ev| on_weather(ev[:scope], ev[:to]) }
      @engine.events.subscribe(:time_phase, owner: self) { |ev| on_phase(ev[:calendar], ev[:phase]) }
      @world.npcs.each { |n| attach(n) }
      self
    end

    # After definitions change: re-attaches only NPCs whose routine,
    # route or reactions actually changed (walks in progress continue).
    def refresh
      @world.npcs.each do |n|
        attach(n) unless @signatures[n] == signature(n)
      end
      self
    end

    def signature(npc)
      proto = proto_of(npc) or return nil
      [proto["routine"], proto["route"], proto["reactions"], proto["mind"].nil?]
    end

    # Walks an NPC to a room exit by exit at its pace; `arrived.call(true)`
    # on arrival, `arrived.call(false)` if the room cannot be reached (no
    # path, or blocked three times). Used by AI::Brain.
    def walk(npc, room_id, &arrived)
      @arrivals[npc] = arrived if arrived
      @blocked.delete(npc)
      walk_to(npc, room_id)
    end

    def stop_walking(npc)
      @arrivals.delete(npc)
      @walk_tasks.delete(npc)&.cancel!
      @routes.delete(npc)
      st = state(npc)
      save_state(npc, st) if st.delete("target")
    end

    def walking?(npc) = @walk_tasks.key?(npc)

    def self.check_data(key, value)
      case key.to_s
      when "routine"
        raise ValidationError, "routine must be a list of entries" unless value.is_a?(Array)
        raise ValidationError, "at most #{MAX_ENTRIES} routine entries" if value.size > MAX_ENTRIES

        value.map { |e| check_step(e, need_at: true) }
      when "route"
        raise ValidationError, "route must be an object" unless value.is_a?(Hash)

        rooms = Array(value["rooms"]).map(&:to_s)
        raise ValidationError, "route needs 2+ room ids" unless rooms.size >= 2 && rooms.all? { |r| ID.ref?(r) }
        raise ValidationError, "route mode is loop or pingpong" unless [nil, "loop", "pingpong"].include?(value["mode"])

        out = { "rooms" => rooms, "interval" => (value["interval"] || 20).to_f.clamp(2, 3600) }
        out["mode"] = value["mode"] if value["mode"]
        out["hours"] = check_hours(value["hours"]) if value["hours"]
        out
      when "reactions"
        raise ValidationError, "reactions must be an object" unless value.is_a?(Hash)

        value.to_h do |kind, map|
          raise ValidationError, "reaction kinds are weather and phase" unless %w[weather phase].include?(kind)
          raise ValidationError, "#{kind} reactions map a #{kind} to a step" unless map.is_a?(Hash)

          [kind, map.to_h { |k, step| [k.to_s, check_step(step, need_at: false)] }]
        end
      else value
      end
    end

    def self.check_step(e, need_at:)
      raise ValidationError, "each routine step is an object" unless e.is_a?(Hash)

      allowed = %w[at goto say emote set_flag clear_flag action]
      extra = e.keys - allowed
      raise ValidationError, "unknown routine step keys #{extra.join(', ')} (#{allowed.join(', ')})" unless extra.empty?

      out = {}
      if need_at || e.key?("at")
        out["at"] = parse_hour(e["at"])
      end
      raise ValidationError, "goto must be a room id" if e["goto"] && !ID.ref?(e["goto"].to_s)

      %w[goto say emote set_flag clear_flag action].each { |k| out[k] = e[k].to_s[0, 300] if e[k] }
      out
    end

    def self.parse_hour(v)
      h = v.is_a?(Integer) ? v : v.to_s[/\A(\d{1,2})(?::\d{2})?\z/, 1]&.to_i
      raise ValidationError, "'at' must be an hour (6) or time (06:00)" unless h

      h
    end

    def self.check_hours(v)
      raise ValidationError, "hours must be like 8-18" unless v.to_s.match?(/\A\d{1,2}-\d{1,2}\z/)

      v.to_s
    end

    # -- index -------------------------------------------------------------

    def attach(npc)
      detach(npc)
      @signatures[npc] = signature(npc)
      proto = proto_of(npc) or return
      return if proto["mind"] && @engine.brain # driven by AI::Brain instead
      Array(proto["routine"]).each { |step| @by_hour[step["at"].to_i][npc] = true }
      @reactive[npc] = true if proto["reactions"].is_a?(Hash)
      if proto["route"].is_a?(Hash)
        @routed[npc] = true
        schedule_route(npc, proto["route"])
      end
      resume(npc)
    end

    def detach(npc)
      @signatures.delete(npc)
      @arrivals.delete(npc)
      @blocked.delete(npc)
      @by_hour.each_value { |set| set.delete(npc) }
      @reactive.delete(npc)
      @routed.delete(npc)
      @walk_tasks.delete(npc)&.cancel!
      @route_tasks.delete(npc)&.cancel!
      @routes.delete(npc)
    end

    def counts = { "scheduled" => @by_hour.values.sum(&:size), "reactive" => @reactive.size, "routed" => @routed.size,
                   "walking" => @routes.size, "moves" => @moves }

    private

    def proto_of(npc) = npc.proto_id && @world.prototype(npc.proto_id)
    def state(npc) = (npc["routine_state"] || {}).dup

    def save_state(npc, st)
      npc.set_prop_soft("routine_state", st) # persisted with the NPC's area state, no commit needed
    end

    def on_hour(clock)
      (@by_hour[clock.hour] || {}).keys.each do |npc|
        next unless npc.world && npc.room
        next unless @engine.environment.calendar_for(npc.room).id == clock.calendar.id

        Array(proto_of(npc)&.[]("routine")).each { |step| perform(npc, step) if step["at"].to_i == clock.hour }
      end
    end

    def on_weather(scope, state)
      @reactive.each_key do |npc|
        next unless npc.room && @engine.environment.weather_scope(npc.room) == scope
        next if @engine.environment.env_indoors?(npc.room)

        step = proto_of(npc)&.dig("reactions", "weather", state)
        perform(npc, step) if step
      end
    end

    def on_phase(cal, phase)
      @reactive.each_key do |npc|
        next unless npc.room && @engine.environment.calendar_for(npc.room).id == cal

        step = proto_of(npc)&.dig("reactions", "phase", phase)
        perform(npc, step) if step
      end
    end

    def perform(npc, step)
      room = npc.room or return
      room.broadcast("#{npc.name} says, '#{step['say']}'") if step["say"]
      room.broadcast("#{npc.name} #{step['emote']}") if step["emote"]
      npc.set_flag(step["set_flag"]) if step["set_flag"]
      npc.clear_flag(step["clear_flag"]) if step["clear_flag"]
      if step["action"]
        defn = @engine.content.get(:world_action, step["action"])
        if defn&.hook?(:run)
          Security::Guard.section("world_action #{step['action']}@#{npc.id}") { defn.hook(:run).call(@engine.api, npc, step) }
        end
      end
      walk_to(npc, step["goto"]) if step["goto"]
    rescue StandardError, ScriptError, ScriptTimeout => e
      Log.warn("routine step for #{npc.id} failed: #{e.class}: #{e.message}")
    end

    # Starts (or restarts) walking towards a room, one exit per step.
    def walk_to(npc, room_id)
      st = state(npc)
      st["target"] = room_id
      save_state(npc, st)
      # Spread first steps out: many NPCs often get a destination on the
      # same game hour; their route searches should not all run at once.
      schedule_step(npc, 0.5 + (rand * pace(npc)))
    end

    # Seconds an NPC takes per step: its prototype's speed, else
    # world.npc_step_seconds. Terrain travel time and exit durations come on
    # top (see #step), as they do for players.
    def pace(npc)
      speed = proto_of(npc)&.[]("speed")
      speed ? speed.to_f : @default_pace
    end

    def schedule_step(npc, delay = pace(npc), travelled: false)
      @walk_tasks.delete(npc)&.cancel!
      @walk_tasks[npc] = @engine.scheduler.after(delay, name: "walk #{npc.id}") do
        @walk_tasks.delete(npc)
        step(npc, travelled: travelled)
      end
    end

    def step(npc, travelled: false)
      return unless npc.world && npc.room
      # A ridden or driven mount goes where its rider takes it.
      return schedule_step(npc, 5) if @engine.respond_to?(:vehicles) && @engine.vehicles.held?(npc)

      st = state(npc)
      target_id = st["target"] or return
      target = @world.room(target_id)
      if target.nil? || npc.room.equal?(target)
        st.delete("target")
        save_state(npc, st)
        return @arrivals.delete(npc)&.call(!target.nil?)
      end
      # The route is computed once per walk and followed step by step; it is
      # recomputed only if the NPC strays from it or the world changes.
      route = @routes[npc]
      unless route && route[0] == target_id && route[2] == npc.room.id && !route[1].empty?
        dirs = @world.path(npc.room, target, avoid: @world.impassable_terrains(npc))
        if dirs.nil? || dirs.empty?
          return give_up(npc, st) if @arrivals.key?(npc)

          return schedule_step(npc, pace(npc) * 5) # unreachable now: retry later
        end

        route = @routes[npc] = [target_id, dirs.dup, npc.room.id]
      end
      dir = route[1].first
      begin
        plan = @world.plan_move(npc, npc.room, npc.room.get_exit(dir))
        # Slow ground and long exits take time to cross before arriving.
        return schedule_step(npc, plan.duration, travelled: true) if !travelled && plan.duration >= 0.5

        @world.move_actor(npc, plan.to, direction: dir)
      rescue ValidationError
        @routes.delete(npc) # blocked (door, capacity): wait, then try another way
        return give_up(npc, st) if @arrivals.key?(npc) && (@blocked[npc] += 1) >= 3

        return schedule_step(npc, pace(npc) * 3)
      end
      route[1].shift
      route[2] = npc.room.id
      @moves += 1
      if npc.room.equal?(target)
        @routes.delete(npc)
        st.delete("target")
        save_state(npc, st)
        @blocked.delete(npc)
        @arrivals.delete(npc)&.call(true)
      else
        schedule_step(npc)
      end
    end

    def give_up(npc, st)
      @routes.delete(npc)
      @blocked.delete(npc)
      st.delete("target")
      save_state(npc, st)
      @arrivals.delete(npc)&.call(false)
    end

    def schedule_route(npc, route)
      @route_tasks.delete(npc)&.cancel!
      @route_tasks[npc] = @engine.scheduler.every(route["interval"].to_f, name: "route #{npc.id}",
                                                                          initial_delay: route["interval"].to_f * (0.5 + rand)) do
        advance_route(npc, route)
      end
    end

    def advance_route(npc, route)
      return unless npc.world && npc.room
      return if state(npc)["target"] # still walking
      return if route["hours"] && !@engine.environment.time_matches?(npc.room, route["hours"])

      rooms = route["rooms"]
      st = state(npc)
      i = st["route_i"].to_i
      dir = st["route_dir"] || 1
      if route["mode"] == "pingpong"
        dir = -dir if (i + dir).negative? || i + dir >= rooms.size
        i += dir
      else
        i = (i + 1) % rooms.size
      end
      st["route_i"] = i
      st["route_dir"] = dir
      save_state(npc, st)
      walk_to(npc, rooms[i])
    end

    # After a restart: continue an interrupted walk.
    def resume(npc)
      schedule_step(npc, pace(npc) * (1 + rand)) if state(npc)["target"]
    end
    public :pace
  end
end
