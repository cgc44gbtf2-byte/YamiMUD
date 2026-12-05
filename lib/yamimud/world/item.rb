# frozen_string_literal: true

module YamiMUD
  # A portable object. With the "container" flag it can hold other items
  # (capacity 0 = unlimited). Other engine flags: "closed", "locked",
  # "no_take", "ephemeral" (not saved on the floor).
  class Item < Entity
    include ContainerBehavior

    tracked_attr :proto_id, :capacity, :key
    attr_accessor :spawned_by

    def self.kind = "item"

    def self.from_h(h)
      item = new(**base_args(h), proto_id: h["proto_id"], capacity: h["capacity"].to_i,
                                 key: h["key"], spawned_by: h["spawned_by"])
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

    def container? = flag?("container")
    def closed? = flag?("closed")
    def locked? = flag?("locked")
    def takeable? = !flag?("no_take")

    def can_hold?(entity)
      container? && entity.is_a?(Item) && (capacity <= 0 || contents.size < capacity)
    end

    def to_h
      h = super.merge("proto_id" => proto_id, "capacity" => capacity, "key" => key, "spawned_by" => spawned_by)
      h["contents"] = items_to_h unless contents.empty?
      h.compact
    end
  end
end
