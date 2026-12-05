# frozen_string_literal: true

module YamiMUD
  # Shared behaviour for anything that can hold other entities: rooms,
  # containers, NPC and player inventories.
  module ContainerBehavior
    def contents = (@contents ||= [])

    def add_entity(entity)
      contents << entity unless contents.include?(entity)
    end

    def remove_entity(entity) = contents.delete(entity)

    def can_hold?(_entity) = true

    def items = contents.grep(Item)

    def contains_recursively?(entity)
      contents.any? { |c| c.equal?(entity) || (c.respond_to?(:contains_recursively?) && c.contains_recursively?(entity)) }
    end

    def each_descendant(&block)
      contents.each do |c|
        block.call(c)
        c.each_descendant(&block) if c.respond_to?(:each_descendant)
      end
    end

    # Attaches a child without capacity checks (used when loading saves).
    def load_child(entity)
      entity.location = self
      contents << entity
    end

    def items_to_h = items.map(&:to_h)
  end

  # Marker + default behaviour for things that act in the world (players and
  # NPCs). `send_text` delivers output; NPCs ignore it by default.
  module Actor
    def actor? = true
    def send_text(_message) = nil
  end
end
