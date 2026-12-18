# frozen_string_literal: true

module YamiMUD
  class World
    # Expanding an existing world with a content pack's new seed content
    # (1.0.9; dependency-aware since 1.0.10). Seed areas are copied into a
    # world only once (Loader#seed_worlds!), so a pack release that adds
    # rooms, prototypes, resets, records or whole areas reaches an existing
    # world only through this:
    #
    #   bin/yamimud --expand-seeds [PACKS]            preview (read-only)
    #   bin/yamimud --expand-seeds [PACKS] --apply    back up, verify, validate, apply
    #
    # and through deployments (docs/DEPLOYMENT.md, "World expansions").
    #
    # A pack declares each expansion in content/<pack>/world/expansions/<name>.json:
    #
    #   {"format": 1, "pack": "...", "name": "1.0.10", "order": 10, "description": "...",
    #    "new_areas": ["area", ...],
    #    "additions": {"<area>": {"rooms": [ids], "exits": [{"room", "direction"}],
    #                            "prototypes": [ids], "resets": [ids],
    #                            "records": {"<type>": [keys]},
    #                            "repairs": {"prototypes": {id: [sha256...]}, "resets": {id: [...]},
    #                                        "records": {"<type>": {key: [...]}}}}}}
    #
    # (1.0.10) A repair brings a newer definition of something the pack
    # seeded earlier, and only where the world still has it exactly as one
    # of those releases seeded it (its digest, SeedExpansion.digest, is one
    # of the listed ones): a definition builders changed (or removed) is
    # left as it is, and noted.
    #
    # The data comes from the pack's seed files. Expansions are planned in
    # version order. Every addition is one item (a new area's own fields, a
    # room, an exit, a prototype, a reset, a record) with the references it
    # makes: rooms and prototypes named anywhere in its data ("area:id"),
    # an exit's two rooms, a reset's room and prototype, a room's new area.
    #
    # * Only additions: nothing the world has is changed or removed. An item
    #   already there and identical is "present"; one whose id is taken by
    #   a different definition is a conflict (a builder's room, a player's
    #   exit), as are a direction already used, coordinates already held,
    #   and two additions claiming the same id, direction or coordinates
    #   (collision indexes are updated as each item is planned).
    # * A reference to something that neither exists nor will be added
    #   fails the item. Everything that depends on a conflicting, failed or
    #   skipped item is skipped with it, and so is a new room nothing would
    #   lead to; so --skip-conflicts never leaves a dangling exit, a reset
    #   without its room or prototype, a record naming what isn't there, or
    #   a new room no one can reach.
    # * The resulting world is validated before anything is written (every
    #   exit, reset and named room or prototype resolves; no id or
    #   coordinates twice); a world that doesn't validate is never written.
    # * One storage transaction writes every changed area, the seeded list
    #   and the ledger (world/expansions.json): per expansion its state
    #   ("applied" only when every item is completed, else "partial") and
    #   each item's state: completed, skipped, failed or pending, with why.
    #   A partial expansion is resumed by running it again after the
    #   administrator resolved what stood in the way; completed items are
    #   never redone (builders' later changes to them stand). Applying is
    #   idempotent.
    # * A new area the world deliberately removed (seeded before, gone now)
    #   is not brought back.
    class SeedExpansion
      APPLIED_FILE = "world/expansions.json"
      MANIFEST_DIR = "expansions"
      KINDS = %w[area room exit prototype reset record].freeze

      Item = Struct.new(:key, :expansion, :kind, :area, :id, :data, :deps, :state, :why, keyword_init: true)

      Plan = Struct.new(:expansions, :items, :writes, :added, :already, :conflicts, :notes, :problems, :ledger,
                        keyword_init: true) do
        def empty? = writes.empty?
        def conflict? = !conflicts.empty?
        def valid? = problems.empty?
        def skipped = items.select { |i| %w[skipped failed].include?(i.state) }
        def complete?(key) = items.select { |i| i.expansion == key }.all? { |i| %w[present planned completed].include?(i.state) }
      end

      # packs: {name => pack directory}
      def initialize(store:, packs:)
        @store = store
        @packs = packs
      end

      def self.version_key(name) = name.to_s.scan(/\d+/).map(&:to_i)

      # The digest repairs compare: SHA-256 of the definition's JSON with keys sorted.
      def self.digest(obj) = OpenSSL::Digest::SHA256.hexdigest(JSON.generate(sort_deep(obj)))

      def self.sort_deep(o)
        case o
        when Hash then o.keys.sort.to_h { |k| [k, sort_deep(o[k])] }
        when Array then o.map { |x| sort_deep(x) }
        else o
        end
      end

      def self.manifests(dir)
        Dir.glob(File.join(dir, "world", MANIFEST_DIR, "*.json")).map do |f|
          m = JSON.parse(File.read(f, encoding: "UTF-8"), max_nesting: 64)
          raise ContentError, "#{f}: not an expansion manifest" unless m.is_a?(Hash) && m["format"] == 1 && m["name"].is_a?(String)

          m.merge("file" => f)
        end.sort_by { |m| [m["order"].to_i, version_key(m["name"]), m["name"]] }
      end

      def self.seeds(dir)
        Dir.glob(File.join(dir, "world", "*.json")).sort.to_h do |f|
          doc = JSON.parse(File.read(f, encoding: "UTF-8"), max_nesting: 64)
          [doc["key"].to_s, doc]
        end
      end

      # The ledger: {"pack:name" => {"state", "at", "items" => {key => {state, why}}, ...}}.
      # Entries written by 1.0.9 (no state) were complete.
      def applied = @store.read_json(APPLIED_FILE) || {}

      def self.applied?(entry) = entry.is_a?(Hash) && (entry["state"].nil? || entry["state"] == "applied")

      # Pending expansions of these packs (a quick check: no planning).
      def pending
        led = applied
        @packs.flat_map { |pack, dir| self.class.manifests(dir).map { |m| "#{pack}:#{m['name']}" } }
              .reject { |k| self.class.applied?(led[k]) }
      end

      def stored_areas
        @store.list(AREA_DIR).to_h do |rel|
          doc = @store.read_json(rel)
          [doc["key"].to_s, doc]
        end
      end

      # -- planning ----------------------------------------------------------------------

      # What would be done, without changing anything.
      def plan
        @ledger = applied
        @seeded = @store.read_json(Content::Loader::SEEDED_FILE) || {}
        @areas = stored_areas
        @notes = []
        @items = []
        expansions = []
        index_world!
        @packs.each do |pack, dir|
          seeds = self.class.seeds(dir)
          self.class.manifests(dir).each do |m|
            key = "#{pack}:#{m['name']}"
            entry = @ledger[key]
            if self.class.applied?(entry)
              @notes << "#{key}: applied #{entry['at']}"
              next
            end
            expansions << key
            @notes << "#{key}: partially applied #{entry['at']}; resuming" if entry
            collect(key, m, seeds, entry)
          end
        end
        resolve!
        work = build_work
        problems = validate(work)
        writes = @changed.keys.to_h { |ak| [ak, work[ak]] }
        conflicts = @items.select { |i| %w[skipped failed].include?(i.state) }.map { |i| "#{i.expansion}: #{i.why}" }
        added = Hash.new(0)
        already = Hash.new(0)
        @items.each do |i|
          bucket = case i.kind
                   when "area" then "areas"
                   when "prototype" then "prototypes"
                   when "repair" then "repairs"
                   else "#{i.kind}s"
                   end
          added[bucket] += 1 if i.state == "planned"
          already[bucket] += 1 if %w[present completed].include?(i.state)
        end
        Plan.new(expansions: expansions, items: @items, writes: writes, added: added, already: already,
                 conflicts: conflicts.uniq, notes: @notes, problems: problems, ledger: @ledger)
      end

      def report(plan)
        lines = []
        if plan.expansions.empty?
          lines << "No pending world expansions."
        else
          lines << "Pending: #{plan.expansions.join(', ')}"
          lines << "Would add: #{format_counts(plan.added)}" unless plan.added.empty?
          lines << "Already there (left as they are): #{format_counts(plan.already)}" unless plan.already.empty?
          lines << "Areas written: #{plan.writes.keys.sort.join(', ')}" unless plan.writes.empty?
          deps = plan.items.select { |i| i.state == "planned" && i.deps.any? { |d| d.start_with?("item:") } }.size
          lines << "Additions depending on other additions: #{deps}" if deps.positive?
        end
        roots = plan.items.select { |i| %w[skipped failed].include?(i.state) && !i.why.to_s.include?("depends on") }
        roots.each { |i| lines << "CONFLICT #{i.expansion}: #{i.why}" }
        dependents = plan.items.select { |i| %w[skipped failed].include?(i.state) && i.why.to_s.include?("depends on") }
        unless dependents.empty?
          lines << "Left out with them (they depend on a conflicting addition): #{dependents.size}"
          dependents.first(25).each { |i| lines << "  #{i.key}: #{i.why}" }
          lines << "  ... and #{dependents.size - 25} more" if dependents.size > 25
        end
        plan.problems.each { |p| lines << "INVALID #{p}" }
        plan.notes.each { |n| lines << "note: #{n}" }
        lines.join("\n")
      end

      # -- applying --------------------------------------------------------------------

      # Applies a plan in one transaction and records each expansion's items.
      # Refuses with conflicts unless skip_conflicts (the plan's writes never
      # hold a conflicting item or anything depending on one), and always
      # refuses a plan whose resulting world doesn't validate.
      def apply!(plan, skip_conflicts: false)
        raise StorageError, "the expanded world would not be valid: #{plan.problems.first(5).join('; ')}" unless plan.valid?
        raise StorageError, "conflicts: #{plan.conflicts.join('; ')}" if plan.conflict? && !skip_conflicts
        return 0 if plan.expansions.empty?

        ledger = applied
        now = Time.now.utc.iso8601
        seeded = @store.read_json(Content::Loader::SEEDED_FILE) || {}
        plan.expansions.each do |key|
          old = ledger[key].is_a?(Hash) ? ledger[key] : {}
          states = Hash(old["items"]).dup
          plan.items.select { |i| i.expansion == key }.each do |i|
            states[i.key] = case i.state
                            when "planned", "present", "completed" then { "state" => "completed" }
                            else { "state" => i.state, "why" => i.why }
                            end
          end
          complete = states.values.all? { |s| s["state"] == "completed" }
          ledger[key] = { "state" => complete ? "applied" : "partial", "at" => now, "first_at" => old["first_at"] || old["at"] || now,
                          "counts" => states.values.group_by { |s| s["state"] }.transform_values(&:size), "items" => states,
                          "runs" => Array(old["runs"]).last(19) + [{ "at" => now, "added" => plan.added.to_h, "skip_conflicts" => skip_conflicts }] }
        end
        Faults.check!(:expansion_apply, path: APPLIED_FILE)
        @store.transaction do |tx|
          plan.writes.each { |ak, doc| tx.write_json("#{AREA_DIR}/#{ak}.json", doc) }
          plan.writes.each_key { |ak| seeded[ak] ||= { "pack" => "expansion", "at" => now } }
          tx.write_json(APPLIED_FILE, ledger)
          tx.write_json(Content::Loader::SEEDED_FILE, seeded)
        end
        plan.writes.size
      end

      private

      def format_counts(h) = h.sort.map { |k, v| "#{v} #{k}" }.join(", ")

      def copy(obj) = JSON.parse(JSON.generate(obj))

      # -- indexes of what the world has ------------------------------------------------

      def index_world!
        @room_area = {}   # room id => area key
        @rooms = {}       # room id => room hash (as stored)
        @coords = {}      # coords => room id
        @protos = {}      # proto id => data
        @exits = {}       # [room, dir] => to
        @resets = {}      # [area, id] => reset
        @records = {}     # [area, type, key] => record
        @areas.each do |ak, doc|
          Array(doc["rooms"]).each do |r|
            @room_area[r["id"]] = ak
            @rooms[r["id"]] = r
            @coords[Array(r["coords"])] = r["id"] if r["coords"]
            Array(r["exits"]).each { |e| @exits[[r["id"], e["direction"]]] = e["to"] }
          end
          Array(doc["prototypes"]).each { |p| @protos[p["id"]] = p }
          Array(doc["resets"]).each { |x| @resets[[ak, x["id"]]] = x }
          Hash(doc["records"]).each { |type, recs| Hash(recs).each { |k, v| @records[[ak, type, k]] = v } }
        end
        @planned = {} # item key => Item (collision index of planned additions)
      end

      # -- collecting items --------------------------------------------------------------

      def collect(key, m, seeds, entry)
        done = Hash(entry && entry["items"])
        add = lambda do |kind, area, id, data, deps|
          ik = "#{kind}:#{area}:#{id}"
          state = done.dig(ik, "state") == "completed" ? "completed" : "pending"
          @items << Item.new(key: ik, expansion: key, kind: kind, area: area, id: id, data: data, deps: deps, state: state)
        end
        Array(m["new_areas"]).each do |ak|
          seed = seeds[ak]
          unless seed
            add.call("area", ak, ak, nil, [])
            fail_item(@items.last, "new area #{ak} has no seed file", state: "failed")
            next
          end
          if @seeded.key?(ak) && !@areas.key?(ak)
            @notes << "#{key}: area #{ak} was seeded once and has since been removed: not brought back"
            next
          end
          shell = seed.reject { |k, _| %w[rooms prototypes resets records].include?(k) }
          add.call("area", ak, ak, shell, [])
          add_area_parts(add, ak, seed, all: true)
        end
        Hash(m["additions"]).each do |ak, adds|
          seed = seeds[ak]
          unless seed
            @notes << "#{key}: no seed file for #{ak}: its additions are left out"
            next
          end
          unless @areas.key?(ak) || @items.any? { |i| i.kind == "area" && i.id == ak }
            @notes << "#{key}: area #{ak} is not in this world: its additions are left out"
            next
          end
          add_area_parts(add, ak, seed, rooms: adds["rooms"], prototypes: adds["prototypes"], resets: adds["resets"],
                                        records: adds["records"], exits: adds["exits"])
          rep = Hash(adds["repairs"])
          Hash(rep["prototypes"]).each do |id, from|
            p = Array(seed["prototypes"]).find { |x| x["id"] == id }
            add.call("repair", ak, "prototype/#{id}", p && { "kind" => "prototype", "id" => id, "data" => p, "from" => Array(from) }, [])
          end
          Hash(rep["resets"]).each do |id, from|
            r = Array(seed["resets"]).find { |x| x["id"] == id }
            add.call("repair", ak, "reset/#{id}", r && { "kind" => "reset", "id" => id, "data" => r, "from" => Array(from) }, [])
          end
          Hash(rep["records"]).each do |type, keys|
            Hash(keys).each do |rk, from|
              rec = seed.dig("records", type, rk)
              add.call("repair", ak, "record/#{type}/#{rk}", rec && { "kind" => "record", "type" => type, "id" => rk, "data" => rec, "from" => Array(from) }, [])
            end
          end
        end
      end

      def add_area_parts(add, ak, seed, all: false, rooms: nil, prototypes: nil, resets: nil, records: nil, exits: nil)
        shell = all ? ["item:area:#{ak}:#{ak}"] : []
        pick = ->(list, ids) { all ? Array(list) : Array(ids).map { |id| Array(list).find { |x| x["id"] == id } || { "id" => id, "missing" => true } } }
        pick.call(seed["rooms"], rooms).each do |r|
          add.call("room", ak, r["id"], r["missing"] ? nil : r.reject { |k, _| k == "exits" }, shell.dup)
          Array(r["exits"]).each { |e| add.call("exit", ak, "#{r['id']}>#{e['direction']}", e.merge("from" => r["id"]), []) } unless r["missing"]
        end
        Array(exits).each do |x|
          want = Array(seed["rooms"]).find { |r| r["id"] == x["room"] }&.dig("exits")&.find { |e| e["direction"] == x["direction"] }
          add.call("exit", ak, "#{x['room']}>#{x['direction']}", want&.merge("from" => x["room"]), [])
        end
        pick.call(seed["prototypes"], prototypes).each { |p| add.call("prototype", ak, p["id"], p["missing"] ? nil : p, shell.dup) }
        pick.call(seed["resets"], resets).each { |x| add.call("reset", ak, x["id"], x["missing"] ? nil : x, shell.dup) }
        recs = all ? Hash(seed["records"]).transform_values(&:keys) : Hash(records)
        recs.each do |type, keys|
          Array(keys).each do |rk|
            rec = seed.dig("records", type, rk)
            add.call("record", ak, "#{type}/#{rk}", rec && { "type" => type, "key" => rk, "data" => rec }, shell.dup)
          end
        end
      end

      def fail_item(item, why, state: "skipped")
        item.state = state
        item.why = why
      end

      # -- resolving: conflicts, references, dependents, reachability ---------------------

      def resolve!
        area_keys = (@areas.keys + @items.select { |i| i.kind == "area" }.map(&:id)).uniq
        @ref_re = /(?<![A-Za-z0-9_])(#{area_keys.map { |a| Regexp.escape(a) }.join('|')}):([A-Za-z0-9_]+)/
        @items.each { |i| check_item(i) if i.state == "pending" }
        # references: to the world, to planned items, or to nothing
        # (an addition naming an id it adds itself means its own definition,
        # even where the world has a different one under that id: if that
        # addition is left out, so is everything naming it)
        by_room = {}
        by_proto = {}
        @items.each do |i|
          next if i.data.nil?

          by_room[i.id] ||= i if i.kind == "room"
          by_proto[i.id] ||= i if i.kind == "prototype"
        end
        @items.each do |i|
          next unless i.state == "pending"

          refs(i).each do |kind, ref|
            if (dep = (kind == :room ? by_room[ref] : by_proto[ref]) || by_room[ref] || by_proto[ref])
              i.deps << "item:#{dep.key}" unless %w[completed present].include?(dep.state)
            elsif !(@rooms.key?(ref) || @protos.key?(ref))
              fail_item(i, "#{i.key} refers to #{ref}, which neither exists nor is added", state: "failed")
              break
            end
          end
        end
        loop do
          changed = propagate!
          changed |= unreachable!
          break unless changed
        end
        @items.each { |i| i.state = "planned" if i.state == "pending" }
      end

      # Conflicts of one item with the world and with what is already planned.
      def check_item(i)
        return fail_item(i, "#{i.kind} #{i.id} is not in the seed", state: "failed") if i.data.nil?

        case i.kind
        when "area"
          i.state = "present" if @areas.key?(i.id)
        when "room"
          if (have = @rooms[i.id])
            return i.state = "present" if same?(have.reject { |k, _| k == "exits" }, i.data)

            return fail_item(i, "room #{i.id} already exists#{@room_area[i.id] == i.area ? '' : " in #{@room_area[i.id]}"} with a different definition (a builder's?)")
          end
          if (twin = @planned["room:#{i.id}"])
            return fail_item(i, "room #{i.id} is added twice (#{twin.expansion}, #{i.expansion}) with different definitions") unless same?(twin.data, i.data)

            return i.state = "present"
          end
          if i.data["coords"] && (held = @coords[Array(i.data["coords"])])
            return fail_item(i, "#{i.id} would stand on #{held}'s coordinates #{i.data['coords'].inspect}")
          end
          @coords[Array(i.data["coords"])] = i.id if i.data["coords"]
          @planned["room:#{i.id}"] = i
        when "exit"
          from = i.data["from"]
          to = @exits[[from, i.data["direction"]]]
          if to
            return i.state = "present" if to == i.data["to"]

            return fail_item(i, "#{from} already has an exit #{i.data['direction']} (to #{to}); the expansion's goes to #{i.data['to']}")
          end
          @exits[[from, i.data["direction"]]] = i.data["to"]
          @planned["exit:#{i.id}"] = i
        when "prototype"
          if (have = @protos[i.id])
            return i.state = "present" if same?(have, i.data)

            return fail_item(i, "prototype #{i.id} already exists with a different definition")
          end
          return fail_item(i, "prototype #{i.id} is added twice with different definitions") if (twin = @planned["prototype:#{i.id}"]) && !same?(twin.data, i.data)
          return i.state = "present" if twin

          @planned["prototype:#{i.id}"] = i
        when "reset"
          if (have = @resets[[i.area, i.id]])
            return i.state = "present" if same?(have, i.data)

            return fail_item(i, "reset #{i.area}##{i.id} already exists with a different rule")
          end
          @resets[[i.area, i.id]] = i.data
        when "repair"
          have = case i.data["kind"]
                 when "prototype" then @protos[i.data["id"]]
                 when "reset" then @resets[[i.area, i.data["id"]]]
                 else @records[[i.area, i.data["type"], i.data["id"]]]
                 end
          return fail_item(i, "#{i.id}: no longer in this world; its newer definition is left out", state: "completed").tap { @notes << i.why } if have.nil?
          return i.state = "present" if same?(have, i.data["data"])
          unless i.data["from"].include?(self.class.digest(have))
            fail_item(i, "#{i.id} was changed in this world; it is kept as it is (the pack's newer definition is left out)", state: "completed")
            @notes << i.why
          end
        when "record"
          k = [i.area, i.data["type"], i.data["key"]]
          if (have = @records[k])
            return i.state = "present" if same?(have, i.data["data"])

            return fail_item(i, "#{i.data['type']} #{i.data['key']} already exists in #{i.area} with a different definition")
          end
          @records[k] = i.data["data"]
        end
      end

      def same?(a, b) = JSON.generate(self.class.sort_deep(a)) == JSON.generate(self.class.sort_deep(b))

      # [[:room | :proto | :any, id]] an item refers to.
      def refs(i)
        out = []
        case i.kind
        when "exit"
          out << [:room, i.data["from"]] << [:room, i.data["to"]]
          out.concat(scan(i.data.reject { |k, _| %w[from to direction].include?(k) }))
        when "reset"
          out << [:room, i.data["room"]] << [:proto, i.data["proto"]]
        when "room"
          out.concat(scan(i.data.reject { |k, _| k == "id" }))
        when "prototype"
          out.concat(scan(i.data.reject { |k, _| k == "id" }))
        when "record"
          out.concat(scan(i.data["data"]))
        when "repair"
          out.concat(scan(i.data["kind"] == "prototype" ? i.data["data"].reject { |k, _| k == "id" } : i.data["data"]))
        end
        out.uniq.reject { |_, id| id == i.id || (i.kind == "repair" && id == i.data["id"]) }
      end

      def scan(obj, out = [])
        case obj
        when Hash then obj.each_value { |v| scan(v, out) }
        when Array then obj.each { |v| scan(v, out) }
        when String then obj.scan(@ref_re) { |a, b| out << [:any, "#{a}:#{b}"] }
        end
        out
      end

      def live?(i) = %w[pending present completed].include?(i.state)

      # Skips everything depending on a skipped or failed item. True if
      # anything changed.
      def propagate!
        gone = @items.reject { |i| live?(i) }.to_h { |i| ["item:#{i.key}", i] }
        changed = false
        @items.each do |i|
          next unless i.state == "pending"

          bad = i.deps.find { |d| gone.key?(d) } or next
          fail_item(i, "#{i.key} depends on #{bad.delete_prefix('item:')}, which is left out (#{gone[bad].why})")
          gone["item:#{i.key}"] = i
          changed = true
        end
        changed
      end

      # New rooms nothing would lead to are left out (with everything in
      # them). True if anything changed.
      def unreachable!
        fresh = @items.select { |i| i.kind == "room" && i.state == "pending" }.to_h { |i| [i.id, i] }
        return false if fresh.empty?

        graph = Hash.new { |h, k| h[k] = [] }
        @rooms.each { |id, r| Array(r["exits"]).each { |e| graph[id] << e["to"] } }
        @items.each { |i| graph[i.data["from"]] << i.data["to"] if i.kind == "exit" && live?(i) }
        seen = Set.new(@rooms.keys)
        queue = @rooms.keys.dup
        until queue.empty?
          graph[queue.shift].each do |to|
            next if seen.include?(to)

            seen << to
            queue << to
          end
        end
        lost = fresh.reject { |id, _| seen.include?(id) }
        lost.each_value { |i| fail_item(i, "#{i.id} would be unreachable (no exit would lead to it)") }
        !lost.empty?
      end

      # -- the resulting world ---------------------------------------------------------------

      def build_work
        work = @areas.transform_values { |d| copy(d) }
        @changed = {}
        @items.each do |i|
          next unless i.state == "planned"

          case i.kind
          when "area"
            work[i.id] = copy(i.data).merge("rooms" => [], "prototypes" => [], "resets" => [], "records" => {})
          when "room"
            (work[i.area]["rooms"] ||= []) << copy(i.data).merge("exits" => [])
          when "prototype" then (work[i.area]["prototypes"] ||= []) << copy(i.data)
          when "reset" then (work[i.area]["resets"] ||= []) << copy(i.data)
          when "record"
            ((work[i.area]["records"] ||= {})[i.data["type"]] ||= {})[i.data["key"]] = copy(i.data["data"])
          when "repair"
            doc = work[i.area]
            case i.data["kind"]
            when "prototype"
              list = (doc["prototypes"] ||= [])
              idx = list.index { |x| x["id"] == i.data["id"] }
              idx ? list[idx] = copy(i.data["data"]) : (next)
            when "reset"
              list = (doc["resets"] ||= [])
              idx = list.index { |x| x["id"] == i.data["id"] }
              idx ? list[idx] = copy(i.data["data"]) : (next)
            else
              ((doc["records"] ||= {})[i.data["type"]] ||= {})[i.data["id"]] = copy(i.data["data"])
            end
          end
          @changed[i.area] = true unless i.kind == "exit"
        end
        rooms = work.transform_values { |d| Array(d["rooms"]).to_h { |r| [r["id"], r] } }
        @items.each do |i|
          next unless i.kind == "exit" && i.state == "planned"

          ak = rooms.find { |_, rs| rs.key?(i.data["from"]) }&.first or next
          room = rooms[ak][i.data["from"]]
          (room["exits"] ||= []) << copy(i.data.reject { |k, _| k == "from" })
          @changed[ak] = true
        end
        work
      end

      # Problems of the resulting world (only what this plan touches, and
      # everything it brings).
      def validate(work)
        problems = []
        rooms = {}
        protos = {}
        coords = {}
        work.each do |ak, doc|
          Array(doc["rooms"]).each do |r|
            problems << "room #{r['id']} twice (#{rooms[r['id']]}, #{ak})" if rooms.key?(r["id"])
            rooms[r["id"]] = ak
            if r["coords"]
              c = Array(r["coords"])
              problems << "#{r['id']} and #{coords[c]} on the same coordinates #{c.inspect}" if coords.key?(c) && @changed[ak]
              coords[c] = r["id"]
            end
          end
          Array(doc["prototypes"]).each { |p| protos[p["id"]] = true }
        end
        brought = @items.select { |i| i.state == "planned" }
        brought.each do |i|
          case i.kind
          when "exit"
            problems << "exit #{i.id} leads to #{i.data['to']}, which won't exist" unless rooms.key?(i.data["to"])
            problems << "exit #{i.id} starts at #{i.data['from']}, which won't exist" unless rooms.key?(i.data["from"])
          when "reset"
            problems << "reset #{i.area}##{i.id}: no room #{i.data['room']}" unless rooms.key?(i.data["room"])
            problems << "reset #{i.area}##{i.id}: no prototype #{i.data['proto']}" unless protos.key?(i.data["proto"])
          end
          next if %w[exit reset].include?(i.kind)

          refs(i).each { |_, ref| problems << "#{i.key} names #{ref}, which won't exist" unless rooms.key?(ref) || protos.key?(ref) }
        end
        problems.uniq
      end
    end
  end
end
