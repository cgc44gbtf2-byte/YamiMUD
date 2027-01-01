# frozen_string_literal: true

module YamiMUD
  module Mapping
    # A character's own map data (mixed into Mapping::System): markers,
    # bookmarks, notes, saved routes, places they were told of, and the
    # journey they were on. Kept in the character's properties under
    # PERSONAL_KEY, so it is saved, backed up, restored and carried through
    # a copyover with the character, in the same transaction. What a client
    # prefers (zoom, colors, which overlay is on) is the client's own.
    #
    #   {"marks" => {"old camp" => {"room", "name", "kind", "at"}},
    #    "notes" => {room id => text}, "bookmarks" => [room id, ...],
    #    "routes" => {"home" => {"name", "stops" => [room id], "mode"}},
    #    "learned" => [room id, ...], "journey" => {...} (Mapping::Travel)}
    #
    # Rooms are remembered by id. One that is gone, or that the character may
    # no longer know (a house they were put out of), is not shown, and comes
    # back with the permission.
    PERSONAL_KEY = "map_data"
    MAX_LEARNED = 5000

    module Personal
      LIMITS = { "marks" => 100, "notes" => 100, "bookmarks" => 100, "routes" => 30 }.freeze
      NAME = /\A[[:alnum:]][[:alnum:] '_-]{0,31}\z/
      MAX_NOTE = 200
      # Words that mean something else in the map and travel commands.
      RESERVED = %w[here pause resume stop status list save forget clear].freeze

      def personal(char) = char[PERSONAL_KEY] || {}

      # Changes a copy of the data and stores it (stored data is frozen).
      def update_personal(char)
        data = Props.deep_copy(personal(char))
        out = yield data
        data.delete_if { |_, v| v.nil? || (v.respond_to?(:empty?) && v.empty?) }
        data.empty? ? char.delete_prop(PERSONAL_KEY) : char[PERSONAL_KEY] = data
        out
      end

      def limit(kind) = (config("max_#{kind}") || LIMITS[kind]).to_i

      def check_name!(name)
        n = name.to_s.strip.squeeze(" ")
        raise ValidationError, "A name is 1 to 32 letters, numbers, spaces, ' or -." unless NAME.match?(n)
        raise ValidationError, "'#{n}' is a word the map commands use. Choose another name." if RESERVED.include?(n.downcase)

        n
      end

      def full!(kind, what, char)
        max = limit(kind)
        raise ValidationError, "You have #{max} #{what} already, the most you can keep. Remove one first." if (personal(char)[kind] || {}).size >= max
      end

      # -- markers ---------------------------------------------------------------------------------

      def mark!(char, name, room, kind: nil)
        n = check_name!(name)
        raise ValidationError, "You cannot mark a place you do not know." unless known?(char, room)
        raise ValidationError, "There is no kind of marker called '#{kind}'." if kind && !@defs.get("map_marker_type", kind)

        key = n.downcase
        full!("marks", "markers", char) unless personal(char).dig("marks", key)
        update_personal(char) { |d| (d["marks"] ||= {})[key] = { "room" => room.id, "name" => n, "kind" => kind, "at" => Time.now.to_i }.compact }
        changed!(char)
        n
      end

      def unmark!(char, name)
        marks = personal(char)["marks"] || {}
        key = find_key(marks, name) or raise ValidationError, "You have no marker called '#{name}'. Type 'map markers' to see yours."
        update_personal(char) { |d| d["marks"].delete(key) }
        changed!(char)
        marks[key]["name"]
      end

      # [[room, name, kind], ...] of the markers in rooms still known.
      def marks(char)
        (personal(char)["marks"] || {}).each_value.filter_map do |m|
          r = world.room(m["room"])
          [r, m["name"], m["kind"]] if r && known?(char, r)
        end
      end

      # A name in full, or the only one that begins so.
      # Lets their party see one of their markers, or no longer. Kept with the
      # marker; seen only by members of the party they are in, on rooms that
      # are on those members' own maps.
      def share_mark!(char, name, on)
        key = find_key(personal(char)["marks"] || {}, name) or raise ValidationError, "You have no marker called #{name}. 'map markers' lists yours."
        update_personal(char) { |d| on ? d["marks"][key]["party"] = true : d["marks"][key].delete("party") }
        changed!(char)
        personal(char)["marks"][key]["name"]
      end

      # Markers members of their party share: [[room, name, whose], ...].
      def party_marks(char)
        ps = @engine.parties
        return [] unless ps.active? && (p = ps.party_of(char))

        p.members.each_value.flat_map do |m|
          next [] if m.id == char.id || !m.online || !(c = ps.present_char(m))

          (personal(c)["marks"] || {}).each_value.filter_map do |k|
            r = k["party"] && world.room(k["room"])
            [r, k["name"], m.name] if r && known?(char, r)
          end
        end
      end

      def find_key(hash, name)
        n = name.to_s.strip.downcase
        return n if hash.key?(n)

        hits = hash.keys.select { |k| k.start_with?(n) }
        hits.size == 1 && !n.empty? ? hits.first : nil
      end

      # -- bookmarks and notes ----------------------------------------------------------------------

      def bookmark!(char, room)
        raise ValidationError, "You cannot bookmark a place you do not know." unless known?(char, room)
        raise ValidationError, "#{label(char, room)} is bookmarked already." if Array(personal(char)["bookmarks"]).include?(room.id)

        full!("bookmarks", "bookmarks", char)
        update_personal(char) { |d| (d["bookmarks"] ||= []) << room.id }
        changed!(char)
      end

      def unbookmark!(char, room)
        raise ValidationError, "#{label(char, room)} is not bookmarked." unless Array(personal(char)["bookmarks"]).include?(room.id)

        update_personal(char) { |d| d["bookmarks"].delete(room.id) }
        changed!(char)
      end

      def bookmarks(char) = Array(personal(char)["bookmarks"]).filter_map { |id| world.room(id) }.select { |r| known?(char, r) }

      def note!(char, room, text)
        raise ValidationError, "You cannot write a note about a place you do not know." unless known?(char, room)

        t = ANSI.strip(text.to_s).gsub(/[[:cntrl:]]/, " ").strip
        if t.empty?
          raise ValidationError, "You have no note about #{label(char, room)}." unless (personal(char)["notes"] || {}).key?(room.id)
        elsif t.size > MAX_NOTE
          raise ValidationError, "A note can have #{MAX_NOTE} characters; yours has #{t.size}."
        elsif !(personal(char)["notes"] || {}).key?(room.id)
          full!("notes", "notes", char)
        end
        update_personal(char) { |d| t.empty? ? d["notes"].delete(room.id) : (d["notes"] ||= {})[room.id] = t }
        changed!(char)
        t
      end

      def notes(char)
        (personal(char)["notes"] || {}).filter_map { |id, t| (r = world.room(id)) && known?(char, r) ? [r, t] : nil }
      end

      # -- saved routes -----------------------------------------------------------------------------

      # stops: rooms in the order to pass them.
      def save_route!(char, name, stops, mode: nil)
        n = check_name!(name)
        raise ValidationError, "A saved route needs a destination." if stops.empty?
        raise ValidationError, "A saved route can have 10 stops." if stops.size > 10
        raise ValidationError, "You cannot save a route to a place you do not know." unless stops.all? { |r| known?(char, r) }

        key = n.downcase
        full!("routes", "saved routes", char) unless personal(char).dig("routes", key)
        update_personal(char) { |d| (d["routes"] ||= {})[key] = { "name" => n, "stops" => stops.map(&:id), "mode" => mode }.compact }
        changed!(char)
        n
      end

      def forget_route!(char, name)
        list = personal(char)["routes"] || {}
        key = find_key(list, name) or raise ValidationError, "You have no saved route called '#{name}'. Type 'route list' to see yours."
        update_personal(char) { |d| d["routes"].delete(key) }
        changed!(char)
        list[key]["name"]
      end

      # [[name, [rooms], mode], ...]; a route with a place no longer known has nil for it.
      def saved_routes(char)
        (personal(char)["routes"] || {}).each_value.map do |r|
          [r["name"], Array(r["stops"]).map { |id| (x = world.room(id)) && known?(char, x) ? x : nil }, r["mode"]]
        end
      end

      # -- letting the party see where one is ----------------------------------------------------------

      # Whether this character's party is shown them on the map. It is the
      # party system's own privacy setting, so there is one switch. A party
      # whose policy never shows locations shows none here either.
      def sharing?(char)
        ps = @engine.parties
        return false unless ps.active? && (p = ps.party_of(char)) && (m = p.member(char.id))

        m.privacy["location"] != false && ps.policy("show_location") != "never"
      end

      # What a client shows of all this: {marks, bookmarks, notes, routes}
      # with room numbers.
      def places(char)
        num = ->(r) { @engine.room_num(r) }
        { "marks" => marks(char).map { |r, n, k| { "n" => num.(r), "m" => n, "k" => k, "in" => label(char, r), "a" => r.area&.key }.compact },
          "bookmarks" => bookmarks(char).map { |r| { "n" => num.(r), "m" => label(char, r), "a" => r.area&.key } },
          "notes" => notes(char).map { |r, t| { "n" => num.(r), "m" => label(char, r), "t" => t, "a" => r.area&.key } },
          "routes" => saved_routes(char).map { |n, l, m| { "m" => n, "to" => l.map { |r| r ? num.(r) : 0 }, "mode" => m }.compact } }
      end

      def plain(room) = ANSI.strip(room.name.to_s)
    end
  end
end
