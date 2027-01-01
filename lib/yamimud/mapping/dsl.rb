# frozen_string_literal: true

module YamiMUD
  module Mapping
    # Content-pack DSL for maps (mixed into Content::PackContext; docs/MAPPING.md).
    #
    #   world_level :sector, after: :galaxy, name: "Sector"
    #   map_layer :dreamscape, name: "The Dreaming", order: 90, color: "bmagenta"
    #   map_space :undercity, name: "The Undercity", layer: :subterranean, scale: "10 m",
    #             bounds: [-20, -20, -2, 20, 20, 0], floors: { "0" => "Upper tunnels", "-1" => "Drains" }
    #   map_marker_type :shrine, name: "Shrine", symbol: "s", icon: "☗", color: "bwhite", flags: %w[shrine]
    #   map_marker :old_oak, name: "The Old Oak", kind: :landmark, room: "vale:oak", shown: :everyone
    #   map_overlay :corruption, name: "Corruption", colors: { "high" => "bmagenta" } do |room, character|
    #     room[:corruption].to_i > 50 ? "high" : nil
    #   end
    #   map_sketch :vale, oak: [0, 0], pier: [3, 0], cellar: [0, 0, -1]
    #   transport_service :river_ferry, name: "The River Ferry", kind: :ferry, stops: %w[vale:pier isle:pier],
    #                     every: 60, boarding: 20, duration: 8, capacity: 12, fare: 3, currency: :crowns
    #
    # A room says where it is with the attributes map_space, map_layer and
    # terrain, which areas and zones may also set for all of their rooms.
    # Everything a pack declares is gone again when the pack is unloaded.
    module PackDSL
      Schema::KINDS.each do |type|
        next if type == "map_overlay"

        define_method(type) { |id, **attrs| define(type.to_sym, id, **Schema.from_dsl(type, id, attrs).transform_keys(&:to_sym)) }
      end

      # An overlay from an environment attribute (attribute: :radiation), or
      # from a block: ->(room, character) { a label, or nil for none }.
      def map_overlay(id, **attrs, &block)
        data = Schema.from_dsl("map_overlay", id, attrs).transform_keys(&:to_sym)
        raise ContentError, "map_overlay #{id}: needs an attribute or a block" unless data[:attribute] || block

        d = define(:map_overlay, id, **data)
        d.hooks[:value] = block if block
        d
      end

      # (1.2.0) Where the rooms of an area are drawn: {room => [x, y] or
      # [x, y, floor]}. For maps only. A room's coordinates are part of the
      # world and count for more than maps (where something can be built, lines
      # of fire, distances); these change none of that, are never saved, and
      # give way to coordinates a room has.
      def map_sketch(area, rooms)
        raise ContentError, "map_sketch #{area}: needs { room => [x, y, floor] }" unless rooms.is_a?(Hash) && !rooms.empty?

        places = rooms.to_h do |room, at|
          [room.to_s.include?(":") ? room.to_s : "#{area}:#{room}", Room.check_coords(at) || raise(ValidationError, "no place for #{room}")]
        end
        twice = places.values.tally.select { |_, n| n > 1 }.keys
        raise ValidationError, "two rooms on #{twice.first.join(', ')}" unless twice.empty?

        define(:map_sketch, area, places: places.freeze)
      rescue ValidationError => e
        raise ContentError, "map_sketch #{area}: #{e.message}"
      end

      # A level of the world's hierarchy besides world.hierarchy's: after: or
      # before: names the level it goes next to.
      def world_level(id, name: nil, after: nil, before: nil)
        raise ContentError, "world_level #{id}: after: or before: names a level" unless after || before

        define(:world_level, id, name: (name || id.to_s.tr("_", " ").capitalize).to_s, after: after&.to_s, before: before&.to_s)
      end
    end
  end
end
