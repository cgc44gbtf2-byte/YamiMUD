# frozen_string_literal: true

module YamiMUD
  module Mapping
    # Maps and navigation (engine.mapping; docs/MAPPING.md).
    #
    #   Knowledge  what a character knows: asked by everything here
    #   Spaces     map spaces, layers, floors and the hierarchy above areas
    #   Layout     where rooms go when they have no coordinates
    #   Markers    what stands where
    #   Overlays   terrain, weather, dangers, territories... laid over a map
    #   Transport  ferries, trains and lifts that run between rooms
    #   Personal   a character's own markers, notes, bookmarks, routes
    #   Routes     finding a way (bounded, in slices)
    #   Travel     walking or driving it, by ordinary moves
    #   Places     finding a place by name
    #   Protocol   Yami.Map.* GMCP; the web client's Yami.UI.* messages use it
    #   Text       what the map, route and travel commands say
    #
    # The system keeps no copy of the world: caches are per area or per
    # character, are made when first asked for, and are dropped when what
    # they were made from changes (area.def_version, geo_version, the
    # definitions' version, the character's own knowledge).
    class System
      include Spaces
      include Knowledge
      include Personal
      include Markers
      include Transport
      include Overlays
      include Routes
      include Travel
      include Places
      include Protocol
      include Text

      OWNER = :mapping
      # Layouts are kept for so many (character, area) pairs, the last used.
      MAX_LAYOUTS = 128

      attr_reader :engine, :defs, :version, :stats

      def initialize(engine)
        @engine = engine
        @version = 0
        @stats = Hash.new(0)
        @learned = {}.compare_by_identity
        @impassable = {}.compare_by_identity
        @journeys = {}.compare_by_identity
        @searches = {}.compare_by_identity
        @watchers = {}.compare_by_identity
        @boarded = {}
        @layouts = {}
        reset_caches!
        @defs = Registry.new(nil, nil)
      end

      def world = @engine.world

      def config(key, default = nil)
        v = @engine.config["mapping.#{key}"]
        v.nil? ? default : v
      end

      def problems = @defs.problems

      # -- definitions -------------------------------------------------------------------------------

      def rebuild!
        before = space_environments
        @defs = Registry.new(@engine.content, world)
        world&.geo_changed! if space_environments != before # (what rooms inherit)
        @defs.problems.each { |p| Log.warn("mapping: #{p}") }
        @version += 1
        reset_caches!
        world&.geography&.levels = Spaces.levels(@engine.config["world.hierarchy"], @engine.content) if world&.geography
        @defs
      end

      def definitions_changed! = rebuild!

      # {map space => its env}, of those that have one.
      def space_environments = @defs.all("map_space").transform_values { |d| d["env"] }.compact

      def reset_caches!
        @spaces = {}
        @crossings = {}
        @area_markers = {}
        @defined_markers = nil
        @common_rooms = nil
        @proto_roles = nil
        @services = nil
        @service_index = nil
        @sketches = nil
      end

      # -- running -----------------------------------------------------------------------------------

      def start
        rebuild!
        ev = @engine.events
        ev.unsubscribe_owner(OWNER)
        on = ->(name, **o, &blk) { ev.subscribe(name, owner: OWNER, **o) { |e| YamiMUD.best_effort("mapping: #{name}") { blk.call(e) } } }
        # (boarding is asked before anything is charged, and counted once
        # everything has been: see Transport)
        on.call(:before_move, priority: -70) { |e| boarding(e) }
        on.call(:before_move, priority: -120) { |e| boarded(e[:from], e[:exit], e[:actor]) unless e.cancelled? || e[:exit].nil? }
        on.call(:vehicle_departing, priority: 90) { |e| vehicle_checks(e) unless e.cancelled? }
        on.call(:vehicle_departing, priority: -70) { |e| vehicle_boarding(e) }
        on.call(:vehicle_departing, priority: -95) { |e| vehicle_departing(e) unless e.cancelled? }
        on.call(:vehicle_departing, priority: -120) { |e| boarded(e[:plan].from, e[:plan].exit) unless e.cancelled? }
        on.call(:vehicle_moved) { |e| vehicle_moved(e[:vehicle], e[:to]) }
        on.call(:vehicle_route_done) { |e| vehicle_arrived(e[:vehicle]) }
        on.call(:vehicle_route_failed) { |e| vehicle_gave_up(e) }
        on.call(:economy_toll_paid) { |e| toll_paid(e[:actor], e[:currency], e[:amount]) }
        on.call(:command, priority: 50) { |e| command_typed(e) }
        on.call(:actor_entered, priority: -80) { |e| entered(e[:actor], e[:room]) }
        on.call(:actor_entered, priority: -200) { |e| crossed(e[:actor]) if e[:actor].is_a?(Character) } # (after the tolls have looked)
        on.call(:character_linkdead) { |e| (j = @journeys[e[:character]]) && pause(j, "your connection was lost", quiet: true) if @journeys.key?(e[:character]) }
        on.call(:character_login) { |e| welcome_back(e[:character]) }
        on.call(:character_reconnect) { |e| welcome_back(e[:character]) }
        on.call(:character_restored) { |e| welcome_back(e[:character]) if e[:session] }
        on.call(:character_logout) { |e| forget_character(e[:character]) }
        # Who may be in a house changed: it leaves or returns to their maps.
        PROPERTY_CHANGES.each { |n| on.call(n) { |e| property_changed(e[:property]) } }
        on.call(:gmcp) { |e| map_request(e[:session], e[:package], e[:data]) if e[:package].to_s.downcase.start_with?("yami.map.") }
        world.crossing_hook = method(:crossing_seconds)
        world.space_env = ->(id) { @defs.space(id)&.[]("env") }
        world.geo_changed! unless space_environments.empty?
        @engine.economy.tolls.register_toll_source(:transport) { |actor, from, to, how| fares(actor, from, to, how) }
      end

      PROPERTY_CHANGES = %i[property_guest_revoked property_guest_invited property_permissions_changed property_lease_expired property_evicted
                            property_leased property_transferred property_purchased property_sold property_rekeyed property_deleted].freeze

      # (told once the change is complete, not in the middle of it)
      def property_changed(id)
        p = @engine.properties.estate(id.respond_to?(:id) ? id.id : id.to_s) or return
        rooms = Array(p.rooms).filter_map { |r| world.room(r) }
        @engine.scheduler.after(0, owner: self, name: "map permissions") { permissions_changed(rooms) }
      end

      def entered(actor, room)
        return unless actor.is_a?(Character)

        look_around(actor, room, first: actor.first_time?(room.id))
        j = @journeys[actor]
        if j&.state == :walking && j.waiting && !j.stepping && !world.travelling?(actor)
          later(j, pace) { step(j) } # (a step that took time is done)
        end
        send_here(actor)
      end

      def forget_character(char)
        if (j = @journeys.delete(char))
          j.task&.cancel!
          halt_vehicle(j)
        end
        @searches[char][:stale] = true if @searches[char]
        [@searches, @learned, @impassable, @watchers, @names, @own_vehicles, @listed].each { |h| h&.delete(char) }
        @layouts.delete_if { |k, _| k[0].equal?(char) }
      end

      # Something about a character's own map changed (a mark, a note, a
      # permission): their clients are told.
      def changed!(char) = send_places(char)

      # -- layouts -----------------------------------------------------------------------------------

      # Positions of the known rooms of an area for a character (or of all
      # its rooms, for a builder). It is kept, and grows as they explore.
      def layout_of(viewer, area, builder: false)
        key = [builder ? :all : viewer, area.key]
        hit = @layouts.delete(key)
        rooms = (builder || !viewer.is_a?(Character) ? area.rooms.values : known_in(viewer, area)).to_h { |r| [r.id, r] }
        stamp = [area.def_version, builder ? 0 : viewer&.discovered&.size, @version]
        if hit && hit[0] == stamp && hit[1].all? { |id| rooms.key?(id) }
          fresh = rooms.keys - hit[1]
          unless fresh.empty?
            near = fresh.flat_map { |id| ways_of(viewer, rooms[id], builder).map(&:last) }.select { |id| rooms.key?(id) }
            hit[3].merge!(rooms)
            hit[2].grow((near + fresh).uniq)
            hit[1] = rooms.keys
          end
        else
          map = Layout.new(rooms, exits_of: ->(r) { ways_of(viewer, r, builder) }, space: method(:space_id), at: method(:place_of), limit: builder ? nil : MAX_AREA_ROOMS)
          map.build(start: [area.rooms.keys.min].compact)
          hit = [stamp, rooms.keys, map, rooms]
        end
        @layouts[key] = hit
        @layouts.shift while @layouts.size > MAX_LAYOUTS
        hit[2]
      end

      def ways_of(viewer, room, builder = false)
        (builder ? room.exits.each_value.reject(&:expired?) : ways(viewer, room)).map { |ex| [ex.direction, ex.to] }
      end

      # -- numbers -----------------------------------------------------------------------------------

      def stats_h
        { "definitions" => Schema::KINDS.to_h { |k| [k, @defs.all(k).size] }, "routes" => @stats[:routes], "searching" => @searches.size,
          "traveling" => @journeys.count { |_, j| j.active? }, "layouts" => @layouts.size }
      end
    end
  end
end
