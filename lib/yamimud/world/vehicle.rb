# frozen_string_literal: true

module YamiMUD
  # A mount-less controllable entity: a wagon, a motorcycle, a tank, a mech,
  # a drone, a spacecraft. Living mounts are NPCs (Mobile) with the same
  # vehicle data; see docs/VEHICLES.md.
  #
  # A vehicle is an independent world entity: it has its own id, prototype,
  # statistics (its statistic profile's), resources (hull, fuel, battery...),
  # equipment (components and hardpoint weapons are items it wears in its
  # component layout), combat data, cargo (the items it holds that it does
  # not wear) and vehicle data (ownership, occupants, operational state,
  # power, navigation, interior, modification history: Entity#vehicle_data).
  # It is saved with the room it stands in, like an NPC, and goes on
  # existing whoever owns, rides or pilots it.
  class Vehicle < Entity
    include ContainerBehavior

    tracked_attr :proto_id, :home_id
    attr_accessor :spawned_by
    attr_reader :capacity

    # Equipment and crafting state (as for players and NPCs: Gear).
    attr_accessor :gear_state
    attr_writer :craft_data

    def craft_data = (@craft_data ||= {})
    def craft_data? = !(@craft_data.nil? || @craft_data.empty?)
    def load_craft(h) = (@craft_data = h["crafting"] if h["crafting"].is_a?(Hash))
    def craft_h = craft_data? ? JSON.parse(JSON.generate(@craft_data)) : nil

    def self.kind = "vehicle"

    def self.from_h(h)
      v = new(**base_args(h), proto_id: h["proto_id"], spawned_by: h["spawned_by"], home_id: h["home_id"],
                              capacity: h["capacity"].to_i)
      Array(h["contents"]).each { |ch| v.load_child(Item.from_h(ch)) }
      v.load_stats(h)
      v.load_combat(h)
      v.load_craft(h)
      v.load_vehicle(h)
      v.load_appearance(h)
      v.load_companion(h)
      v
    end

    def initialize(proto_id: nil, spawned_by: nil, home_id: nil, capacity: 0, **kw)
      super(**kw)
      @proto_id = proto_id
      @spawned_by = spawned_by
      @home_id = home_id
      @capacity = capacity.to_i
    end

    def vehicle? = true
    # A combatant (Combat asks for capabilities, never classes).
    def combatant? = true
    def can_hold?(entity) = entity.is_a?(Item)

    # Messages to a vehicle go nowhere by themselves; the vehicle system
    # relays what its occupants should hear.
    def send_text(_message) = nil

    def to_h
      h = super.merge("proto_id" => proto_id, "spawned_by" => spawned_by, "home_id" => home_id,
                      "contents" => items_to_h).compact
      h["capacity"] = @capacity if @capacity.positive?
      h["combat"] = combat_h if combat_data?
      h["crafting"] = craft_h if craft_data?
      h["vehicle"] = vehicle_h if vehicle_data?
      h["appearance"] = appearance_h if appearance_data?
      h["companion"] = companion_h if companion_data?
      h
    end
  end
end
