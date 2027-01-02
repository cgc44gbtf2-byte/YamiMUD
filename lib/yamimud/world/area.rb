# frozen_string_literal: true

module YamiMUD
  # A named group of rooms, prototypes, reset rules and records, saved as one
  # JSON file (world/areas/<key>.json). An area may sit inside a zone of the
  # geography (`parent`) and inherit its environment, rules and
  # restrictions. Builders are granted edit rights per area (and per zone,
  # see Zone#owners).
  #
  # A reset is a hash: { "id", "type" => "npc"|"item", "proto", "room", "limit" }
  class Area
    FORMAT = 2

    attr_reader :key, :rooms, :prototypes, :resets, :builders, :flags, :env, :rules, :restrictions, :records,
                :dirty, :def_version
    attr_accessor :name, :reset_interval, :props, :parent, :description, :next_id

    # Placeholder spliced out of generated JSON (random, so no text in a
    # document can collide with it).
    ROOMS_MARK = "\u0001#{SecureRandom.hex(12)}\u0001".freeze

    # Definition changes bump def_version (drafts compare it to detect live
    # edits) and invalidate cached JSON:
    #   dirty = true      unknown change: every room is re-serialised
    #   room_changed(r)   only room r is re-serialised
    #   meta_changed!     area fields, prototypes, resets, records
    def dirty=(value)
      @dirty = value
      return unless value

      World.dirty_mark!
      @def_version += 1
      @room_json = {}
    end

    def room_changed(room)
      @dirty = true
      World.dirty_mark!
      @def_version += 1
      @room_json&.delete(room.id)
    end

    def meta_changed!
      @dirty = true
      World.dirty_mark!
      @def_version += 1
    end

    # A save failed: still unsaved, but nothing changed.
    def mark_unsaved! = (World.dirty_mark! && (@dirty = true))

    # The area definition as JSON, assembled from cached per-room JSON, so a
    # change to one room of a large area costs one room's serialisation.
    def definition_json
      return @def_json if @def_json && @def_json_version == @def_version

      frags = (@room_json ||= {})
      rooms_json = rooms.keys.sort.map { |id| frags[id] ||= JSON.generate(rooms[id].to_h) }
      json = JSON.generate(meta_h.merge("rooms" => ROOMS_MARK)).sub(JSON.generate(ROOMS_MARK)) { "[#{rooms_json.join(',')}]" }
      @def_json_version = @def_version
      @def_json = json
    end

    # Installs pre-serialised room JSON (publishing serialises the draft in
    # slices beforehand; equal room definitions give equal JSON).
    def seed_room_json(map)
      (@room_json ||= {}).merge!(map)
    end

    def cached_room_json(id) = @room_json&.[](id)

    # Serialises rooms without cached JSON, a slice at a time inside a job.
    def warm_json!
      frags = (@room_json ||= {})
      rooms.values.each_with_index do |room, i|
        Jobs.checkpoint if (i & 63).zero?
        frags[room.id] ||= JSON.generate(room.to_h)
      end
      self
    end

    def drop_json_cache!
      @room_json = {}
      @def_json = nil
    end

    def initialize(key:, name:, builders: [], reset_interval: 600, flags: [], props: {})
      raise ValidationError, "invalid area key #{key.inspect}" unless ID.key?(key.to_s)

      @key = key.to_s
      @name = name.to_s
      @builders = Array(builders).map(&:to_s)
      @reset_interval = [reset_interval.to_i, 10].max
      @flags = Set.new(Array(flags).map(&:to_s))
      @props = Props.check!(props || {})
      @rooms = {}
      @prototypes = {}
      @resets = []
      @dirty = false
      @def_version = 0
      @room_json = {}
      @parent = nil
      @description = ""
      @env = {}.freeze
      @rules = {}.freeze
      @restrictions = [].freeze
      @records = {}
      @next_id = 1
    end

    # Reads the format-2 fields (format-1 files simply lack them).
    def load_extras(h)
      @parent = h["parent"]
      @description = h["description"].to_s
      replace_env(Attributes.read(h, "env", "env_map"))
      replace_rules(h["rules"] || {})
      replace_restrictions(h["restrictions"] || [])
      @records = Records.check_all(h["records"] || {})
      @next_id = [h["next_id"].to_i, 1].max
      @def_version = h["version"].to_i
      self
    end

    def replace_env(h) = (@env = Attributes.check_hash(h, inheritable_only: true).freeze)
    def replace_rules(h) = (@rules = Attributes.check_rules(h).freeze)
    def replace_restrictions(list) = (@restrictions = Attributes.check_flags(list).freeze)

    def room_ref(room_key) = ID.ref(key, room_key)

    # Next free key with a prefix ("r" -> r0001, r0002, ...), never reused.
    def allocate_key(prefix, taken = nil)
      loop do
        candidate = format("%s%04d", prefix, @next_id)
        @next_id += 1
        ref = room_ref(candidate)
        next if rooms.key?(ref) || prototypes.key?(ref) || taken&.include?(ref)

        meta_changed!
        return candidate
      end
    end

    def to_h = meta_h.merge("rooms" => rooms.values.sort_by(&:id).map(&:to_h))

    # Everything but the rooms (key order matches to_h).
    def meta_h
      older, newer, copy = Attributes.split(env)
      {
        "format" => FORMAT, "key" => key, "name" => name, "parent" => parent, "description" => description,
        "version" => def_version, "builders" => builders, "reset_interval" => reset_interval,
        "flags" => flags.to_a.sort, "props" => Attributes.with_copy(props, copy), "env" => older, "env_map" => newer, "rules" => rules,
        "restrictions" => restrictions, "next_id" => next_id, "rooms" => nil,
        "prototypes" => prototypes.values.sort_by(&:id).map(&:to_h),
        "resets" => resets, "records" => records
      }.reject { |k, v| %w[parent description env_map].include?(k) && (v.nil? || v == "") }
    end
  end
end
