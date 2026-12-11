# frozen_string_literal: true

module YamiMUD
  # A non-player character. Its actions come from named behaviours defined in
  # content packs; builders only attach behaviour names, never code.
  class Mobile < Entity
    include ContainerBehavior
    include Actor
    include Purse

    tracked_attr :proto_id, :behaviors, :home_id
    attr_accessor :spawned_by
    attr_reader :runtime

    def self.kind = "npc"

    def self.from_h(h)
      npc = new(**base_args(h), proto_id: h["proto_id"], behaviors: h["behaviors"] || [],
                                spawned_by: h["spawned_by"], home_id: h["home_id"])
      Array(h["contents"]).each { |ch| npc.load_child(Item.from_h(ch)) }
      npc.load_wallet(h["wallet"])
      npc.mind_state = h["mind"] if h["mind"].is_a?(Hash)
      npc.load_stats(h)
      npc.load_craft(h)
      npc.load_combat(h)
      npc.load_vehicle(h)
      npc.load_aboard(h)
      npc.load_appearance(h)
      npc.load_companion(h)
      npc
    end

    # State of an intelligent NPC (AI::Mind): needs, memory, relationships,
    # knowledge, current activity. Plain JSON data, saved with the room.
    attr_accessor :mind_state

    def mind_changed! = world&.mark_dirty(self, soft: true)

    def initialize(proto_id: nil, behaviors: [], spawned_by: nil, home_id: nil, **kw)
      super(**kw)
      @proto_id = proto_id
      @behaviors = Array(behaviors).map(&:to_s).freeze
      @spawned_by = spawned_by
      @home_id = home_id
      @runtime = {} # transient per-NPC scratch space for behaviours
    end

    def can_hold?(entity) = entity.is_a?(Item)

    def to_h
      h = super.merge("proto_id" => proto_id, "behaviors" => behaviors, "spawned_by" => spawned_by,
                      "home_id" => home_id, "contents" => items_to_h).compact
      h["wallet"] = legacy_wallet if legacy_wallet && !legacy_wallet.empty? # (not yet in a ledger)
      h["mind"] = @mind_state if @mind_state
      h["crafting"] = craft_h if craft_data?
      h["combat"] = combat_h if combat_data?
      h["vehicle"] = vehicle_h if vehicle_data?
      h["aboard"] = aboard if aboard
      h["appearance"] = appearance_h if appearance_data?
      h["companion"] = companion_h if companion_data?
      h
    end
  end
end
