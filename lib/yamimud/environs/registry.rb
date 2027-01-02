# frozen_string_literal: true

module YamiMUD
  module Environs
    # A definition in force: a pack's or a builder's record.
    Def = Mapping::Def

    # Every environment definition in force: the packs' (each may change or
    # remove what earlier ones declared), then the builders' global records.
    # A record with a pack's id takes the fields it names from it. One that is
    # not valid is left out and listed in `problems`.
    class Registry
      attr_reader :problems, :policy, :version

      @versions = 0
      class << self
        def next_version = (@versions += 1)
      end

      # from: builders' records to use instead of the live ones (a draft's).
      def initialize(content, world, from: nil)
        @version = self.class.next_version
        @problems = []
        @defs = Schema::KINDS.to_h { |k| [k, {}] }
        policy = Schema::POLICY
        packs = order(content)
        Schema::KINDS.each do |type|
          content&.all(type.to_sym)&.sort_by { |d| packs[d.pack] || 0 }&.each { |d| add(type, d.id.to_s, d.attributes.transform_keys(&:to_s), "pack:#{d.pack}") }
        end
        content&.all(:environs_change)&.sort_by { |d| packs[d.pack] || 0 }&.each { |d| change(d) }
        content&.all(:environment_policy)&.sort_by { |d| packs[d.pack] || 0 }&.each { |d| policy = merge(policy, d[:values] || {}) }
        records(from || world.geography.records) if from || world
        @policy = Gear.deep_freeze(policy.to_h { |k, v| [k, v] })
        @satisfies = Hash.new { |h, k| h[k] = [] }
        all("movement_capability").each_value { |c| ([c.id] + Array(c["satisfies"])).uniq.each { |r| @satisfies[r] << c } }
        @satisfies.default_proc = nil
        @gravity = all("gravity_profile").values.sort_by { |g| [g["order"].to_i, g["min"].to_f] }.freeze
        @exposures = all("exposure").values.reject { |x| x["enabled"] == false }.sort_by { |x| [x["order"].to_i, x.id] }.freeze
        @traits = all("environment_trait").values.sort_by { |x| [x["order"].to_i, x.id] }.freeze
        @combat = all("combat_environment").values.sort_by { |x| [x["order"].to_i, x.id] }.freeze
        @capabilities = all("movement_capability").values.sort_by { |x| [x["order"].to_i, x.id] }.freeze
        check_references
        @defs.each_value(&:freeze)
      end

      attr_reader :exposures, :traits, :combat, :capabilities

      def empty? = @defs.all? { |_, h| h.empty? }
      def all(type) = @defs.fetch(type.to_s)
      def get(type, id) = id && @defs.fetch(type.to_s)[id.to_s]
      def type(id) = get("environment_type", id)
      def atmosphere(id) = get("atmosphere", id)
      def capability(id) = get("movement_capability", id)
      def exposure(id) = get("exposure", id)
      def hull(id) = get("hull_profile", id)
      def life_support(id) = get("life_support_system", id)
      def drive(id) = get("vehicle_drive", id)

      # The capabilities that meet a terrain's requirement ("swim").
      def satisfying(requirement) = @satisfies[requirement.to_s] || []

      def gravity(value)
        @gravity.find { |g| (g["min"].nil? || value >= g["min"]) && (g["max"].nil? || value <= g["max"]) }
      end

      def to_h
        { "version" => @version, "policy" => @policy, "problems" => @problems }.merge(@defs.transform_values { |h| h.values.map(&:to_h) })
      end

      private

      def order(content)
        names = content ? (Schema::KINDS.map(&:to_sym) + %i[environs_change environment_policy]).flat_map { |k| content.all(k).map(&:pack) } : []
        names.uniq.each_with_index.to_h
      end

      def merge(into, attrs)
        attrs.each_with_object(into.dup) { |(k, v), out| out[k.to_s] = out[k.to_s].is_a?(Hash) && v.is_a?(Hash) ? out[k.to_s].merge(v) : v }
      end

      def add(type, id, data, origin)
        base = @defs[type][id]&.data
        @defs[type][id] = Def.new(type, id, base ? base.merge(data) : data, origin: origin)
      end

      # configure_<kind> and remove_<kind> of a pack.
      def change(d)
        type = d[:type].to_s
        id = d[:target].to_s
        old = @defs[type][id]
        return @problems << "pack:#{d.pack} #{type} #{id}: no such definition to change" unless old
        return @defs[type].delete(id) if d[:remove]

        data = Records.check(type, old.data.merge(d[:values] || {}))
        @defs[type][id] = Def.new(type, id, data, origin: "#{old.origin}+#{d.pack}")
      rescue ValidationError => e
        @problems << "pack:#{d.pack} #{type} #{id}: #{e.message}"
      end

      def records(all)
        Schema::KINDS.each do |type|
          (all[type] || {}).each do |id, data|
            next @defs[type].delete(id.to_s) if data.is_a?(Hash) && data["enabled"] == false && type != "exposure"

            base = @defs[type][id.to_s]&.data
            add(type, id.to_s, Records.check(type, base ? base.merge(data) : data), "global")
          rescue ValidationError => e
            @problems << "global #{type} #{id}: #{e.message}"
          end
        end
      end

      def check_references
        caps = all("movement_capability")
        lists = [["environment_type", "needs"], ["gravity_profile", "needs"], ["environment_trait", "grants"]]
        lists.each do |type, key|
          all(type).each_value do |d|
            bad = Array(d[key]) - caps.keys
            @problems << "#{d.origin} #{type} #{d.id}: #{key} names #{bad.join(', ')}, which no movement_capability defines" unless bad.empty?
          end
        end
        types = all("environment_type").keys
        %w[movement_capability combat_environment].each do |kind|
          all(kind).each_value do |d|
            bad = Array(d["types"]) - types - Mapping::Schema::LAYERS.keys
            @problems << "#{d.origin} #{kind} #{d.id}: types names #{bad.join(', ')}, which no environment_type defines" unless bad.empty?
          end
        end
        all("exposure").each_value do |d|
          bad = Array(d.data.dig("when", "types")) - types - Mapping::Schema::LAYERS.keys
          @problems << "#{d.origin} exposure #{d.id}: when.types names #{bad.join(', ')}, which no environment_type defines" unless bad.empty?
        end
        all("environment_trait").each_value do |d|
          bad = Array(d["immune"]) - all("exposure").keys
          @problems << "#{d.origin} environment_trait #{d.id}: immune names #{bad.join(', ')}, which no exposure defines" unless bad.empty?
        end
      end
    end
  end
end
