# frozen_string_literal: true

module YamiMUD
  # A location. Its static definition (name, description, exits, flags,
  # attributes, coordinates, props) is saved with its area; dynamic contents
  # are saved separately.
  #
  # Attributes (terrain, lighting, capacity, ...) are validated against
  # Attributes::SCHEMA; unset ones are inherited from the area and the zones
  # above it (World#env). Coordinates [x, y, z] are optional and only used
  # for mapping.
  class Room < Entity
    include ContainerBehavior

    attr_accessor :area
    attr_reader :exits, :attrs, :coords

    def self.kind = "room"

    def self.from_h(h, area: nil)
      room = new(**base_args(h), props: Attributes.bare(h["props"]), area: area)
      Array(h["exits"]).each { |eh| room.add_exit(Exit.from_h(eh)) }
      room.load_attrs(Attributes.read(h, "attrs", "map"))
      room.load_coords(h["coords"])
      room
    end

    def initialize(area: nil, **kw)
      super(**kw)
      @area = area
      @exits = {}
      @attrs = {}.freeze
      @coords = nil
    end

    def load_attrs(h) = (@attrs = Attributes.check_hash(h).freeze)

    def load_coords(c)
      @coords = Room.check_coords(c)
    end

    def self.check_coords(c)
      return nil if c.nil? || c == "" || c == []

      list = c.is_a?(Array) ? c : c.to_s.split(/[\s,]+/)
      list = list.map { |v| Integer(v.to_s, exception: false) }
      raise ValidationError, "coordinates are x y [z] whole numbers" unless [2, 3].include?(list.size) && list.all?
      raise ValidationError, "coordinates must be within +/-1000000" unless list.all? { |v| v.abs <= 1_000_000 }

      list << 0 if list.size == 2
      list.freeze
    end

    # Builder/content edits: validated, saved with the area, and invalidate
    # inheritance caches.
    def set_attr(key, value)
      v = Attributes.check(key, value)
      h = @attrs.dup
      v.nil? ? h.delete(key.to_s) : h[key.to_s] = v
      space = key.to_s == "map_space" && coords
      world&.unindex_coords(self) if space
      @attrs = h.freeze
      world&.index_coords(self) if space
      definition_changed!
      v
    end

    def coords=(value)
      old = @coords
      @coords = Room.check_coords(value)
      world&.coords_changed(self, old)
      definition_changed!
    end

    def definition_changed!
      area&.room_changed(self)
      world&.geo_changed!
      world&.mark_dirty(self)
    end

    def characters = contents.grep(Character)
    def npcs = contents.grep(Mobile)
    def vehicles = contents.grep(Vehicle)
    def actors = contents.select { |c| c.is_a?(Actor) }

    def get_exit(direction) = @exits[direction.to_s]
    def add_exit(exit) = (@exits[exit.direction] = exit)
    def remove_exit(direction) = @exits.delete(direction.to_s)
    def visible_exits = Directions.sort(@exits.keys).map { |d| @exits[d] }.reject(&:concealed?)

    # Without allocating when nobody is listening (NPCs move a lot).
    def broadcast(message, except: nil)
      contents.each do |c|
        next unless c.is_a?(Character)
        next if except.equal?(c) || (except.is_a?(Array) && except.include?(c))

        c.send_text(message)
      end
    end

    # Like broadcast, each character's own line (`text` passed through
    # the block: an appearance effect seen by some and not others).
    def broadcast_each(message, except: nil)
      contents.each do |c|
        next unless c.is_a?(Character)
        next if except.equal?(c) || (except.is_a?(Array) && except.include?(c))

        c.send_text(yield(c, message))
      end
    end

    def any_character? = contents.any?(Character)

    def to_h
      h = super.merge("exits" => Directions.sort(@exits.keys).map { |d| @exits[d].to_h })
      older, newer, copy = Attributes.split(@attrs)
      h["attrs"] = older unless older.empty?
      h["map"] = newer if newer
      h["props"] = Attributes.with_copy(h["props"], copy) if copy
      h["coords"] = @coords if @coords
      h
    end
  end
end
