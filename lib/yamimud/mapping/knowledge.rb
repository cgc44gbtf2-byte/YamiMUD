# frozen_string_literal: true

module YamiMUD
  module Mapping
    # What a character knows of the world (mixed into Mapping::System). The
    # one place that decides it: the text map, the web client's map, map
    # GMCP, routes, automatic travel and searches all ask here, so none of
    # them can tell more than another.
    #
    #   here      the room they are in
    #   visited   they have been there
    #   learned   they were told of it (a pack's reveal, a place everyone knows)
    #   closed    known, but they may not enter it now (its territory's rules,
    #             terrain they cannot cross, a room nobody walks into)
    #   seen      a way they can see leads there, and that is all they know:
    #             no name, no number, no terrain
    #   nil       nothing, not even that there is something
    #
    # Never known, whatever was explored: rooms marked no_map, and private
    # property the character may not enter (a guest whose invitation ended
    # loses its rooms from the map).
    module Knowledge
      # Is this room on the viewer's map? (no viewer: tools, everything)
      def known?(viewer, room)
        return false unless room
        return true unless viewer.is_a?(Character)
        return false if room.flag?("no_map")
        return false unless viewer.explored?(room.id) || learned?(viewer, room.id) || common?(viewer, room.id)

        private_ok?(viewer, room)
      end

      def visited?(viewer, room) = viewer.explored?(room.id) && known?(viewer, room)

      def private_ok?(viewer, room)
        ps = @engine.properties
        return true unless ps.active? && (p = ps.at(room))

        ps.allowed?(viewer, p, "enter") ? true : false
      end

      # Rooms a character was told of ("learned" in their map data).
      def learned?(viewer, id) = learned(viewer).include?(id)

      NOTHING = Set.new.freeze

      def learned(viewer)
        data = viewer[PERSONAL_KEY] or return NOTHING
        hit = @learned[viewer]
        return hit[1] if hit && hit[0].equal?(data)

        set = data["learned"] ? Set.new(data["learned"]).freeze : NOTHING
        @learned[viewer] = [data, set]
        set
      end

      # Rooms everybody knows (a marker shown to everyone whose
      # requirements the character meets).
      def common?(viewer, id)
        list = common_rooms[id] or return false
        list.any? { |m| marker_open?(viewer, m) }
      end

      # Tells a character of places (scripts: api.map.reveal). They are on
      # their map from then on, not visited. Returns how many were new.
      def reveal(char, rooms)
        ids = Array(rooms).map { |r| r.is_a?(Room) ? r.id : r.to_s }.select { |id| world.room(id) && !char.explored?(id) }.uniq
        fresh = ids - learned(char).to_a
        return 0 if fresh.empty?

        update_personal(char) { |d| d["learned"] = (Array(d["learned"]) + fresh).last(MAX_LEARNED) }
        fresh.each { |id| @engine.events.publish(:map_revealed, character: char, room: world.room(id)) }
        changed!(char)
        fresh.size
      end

      # The ways out of a room the viewer can see, as the room's own text
      # lists them: never hidden ones, secret ones once found, none that have
      # expired.
      def ways(viewer, room)
        someone = viewer.is_a?(Actor)
        room.exits.each_value.select do |ex|
          next false if ex.expired?

          ex.flags.empty? || (someone ? world.exit_visible?(room, ex, viewer) : !ex.concealed?)
        end
      end

      # -- darkness --------------------------------------------------------------------------------
      # A room someone has only been in without light is on their map as a
      # place and no more: what it is called, what the ground is like and
      # what stands there they could not see. It gets its name when they
      # see it.

      DARK_NAME = "A dark place"

      def dim?(viewer, room)
        return false unless viewer.is_a?(Character) && (list = viewer[PERSONAL_KEY]&.[]("dim"))

        list.include?(room.id)
      end

      # The room's name as the viewer knows it.
      def label(viewer, room) = dim?(viewer, room) ? DARK_NAME : plain(room)

      # They look around: in the dark for the first time, or at last with light.
      def look_around(char, room, first: false)
        return unless room

        dim = dim?(char, room)
        return unless dim || first

        dark = @engine.environment&.dark_for?(room, char) ? true : false
        if first && dark && !dim
          update_personal(char) { |d| d["dim"] = (Array(d["dim"]) << room.id).last(MAX_LEARNED) }
        elsif dim && !dark
          update_personal(char) { |d| d["dim"].delete(room.id) }
        end
      end

      # Why a known room cannot be entered by this character now (nil: it can,
      # as far as they can tell). A full room is not a reason: it empties.
      def closed_reason(viewer, room)
        return nil unless viewer.is_a?(Character)
        return "Nobody can walk in there." if room.flag?("no_entry")

        ts = @engine.territories
        if ts.active?
          ok, why, = ts.permit(viewer, "entry", room, quiet: true)
          return why || "You are not allowed in." unless ok
        end
        t = world.terrain_of(room)
        return nil if t.requires.empty? || !impassable?(viewer, t.id)

        "You cannot cross #{t.name.downcase} on foot."
      end

      def closed?(viewer, room) = !closed_reason(viewer, room).nil?

      # Terrain this character cannot cross; asked again after a few seconds
      # (a boat bought, a spell that ended).
      def impassable?(viewer, terrain_id)
        hit = @impassable[viewer]
        t = @engine.scheduler.now
        if hit.nil? || t > hit[0]
          hit = [t + 5, world.impassable_terrains(viewer)]
          @impassable[viewer] = hit
        end
        hit[1].include?(terrain_id)
      end

      def state(viewer, room)
        return nil unless known?(viewer, room)
        return "here" if viewer.is_a?(Character) && viewer.room.equal?(room)
        return "closed" if closed?(viewer, room)

        viewer.nil? || viewer.explored?(room.id) ? "visited" : "learned"
      end

      # Every room on a character's map.
      def known_rooms(char)
        ids = char.explored.to_a
        ids |= learned(char).to_a unless learned(char).empty?
        ids |= common_rooms.keys unless common_rooms.empty?
        ids.filter_map { |id| world.room(id) }.select { |r| known?(char, r) }
      end

      # Those of one area, in the area's order.
      def known_in(char, area) = area.rooms.each_value.select { |r| known?(char, r) }

      # Areas with a known room: {area => count}.
      def known_areas(char) = known_rooms(char).group_by(&:area).select { |a, _| a }.transform_values(&:size)

      # A number that changes whenever the character's map may have.
      def map_version(char)
        [char.explored.size, char.discovered.size, char[PERSONAL_KEY].object_id, world.geo_version, @version]
      end
    end
  end
end
