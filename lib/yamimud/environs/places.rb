# frozen_string_literal: true

module YamiMUD
  module Environs
    # What a place is like (mixed into System): the physical conditions of a
    # room, or of the compartment of a vehicle someone is in.
    #
    # A room's kind of environment is its map layer (docs/MAPPING.md): the ten
    # layers of the map are the ten environments, and a pack may add more of
    # both. Values come, from the weakest to the strongest, from
    #
    #   what is normal < the environment_type < its atmosphere
    #     < what the room inherits and sets itself (World::Inheritance)
    #
    # and inside a vehicle with a hull or life support from the vehicle.
    # What does not change is worked out once per room and kept until the
    # world or a definition changes; weather, time of day and the state of a
    # vehicle are asked anew.
    module Places
      NORMAL = { "temperature" => 15, "pressure" => 1, "oxygen" => 100, "gravity" => 1, "radiation" => 0, "toxicity" => 0, "corrosion" => 0 }.freeze
      LAYER_MEDIA = { "water_surface" => "water", "underwater" => "underwater", "atmosphere" => "air", "orbit" => "space", "space" => "space" }.freeze

      # room, the type's id, its medium, the values, the vehicle whose
      # compartment it is, whether the outside cannot get in.
      class Place
        attr_reader :room, :type, :medium, :env, :vehicle, :cell, :sealed, :own

        def initialize(room:, type:, medium:, env:, own:, vehicle: nil, cell: nil, sealed: false)
          @room = room
          @type = type
          @medium = medium
          @env = env
          @own = own # (what is said of this place itself, not what is normal)
          @vehicle = vehicle
          @cell = cell
          @sealed = sealed
        end

        def [](key) = @env[key]
        def num(key) = @env[key].to_f
        def depth = @medium == "water" ? 0.0 : @env["water_depth"].to_f
        def altitude = @env["elevation"].to_f
        def water? = @medium == "water" || @medium == "underwater"
        def flooded? = @cell ? @cell["w"].to_f >= FLOODED : false

        def with(**changes)
          self.class.new(**{ room: @room, type: @type, medium: @medium, env: @env, own: @own, vehicle: @vehicle, cell: @cell, sealed: @sealed }.merge(changes))
        end
      end

      FLOODED = 90.0

      # The place an actor is in: the room, or the closed cabin of what they
      # sit in.
      def place_of(actor)
        room = actor.room or return nil
        v = seat(actor)
        return felt(actor, cabin(v)) if v && enclosed?(actor, v)

        place = felt(actor, at(room))
        # (on a raft one is on the water, not in it)
        v && place.medium == "water" ? place.with(medium: "ground") : place
      end

      # The conditions of a room now.
      def at(room)
        return nil unless room

        v = vessel_of_room(room)
        return compartment(v, room) if v

        return plain(room) if ordinary?(room)

        still = still(room)
        return still unless world.environment && !still["indoors"] && !still.sealed

        outdoors(still)
      end

      # As the map has it, whether environments apply to its area or not.
      def truly(room) = ordinary?(room) ? still(room) : at(room)

      # A room of an area that is not concerned (Apart).
      def plain(room)
        @plain[room.id] ||= Place.new(room: room, type: "surface", medium: "ground", env: NORMAL.merge("indoors" => true), own: {}, sealed: false)
      end

      # The part that neither weather nor time changes.
      def still(room)
        hit = @still[room.id]
        return hit if hit

        @still.clear if @still.size > 50_000
        @still[room.id] = make_still(room)
      end

      def make_still(room)
        layer = @engine.mapping.layer_id(room)
        type = @defs.type(layer)
        own = world.env(room)
        base = type&.[]("env") || {}
        gas = @defs.atmosphere(own["atmosphere"] || base["atmosphere"])
        env = NORMAL.merge(base)
        env.merge!(gas["env"]) if gas && gas["env"]
        env["composition"] = gas["composition"] if gas && gas["composition"]
        env.merge!(own)
        env["atmosphere"] = gas.id if gas
        medium = type&.[]("medium") || LAYER_MEDIA[layer] || "ground"
        env["temperature"] = (own.key?("temperature") ? own["temperature"] : env["temperature"]).to_f + own["temperature_modifier"].to_f
        # (deep water presses, unless the builder gave the pressure)
        if medium == "underwater" && !own.key?("pressure")
          env["pressure"] = (env["pressure"].to_f + (env["water_depth"].to_f * policy("pressure_per_meter").to_f * env["gravity"].to_f)).round(2)
        end
        Place.new(room: room, type: layer, medium: medium, env: env.freeze, own: own, sealed: type&.[]("sealed") == true)
      end

      # Under the open sky: the climate's temperature, the weather's wind and waves.
      def outdoors(place)
        room = place.room
        service = world.environment
        return place unless service.simulated?(room)

        env = nil
        if place.own.key?("climate")
          base = place.own.key?("temperature") ? place.own["temperature"].to_f : 15.0
          shift = service.temperature(room) - base - place.own["temperature_modifier"].to_f
          env = place.env.merge("temperature" => (place["temperature"].to_f + shift).round(1)) unless shift.zero?
        end
        state = service.weather(room)
        if (more = policy("weather")[state]) && place.medium != "underwater" && place.medium != "space"
          env ||= place.env.dup
          dir, speed = flow(env["wind"])
          env["wind"] = [dir, (speed + more["wind"].to_f).round].compact.join(" ") if more["wind"]
          env["waves"] = env["waves"].to_f + more["waves"].to_f if more["waves"] && place.medium == "water"
        end
        env ? place.with(env: env.freeze) : place
      end

      # "north 2" => ["north", 2.0]; "3" => [nil, 3.0]; "north" => ["north", 1.0]
      def flow(text)
        return STILL if text.nil?

        memo = (@flows ||= {})
        memo.clear if memo.size > 2000
        memo[text] ||= read_flow(text)
      end
      STILL = [nil, 0.0].freeze

      def read_flow(text)
        words = text.to_s.downcase.split(/[\s,]+/)
        n = words.find { |w| w.match?(/\A\d+(\.\d+)?\z/) }
        dir = words.map { |w| Directions.normalize(w) }.find { |w| Directions::REVERSE.key?(w) }
        [dir, n ? n.to_f : (dir ? 1.0 : 0.0)].freeze
      end

      def current(place) = place.water? ? flow(place["current"]) : [nil, 0.0]
      def wind(place) = place.medium == "space" || place.medium == "underwater" ? [nil, 0.0] : flow(place["wind"])

      # What there is to breathe: ["air", 0..1 of normal], ["water", ..] or nil.
      def breath_of(place)
        case place.medium
        when "space" then nil
        when "underwater" then ["water", place.own.key?("oxygen") || place.cell ? place.num("oxygen") / 100.0 : 1.0]
        else
          return nil if place.num("pressure") < 0.05

          gas = @defs.atmosphere(place["atmosphere"])
          [gas&.[]("breath") || "air", place.num("oxygen") / 100.0 * [place.num("pressure"), 1.0].min]
        end
      end

      # How a gravity feels: its profile, or numbers without one.
      def gravity_of(place) = @defs.gravity(place.num("gravity"))

      # A value of a place for a condition of a definition.
      def measure(place, key)
        case key
        when "depth", "water_depth" then place.water? || place.cell ? place["water_depth"].to_f : 0.0
        when "altitude" then place.altitude
        when "wind" then wind(place)[1]
        when "current" then current(place)[1]
        else place[key]
        end
      end

      # Do these conditions ({"temperature" => {"below" => 0}, "medium" => "water"}) hold here?
      def conditions_met?(cond, place, breathing: nil)
        cond.all? do |key, want|
          case key
          when "medium" then Array(want).include?(place.medium)
          when "types" then Array(want).include?(place.type)
          when "breathing" then breathing.nil? || (%i[natural thin supply].include?(breathing) == want)
          when "thin" then breathing.nil? || (breathing == :thin) == want
          when "inhaled" then breathing.nil? || (%i[natural thin].include?(breathing) == want)
          when "event" then false # (only what happens brings it: coming up too fast)
          else
            v = measure(place, key)
            if want.is_a?(Hash)
              next false if v.nil?

              (want["above"].nil? || v.to_f > want["above"].to_f) && (want["below"].nil? || v.to_f < want["below"].to_f)
            else v == want
            end
          end
        end
      end

      def forget_places! = @still.clear
    end
  end
end
