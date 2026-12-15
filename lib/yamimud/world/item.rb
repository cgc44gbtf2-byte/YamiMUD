# frozen_string_literal: true

module YamiMUD
  # A portable object. With the "container" flag it can hold other items
  # (capacity 0 = unlimited). Other engine flags: "closed", "locked",
  # "no_take", "ephemeral" (not saved on the floor).
  class Item < Entity
    include ContainerBehavior

    tracked_attr :proto_id, :capacity, :key
    attr_accessor :spawned_by
    # Equipment and crafting state of this one item (Gear::ItemData): its
    # own overrides of the prototype's "gear" field, quantity, durability,
    # wear, binding, enhancements, sockets, components and history. nil
    # for an item with nothing of its own. Change it only through Gear,
    # which keeps caches and the save in step.
    attr_accessor :gear
    attr_writer :gear_gen

    def gear_gen = (@gear_gen ||= 0)
    def gear_changed! = (@gear_gen = gear_gen + 1)

    def self.kind = "item"

    def self.from_h(h)
      item = new(**base_args(h), proto_id: h["proto_id"], capacity: h["capacity"].to_i,
                                 key: h["key"], spawned_by: h["spawned_by"])
      item.gear = Gear::ItemData.load(h["gear"]) if h["gear"]
      Array(h["contents"]).each { |ch| item.load_child(Item.from_h(ch)) }
      item
    end

    def initialize(proto_id: nil, capacity: 0, key: nil, spawned_by: nil, **kw)
      super(**kw)
      @proto_id = proto_id
      @capacity = capacity.to_i
      @key = key
      @spawned_by = spawned_by
    end

    # (1.0.0) The name the game shows everywhere (messages, lists, the
    # client's panels): the item's own custom or generated name when it
    # has one (Gear::ItemData "name": a named ring, a crafted sword's
    # name), otherwise its base name. Saved as the base name (Entity#to_h
    # saves @name), so clearing
    # the custom name gives the original back; keywords are unchanged.
    def name
      custom = @gear && @gear["name"]
      custom.is_a?(String) && !custom.strip.empty? ? custom : @name
    end

    def base_name = @name

    def container? = flag?("container")
    def closed? = flag?("closed")
    def locked? = flag?("locked")
    def takeable? = !flag?("no_take")

    def can_hold?(entity)
      container? && entity.is_a?(Item) && (capacity <= 0 || contents.size < capacity)
    end

    def to_h
      h = super.merge("proto_id" => proto_id, "capacity" => capacity, "key" => key, "spawned_by" => spawned_by,
                      "gear" => @gear.nil? || @gear.empty? ? nil : Gear::ItemData.dump(@gear))
      h["contents"] = items_to_h unless contents.empty?
      h.compact
    end
  end
end
