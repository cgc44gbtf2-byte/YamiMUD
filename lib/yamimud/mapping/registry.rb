# frozen_string_literal: true

module YamiMUD
  module Mapping
    # A definition in force: a pack's or a builder's record.
    class Def
      attr_reader :type, :id, :data, :origin, :hook

      def initialize(type, id, data, origin: "engine", hook: nil)
        @type = type
        @id = id.to_s
        @data = data.freeze
        @origin = origin
        @hook = hook
      end

      def [](key) = @data[key.to_s]
      def dig(key, *more) = more.empty? ? self[key] : self[key]&.dig(*more)
      def name = @data["name"] || @id.tr("_", " ").capitalize
      def to_h = @data.merge("id" => @id, "origin" => @origin)
    end

    # Every map definition in force: the engine's own layers and marker
    # types, then the packs' definitions, then the builders' records (global,
    # zone, area). A record with a pack's id takes its place, as with the
    # other systems. A record that is not valid is left out and listed in
    # `problems`.
    class Registry
      attr_reader :problems

      def initialize(content, world)
        @problems = []
        @defs = Schema::KINDS.to_h { |k| [k, {}] }
        Schema::LAYERS.each { |id, d| @defs["map_layer"][id] = Def.new("map_layer", id, d.dup) }
        Schema::MARKERS.each { |id, d| @defs["map_marker_type"][id] = Def.new("map_marker_type", id, d.dup) }
        Schema::KINDS.each do |type|
          content&.all(type.to_sym)&.each do |d|
            add(type, d.id.to_s, d.attributes.transform_keys(&:to_s), "pack:#{d.pack}", d.hook(:value))
          end
        end
        records(world) if world
        @flag_types = {}
        all("map_marker_type").each_value { |d| Array(d["flags"]).each { |f| @flag_types[f] ||= d.id } }
        @flag_types.freeze
        @defs.each_value(&:freeze)
      end

      def all(type) = @defs.fetch(type.to_s)
      def get(type, id) = id && @defs.fetch(type.to_s)[id.to_s]
      def layer(id) = get("map_layer", id)
      def space(id) = get("map_space", id)
      def marker_type(id) = get("map_marker_type", id) || get("map_marker_type", "place")

      # {room flag => marker type id}
      attr_reader :flag_types

      private

      def add(type, id, data, origin, hook = nil)
        # (a definition may build on one with the same id: a new color for a
        # layer keeps its name and order)
        base = @defs[type][id]&.data
        merged = base && %w[map_layer map_marker_type].include?(type) ? base.merge(data) : data
        @defs[type][id] = Def.new(type, id, merged, origin: origin, hook: hook || @defs[type][id]&.hook)
      end

      def records(world)
        sources = [["global", world.geography.records]]
        world.geography.zones.each_value { |z| sources << ["zone:#{z.key}", z.records] }
        world.areas.each_value { |a| sources << ["area:#{a.key}", a.records] }
        sources.each do |where, recs|
          Schema::KINDS.each do |type|
            (recs[type] || {}).each do |id, data|
              next if data.is_a?(Hash) && data["enabled"] == false

              add(type, id.to_s, Records.check(type, data), where)
            rescue ValidationError => e
              @problems << "#{where} #{type} #{id}: #{e.message}"
            end
          end
        end
      end
    end
  end
end
