# frozen_string_literal: true

module YamiMUD
  module Territory
    # Territories, their state and where they are (mixed into
    # Territory::System).
    #
    # Files: territory/state/<id>.json (one territory's state, Holding),
    # territory/global.json (the sequence for founded territories, the
    # heartbeat that measures downtime, diplomacy) and
    # territory/audit.json (every change of hands, state, boundary or
    # policy, with who did it). Every change is queued into the world's
    # next snapshot (World#queue_write): a claim is written in the same
    # transaction as the money paid for it and the items it used up.
    #
    # Where a room is: an index from rooms, areas and zones to the
    # territories that hold them, so finding the territories of a room is
    # a few hash lookups (and cached until a boundary or the geography
    # changes), whatever the number of territories.
    module Store
      STATE_DIR = "territory/state"
      GLOBAL = "territory/global.json"
      AUDIT = "territory/audit.json"
      EMPTY = [].freeze

      def store = @engine.respond_to?(:store) ? @engine.store : nil
      def state_path(id) = "#{STATE_DIR}/#{safe_file(id)}.json"
      def safe_file(id) = id.to_s.gsub(/[^a-zA-Z0-9_-]/, "_")

      def read_doc(path)
        pend = world&.pending_document(path)
        return nil if pend == :deleted
        return pend if pend

        store&.read_json(path)
      end

      def load_states!
        @states = {}
        if (st = store)
          st.list(STATE_DIR).each do |rel|
            doc = read_doc(rel)
            next unless doc.is_a?(Hash) && doc["id"].is_a?(String)

            @states[doc["id"]] = doc
          rescue StandardError => e
            Log.warn("territory: skipping #{rel}: #{e.message}")
          end
        end
        g = read_doc(GLOBAL)
        @global = g.is_a?(Hash) ? g : {}
        @global["seq"] = @global["seq"].to_i
        @global["diplomacy"] = {} unless @global["diplomacy"].is_a?(Hash)
        a = read_doc(AUDIT)
        @audit = a.is_a?(Hash) && a["log"].is_a?(Array) ? a["log"] : []
        Log.info("territory: #{@states.size} territory states") unless @states.empty?
      rescue StandardError => e
        Log.warn("territory: could not read the territories: #{e.message}")
      end

      def dirty!(h)
        @states[h.id] = h.st
        id = h.id
        world&.queue_write(state_path(id), -> { Gear.deep_copy(@states[id]) })
      end

      def dirty_global!
        world&.queue_write(GLOBAL, -> { Gear.deep_copy(@global) })
      end

      # A founded territory relinquished for good: its file goes.
      def forget!(h)
        @states.delete(h.id)
        @holdings.delete(h.id)
        world&.queue_write(state_path(h.id), :delete)
        reindex!
      end

      def fresh_state(id, defn)
        state = defn["state"] || (defn["protected"] ? "protected" : (defn["controller"] ? "claimed" : "unclaimed"))
        { "id" => id, "controller" => (GOVERNED.include?(state) || state == "pending" ? defn["controller"] : nil), "state" => state,
          "since" => now.round, "history" => [] }
      end

      # The territories in force: every definition (with its state, new or
      # saved) and every founded territory whose type still exists. The
      # state of a territory whose definition went away is kept (it comes
      # back with it).
      def build_holdings!
        @holdings = {}
        @dormant = []
        @defs.all(:territory).each_value do |d|
          type = @defs.type(d["type"]) or next
          st = @states[d.id] ||= fresh_state(d.id, d)
          @holdings[d.id] = Holding.new(d.id, d, type, st)
        end
        @states.each do |id, st|
          next if @holdings.key?(id) || !st["def"].is_a?(Hash)

          type = @defs.type(st.dig("def", "type"))
          if type && !@defs.territory(id)
            @holdings[id] = Holding.new(id, nil, type, st)
          else
            @dormant << id
          end
        end
        reindex!
      end

      def holding(id) = id && @holdings[id.to_s]
      def holdings = @holdings.values

      def find_holding(word)
        w = word.to_s.downcase.strip
        return nil if w.empty?

        @holdings[w] || @holdings[w.tr(' ', '_')] || @holdings.values.find { |h| h.name.downcase == w } ||
          @holdings.values.find { |h| h.id.start_with?(w) || h.name.downcase.start_with?(w) } ||
          @holdings.values.find { |h| h.name.downcase.split(/[^\p{L}\p{N}]+/).any? { |x| x.start_with?(w) } || h.id.include?(w) }
      end

      # -- where territories are ----------------------------------------------------------------

      def reindex!
        @room_idx = Hash.new { |h, k| h[k] = [] }
        @area_idx = Hash.new { |h, k| h[k] = [] }
        @zone_idx = Hash.new { |h, k| h[k] = [] }
        @holdings.each_value do |h|
          h.own_rooms.each { |r| @room_idx[r] << h }
          h.areas.each { |a| @area_idx[a] << h }
          h.zones.each { |z| @zone_idx[z] << h }
        end
        index_changed!
      end

      def index_changed!
        @idx_v = (@idx_v || 0) + 1
        @at_cache = {}
      end

      # The territories a room is in, outermost first ([level, id] order).
      def at(room)
        return EMPTY unless room && @holdings && !@holdings.empty?

        ver = world&.geo_version
        unless @at_for == [@idx_v, ver]
          @at_cache = {}
          @at_for = [@idx_v, ver]
        end
        @at_cache[room.id] ||= begin
          list = @room_idx.fetch(room.id, EMPTY)
          if (area = room.area)
            list += @area_idx.fetch(area.key, EMPTY)
            world.zone_chain(area).each { |z| list += @zone_idx.fetch(z.key, EMPTY) } unless @zone_idx.empty?
          end
          list.uniq.reject { |h| h.removed?(room.id) }.sort_by { |h| [h.level, h.id] }.freeze
        end
      end

      def innermost(room) = at(room).last

      # Whether a territory has a room (the index's answer, kept current).
      def includes?(h, room) = at(room).include?(h)

      # Every room id of a territory (areas and zones expanded).
      def room_ids(h)
        ids = h.own_rooms.dup
        h.areas.each { |a| (area = world.areas[a]) && area.rooms.each_value { |r| ids << r.id } }
        h.zones.each { |z| world.areas_in(z).each { |area| area.rooms.each_value { |r| ids << r.id } } }
        ids.uniq.reject { |r| h.removed?(r) }
      end

      def children(h) = @holdings.values.select { |x| x.parent_id == h.id }
      def parent(h) = holding(h.parent_id)

      def ancestors(h)
        out = []
        seen = {}
        cur = parent(h)
        while cur && !seen[cur.id]
          out << cur
          seen[cur.id] = true
          cur = parent(cur)
        end
        out
      end

      # -- history and audit ---------------------------------------------------------------------

      def history!(h, event, **info)
        entry = { "t" => now.round, "event" => event.to_s }.merge(info.transform_keys(&:to_s).compact.transform_values { |v| v.is_a?(Symbol) ? v.to_s : v })
        (h.st["history"] ||= []) << entry
        cap = policy("history_size").to_i
        h.st["history"] = h.st["history"].last(cap) if cap.positive? && h.st["history"].size > cap
        audit!(entry.merge("territory" => h.id))
        entry
      end

      def audit!(entry)
        @audit << entry
        cap = policy("audit_size").to_i
        @audit.shift(@audit.size - cap) if cap.positive? && @audit.size > cap
        Log.audit("TERRITORY #{entry['event']} #{entry['territory']} by #{entry['by']}#{entry['why'] ? " (#{entry['why']})" : ''}")
        world&.queue_write(AUDIT, -> { { "format" => 1, "log" => @audit.dup } })
      end

      def audit_log(n = 100, territory: nil)
        list = territory ? @audit.select { |e| e["territory"] == territory.to_s } : @audit
        list.last(n.to_i).reverse
      end
    end
  end
end
