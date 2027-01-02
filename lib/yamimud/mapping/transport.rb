# frozen_string_literal: true

module YamiMUD
  module Mapping
    # Transport services: ferries, trains, lifts, launches, portals (mixed
    # into Mapping::System). A service runs between rooms ("stops") over
    # ordinary exits that builders made, all with the same name (exit:, by
    # default the kind: "ferry"). It adds to them:
    #
    #   every, boarding, offset  the timetable: one departure every so many
    #                            seconds, boarded only in the first
    #                            `boarding` of them. None: whenever one likes.
    #   duration                 how long the crossing takes (else the exits')
    #   capacity                 how many get onto one departure
    #   fare, currency, treasury, exempt   what it costs, charged as a toll is
    #   requires                 who may use it (the exits' condition syntax)
    #   movement                 how one may come: "foot" (the default), the
    #                            movement modes of mounts and vehicles, "any"
    #
    # The crossing itself is a move like any other: World#plan_move checks
    # it, :before_move vetoes and charges it, timed travel carries it out. So
    # a fare is paid once, after everything else has been allowed. A crossing
    # that is broken off (a restart, a blow) leaves the passenger at the stop,
    # who need not pay again there (#boarded).
    #
    # Moving vehicles that carry passengers are the vehicle system's
    # (docs/VEHICLES.md); a service may be named after one.
    module Transport
      class Service
        attr_reader :defn

        def initialize(defn)
          @defn = defn
        end

        def id = @defn.id
        def name = @defn.name
        def [](key) = @defn[key]
        def kind = @defn["kind"]
        def exit = @defn["exit"]
        def stops = @defn["stops"]
        def every = @defn["every"].to_f
        def boarding = (@defn["boarding"] || (every / 2)).to_f
        def scheduled? = every.positive?
        def fare = @defn["fare"].to_i

        # On foot, or in a vehicle that moves by this mode?
        def takes?(mode = "foot")
          list = @defn["movement"]
          return mode == "foot" if list.nil? || list.empty?

          list.include?("any") || list.include?(mode.to_s)
        end

        # Where the service goes from a stop: the next one, or both ways on a
        # line that does not run in a loop.
        def next_stops(room_id)
          out = []
          stops.each_with_index do |s, i|
            next unless s == room_id

            out << (stops[i + 1] || (@defn["loop"] ? stops.first : nil))
            out << stops[i - 1] if i.positive? && !@defn["loop"]
          end
          out.compact.uniq - [room_id]
        end

        # Seconds until it can be boarded at `t` (0: now).
        def wait(t)
          return 0.0 unless scheduled?

          at = (t - @defn["offset"].to_f) % every
          at < boarding ? 0.0 : every - at
        end

        def departure(t) = scheduled? ? ((t - @defn["offset"].to_f) / every).floor : nil
      end

      def services = (@services ||= @defs.all("transport_service").values.map { |d| Service.new(d) })

      # {"room id>exit" => Service}
      def service_index
        @service_index ||= services.each_with_object({}) { |s, h| s.stops.uniq.each { |r| h["#{r}>#{s.exit}"] ||= s } }
      end

      def service_for(room, dir) = service_index["#{room.id}>#{dir}"]

      def clock = @clock ? @clock.call : Time.now.to_f
      attr_writer :clock # (tests)

      # Why a service does not take someone, however long they wait (nil: it
      # does). mode: how they come. The one place that says so: routes leave
      # such a service out, travel and the autopilot ask again at the stop,
      # and boarding refuses.
      def service_refusal(actor, service, room, mode: "foot")
        unless service.takes?(mode)
          return mode == "foot" ? "#{service.name} takes nobody on foot." : "#{service.name} does not take you in or on that. Get off first."
        end
        return nil unless service["requires"] && (cond = world.unmet_requirement(service["requires"], actor, room))

        "#{service.name} does not take you: #{condition_words(cond)}."
      end

      # An unmet condition ("item:vale:pass") for players, without the names
      # builders use.
      def condition_words(cond)
        m = Exit::CONDITION.match(cond.to_s) or return "you do not meet its conditions"
        no = m[:neg] ? true : false
        value = m[:value].tr("_", " ")
        case m[:kind]
        when "item"
          name = (pr = world.prototype(m[:value])) ? ANSI.strip(pr.name.to_s) : "something you do not have"
          no ? "you may not carry #{name}" : "you need #{name}"
        when "time" then no ? "it does not run at this time (#{value})" : "it runs only at #{value}"
        when "season" then no ? "it does not run in #{value}" : "it runs only in #{value}"
        when "weather" then no ? "it does not run in this weather (#{value})" : "it runs only in this weather: #{value}"
        else "you do not meet its conditions"
        end
      end

      # Seconds until one can get on here (0: now): the next departure, or the
      # one after when this one is full.
      def boarding_wait(service, room, at: clock)
        wait = service.wait(at)
        return wait if wait.positive? || !full?(service, room, at)

        service.every - ((at - service["offset"].to_f) % service.every)
      end

      def full?(service, room, at = clock)
        cap = service["capacity"].to_i
        return false unless cap.positive? && service.scheduled?

        used = @boarded[[service.id, room.id]]
        used && used[0] == service.departure(at) && used[1] >= cap ? true : false
      end

      # Why someone cannot get on now (nil: they can). mode: how they come.
      def boarding_problem(actor, service, room, at: clock, mode: "foot")
        why = service_refusal(actor, service, room, mode: mode) and return why

        wait = boarding_wait(service, room, at: at)
        return nil unless wait.positive?

        "#{service.name} is #{full?(service, room, at) ? 'full' : 'not here'}. The next one leaves in #{Mapping.seconds(wait)}."
      end

      # :before_move, before what is charged (tolls come last).
      def boarding(e)
        return if e.cancelled? || e[:exit].nil? || service_index.empty?

        s = service_for(e[:from], e[:exit].direction) or return
        # (the crossing has begun: World checks the way again on arrival, not this)
        why = boarding_problem(e[:actor], s, e[:from])
        e.cancel!(why) if why
      end

      # :vehicle_departing, the same for vehicles and mounts.
      def vehicle_boarding(e)
        return if e.cancelled? || service_index.empty?

        plan = e[:plan]
        s = service_for(plan.from, plan.exit.direction) or return
        why = boarding_problem(passenger_of(e), s, plan.from, mode: vehicle_mode(e[:vehicle]))
        e.cancel!(why) if why
      end

      # Who a service's conditions are asked of when a vehicle comes: whoever
      # drives it or sent it, else who sits at its controls, else itself.
      def passenger_of(e)
        v = e[:vehicle]
        [e[:by], e[:ordered_by], @engine.vehicles.controller(v)].find { |x| x.is_a?(Actor) } || v
      end

      def vehicle_mode(v) = @engine.vehicles.current_mode(v).to_s

      # The move was made or has begun: a place on this departure is taken.
      # A fare paid for a crossing that takes time is remembered until they are
      # across: if it is broken off, they need not pay again at this stop.
      def boarded(from, exit, actor = nil)
        s = service_for(from, exit.direction) or return
        update_personal(actor) { |d| d["crossing"] = "#{s.id}>#{from.id}" } if s.fare.positive? && actor.is_a?(Character) && crossing_seconds(from, exit).to_f.positive?
        return unless s["capacity"].to_i.positive? && s.scheduled?

        dep = s.departure(clock)
        used = @boarded[[s.id, from.id]]
        @boarded[[s.id, from.id]] = used && used[0] == dep ? [dep, used[1] + 1] : [dep, 1]
      end

      # A service's crossing time replaces the exit's own.
      def crossing_seconds(room, ex)
        return nil if service_index.empty?

        s = service_for(room, ex.direction)
        s && s["duration"] ? s["duration"].to_f : nil
      end

      FARE_FIELDS = %w[currency treasury].freeze

      # Fares are a source of tolls: same purse, same ledger, same receipts.
      def fares(actor, from, to, how)
        return nil if service_index.empty?

        s = services.find { |x| x.fare.positive? && x.stops.include?(from.id) && x.next_stops(from.id).include?(to.id) } or return nil
        ex = from.get_exit(s.exit)
        return nil unless ex && ex.to == to.id
        return nil if s["exempt"] && world.unmet_requirement(s["exempt"], actor, from).nil?
        return nil if actor.is_a?(Character) && personal(actor)["crossing"] == "#{s.id}>#{from.id}"

        [Economy::Tolls::SourceToll.new("service:#{s.id}", s.name, { "amount" => s.fare, "per" => how.to_s }.merge(s.defn.data.slice(*FARE_FIELDS)))]
      end

      # Across: the fare is used up (see #boarded).
      def crossed(char)
        update_personal(char) { |d| d.delete("crossing") } if personal(char)["crossing"]
      end

      # The services a character knows of: those with a stop on their map that
      # they are allowed to use. Stops they do not know are only counted.
      def known_services(char)
        services.filter_map do |s|
          known = s.stops.map { |id| (r = world.room(id)) && known?(char, r) ? r : nil }
          next if known.none?

          first = known.compact.first
          next if s["requires"] && world.unmet_requirement(s["requires"], char, first)

          { service: s, stops: known }
        end
      end

      def services_payload(char)
        t = clock
        { "services" => known_services(char).map do |h|
          s = h[:service]
          { "id" => s.id, "name" => s.name, "kind" => s.kind, "exit" => s.exit, "loop" => s["loop"] ? true : nil,
            "stops" => h[:stops].map { |r| r ? { "n" => @engine.room_num(r), "m" => label(char, r), "a" => r.area&.key } : 0 },
            "every" => s.scheduled? ? s.every : nil, "boarding" => s.scheduled? ? s.boarding : nil, "wait" => s.scheduled? ? s.wait(t).round(1) : nil,
            "duration" => s["duration"], "capacity" => s["capacity"], "movement" => s["movement"]&.join(", "),
            "fare" => s.fare.positive? ? fare_text(char, s) : nil, "about" => s["description"] }.compact
        end }
      end

      def fare_text(char, service)
        eco = @engine.economy
        YamiMUD.best_effort("map: fare") { eco.fmt((service["currency"] || eco.default_currency(char.room)).to_s, service.fare) } || service.fare.to_s
      end
    end
  end
end
