# frozen_string_literal: true

module YamiMUD
  module Gameplay
    # Every record in the live world, by type and key, built once after
    # definitions change (never searched per command). Keys: area records
    # are "area:id", zone and global records keep their plain id. A plain id
    # also finds an area record when only one area has it.
    class RecordIndex
      Entry = Struct.new(:type, :id, :key, :where, :data, keyword_init: true) do
        def name = data["name"] || id
        def [](k) = data[k.to_s]
      end

      attr_reader :by_type

      def initialize(world)
        @by_type = Hash.new { |h, k| h[k] = {} }
        @plain = Hash.new { |h, k| h[k] = {} } # type => id => [keys]
        add(world.geography.records, "global", nil)
        world.geography.zones.each_value { |z| add(z.records, "zone:#{z.key}", nil) }
        world.areas.each_value { |a| add(a.records, a.key, a.key) }
        @by_type.default_proc = nil
      end

      def all(type) = (@by_type[type.to_s] || {}).values

      def get(type, key)
        key = key.to_s.downcase
        list = @by_type[type.to_s] or return nil
        return list[key] if list.key?(key)

        keys = @plain[type.to_s][key]
        keys&.size == 1 ? list[keys.first] : nil
      end

      private

      def add(records, where, prefix)
        records.each do |type, recs|
          next unless recs.is_a?(Hash)

          recs.each do |id, data|
            next unless data.is_a?(Hash)

            key = prefix ? "#{prefix}:#{id}" : id.to_s
            next if @by_type[type].key?(key) # global wins over zones over areas for plain ids

            @by_type[type][key] = Entry.new(type: type, id: id.to_s, key: key, where: where, data: data)
            (@plain[type][id.to_s] ||= []) << key if prefix
          end
        end
      end
    end
  end
end
