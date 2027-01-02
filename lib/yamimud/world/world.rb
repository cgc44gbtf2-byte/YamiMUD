# frozen_string_literal: true

module YamiMUD
  # The in-memory game world: entity registry, areas, prototypes, spawning,
  # movement, resets and persistence of world files.
  #
  # Files:
  #   world/areas/<key>.json  - static area definitions (builder-authored)
  #   world/state/<key>.json  - dynamic state of an area (items in its rooms)
  #   world/state.json        - legacy (schema 1) dynamic state, still readable
  #
  # Persistence model ("consistent snapshots"): every change to persisted
  # ownership marks its owner dirty (a character, or an area's state).
  # A snapshot writes every dirty owner in ONE journalled transaction and
  # stamps each file with the same increasing sequence number. Files on disk
  # therefore always describe a single moment, so a crash can roll the
  # world back to the last snapshot but can never duplicate or lose an item
  # between two owners. If a duplicate id is ever found on load (e.g. data
  # damaged by hand), the copy from the newest snapshot wins and the other
  # is suppressed -- it is never re-numbered into a second item.
  class World
    # Times any area or the geography was marked as changed (0.28.0): a unit
    # of work compares it before and after instead of counting dirty areas.
    @dirty_marks = 0
    class << self
      attr_reader :dirty_marks

      def dirty_mark! = (@dirty_marks += 1)
    end

    AREA_DIR = "world/areas"
    STATE_DIR = "world/state"
    STATE_FILE = "world/state.json"
    STATE_FORMAT = 3 # rooms map to {"items": [...], "npcs": [...]}; format 2 (item arrays) still read
    # What a snapshot contained (to re-mark it dirty if the write fails).
    SnapshotInfo = Struct.new(:seq, :characters, :states, :definitions, :geography, :extra, keyword_init: true)
    attr_reader :areas, :events, :scheduler, :store, :duplicates_suppressed
    attr_accessor :behavior_runner, :snapshot_seq, :on_transfer, :routine_runner, :brain, :interactions, :transfer_guard
    # The economy (Economy::System): purses are ledger accounts when set.
    attr_accessor :economy

    include DirtyTracking
    include Persistence
    include EarlierSaves
    include Inheritance
    include Spatial
    include Movement
    include Publishing

    # world.hierarchy levels (set before load!).
    attr_accessor :hierarchy

    def initialize(store:, events:, scheduler:)
      @store = store
      @events = events
      @scheduler = scheduler
      @areas = {}
      @entities = {}
      @prototypes = {}
      @characters = {}
      @spawn_index = Hash.new { |h, k| h[k] = Set.new }
      @state_dirty = false
      @reset_tasks = {}
      @dirty_characters = Set.new
      @dirty_states = Set.new
      @dirty_rooms = Set.new
      @mutations = 0
      @room_json = {} # room id => serialised items fragment (nil = empty)
      @snapshot_seq = 0
      @duplicates_suppressed = 0
      @on_transfer = nil
    end

    # ---- registry --------------------------------------------------------

    # on_conflict:
    #   :raise  - duplicate ids are an error (default)
    #   :dedupe - keep whichever copy comes from the newer snapshot and drop
    #             the other (used when loading saved data)
    #   :reid   - give the newcomer a fresh id (kept for API compatibility;
    #             the engine no longer uses it because it duplicates items)
    def register(entity, on_conflict: :raise)
      existing = @entities[entity.id]
      if existing && !existing.equal?(entity)
        case on_conflict
        when :reid
          new_id = ID.generate(entity.id.split("-", 2).first)
          Log.warn("entity id collision on #{entity.id} (#{entity.name}); reassigned to #{new_id}")
          entity.reassign_id!(new_id)
        when :dedupe
          return nil unless resolve_duplicate(existing, entity)
        else
          raise ValidationError, "duplicate entity id #{entity.id}"
        end
      end
      @entities[entity.id] = entity
      entity.world = self
      @spawn_index[entity.spawned_by] << entity if entity.respond_to?(:spawned_by) && entity.spawned_by
      entity.contents.dup.each { |c| register(c, on_conflict: on_conflict) } if entity.respond_to?(:contents)
      if entity.is_a?(Mobile)
        behavior_runner&.attach(entity)
        routine_runner&.attach(entity)
        brain&.attach(entity)
      elsif entity.is_a?(Item)
        interactions&.attach(entity)
      end
      vehicle_index&.attach(entity) unless entity.is_a?(Item) || entity.is_a?(Room)
      entity
    end

    # Vehicles::System: indexes controllable entities and occupants as they
    # are registered (no scans of the world).
    attr_accessor :vehicle_index
    # Vehicles::System while vehicles are enabled: extra room-view lines.
    attr_accessor :view_extension

    # Systems that add a line under a room's title and description
    # (territory): objects answering room_annotation(room, viewer) with a
    # line or nil.
    def room_annotators = (@room_annotators ||= [])
    # The Appearance::System (always set once world systems start; dormant
    # unless a pack defines appearance): person references in text are
    # resolved through it.
    attr_accessor :appearance

    def unregister(entity)
      drop_fragment(entity)
      entity.contents.dup.each { |c| unregister(c) } if entity.respond_to?(:contents)
      if entity.is_a?(Mobile)
        behavior_runner&.detach(entity)
        routine_runner&.detach(entity)
        brain&.detach(entity)
      elsif entity.is_a?(Item)
        interactions&.detach(entity)
      end
      if entity.is_a?(Actor)
        interactions&.forget_user(entity)
        @travelling&.delete(entity) # (the walk itself is a task of theirs, and ends below)
      end
      vehicle_index&.detach(entity) unless entity.is_a?(Item) || entity.is_a?(Room)
      @scheduler.cancel_owner(entity)
      if entity.is_a?(Room) # (a room removed by publishing: its saved fragment and dirty mark go too)
        @dirty_rooms.delete(entity.id)
        @room_json.delete(entity.id)
      end
      @entities.delete(entity.id) if @entities[entity.id].equal?(entity)
      release_spawn(entity)
      entity.world = nil
      entity
    end

    def find(id) = @entities[id.to_s]
    def entity_count = @entities.size
    def each_entity(&) = @entities.each_value(&)
    def rooms = @areas.values.flat_map { |a| a.rooms.values }
    def npcs = @entities.values.grep(Mobile)
    def each_item(&) = @entities.each_value { |e| yield e if e.is_a?(Item) }

    def room(ref)
      e = @entities[ref.to_s]
      e.is_a?(Room) ? e : nil
    end

    def prototype(ref) = @prototypes[ref.to_s]
    def each_prototype(&) = @prototypes.each_value(&)
    def prototype_ids = @prototypes.keys
    def players = @characters.values
    def character(name) = @characters[name.to_s.downcase]
    def spawned_count(tag) = @spawn_index.key?(tag) ? @spawn_index[tag].size : 0

    # Detaches an entity from its reset so the reset may spawn a replacement
    # (e.g. once a player picks an item up).
    def release_spawn(entity)
      return unless entity.respond_to?(:spawned_by) && entity.spawned_by

      set = @spawn_index[entity.spawned_by] or return
      set.delete(entity)
      note_vacancy(entity.spawned_by)
      @spawn_index.delete(entity.spawned_by) if set.empty?
      entity.spawned_by = nil if entity.is_a?(Item) && entity.carrier.is_a?(Character)
    end

    # Atomic ownership change for items: validates, moves (with rollback on
    # failure), detaches from resets when a player takes it, marks both
    # owners dirty and notifies listeners (the engine schedules a snapshot).
    def transfer(entity, destination, actor: nil, reason: :move)
      raise ValidationError, "characters cannot be transferred" if entity.is_a?(Character)
      raise ValidationError, "#{entity.name} no longer exists." unless entity.world.equal?(self)

      previous = entity.location
      @transfer_guard&.call(entity, destination, actor, reason)
      entity.move_to(destination)
      release_spawn(entity)
      @events.publish(:transferred, entity: entity, from: previous, to: destination, actor: actor, reason: reason)
      @on_transfer&.call(entity)
      entity
    end

    # ---- areas, rooms, prototypes ----------------------------------------

    # Reserved draft/revision key for the geography (zones, terrains, records).
    GEO_KEY = "geography"

    def create_area(key, name, builders: [])
      raise ValidationError, "invalid area key '#{key}' (lowercase letters, digits, _)" unless ID.key?(key)
      raise ValidationError, "area '#{key}' already exists" if @areas.key?(key)

      raise ValidationError, "'#{key}' is reserved" if key == GEO_KEY

      area = Area.new(key: key, name: name, builders: builders)
      area.dirty = true
      @hard_dirty = true
      @mutations += 1
      @areas[key] = area
    end

    # Removes an area and its rooms for good (a vehicle's interior when the
    # vehicle is gone). What is in its rooms goes to `target`, or is
    # destroyed. Its files are deleted with the next snapshot.
    def delete_area(key, target: nil)
      area = @areas[key.to_s] or return nil
      ids = area.rooms.keys
      area.rooms.values.each { |r| remove_room(area, r, target, unlink: false) }
      @areas.delete(area.key)
      drop_exits_to(ids)
      @dirty_states.delete(area.key)
      @state_bodies&.delete(area.key)
      @sorted_ids&.delete(area.key)
      @reset_tasks[area.key]&.cancel!
      @reset_tasks.delete(area.key)
      queue_write("#{AREA_DIR}/#{area.key}.json", :delete)
      queue_write("#{STATE_DIR}/#{area.key}.json", :delete)
      geo_changed!
      area
    end

    def create_room(area, key, name, description: "")
      ref = area.room_ref(key)
      raise ValidationError, "invalid room key '#{key}'" unless ID.ref?(ref)
      raise ValidationError, "room '#{ref}' already exists" if @entities.key?(ref)

      room = Room.new(id: ref, name: name, description: description, area: area)
      area.rooms[ref] = room
      area.room_changed(room)
      register(room)
    end

    def create_prototype(area, key, kind, data = {})
      ref = area.room_ref(key)
      raise ValidationError, "prototype '#{ref}' already exists" if @prototypes.key?(ref)

      proto = Prototype.new(id: ref, kind: kind, data: { "name" => key.tr("_", " ") }.merge(data))
      area.prototypes[ref] = proto
      @prototypes[ref] = proto
      area.meta_changed!
      proto
    end

    def link(from, direction, to, **opts)
      raise ValidationError, "invalid exit name '#{direction}'" unless Directions.valid_name?(direction)

      ex = Exit.new(direction: direction, to: to.is_a?(Room) ? to.id : to.to_s, **opts)
      from.add_exit(ex)
      from.area&.room_changed(from)
      ex
    end

    def unlink(from, direction)
      ex = from.remove_exit(direction)
      from.area&.room_changed(from) if ex
      ex
    end

    # Exit in `room` that leads back from the target of `exit`.
    def reverse_exit(room, exit)
      target = room(exit.to)
      return nil unless target

      rev = Directions.reverse(exit.direction)
      candidate = rev && target.get_exit(rev)
      candidate = target.exits.values.find { |e| e.to == room.id } unless candidate&.to == room.id
      candidate
    end

    # ---- spawning & movement ---------------------------------------------

    # Asked before an item is made (Gear: world-unique items); raises
    # ValidationError to refuse.
    attr_accessor :spawn_guard
    # (actor, seconds) -> seconds: how long a move takes (Gear: encumbrance).
    attr_accessor :move_time_hook

    def spawn_allowed!(proto_ref, qty = 1)
      proto = prototype(proto_ref) or raise ValidationError, "no such prototype '#{proto_ref}'"
      @spawn_guard&.call(proto, qty)
      proto
    end

    def spawn_allowed?(proto_ref, qty = 1)
      spawn_allowed!(proto_ref, qty)
      true
    rescue ValidationError
      false
    end

    # A block, if given, prepares the new entity (e.g. sets a stack's
    # quantity) before it is placed and announced.
    def spawn(proto_ref, into:, spawned_by: nil)
      proto = prototype(proto_ref) or raise ValidationError, "no such prototype '#{proto_ref}'"
      @spawn_guard&.call(proto, 1)
      entity = proto.instantiate(spawned_by: spawned_by)
      yield entity if block_given?
      entity.home_id = into.id if entity.is_a?(Mobile) && into.is_a?(Room)
      entity.move_to(into)
      register(entity)
      mark_dirty(entity)
      @events.publish(:entity_spawned, entity: entity, location: into)
      entity
    end

    def destroy(entity)
      raise ValidationError, "players cannot be destroyed this way" if entity.is_a?(Character)

      mark_dirty(entity)
      @events.publish(:entity_destroying, entity: entity) if entity.location
      entity.move_to(nil) if entity.location
      unregister(entity)
      @events.publish(:entity_destroyed, entity: entity)
      entity
    end

    def move_actor(actor, destination, direction: nil, silent: false, leave_msg: nil, arrive_msg: nil)
      from = actor.room
      # (appearance effects that trail after whoever moves: each observer's
      # own line, rate-limited; nil when there is nothing to add)
      fx = silent || @appearance.nil? || !@appearance.respond_to?(:motion_flourish) ? nil : @appearance.motion_flourish(actor)
      unless silent || from.nil? || !from.any_character?
        text = leave_msg ? leave_msg.gsub("$n", actor.pn) : "#{actor.pn} #{Directions.departure_phrase(direction)}."
        fx ? from.broadcast_each(text, except: actor, &fx) : from.broadcast(text, except: actor)
      end
      actor.move_to(destination)
      if actor.is_a?(Character)
        actor.room_id = destination.id
        actor.explore!(destination.id)
      end
      @events.publish(:actor_left, actor: actor, room: from, direction: direction) if from
      unless silent || !destination.any_character?
        phrase = Directions.arrival_phrase(direction)
        text = arrive_msg ? arrive_msg.gsub("$n", actor.pn) : "#{actor.pn} arrives#{phrase ? " #{phrase}" : ''}."
        fx ? destination.broadcast_each(text, except: actor, &fx) : destination.broadcast(text, except: actor)
      end
      @events.publish(:actor_entered, actor: actor, room: destination, from: from, direction: direction)
      destination
    end

    def place_character(char, room)
      register(char, on_conflict: :dedupe)
      @characters[char.name.downcase] = char
      char.move_to(room)
      char.room_id = room.id
      char.explore!(room.id)
      char
    end

    def extract_character(char)
      char.room_id = char.room&.id || char.room_id
      char.move_to(nil) if char.location
      @characters.delete(char.name.downcase)
      @dirty_characters.delete(char)
      unregister(char)
      char
    end

    # ---- resets ----------------------------------------------------------

    def add_reset(area, type:, proto:, room:, limit: 1, respawn: nil)
      raise ValidationError, "reset type must be npc or item" unless %w[npc item].include?(type)

      reset = { "id" => SecureRandom.hex(4), "type" => type, "proto" => proto, "room" => room,
                "limit" => limit.to_i.clamp(1, 100) }
      reset["respawn"] = respawn.to_i.clamp(1, 604_800) if respawn
      area.resets << reset
      area.meta_changed!
      reset
    end

    # A reset may have (1.0.10):
    #   "respawn"  seconds: a slot emptied (a defeat, an item taken) is
    #              filled only that long after it emptied (the time is kept
    #              across restarts in world/respawns.json);
    # and every spawn may be refused by a content pack (the cancellable
    # before_reset_spawn event: area, reset, room, prototype), e.g. to spawn
    # a boss only at night or when enough players are about.
    def reset_area(area)
      now = Time.now
      area.resets.each do |r|
        r["id"] ||= SecureRandom.hex(4)
        tag = "#{area.key}##{r['id']}"
        room = room(r["room"])
        proto = prototype(r["proto"])
        unless room && proto
          Log.warn("area #{area.key}: reset #{r['id']} refers to missing room/prototype")
          next
        end
        missing = r["limit"].to_i - spawned_count(tag)
        next unless missing.positive?

        # (a slot never filled, or with no recorded vacancy, is filled at once)
        if (period = r["respawn"].to_f).positive? && (since = reset_vacancies[tag]) && now - since < period
          next
        end
        ev = @events.publish(:before_reset_spawn, area: area, reset: r, room: room, prototype: proto)
        next if ev.respond_to?(:cancelled?) && ev.cancelled?

        missing.times { spawn(proto.id, into: room, spawned_by: tag) if spawn_allowed?(proto.id) }
        clear_vacancy(tag) if spawned_count(tag) >= r["limit"].to_i
      rescue StandardError => e
        Log.exception(e, "reset #{r.inspect} in area #{area.key}")
      end
      @events.publish(:area_reset, area: area)
    end

    RESPAWNS_FILE = "world/respawns.json"

    # reset tag => when its slot emptied (only resets with "respawn" matter).
    def reset_vacancies
      @reset_vacancies ||= begin
        doc = @store.read_json(RESPAWNS_FILE)
        (doc.is_a?(Hash) ? doc : {}).filter_map { |k, v| [k, Time.parse(v.to_s)] rescue nil }.to_h # rubocop:disable Style/RescueModifier
      end
    end

    def note_vacancy(tag, at = Time.now)
      return reset_vacancies[tag] if reset_vacancies.key?(tag)
      return at unless respawn_reset?(tag) # (only resets with a respawn period are timed)

      reset_vacancies[tag] = at
      persist_vacancies!
      at
    end

    def respawn_reset?(tag)
      key, id = tag.to_s.split("#", 2)
      area = @areas[key] or return false
      area.resets.any? { |r| r["id"] == id && r["respawn"].to_f.positive? }
    end

    def clear_vacancy(tag)
      return unless reset_vacancies.delete(tag)

      persist_vacancies!
    end

    def persist_vacancies!
      queue_write(RESPAWNS_FILE, JSON.generate(reset_vacancies.transform_values { |t| t.utc.iso8601 }))
    end

    def reset_all! = @areas.each_value { |a| reset_area(a) }

    def schedule_resets!
      @areas.each_value { |a| schedule_area_resets(a) }
    end

    def schedule_area_resets(area)
      @reset_tasks[area.key]&.cancel!
      @reset_tasks[area.key] = @scheduler.every(area.reset_interval, name: "reset #{area.key}") { reset_area(area) }
    end
  end
end
