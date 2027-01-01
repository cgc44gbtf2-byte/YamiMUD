# frozen_string_literal: true

module YamiMUD
  module Mapping
    # What stands where (mixed into Mapping::System): shops, banks, trainers,
    # crafting stations, docks, deposits, one's own property, lairs, ruins...
    #
    # Most markers come from what the game already knows: room flags (a
    # marker type names them), shop, bank, quest and trainer definitions, the
    # crafting stations a reset places, the stops of transport services,
    # seats of settlements. Packs and builders add others (map_marker).
    #
    # A marker is shown only in a room the character knows and when its
    # requirements are met. It says where something is kept, never where
    # anyone is: a boss's marker stands in its lair, whether it is home or
    # not, and nobody sees it who has not been there.
    module Markers
      Marker = Struct.new(:id, :kind, :name, :room_id, :shown, :requires, :description, :quests, keyword_init: true)

      # Which kind stands for a room that has several, the first first.
      ORDER = %w[objective boss dungeon elite danger quest transport dock headquarters settlement bank shop trainer medical tavern
                 crafting garage fuel storage property resource ruins landmark place].freeze

      # The markers of an area that are the same for everyone, by room id;
      # kept until the area or the definitions change.
      def area_markers(area)
        key = [area.def_version, @version, @engine.gameplay&.index.object_id, @engine.economy.defs.object_id]
        hit = @area_markers[area.key]
        return hit[1] if hit && hit[0] == key

        out = Hash.new { |h, k| h[k] = [] }
        by_flags(area, out)
        by_protos(area, out)
        defined_markers.fetch(area.key, []).each { |m| out[m.room_id] << m if area.rooms.key?(m.room_id) }
        services.each { |s| s.stops.uniq.each { |id| out[id] << marker("transport", s.name, id, "service:#{s.id}", requires: s["requires"]) if area.rooms.key?(id) } }
        out.each_value { |l| l.uniq! { |m| [m.kind, m.name] } }
        out.default_proc = nil
        @area_markers[area.key] = [key, out.freeze]
        out
      end

      def marker(kind, name, room_id, id, **more) = Marker.new(id: id, kind: kind, name: ANSI.strip(name.to_s)[0, 60], room_id: room_id, shown: "visited", **more)

      def by_flags(area, out)
        types = @defs.flag_types
        area.rooms.each_value do |r|
          r.flags.each { |f| (t = types[f]) && out[r.id] << marker(t, r.name, r.id, "flag:#{f}") }
          Array(@engine.economy.defs.banks_in(r.id)).each { |b| out[r.id] << marker("bank", b.name, r.id, "bank:#{b.id}") }
        end
      end

      # Shops, quests and trainers stand where their keeper, giver or teacher
      # is put by the area's resets; crafting stations where they are put.
      def by_protos(area, out)
        roles = proto_roles
        roles[:rooms].each { |rid, list| out[rid].concat(list) if area.rooms.key?(rid) }
        area.resets.each do |r|
          rid = r["room"].to_s
          next unless area.rooms.key?(rid)

          ref = r["proto"].to_s
          roles[:npcs][ref]&.each { |m| out[rid] << m.dup.tap { |x| x.room_id = rid } }
          proto = world.prototype(ref) or next
          if proto["gear"].is_a?(Hash) && proto["gear"]["station"]
            out[rid] << marker("crafting", proto["name"], rid, "station:#{ref}")
          elsif (flags = Array(proto["flags"])).any?
            kind = flags.intersect?(%w[world_boss boss]) ? "boss" : (flags.include?("elite") ? "elite" : nil)
            out[rid] << marker(kind, proto["name"], rid, "npc:#{ref}") if kind && proto.kind == "npc"
          end
        end
      end

      # {npcs: {prototype => [markers]}, rooms: {room id => [markers]}}
      def proto_roles
        g = @engine.gameplay
        key = [@version, g&.index.object_id, @engine.rpg.defs.object_id]
        return @proto_roles[1] if @proto_roles && @proto_roles[0] == key

        npcs = Hash.new { |h, k| h[k] = [] }
        rooms = Hash.new { |h, k| h[k] = [] }
        g&.index&.all("shop")&.each do |s|
          m = marker("shop", s.name, s["room"], "shop:#{s.key}")
          s["room"] ? rooms[s["room"]] << m : (npcs[s["keeper"]] << m if s["keeper"])
        end
        quests = Hash.new { |h, k| h[k] = [] }
        g&.index&.all("quest")&.each { |q| quests[q["giver"]] << q.key if q["giver"] }
        quests.each { |ref, keys| npcs[ref] << marker("quest", world.prototype(ref)&.name || "Quests", nil, "quest:#{ref}", quests: keys) }
        if @engine.rpg.enabled?
          @engine.rpg.defs.trainers.each_value { |t| t.npcs.each { |ref| npcs[ref] << marker("trainer", t.name, nil, "trainer:#{t.id}") } }
        end
        npcs.default_proc = nil
        rooms.default_proc = nil
        @proto_roles = [key, { npcs: npcs, rooms: rooms }]
        @proto_roles[1]
      end

      # {area key => [markers]} of the map_marker definitions.
      def defined_markers
        @defined_markers ||= @defs.all("map_marker").each_value.filter_map do |d|
          next unless d["room"]

          Marker.new(id: "marker:#{d.id}", kind: d["kind"] || "place", name: ANSI.strip(d.name), room_id: d["room"], shown: d["shown"] || "visited",
                     requires: d["requires"], description: d["description"])
        end.group_by { |m| m.room_id.split(":").first }
      end

      # {room id => [markers shown to everyone]}
      def common_rooms = (@common_rooms ||= defined_markers.values.flatten.select { |m| m.shown == "everyone" }.group_by(&:room_id))

      def marker_open?(viewer, m)
        return true if m.requires.nil? || !viewer.is_a?(Character)

        room = world.room(m.room_id) or return false
        YamiMUD.best_effort("map marker #{m.id}") { world.unmet_requirement(m.requires, viewer, room).nil? } || false
      end

      # May this marker of a known room be shown or named to them? Not in a
      # room they have only been in without light.
      def marker_shown?(viewer, room, m) = !dim?(viewer, room) && marker_open?(viewer, m) && (m.kind != "quest" || quest_here?(viewer, m))

      # The markers in one known room, the most telling first.
      def markers_at(viewer, room)
        return [] unless room.area && known?(viewer, room) && !dim?(viewer, room)

        list = (area_markers(room.area)[room.id] || []).select { |m| marker_shown?(viewer, room, m) }
        list += own_markers(viewer, room) if viewer.is_a?(Character)
        list.sort_by { |m| ORDER.index(m.kind) || 50 }
      end

      # Only while one of the quests can be had or is under way.
      def quest_here?(viewer, m)
        return true unless viewer.is_a?(Character) && (g = @engine.gameplay)

        YamiMUD.best_effort("map: quests") do
          m.quests.any? { |k| (q = g.quests.get(k)) && (g.quests.active?(viewer, q) || g.quests.refusal(viewer, q).nil?) }
        end || false
      end

      # What only this character is shown: deposits they have found, their own
      # property, objectives of a war they fight in.
      def own_markers(viewer, room)
        out = []
        ex = @engine.extraction
        if ex.active?
          ex.deposits_in(room).each { |d| out << marker("resource", d.name, room.id, "deposit:#{d.id}") if d.place[0] != :area && ex.known?(viewer, d) }
        end
        ps = @engine.properties
        if ps.active? && (p = ps.at(room)) && Array(p.rooms).first == room.id && ps.share_of(viewer, p).positive?
          out << marker("property", p.name, room.id, "property:#{p.id}")
        end
        ts = @engine.territories
        if ts.active?
          ts.at(room).each { |h| out << marker("settlement", h.name, room.id, "territory:#{h.id}") if h.type.id == "settlement" && h.seat.to_s == room.id }
        end
        out.concat(objectives_at(viewer, room))
        out
      end

      def objectives_at(viewer, room)
        ws = @engine.warfare
        return [] unless ws.active?

        YamiMUD.best_effort("map: objectives") do
          ws.objectives_at(room).filter_map do |d|
            w = ws.war_for_objective(d.id) or next
            marker("objective", d.name, room.id, "objective:#{d.id}") if ws.fighting?(w) && fights_in?(ws, viewer, w)
          end
        end || []
      end

      def fights_in?(ws, viewer, war)
        mine = ws.factions_of(viewer).map(&:to_s)
        Warfare::SIDES.any? { |s| ws.side_factions(war, s).any? { |f| mine.include?(f.to_s) } }
      end

      # Every marker of the known rooms of an area: [[room, Marker], ...].
      def markers_in(viewer, area, rooms = nil)
        (rooms || known_in(viewer, area)).flat_map { |r| markers_at(viewer, r).map { |m| [r, m] } }
      end

      def marker_symbol(kind) = @defs.marker_type(kind)["symbol"] || "*"
      def marker_name(kind) = @defs.marker_type(kind).name
    end
  end
end
