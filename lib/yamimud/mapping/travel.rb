# frozen_string_literal: true

module YamiMUD
  module Mapping
    # Automatic travel (mixed into Mapping::System): walks a route the
    # player asked for, one ordinary movement command at a time, and lets
    # the vehicle framework's autopilot drive one.
    #
    # * Each step is the command "go <exit>", run through the dispatcher as
    #   if typed: doors, terrain, stamina, load, capacity, tolls, territory
    #   and property rules and every pack's veto apply. Nothing is skipped
    #   and nobody is put anywhere. Closed doors are opened with "open" (and
    #   "unlock", with the key in hand).
    # * The next step is made only from the room the last one was to lead to.
    #   One task per traveller, and a step is forgotten once it is tried: it
    #   cannot be made twice.
    # * It pauses for a fight, a stun, a refusal, a way that has changed, a
    #   lost connection, and as soon as the player moves by hand. "travel
    #   resume" works the way out anew from where the character is.
    # * Tolls and fares are paid only when the player said so ("pay"), and
    #   only up to what the route said they come to.
    #
    # What is saved is where the journey goes, never a step: after a restart,
    # a crash or a copyover it is paused, and nothing is walked again.
    module Travel
      # Commands that take the reins: the journey pauses before they run.
      MANUAL = %w[movement vehicles combat].freeze
      NOT_MANUAL = %w[open close lock unlock search exits sensors crew cargo components diagnostics map route travel vehicle].freeze
      REPLANS = 5
      KEEP_WALKING = 1.0 # seconds between looks at a step that takes time

      class Journey
        attr_accessor :char, :stops, :options, :name, :state, :route, :index, :task, :why, :paid, :budget, :replans, :vehicle, :stepping, :total, :started,
                      :at, :waiting, :told, :changed

        def initialize(char, stops, options, name)
          @char = char
          @stops = stops
          @options = options
          @name = name
          @state = :planning
          @index = 0
          @paid = Hash.new(0)
          @budget = Hash.new(0)
          @replans = 0
          @total = 0
        end

        def active? = %i[planning walking driving].include?(@state)
        def left = @route ? @route.size - @index : 0
        # (the last stop; the nearest of several until a route is found)
        def to = Array(@stops.last).first
        def next_step = @route&.steps&.[](@index)
      end

      def journey(char) = @journeys[char]
      def travelling?(char) = @journeys[char]&.active? || false

      # Sets off to a room, or through several (a saved route). `name`: what
      # the player called it.
      def travel!(char, stops, options, name: nil)
        stops = Array(stops)
        cannot_travel!(char)
        j = Journey.new(char, stops, options, name || label(char, Array(stops.last).first))
        @journeys[char]&.task&.cancel!
        halt_vehicle(@journeys[char])
        @journeys[char] = j
        plan_leg(j, first: true)
        j
      end

      def cannot_travel!(char)
        raise ValidationError, "You cannot travel during a fight." if @engine.combat.enabled? && @engine.combat.engaged?(char)
        raise ValidationError, "You are in no state to travel." if @engine.combat.enabled? && @engine.combat.helpless?(char)
        raise ValidationError, "You are nowhere." unless char.room
      end

      def plan_leg(j, first: false)
        j.state = :planning
        goal = j.stops.first
        request_route(j.char, goal, j.options) do |route, err|
          next unless @journeys[j.char].equal?(j) && j.state == :planning

          if err
            tell(j, "{yellow}#{err.message}{x}")
            first ? finish(j, :none) : pause(j, "there is no way on", quiet: true)
          else
            begin_leg(j, route, first)
          end
        end
      end

      def begin_leg(j, route, first)
        j.route = route
        j.stops[0] = route.to
        j.index = 0
        j.vehicle = route.vehicle
        j.total = route.size
        if route.empty?
          return next_leg(j)
        end
        route.tolls.each { |cur, n| j.budget[cur] = [j.budget[cur], j.paid[cur] + n].max } if first || j.replans.zero?
        remember(j)
        if first
          words = "#{route.size} room#{'s' unless route.size == 1}, about #{Mapping.seconds(route.seconds)}"
          how = j.vehicle ? "#{Mapping.sentence(j.vehicle.name)} sets off" : "You set off"
          tell(j, "{green}#{how} for #{j.name}: #{words}.#{" Tolls: #{tolls_text(route)}." unless route.tolls.empty?} Type 'travel stop' to stop.{x}")
          @engine.events.publish(:travel_started, character: j.char, to: j.to, rooms: route.size, mode: route.mode)
        end
        j.vehicle ? drive(j) : walk(j)
      end

      # -- on foot ---------------------------------------------------------------------------------

      def walk(j)
        j.state = :walking
        j.at = j.route.from
        changed_travel(j)
        later(j, 0.05) { step(j) }
      end

      def later(j, seconds, &work)
        j.task&.cancel!
        j.task = @engine.scheduler.after(seconds, owner: j.char, name: "travel of #{j.char.name}") do
          j.task = nil
          YamiMUD.best_effort("travel") { work.call } if @journeys[j.char].equal?(j) && j.state == :walking
        end
      end

      def step(j)
        char = j.char
        return pause(j, "your connection was lost", quiet: true) unless char.session && char.world
        return later(j, KEEP_WALKING) { step(j) } if world.travelling?(char) # (a step that takes time)
        return if advance(j) == :done
        return pause(j, "you are in a fight") if @engine.combat.enabled? && @engine.combat.engaged?(char)
        return pause(j, "you cannot move") if @engine.combat.enabled? && @engine.combat.helpless?(char)
        return pause(j, "you are no longer on the way") unless char.room.equal?(j.at)
        return later(j, 0.5) { step(j) } if char.fighter&.busy?

        s = j.next_step
        ex = char.room.get_exit(s.dir)
        # (a locked door is tried: they may have found the key)
        return replan(j) unless [nil, :locked].include?(traveller(char, j.options.merge(on_foot: true)).changed(char.room, s.dir, s.to))
        return if wait_for(j, char.room, ex)
        return unless authorised(j, char.room, s, ex)

        ex.closed? ? open_door(j, ex) : go(j, s)
      end

      # Was the last step's room reached? Then the next one's turn.
      def advance(j)
        s = j.next_step or return :done
        return unless j.waiting && j.char.room.equal?(s.to)

        j.waiting = false
        j.index += 1
        j.at = s.to
        changed_travel(j)
        return unless j.left.zero?

        next_leg(j)
        :done
      end

      def next_leg(j)
        j.stops.shift if j.stops.size > 1
        if j.route.to.equal?(j.to) && j.stops.size == 1
          tell(j, "{green}You have arrived at #{j.name}.{x}")
          @engine.events.publish(:travel_finished, character: j.char, to: j.to)
          return finish(j, :arrived)
        end
        remember(j)
        plan_leg(j)
      end

      def go(j, s)
        before = j.char.room
        j.waiting = true
        run(j, "go #{s.dir}")
        return unless @journeys[j.char].equal?(j) && j.state == :walking

        if j.char.room.equal?(s.to)
          return if advance(j) == :done

          later(j, pace) { step(j) }
        elsif world.travelling?(j.char)
          later(j, KEEP_WALKING) { step(j) }
        elsif j.char.room.equal?(before)
          j.waiting = false
          pause(j, "the way was refused")
        else
          pause(j, "you are no longer on the way")
        end
      end

      def open_door(j, ex)
        run(j, "unlock #{ex.direction}") if ex.locked?
        run(j, "open #{ex.direction}") unless ex.locked?
        return unless @journeys[j.char].equal?(j) && j.state == :walking

        ex.closed? ? pause(j, "the #{ex.name} is closed") : later(j, pace) { step(j) }
      end

      # A command, as if the player had typed it.
      def run(j, line)
        j.stepping = true
        @engine.dispatcher.dispatch(j.char.session, line)
      ensure
        j.stepping = false
      end

      # Waits for a ferry that is not here (told once).
      def wait_for(j, room, ex)
        s = service_for(room, ex.direction) or return false
        wait = boarding_wait(s, room)
        return false unless wait.positive?

        tell(j, "You wait for #{s.name}. It leaves in #{Mapping.seconds(wait)}.")
        later(j, wait + 0.1) { step(j) }
        true
      end

      # What the next step costs in tolls and fares, against what the player
      # allowed. True: go on.
      def authorised(j, room, s, _ex)
        due = traveller(j.char, j.options).dues(room, room.get_exit(s.dir), s.to)
        return true if within_budget?(j, due)

        names = due.map { |t| t[:name] }.uniq.join(" and ")
        pause(j, j.options[:pay] ? "#{names} costs more than you allowed" : "#{names} wants to be paid")
        false
      end

      def within_budget?(j, due)
        return true if due.nil? || due.empty?
        return false unless j.options[:pay]

        due.group_by { |t| t[:currency] }.all? { |cur, l| j.paid[cur] + l.sum { |t| t[:amount] } <= j.budget[cur] }
      end

      # The way changed (a door gone, an exit expired, a permission taken
      # back): another one, a few times; then the player decides.
      def replan(j)
        j.replans += 1
        return pause(j, "the way keeps changing") if j.replans > REPLANS

        j.task&.cancel!
        tell(j, "{yellow}The way has changed. Looking for another one.{x}")
        plan_leg(j)
      end

      # -- in a vehicle --------------------------------------------------------------------------------

      def drive(j)
        j.state = :driving
        changed_travel(j)
        @engine.vehicles.follow_route(j.vehicle, j.route.directions, j.route.to, by: j.char, rooms: j.route.rooms)
      rescue ValidationError => e
        tell(j, "{yellow}#{e.message}{x}")
        pause(j, "#{j.vehicle.name} cannot go on", quiet: true)
      end

      def halt_vehicle(j)
        return unless j&.state == :driving && j.vehicle&.world && @engine.vehicles.navigating?(j.vehicle)

        @engine.vehicles.stop_route(j.vehicle)
        @engine.vehicles.mark(j.vehicle)
      end

      def journey_of_vehicle(v) = @journeys.each_value.find { |j| j.state == :driving && j.vehicle.equal?(v) }

      def vehicle_moved(v, to)
        j = journey_of_vehicle(v) or return
        s = j.next_step
        unless s && s.to.equal?(to)
          # (it was towed or taken somewhere else)
          return pause(j, "#{j.vehicle.name} is no longer on the way")
        end
        j.index += 1
        changed_travel(j)
      end

      def vehicle_arrived(v)
        j = journey_of_vehicle(v) or return
        next_leg(j)
      end

      # The autopilot cannot make the next step. It waits for a ferry; when the
      # way is not what it was, another one is looked for. e.cancel!: seen to.
      def vehicle_gave_up(e)
        j = journey_of_vehicle(e[:vehicle]) or return
        why = e[:reason]
        if why == Vehicles::System::ELSEWHERE
          e.cancel!
          return pause(j, "#{j.vehicle.name} is no longer on the way")
        end
        return e.cancel! if wait_aboard(j)

        if j.changed || why == Vehicles::System::CHANGED || way_changed(j)
          j.changed = nil
          e.cancel!
          return replan(j)
        end
        pause(j, why.to_s.empty? ? "the autopilot gave up" : why.to_s.sub(/\.\z/, ""), quiet: true)
      end

      # At a stop, before the ferry is there: the vehicle waits for it.
      def wait_aboard(j)
        s = j.next_step&.service
        return false unless s && j.vehicle.room && service_refusal(j.char, s, j.vehicle.room, mode: vehicle_mode(j.vehicle)).nil?
        return false if traveller(j.char, j.options).changed(j.vehicle.room, j.next_step.dir, j.next_step.to)

        wait = boarding_wait(s, j.vehicle.room)
        return false unless wait.positive?

        tell(j, "You wait for #{s.name}. It leaves in #{Mapping.seconds(wait)}.")
        j.state = :planning
        j.task = @engine.scheduler.after(wait + 0.2, owner: j.char, name: "travel of #{j.char.name}") do
          j.task = nil
          plan_leg(j) if @journeys[j.char].equal?(j) && j.state == :planning
        end
        changed_travel(j)
        true
      end

      # Why the next step of a vehicle on a journey is not what it was planned
      # as (nil: it is): asked anew before each one, by the same rules as the
      # route itself: where the exit leads, whether that room is still on the
      # traveler's map, what they want to avoid, what the vehicle can do now.
      def way_changed(j)
        s = j.next_step
        room = j.vehicle&.room or return :changed
        s ? traveller(j.char, j.options).changed(room, s.dir, s.to) : :changed
      end

      # First of all, before a place is taken or anything is paid.
      def vehicle_checks(e)
        j = journey_of_vehicle(e[:vehicle]) or return
        s = j.next_step
        return if s && e[:plan].to.equal?(s.to) && e[:plan].exit.direction == s.dir && way_changed(j).nil?

        j.changed = true
        e.cancel!(Vehicles::System::CHANGED)
      end

      # A toll on the autopilot's way that was not allowed: it stops there.
      def vehicle_departing(e)
        j = journey_of_vehicle(e[:vehicle]) or return
        plan = e[:plan]
        due = traveller(j.char, j.options).dues(plan.from, plan.exit, plan.to)
        e.cancel!("#{due.map { |t| t[:name] }.uniq.join(' and ')} wants to be paid, which you did not allow.") unless within_budget?(j, due)
      end

      # What tolls took while they travelled (economy_toll_paid).
      def toll_paid(actor, currency, amount)
        j = @journeys[actor]
        j.paid[currency.to_s] += amount.to_i if j&.active?
      end

      # -- pausing, going on, stopping --------------------------------------------------------------------

      def pause(j, why, quiet: false)
        return if j.state == :paused

        j.task&.cancel!
        j.task = nil
        halt_vehicle(j)
        j.state = :paused
        j.waiting = false
        j.why = why
        tell(j, "{yellow}You stop on the way to #{j.name}: #{why}. Type 'travel resume' to go on.{x}") unless quiet
        remember(j)
        changed_travel(j)
        @engine.events.publish(:travel_paused, character: j.char, to: j.to, reason: why)
      end

      def pause_travel!(char)
        j = @journeys[char]
        raise ValidationError, "You are not traveling." unless j&.active?

        pause(j, "you paused", quiet: true)
        j
      end

      def resume_travel!(char)
        j = @journeys[char] || recall(char) or raise ValidationError, "You have no journey to go on with."
        raise ValidationError, "You are on your way already." if j.active?

        cannot_travel!(char)
        stops = j.stops.map { |r| Array(r).first }.select { |r| r.world && known?(char, r) }
        if stops.empty?
          finish(j, :none)
          raise ValidationError, "You no longer know the way to #{j.name}."
        end
        j.stops = stops
        j.replans = 0
        @journeys[char] = j
        plan_leg(j, first: true)
        j
      end

      def stop_travel!(char)
        j = @journeys[char] || recall(char) or raise ValidationError, "You are not traveling."
        halt_vehicle(j)
        finish(j, :stopped)
        @engine.events.publish(:travel_stopped, character: char, to: j.to)
        j
      end

      def finish(j, how)
        j.task&.cancel!
        j.task = nil
        j.state = how
        @journeys.delete(j.char) if @journeys[j.char].equal?(j)
        forget_journey(j.char)
        changed_travel(j)
      end

      # -- what is kept -----------------------------------------------------------------------------------

      # Where it goes and on what terms: enough to begin again, nothing about
      # how far it has come.
      def remember(j)
        data = { "to" => j.stops.map { |r| Array(r).first.id }, "name" => j.name, "mode" => j.options[:mode], "avoid" => j.options[:avoid], "pay" => j.options[:pay] ? true : nil }.compact
        return if personal(j.char)["journey"] == data

        update_personal(j.char) { |d| d["journey"] = data }
      end

      def forget_journey(char)
        update_personal(char) { |d| d.delete("journey") } if personal(char)["journey"]
      end

      # The journey a character was on when they were last here, paused.
      def recall(char)
        h = personal(char)["journey"] or return nil
        stops = Array(h["to"]).filter_map { |id| world.room(id) }
        return nil if stops.empty?

        j = Journey.new(char, stops, route_options(mode: h["mode"], avoid: h["avoid"], pay: h["pay"]), h["name"].to_s)
        j.state = :paused
        j.why = "you left"
        @journeys[char] = j
      end

      # Back in the game (login, reconnection, copyover): told, not taken.
      def welcome_back(char)
        j = @journeys[char] || recall(char) or return
        return if j.active?

        char.send_text("{dim}You were on your way to #{j.name}. Type 'travel resume' to go on or 'travel stop' to forget it.{x}")
        changed_travel(j)
      end

      # -- what else happens meanwhile ---------------------------------------------------------------------

      def command_typed(e)
        j = @journeys[e[:actor]]
        return if j.nil? || j.stepping || !j.active?

        cmd = e[:ctx]&.command or return
        return if NOT_MANUAL.include?(cmd.name) || !MANUAL.include?(cmd.category.to_s)

        pause(j, "you took over")
      end

      def tell(j, text) = j.char.send_text(text)

      # The rooms ahead go to a client once per route (and again when a long
      # one has more than was told): the rest is how many are left.
      def changed_travel(j)
        more = j.active? && j.route && (j.told.nil? || !j.told[0].equal?(j.route) || (j.told[1] < j.route.size && j.index > j.told[1] - 50))
        travel_changed(j.char, steps: more ? true : false)
      end

      # For clients: {state, to, name, left, total, mode, why, vehicle,
      # seconds, steps: [[direction, room number], ...]}.
      def travel_payload(char, steps: true)
        j = @journeys[char] or return { "state" => "none" }
        rest = steps && j.route && j.active? ? j.route.steps.drop(j.index).first(MAX_SENT_STEPS) : []
        j.told = [j.route, j.index + rest.size] if rest.any?
        { "state" => j.state.to_s, "to" => @engine.room_num(j.to), "name" => j.name, "left" => j.left, "total" => j.total, "mode" => j.options[:mode],
          "why" => j.state == :paused ? j.why : nil, "vehicle" => j.vehicle&.name,
          "seconds" => j.active? && j.route ? j.route.steps.drop(j.index).sum(&:seconds).round : nil,
          "steps" => rest.any? ? rest.map { |s| [s.dir, @engine.room_num(s.to)] } : nil }.compact
      end

      MAX_SENT_STEPS = 400

      def travel_status(char)
        j = @journeys[char] || recall(char) or return "You are not traveling."
        case j.state
        when :planning then "You are looking for the way to #{j.name}."
        when :paused then "Your journey to #{j.name} is paused: #{j.why}. Type 'travel resume' to go on."
        else
          s = j.next_step
          "You are traveling to #{j.name}#{" in #{j.vehicle.name}" if j.vehicle}: #{j.left} of #{j.total} rooms to go, about " \
            "#{Mapping.seconds(j.route.steps.drop(j.index).sum(&:seconds))}.#{" Next: #{s.dir} to #{label(char, s.to)}." if s}"
        end
      end
    end
  end
end
