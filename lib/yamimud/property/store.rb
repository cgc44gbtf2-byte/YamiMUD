# frozen_string_literal: true

module YamiMUD
  module Property
    # Properties, their state and where they are (mixed into
    # Property::System).
    #
    # Files: property/state/<id>.json (one property's state, Estate),
    # property/global.json (the heartbeat that measures downtime, belongings
    # held for their owners) and property/audit.json (every change of
    # owners, leases, permissions, rooms and money, with who made it).
    # Every change is queued into the world's next snapshot
    # (World#queue_write), so ownership is written in the same transaction
    # as the money paid for it.
    #
    # Where a room is: an index from room ids to properties, so the
    # property of a room is one hash lookup whatever the number of them.
    module Store
      STATE_DIR = "property/state"
      GLOBAL = "property/global.json"
      AUDIT = "property/audit.json"

      def store = @engine.respond_to?(:store) ? @engine.store : nil
      def state_path(id) = "#{STATE_DIR}/#{id.to_s.gsub(/[^a-zA-Z0-9_-]/, '_')}.json"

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
            @states[doc["id"]] = doc if doc.is_a?(Hash) && doc["id"].is_a?(String)
          rescue StandardError => e
            Log.warn("property: skipping #{rel}: #{e.message}")
          end
        end
        g = read_doc(GLOBAL)
        @global = g.is_a?(Hash) ? g : {}
        @global["held"] = {} unless @global["held"].is_a?(Hash)
        a = read_doc(AUDIT)
        @audit = a.is_a?(Hash) && a["log"].is_a?(Array) ? a["log"] : []
      rescue StandardError => e
        Log.warn("property: could not read the properties: #{e.message}")
      end

      def dirty!(p)
        @states[p.id] = p.st
        id = p.id
        world&.queue_write(state_path(id), -> { Gear.deep_copy(@states[id]) })
      end

      def dirty_global! = world&.queue_write(GLOBAL, -> { Gear.deep_copy(@global) })

      def fresh_state(d)
        owners = d["owners"] || {}
        st = { "id" => d.id, "owners" => owners, "since" => now.round, "history" => [] }
        if d["listed"] && owners.empty? && (d["price"] || @defs.type(d["type"])&.[]("price"))
          st["listing"] = { "price" => (d["price"] || @defs.type(d["type"])["price"]).to_f.ceil, "by" => "system", "since" => now.round }
        end
        st
      end

      def build_estates!
        @estates = {}
        @defs.all(:property).each_value do |d|
          type = @defs.type(d["type"]) or next
          st = @states[d.id] ||= fresh_state(d)
          @estates[d.id] = Estate.new(d.id, d, type, st)
        end
        reindex!
      end

      def estate(id) = id && @estates[id.to_s]
      def estates = @estates.values

      def find_estate(word)
        w = word.to_s.downcase.strip
        return nil if w.empty?

        @estates[w] || @estates[w.tr(' ', '_')] || @estates.values.find { |p| p.name.downcase == w } ||
          @estates.values.find { |p| p.id.start_with?(w) || p.name.downcase.start_with?(w) } ||
          @estates.values.find { |p| p.name.downcase.split(/[^\p{L}\p{N}]+/).any? { |x| x.start_with?(w) } }
      end

      def reindex!
        @room_idx = {}
        @estates.each_value { |p| p.rooms.each { |r| @room_idx[r] = p } }
      end

      # The property a room belongs to (nil: none).
      def at(room)
        return nil unless room && @room_idx

        @room_idx[room.is_a?(String) ? room : room.id]
      end

      def live_rooms(p) = p.rooms.filter_map { |r| world.room(r) }

      # Ways out of a property: [[room, exit, outside room id]].
      def borders(p)
        mine = p.rooms
        live_rooms(p).flat_map do |r|
          r.exits.values.filter_map { |ex| mine.include?(ex.to.to_s) ? nil : [r, ex, ex.to.to_s] }
        end
      end

      # Where someone stands outside it (its front door): the first
      # entrance's outer side, else the first way out.
      def exterior(p)
        e = Array(p["entrances"]).first
        if e
          rid, dir = e.split(":").then { |a| [a[0, 2].join(":"), a[2]] }
          to = world.room(rid)&.exits&.[](dir)&.to
          return world.room(to) if to
        end
        b = borders(p).first
        b && world.room(b[2])
      end

      # -- history, statements and audit -------------------------------------------------------

      def history!(p, event, **info)
        entry = { "t" => now.round, "event" => event.to_s }.merge(info.transform_keys(&:to_s).compact.transform_values { |v| v.is_a?(Symbol) ? v.to_s : v })
        (p.st["history"] ||= []) << entry
        cap = policy("history_size").to_i
        p.st["history"] = p.st["history"].last(cap) if cap.positive? && p.st["history"].size > cap
        audit!(entry.merge("property" => p.id))
        entry
      end

      def statement!(p, what, amount, currency, **info)
        (p.st["statement"] ||= []) << { "t" => now.round, "what" => what.to_s, "amount" => amount, "currency" => currency }.merge(info.transform_keys(&:to_s))
        cap = policy("statement_size").to_i
        p.st["statement"] = p.st["statement"].last(cap) if cap.positive? && p.st["statement"].size > cap
      end

      def audit!(entry)
        @audit << entry
        cap = policy("audit_size").to_i
        @audit.shift(@audit.size - cap) if cap.positive? && @audit.size > cap
        Log.audit("PROPERTY #{entry['event']} #{entry['property']} by #{entry['by']}")
        world&.queue_write(AUDIT, -> { { "format" => 1, "log" => @audit.dup } })
      end

      def audit_log(n = 100, property: nil)
        list = property ? @audit.select { |e| e["property"] == property.to_s } : @audit
        list.last(n.to_i).reverse
      end

      def op_id(p, what)
        p.st["ops"] = p.st["ops"].to_i + 1
        "property:#{p.id}:#{what}:#{p.st['ops']}:#{p.st['since']}"
      end
    end
  end
end
