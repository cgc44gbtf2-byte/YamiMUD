# frozen_string_literal: true

module YamiMUD
  module Extraction
    # Deposits, their state and what characters know (mixed into
    # Extraction::System).
    #
    # Files: extraction/deposits/<shard>.json (the state of the deposits of
    # one area: room and area deposits by the area they are in, object
    # deposits in "_objects") and extraction/people/<character id>.json.
    # Every change is queued into the world's next snapshot
    # (World#queue_write), so a deposit's quantity is written in the same
    # transaction as the items taken from it and the character who carries
    # them: a crash can't keep one without the other, and a failed write
    # is queued again with the rest of the snapshot.
    module Store
      DEPOSITS = "extraction/deposits"
      PEOPLE = "extraction/people"
      OBJECTS = "_objects"

      def store = @engine.respond_to?(:store) ? @engine.store : nil
      def deposit_path(shard) = "#{DEPOSITS}/#{safe_file(shard)}.json"
      def person_path(id) = "#{PEOPLE}/#{safe_file(id)}.json"
      def safe_file(id) = id.to_s.gsub(/[^a-zA-Z0-9_-]/, "_")

      def read_doc(path)
        pend = world&.pending_document(path)
        return nil if pend == :deleted
        return pend if pend

        store&.read_json(path)
      end

      def load_states!
        @states = {}
        @state_shard = {}
        st = store or return
        st.list(DEPOSITS).each do |rel|
          doc = read_doc(rel)
          next unless doc.is_a?(Hash) && doc["deposits"].is_a?(Hash)

          shard = doc["shard"].to_s
          doc["deposits"].each do |id, h|
            s = State.from_h(id.to_s, h)
            s.t = now if s.t > now || s.t <= 0 # (a clock that went back gives nothing)
            s.t = now unless policy("downtime_regen") # (no regrowth while the game was down)
            @states[s.id] = s
            @state_shard[s.id] = shard
          end
        rescue StandardError => e
          Log.warn("extraction: skipping #{rel}: #{e.message}")
        end
        Log.info("extraction: #{@states.size} deposit states") unless @states.empty?
      rescue StandardError => e
        Log.warn("extraction: could not read the deposits: #{e.message}")
      end

      def shard_doc(shard)
        out = {}
        @state_shard.each { |id, s| out[id] = @states[id].to_h if s == shard && @states[id] }
        { "format" => 1, "shard" => shard, "deposits" => out }
      end

      def dirty_deposit!(dep)
        shard = dep.shard
        @state_shard[dep.id] = shard
        return if @queued_shards.include?(shard)

        @queued_shards << shard
        world&.queue_write(deposit_path(shard), lambda {
          @queued_shards.delete(shard)
          shard_doc(shard)
        })
      end

      # -- people ---------------------------------------------------------------------------

      def person(c)
        id = c.respond_to?(:id) ? c.id : c.to_s
        @people[id] ||= begin
          doc = read_doc(person_path(id))
          doc.is_a?(Hash) ? Person.from_h(id, doc) : Person.new(id, c.respond_to?(:name) ? c.name : nil)
        rescue StandardError => e
          Log.warn("extraction: person #{id}: #{e.message}")
          Person.new(id)
        end
      end

      def dirty_person!(pr)
        cap = policy("knowledge").to_i
        pr.known = pr.known.sort_by { |_, v| -v["t"].to_f }.first(cap).to_h if cap.positive? && pr.known.size > cap
        world&.queue_write(person_path(pr.id), -> { pr.to_h })
      end

      # -- deposits by place ---------------------------------------------------------------------

      # A deposit record's (or object's) fields over its type's and the defaults.
      def merged_spec(data)
        type = @defs.deposit_type(data["type"])
        base = DEPOSIT_DEFAULTS.merge(type&.data || {})
        own = data.except("room", "area")
        spec = base.merge(own) do |k, a, b|
          %w[regen discovery environment fee].include?(k) && a.is_a?(Hash) && b.is_a?(Hash) ? a.merge(b) : b
        end
        spec["name"] ||= type&.name
        spec
      end

      def index_deposits!
        @deps = {}
        @by_room = Hash.new { |h, k| h[k] = [] }
        @by_area = Hash.new { |h, k| h[k] = [] }
        @obj_deps = {}
        @defs.all(:deposit).each_value do |d|
          place = d["room"] ? [:room, d["room"]] : [:area, d["area"]]
          shard = d["room"] ? d["room"].split(":").first : d["area"].to_s
          dep = Deposit.new(d.id, merged_spec(d.data), place, shard, d)
          @deps[d.id] = dep
          d["room"] ? @by_room[d["room"]] << dep : @by_area[d["area"]] << dep
        end
      end

      def deposit_by_id(id)
        id = id.to_s
        return @deps[id] if @deps.key?(id)
        return nil unless id.start_with?("obj-")

        item = world&.find(id.delete_prefix("obj-"))
        item.is_a?(Item) ? object_deposit(item) : nil
      end

      # The deposit an object is (an item whose prototype has "deposit" data).
      def object_deposit(item)
        data = item_deposit_data(item) or return nil
        cached = @obj_deps[item.id]
        return cached if cached && cached.defn.equal?(data)

        @obj_deps[item.id] = Deposit.new("obj-#{item.id}", merged_spec(data), [:object, item.id], OBJECTS, data)
      end

      def item_deposit_data(item)
        return nil unless item.is_a?(Item) && item.proto_id

        world&.prototype(item.proto_id)&.data&.[]("deposit")
      end

      # Every deposit reachable in a room: its own, its area's, and the
      # objects in it that are deposits.
      def deposits_in(room)
        return [] unless room

        list = @by_room[room.id] + (room.area ? @by_area[room.area.key] : [])
        room.contents.each do |e|
          dep = e.is_a?(Item) && object_deposit(e)
          list += [dep] if dep
        end
        list
      end

      # Whether a deposit can be worked from a room.
      def at?(dep, room)
        return false unless room

        case dep.place[0]
        when :room then dep.place[1] == room.id
        when :area then room.area&.key == dep.place[1]
        when :object then (it = world.find(dep.place[1])) && it.location.equal?(room)
        end
      end

      # The rooms a deposit is in (for messages and environmental effects).
      def room_of(dep)
        case dep.place[0]
        when :room then world.room(dep.place[1])
        when :object then (it = world.find(dep.place[1])) && (it.room || it.location)
        end
      end

      # The deposit's state, created on first use (full, or its initial).
      def state!(dep)
        @states[dep.id] ||= begin
          init = dep["initial"] || dep.capacity
          s = State.new(id: dep.id, q: init.to_f.clamp(0.0, dep.capacity), t: now, c: 0.0, deg: 0.0, x: false, fx: [],
                        out: 0.0, in: 0.0, n: 0, low: false)
          dep.state = s
          dirty_deposit!(dep)
          s
        end
        dep.state = @states[dep.id]
      end

      # An object deposit's object is gone: its state goes with it.
      def forget_object(item)
        id = "obj-#{item.id}"
        @obj_deps.delete(item.id)
        return unless @states.delete(id)

        @queued_shards.delete(OBJECTS) # (re-queue with the state gone)
        world&.queue_write(deposit_path(OBJECTS), -> { shard_doc(OBJECTS) })
        @state_shard.delete(id)
      end
    end
  end
end
