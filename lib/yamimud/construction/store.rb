# frozen_string_literal: true

module YamiMUD
  module Construction
    # What construction remembers (mixed into Construction::System).
    #
    # Files: construction/projects/<id>.json (one project: its stages, what
    # was delivered, worked and paid, its contributors and workers),
    # construction/structures/<id>.json (one structure: owners, rooms and
    # exits it made, durability, access, functions' state, upkeep),
    # construction/state.json (the sequence, descriptions awaiting
    # approval, the heartbeat) and construction/audit.json. Every change is
    # queued into the world's next snapshot (World#queue_write), with the
    # rooms it made, the items it used and the money it moved: after a
    # crash the world comes back to one consistent moment.
    #
    # Changes that move money, items, rooms or ownership run in a unit
    # (#unit: the economy's own atomic block): if anything in it fails,
    # the records, the rooms, the items and the money are put back, and
    # the events it would have published are dropped.
    module Store
      PROJECT_DIR = "construction/projects"
      STRUCTURE_DIR = "construction/structures"
      STATE = "construction/state.json"
      AUDIT = "construction/audit.json"

      def store = @engine.respond_to?(:store) ? @engine.store : nil
      def safe_file(id) = id.to_s.gsub(/[^a-zA-Z0-9_-]/, "_")

      def read_doc(path)
        pend = world&.pending_document(path)
        return nil if pend == :deleted
        return pend if pend

        store&.read_json(path)
      end

      def read_dir(dir)
        st = store or return []
        st.list(dir).filter_map do |rel|
          doc = read_doc(rel)
          doc.is_a?(Hash) && doc["id"].is_a?(String) ? doc : nil
        rescue StandardError => e
          Log.warn("construction: skipping #{rel}: #{e.message}")
          nil
        end
      end

      def load_states!
        @projects = read_dir(PROJECT_DIR).to_h { |p| [p["id"], p] }
        @structures = read_dir(STRUCTURE_DIR).to_h { |s| [s["id"], s] }
        s = read_doc(STATE)
        @state = s.is_a?(Hash) ? s : {}
        @state["seq"] = @state["seq"].to_i
        @state["pending_text"] = {} unless @state["pending_text"].is_a?(Hash)
        a = read_doc(AUDIT)
        @audit = a.is_a?(Hash) && a["log"].is_a?(Array) ? a["log"] : []
        reindex!
        Log.info("construction: #{@structures.size} structures, #{live_projects.size} projects in progress") unless @structures.empty? && @projects.empty?
      rescue StandardError => e
        Log.warn("construction: could not read construction state: #{e.message}")
      end

      def project_dirty!(p)
        id = p["id"]
        world&.queue_write("#{PROJECT_DIR}/#{safe_file(id)}.json", -> { @projects[id] ? Gear.deep_copy(@projects[id]) : :delete })
      end

      def structure_dirty!(s)
        id = s["id"]
        world&.queue_write("#{STRUCTURE_DIR}/#{safe_file(id)}.json", -> { @structures[id] ? Gear.deep_copy(@structures[id]) : :delete })
      end

      def state_dirty! = world&.queue_write(STATE, -> { Gear.deep_copy(@state) })

      def record_dirty!(r)
        return unless r.is_a?(Hash) && r["id"]

        r["id"].start_with?("p") ? project_dirty!(r) : structure_dirty!(r)
      end

      def next_id(prefix)
        @state["seq"] += 1
        state_dirty!
        "#{prefix}#{@state['seq']}"
      end

      # -- indexes ---------------------------------------------------------------------------------

      # room id -> the structure that made it; site room id -> structures
      # standing there; area key -> rooms made in it.
      def reindex!
        @room_idx = {}
        @site_idx = Hash.new { |h, k| h[k] = [] }
        @area_rooms = Hash.new(0)
        @door_idx = {}
        @objective_idx = {}
        @owner_idx = Hash.new { |h, k| h[k] = [] }
        @owned = Hash.new(0)
        @zone_count = Hash.new(0)
        @zone_rooms = Hash.new(0)
        @structures.each_value { |s| index_structure!(s, fresh: true) }
        reindex_projects!
        @networks = nil
      end

      # Adds one structure to the indexes (`fresh`: while they are being
      # rebuilt; otherwise it is new, or has grown).
      def index_structure!(s, fresh: false)
        id = s["id"]
        Array(s["rooms"]).each do |rid|
          next if @room_idx[rid] == id

          @room_idx[rid] = id
          @area_rooms[rid.split(":").first] += 1
          @zone_rooms[s["zone"]] += 1 if s["zone"]
        end
        Array(s["doors"]).each { |rid, d| @door_idx["#{rid}|#{d}"] = id }
        @objective_idx[s["objective"]] = id if s["objective"]
        return if !fresh && @site_idx[s["site"]].include?(id)

        @site_idx[s["site"]] << id if s["site"]
        @site_idx[s["target"]] << id if s["target"] && s["rev"] && s["work"] == "barrier"
        ([s["owner"]] + Array(s["co_owners"])).compact.each { |ref| @owner_idx[ref] << id }
        @owned[s["owner"]] += 1
        @owned["#{s['owner']}|#{s['blueprint']}"] += 1
        @zone_count[s["zone"]] += 1 if s["zone"]
        @networks = nil
      end

      # site room id -> the projects in progress there.
      def reindex_projects!
        @site_projects = Hash.new { |h, k| h[k] = [] }
        @projects.each_value { |p| @site_projects[p["site"]] << p["id"] if live_project?(p) }
        @live = nil
      end

      def projects_at(room_id) = @site_projects[room_id.to_s].filter_map { |id| project(id) }

      def structure(id) = id && @structures[id.to_s]
      def project(id) = id && @projects[id.to_s]
      def structures = @structures.values
      def owned_by(ref) = @owner_idx[ref.to_s].filter_map { |id| structure(id) }
      def projects = @projects.values
      def live_projects = (@live ||= @projects.values.select { |p| live_project?(p) })
      def live_project?(p) = %w[planned active].include?(p["status"])
      def made_rooms_total = @room_idx.size

      # The structure whose own room this is (nil: none).
      def structure_at(room)
        return nil unless room

        structure(@room_idx[room.is_a?(String) ? room : room.id])
      end

      # Structures standing at a site (fixtures, barriers, links, and the
      # buildings entered from it).
      def structures_on(room)
        return [] unless room

        @site_idx[room.is_a?(String) ? room : room.id].filter_map { |id| structure(id) }
      end

      # Everything a character sees from a room: the structure they are in,
      # and those standing at it.
      def structures_near(room)
        ([structure_at(room)] + structures_on(room)).compact.uniq
      end

      def find_structure(word, room = nil)
        w = word.to_s.downcase.strip
        return nil if w.empty?

        near = room ? structures_near(room) : []
        pick = lambda do |list|
          list.find { |s| s["id"] == w } || list.find { |s| s["name"].downcase == w } ||
            list.find { |s| s["name"].downcase.start_with?(w) || s["blueprint"].start_with?(w.tr(" ", "_")) } ||
            list.find { |s| s["name"].downcase.split(/[^\p{L}\p{N}]+/).any? { |x| x.start_with?(w) } }
        end
        pick.call(near) || pick.call(structures)
      end

      def find_project(word, room = nil)
        w = word.to_s.downcase.strip
        return nil if w.empty?

        list = live_projects
        near = room ? list.select { |p| p["site"] == room.id } : []
        pick = lambda do |l|
          l.find { |p| p["id"] == w } || l.find { |p| p["name"].downcase == w } ||
            l.find { |p| p["name"].downcase.start_with?(w) || p["blueprint"].start_with?(w.tr(" ", "_")) }
        end
        pick.call(near) || pick.call(list) || project(w)
      end

      # -- units -----------------------------------------------------------------------------------

      def eco = @engine.economy
      def vault = eco.vault
      def in_unit? = YamiMUD.best_effort("construction: unit") { eco.in_unit? } == true

      # One all-or-nothing change to the given records (projects and
      # structures), the state and the audit.
      def unit(*records)
        records = records.flatten.compact.uniq
        eco.atomic do
          # (registered first, so it runs last: after every guarded record is back)
          eco.on_rollback do
            reindex!
            records.each { |r| record_dirty!(r) }
            state_dirty!
          end
          records.each { |r| guard!(r) }
          eco.guard(@state) { state_dirty! }
          guard_audit!
          yield
        end
      end

      def guard!(rec) = eco.guard(rec) { record_dirty!(rec) }

      def guard_audit!
        return unless in_unit?

        copy = @audit.dup
        eco.on_rollback do
          @audit.replace(copy)
          world&.queue_write(AUDIT, -> { { "format" => 1, "log" => @audit.dup } })
        end
      end

      # A record made inside a unit is gone again if the unit fails.
      def add_record!(table, rec)
        table[rec["id"]] = rec
        @live = nil
        eco.on_rollback { table.delete(rec["id"]) && record_dirty!(rec) } if in_unit?
        record_dirty!(rec)
        rec
      end

      # A record removed inside a unit comes back if the unit fails.
      def drop_record!(table, rec)
        table.delete(rec["id"])
        eco.on_rollback { (table[rec["id"]] = rec) && record_dirty!(rec) } if in_unit?
        record_dirty!(rec)
      end

      # Events after the outermost unit commits; cancellable ones at once.
      def publish(name, **payload)
        return @engine.events.publish(name, **payload) if name.to_s.start_with?("before_") || !in_unit?

        eco.after_commit { @engine.events.publish(name, **payload) }
        nil
      end

      def after_commit(&blk) = in_unit? ? eco.after_commit(&blk) : blk.call

      # -- history and audit -----------------------------------------------------------------------

      def history!(rec, event, **info)
        entry = { "t" => now.round, "event" => event.to_s }.merge(clean(info))
        (rec["history"] ||= []) << entry
        cap = policy("history_size").to_i
        rec["history"] = rec["history"].last(cap) if cap.positive? && rec["history"].size > cap
        record_dirty!(rec)
        entry
      end

      def audit!(event, by: nil, **info)
        entry = { "t" => now.round, "event" => event.to_s, "by" => actor_ref(by) }.merge(clean(info))
        @audit << entry
        cap = policy("audit_size").to_i
        @audit.shift(@audit.size - cap) if cap.positive? && @audit.size > cap
        Log.audit("CONSTRUCTION #{event} by #{entry['by']}#{info.empty? ? '' : " #{clean(info).to_a.first(3).map { |k, v| "#{k}=#{v}" }.join(' ')}"}")
        world&.queue_write(AUDIT, -> { { "format" => 1, "log" => @audit.dup } })
        entry
      end

      def audit_log(n = 100, structure: nil, project: nil)
        list = @audit
        list = list.select { |e| e["structure"] == structure.to_s } if structure
        list = list.select { |e| e["project"] == project.to_s } if project
        list.last(n.to_i.clamp(1, 5000)).reverse
      end

      def clean(info)
        info.transform_keys(&:to_s).compact.transform_values { |v| v.is_a?(Symbol) ? v.to_s : v }
      end

      def actor_ref(by)
        case by
        when Character then "c:#{by.id}"
        when nil then "system"
        else by.to_s
        end
      end
    end
  end
end
