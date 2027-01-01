# frozen_string_literal: true

module YamiMUD
  module Mapping
    # Finding a place by what a player calls it (mixed into Mapping::System).
    # Only places on their map can be found; what they do not know gets the
    # same answer as what does not exist.
    module Places
      # rooms: one, or several that will do equally (the nearest is meant).
      Place = Struct.new(:name, :rooms, :kind, :stops, :mode, keyword_init: true) do
        def room = rooms.first
      end

      MAX_FOUND = 40

      # [[name in lower case, room], ...] of the known rooms, kept until the
      # map changes.
      def name_list(char)
        v = map_version(char)
        hit = @names&.[](char)
        return hit[1] if hit && hit[0] == v

        # (they have only been to new rooms since: those are added)
        list = if hit && hit[0][1..] == v[1..] && v[0] > hit[0][0]
                 new = char.explored.to_a.last(v[0] - hit[0][0]).filter_map { |id| world.room(id) }.select { |r| known?(char, r) } - hit[1].map(&:last)
                 hit[1] + new.map { |r| [label(char, r).downcase, r].freeze }
               else known_rooms(char).map { |r| [label(char, r).downcase, r].freeze }
               end
        (@names ||= {}.compare_by_identity)[char] = [v, list]
        list
      end

      def words_of(text) = text.to_s.downcase.scan(/[[:alnum:]']+/).first(8)

      # The place a name means, or raises with what to say.
      def place!(char, text)
        t = text.to_s.strip
        raise ValidationError, "Name a place you know." if t.empty?
        return here_place(char) if t.casecmp?("here")

        if (m = t.match(/\A#(\d{1,10})\z/))
          r = listed_room(char, m[1].to_i) || room_by_number(char, m[1].to_i) or raise ValidationError, "You do not know a place with that number."
          return Place.new(name: label(char, r), rooms: [r], kind: "room")
        end
        own_place(char, t) || named_place(char, t) || raise(ValidationError, "You do not know a place called '#{t[0, 40]}'. Type 'map find <word>' to search your map.")
      end

      def here_place(char)
        raise ValidationError, "You have no place on the map here." unless char.room && known?(char, char.room)

        Place.new(name: label(char, char.room), rooms: [char.room], kind: "room")
      end

      # (1.2.0) Lists of places are numbered from 1, and '#2' is the second of
      # the last one they were shown. Returns the rooms' numbers in words.
      def number_list!(char, rooms)
        (@listed ||= {}.compare_by_identity)[char] = rooms.map(&:id)
        rooms.each_index.map { |i| "##{i + 1}" }
      end

      def listed_room(char, num)
        id = num.positive? && @listed&.dig(char, num - 1)
        r = id && world.room(id)
        r && known?(char, r) ? r : nil
      end

      # By the number clients know it by (Room.Info, the web client's map).
      def room_by_number(char, num)
        return char.room if char.room && @engine.room_num(char.room) == num && known?(char, char.room)

        hit = name_list(char).find { |_, r| @engine.room_num(r) == num }
        hit && known?(char, hit[1]) ? hit[1] : nil
      end

      # A saved route, a marker or a numbered bookmark of their own.
      def own_place(char, text)
        data = personal(char)
        if (key = data["routes"] && find_key(data["routes"], text))
          r = data["routes"][key]
          stops = Array(r["stops"]).map { |id| world.room(id) }
          raise ValidationError, "The saved route #{r['name']} goes to a place you no longer know." unless stops.all? { |x| x && known?(char, x) }

          return Place.new(name: r["name"], rooms: [stops.last], kind: "route", stops: stops, mode: r["mode"])
        end
        if (key = data["marks"] && find_key(data["marks"], text))
          m = data["marks"][key]
          room = world.room(m["room"])
          raise ValidationError, "The place you marked as #{m['name']} is no longer on your map." unless room && known?(char, room)

          return Place.new(name: m["name"], rooms: [room], kind: "mark")
        end
        if (m = party_marks(char).find { |_, name, _| name.casecmp?(text) })
          return Place.new(name: "#{m[1]} (#{m[2]})", rooms: [m[0]], kind: "mark")
        end
        return nil unless (n = text[/\Abookmark (\d{1,3})\z/i, 1])

        r = bookmarks(char)[n.to_i - 1] or raise ValidationError, "You have no bookmark #{n}."
        n.to_i.positive? ? Place.new(name: label(char, r), rooms: [r], kind: "bookmark") : nil
      end

      def named_place(char, text)
        low = text.downcase.squeeze(" ")
        names = name_list(char)
        exact = names.select { |n, _| n == low }.map(&:last)
        return nearest_of(char, exact) unless exact.empty?

        areas = known_areas(char)
        a = areas.keys.find { |x| ANSI.strip(x.name).downcase == low || x.key == low }
        return Place.new(name: ANSI.strip(a.name), rooms: known_in(char, a), kind: "area") if a
        if (z = known_zones(char, areas).find { |x| x["name"].downcase == low || x["key"] == low })
          rooms = areas.keys.select { |x| world.zone_chain(x).any? { |q| q.key == z["key"] } }.flat_map { |x| known_in(char, x) }
          return Place.new(name: z["name"], rooms: rooms, kind: "zone")
        end
        marked_place(char, areas.keys, low) || partial_place(names, areas.keys, char, low)
      end

      # An area on their map by its name or key (or the only one like it).
      def area_named(char, text)
        low = text.to_s.downcase.strip
        list = known_areas(char).keys
        list.find { |a| a.key == low || ANSI.strip(a.name).downcase == low } ||
          list.select { |a| words_of(low).all? { |w| ANSI.strip(a.name).downcase.include?(w) } }.then { |l| l.size == 1 ? l.first : nil }
      end

      def nearest_of(char, rooms)
        here = rooms.select { |r| r.area.equal?(char.room&.area) }
        rooms = here unless here.empty?
        Place.new(name: label(char, rooms.first), rooms: rooms, kind: "room")
      end

      # "bank" is the nearest bank; "the old oak" the marker of that name.
      def marked_place(char, areas, low)
        words = words_of(low)
        return nil if words.empty?

        kinds = @defs.all("map_marker_type").values.select { |k| k.id == low.tr(" ", "_") || k.name.downcase == low || k.name.downcase.split(" or ").include?(low) }.map(&:id)
        of_kind = []
        exact = []
        some = []
        areas.each do |a|
          static = area_markers(a)
          static.each_key do |rid|
            r = world.room(rid)
            next unless r && known?(char, r)

            static[rid].each do |m|
              n = m.name.downcase
              kind = kinds.include?(m.kind)
              like = words.all? { |w| n.include?(w) }
              next unless (kind || like) && marker_shown?(char, r, m)

              of_kind << r if kind
              exact << [m.name, r] if n == low
              some << [m.name, r] if like
            end
          end
        end
        return Place.new(name: "the nearest #{marker_name(kinds.first).downcase}", rooms: of_kind.uniq, kind: "marker") if of_kind.any?

        hit = exact.first || (some.map(&:first).uniq.size == 1 ? some.first : nil)
        hit && Place.new(name: hit[0], rooms: [hit[1]], kind: "marker")
      end

      def partial_place(names, areas, char, low)
        words = words_of(low)
        return nil if words.empty?

        hits = names.select { |n, _| words.all? { |w| n.include?(w) } }
        alike = hits.map(&:first).uniq
        return nearest_of(char, hits.map(&:last)) if alike.size == 1

        if alike.empty?
          a = areas.select { |x| words.all? { |w| ANSI.strip(x.name).downcase.include?(w) } }
          return Place.new(name: ANSI.strip(a.first.name), rooms: known_in(char, a.first), kind: "area") if a.size == 1
          return nil if a.empty?

          raise ValidationError, "Which one: #{a.first(8).map { |x| ANSI.strip(x.name) }.join(', ')}?"
        end
        rooms = hits.uniq { |n, _| n }.first(8).map(&:last)
        list = number_list!(char, rooms).zip(rooms).map { |n, r| "#{n} #{label(char, r)}" }
        raise ValidationError, "Which one: #{list.join(', ')}#{', ...' if alike.size > 8}? Its name or its number will do, such as 'travel #1'."
      end

      # Everything known that has these words: rooms, markers, areas, zones,
      # and one's own marks and notes. Rows {n, m, area, in, k}.
      def found(char, text)
        out = { "q" => text.to_s[0, 60], "rooms" => [] }
        words = words_of(text)
        return out if words.empty?

        has = ->(s) { (n = s.to_s.downcase) && words.all? { |w| n.include?(w) } }
        rows = []
        add = lambda do |r, name, kind = nil|
          rows << { "n" => @engine.room_num(r), "m" => name, "area" => r.area&.key, "in" => r.area && ANSI.strip(r.area.name), "k" => kind }.compact
        end
        marks(char).each { |r, n, _| add.(r, n, "mark") if has.(n) }
        notes(char).each { |r, t| add.(r, "#{label(char, r)}: #{t[0, 60]}", "note") if has.(t) }
        areas = known_areas(char).keys
        areas.each { |a| (r = known_in(char, a).first) && add.(r, ANSI.strip(a.name), "area") if has.(a.name) }
        areas.each do |a|
          break if rows.size >= MAX_FOUND

          area_markers(a).each do |rid, list|
            list.each do |m|
              next unless has.(m.name) || has.(marker_name(m.kind))

              r = world.room(rid)
              add.(r, m.name, m.kind) if r && known?(char, r) && marker_shown?(char, r, m)
            end
          end
        end
        name_list(char).each do |n, r|
          break if rows.size >= MAX_FOUND

          add.(r, label(char, r)) if words.all? { |w| n.include?(w) } && known?(char, r)
        end
        out["rooms"] = rows.uniq { |r| [r["n"], r["m"]] }.first(MAX_FOUND)
        out
      end
    end
  end
end
