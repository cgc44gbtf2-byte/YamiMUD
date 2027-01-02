# frozen_string_literal: true

module YamiMUD
  module Mapping
    # Finding the way (mixed into Mapping::System): one bounded, weighted
    # search for the route command, automatic travel, the web client, map
    # GMCP and vehicles. It looks only at what the traveller knows (known
    # rooms, ways they can see) and only at ways they could take now.
    #
    #   short       the fewest rooms
    #   fast        the least time: terrain, slow ways, load, crossings, doors
    #   safe        keeps away from known dangers (see #dangers)
    #   economical  the least movement cost and tolls
    #
    # Nothing is decided here for good. A route is a plan: every step is an
    # ordinary move, checked by World#plan_move and everything that may veto
    # one, when it is made.
    #
    # Searches run in slices on the game loop (Jobs), so a long one never
    # makes the game wait; each looks at no more than mapping.route_rooms
    # rooms, and only so many wait at once.
    module Routes
      MODES = %w[short fast safe economical].freeze
      MODE_WORDS = { "short" => "short", "shortest" => "short", "fast" => "fast", "fastest" => "fast", "quick" => "fast", "safe" => "safe", "safest" => "safe",
                     "economical" => "economical", "cheap" => "economical", "cheapest" => "economical", "eco" => "economical" }.freeze
      # What the danger of a room is worth, in rooms walked around it.
      DANGER_STEPS = 12
      # A toll of any size is worth this much movement cost on an economical
      # route that may use tolls (so it goes round when there is a way).
      TOLL_COST = 25.0
      MAX_REASONS = 4

      Step = Struct.new(:dir, :to, :seconds, :cost, :tolls, :dangers, :door, :service, keyword_init: true)

      # A route found. `steps` are Steps; `rooms` where they lead.
      class Route
        attr_reader :from, :to, :mode, :steps, :searched, :vehicle, :version, :options

        def initialize(from:, to:, mode:, steps:, searched:, vehicle: nil, version: nil, options: {})
          @from = from
          @to = to
          @mode = mode
          @steps = steps
          @searched = searched
          @vehicle = vehicle
          @version = version
          @options = options
        end

        def size = @steps.size
        def rooms = @steps.map(&:to)
        def directions = @steps.map(&:dir)
        def seconds = @steps.sum(&:seconds)
        def cost = @steps.sum(&:cost)
        def empty? = @steps.empty?

        # {currency => amount}
        def tolls
          @steps.each_with_object(Hash.new(0)) { |s, h| s.tolls&.each { |t| h[t[:currency]] += t[:amount] } }
        end

        def toll_names = @steps.flat_map { |s| Array(s.tolls).map { |t| t[:name] } }.uniq
        def dangers = @steps.select { |s| s.dangers }.map { |s| [s.to, s.dangers] }
      end

      # Why there is no route.
      class NoRoute < ValidationError
        attr_reader :kind

        def initialize(message, kind = "none")
          super(message)
          @kind = kind
        end
      end

      # What a traveller on foot may do with one way. Answers are kept for
      # one search only: the next one asks again.
      class Walker
        NOTHING = {}.freeze

        def initialize(sys, char, options)
          @sys = sys
          @char = char
          @world = sys.world
          @options = options
          @pace = sys.pace
          @closed = {}
          @danger = {}
          @known = {}
          @avoided = {}
          @served = {}
          @purse = {}
          @tolls = sys.engine.economy.tolls
          @keys = nil
          @environs = sys.engine.environs
          @fit = {}
        end

        def unit = { "short" => 1.0, "safe" => 1.0, "fast" => @pace }.fetch(@options[:mode], 0.0)
        def pace = @pace

        # Yields each way out that can be taken: exit, room, seconds, cost,
        # tolls ([{name:, amount:, currency:}] or nil), door, service.
        # (`done`: rooms that need no other way)
        def each_way(room, done = NOTHING)
          @sys.ways(@char, room).each do |ex|
            next if ex.dynamic? || done.key?(ex.to)

            to = @world.room(ex.to) or next
            next unless knows?(to)

            why = blocked(room, ex, to)
            next if why && !blame(why, to)

            service = @sys.service_for(room, ex.direction)
            next if service && !taken?(service, room, to)

            tolls = dues(room, ex, to)
            next if tolls && !@options[:pay] && !blame(:toll, to)

            cost, seconds = @world.move_figures(@char, room, ex, @world.terrain_of(to))
            seconds = @pace if seconds < @pace
            seconds += @pace if ex.closed? # (opening it)
            seconds += service.every / 2 if service&.scheduled?
            yield ex, to, seconds, cost, tolls, ex.closed?, service
          end
        end

        # The way a step was to take, looked at again before it is made. nil: it
        # still leads there and may be taken. Else why not: :changed (it is
        # gone, or leads somewhere else), :unknown (that room is on their map
        # no longer), or a reason as in #blocked and :service.
        def changed(room, dir, to)
          ex = room.get_exit(dir)
          return :changed unless ex && !ex.dynamic? && ex.to == to.id && open_way?(room, ex)
          return :unknown unless knows?(to)

          why = blocked(room, ex, to) and return why
          service = @sys.service_for(room, dir)
          service && !taken?(service, room, to) ? :service : nil
        end

        def open_way?(room, ex) = @sys.ways(@char, room).include?(ex)
        def knows?(room) = @known.fetch(room.id) { @known[room.id] = @sys.known?(@char, room) }

        # How they come to a service.
        def mode = "foot"

        # Would the service take them here? (its kind of traveller, its
        # conditions: Transport#service_refusal)
        def taken?(service, room, to)
          why = @served.fetch([service.id, room.id]) { |k| @served[k] = @sys.service_refusal(@char, service, room, mode: mode) } or return true
          @said ||= why
          blame(:service, to)
        end

        # Can they pay this much ({currency => amount})?
        def affords?(sums)
          sums.all? { |cur, n| n <= @purse.fetch(cur) { @purse[cur] = @sys.engine.economy.carried(@char, cur) } }
        end

        def broke(tolls, to)
          @short ||= tolls
          blame(:money, to)
        end

        # What kept the search from going on, by reason: told when it fails.
        def reasons = (@reasons ||= {})
        attr_reader :said, :short

        def blame(why, room)
          reasons[why] ||= room
          false
        end

        # nil, or why this way cannot be taken.
        def blocked(room, ex, to)
          return :locked if !ex.flags.empty? && ex.locked? && ex.closed? && !key?(ex)
          return :condition if !ex.requires.empty? && @world.failed_condition(ex, @char, room)
          return :avoid if @options[:avoid] && @avoided.fetch(to.id) { @avoided[to.id] = avoided?(to) }

          return :environment if @environs.active? && @fit.fetch(to.id) { @fit[to.id] = @environs.route_problem(@char, to) }

          @closed.fetch(to.id) { @closed[to.id] = @sys.closed?(@char, to) } ? :closed : nil
        end

        def key?(ex)
          return false unless ex.key

          @keys ||= @char.items.map(&:proto_id).to_set
          @keys.include?(ex.key)
        end

        def avoided?(room)
          list = @options[:avoid] or return false
          env = @world.env(room)
          list.include?(env["terrain"].to_s) || Array(env["hazards"]).intersect?(list) || room.flags.any? { |f| list.include?(f) } ||
            (list.include?("hostile") && @sys.hostile?(@char, room))
        end

        def dues(room, ex, to)
          list = @tolls.due(room, ex.direction, to, "person", actor: @char)
          return nil if list.empty?

          list = list.select { |t| @tolls.payer?(@char, t) && !@tolls.exempt?(@char, t) }
          return nil if list.empty?

          list.map { |t| { name: t.name, amount: t["amount"].to_i, currency: @tolls.currency_of(t, room) } }.select { |t| t[:amount].positive? }.then { |l| l.empty? ? nil : l }
        end

        def dangers(room) = @danger.fetch(room.id) { @danger[room.id] = @sys.dangers(@char, room) }
        def refusal = nil
      end

      # What the vehicle or mount at whose controls the traveller is may do.
      # The vehicle framework answers: its movement mode, size, mass and the
      # exits' own restrictions. The pilot's statistics play no part.
      class Driver < Walker
        def initialize(sys, char, options, vehicle)
          super(sys, char, options)
          @v = vehicle
          @vs = sys.engine.vehicles
          @moves = @vs.current_mode(vehicle).to_s
          @mode = @vs.defs.mode(@vs.current_mode(vehicle))
          @towed = @vs.towed(vehicle)
          @mode_spec = @vs.modes(vehicle)[@vs.current_mode(vehicle)] || {}
          @hull = !sys.engine.environs.hull_of(vehicle).nil?
          @fits = {}
          @ways = @vs.modes(vehicle)
          @drive = @vs.drive_factor(vehicle)
          @times = {}
          @still_there = {}
          @open = {}
        end

        def refusal
          return "#{Mapping.sentence(@v.name)} is stored here. Take it out first." if @vs.parked?(@v)
          return "#{Mapping.sentence(@v.name)} is docked. Undock first." if @vs.docked?(@v)

          (why = @vs.restriction(@v, "move")) ? "#{Mapping.sentence(@v.name)} cannot move: #{why}." : nil
        end

        def each_way(room, done = NOTHING)
          room.exits.each_value do |ex|
            next if ex.dynamic? || done.key?(ex.to) || !open_way?(room, ex)

            to = @world.room(ex.to) or next
            next unless knows?(to)

            why = blocked(room, ex, to)
            next if why && !blame(why, to)

            service = @sys.service_for(room, ex.direction)
            next if service && !taken?(service, room, to)

            tolls = dues(room, ex, to)
            next if tolls && !@options[:pay] && !blame(:toll, to)

            seconds = (service && service["duration"] || step_seconds(room, ex, to)).to_f
            seconds += service.every / 2 if service&.scheduled?
            yield ex, to, seconds, ex.cost.to_f + @world.terrain_of(to).movement_cost.to_f, tolls, false, service
          end
        end

        def mode = @moves

        # [mode, its figures] for a room: a vessel with a hull changes its way
        # of moving where it has to (Vehicles::Movement#mode_into).
        def way_into(room)
          return [@mode, @mode_spec] unless @hull

          @fits[room.id] ||= @vs.mode_into(@v, room, @ways).then { |m| [@vs.defs.mode(m), @ways[m] || {}] }
        end

        def step_seconds(room, exit, dest)
          mode, spec = way_into(dest)
          return @vs.step_seconds(@v, spec, mode, exit, dest, @vs.next_speed(@v, spec), 1.0, @drive) unless @hull

          # (where neither wind nor current blows it is the same from every side)
          key = @still_there.fetch(dest.id) { @still_there[dest.id] = @environs.still_air_and_water?(dest) } ? dest.id : [dest.id, exit.direction]
          base = !room.equal?(@v.room) && @times[key]
          return base + exit.duration.to_f if base

          slower, = @environs.step_factors(@v, room, exit.direction, dest)
          s = @vs.step_seconds(@v, spec, mode, exit, dest, @vs.next_speed(@v, spec), slower, @drive)
          @times[key] = s - exit.duration.to_f unless room.equal?(@v.room)
          s
        end

        def open_way?(_room, ex) = !(ex.expired? || ex.secret? || ex.hidden?)

        def blocked(room, ex, to)
          return :locked if ex.closed?
          return :condition if !ex.requires.empty? && @world.failed_condition(ex, @char, room)
          return :avoid if @options[:avoid] && @avoided.fetch(to.id) { @avoided[to.id] = avoided?(to) }
          return :vehicle unless open?(to) && @vs.fit_problem(@v, ex, to).nil? && (@towed.nil? || @vs.fit_problem(@towed, ex, to).nil?)

          nil
        end

        def open?(room)
          @open.fetch(room.id) do
            ok = @vs.mode_problem(@v, way_into(room)[0], room).nil? && !room.flag?("no_vehicles")
            ts = @sys.engine.territories
            ok &&= ts.permit?(@char, "vehicles", room) if ts.active?
            @open[room.id] = ok
          end
        end

        def dues(room, ex, to)
          list = @tolls.due(room, ex.direction, to, "vehicle", actor: @char).reject { |t| @tolls.exempt?(@char, t) }
          return nil if list.empty?

          list.map { |t| { name: t.name, amount: t["amount"].to_i, currency: @tolls.currency_of(t, room) } }.select { |t| t[:amount].positive? }.then { |l| l.empty? ? nil : l }
        end

        def unit = @options[:mode] == "fast" ? 0.0 : super
      end

      def pace = [config("travel_pace", 0.5).to_f, 0.1].max

      # What is known to be dangerous about a room, in words (nil: nothing).
      def dangers(char, room)
        return nil if dim?(char, room)

        out = []
        env = world.env(room)
        out.concat(Array(env["hazards"]).map { |h| h.tr("_", " ") })
        out << "fighting between players" if !room.flag?("safe") && (room.flag?("pvp") || room.flag?("arena"))
        out << "hostile territory" if hostile?(char, room)
        out.concat(@engine.environs.dangers(char, room)) if @engine.environs.active?
        cond = @engine.environment&.conditions(room)
        out.concat(cond.keys.map { |c| c.tr("_", " ") }) if cond && !cond.empty?
        (area_markers(room.area)[room.id] || []).each { |m| out << m.name if %w[boss elite danger].include?(m.kind) && marker_open?(char, m) } if room.area
        out.empty? ? nil : out.uniq.first(6)
      end

      def hostile?(char, room)
        ts = @engine.territories
        ts.active? && ts.at(room).any? { |h| h.governing? && ts.standing_with(char, h) == "hostile" }
      end

      # The traveller for a character: on foot, or the vehicle or mount they steer.
      def traveller(char, options)
        vs = @engine.vehicles
        v = vs.enabled? && vs.operated_by(char, "steer")
        return Walker.new(self, char, options) if !v || (vs.inside?(char, v) && options[:on_foot])

        Driver.new(self, char, options, v)
      end

      def route_options(mode: nil, avoid: nil, pay: false, on_foot: false)
        m = mode.nil? ? "short" : MODE_WORDS[mode.to_s.downcase]
        raise ValidationError, "A route can be #{MODES.join(', ')}." unless m

        list = Array(avoid).map { |a| a.to_s.downcase }.reject(&:empty?).uniq.first(12)
        { mode: m, avoid: list.empty? ? nil : list, pay: pay ? true : false, on_foot: on_foot ? true : false }
      end

      # Finds a way for `char` to one of `goals` (a room, or several: the
      # nearest) and calls back with (route, error). At once when it is
      # short, else within a few turns of the game loop.
      def request_route(char, goals, options, from: nil, &done)
        goals = Array(goals)
        if @searches.key?(char) # (the newest question counts)
          @searches[char][:stale] = true
        elsif @searches.size >= config("max_searches", 32).to_i
          return done.call(nil, NoRoute.new("Too many routes are being looked for. Try again in a moment.", "busy"))
        end
        token = { stale: false }
        @searches[char] = token
        finish = lambda do |route, err|
          @searches.delete(char) if @searches[char].equal?(token)
          return if token[:stale]

          Log.exception(err, "route for #{char.name}") if err && !err.is_a?(ValidationError)
          err = NoRoute.new("No route could be worked out.") if err && !err.is_a?(ValidationError)
          done.call(route, err)
        end
        @stats[:routes] += 1
        @engine.jobs.start("route #{char.name}", work: -> { find_route(char, goals, options, from: from, token: token) }, done: finish)
        nil
      end

      # The search itself (in a job it hands over the game loop as needed).
      # Raises NoRoute with the reason.
      # token: {stale: true} once nobody waits for the answer any more: the
      # search ends there, so that asking again and again does not pile up.
      def find_route(char, goals, options, from: nil, token: nil)
        goals = Array(goals)
        t = traveller(char, options)
        if (why = t.refusal)
          raise NoRoute.new(why, "vehicle")
        end
        start = from || (t.is_a?(Driver) ? @engine.vehicles.operated_by(char, "steer").room : char.room)
        raise NoRoute, "You are nowhere." unless start

        goals = goals.select { |g| known?(char, g) }
        raise NoRoute.new("You do not know that place.", "unknown") if goals.empty?

        vehicle = t.is_a?(Driver) ? @engine.vehicles.operated_by(char, "steer") : nil
        if goals.include?(start)
          return Route.new(from: start, to: start, mode: options[:mode], steps: [], searched: 0, vehicle: vehicle, version: map_version(char), options: options)
        end
        found = begin
          search(t, start, goals, options, token)
        rescue NoRoute => e
          # (they cannot pay for that way: is there one with lower tolls?)
          raise unless e.kind == "money" && options[:mode] != "frugal"

          t = traveller(char, options)
          search(t, start, goals, options.merge(mode: "frugal"), token)
        end
        found.then do |steps, searched|
          Route.new(from: start, to: steps.last.to, mode: options[:mode], steps: steps, searched: searched, vehicle: vehicle, version: map_version(char), options: options)
        end
      end

      # Weighted search (A* where coordinates allow a safe estimate, else
      # Dijkstra's), at most mapping.route_rooms rooms.
      def search(t, start, goals, options, token = nil)
        limit = config("route_rooms", 20_000).to_i
        want = goals.to_h { |g| [g.id, true] }
        safe = options[:mode] == "safe"
        estimate = estimator(t, goals) unless options[:mode] == "frugal" # (nearer is not cheaper there)
        best = { start.id => 0.0 }
        spent = {} # {room id => {currency => amount}}: tolls on the way there
        came = {}
        done = {}
        heap = World::Spatial::MinHeap.new
        heap.push(estimate ? estimate.call(start) : 0.0, start)
        until heap.empty?
          room = heap.pop
          next if done.key?(room.id)
          return [trace(came, room, t), done.size] if want.key?(room.id)

          done[room.id] = true
          raise NoRoute.new("That is too far to work out in one go. Choose a place on the way.", "limit") if done.size > limit

          if (done.size & 15).zero?
            Jobs.checkpoint
            raise NoRoute.new("Another route was asked for.", "stale") if token && token[:stale]
          end
          g = best[room.id]
          t.each_way(room, done) do |ex, to, seconds, cost, tolls, door, service|
            sums = spent[room.id]
            if tolls
              sums = tolls.each_with_object(sums ? sums.dup : Hash.new(0)) { |x, h| h[x[:currency]] += x[:amount] }
              next t.broke(tolls, to) unless t.affords?(sums)
            end
            danger = safe ? t.dangers(to) : nil # (otherwise only told of: see #trace)
            w = weight(options[:mode], seconds, cost, tolls, danger, t.pace)
            total = g + w
            old = best[to.id]
            next if old && old <= total

            best[to.id] = total
            sums ? spent[to.id] = sums : spent.delete(to.id)
            came[to.id] = [room, Step.new(dir: ex.direction, to: to, seconds: seconds, cost: cost, tolls: tolls, dangers: danger, door: door ? true : nil, service: service)]
            heap.push(estimate ? total + estimate.call(to) : total, to)
          end
          heap.trim { |r| !done.key?(r.id) }
        end
        raise NoRoute.new(no_way(t), %i[toll money].find { |k| t.reasons.key?(k) }&.to_s || "none")
      end

      # What one step weighs in a mode. The small parts only decide between
      # ways that are otherwise equal.
      def weight(mode, seconds, cost, tolls, danger, pace)
        case mode
        when "fast" then seconds
        when "safe" then 1.0 + (danger ? DANGER_STEPS * danger.size : 0) + (seconds * 0.001)
        when "frugal" then 0.001 + (tolls ? tolls.sum { |x| x[:amount] } : 0) # (find_route: when money is short)
        when "economical" then cost + 0.001 + (seconds * 0.0001) + (tolls ? TOLL_COST + (tolls.sum { |x| x[:amount] } * 0.01) : 0)
        else 1.0 + ((seconds - pace).clamp(0, 60) * 0.0001)
        end
      end

      # The distance left, never more than it is: coordinate steps of the
      # longest jump an exit of the space makes. nil: no estimate (Dijkstra).
      def estimator(t, goals)
        unit = t.unit
        return nil unless unit.positive? && goals.size == 1 && (goal = goals.first).coords

        sid = space_id(goal)
        span = world.space_span(sid) or return nil
        gx, gy, gz = goal.coords
        per = unit / span[1]
        lambda do |r|
          c = r.coords
          next 0.0 unless c && space_id(r) == sid

          [(c[0] - gx).abs, (c[1] - gy).abs, (c[2] - gz).abs].max * per
        end
      end

      def trace(came, room, t)
        steps = []
        while (c = came[room.id])
          steps << c[1]
          c[1].dangers ||= t.dangers(c[1].to)
          room = c[0]
        end
        steps.reverse!
      end

      REASONS = { toll: "The only way you know costs a toll or a fare. Add 'pay' to allow it.",
                  locked: "A locked door is in the way.", closed: "You may not enter a place on the way.",
                  condition: "A way there cannot be used now.", service: nil, money: nil,
                  environment: "You cannot get about in a place on the way (water, air or space).", avoid: "What you want to avoid is in the way.",
                  vehicle: "Your vehicle cannot take the way you know." }.freeze

      def no_way(t)
        found = REASONS.keys & t.reasons.keys
        ["You know no way there.", *found.first(2).map { |k| reason_text(t, k) }].join(" ")
      end

      def reason_text(t, why)
        case why
        when :service then t.said
        when :money
          x = t.short.first
          sum = YamiMUD.best_effort("route: fare") { @engine.economy.fmt(x[:currency], x[:amount]) } || x[:amount].to_s
          "You do not carry enough money: #{x[:name]} costs #{sum}."
        else REASONS[why]
        end
      end

      # -- for people and clients --------------------------------------------------------------------

      # {resource id => amount} the moves will take (on foot, as far as the
      # resource system can tell now).
      def resource_use(char, route)
        rpg = @engine.rpg
        return {} if route.vehicle || !rpg.enabled? || !rpg.resources?

        factor = @engine.gear.enabled? ? @engine.gear.move_cost_factor(char) : 1.0
        scale = route.steps.sum { |s| s.cost.positive? ? s.cost : 1.0 } * factor
        YamiMUD.best_effort("route: resources") { rpg.exertion_costs(char, "move", scale) } || {}
      end

      def tolls_text(route)
        eco = @engine.economy
        route.tolls.map { |cur, n| YamiMUD.best_effort("route: toll") { eco.fmt(cur, n) } || "#{n} #{cur}" }.join(" and ")
      end

      # A route for a client: the steps as [direction, room number].
      def route_payload(char, route, id: nil)
        num = ->(r) { @engine.room_num(r) }
        { "id" => id, "to" => num.(route.to), "steps" => route.steps.map { |s| [s.dir, num.(s.to)] }, "name" => label(char, route.to),
          "area" => route.to.area&.name, "from" => num.(route.from), "mode" => route.mode, "rooms" => route.size, "seconds" => route.seconds.round(1),
          "cost" => route.cost.round(1), "use" => resource_use(char, route).to_h { |k, v| [@engine.rpg.defs.resource(k)&.name || k, v.round(1)] },
          "tolls" => route.tolls.empty? ? nil : tolls_text(route), "vehicle" => route.vehicle&.name,
          "dangers" => route.dangers.first(12).map { |r, l| [num.(r), l.join(", ")] } }.reject { |_, v| v.nil? || v == [] || v == {} }.merge("steps" => route.steps.map { |s| [s.dir, num.(s.to)] })
      end
    end

    # "an olive jeep" at the beginning of a sentence
    def self.sentence(name) = name.to_s.sub(/\A(\{\w+\})*[[:lower:]]/) { |m| m[0..-2] + m[-1].upcase }

    # "40 seconds", "3 minutes"
    def self.seconds(n)
      n = n.to_f
      return "#{[n.round, 1].max} second#{'s' unless n.round <= 1}" if n < 90

      m = (n / 60).round
      m < 90 ? "#{m} minutes" : "#{(n / 3600).round(1)} hours"
    end
  end
end
