# frozen_string_literal: true

module YamiMUD
  # Base class of every persistent thing in the world.
  #
  # Engine-level fields are deliberately minimal (id, name, description,
  # keywords, flags). All gameplay data belongs in `props`, a JSON-safe hash
  # owned by content packs.
  class Entity
    MAX_NAME = 80
    MAX_DESCRIPTION = 8000
    FLAG_PATTERN = /\A[a-z][a-z0-9_]{0,31}\z/

    # Persisted attributes: assigning one marks the owning character or area
    # state dirty, so direct field edits by content code are always saved.
    def self.tracked_attr(*names)
      names.each do |n|
        attr_reader n

        define_method("#{n}=") do |value|
          value = value.dup.freeze if value.is_a?(Array)
          instance_variable_set("@#{n}", value)
          touch!
          value
        end
      end
    end

    attr_reader :id
    attr_accessor :location, :world
    tracked_attr :name, :description, :keywords
    # Snapshot sequence of the file this entity was loaded from (nil for
    # entities created in this process, which are always the newest).
    attr_accessor :persist_seq

    def self.kind = "entity"

    def self.base_args(h)
      {
        id: h.fetch("id"), name: h.fetch("name"), description: h["description"] || "",
        keywords: h["keywords"], flags: h["flags"] || [], props: h["props"] || {}
      }
    end

    def initialize(id:, name:, description: "", keywords: nil, flags: [], props: {})
      @id = id.to_s
      @name = name.to_s
      @description = description.to_s
      @keywords = Array(keywords || name.to_s.downcase.scan(/[[:alnum:]]+/)).map { |k| k.to_s.downcase }.freeze
      @flags = Set.new(Array(flags).map(&:to_s))
      @props = (props || {}).to_h { |k, v| [k.to_s, Props.stored(v)] }
    end

    def kind = self.class.kind

    def flag?(flag) = @flags.include?(flag.to_s)
    def set_flag(flag)
      @flags.add(flag.to_s)
      touch!
    end

    def clear_flag(flag)
      @flags.delete(flag.to_s)
      touch!
    end

    # Wholesale replacement (publishing a draft).
    def replace_flags(list)
      @flags = Set.new(Array(list).map(&:to_s))
      touch!
    end

    def replace_props(hash)
      @props = (hash || {}).to_h { |k, v| [k.to_s, Props.stored(v)] }
      touch!
    end

    # Read-only views; change them with set_flag/clear_flag and []=.
    def flags = @flags.dup.freeze
    def props = @props.dup.freeze

    def [](key) = @props[key.to_s]

    def []=(key, value)
      @props[key.to_s] = Props.stored(value)
      touch!
    end

    # Sets a property as a soft change: saved with the next snapshot but not
    # a reason to make anyone wait for a commit (NPC routine progress).
    def set_prop_soft(key, value)
      @props[key.to_s] = Props.stored(value)
      world&.mark_dirty(self, soft: true)
    end

    def delete_prop(key)
      v = @props.delete(key.to_s)
      touch!
      v
    end

    # Marks whatever persists this entity as changed.
    def touch! = world&.mark_dirty(self)

    def matches?(word)
      w = word.to_s.downcase
      return false if w.empty?

      @keywords.any? { |k| k.start_with?(w) } || @name.downcase == w
    end

    # The room this entity is in, however deeply nested.
    def room
      loc = location
      loc = loc.location while loc && !loc.is_a?(Room)
      loc
    end

    # The player or NPC carrying this entity, if any.
    def carrier
      loc = location
      loc = loc.location while loc && !loc.is_a?(Actor) && !loc.is_a?(Room)
      loc.is_a?(Actor) ? loc : nil
    end

    def move_to(destination)
      if destination
        if destination.equal?(self) || (respond_to?(:contains_recursively?) && contains_recursively?(destination))
          raise ValidationError, "#{name} cannot be placed inside itself."
        end
        raise ValidationError, "#{destination.name} cannot hold #{name}." unless destination.can_hold?(self)
      end
      previous = location
      soft = is_a?(Actor) # a player or NPC changing rooms is not an ownership change
      world&.mark_dirty(self, soft: soft, moved: true) # the old owner changes
      begin
        previous&.remove_entity(self)
        self.location = destination
        destination&.add_entity(self)
      rescue StandardError
        # Restore the original placement: an entity is never left nowhere.
        destination&.remove_entity(self)
        self.location = previous
        previous&.add_entity(self)
        raise
      end
      world&.mark_dirty(self, soft: soft, moved: true) # and so does the new one
      previous
    end

    # Statistics (Universal RPG Library): nil, the saved hash as loaded (kept
    # as is while the library is not in use), or an RPG::StatBlock.
    attr_accessor :stats

    # Combat (Combat::System) works with any entity, not only characters
    # and NPCs (vehicles, mounts, machines later): its transient fighting
    # state (engagement, queued actions, stance; Combat::Fighter), and saved
    # combat data that must survive logouts and restarts: {"inj" =>
    # [injuries], "st" => {state => [until (wall time), source]}, "cd" =>
    # {action => ready at (wall time)}, "def" => {defeat awaiting recovery}}.
    # Characters and NPCs save it; other kinds may opt in through to_h.
    attr_accessor :fighter
    attr_writer :combat_data

    def combat_data = (@combat_data ||= {})
    def combat_data? = !(@combat_data.nil? || @combat_data.empty?)
    def load_combat(h) = (@combat_data = h["combat"] if h["combat"].is_a?(Hash))
    def combat_h = combat_data? ? JSON.parse(JSON.generate(@combat_data)) : nil

    # Mounts and vehicles (Vehicles::System, docs/VEHICLES.md): the vehicle
    # data of a controllable entity (a Vehicle, or an NPC mount): owners,
    # occupants by position, operational state, power allocation,
    # navigation, interior, modification history. Saved with the entity.
    attr_writer :vehicle_data

    def vehicle_data = (@vehicle_data ||= {})
    def vehicle_data? = !(@vehicle_data.nil? || @vehicle_data.empty?)
    def load_vehicle(h) = (@vehicle_data = h["vehicle"] if h["vehicle"].is_a?(Hash))
    def vehicle_h = vehicle_data? ? JSON.parse(JSON.generate(@vehicle_data)) : nil
    def vehicle? = false

    # The other side: the vehicle a player or NPC is aboard and in which
    # position ({"v" => vehicle id, "p" => position, "i" => interior?}),
    # saved with them. The vehicle's own list is the authority; the two are
    # reconciled when either is loaded (a crash between two saves).
    attr_accessor :aboard

    def load_aboard(h) = (@aboard = h["aboard"] if h["aboard"].is_a?(Hash))

    # Appearance and identity (Appearance::System, docs/APPEARANCE.md): what
    # this entity looks like beyond its prototype, its descriptions,
    # disguises and transformations, and (for characters) whom it has met.
    # Saved with characters, NPCs and vehicles.
    attr_writer :appearance_data

    def appearance_data = (@appearance_data ||= {})
    def appearance_data? = !(@appearance_data.nil? || @appearance_data.empty?)
    def load_appearance(h) = (@appearance_data = h["appearance"] if h["appearance"].is_a?(Hash))
    def appearance_h = appearance_data? ? JSON.parse(JSON.generate(@appearance_data)) : nil

    # Companion data (0.26.0): owner, template, bond, progress (Companions).
    attr_writer :companion_data

    def companion_data = (@companion_data ||= {})
    def companion_data? = !(@companion_data.nil? || @companion_data.empty?)
    def load_companion(h) = (@companion_data = h["companion"] if h["companion"].is_a?(Hash))
    def companion_h = companion_data? ? JSON.parse(JSON.generate(@companion_data)) : nil

    # How text names this entity: a person reference each reader sees in
    # their own way (a name, the name they know, or what they see), or the
    # plain name where appearance is not in use. See Appearance::Identity.
    def pn = world&.appearance ? world.appearance.ref(self) : name
    def pn_s = world&.appearance ? world.appearance.ref_possessive(self) : (name.end_with?("s") ? "#{name}'" : "#{name}'s")

    def load_stats(h) = (@stats = h["stats"] if h["stats"].is_a?(Hash))
    def stats_h = @stats.is_a?(Hash) ? @stats : @stats&.to_h

    def reassign_id!(new_id)
      @id = new_id
    end

    def to_h
      h = {
        "kind" => kind, "id" => id, "name" => @name, "description" => description, # (the saved name: an item's custom name is its gear's)
        "keywords" => keywords, "flags" => @flags.to_a.sort, "props" => @props
      }
      st = stats_h
      h["stats"] = st if st
      h
    end

    def to_s = name
    def inspect = "#<#{self.class.name.split('::').last} #{id} #{name.inspect}>"
  end
end
